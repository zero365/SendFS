import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/scan_facade.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/progress_provider.dart';
import 'package:localsend_app/provider/network/server/server_utils.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/util/simple_server.dart';
import 'package:logging/logging.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:refena_flutter/refena_flutter.dart';
import 'package:uuid/uuid.dart';

final _logger = Logger('FileServer');

const _fsPrefix = '/fs';

const _editableExts = {
  'txt', 'md', 'json', 'xml', 'yaml', 'yml', 'html', 'htm', 'css', 'js',
  'dart', 'py', 'sh', 'bat', 'c', 'cpp', 'h', 'java', 'go', 'rs', 'toml',
  'ini', 'conf', 'log', 'csv', 'tsv', 'sql', 'php', 'rb', 'swift', 'kt',
  'gradle', 'properties', 'env', 'gitignore', 'dockerignore', 'jsx', 'tsx',
  'vue', 'scss', 'less', 'sass', 'cfg', 'map', 'lock', 'ps1', 'cmd',
  'vbs', 'wsf', 'reg', 'diff', 'patch', 'rst', 'adoc', 'tex', 'bib',
};

const _previewExts = {
  'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'pdf',
  'txt', 'xml', 'html', 'htm', 'json', 'md', 'java', 'py', 'c', 'cpp', 'js', 'css', 'go', 'rs', 'sql', 'php', 'rb', 'swift', 'kt',
  'jpg', 'jpeg', 'png', 'gif', 'bmp', 'tif', 'tiff', 'svg', 'ico', 'webp',
  'mp3', 'wav', 'wma', 'aac', 'flac', 'ogg',
  'mp4', 'avi', 'mov', 'wmv', 'flv', 'mkv', 'rmvb', 'webm',
  'zip', 'rar', '7z', 'tar', 'gz', 'tgz',
};

class FileServerController {
  final ServerUtils server;

  FileServerController(this.server);

  void installRoutes({required SimpleServerRouteBuilder router}) {
    router.addPrefixRoute(_fsPrefix, _handleRequest);
  }

  void _handleRequest(HttpRequest request) async {
    final settings = server.ref.read(settingsProvider);

    if (!settings.dufsEnabled) {
      await request.respondJson(404, message: 'File server not enabled.');
      return;
    }

    // CORS
    if (settings.dufsEnableCors) {
      request.response.headers.set('Access-Control-Allow-Origin', '*');
      request.response.headers.set('Access-Control-Allow-Methods', 'GET, POST, PUT, PATCH, DELETE, HEAD, OPTIONS');
      request.response.headers.set('Access-Control-Allow-Headers', 'Content-Type, Authorization, Range, X-Update-Range');
      request.response.headers.set('Access-Control-Expose-Headers', 'Content-Range, Accept-Ranges, Content-Length');
    }

    if (request.method == 'OPTIONS') {
      request.response.statusCode = 204;
      await request.response.close();
      return;
    }

    // Auth
    if (!_checkAuth(request, settings)) {
      request.response.statusCode = 401;
      request.response.headers.set('WWW-Authenticate', 'Basic realm="File Server"');
      await request.response.close();
      return;
    }

    final requestPath = Uri.decodeComponent(request.uri.path);
    final relativePath = _getRelativePath(requestPath);
    final root = _resolveRoot(settings.dufsRootPath);
    final fileSystemPath = p.join(root, relativePath);

    // Security: prevent directory traversal
    if (!p.isWithin(root, fileSystemPath) && fileSystemPath != root) {
      await request.respondJson(403, message: 'Forbidden');
      return;
    }

    try {
      switch (request.method) {
        case 'GET':
          if (request.uri.queryParameters['action'] == 'devices') {
            await _handleListDevices(request);
          } else if (request.uri.queryParameters['action'] == 'progress') {
            await _handleSendProgress(request);
          } else if (request.uri.queryParameters.containsKey('search')) {
            await _handleSearch(request, root, relativePath, settings);
          } else if (request.uri.queryParameters.containsKey('edit')) {
            final entity = FileSystemEntity.typeSync(fileSystemPath, followLinks: false);
            if (entity == FileSystemEntityType.notFound && request.uri.queryParameters['edit'] == 'new') {
              await _serveEditor(request, fileSystemPath, relativePath, settings, '');
            } else if (entity == FileSystemEntityType.file) {
              final content = await File(fileSystemPath).readAsString();
              await _serveEditor(request, fileSystemPath, relativePath, settings, content);
            } else {
              await request.respondJson(400, message: 'Not a text file');
            }
          } else if (request.uri.queryParameters.containsKey('zip')) {
            final entity = FileSystemEntity.typeSync(fileSystemPath, followLinks: false);
            if (entity == FileSystemEntityType.directory) {
              await _handleZipDownload(request, fileSystemPath, relativePath, settings);
            } else {
              await request.respondJson(400, message: 'Archive only available for directories');
            }
          } else if (request.uri.queryParameters.containsKey('preview')) {
            await _handlePreview(request, fileSystemPath, relativePath, settings);
          } else {
            await _handleGet(request, fileSystemPath, relativePath, settings);
          }
          break;
        case 'POST':
          final action = request.uri.queryParameters['action'];
          if (action == 'mkdir') {
            if (!settings.dufsAllowUpload) {
              await request.respondJson(403, message: 'Upload not allowed.');
              return;
            }
            await _handleMkdir(request, fileSystemPath, settings);
          } else if (action == 'move') {
            if (!settings.dufsAllowUpload && !settings.dufsAllowDelete) {
              await request.respondJson(403, message: 'Operation not allowed.');
              return;
            }
            await _handleMove(request, fileSystemPath, settings);
          } else if (action == 'send') {
            await _handleSend(request, fileSystemPath, settings);
          } else if (request.uri.queryParameters.containsKey('zip')) {
            if (!settings.dufsAllowArchive) {
              await request.respondJson(403, message: 'Archive download not allowed.');
              return;
            }
            await _handleZipSelectionDownload(request, fileSystemPath, relativePath, settings);
          } else {
            if (!settings.dufsAllowUpload) {
              await request.respondJson(403, message: 'Upload not allowed.');
              return;
            }
            final contentType = request.headers.contentType;
            if (contentType != null && contentType.primaryType == 'multipart') {
              await _handleUpload(request, fileSystemPath, settings);
            } else {
              await request.respondJson(400, message: 'Bad request');
            }
          }
          break;
        case 'PUT':
          if (!settings.dufsAllowUpload) {
            await request.respondJson(403, message: 'Upload not allowed.');
            return;
          }
          await _handlePut(request, fileSystemPath);
          break;
        case 'PATCH':
          if (!settings.dufsAllowUpload) {
            await request.respondJson(403, message: 'Upload not allowed.');
            return;
          }
          await _handlePatch(request, fileSystemPath);
          break;
        case 'HEAD':
          await _handleHead(request, fileSystemPath);
          break;
        case 'DELETE':
          if (!settings.dufsAllowDelete) {
            await request.respondJson(403, message: 'Delete not allowed.');
            return;
          }
          await _handleDelete(request, fileSystemPath);
          break;
        default:
          await request.respondJson(405, message: 'Method not allowed.');
      }
    } catch (e, stack) {
      _logger.warning('File server error', e, stack);
      await request.respondJson(500, message: 'Internal server error.');
    }
  }

  Future<void> _handleGet(HttpRequest request, String fileSystemPath, String relativePath, SettingsState settings) async {
    final entity = FileSystemEntity.typeSync(fileSystemPath, followLinks: false);

    if (entity == FileSystemEntityType.notFound) {
      await request.respondJson(404, message: 'Not found');
      return;
    }

    if (entity == FileSystemEntityType.directory) {
      await _serveDirectory(request, fileSystemPath, relativePath, settings);
    } else {
      await _serveFile(request, fileSystemPath);
    }
  }

  Future<void> _handlePreview(HttpRequest request, String fileSystemPath, String relativePath, SettingsState settings) async {
    final entity = FileSystemEntity.typeSync(fileSystemPath, followLinks: false);
    if (entity != FileSystemEntityType.file) {
      await request.respondJson(400, message: 'Preview only available for files');
      return;
    }
    final previewType = _getPreviewType(fileSystemPath);
    if (previewType == null) {
      await request.respondJson(400, message: 'Preview not supported for this file type');
      return;
    }
    await _servePreview(request, fileSystemPath, relativePath, previewType);
  }

  Future<int> _streamToFile(Stream<List<int>> stream, String path, {bool append = false}) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    final sink = file.openWrite(mode: append ? FileMode.append : FileMode.writeOnly);
    int written = 0;
    try {
      await for (final chunk in stream) {
        sink.add(chunk);
        written += chunk.length;
      }
      await sink.flush();
      await sink.close();
      return written;
    } catch (_) {
      try { await sink.close(); } catch (_) {}
      if (!append) { try { await file.delete(); } catch (_) {} }
      rethrow;
    }
  }

  Future<void> _serveDirectory(HttpRequest request, String dirPath, String relativePath, SettingsState settings) async {
    final dir = Directory(dirPath);
    final entities = await dir.list().toList();
    final filtered = entities.where((e) {
      final name = p.basename(e.path);
      return !_isHidden(name, settings);
    }).toList()
      ..sort((a, b) {
        final aDir = a is Directory;
        final bDir = b is Directory;
        if (aDir != bDir) return aDir ? -1 : 1;
        return p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase());
      });

    final html = StringBuffer();
    html.writeln('<!DOCTYPE html>');
    html.writeln('<html data-theme="auto"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>File Server</title><style>');
    html.writeln(r'''
:root{--bg:#ffffff;--fg:#24292e;--muted:#656d76;--border:#d0d7de;--head-bg:#f6f8fa;--hover-bg:#f6f8fa;--accent:#0969da;--accent-hover:#0550ae;--danger:#cf222e;--danger-bg:#ffebe9;--dropzone-bg:#f6f8fa;--dropzone-active:#ddf4ff;--btn-bg:#f6f8fa;--row-alt:#ffffff}
[data-theme="dark"]{--bg:#0d1117;--fg:#c9d1d9;--muted:#8b949e;--border:#30363d;--head-bg:#161b22;--hover-bg:#21262d;--accent:#58a6ff;--accent-hover:#79c0ff;--danger:#f85149;--danger-bg:#3d0c0c;--dropzone-bg:#161b22;--dropzone-active:#0c2d6b;--btn-bg:#21262d;--row-alt:#0d1117}
html{font-family:system-ui,-apple-system,BlinkMacSystemFont,Roboto,Helvetica,Arial,sans-serif;line-height:1.5;color:var(--fg);background:var(--bg)}
body{margin:0;min-width:320px}
.head{display:flex;flex-wrap:wrap;align-items:center;padding:.6em 1em;gap:10px;background:var(--head-bg);border-bottom:1px solid var(--border);position:sticky;top:0;z-index:10}
.device-name{display:flex;align-items:center;gap:6px;font-weight:600;color:var(--accent);font-size:1.05em;padding-right:8px;border-right:1px solid var(--border);margin-right:2px}
.device-name svg{flex:none}
.breadcrumb{font-size:1.15em;word-break:break-all}
.breadcrumb a{color:var(--accent);text-decoration:none}
.breadcrumb a:hover{text-decoration:underline}
.breadcrumb .sep{color:var(--muted);padding:0 .3em}
.tools{display:flex;gap:8px;align-items:center;flex-wrap:wrap;flex:1}
.tools-spacer{flex:1}
.btn{cursor:pointer;padding:4px 10px;border:1px solid var(--border);border-radius:6px;background:var(--btn-bg);font-size:13px;display:inline-flex;align-items:center;gap:4px;text-decoration:none;color:var(--fg)}
.btn:hover{background:var(--hover-bg)}
.btn-icon{padding:6px;width:32px;height:32px;justify-content:center}
.btn-icon svg{display:block}
.btn-primary{background:var(--accent);color:#fff;border-color:var(--accent)}
.btn-primary:hover{background:var(--accent-hover)}
.btn-danger{color:var(--danger);border-color:var(--danger)}
.btn-danger:hover{background:var(--danger-bg)}
.btn:disabled{opacity:.5;cursor:not-allowed}
.searchbar{display:flex;align-items:center;border:1px solid var(--border);border-radius:6px;background:var(--bg);padding:2px 8px;width:220px}
.searchbar input{border:none;outline:none;background:transparent;flex:1;font-size:13px;color:var(--fg)}
.lang-select{padding:4px 8px;border:1px solid var(--border);border-radius:6px;background:var(--bg);font-size:13px;cursor:pointer;color:var(--fg)}
.dropzone{border:2px dashed var(--border);border-radius:8px;padding:20px;text-align:center;color:var(--muted);margin:10px 1em;background:var(--dropzone-bg);transition:all .2s}
.dropzone.dragover{border-color:var(--accent);background:var(--dropzone-active)}
.upload-input{display:none}
.main{padding:0 1em}
table{width:100%;border-collapse:collapse;margin-top:8px}
th,td{text-align:left;padding:8px 10px;border-bottom:1px solid var(--border);white-space:nowrap}
th{font-weight:600;color:var(--muted);font-size:12px}
tbody tr:hover{background:var(--hover-bg)}
.path-name{display:flex;align-items:center;gap:6px;max-width:calc(100vw - 500px);min-width:120px}
.path-name a{color:var(--accent);text-decoration:none;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.path-name a:hover{text-decoration:underline}
.inline-preview{background:none;border:none;cursor:pointer;padding:2px 4px;color:var(--muted);display:inline-flex;align-items:center;border-radius:4px;flex:none}
.inline-preview:hover{background:var(--hover-bg);color:var(--accent)}
.size{text-align:right;width:80px;color:var(--muted)}
.mtime{width:140px;color:var(--muted)}
.actions{width:120px;text-align:center}
.actions button{background:none;border:none;cursor:pointer;padding:2px 4px;border-radius:4px;color:var(--muted)}
.actions button:hover{background:var(--hover-bg);color:var(--accent)}
.actions .del:hover{background:var(--danger-bg);color:var(--danger)}
.empty{color:var(--muted);font-style:italic;padding:20px 0}
.hidden{display:none !important}
svg{vertical-align:text-bottom}
.chk{width:16px;height:16px;cursor:pointer}
.modal{position:fixed;inset:0;background:rgba(0,0,0,.45);display:flex;align-items:center;justify-content:center;z-index:100}
.modal-card{background:var(--bg);border:1px solid var(--border);border-radius:10px;min-width:340px;max-width:520px;width:90%;max-height:80vh;display:flex;flex-direction:column;box-shadow:0 8px 24px rgba(0,0,0,.3)}
.modal-head{display:flex;align-items:center;justify-content:space-between;padding:12px 16px;border-bottom:1px solid var(--border);font-size:1.05em}
.modal-body{overflow:auto;padding:4px 0;min-height:80px}
.modal-foot{padding:10px 16px;border-top:1px solid var(--border);display:flex;justify-content:space-between;align-items:center;gap:10px;color:var(--muted)}
.btn-close{background:none;border:none;font-size:22px;line-height:1;cursor:pointer;color:var(--muted);padding:0 4px}
.btn-close:hover{color:var(--fg)}
.device-row{padding:10px 16px;cursor:pointer;border-bottom:1px solid var(--border);display:flex;align-items:center;gap:10px}
.device-row:last-child{border-bottom:none}
.device-row:hover{background:var(--hover-bg)}
.device-row .d-info{flex:1;min-width:0}
.device-row b{display:block;color:var(--fg)}
.device-row small{color:var(--muted)}
.device-row svg{flex:none;color:var(--accent)}
.modal-empty{padding:24px 16px;color:var(--muted);text-align:center}
.progress-wrap{padding:14px 16px}
.progress-head{font-size:14px;margin-bottom:8px}
.progress-head b{color:var(--accent)}
.progress-bar{height:10px;background:var(--hover-bg);border-radius:5px;overflow:hidden;border:1px solid var(--border)}
.progress-bar-fill{height:100%;background:var(--accent);transition:width .25s ease}
.progress-percent{margin-top:6px;font-size:13px;color:var(--muted);text-align:right}
.progress-status{margin-top:6px;font-size:13px;color:var(--fg)}
.progress-files{margin-top:10px;max-height:40vh;overflow:auto}
.pf-row{display:flex;align-items:center;gap:8px;padding:4px 0;font-size:12px}
.pf-name{flex:1;color:var(--fg);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.pf-bar{flex:none;width:80px;height:6px;background:var(--hover-bg);border-radius:3px;overflow:hidden;border:1px solid var(--border)}
.pf-fill{height:100%;background:var(--accent);transition:width .25s ease}
.pf-pct{flex:none;width:36px;text-align:right;color:var(--muted)}
.toast{position:fixed;left:50%;bottom:32px;transform:translateX(-50%);background:var(--fg);color:var(--bg);padding:10px 18px;border-radius:6px;z-index:200;font-size:14px;box-shadow:0 4px 12px rgba(0,0,0,.3);transition:opacity .2s}
''');
    html.writeln('</style></head><body>');

    // Head
    html.writeln('<div class="head">');

    // Device name (from settings.alias)
    final alias = settings.alias;
    if (alias.isNotEmpty) {
      html.writeln('<div class="device-name" title="${_escapeHtml(alias)}">');
      html.writeln('<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M4.75 1A1.75 1.75 0 0 0 3 2.75v10.5c0 .966.784 1.75 1.75 1.75h6.5A1.75 1.75 0 0 0 13 13.25V2.75A1.75 1.75 0 0 0 11.25 1h-6.5zM4.5 2.75a.25.25 0 0 1 .25-.25h6.5a.25.25 0 0 1 .25.25v10.5a.25.25 0 0 1-.25.25h-6.5a.25.25 0 0 1-.25-.25V2.75zM8 12a.75.75 0 1 0 0 1.5A.75.75 0 0 0 8 12z"/></svg>');
      html.writeln('<span>${_escapeHtml(alias)}</span>');
      html.writeln('</div>');
    }

    // Breadcrumb
    html.writeln('<div class="breadcrumb">');
    html.writeln('<a href="/fs/">root</a>');
    final pathParts = relativePath.isEmpty ? <String>[] : relativePath.split('/');
    var accumPath = '';
    for (var i = 0; i < pathParts.length; i++) {
      accumPath = accumPath.isEmpty ? pathParts[i] : '$accumPath/${pathParts[i]}';
      html.writeln('<span class="sep">/</span>');
      if (i == pathParts.length - 1) {
        html.writeln('<b>${_escapeHtml(pathParts[i])}</b>');
      } else {
        html.writeln('<a href="/fs/$accumPath/">${_escapeHtml(pathParts[i])}</a>');
      }
    }
    html.writeln('</div>');

    // Tools
    html.writeln('<div class="tools">');

    if (settings.dufsAllowUpload) {
      html.writeln('<label class="btn btn-icon" for="upload-input" data-i18n-title="upload" title="上传" aria-label="上传">');
      html.writeln('<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M.5 9.9a.5.5 0 0 1 .5.5v2.5a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-2.5a.5.5 0 0 1 1 0v2.5a2 2 0 0 1-2 2H2a2 2 0 0 1-2-2v-2.5a.5.5 0 0 1 .5-.5z"/><path d="M7.646 1.146a.5.5 0 0 1 .708 0l3 3a.5.5 0 0 1-.708.708L8.5 2.707V11.5a.5.5 0 0 1-1 0V2.707L5.354 4.854a.5.5 0 1 1-.708-.708l3-3z"/></svg>');
      html.writeln('</label>');
      html.writeln('<input type="file" id="upload-input" class="upload-input" multiple onchange="handleFiles(this.files)">');
      html.writeln('<button class="btn btn-icon" onclick="newFolder()" data-i18n-title="newFolder" title="新建文件夹" aria-label="新建文件夹">');
      html.writeln('<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M9.828 3h3.982a2 2 0 0 1 1.992 2.181l-.637 7A2 2 0 0 1 13.174 14H2.825a2 2 0 0 1-1.991-1.819l-.637-7a1.99 1.99 0 0 1 .342-1.31L.5 3a2 2 0 0 1 2-2h3.672a2 2 0 0 1 1.414.586l.828.828A2 2 0 0 0 9.828 3zm-8.322.12C1.72 3.042 1.95 3 2.19 3h5.396l-.707-.707A1 1 0 0 0 6.172 2H2.5a1 1 0 0 0-1 .981l.006.139z"/><path d="M8 7.5a.5.5 0 0 1 .5.5v1.5H10a.5.5 0 0 1 0 1H8.5V12a.5.5 0 0 1-1 0v-1.5H6a.5.5 0 0 1 0-1h1.5V8a.5.5 0 0 1 .5-.5z"/></svg>');
      html.writeln('</button>');
      html.writeln('<button class="btn btn-icon" onclick="newFile()" data-i18n-title="newFile" title="新建文件" aria-label="新建文件">');
      html.writeln('<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M14 4.5V14a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V2a2 2 0 0 1 2-2h5.5L14 4.5zm-3 0A1.5 1.5 0 0 1 9.5 3V1H4a1 1 0 0 0-1 1v12a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1V4.5h-2z"/><path d="M8.5 6a.5.5 0 0 1 .5.5V8h1.5a.5.5 0 0 1 0 1H9v1.5a.5.5 0 0 1-1 0V9H6.5a.5.5 0 0 1 0-1H8V6.5a.5.5 0 0 1 .5-.5z"/></svg>');
      html.writeln('</button>');
      html.writeln('<button class="btn btn-icon" onclick="newMarkdown()" data-i18n-title="newMarkdown" title="新建 Markdown" aria-label="新建 Markdown">');
      html.writeln('<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M14 3a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H2a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1h12zM2 2a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V4a2 2 0 0 0-2-2H2z"/><path d="M3.56 11V7.01h.056l1.428 3.239h.774l1.42-3.24h.056V11h1.073V5.001h-1.2l-1.71 3.894h-.039l-1.71-3.894H2.49V11H3.56zm10.347-.736V5.001h-1.106v5.263H9.6l-.001-3.892-.74.001 1.881 4.628.74-1.001-.001-.736h.001v-.001z"/></svg>');
      html.writeln('</button>');
    }

    if (settings.dufsAllowArchive && filtered.isNotEmpty) {
      html.writeln('<button id="zip-btn" class="btn btn-primary btn-icon" onclick="downloadZipSelection()" disabled data-i18n-title="downloadZip" title="下载 ZIP" aria-label="下载 ZIP">');
      html.writeln('<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M.5 9.9a.5.5 0 0 1 .5.5v2.5a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-2.5a.5.5 0 0 1 1 0v2.5a2 2 0 0 1-2 2H2a2 2 0 0 1-2-2v-2.5a.5.5 0 0 1 .5-.5z"/><path d="M7.646 11.854a.5.5 0 0 0 .708 0l3-3a.5.5 0 0 0-.708-.708L8.5 10.293V1.5a.5.5 0 0 0-1 0v8.793L5.354 8.146a.5.5 0 1 0-.708.708l3 3z"/></svg>');
      html.writeln('</button>');
    }

    if (filtered.isNotEmpty) {
      html.writeln('<button id="send-btn" class="btn btn-icon" onclick="openSendDialog()" disabled data-i18n-title="sendToDevice" title="发送到设备" aria-label="发送到设备">');
      html.writeln('<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M15.964.686a.5.5 0 0 0-.65-.65L.767 5.855H.766l-.452.18a.5.5 0 0 0-.082.887l.41.26.001.002 4.995 3.178 3.178 4.995.002.002.26.41a.5.5 0 0 0 .886-.083l6-15zm-1.833 1.89L6.637 10.07l-.215-.338a.5.5 0 0 0-.154-.154l-.338-.215L13.424 1.87l1.293-.518-.586 1.226z"/></svg>');
      html.writeln('</button>');
    }

    if (settings.dufsAllowSearch) {
      html.writeln('<form class="searchbar" onsubmit="doSearch(event)">');
      html.writeln('<svg width="14" height="14" viewBox="0 0 16 16" fill="currentColor"><path d="M11.742 10.344a6.5 6.5 0 1 0-1.397 1.398h-.001c.03.04.062.078.098.115l3.85 3.85a1 1 0 0 0 1.415-1.414l-3.85-3.85a1.007 1.007 0 0 0-.115-.1zM12 6.5a5.5 5.5 0 1 1-11 0 5.5 5.5 0 0 1 11 0z"/></svg>');
      html.writeln('<input id="search" type="text" data-i18n-placeholder="searchPlaceholder" placeholder="搜索..." autocomplete="off">');
      html.writeln('</form>');
    }

    html.writeln('<div class="tools-spacer"></div>');
    html.writeln('<button class="btn btn-icon" onclick="toggleTheme()" data-i18n-title="toggleTheme" title="切换主题" id="theme-btn" aria-label="切换主题"><svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M8 11a3 3 0 1 1 0-6 3 3 0 0 1 0 6zm0 1a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM8 0a.5.5 0 0 1 .5.5v2a.5.5 0 0 1-1 0v-2A.5.5 0 0 1 8 0zm0 13a.5.5 0 0 1 .5.5v2a.5.5 0 0 1-1 0v-2A.5.5 0 0 1 8 13zm8-5a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1 0-1h2a.5.5 0 0 1 .5.5zM3 8a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1 0-1h2A.5.5 0 0 1 3 8zm10.657-5.657a.5.5 0 0 1 0 .707l-1.414 1.415a.5.5 0 1 1-.707-.708l1.414-1.414a.5.5 0 0 1 .707 0zm-9.193 9.193a.5.5 0 0 1 0 .707L3.05 13.657a.5.5 0 0 1-.707-.707l1.414-1.414a.5.5 0 0 1 .707 0zm9.193 2.121a.5.5 0 0 1-.707 0l-1.414-1.414a.5.5 0 0 1 .707-.707l1.414 1.414a.5.5 0 0 1 0 .707zM4.464 4.465a.5.5 0 0 1-.707 0L2.343 3.05a.5.5 0 1 1 .707-.707l1.414 1.414a.5.5 0 0 1 0 .708z"/></svg></button>');
    html.writeln('<select id="lang" class="lang-select" onchange="setLang(this.value)"><option value="zh">中文</option><option value="en">English</option></select>');

    html.writeln('</div></div>');

    // Dropzone
    if (settings.dufsAllowUpload) {
      html.writeln('<div id="dropzone" class="dropzone" data-i18n="dropzone">拖拽文件到此处上传</div>');
    }

    html.writeln('<div class="main">');

    if (filtered.isEmpty) {
      html.writeln('<div class="empty" data-i18n="emptyFolder">空文件夹</div>');
    } else {
      html.writeln('<table><thead><tr><th><input type="checkbox" class="chk" id="chk-all" onclick="toggleAll()"></th><th data-i18n="name">名称</th><th class="size" data-i18n="size">大小</th><th class="mtime" data-i18n="modified">修改时间</th>${(settings.dufsAllowUpload || settings.dufsAllowDelete) ? '<th class="actions" data-i18n="actions">操作</th>' : ''}</tr></thead><tbody>');
      for (final e in filtered) {
        final name = p.basename(e.path);
        final isDir = e is Directory;
        final stat = await e.stat();
        final size = isDir ? '-' : _formatSize(stat.size);
        final modified = stat.modified.toIso8601String().substring(0, 19).replaceAll('T', ' ');
        final url = '/fs/${relativePath.isEmpty ? name : "$relativePath/$name"}${isDir ? '/' : ''}';
        final ext = p.extension(name).toLowerCase().replaceFirst('.', '');
        final editable = !isDir && _editableExts.contains(ext);
        final previewable = !isDir && _previewExts.contains(ext);
        final canPreview = !isDir && _getPreviewType(e.path) != null;
        html.writeln('<tr>');
        html.writeln('<td><input type="checkbox" class="chk" data-path="${_escapeHtml(name)}" onchange="updateZipBtn()"></td>');
        final previewInline = canPreview
            ? '<button class="inline-preview" onclick="previewFile(\'${_escapeJsString(url)}\')" data-i18n-title="preview" title="预览" aria-label="预览">${_eyeIcon()}</button>'
            : '';
        html.writeln('<td><div class="path-name">${isDir ? _folderIcon() : _fileIcon()}<a href="$url"${isDir ? '' : ' download="${_escapeHtml(name)}"'}>${_escapeHtml(name)}</a>$previewInline</div></td>');
        html.writeln('<td class="size">$size</td>');
        html.writeln('<td class="mtime">$modified</td>');
        if (settings.dufsAllowUpload || settings.dufsAllowDelete) {
          html.writeln('<td class="actions">');
          if (settings.dufsAllowUpload && editable) {
            html.writeln('<button onclick="location.href=\'${_escapeJsString(url)}?edit\'" title="编辑">${_editIcon()}</button>');
          }
          if (settings.dufsAllowUpload) {
            html.writeln('<button onclick="moveItem(\'${_escapeJsString(url)}\',\'${_escapeJsString(name)}\')" title="移动/重命名">${_moveIcon()}</button>');
          }
          if (settings.dufsAllowDelete) {
            html.writeln('<button class="del" onclick="deleteItem(\'${_escapeJsString(url)}\',\'${_escapeJsString(name)}\')" title="删除">${_deleteIcon()}</button>');
          }
          html.writeln('</td>');
        }
        html.writeln('</tr>');
      }
      html.writeln('</tbody></table>');
    }

    html.writeln('</div>');

    // Send-to-device modal
    if (filtered.isNotEmpty) {
      html.writeln('<div id="send-modal" class="modal hidden" onclick="if(event.target===this)closeSendDialog()">');
      html.writeln('<div class="modal-card">');
      html.writeln('<div class="modal-head"><b data-i18n="sendDialogTitle">选择目标设备</b><button class="btn-close" onclick="closeSendDialog()" aria-label="close">×</button></div>');
      html.writeln('<div id="send-devices" class="modal-body"></div>');
      html.writeln('<div class="modal-foot"><small data-i18n="sendPinHint">若目标需要 PIN，请在 SendFS 桌面端响应。</small><button class="btn" onclick="loadDevices(true)" data-i18n="refresh">刷新</button></div>');
      html.writeln('</div></div>');
      html.writeln('<div id="toast" class="toast hidden"></div>');
    }

    // JavaScript
    html.writeln('<script>');
    html.writeln("const _kkFileViewUrl = '';");
    html.writeln(r'''
const I18N={
zh:{
upload:'上传',newFolder:'新建文件夹',newFile:'新建文件',newMarkdown:'新建 Markdown',downloadZip:'下载 ZIP',
searchPlaceholder:'搜索...',dropzone:'拖拽文件到此处上传',emptyFolder:'空文件夹',
name:'名称',size:'大小',modified:'修改时间',actions:'操作',
edit:'编辑',move:'移动/重命名',delete:'删除',save:'保存',cancel:'取消',
deleteConfirm:name=>'确定要删除 "'+name+'" 吗？',
movePrompt:name=>'移动/重命名 "'+name+'" 为：',
newFolderPrompt:'新建文件夹名称：',newFilePrompt:'新建文件名称：',
newMarkdownPrompt:'新建 Markdown 文件名：',
uploadFailed:'上传失败',deleteFailed:'删除失败',moveFailed:'移动失败',
createFolderFailed:'创建文件夹失败',saveFailed:'保存失败',zipEmpty:'请至少选择一个文件',
sendToDevice:'发送到设备',sendDialogTitle:'选择目标设备',sendPinHint:'若目标需要 PIN，请在 SendFS 桌面端响应。',
noDevicesNearby:'未发现附近的设备',sendStarted:count=>'已开始发送 '+count+' 个文件，请在 SendFS 桌面查看进度',
sendFailed:'发送失败',sendDirNotSupported:'暂不支持发送文件夹',refresh:'刷新',scanning:'正在扫描附近设备...',toggleTheme:'切换主题',
sendingTo:'正在发送到',statusWaiting:'等待对方接受...',statusSending:'传输中',statusFinished:'已完成',
statusFinishedWithErrors:'传输出错',statusDeclined:'对方拒绝接收',statusCanceled:'已取消',statusRecipientBusy:'对方忙',statusTooManyAttempts:'尝试次数过多',
preview:'预览'
},
en:{
upload:'Upload',newFolder:'New Folder',newFile:'New File',newMarkdown:'New Markdown',downloadZip:'Download ZIP',
searchPlaceholder:'Search...',dropzone:'Drop files here to upload',emptyFolder:'Empty folder',
name:'Name',size:'Size',modified:'Modified',actions:'Actions',
edit:'Edit',move:'Move/Rename',delete:'Delete',save:'Save',cancel:'Cancel',
deleteConfirm:name=>'Delete "'+name+'"?',
movePrompt:name=>'Move/Rename "'+name+'" to:',
newFolderPrompt:'New folder name:',newFilePrompt:'New file name:',
newMarkdownPrompt:'New Markdown file name:',
uploadFailed:'Upload failed',deleteFailed:'Delete failed',moveFailed:'Move failed',
createFolderFailed:'Create folder failed',saveFailed:'Save failed',zipEmpty:'Please select at least one file',
sendToDevice:'Send to device',sendDialogTitle:'Choose a target device',sendPinHint:'If the target requires a PIN, please respond on the SendFS desktop app.',
noDevicesNearby:'No nearby devices found',sendStarted:count=>'Sending '+count+' file(s). See progress on SendFS desktop.',
sendFailed:'Send failed',sendDirNotSupported:'Sending folders is not supported yet',refresh:'Refresh',scanning:'Scanning nearby devices...',toggleTheme:'Toggle theme',
sendingTo:'Sending to',statusWaiting:'Waiting for recipient...',statusSending:'Transferring',statusFinished:'Done',
statusFinishedWithErrors:'Finished with errors',statusDeclined:'Declined by recipient',statusCanceled:'Canceled',statusRecipientBusy:'Recipient busy',statusTooManyAttempts:'Too many attempts',
preview:'Preview'
}
};
function applyLang(){const lang=localStorage.getItem('lang')||'zh';const t=I18N[lang];document.querySelectorAll('[data-i18n]').forEach(el=>{const key=el.dataset.i18n;if(t[key])el.textContent=t[key];});document.querySelectorAll('[data-i18n-placeholder]').forEach(el=>{const key=el.dataset.i18nPlaceholder;if(t[key])el.placeholder=t[key];});document.querySelectorAll('[data-i18n-title]').forEach(el=>{const key=el.dataset.i18nTitle;if(t[key])el.title=t[key];});document.getElementById('lang').value=lang;}
function setLang(lang){localStorage.setItem('lang',lang);applyLang();}
function doSearch(e){e.preventDefault();var q=document.getElementById('search').value.trim();if(q)location.href='?search='+encodeURIComponent(q);}
async function deleteItem(url,name){const t=I18N[localStorage.getItem('lang')||'zh'];if(!confirm(t.deleteConfirm(name)))return;try{const r=await fetch(url,{method:'DELETE'});if(r.ok){location.reload();}else{alert(t.deleteFailed+': '+r.status);}}catch(err){alert(t.deleteFailed+': '+err);}}
async function moveItem(url,name){const t=I18N[localStorage.getItem('lang')||'zh'];var dest=prompt(t.movePrompt(name),name);if(!dest||dest===name)return;try{const r=await fetch(url+'?action=move&dest='+encodeURIComponent(dest),{method:'POST'});if(r.ok){location.reload();}else{alert(t.moveFailed+': '+r.status);}}catch(err){alert(t.moveFailed+': '+err);}}
function kkPreviewFile(url){const kkUrl=_kkFileViewUrl;if(!kkUrl)return;const fullUrl=location.origin+url;const b64=btoa(fullUrl);window.open(kkUrl+'/onlinePreview?url='+encodeURIComponent(b64),'_blank');}
function previewFile(url){window.open(url+'?preview','_blank');}
function newFolder(){const t=I18N[localStorage.getItem('lang')||'zh'];var name=prompt(t.newFolderPrompt);if(!name)return;var base=location.pathname.replace(/\/?$/,'/');fetch(base+'?action=mkdir&name='+encodeURIComponent(name),{method:'POST'}).then(r=>{if(r.ok)location.reload();else alert(t.createFolderFailed+': '+r.status);}).catch(err=>alert(t.createFolderFailed+': '+err));}
function newFile(){const t=I18N[localStorage.getItem('lang')||'zh'];var name=prompt(t.newFilePrompt);if(!name)return;var base=location.pathname.replace(/\/?$/,'/');location.href=base+encodeURIComponent(name)+'?edit=new';}
function newMarkdown(){const t=I18N[localStorage.getItem('lang')||'zh'];var name=prompt(t.newMarkdownPrompt);if(!name)return;if(!name.toLowerCase().endsWith('.md'))name+='.md';var base=location.pathname.replace(/\/?$/,'/');location.href=base+encodeURIComponent(name)+'?edit=new';}
function toggleAll(){const all=document.getElementById('chk-all');const boxes=document.querySelectorAll('.chk[data-path]');boxes.forEach(b=>b.checked=all.checked);updateZipBtn();}
function updateZipBtn(){const sel=document.querySelectorAll('.chk[data-path]:checked');const zb=document.getElementById('zip-btn');if(zb)zb.disabled=sel.length===0;const sb=document.getElementById('send-btn');if(sb)sb.disabled=sel.length===0;}
function openSendDialog(){const t=I18N[localStorage.getItem('lang')||'zh'];const sel=document.querySelectorAll('.chk[data-path]:checked');if(sel.length===0){alert(t.zipEmpty);return;}document.getElementById('send-modal').classList.remove('hidden');loadDevices(true);}
function closeSendDialog(){document.getElementById('send-modal').classList.add('hidden');if(window.__pollTimer){clearTimeout(window.__pollTimer);window.__pollTimer=null;}}
function renderDeviceList(list){const t=I18N[localStorage.getItem('lang')||'zh'];const box=document.getElementById('send-devices');if(list.length===0){box.innerHTML='<div class="modal-empty">'+t.scanning+'</div>';return;}box.innerHTML='';list.forEach(d=>{const row=document.createElement('div');row.className='device-row';row.onclick=()=>sendToDevice(d.fingerprint,d.alias);const icon='<svg width="20" height="20" viewBox="0 0 16 16" fill="currentColor"><path d="M4.75 1A1.75 1.75 0 0 0 3 2.75v10.5c0 .966.784 1.75 1.75 1.75h6.5A1.75 1.75 0 0 0 13 13.25V2.75A1.75 1.75 0 0 0 11.25 1h-6.5zM4.5 2.75a.25.25 0 0 1 .25-.25h6.5a.25.25 0 0 1 .25.25v10.5a.25.25 0 0 1-.25.25h-6.5a.25.25 0 0 1-.25-.25V2.75zM8 12a.75.75 0 1 0 0 1.5A.75.75 0 0 0 8 12z"/></svg>';row.innerHTML=icon+'<div class="d-info"><b></b><small></small></div>';row.querySelector('b').textContent=d.alias||d.ip;const meta=[];if(d.deviceModel)meta.push(d.deviceModel);if(d.ip)meta.push(d.ip+':'+d.port);row.querySelector('small').textContent=meta.join(' · ');box.appendChild(row);});}
async function loadDevices(scan){const t=I18N[localStorage.getItem('lang')||'zh'];const box=document.getElementById('send-devices');if(window.__pollTimer){clearTimeout(window.__pollTimer);window.__pollTimer=null;}if(scan){box.innerHTML='<div class="modal-empty">'+t.scanning+'</div>';}try{const r=await fetch('/fs/?action=devices'+(scan?'&scan=1':''));const j=await r.json();const list=j.devices||[];renderDeviceList(list);if(scan){let attempts=0;const poll=async()=>{attempts++;try{const rr=await fetch('/fs/?action=devices');const jj=await rr.json();renderDeviceList(jj.devices||[]);}catch(_){}if(attempts<8&&document.getElementById('send-modal')&&!document.getElementById('send-modal').classList.contains('hidden')){window.__pollTimer=setTimeout(poll,1000);}};window.__pollTimer=setTimeout(poll,1000);}}catch(err){box.innerHTML='<div class="modal-empty">'+t.sendFailed+': '+err+'</div>';}}
async function sendToDevice(fingerprint,alias){const t=I18N[localStorage.getItem('lang')||'zh'];const items=Array.from(document.querySelectorAll('.chk[data-path]:checked')).map(c=>c.dataset.path);if(items.length===0){alert(t.zipEmpty);return;}if(window.__pollTimer){clearTimeout(window.__pollTimer);window.__pollTimer=null;}const box=document.getElementById('send-devices');box.innerHTML='<div class="modal-empty">'+t.scanning+'</div>';const base=location.pathname.replace(/\/?$/,'/');try{const r=await fetch(base+'?action=send',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({fingerprint:fingerprint,items:items})});if(!r.ok){let msg=r.status+'';try{const j=await r.json();if(j.message)msg=j.message;}catch(_){}box.innerHTML='<div class="modal-empty">'+t.sendFailed+': '+msg+'</div>';return;}const j=await r.json();showSendProgress(j.sessionId,alias);}catch(err){box.innerHTML='<div class="modal-empty">'+t.sendFailed+': '+err+'</div>';}}
function showSendProgress(sessionId,alias){const t=I18N[localStorage.getItem('lang')||'zh'];const box=document.getElementById('send-devices');box.innerHTML='<div class="progress-wrap"><div class="progress-head">'+t.sendingTo+' <b></b></div><div class="progress-bar"><div class="progress-bar-fill" style="width:0%"></div></div><div class="progress-percent">0%</div><div class="progress-status"></div><div class="progress-files"></div></div>';box.querySelector('.progress-head b').textContent=alias||'';pollProgress(sessionId);}
async function pollProgress(sessionId){const t=I18N[localStorage.getItem('lang')||'zh'];try{const r=await fetch('/fs/?action=progress&sessionId='+encodeURIComponent(sessionId));const j=await r.json();const wrap=document.querySelector('.progress-wrap');if(!wrap){return;}const pct=Math.round((j.totalProgress||0)*100);wrap.querySelector('.progress-bar-fill').style.width=pct+'%';wrap.querySelector('.progress-percent').textContent=pct+'%';const status=j.status;let label='';if(status==='waiting')label=t.statusWaiting;else if(status==='sending')label=t.statusSending;else if(status==='finished')label=t.statusFinished;else if(status==='finishedWithErrors')label=t.statusFinishedWithErrors+(j.errorMessage?': '+j.errorMessage:'');else if(status==='declined')label=t.statusDeclined;else if(status==='canceledBySender'||status==='canceledByReceiver')label=t.statusCanceled;else if(status==='recipientBusy')label=t.statusRecipientBusy;else if(status==='tooManyAttempts')label=t.statusTooManyAttempts;else label=status||'';wrap.querySelector('.progress-status').textContent=label;const filesBox=wrap.querySelector('.progress-files');filesBox.innerHTML='';(j.files||[]).forEach(f=>{const row=document.createElement('div');row.className='pf-row';const fpct=Math.round((f.progress||0)*100);row.innerHTML='<div class="pf-name"></div><div class="pf-bar"><div class="pf-fill" style="width:'+fpct+'%"></div></div><div class="pf-pct">'+fpct+'%</div>';row.querySelector('.pf-name').textContent=f.name;filesBox.appendChild(row);});const terminal=['finished','finishedWithErrors','declined','canceledBySender','canceledByReceiver','recipientBusy','tooManyAttempts'];if(terminal.indexOf(status)===-1){window.__pollTimer=setTimeout(()=>pollProgress(sessionId),1000);}else if(status==='finished'){showToast(t.sendStarted((j.files||[]).length));}}catch(err){const wrap=document.querySelector('.progress-wrap');if(wrap)wrap.querySelector('.progress-status').textContent=t.sendFailed+': '+err;}}
function showToast(msg){const el=document.getElementById('toast');if(!el)return;el.textContent=msg;el.classList.remove('hidden');clearTimeout(window.__toastTimer);window.__toastTimer=setTimeout(()=>{el.classList.add('hidden');},2400);}
async function downloadZipSelection(){const sel=Array.from(document.querySelectorAll('.chk[data-path]:checked')).map(c=>c.dataset.path);if(sel.length===0){const t=I18N[localStorage.getItem('lang')||'zh'];alert(t.zipEmpty);return;}const base=location.pathname.replace(/\/?$/,'/');const r=await fetch(base+'?zip',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({items:sel})});if(r.ok){const blob=await r.blob();const url=URL.createObjectURL(blob);const a=document.createElement('a');a.href=url;a.download='selection.zip';a.click();URL.revokeObjectURL(url);}else{const t=I18N[localStorage.getItem('lang')||'zh'];alert(t.uploadFailed+': '+r.status);}}
function applyTheme(){const stored=localStorage.getItem('theme');const isDark=stored?stored==='dark':window.matchMedia('(prefers-color-scheme:dark)').matches;document.documentElement.dataset.theme=isDark?'dark':'light';const btn=document.getElementById('theme-btn');if(btn)btn.innerHTML=isDark?'<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M6 .278a.77.77 0 0 1 .08.858 7.2 7.2 0 0 0-.878 3.46c0 4.021 3.278 7.277 7.318 7.277.527 0 1.04-.055 1.533-.16a.78.78 0 0 1 .81.316.73.73 0 0 1-.031.893A8.35 8.35 0 0 1 8.344 16C3.734 16 0 12.286 0 7.71 0 4.266 2.114 1.312 5.124.06A.75.75 0 0 1 6 .278z"/></svg>':'<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M8 11a3 3 0 1 1 0-6 3 3 0 0 1 0 6zm0 1a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM8 0a.5.5 0 0 1 .5.5v2a.5.5 0 0 1-1 0v-2A.5.5 0 0 1 8 0zm0 13a.5.5 0 0 1 .5.5v2a.5.5 0 0 1-1 0v-2A.5.5 0 0 1 8 13zm8-5a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1 0-1h2a.5.5 0 0 1 .5.5zM3 8a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1 0-1h2A.5.5 0 0 1 3 8zm10.657-5.657a.5.5 0 0 1 0 .707l-1.414 1.415a.5.5 0 1 1-.707-.708l1.414-1.414a.5.5 0 0 1 .707 0zm-9.193 9.193a.5.5 0 0 1 0 .707L3.05 13.657a.5.5 0 0 1-.707-.707l1.414-1.414a.5.5 0 0 1 .707 0zm9.193 2.121a.5.5 0 0 1-.707 0l-1.414-1.414a.5.5 0 0 1 .707-.707l1.414 1.414a.5.5 0 0 1 0 .707zM4.464 4.465a.5.5 0 0 1-.707 0L2.343 3.05a.5.5 0 1 1 .707-.707l1.414 1.414a.5.5 0 0 1 0 .708z"/></svg>';}
function toggleTheme(){const cur=document.documentElement.dataset.theme==='dark';localStorage.setItem('theme',cur?'light':'dark');applyTheme();}
applyTheme();
''');

    if (settings.dufsAllowUpload) {
      html.writeln(r'''
const dropzone=document.getElementById('dropzone');
['dragenter','dragover','dragleave','drop'].forEach(ev=>{document.body.addEventListener(ev,preventDefaults,false);});
function preventDefaults(e){e.preventDefault();e.stopPropagation();}
['dragenter','dragover'].forEach(ev=>{document.body.addEventListener(ev,()=>dropzone.classList.add('dragover'),false);});
['dragleave','drop'].forEach(ev=>{document.body.addEventListener(ev,()=>dropzone.classList.remove('dragover'),false);});
document.body.addEventListener('drop',handleDrop,false);
function handleDrop(e){const files=e.dataTransfer.files;handleFiles(files);}
function handleFiles(files){if(!files.length)return;const basePath=location.pathname.replace(/\/?$/,'/');for(let i=0;i<files.length;i++){uploadFile(files[i],basePath);}}
async function uploadFile(file,basePath){const t=I18N[localStorage.getItem('lang')||'zh'];const url=basePath+encodeURIComponent(file.name);try{const r=await fetch(url,{method:'PUT',body:file});if(r.ok){location.reload();}else{alert(t.uploadFailed+': '+r.status);}}catch(err){alert(t.uploadFailed+': '+err);}}
''');
    }

    html.writeln('applyLang();');
    html.writeln('</script>');
    html.writeln('</body></html>');

    request.response
      ..statusCode = 200
      ..headers.contentType = ContentType.html
      ..headers.set('cache-control', 'no-store, no-cache, must-revalidate')
      ..write(html.toString());
    await request.response.close();
  }

  String _folderIcon() => '<svg width="16" height="16" viewBox="0 0 14 16" fill="rgba(3,47,98,0.5)"><path fill-rule="evenodd" d="M13 4H7V3c0-.66-.31-1-1-1H1c-.55 0-1 .45-1 1v10c0 .55.45 1 1 1h12c.55 0 1-.45 1-1V5c0-.55-.45-1-1-1zM6 4H1V3h5v1z"/></svg>';
  String _fileIcon() => '<svg width="16" height="16" viewBox="0 0 12 16" fill="rgba(3,47,98,0.5)"><path fill-rule="evenodd" d="M6 5H2V4h4v1zM2 8h7V7H2v1zm0 2h7V9H2v1zm0 2h7v-1H2v1zm10-7.5V14c0 .55-.45 1-1 1H1c-.55 0-1-.45-1-1V2c0-.55.45-1 1-1h7.5L12 4.5zM11 5L8 2H1v12h10V5z"/></svg>';
  String _deleteIcon() => '<svg width="14" height="14" viewBox="0 0 16 16" fill="currentColor"><path d="M6.854 7.146a.5.5 0 1 0-.708.708L7.293 9l-1.147 1.146a.5.5 0 0 0 .708.708L8 9.707l1.146 1.147a.5.5 0 0 0 .708-.708L8.707 9l1.147-1.146a.5.5 0 0 0-.708-.708L8 8.293 6.854 7.146z"/><path d="M14 14V4.5L9.5 0H4a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h8a2 2 0 0 0 2-2zM9.5 3A1.5 1.5 0 0 0 11 4.5h2V14a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V2a1 1 0 0 1 1-1h5.5v2z"/></svg>';
  String _editIcon() => '<svg width="14" height="14" viewBox="0 0 16 16" fill="currentColor"><path d="M12.146.146a.5.5 0 0 1 .708 0l3 3a.5.5 0 0 1 0 .708l-10 10a.5.5 0 0 1-.168.11l-5 2a.5.5 0 0 1-.65-.65l2-5a.5.5 0 0 1 .11-.168l10-10zM11.207 2.5 13.5 4.793 14.793 3.5 12.5 1.207 11.207 2.5zm1.586 3L10.5 3.207 4 9.707V10h.5a.5.5 0 0 1 .5.5v.5h.5a.5.5 0 0 1 .5.5v.5h.293l6.5-6.5zm-9.761 5.175-.106.106-1.528 3.821 3.821-1.528.106-.106A.5.5 0 0 1 5 12.5V12h-.5a.5.5 0 0 1-.5-.5V11h-.5a.5.5 0 0 1-.468-.325z"/></svg>';
  String _moveIcon() => '<svg width="14" height="14" viewBox="0 0 16 16" fill="currentColor"><path fill-rule="evenodd" d="M1.5 1.5A.5.5 0 0 0 1 2v4.8a2.5 2.5 0 0 0 2.5 2.5h9.793l-3.347 3.346a.5.5 0 0 0 .708.708l4.2-4.2a.5.5 0 0 0 0-.708l-4-4a.5.5 0 0 0-.708.708L13.293 8.3H3.5A1.5 1.5 0 0 1 2 6.8V2a.5.5 0 0 0-.5-.5z"/></svg>';
  String _previewIcon() => '<svg width="14" height="14" viewBox="0 0 16 16" fill="currentColor"><path d="M10.5 8a2.5 2.5 0 1 1-5 0 2.5 2.5 0 0 1 5 0z"/><path d="M0 8s3-5.5 8-5.5S16 8 16 8s-3 5.5-8 5.5S0 8 0 8zm8 3.5a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7z"/></svg>';
  String _eyeIcon() => '<svg width="14" height="14" viewBox="0 0 16 16" fill="currentColor"><path d="M10.5 8a2.5 2.5 0 1 1-5 0 2.5 2.5 0 0 1 5 0z"/><path d="M0 8s3-5.5 8-5.5S16 8 16 8s-3 5.5-8 5.5S0 8 0 8zm8 3.5a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7z"/></svg>';

  Future<void> _serveFile(HttpRequest request, String filePath) async {
    final file = File(filePath);
    final stat = await file.stat();
    final contentType = lookupMimeType(filePath) ?? 'application/octet-stream';
    final fileSize = stat.size;

    request.response.headers.set('accept-ranges', 'bytes');
    request.response.headers.set('content-type', contentType);

    final rangeHeader = request.headers.value('range');
    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      // Range request
      final rangeSpec = rangeHeader.substring(6);
      // Reject multi-range
      if (rangeSpec.contains(',')) {
        request.response.statusCode = 416;
        request.response.headers.set('content-range', 'bytes */$fileSize');
        await request.response.close();
        return;
      }

      int? start;
      int? end;
      if (rangeSpec.startsWith('-')) {
        // suffix range: -N means last N bytes
        final suffix = int.tryParse(rangeSpec.substring(1));
        if (suffix != null && suffix > 0) {
          start = fileSize - suffix;
          if (start < 0) start = 0;
          end = fileSize - 1;
        }
      } else if (rangeSpec.endsWith('-')) {
        // open-ended: A-
        start = int.tryParse(rangeSpec.substring(0, rangeSpec.length - 1));
        if (start != null) {
          if (start >= fileSize) {
            request.response.statusCode = 416;
            request.response.headers.set('content-range', 'bytes */$fileSize');
            await request.response.close();
            return;
          }
          end = fileSize - 1;
        }
      } else {
        final parts = rangeSpec.split('-');
        if (parts.length == 2) {
          start = int.tryParse(parts[0]);
          end = int.tryParse(parts[1]);
          if (start != null && end != null) {
            if (start >= fileSize) {
              request.response.statusCode = 416;
              request.response.headers.set('content-range', 'bytes */$fileSize');
              await request.response.close();
              return;
            }
            if (end >= fileSize) end = fileSize - 1;
          }
        }
      }

      if (start == null || end == null || start > end || start < 0) {
        request.response.statusCode = 416;
        request.response.headers.set('content-range', 'bytes */$fileSize');
        await request.response.close();
        return;
      }

      final length = end - start + 1;
      request.response.statusCode = 206;
      request.response.headers.set('content-range', 'bytes $start-$end/$fileSize');
      request.response.headers.set('content-length', '$length');
      request.response.headers.set('content-disposition', _buildContentDisposition(p.basename(filePath)));

      await request.response.addStream(file.openRead(start, end + 1));
      await request.response.close();
      return;
    }

    // Non-range request
    request.response.statusCode = 200;
    request.response.headers.set('content-length', '$fileSize');
    request.response.headers.set('content-disposition', _buildContentDisposition(p.basename(filePath)));

    await request.response.addStream(file.openRead());
    await request.response.close();
  }

  Future<void> _serveEditor(HttpRequest request, String filePath, String relativePath, SettingsState settings, String content) async {
    final name = p.basename(filePath);
    final ext = p.extension(name).toLowerCase().replaceFirst('.', '');
    final isMarkdown = ext == 'md';
    final html = StringBuffer();
    html.writeln('<!DOCTYPE html>');
    html.writeln('<html data-theme="auto"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Edit $name</title><style>');
    html.writeln(r'''
:root{--bg:#ffffff;--fg:#24292e;--muted:#656d76;--border:#d0d7de;--head-bg:#f6f8fa;--hover-bg:#f6f8fa;--accent:#0969da;--accent-hover:#0550ae;--editor-bg:#ffffff;--preview-bg:#ffffff}
[data-theme="dark"]{--bg:#0d1117;--fg:#c9d1d9;--muted:#8b949e;--border:#30363d;--head-bg:#161b22;--hover-bg:#21262d;--accent:#58a6ff;--accent-hover:#79c0ff;--editor-bg:#0d1117;--preview-bg:#0d1117}
html{font-family:system-ui,-apple-system,BlinkMacSystemFont,Roboto,Helvetica,Arial,sans-serif;line-height:1.5;color:var(--fg);background:var(--bg)}
body{margin:0;display:flex;flex-direction:column;height:100vh}
.head{display:flex;align-items:center;padding:.6em 1em;gap:10px;background:var(--head-bg);border-bottom:1px solid var(--border)}
.head span{flex:1;font-weight:600}
.btn{cursor:pointer;padding:6px 14px;border:1px solid var(--border);border-radius:6px;background:var(--head-bg);font-size:13px;color:var(--fg)}
.btn:hover{background:var(--hover-bg)}
.btn-primary{background:var(--accent);color:#fff;border-color:var(--accent)}
.btn-primary:hover{background:var(--accent-hover)}
.lang-select{padding:4px 8px;border:1px solid var(--border);border-radius:6px;background:var(--bg);font-size:13px;cursor:pointer;margin-left:auto;color:var(--fg)}
.toolbar{display:flex;gap:4px;padding:4px 1em;background:var(--head-bg);border-bottom:1px solid var(--border);flex-wrap:wrap}
.toolbar button{cursor:pointer;padding:4px 10px;border:1px solid var(--border);border-radius:4px;background:var(--head-bg);font-size:12px;color:var(--fg)}
.toolbar button:hover{background:var(--hover-bg)}
#editor{flex:1;border:none;outline:none;padding:1em;font-family:ui-monospace,SFMono-Regular,SF Mono,Menlo,Consolas,Liberation Mono,monospace;font-size:14px;line-height:1.5;resize:none;background:var(--editor-bg);color:var(--fg);display:block}
#preview{flex:1;padding:1em;overflow:auto;background:var(--preview-bg);display:none}
#preview h1,#preview h2,#preview h3,#preview h4,#preview h5,#preview h6{margin-top:0}
#preview pre{background:var(--head-bg);padding:1em;border-radius:6px;overflow:auto}
#preview code{background:var(--head-bg);padding:2px 4px;border-radius:3px}
#preview blockquote{border-left:3px solid var(--border);margin:0;padding-left:1em;color:var(--muted)}
#preview ul,#preview ol{margin:0;padding-left:1.5em}
#preview img{max-width:100%}
#preview table{border-collapse:collapse}
#preview th,#preview td{border:1px solid var(--border);padding:6px 10px}
#preview th{background:var(--head-bg)}
''');
    html.writeln('</style></head><body>');
    html.writeln('<div class="head"><span data-i18n="editTitle">编辑 ${_escapeHtml(name)}</span>');
    if (isMarkdown) {
      html.writeln('<button class="btn" onclick="togglePreview()" id="preview-btn" data-i18n="preview">预览</button>');
    }
    html.writeln('<button class="btn" onclick="history.back()" data-i18n="cancel">取消</button>');
    html.writeln('<button class="btn btn-primary" onclick="saveFile()" data-i18n="save">保存</button>');
    html.writeln('<select id="lang" class="lang-select" onchange="setLang(this.value)"><option value="zh">中文</option><option value="en">English</option></select>');
    html.writeln('</div>');

    if (isMarkdown) {
      html.writeln('<div class="toolbar">');
      html.writeln('<button onclick="insertText(\'# \')" title="H1">H1</button>');
      html.writeln('<button onclick="insertText(\'## \')" title="H2">H2</button>');
      html.writeln('<button onclick="insertText(\'### \')" title="H3">H3</button>');
      html.writeln('<button onclick="wrapText(\'**\',\'**\')" title="Bold"><b>B</b></button>');
      html.writeln('<button onclick="wrapText(\'*\',\'*\')" title="Italic"><i>I</i></button>');
      html.writeln('<button onclick="insertText(\'> \')" title="Quote">&quot;</button>');
      html.writeln('<button onclick="insertText(\'- \')" title="List">&#8226;</button>');
      html.writeln('<button onclick="insertText(\'1. \')" title="Ordered List">1.</button>');
      html.writeln('<button onclick="wrapText(\'`\',\'`\')" title="Code">&lt;/&gt;</button>');
      html.writeln('<button onclick="insertText(\'\`\`\`\n\',\'\n\`\`\`\')" title="Code Block">{}</button>');
      html.writeln('<button onclick="wrapText(\'[\',\'](url)\')" title="Link">&#128279;</button>');
      html.writeln('<button onclick="wrapText(\'![alt](\',\')\')" title="Image">&#128444;</button>');
      html.writeln('<button onclick="insertText(\'---\n\')" title="HR">&#8212;</button>');
      html.writeln('</div>');
    }

    html.writeln('<textarea id="editor">${_escapeHtml(content)}</textarea>');
    if (isMarkdown) {
      html.writeln('<div id="preview"></div>');
    }
    html.writeln('<script>');
    html.writeln(r'''
const I18N={zh:{editTitle:'编辑',save:'保存',cancel:'取消',saveFailed:'保存失败',preview:'预览',edit:'编辑'},en:{editTitle:'Edit',save:'Save',cancel:'Cancel',saveFailed:'Save failed',preview:'Preview',edit:'Edit'}};
function applyLang(){const lang=localStorage.getItem('lang')||'zh';const t=I18N[lang];document.querySelectorAll('[data-i18n]').forEach(el=>{const key=el.dataset.i18n;if(t[key])el.textContent=t[key];});document.getElementById('lang').value=lang;}
function setLang(lang){localStorage.setItem('lang',lang);applyLang();}
async function saveFile(){const t=I18N[localStorage.getItem('lang')||'zh'];const text=document.getElementById('editor').value;try{const r=await fetch(location.pathname,{method:'PUT',body:text});if(r.ok){history.back();}else{alert(t.saveFailed+': '+r.status);}}catch(err){alert(t.saveFailed+': '+err);}}
function insertText(before,after){after=after||'';const el=document.getElementById('editor');const s=el.selectionStart;const e=el.selectionEnd;const v=el.value;el.value=v.substring(0,s)+before+v.substring(s,e)+after+v.substring(e);el.selectionStart=s+before.length;el.selectionEnd=e+before.length;el.focus();updatePreview();}
function wrapText(before,after){const el=document.getElementById('editor');const s=el.selectionStart;const e=el.selectionEnd;const v=el.value;const sel=v.substring(s,e)||'text';el.value=v.substring(0,s)+before+sel+after+v.substring(e);el.selectionStart=s+before.length;el.selectionEnd=s+before.length+sel.length;el.focus();updatePreview();}
function applyTheme(){const theme=localStorage.getItem('theme')||'auto';const root=document.documentElement;if(theme==='dark')root.dataset.theme='dark';else if(theme==='light')root.dataset.theme='light';else root.dataset.theme=window.matchMedia('(prefers-color-scheme:dark)').matches?'dark':'light';}
applyTheme();
''');
    if (isMarkdown) {
      html.writeln(r'''
function togglePreview(){const ed=document.getElementById('editor');const pv=document.getElementById('preview');const btn=document.getElementById('preview-btn');const t=I18N[localStorage.getItem('lang')||'zh'];if(pv.style.display==='block'){pv.style.display='none';ed.style.display='block';btn.textContent=t.preview||'Preview';}else{pv.style.display='block';ed.style.display='none';btn.textContent=t.edit||'Edit';updatePreview();}}
function updatePreview(){const pv=document.getElementById('preview');const text=document.getElementById('editor').value;pv.innerHTML=renderMarkdown(text);}
function renderMarkdown(text){return text.split('\n\n').map(block=>{block=block.trim();if(block.startsWith('# '))return'<h1>'+renderInline(block.substring(2))+'</h1>';if(block.startsWith('## '))return'<h2>'+renderInline(block.substring(3))+'</h2>';if(block.startsWith('### '))return'<h3>'+renderInline(block.substring(4))+'</h3>';if(block.startsWith('#### '))return'<h4>'+renderInline(block.substring(5))+'</h4>';if(block.startsWith('##### '))return'<h5>'+renderInline(block.substring(6))+'</h5>';if(block.startsWith('###### '))return'<h6>'+renderInline(block.substring(7))+'</h6>';if(block.startsWith('```')){const lines=block.split('\n');lines.shift();if(lines[lines.length-1]==='```')lines.pop();return'<pre><code>'+escapeHtml(lines.join('\n'))+'</code></pre>';}if(block.startsWith('> ')){return'<blockquote>'+renderInline(block.substring(2))+'</blockquote>';}if(block.startsWith('- ')||block.startsWith('* ')){return'<ul>'+block.split('\n').map(l=>'<li>'+renderInline(l.replace(/^[*\-]\s*/,''))+'</li>').join('')+'</ul>';}if(/^\d+\.\s/.test(block)){return'<ol>'+block.split('\n').map(l=>'<li>'+renderInline(l.replace(/^\d+\.\s*/,''))+'</li>').join('')+'</ol>';}if(block.startsWith('---')||block.startsWith('***')||block.startsWith('___'))return'<hr>';if(/^\|/.test(block)){const rows=block.split('\n').filter(r=>r.trim());if(rows.length<1)return block;const cells=rows.map(r=>r.split('|').filter(c=>c.trim()!=='').map(c=>c.trim()));if(cells.length<1)return block;let html='<table><thead><tr>'+cells[0].map(c=>'<th>'+renderInline(c)+'</th>').join('')+'</tr></thead><tbody>';for(let i=1;i<cells.length;i++){if(cells[i].every(c=>/^[-:]+$/.test(c)))continue;html+='<tr>'+cells[i].map(c=>'<td>'+renderInline(c)+'</td>').join('')+'</tr>';}return html+'</tbody></table>';}return'<p>'+renderInline(block)+'</p>';}).join('');}
function renderInline(text){return text.replace(/\*\*(.+?)\*\*/g,'<strong>$1</strong>').replace(/\*(.+?)\*/g,'<em>$1</em>').replace(/`(.+?)`/g,'<code>$1</code>').replace(/\[([^\]]+)\]\(([^)]+)\)/g,'<a href="$2">$1</a>').replace(/!\[([^\]]*)\]\(([^)]+)\)/g,'<img src="$2" alt="$1">').replace(/~~(.+?)~~/g,'<del>$1</del>');}
function escapeHtml(t){return t.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');}
''');
    }
    html.writeln('applyLang();');
    html.writeln('</script></body></html>');

    request.response
      ..statusCode = 200
      ..headers.contentType = ContentType.html
      ..headers.set('cache-control', 'no-store, no-cache, must-revalidate')
      ..write(html.toString());
    await request.response.close();
  }

  Future<void> _handleZipDownload(HttpRequest request, String dirPath, String relativePath, SettingsState settings) async {
    if (!settings.dufsAllowArchive) {
      await request.respondJson(403, message: 'Archive download not allowed.');
      return;
    }

    final zipName = '${p.basename(dirPath)}.zip';
    final tempFile = File(p.join(Directory.systemTemp.path, 'localsend_zip_${DateTime.now().millisecondsSinceEpoch}.zip'));

    try {
      final encoder = ZipFileEncoder();
      encoder.create(tempFile.path);
      await encoder.addDirectory(Directory(dirPath));
      encoder.closeSync();

      final stat = await tempFile.stat();
      request.response
        ..statusCode = 200
        ..headers.set('content-type', 'application/zip')
        ..headers.set('content-length', '${stat.size}')
        ..headers.set('content-disposition', _buildContentDisposition(zipName, type: 'attachment'));

      await request.response.addStream(tempFile.openRead());
      await request.response.close();
    } catch (e, stack) {
      _logger.warning('Archive error', e, stack);
      await request.respondJson(500, message: 'Failed to create archive.');
    } finally {
      try { await tempFile.delete(); } catch (_) {}
    }
  }

  Future<void> _handleZipSelectionDownload(HttpRequest request, String fileSystemPath, String relativePath, SettingsState settings) async {
    if (!settings.dufsAllowArchive) {
      await request.respondJson(403, message: 'Archive download not allowed.');
      return;
    }

    List<int> bodyBytes;
    try {
      bodyBytes = await request.fold<List<int>>([], (p, e) => p..addAll(e));
    } catch (_) {
      await request.respondJson(400, message: 'Failed to read request body');
      return;
    }

    final Map<String, dynamic> json;
    try {
      json = jsonDecode(utf8.decode(bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      await request.respondJson(400, message: 'Invalid JSON body');
      return;
    }

    final items = json['items'];
    if (items is! List || items.isEmpty) {
      await request.respondJson(400, message: 'Empty selection');
      return;
    }

    final root = _resolveRoot(settings.dufsRootPath);
    final selectedPaths = <String>[];
    for (final item in items) {
      if (item is! String) continue;
      if (item.contains('..')) {
        await request.respondJson(400, message: 'Invalid path');
        return;
      }
      final itemPath = p.join(fileSystemPath, item);
      if (!p.isWithin(root, itemPath) && itemPath != root) {
        await request.respondJson(400, message: 'Invalid path');
        return;
      }
      selectedPaths.add(itemPath);
    }

    final tempFile = File(p.join(Directory.systemTemp.path, 'localsend_zip_${DateTime.now().millisecondsSinceEpoch}.zip'));

    try {
      final encoder = ZipFileEncoder();
      encoder.create(tempFile.path);

      for (final itemPath in selectedPaths) {
        final entity = FileSystemEntity.typeSync(itemPath, followLinks: false);
        if (entity == FileSystemEntityType.directory) {
          await encoder.addDirectory(Directory(itemPath));
        } else if (entity == FileSystemEntityType.file) {
          await encoder.addFile(File(itemPath));
        }
      }

      encoder.closeSync();

      final stat = await tempFile.stat();
      request.response
        ..statusCode = 200
        ..headers.set('content-type', 'application/zip')
        ..headers.set('content-length', '${stat.size}')
        ..headers.set('content-disposition', _buildContentDisposition('${p.basename(fileSystemPath)}-selection.zip', type: 'attachment'));

      await request.response.addStream(tempFile.openRead());
      await request.response.close();
    } catch (e, stack) {
      _logger.warning('Archive selection error', e, stack);
      await request.respondJson(500, message: 'Failed to create archive.');
    } finally {
      try { await tempFile.delete(); } catch (_) {}
    }
  }

  Future<void> _handleMkdir(HttpRequest request, String fileSystemPath, SettingsState settings) async {
    final name = request.uri.queryParameters['name'];
    if (name == null || name.isEmpty || name.contains('/') || name.contains('\\') || name.contains('..')) {
      await request.respondJson(400, message: 'Invalid folder name');
      return;
    }
    if (_isHidden(name, settings)) {
      await request.respondJson(403, message: 'Forbidden folder name');
      return;
    }
    final targetPath = p.join(fileSystemPath, name);
    await Directory(targetPath).create();
    _logger.info('Created directory: $targetPath');
    await request.respondJson(200, message: 'Created');
  }

  Future<void> _handleMove(HttpRequest request, String fileSystemPath, SettingsState settings) async {
    final dest = request.uri.queryParameters['dest'];
    if (dest == null || dest.isEmpty || dest.contains('..')) {
      await request.respondJson(400, message: 'Invalid destination');
      return;
    }
    final root = _resolveRoot(settings.dufsRootPath);
    final movePath = Uri.decodeComponent(request.uri.path);
    final relativePath = _getRelativePath(movePath);
    final parentDir = p.dirname(relativePath);
    final destRelative = parentDir == '.' ? dest : '$parentDir/$dest';
    final targetPath = p.join(root, destRelative);

    if (!p.isWithin(root, targetPath) && targetPath != root) {
      await request.respondJson(403, message: 'Forbidden');
      return;
    }

    final entity = FileSystemEntity.typeSync(fileSystemPath, followLinks: false);
    if (entity == FileSystemEntityType.notFound) {
      await request.respondJson(404, message: 'Not found');
      return;
    }

    if (entity == FileSystemEntityType.directory) {
      await Directory(fileSystemPath).rename(targetPath);
    } else {
      await File(fileSystemPath).rename(targetPath);
    }
    _logger.info('Moved: $fileSystemPath -> $targetPath');
    await request.respondJson(200, message: 'Moved');
  }

  Future<void> _handleUpload(HttpRequest request, String fileSystemPath, SettingsState settings) async {
    final contentType = request.headers.contentType;
    if (contentType == null || contentType.primaryType != 'multipart') {
      await request.respondJson(400, message: 'Expected multipart/form-data');
      return;
    }

    final boundary = contentType.parameters['boundary'];
    if (boundary == null) {
      await request.respondJson(400, message: 'Missing boundary');
      return;
    }

    final transformer = MimeMultipartTransformer(boundary);
    await for (final part in request.cast<List<int>>().transform(transformer)) {
      final disposition = part.headers['content-disposition'];
      if (disposition == null) continue;

      final filenameMatch = RegExp(r'filename="([^"]+)"').firstMatch(disposition);
      if (filenameMatch == null) continue;

      final filename = filenameMatch.group(1)!;
      if (_isHidden(filename, settings)) continue;

      final targetPath = p.join(fileSystemPath, filename);
      await _streamToFile(part, targetPath);
      _logger.info('Uploaded: $targetPath');
    }

    await request.respondJson(200, message: 'Upload successful');
  }

  Future<void> _handlePut(HttpRequest request, String fileSystemPath) async {
    await _streamToFile(request, fileSystemPath);
    _logger.info('PUT: $fileSystemPath');
    await request.respondJson(200, message: 'Created');
  }

  Future<void> _handlePatch(HttpRequest request, String fileSystemPath) async {
    final updateRange = request.headers.value('x-update-range');
    if (updateRange == null || updateRange.toLowerCase() != 'append') {
      await request.respondJson(400, message: 'Missing or invalid X-Update-Range header');
      return;
    }

    await _streamToFile(request, fileSystemPath, append: true);
    _logger.info('PATCH append: $fileSystemPath');
    await request.respondJson(200, message: 'Appended');
  }

  Future<void> _handleHead(HttpRequest request, String fileSystemPath) async {
    final entity = FileSystemEntity.typeSync(fileSystemPath, followLinks: false);
    if (entity == FileSystemEntityType.notFound) {
      request.response.statusCode = 404;
      await request.response.close();
      return;
    }

    if (entity == FileSystemEntityType.file) {
      final stat = await File(fileSystemPath).stat();
      final contentType = lookupMimeType(fileSystemPath) ?? 'application/octet-stream';
      request.response.statusCode = 200;
      request.response.headers.set('content-type', contentType);
      request.response.headers.set('content-length', '${stat.size}');
      request.response.headers.set('accept-ranges', 'bytes');
    } else {
      request.response.statusCode = 200;
    }
    await request.response.close();
  }

  Future<void> _handleDelete(HttpRequest request, String fileSystemPath) async {
    final entity = FileSystemEntity.typeSync(fileSystemPath, followLinks: false);
    if (entity == FileSystemEntityType.notFound) {
      await request.respondJson(404, message: 'Not found');
      return;
    }

    if (entity == FileSystemEntityType.directory) {
      await Directory(fileSystemPath).delete(recursive: true);
    } else {
      await File(fileSystemPath).delete();
    }
    _logger.info('Deleted: $fileSystemPath');
    await request.respondJson(200, message: 'Deleted');
  }

  Future<void> _handleSearch(HttpRequest request, String root, String relativePath, SettingsState settings) async {
    if (!settings.dufsAllowSearch) {
      await request.respondJson(403, message: 'Search not allowed.');
      return;
    }

    final query = request.uri.queryParameters['search'] ?? '';
    final queryLower = query.toLowerCase();
    final matches = <FileSystemEntity>[];
    if (queryLower.isNotEmpty) {
      final dir = Directory(p.join(root, relativePath));
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        final name = p.basename(entity.path);
        if (_isHidden(name, settings)) continue;
        if (name.toLowerCase().contains(queryLower)) {
          matches.add(entity);
        }
      }
    }
    matches.sort((a, b) {
      final aDir = a is Directory;
      final bDir = b is Directory;
      if (aDir != bDir) return aDir ? -1 : 1;
      return p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase());
    });

    await _renderSearchResults(request, root, relativePath, settings, query, matches);
  }

  Future<void> _renderSearchResults(
    HttpRequest request,
    String root,
    String relativePath,
    SettingsState settings,
    String query,
    List<FileSystemEntity> matches,
  ) async {
    final html = StringBuffer();
    html.writeln('<!DOCTYPE html>');
    html.writeln('<html data-theme="auto"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Search: ${_escapeHtml(query)}</title><style>');
    html.writeln(r'''
:root{--bg:#ffffff;--fg:#24292e;--muted:#656d76;--border:#d0d7de;--head-bg:#f6f8fa;--hover-bg:#f6f8fa;--accent:#0969da;--accent-hover:#0550ae;--btn-bg:#f6f8fa}
[data-theme="dark"]{--bg:#0d1117;--fg:#c9d1d9;--muted:#8b949e;--border:#30363d;--head-bg:#161b22;--hover-bg:#21262d;--accent:#58a6ff;--accent-hover:#79c0ff;--btn-bg:#21262d}
html{font-family:system-ui,-apple-system,BlinkMacSystemFont,Roboto,Helvetica,Arial,sans-serif;line-height:1.5;color:var(--fg);background:var(--bg)}
body{margin:0;min-width:320px}
.head{display:flex;flex-wrap:wrap;align-items:center;padding:.6em 1em;gap:10px;background:var(--head-bg);border-bottom:1px solid var(--border);position:sticky;top:0;z-index:10}
.device-name{display:flex;align-items:center;gap:6px;font-weight:600;color:var(--accent);font-size:1.05em;padding-right:8px;border-right:1px solid var(--border);margin-right:2px}
.device-name svg{flex:none}
.breadcrumb{font-size:1.15em;word-break:break-all;flex:1}
.breadcrumb a{color:var(--accent);text-decoration:none}
.breadcrumb a:hover{text-decoration:underline}
.breadcrumb .sep{color:var(--muted);padding:0 .3em}
.tools{display:flex;gap:8px;align-items:center}
.btn{cursor:pointer;padding:4px 10px;border:1px solid var(--border);border-radius:6px;background:var(--btn-bg);font-size:13px;display:inline-flex;align-items:center;gap:4px;text-decoration:none;color:var(--fg)}
.btn:hover{background:var(--hover-bg)}
.btn-icon{padding:6px;width:32px;height:32px;justify-content:center}
.btn-icon svg{display:block}
.searchbar{display:flex;align-items:center;border:1px solid var(--border);border-radius:6px;background:var(--bg);padding:2px 8px;width:240px}
.searchbar input{border:none;outline:none;background:transparent;flex:1;font-size:13px;color:var(--fg)}
.lang-select{padding:4px 8px;border:1px solid var(--border);border-radius:6px;background:var(--bg);font-size:13px;cursor:pointer;color:var(--fg)}
.summary{padding:14px 1em 8px;color:var(--muted);font-size:14px}
.summary b{color:var(--fg)}
.main{padding:0 1em 24px}
table{width:100%;border-collapse:collapse;margin-top:8px}
th,td{text-align:left;padding:8px 10px;border-bottom:1px solid var(--border);white-space:nowrap}
th{font-weight:600;color:var(--muted);font-size:12px}
tbody tr:hover{background:var(--hover-bg)}
.path-name{display:flex;align-items:center;gap:6px;max-width:calc(100vw - 360px);min-width:160px}
.path-name a{color:var(--accent);text-decoration:none;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.path-name a:hover{text-decoration:underline}
.dir-col{color:var(--muted);max-width:280px;overflow:hidden;text-overflow:ellipsis}
.dir-col a{color:var(--muted);text-decoration:none}
.dir-col a:hover{color:var(--accent);text-decoration:underline}
.size{text-align:right;width:80px;color:var(--muted)}
.mtime{width:140px;color:var(--muted)}
.empty{color:var(--muted);font-style:italic;padding:20px 0}
svg{vertical-align:text-bottom}
''');
    html.writeln('</style></head><body>');

    html.writeln('<div class="head">');
    final alias = settings.alias;
    if (alias.isNotEmpty) {
      html.writeln('<div class="device-name" title="${_escapeHtml(alias)}">');
      html.writeln('<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M4.75 1A1.75 1.75 0 0 0 3 2.75v10.5c0 .966.784 1.75 1.75 1.75h6.5A1.75 1.75 0 0 0 13 13.25V2.75A1.75 1.75 0 0 0 11.25 1h-6.5zM4.5 2.75a.25.25 0 0 1 .25-.25h6.5a.25.25 0 0 1 .25.25v10.5a.25.25 0 0 1-.25.25h-6.5a.25.25 0 0 1-.25-.25V2.75zM8 12a.75.75 0 1 0 0 1.5A.75.75 0 0 0 8 12z"/></svg>');
      html.writeln('<span>${_escapeHtml(alias)}</span>');
      html.writeln('</div>');
    }

    final backHref = relativePath.isEmpty ? '/fs/' : '/fs/$relativePath/';
    html.writeln('<div class="breadcrumb">');
    html.writeln('<a href="$backHref">← <span data-i18n="back">返回</span></a>');
    html.writeln('<span class="sep">/</span>');
    html.writeln('<span data-i18n="searchResults">搜索结果</span>');
    html.writeln('</div>');

    html.writeln('<div class="tools">');
    html.writeln('<form class="searchbar" onsubmit="doSearch(event)">');
    html.writeln('<svg width="14" height="14" viewBox="0 0 16 16" fill="currentColor"><path d="M11.742 10.344a6.5 6.5 0 1 0-1.397 1.398h-.001c.03.04.062.078.098.115l3.85 3.85a1 1 0 0 0 1.415-1.414l-3.85-3.85a1.007 1.007 0 0 0-.115-.1zM12 6.5a5.5 5.5 0 1 1-11 0 5.5 5.5 0 0 1 11 0z"/></svg>');
    html.writeln('<input id="search" type="text" data-i18n-placeholder="searchPlaceholder" placeholder="搜索..." autocomplete="off" value="${_escapeHtml(query)}">');
    html.writeln('</form>');
    html.writeln('<button class="btn btn-icon" onclick="toggleTheme()" title="Toggle theme" id="theme-btn" aria-label="Toggle theme"><svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M8 11a3 3 0 1 1 0-6 3 3 0 0 1 0 6zm0 1a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM8 0a.5.5 0 0 1 .5.5v2a.5.5 0 0 1-1 0v-2A.5.5 0 0 1 8 0zm0 13a.5.5 0 0 1 .5.5v2a.5.5 0 0 1-1 0v-2A.5.5 0 0 1 8 13zm8-5a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1 0-1h2a.5.5 0 0 1 .5.5zM3 8a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1 0-1h2A.5.5 0 0 1 3 8zm10.657-5.657a.5.5 0 0 1 0 .707l-1.414 1.415a.5.5 0 1 1-.707-.708l1.414-1.414a.5.5 0 0 1 .707 0zm-9.193 9.193a.5.5 0 0 1 0 .707L3.05 13.657a.5.5 0 0 1-.707-.707l1.414-1.414a.5.5 0 0 1 .707 0zm9.193 2.121a.5.5 0 0 1-.707 0l-1.414-1.414a.5.5 0 0 1 .707-.707l1.414 1.414a.5.5 0 0 1 0 .707zM4.464 4.465a.5.5 0 0 1-.707 0L2.343 3.05a.5.5 0 1 1 .707-.707l1.414 1.414a.5.5 0 0 1 0 .708z"/></svg></button>');
    html.writeln('<select id="lang" class="lang-select" onchange="setLang(this.value)"><option value="zh">中文</option><option value="en">English</option></select>');
    html.writeln('</div></div>');

    html.writeln('<div class="summary">');
    html.writeln('<span data-i18n="searchKeyword">关键字</span>: <b>${_escapeHtml(query)}</b> · ');
    html.writeln('<span data-i18n="searchCount">共</span> <b>${matches.length}</b> <span data-i18n="searchItems">项</span>');
    html.writeln('</div>');

    html.writeln('<div class="main">');
    if (matches.isEmpty) {
      html.writeln('<div class="empty" data-i18n="searchEmpty">没有找到匹配的文件</div>');
    } else {
      html.writeln('<table><thead><tr><th data-i18n="name">名称</th><th data-i18n="location">位置</th><th class="size" data-i18n="size">大小</th><th class="mtime" data-i18n="modified">修改时间</th></tr></thead><tbody>');
      for (final e in matches) {
        final isDir = e is Directory;
        final stat = await e.stat();
        final name = p.basename(e.path);
        final size = isDir ? '-' : _formatSize(stat.size);
        final modified = stat.modified.toIso8601String().substring(0, 19).replaceAll('T', ' ');
        final rel = p.relative(e.path, from: root).replaceAll('\\', '/');
        final url = '/fs/$rel${isDir ? '/' : ''}';
        final parentRel = p.dirname(rel).replaceAll('\\', '/');
        final parentDisplay = (parentRel == '.' || parentRel.isEmpty) ? '/' : '/$parentRel';
        final parentHref = (parentRel == '.' || parentRel.isEmpty) ? '/fs/' : '/fs/$parentRel/';
        html.writeln('<tr>');
        html.writeln('<td><div class="path-name">${isDir ? _folderIcon() : _fileIcon()}<a href="$url"${isDir ? '' : ' download="${_escapeHtml(name)}"'}>${_escapeHtml(name)}</a></div></td>');
        html.writeln('<td class="dir-col"><a href="$parentHref" title="${_escapeHtml(parentDisplay)}">${_escapeHtml(parentDisplay)}</a></td>');
        html.writeln('<td class="size">$size</td>');
        html.writeln('<td class="mtime">$modified</td>');
        html.writeln('</tr>');
      }
      html.writeln('</tbody></table>');
    }
    html.writeln('</div>');

    html.writeln('<script>');
    html.writeln(r'''
const I18N={
zh:{back:'返回',searchResults:'搜索结果',searchKeyword:'关键字',searchCount:'共',searchItems:'项',searchEmpty:'没有找到匹配的文件',searchPlaceholder:'搜索...',name:'名称',location:'位置',size:'大小',modified:'修改时间'},
en:{back:'Back',searchResults:'Search results',searchKeyword:'Keyword',searchCount:'Total',searchItems:'items',searchEmpty:'No files found',searchPlaceholder:'Search...',name:'Name',location:'Location',size:'Size',modified:'Modified'}
};
function applyLang(){const lang=localStorage.getItem('lang')||'zh';const t=I18N[lang];document.querySelectorAll('[data-i18n]').forEach(el=>{const key=el.dataset.i18n;if(t[key])el.textContent=t[key];});document.querySelectorAll('[data-i18n-placeholder]').forEach(el=>{const key=el.dataset.i18nPlaceholder;if(t[key])el.placeholder=t[key];});document.getElementById('lang').value=lang;}
function setLang(lang){localStorage.setItem('lang',lang);applyLang();}
function doSearch(e){e.preventDefault();var q=document.getElementById('search').value.trim();if(q)location.href='?search='+encodeURIComponent(q);else history.back();}
function applyTheme(){const stored=localStorage.getItem('theme');const isDark=stored?stored==='dark':window.matchMedia('(prefers-color-scheme:dark)').matches;document.documentElement.dataset.theme=isDark?'dark':'light';const btn=document.getElementById('theme-btn');if(btn)btn.innerHTML=isDark?'<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M6 .278a.77.77 0 0 1 .08.858 7.2 7.2 0 0 0-.878 3.46c0 4.021 3.278 7.277 7.318 7.277.527 0 1.04-.055 1.533-.16a.78.78 0 0 1 .81.316.73.73 0 0 1-.031.893A8.35 8.35 0 0 1 8.344 16C3.734 16 0 12.286 0 7.71 0 4.266 2.114 1.312 5.124.06A.75.75 0 0 1 6 .278z"/></svg>':'<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M8 11a3 3 0 1 1 0-6 3 3 0 0 1 0 6zm0 1a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM8 0a.5.5 0 0 1 .5.5v2a.5.5 0 0 1-1 0v-2A.5.5 0 0 1 8 0zm0 13a.5.5 0 0 1 .5.5v2a.5.5 0 0 1-1 0v-2A.5.5 0 0 1 8 13zm8-5a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1 0-1h2a.5.5 0 0 1 .5.5zM3 8a.5.5 0 0 1-.5.5h-2a.5.5 0 0 1 0-1h2A.5.5 0 0 1 3 8zm10.657-5.657a.5.5 0 0 1 0 .707l-1.414 1.415a.5.5 0 1 1-.707-.708l1.414-1.414a.5.5 0 0 1 .707 0zm-9.193 9.193a.5.5 0 0 1 0 .707L3.05 13.657a.5.5 0 0 1-.707-.707l1.414-1.414a.5.5 0 0 1 .707 0zm9.193 2.121a.5.5 0 0 1-.707 0l-1.414-1.414a.5.5 0 0 1 .707-.707l1.414 1.414a.5.5 0 0 1 0 .707zM4.464 4.465a.5.5 0 0 1-.707 0L2.343 3.05a.5.5 0 1 1 .707-.707l1.414 1.414a.5.5 0 0 1 0 .708z"/></svg>';}
function toggleTheme(){const cur=document.documentElement.dataset.theme==='dark';localStorage.setItem('theme',cur?'light':'dark');applyTheme();}
applyTheme();applyLang();
''');
    html.writeln('</script>');
    html.writeln('</body></html>');

    request.response
      ..statusCode = 200
      ..headers.contentType = ContentType.html
      ..headers.set('cache-control', 'no-store, no-cache, must-revalidate')
      ..write(html.toString());
    await request.response.close();
  }

  Future<void> _handleListDevices(HttpRequest request) async {
    final scan = request.uri.queryParameters['scan'] == '1';
    if (scan) {
      // Fire and forget — don't block the response. The web client polls
      // a few times so newly discovered devices appear as they come in.
      unawaited(() async {
        try {
          await server.ref.global.dispatchAsync(StartSmartScan(forceLegacy: true));
        } catch (e, st) {
          _logger.warning('Scan dispatch failed', e, st);
        }
      }());
    }
    final state = server.ref.read(nearbyDevicesProvider);
    final list = state.devices.values.where((d) => d.ip != null && d.ip!.isNotEmpty).map((d) {
      return {
        'alias': d.alias,
        'ip': d.ip,
        'port': d.port,
        'https': d.https,
        'deviceModel': d.deviceModel,
        'deviceType': d.deviceType.name,
        'fingerprint': d.fingerprint,
      };
    }).toList();
    await request.respondJson(200, body: {'devices': list, 'scanning': scan});
  }

  Future<void> _handleSend(HttpRequest request, String currentDirFs, SettingsState settings) async {
    final bodyBytes = await request.fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk));
    Map<String, dynamic> payload;
    try {
      payload = jsonDecode(utf8.decode(bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      await request.respondJson(400, message: 'Invalid JSON body');
      return;
    }

    final fingerprint = payload['fingerprint'] as String?;
    final items = (payload['items'] as List?)?.cast<dynamic>().map((e) => e.toString()).toList();
    if (fingerprint == null || fingerprint.isEmpty) {
      await request.respondJson(400, message: 'Missing fingerprint');
      return;
    }
    if (items == null || items.isEmpty) {
      await request.respondJson(400, message: 'No items selected');
      return;
    }

    final root = _resolveRoot(settings.dufsRootPath);
    final files = <File>[];
    for (final item in items) {
      if (item.isEmpty || item.contains('..')) {
        await request.respondJson(400, message: 'Invalid path: $item');
        return;
      }
      final abs = p.normalize(p.join(currentDirFs, item));
      if (!p.isWithin(root, abs) && p.normalize(abs) != p.normalize(root)) {
        await request.respondJson(400, message: 'Path outside root: $item');
        return;
      }
      final type = FileSystemEntity.typeSync(abs, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        await request.respondJson(404, message: 'Not found: $item');
        return;
      }
      if (type != FileSystemEntityType.file) {
        await request.respondJson(400, message: 'Directories are not supported yet');
        return;
      }
      files.add(File(abs));
    }

    final nearby = server.ref.read(nearbyDevicesProvider);
    final matches = nearby.devices.values.where((d) => d.fingerprint == fingerprint && d.ip != null).toList();
    if (matches.isEmpty) {
      await request.respondJson(404, message: 'Device not found or offline');
      return;
    }
    final target = matches.first;

    final crossFiles = <CrossFile>[];
    final fileIds = <String, String>{}; // name -> id (file ids assigned by startSession)
    for (final f in files) {
      crossFiles.add(await CrossFileConverters.convertFile(f));
    }

    final sendSessionId = const Uuid().v4();
    unawaited(
      server.ref.notifier(sendProvider).startSession(
            target: target,
            files: crossFiles,
            background: true,
            externalSessionId: sendSessionId,
          ),
    );

    await request.respondJson(202, body: {
      'ok': true,
      'count': crossFiles.length,
      'sessionId': sendSessionId,
    });
  }

  Future<void> _handleSendProgress(HttpRequest request) async {
    final sessionId = request.uri.queryParameters['sessionId'];
    if (sessionId == null || sessionId.isEmpty) {
      await request.respondJson(400, message: 'Missing sessionId');
      return;
    }
    final sessions = server.ref.read(sendProvider);
    final session = sessions[sessionId];
    if (session == null) {
      // Either finished and removed (success), or never existed.
      await request.respondJson(200, body: {
        'status': 'finished',
        'totalProgress': 1.0,
        'files': <Map<String, dynamic>>[],
      });
      return;
    }
    final progressNotifier = server.ref.read(progressProvider);
    final files = session.files.values.map((sf) {
      final progress = progressNotifier.getProgress(sessionId: sessionId, fileId: sf.file.id);
      return {
        'id': sf.file.id,
        'name': sf.file.fileName,
        'size': sf.file.size,
        'status': sf.status.name,
        'progress': progress,
        'error': sf.errorMessage,
      };
    }).toList();
    final total = files.fold<double>(0, (a, f) => a + ((f['progress'] as num).toDouble()));
    final totalProgress = files.isEmpty ? 0.0 : total / files.length;
    await request.respondJson(200, body: {
      'status': session.status.name,
      'totalProgress': totalProgress,
      'files': files,
      'errorMessage': session.errorMessage,
    });
  }

  String? _getPreviewType(String filePath) {
    final ext = p.extension(filePath).toLowerCase().replaceFirst('.', '');
    const imageExts = {'jpg', 'jpeg', 'png', 'gif', 'bmp', 'tif', 'tiff', 'svg', 'ico', 'webp'};
    const videoExts = {'mp4', 'avi', 'mov', 'wmv', 'flv', 'mkv', 'rmvb', 'webm'};
    const audioExts = {'mp3', 'wav', 'wma', 'aac', 'flac', 'ogg'};
    const markdownExts = {'md', 'markdown'};
    if (imageExts.contains(ext)) return 'image';
    if (videoExts.contains(ext)) return 'video';
    if (audioExts.contains(ext)) return 'audio';
    if (ext == 'pdf') return 'pdf';
    if (markdownExts.contains(ext)) return 'markdown';
    if (ext == 'txt') return 'txt';
    return null;
  }

  Future<void> _servePreview(HttpRequest request, String filePath, String relativePath, String previewType) async {
    final name = p.basename(filePath);
    final url = '/fs/$relativePath';
    final html = StringBuffer();
    html.writeln('<!DOCTYPE html>');
    html.writeln('<html data-theme="auto"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Preview: $name</title><style>');
    html.writeln(r'''
:root{--bg:#ffffff;--fg:#24292e;--muted:#656d76;--border:#d0d7de;--head-bg:#f6f8fa}
[data-theme="dark"]{--bg:#0d1117;--fg:#c9d1d9;--muted:#8b949e;--border:#30363d;--head-bg:#161b22}
html{font-family:system-ui,-apple-system,BlinkMacSystemFont,Roboto,Helvetica,Arial,sans-serif;line-height:1.5;color:var(--fg);background:var(--bg)}
body{margin:0;min-height:100vh;display:flex;flex-direction:column}
.head{display:flex;align-items:center;padding:.6em 1em;gap:10px;background:var(--head-bg);border-bottom:1px solid var(--border)}
.head span{flex:1;font-weight:600}
.btn{cursor:pointer;padding:6px 14px;border:1px solid var(--border);border-radius:6px;background:var(--head-bg);font-size:13px;color:var(--fg);text-decoration:none}
.btn:hover{background:var(--hover-bg)}
.content{flex:1;display:flex;align-items:center;justify-content:center;padding:1em}
.content img{max-width:100%;max-height:calc(100vh - 80px)}
.content video,.content audio{max-width:100%}
.content iframe{width:100%;height:calc(100vh - 80px);border:none}
.content pre{background:var(--head-bg);padding:1em;border-radius:6px;overflow:auto;max-width:100%;white-space:pre-wrap;word-break:break-all}
.content .md-preview{padding:1em;max-width:900px;width:100%}
.content .md-preview h1,.content .md-preview h2,.content .md-preview h3{margin-top:0}
.content .md-preview pre{background:var(--head-bg);padding:1em;border-radius:6px;overflow:auto}
.content .md-preview code{background:var(--head-bg);padding:2px 4px;border-radius:3px}
.content .md-preview blockquote{border-left:3px solid var(--border);margin:0;padding-left:1em;color:var(--muted)}
.content .md-preview ul,.content .md-preview ol{margin:0;padding-left:1.5em}
.content .md-preview img{max-width:100%}
''');
    html.writeln('</style></head><body>');
    html.writeln('<div class="head"><span>Preview: ${_escapeHtml(name)}</span><a class="btn" href="$url">Back</a></div>');
    html.writeln('<div class="content">');

    switch (previewType) {
      case 'image':
        html.writeln('<img src="$url" alt="${_escapeHtml(name)}">');
        break;
      case 'video':
        html.writeln('<video src="$url" controls autoplay></video>');
        break;
      case 'audio':
        html.writeln('<audio src="$url" controls autoplay></audio>');
        break;
      case 'pdf':
        html.writeln('<iframe src="$url"></iframe>');
        break;
      case 'markdown':
        final content = await File(filePath).readAsString();
        html.writeln('<div class="md-preview">');
        html.writeln(_renderMarkdownToHtml(content));
        html.writeln('</div>');
        break;
      case 'txt':
        final content = await File(filePath).readAsString();
        html.writeln('<pre>${_escapeHtml(content)}</pre>');
        break;
    }

    html.writeln('</div>');
    html.writeln('<script>');
    html.writeln(r'''
function applyTheme(){const theme=localStorage.getItem('theme')||'auto';const root=document.documentElement;if(theme==='dark')root.dataset.theme='dark';else if(theme==='light')root.dataset.theme='light';else root.dataset.theme=window.matchMedia('(prefers-color-scheme:dark)').matches?'dark':'light';}
applyTheme();
''');
    html.writeln('</script></body></html>');

    request.response
      ..statusCode = 200
      ..headers.contentType = ContentType.html
      ..headers.set('cache-control', 'no-store, no-cache, must-revalidate')
      ..write(html.toString());
    await request.response.close();
  }

  String _renderMarkdownToHtml(String text) {
    final blocks = text.split('\n\n');
    final out = StringBuffer();
    for (var block in blocks) {
      block = block.trim();
      if (block.isEmpty) continue;
      if (block.startsWith('# ')) {
        out.writeln('<h1>${_renderInline(block.substring(2))}</h1>');
      } else if (block.startsWith('## ')) {
        out.writeln('<h2>${_renderInline(block.substring(3))}</h2>');
      } else if (block.startsWith('### ')) {
        out.writeln('<h3>${_renderInline(block.substring(4))}</h3>');
      } else if (block.startsWith('#### ')) {
        out.writeln('<h4>${_renderInline(block.substring(5))}</h4>');
      } else if (block.startsWith('##### ')) {
        out.writeln('<h5>${_renderInline(block.substring(6))}</h5>');
      } else if (block.startsWith('###### ')) {
        out.writeln('<h6>${_renderInline(block.substring(7))}</h6>');
      } else if (block.startsWith('```')) {
        final lines = block.split('\n');
        lines.removeAt(0);
        if (lines.isNotEmpty && lines.last == '```') lines.removeLast();
        out.writeln('<pre><code>${_escapeHtml(lines.join('\n'))}</code></pre>');
      } else if (block.startsWith('> ')) {
        out.writeln('<blockquote>${_renderInline(block.substring(2))}</blockquote>');
      } else if (block.startsWith('- ') || block.startsWith('* ')) {
        out.write('<ul>');
        for (final line in block.split('\n')) {
          final trimmed = line.replaceFirst(RegExp(r'^[*\-]\s*'), '');
          out.write('<li>${_renderInline(trimmed)}</li>');
        }
        out.writeln('</ul>');
      } else if (RegExp(r'^\d+\.\s').hasMatch(block)) {
        out.write('<ol>');
        for (final line in block.split('\n')) {
          final trimmed = line.replaceFirst(RegExp(r'^\d+\.\s*'), '');
          out.write('<li>${_renderInline(trimmed)}</li>');
        }
        out.writeln('</ol>');
      } else if (block.startsWith('---') || block.startsWith('***') || block.startsWith('___')) {
        out.writeln('<hr>');
      } else if (block.startsWith('|')) {
        final rows = block.split('\n').where((r) => r.trim().isNotEmpty).toList();
        if (rows.isNotEmpty) {
          final cells = rows.map((r) => r.split('|').where((c) => c.trim().isNotEmpty).map((c) => c.trim()).toList()).toList();
          if (cells.isNotEmpty) {
            out.write('<table><thead><tr>');
            for (final c in cells[0]) {
              out.write('<th>${_renderInline(c)}</th>');
            }
            out.write('</tr></thead><tbody>');
            for (var i = 1; i < cells.length; i++) {
              if (cells[i].every((c) => RegExp(r'^[-:]+$').hasMatch(c))) continue;
              out.write('<tr>');
              for (final c in cells[i]) {
                out.write('<td>${_renderInline(c)}</td>');
              }
              out.write('</tr>');
            }
            out.writeln('</tbody></table>');
          }
        }
      } else {
        out.writeln('<p>${_renderInline(block)}</p>');
      }
    }
    return out.toString();
  }

  String _renderInline(String text) {
    return text
      .replaceAllMapped(RegExp(r'\*\*(.+?)\*\*'), (m) => '<strong>${m[1]}</strong>')
      .replaceAllMapped(RegExp(r'\*(.+?)\*'), (m) => '<em>${m[1]}</em>')
      .replaceAllMapped(RegExp(r'`(.+?)`'), (m) => '<code>${m[1]}</code>')
      .replaceAllMapped(RegExp(r'\[([^\]]+)\]\(([^)]+)\)'), (m) => '<a href="${m[2]}">${m[1]}</a>')
      .replaceAllMapped(RegExp(r'!\[([^\]]*)\]\(([^)]+)\)'), (m) => '<img src="${m[2]}" alt="${m[1]}">')
      .replaceAllMapped(RegExp(r'~~(.+?)~~'), (m) => '<del>${m[1]}</del>');
  }

  bool _checkAuth(HttpRequest request, SettingsState settings) {
    if (settings.dufsAuthUser == null || settings.dufsAuthUser!.isEmpty) {
      return true;
    }

    final auth = request.headers['authorization']?.first;
    if (auth == null || !auth.toLowerCase().startsWith('basic ')) {
      return false;
    }

    try {
      final decoded = utf8.decode(base64Decode(auth.substring(6)));
      final parts = decoded.split(':');
      if (parts.length != 2) return false;
      return parts[0] == settings.dufsAuthUser && parts[1] == settings.dufsAuthPass;
    } catch (_) {
      return false;
    }
  }

  String _getRelativePath(String requestPath) {
    final prefix = _fsPrefix;
    if (!requestPath.startsWith(prefix)) return '';
    var relative = requestPath.substring(prefix.length);
    if (relative.startsWith('/')) relative = relative.substring(1);
    return relative;
  }

  String _resolveRoot(String? rootPath) {
    if (rootPath != null && rootPath.isNotEmpty) {
      return p.absolute(rootPath);
    }
    final downloads = _defaultDownloadsDir();
    if (downloads != null) {
      return p.absolute(downloads);
    }
    return p.absolute('.');
  }

  String? _defaultDownloadsDir() {
    final env = Platform.environment;
    if (Platform.isWindows) {
      final userProfile = env['USERPROFILE'];
      if (userProfile != null && userProfile.isNotEmpty) {
        final dir = Directory(p.join(userProfile, 'Downloads'));
        if (dir.existsSync()) return dir.path;
      }
    } else {
      final home = env['HOME'];
      if (home != null && home.isNotEmpty) {
        final dir = Directory(p.join(home, 'Downloads'));
        if (dir.existsSync()) return dir.path;
      }
    }
    return null;
  }

  bool _isHidden(String name, SettingsState settings) {
    return name.startsWith('.') || name == 'thumbs.db' || name == 'desktop.ini';
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  String _escapeHtml(String text) {
    return text
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;');
  }

  String _escapeHeader(String text) {
    return text.replaceAll('"', '\\"');
  }

  String _escapeJsString(String text) {
    return text
        .replaceAll('\\', '\\\\')
        .replaceAll("'", "\\'")
        .replaceAll('"', '\\"')
        .replaceAll('\n', '\\n')
        .replaceAll('\r', '\\r');
  }

  String _buildContentDisposition(String filename, {String type = 'inline'}) {
    // ASCII-safe fallback: replace non-ASCII with '_'
    final asciiFallback = filename.replaceAll(RegExp(r'[^\x00-\x7F]'), '_');
    final encoded = Uri.encodeComponent(filename);
    return "$type; filename=\"${_escapeHeader(asciiFallback)}\"; filename*=UTF-8''$encoded";
  }
}
