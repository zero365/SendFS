import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_server_harness.dart';

void main() {
  FileServerTestHarness? harness;

  tearDown(() async {
    await harness?.tearDown();
    harness = null;
  });

  group('streaming upload', () {
    test('PUT of multi-MB random body writes byte-for-byte', () async {
      harness = await FileServerTestHarness.start();
      const size = 4 * 1024 * 1024; // 4 MB — large enough to exercise streaming chunks
      final data = _randomBytes(size, seed: 7);

      final resp = await _send(harness!, 'PUT', harness!.fsUrl('big.bin'), body: data);
      expect(resp.statusCode, 200);
      await _drain(resp);

      final onDisk = await File(p.join(harness!.tempRoot.path, 'big.bin')).readAsBytes();
      expect(onDisk.length, size);
      expect(_equals(onDisk, data), isTrue);
    });

    test('PUT overwrites existing file (truncates)', () async {
      harness = await FileServerTestHarness.start();
      await _send(harness!, 'PUT', harness!.fsUrl('a.bin'), body: _randomBytes(1024)).then(_drain);

      final smaller = _randomBytes(64, seed: 1);
      final resp = await _send(harness!, 'PUT', harness!.fsUrl('a.bin'), body: smaller);
      expect(resp.statusCode, 200);
      await _drain(resp);

      final onDisk = await File(p.join(harness!.tempRoot.path, 'a.bin')).readAsBytes();
      expect(onDisk.length, 64);
      expect(_equals(onDisk, smaller), isTrue);
    });

    test('multipart upload writes each part to disk', () async {
      harness = await FileServerTestHarness.start();
      final file1 = _randomBytes(1024, seed: 2);
      final file2 = _randomBytes(2048, seed: 3);

      final body = _multipartBody('TEST_BOUNDARY', [
        _MultipartPart(name: 'file1', filename: 'one.bin', content: file1),
        _MultipartPart(name: 'file2', filename: 'two.bin', content: file2),
      ]);

      final resp = await _send(
        harness!,
        'POST',
        harness!.fsUrl(''),
        body: body,
        headers: {'content-type': 'multipart/form-data; boundary=TEST_BOUNDARY'},
      );
      expect(resp.statusCode, 200);
      await _drain(resp);

      final disk1 = await File(p.join(harness!.tempRoot.path, 'one.bin')).readAsBytes();
      final disk2 = await File(p.join(harness!.tempRoot.path, 'two.bin')).readAsBytes();
      expect(_equals(disk1, file1), isTrue);
      expect(_equals(disk2, file2), isTrue);
    });

    test('PUT returns 403 when dufsAllowUpload is false', () async {
      harness = await FileServerTestHarness.start(
        customize: (d) => d.copyWith(dufsAllowUpload: false),
      );
      final resp = await _send(harness!, 'PUT', harness!.fsUrl('nope.bin'), body: _randomBytes(64));
      expect(resp.statusCode, 403);
      await _drain(resp);
    });
  });

  group('range download', () {
    Future<List<int>> seedFile(int size) async {
      final bytes = _randomBytes(size, seed: 99);
      await File(p.join(harness!.tempRoot.path, 'file.bin')).writeAsBytes(bytes);
      return bytes;
    }

    test('GET without Range returns 200 + Accept-Ranges + full body', () async {
      harness = await FileServerTestHarness.start();
      final original = await seedFile(1024);

      final resp = await _send(harness!, 'GET', harness!.fsUrl('file.bin'));
      expect(resp.statusCode, 200);
      expect(resp.headers.value('accept-ranges'), 'bytes');
      expect(int.parse(resp.headers.value('content-length')!), 1024);
      final body = await _readBody(resp);
      expect(_equals(body, original), isTrue);
    });

    test('Range: bytes=0-99 returns 206 with first 100 bytes', () async {
      harness = await FileServerTestHarness.start();
      final original = await seedFile(1024);

      final resp = await _send(harness!, 'GET', harness!.fsUrl('file.bin'),
          headers: {'range': 'bytes=0-99'});
      expect(resp.statusCode, 206);
      expect(resp.headers.value('content-range'), 'bytes 0-99/1024');
      expect(int.parse(resp.headers.value('content-length')!), 100);
      final body = await _readBody(resp);
      expect(body.length, 100);
      expect(_equals(body, original.sublist(0, 100)), isTrue);
    });

    test('Range: bytes=100- returns 206 with tail from offset 100', () async {
      harness = await FileServerTestHarness.start();
      final original = await seedFile(1024);

      final resp = await _send(harness!, 'GET', harness!.fsUrl('file.bin'),
          headers: {'range': 'bytes=100-'});
      expect(resp.statusCode, 206);
      expect(resp.headers.value('content-range'), 'bytes 100-1023/1024');
      final body = await _readBody(resp);
      expect(body.length, 924);
      expect(_equals(body, original.sublist(100)), isTrue);
    });

    test('Range: bytes=-50 returns 206 with last 50 bytes', () async {
      harness = await FileServerTestHarness.start();
      final original = await seedFile(1024);

      final resp = await _send(harness!, 'GET', harness!.fsUrl('file.bin'),
          headers: {'range': 'bytes=-50'});
      expect(resp.statusCode, 206);
      expect(resp.headers.value('content-range'), 'bytes 974-1023/1024');
      final body = await _readBody(resp);
      expect(body.length, 50);
      expect(_equals(body, original.sublist(974)), isTrue);
    });

    test('Range start past file size returns 416', () async {
      harness = await FileServerTestHarness.start();
      await seedFile(1024);

      final resp = await _send(harness!, 'GET', harness!.fsUrl('file.bin'),
          headers: {'range': 'bytes=9999999-'});
      expect(resp.statusCode, 416);
      expect(resp.headers.value('content-range'), 'bytes */1024');
      await _drain(resp);
    });

    test('multi-range is unsupported, returns 416', () async {
      harness = await FileServerTestHarness.start();
      await seedFile(1024);

      final resp = await _send(harness!, 'GET', harness!.fsUrl('file.bin'),
          headers: {'range': 'bytes=0-100,200-300'});
      expect(resp.statusCode, 416);
      await _drain(resp);
    });
  });

  group('resumable upload (PATCH)', () {
    test('HEAD on missing file returns 404', () async {
      harness = await FileServerTestHarness.start();
      final resp = await _send(harness!, 'HEAD', harness!.fsUrl('missing.bin'));
      expect(resp.statusCode, 404);
      await _drain(resp);
    });

    test('HEAD on existing file returns 200 with content-length and Accept-Ranges', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'have.bin')).writeAsBytes(_randomBytes(777, seed: 5));

      final resp = await _send(harness!, 'HEAD', harness!.fsUrl('have.bin'));
      expect(resp.statusCode, 200);
      expect(int.parse(resp.headers.value('content-length')!), 777);
      expect(resp.headers.value('accept-ranges'), 'bytes');
      await _drain(resp);
    });

    test('PUT + HEAD + PATCH reconstructs the original file', () async {
      harness = await FileServerTestHarness.start();
      final full = _randomBytes(4096, seed: 11);
      final firstHalf = full.sublist(0, 2048);
      final secondHalf = full.sublist(2048);

      // 1. Initial PUT of the first half
      await _send(harness!, 'PUT', harness!.fsUrl('resume.bin'), body: firstHalf).then(_drain);

      // 2. HEAD to confirm current offset
      final head = await _send(harness!, 'HEAD', harness!.fsUrl('resume.bin'));
      expect(head.statusCode, 200);
      expect(int.parse(head.headers.value('content-length')!), 2048);
      await _drain(head);

      // 3. PATCH the remaining bytes
      final patch = await _send(
        harness!,
        'PATCH',
        harness!.fsUrl('resume.bin'),
        body: secondHalf,
        headers: {'x-update-range': 'append'},
      );
      expect(patch.statusCode, 200);
      await _drain(patch);

      final onDisk = await File(p.join(harness!.tempRoot.path, 'resume.bin')).readAsBytes();
      expect(onDisk.length, 4096);
      expect(_equals(onDisk, full), isTrue);
    });

    test('PATCH without X-Update-Range returns 400', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'r.bin')).writeAsBytes(_randomBytes(64, seed: 1));

      final resp = await _send(harness!, 'PATCH', harness!.fsUrl('r.bin'),
          body: _randomBytes(64, seed: 2));
      expect(resp.statusCode, 400);
      await _drain(resp);
    });

    test('PATCH returns 403 when dufsAllowUpload is false', () async {
      harness = await FileServerTestHarness.start(
        customize: (d) => d.copyWith(dufsAllowUpload: false),
      );
      final resp = await _send(
        harness!,
        'PATCH',
        harness!.fsUrl('x.bin'),
        body: _randomBytes(64, seed: 1),
        headers: {'x-update-range': 'append'},
      );
      expect(resp.statusCode, 403);
      await _drain(resp);
    });
  });

  group('regression: existing functionality', () {
    test('GET /fs/ lists root directory as HTML', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'visible.txt')).writeAsString('hi');

      final resp = await _send(harness!, 'GET', harness!.fsUrl(''));
      expect(resp.statusCode, 200);
      expect(resp.headers.contentType?.mimeType, 'text/html');
      final body = utf8.decode(await _readBody(resp));
      expect(body, contains('visible.txt'));
    });

    test('DELETE removes a file', () async {
      harness = await FileServerTestHarness.start();
      final fp = p.join(harness!.tempRoot.path, 'del.bin');
      await File(fp).writeAsBytes([1, 2, 3]);

      final resp = await _send(harness!, 'DELETE', harness!.fsUrl('del.bin'));
      expect(resp.statusCode, 200);
      await _drain(resp);
      expect(await File(fp).exists(), isFalse);
    });

    test('POST ?action=mkdir creates the directory', () async {
      harness = await FileServerTestHarness.start();
      final uri = Uri.parse('${harness!.baseUrl}/fs/?action=mkdir&name=newdir');
      final resp = await _send(harness!, 'POST', uri);
      expect(resp.statusCode, 200);
      await _drain(resp);
      expect(await Directory(p.join(harness!.tempRoot.path, 'newdir')).exists(), isTrue);
    });

    test('GET ?search= returns JSON with matching names', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'apple.txt')).writeAsString('a');
      await File(p.join(harness!.tempRoot.path, 'banana.txt')).writeAsString('b');

      final uri = Uri.parse('${harness!.baseUrl}/fs/?search=appl');
      final resp = await _send(harness!, 'GET', uri);
      expect(resp.statusCode, 200);
      final body = utf8.decode(await _readBody(resp));
      expect(body, contains('apple.txt'));
      expect(body, isNot(contains('banana.txt')));
    });

    test('OPTIONS returns 204 with CORS headers covering new verbs', () async {
      harness = await FileServerTestHarness.start();
      final resp = await _send(harness!, 'OPTIONS', harness!.fsUrl('anything'));
      expect(resp.statusCode, 204);
      final allowMethods = resp.headers.value('access-control-allow-methods') ?? '';
      expect(allowMethods, contains('PATCH'));
      expect(allowMethods, contains('HEAD'));
      final allowHeaders = resp.headers.value('access-control-allow-headers') ?? '';
      expect(allowHeaders, contains('Range'));
      expect(allowHeaders, contains('X-Update-Range'));
      final expose = resp.headers.value('access-control-expose-headers') ?? '';
      expect(expose, contains('Content-Range'));
      await _drain(resp);
    });
  });

  group('auth (Basic)', () {
    test('401 when auth configured and no credentials', () async {
      harness = await FileServerTestHarness.start(
        customize: (d) => d.copyWith(dufsAuthUser: 'u', dufsAuthPass: 'p'),
      );
      final resp = await _send(harness!, 'GET', harness!.fsUrl(''));
      expect(resp.statusCode, 401);
      expect(resp.headers.value('www-authenticate'), contains('Basic'));
      await _drain(resp);
    });

    test('401 when credentials are wrong', () async {
      harness = await FileServerTestHarness.start(
        customize: (d) => d.copyWith(dufsAuthUser: 'u', dufsAuthPass: 'p'),
      );
      final resp = await _send(
        harness!,
        'GET',
        harness!.fsUrl(''),
        headers: {'authorization': 'Basic ${base64Encode(utf8.encode('u:wrong'))}'},
      );
      expect(resp.statusCode, 401);
      await _drain(resp);
    });

    test('accepts correct credentials', () async {
      harness = await FileServerTestHarness.start(
        customize: (d) => d.copyWith(dufsAuthUser: 'u', dufsAuthPass: 'p'),
      );
      final resp = await _send(
        harness!,
        'GET',
        harness!.fsUrl(''),
        headers: {'authorization': 'Basic ${base64Encode(utf8.encode('u:p'))}'},
      );
      expect(resp.statusCode, 200);
      await _drain(resp);
    });
  });

  group('non-ASCII filenames (RFC 6266)', () {
    test('GET serves a Chinese filename and emits filename* header', () async {
      harness = await FileServerTestHarness.start();
      const filename = '中文文件.txt';
      final body = utf8.encode('hello 你好');
      await File(p.join(harness!.tempRoot.path, filename)).writeAsBytes(body);

      final resp = await _send(harness!, 'GET', harness!.fsUrl(filename));
      expect(resp.statusCode, 200);

      final disposition = resp.headers.value('content-disposition');
      expect(disposition, isNotNull);
      // ASCII fallback: each Chinese char → '_'
      expect(disposition, contains('filename="____.txt"'));
      // RFC 8187 form with UTF-8 percent-encoded value
      expect(disposition, contains("filename*=UTF-8''${Uri.encodeComponent(filename)}"));

      final received = await _readBody(resp);
      expect(_equals(received, body), isTrue);
    });

    test('ZIP download of a Chinese-named directory emits filename* header', () async {
      harness = await FileServerTestHarness.start();
      const dirName = '我的目录';
      final dir = Directory(p.join(harness!.tempRoot.path, dirName));
      await dir.create();
      await File(p.join(dir.path, 'a.txt')).writeAsString('a');

      final uri = Uri.parse('${harness!.baseUrl}/fs/$dirName/?zip');
      final resp = await _send(harness!, 'GET', uri);
      expect(resp.statusCode, 200);

      final disposition = resp.headers.value('content-disposition');
      expect(disposition, isNotNull);
      expect(disposition, startsWith('attachment;'));
      expect(disposition, contains("filename*=UTF-8''${Uri.encodeComponent('$dirName.zip')}"));
      await _drain(resp);
    });

    test('GET with Range on a Chinese-named file returns 206 and correct disposition', () async {
      harness = await FileServerTestHarness.start();
      const filename = '中文.bin';
      final bytes = _randomBytes(512, seed: 17);
      await File(p.join(harness!.tempRoot.path, filename)).writeAsBytes(bytes);

      final resp = await _send(harness!, 'GET', harness!.fsUrl(filename),
          headers: {'range': 'bytes=0-49'});
      expect(resp.statusCode, 206);
      expect(resp.headers.value('content-range'), 'bytes 0-49/512');

      final disposition = resp.headers.value('content-disposition');
      expect(disposition, contains("filename*=UTF-8''${Uri.encodeComponent(filename)}"));

      final received = await _readBody(resp);
      expect(received.length, 50);
      expect(_equals(received, bytes.sublist(0, 50)), isTrue);
    });
  });

  group('zip selection (POST ?zip)', () {
    Future<Archive> _decodeZip(HttpClientResponse resp) async {
      final bytes = await _readBody(resp);
      return ZipDecoder().decodeBytes(bytes);
    }

    test('packages selected top-level files only', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'a.txt')).writeAsString('AAA');
      await File(p.join(harness!.tempRoot.path, 'b.txt')).writeAsString('BBBB');
      await File(p.join(harness!.tempRoot.path, 'skip.txt')).writeAsString('skip me');

      final resp = await _send(
        harness!,
        'POST',
        Uri.parse('${harness!.baseUrl}/fs/?zip'),
        body: utf8.encode(jsonEncode({'items': ['a.txt', 'b.txt']})),
        headers: {'content-type': 'application/json'},
      );
      expect(resp.statusCode, 200);
      expect(resp.headers.contentType?.mimeType, 'application/zip');
      expect(resp.headers.value('content-disposition'), contains('-selection.zip'));

      final archive = await _decodeZip(resp);
      final names = archive.files.map((f) => f.name).toSet();
      expect(names, containsAll(['a.txt', 'b.txt']));
      expect(names.contains('skip.txt'), isFalse);
    });

    test('packages a selected subdirectory recursively', () async {
      harness = await FileServerTestHarness.start();
      final sub = Directory(p.join(harness!.tempRoot.path, 'sub'));
      await sub.create();
      await File(p.join(sub.path, 'nested.txt')).writeAsString('nested');
      await File(p.join(harness!.tempRoot.path, 'outside.txt')).writeAsString('outside');

      final resp = await _send(
        harness!,
        'POST',
        Uri.parse('${harness!.baseUrl}/fs/?zip'),
        body: utf8.encode(jsonEncode({'items': ['sub']})),
        headers: {'content-type': 'application/json'},
      );
      expect(resp.statusCode, 200);

      final archive = await _decodeZip(resp);
      final names = archive.files.map((f) => f.name).toList();
      // Some entry in the archive should reference nested.txt under sub/
      expect(names.any((n) => n.endsWith('nested.txt')), isTrue);
      expect(names.any((n) => n.contains('outside.txt')), isFalse);
    });

    test('empty items list returns 400', () async {
      harness = await FileServerTestHarness.start();
      final resp = await _send(
        harness!,
        'POST',
        Uri.parse('${harness!.baseUrl}/fs/?zip'),
        body: utf8.encode(jsonEncode({'items': <String>[]})),
        headers: {'content-type': 'application/json'},
      );
      expect(resp.statusCode, 400);
      await _drain(resp);
    });

    test('items containing .. returns 400 (rejected at parse)', () async {
      harness = await FileServerTestHarness.start();
      final resp = await _send(
        harness!,
        'POST',
        Uri.parse('${harness!.baseUrl}/fs/?zip'),
        body: utf8.encode(jsonEncode({'items': ['../etc/passwd']})),
        headers: {'content-type': 'application/json'},
      );
      expect(resp.statusCode, 400);
      await _drain(resp);
    });

    test('non-JSON body returns 400', () async {
      harness = await FileServerTestHarness.start();
      final resp = await _send(
        harness!,
        'POST',
        Uri.parse('${harness!.baseUrl}/fs/?zip'),
        body: utf8.encode('not json'),
        headers: {'content-type': 'application/json'},
      );
      expect(resp.statusCode, 400);
      await _drain(resp);
    });

    test('returns 403 when dufsAllowArchive is false', () async {
      harness = await FileServerTestHarness.start(
        customize: (d) => d.copyWith(dufsAllowArchive: false),
      );
      await File(p.join(harness!.tempRoot.path, 'a.txt')).writeAsString('A');
      final resp = await _send(
        harness!,
        'POST',
        Uri.parse('${harness!.baseUrl}/fs/?zip'),
        body: utf8.encode(jsonEncode({'items': ['a.txt']})),
        headers: {'content-type': 'application/json'},
      );
      expect(resp.statusCode, 403);
      await _drain(resp);
    });

    test('GET ?zip still packages the whole directory (backwards compatible)', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'a.txt')).writeAsString('A');
      await File(p.join(harness!.tempRoot.path, 'b.txt')).writeAsString('B');

      final resp = await _send(
        harness!,
        'GET',
        Uri.parse('${harness!.baseUrl}/fs/?zip'),
      );
      expect(resp.statusCode, 200);
      // No "-selection" suffix when whole-directory
      final cd = resp.headers.value('content-disposition') ?? '';
      expect(cd.contains('-selection.zip'), isFalse);

      final archive = await _decodeZip(resp);
      final names = archive.files.map((f) => f.name).toList();
      expect(names.any((n) => n.endsWith('a.txt')), isTrue);
      expect(names.any((n) => n.endsWith('b.txt')), isTrue);
    });
  });

  group('preview', () {
    test('image preview returns HTML with img tag', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'photo.png')).writeAsString('fake-png-data');

      final resp = await _send(harness!, 'GET', Uri.parse('${harness!.baseUrl}/fs/photo.png?preview'));
      expect(resp.statusCode, 200);
      final body = utf8.decode(await _readBody(resp));
      expect(body, contains('<img'));
      expect(body, contains('photo.png'));
    });

    test('video preview returns HTML with video tag', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'clip.mp4')).writeAsString('fake-mp4-data');

      final resp = await _send(harness!, 'GET', Uri.parse('${harness!.baseUrl}/fs/clip.mp4?preview'));
      expect(resp.statusCode, 200);
      final body = utf8.decode(await _readBody(resp));
      expect(body, contains('<video'));
      expect(body, contains('controls'));
    });

    test('audio preview returns HTML with audio tag', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'song.mp3')).writeAsString('fake-mp3-data');

      final resp = await _send(harness!, 'GET', Uri.parse('${harness!.baseUrl}/fs/song.mp3?preview'));
      expect(resp.statusCode, 200);
      final body = utf8.decode(await _readBody(resp));
      expect(body, contains('<audio'));
      expect(body, contains('controls'));
    });

    test('PDF preview returns HTML with iframe', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'doc.pdf')).writeAsString('fake-pdf-data');

      final resp = await _send(harness!, 'GET', Uri.parse('${harness!.baseUrl}/fs/doc.pdf?preview'));
      expect(resp.statusCode, 200);
      final body = utf8.decode(await _readBody(resp));
      expect(body, contains('<iframe'));
    });

    test('markdown preview returns rendered HTML with headings', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'readme.md')).writeAsString('# Hello\n\nThis is a test.\n\n- Item 1\n- Item 2');

      final resp = await _send(harness!, 'GET', Uri.parse('${harness!.baseUrl}/fs/readme.md?preview'));
      expect(resp.statusCode, 200);
      final body = utf8.decode(await _readBody(resp));
      expect(body, contains('<h1>'));
      expect(body, contains('<ul>'));
      expect(body, contains('<li>'));
      // Should contain the dark-theme CSS
      expect(body, contains('data-theme'));
    });

    test('unsupported file type returns 400', () async {
      harness = await FileServerTestHarness.start();
      await File(p.join(harness!.tempRoot.path, 'app.exe')).writeAsString('binary');

      final resp = await _send(harness!, 'GET', Uri.parse('${harness!.baseUrl}/fs/app.exe?preview'));
      expect(resp.statusCode, 400);
      await _drain(resp);
    });

    test('directory preview returns 400', () async {
      harness = await FileServerTestHarness.start();
      await Directory(p.join(harness!.tempRoot.path, 'subdir')).create();

      final resp = await _send(harness!, 'GET', Uri.parse('${harness!.baseUrl}/fs/subdir/?preview'));
      expect(resp.statusCode, 400);
      await _drain(resp);
    });
  });
}

// ---- helpers ----

Uint8List _randomBytes(int n, {int seed = 42}) {
  final r = Random(seed);
  final out = Uint8List(n);
  for (var i = 0; i < n; i++) {
    out[i] = r.nextInt(256);
  }
  return out;
}

bool _equals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Future<HttpClientResponse> _send(
  FileServerTestHarness h,
  String method,
  Uri uri, {
  List<int>? body,
  Map<String, String>? headers,
}) async {
  final req = await h.client.openUrl(method, uri);
  if (headers != null) {
    headers.forEach((k, v) => req.headers.set(k, v));
  }
  if (body != null) {
    req.contentLength = body.length;
    req.add(body);
  } else {
    req.contentLength = 0;
  }
  return req.close();
}

Future<Uint8List> _readBody(HttpClientResponse resp) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in resp) {
    builder.add(chunk);
  }
  return builder.toBytes();
}

Future<void> _drain(HttpClientResponse resp) async {
  await resp.drain<void>();
}

class _MultipartPart {
  _MultipartPart({required this.name, required this.filename, required this.content});
  final String name;
  final String filename;
  final List<int> content;
}

List<int> _multipartBody(String boundary, List<_MultipartPart> parts) {
  final builder = BytesBuilder();
  for (final part in parts) {
    builder.add(utf8.encode('--$boundary\r\n'));
    builder.add(utf8.encode('content-disposition: form-data; name="${part.name}"; filename="${part.filename}"\r\n'));
    builder.add(utf8.encode('content-type: application/octet-stream\r\n\r\n'));
    builder.add(part.content);
    builder.add(utf8.encode('\r\n'));
  }
  builder.add(utf8.encode('--$boundary--\r\n'));
  return builder.toBytes();
}
