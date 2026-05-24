import 'dart:async';
import 'dart:io';

import 'package:common/model/device.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/model/persistence/color_mode.dart';
import 'package:localsend_app/model/send_mode.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/network/server/controller/file_server_controller.dart';
import 'package:localsend_app/provider/network/server/server_utils.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/simple_server.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../../mocks.mocks.dart';

/// Test-only settings notifier that returns a fixed initial state and never
/// mutates. Extending [SettingsService] (rather than `PureNotifier` directly)
/// is required so the value satisfies `NotifierProvider<SettingsService, _>`'s
/// type bound on override. A [MockPersistenceService] is passed to the super
/// constructor purely to satisfy the signature — it is never consulted because
/// `init()` is fully overridden here.
class _TestSettingsService extends SettingsService {
  _TestSettingsService(this._initial) : super(MockPersistenceService());
  final SettingsState _initial;

  @override
  SettingsState init() => _initial;
}

/// End-to-end test harness for [FileServerController].
///
/// Starts a real [HttpServer] on `127.0.0.1:<random>` wrapped by [SimpleServer]
/// with [FileServerController] routes installed. Uses a real temp directory as
/// the dufs root. The harness purposely does NOT mock the HTTP layer — the
/// whole point of these tests is to exercise streaming, Range headers, and
/// PATCH semantics against `dart:io` HTTP behavior.
class FileServerTestHarness {
  FileServerTestHarness._({
    required this.baseUrl,
    required this.client,
    required this.tempRoot,
    required SimpleServer simpleServer,
  }) : _simpleServer = simpleServer;

  /// Base URL of the running server, e.g. `http://127.0.0.1:54321`.
  final Uri baseUrl;

  /// Pre-built `HttpClient` for issuing test requests.
  final HttpClient client;

  /// Temporary directory used as the dufs root. Deleted on [tearDown].
  final Directory tempRoot;

  final SimpleServer _simpleServer;

  /// Spins up the server and returns a ready harness.
  ///
  /// [customize] (optional) receives the test defaults and returns a possibly
  /// modified [SettingsState] — use it to flip flags (e.g. disable upload,
  /// add auth) for specific tests.
  static Future<FileServerTestHarness> start({
    SettingsState Function(SettingsState defaults)? customize,
  }) async {
    final tempRoot = await Directory.systemTemp.createTemp('fsend_test_');

    final defaults = _testDefaults(tempRoot.path);
    final initialSettings = customize == null ? defaults : customize(defaults);

    final container = RefenaContainer(
      overrides: [
        settingsProvider.overrideWithNotifier((_) => _TestSettingsService(initialSettings)),
      ],
    );

    // FileServerController only reads `server.ref.read(settingsProvider)` for
    // /fs/* requests — never `getState` / `setState`. Stubs are deliberately
    // throw-on-use so any drift in that contract surfaces loudly.
    final serverUtils = ServerUtils(
      refFunc: () => container,
      getState: () => throw StateError('FileServerController should not access ServerState in /fs/* tests'),
      getStateOrNull: () => null,
      setState: (_) => throw StateError('FileServerController should not mutate ServerState in /fs/* tests'),
    );

    final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final routes = SimpleServerRouteBuilder();
    FileServerController(serverUtils).installRoutes(router: routes);
    final simpleServer = SimpleServer.start(server: httpServer, routes: routes);

    final client = HttpClient();

    return FileServerTestHarness._(
      baseUrl: Uri.parse('http://127.0.0.1:${httpServer.port}'),
      client: client,
      tempRoot: tempRoot,
      simpleServer: simpleServer,
    );
  }

  /// Closes the client, stops the server, and removes the temp root.
  Future<void> tearDown() async {
    client.close(force: true);
    await _simpleServer.close();
    try {
      await tempRoot.delete(recursive: true);
    } catch (_) {
      // Best-effort cleanup; ignore lingering file locks on Windows.
    }
  }

  /// Builds a URL under `/fs/<path>`. Pass an empty string for the root listing.
  Uri fsUrl(String relativePath) {
    final path = relativePath.isEmpty ? '/fs/' : '/fs/$relativePath';
    return baseUrl.replace(path: path);
  }
}

SettingsState _testDefaults(String rootPath) {
  return SettingsState(
    showToken: '',
    alias: 'fsend-test',
    theme: ThemeMode.system,
    colorMode: ColorMode.system,
    locale: null,
    port: 53317,
    networkWhitelist: null,
    networkBlacklist: null,
    multicastGroup: '224.0.0.167',
    destination: null,
    saveToGallery: false,
    saveToHistory: false,
    quickSave: false,
    quickSaveFromFavorites: false,
    receivePin: null,
    autoFinish: false,
    minimizeToTray: false,
    https: false,
    sendMode: SendMode.single,
    saveWindowPlacement: false,
    enableAnimations: false,
    deviceType: DeviceType.desktop,
    deviceModel: 'test',
    shareViaLinkAutoAccept: false,
    discoveryTimeout: 500,
    advancedSettings: false,
    webEnabled: false,
    dufsEnabled: true,
    dufsRootPath: rootPath,
    dufsAllowUpload: true,
    dufsAllowDelete: true,
    dufsAllowSearch: true,
    dufsAllowArchive: true,
    dufsEnableCors: true,
    dufsAuthUser: null,
    dufsAuthPass: null,
  );
}
