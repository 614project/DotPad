import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/protocol.dart';
import '../platform/platform.dart' as platform;
import 'client.dart';
import 'settings.dart';

enum ConnectionStatus { idle, starting, connected, error }

/// Owns the link to a DotPad server: the embedded one on desktop, the page's origin on the web,
/// or a remote server chosen in the settings.
class ServerConnection extends ChangeNotifier {
  ServerConnection(this.settings);

  final AppSettings settings;

  ConnectionStatus status = ConnectionStatus.idle;
  DotPadClient? client;
  ServerInfo? info;
  String? error;
  bool isLocal = false;
  final List<String> log = [];

  /// What the local server is doing while it starts (downloading .NET, starting), and how far along (0–1).
  String? startMessage;
  double? startFraction;

  Uri? _localUri;
  Future<Uri>? _localStart;
  int _generation = 0;
  bool _consolasLoaded = false;

  String get description {
    final c = client;
    if (c == null) return '연결 안 됨';
    return isLocal ? '내장 .NET' : c.baseUri.toString();
  }

  /// Starts the embedded server as early as possible (called before the first frame).
  void prestart() {
    if (settings.serverMode == ServerMode.auto && platform.canHostLocalServer) {
      // connect() reports a failure; until it listens, the error must not count as unhandled.
      (_localStart ??= _startLocal()).ignore();
    }
  }

  Future<Uri> _startLocal() => platform.startLocalServer(_log, progress: _onProgress);

  void _onProgress(String message, double? fraction) {
    startMessage = message;
    startFraction = fraction;
    notifyListeners();
  }

  void _log(String line) {
    log.add(line);
    if (log.length > 400) log.removeRange(0, log.length - 400);
  }

  Future<void> connect() async {
    final gen = ++_generation;
    status = ConnectionStatus.starting;
    error = null;
    notifyListeners();
    try {
      // A build can ship with a default server: flutter build apk --dart-define=DOTPAD_SERVER=https://...
      const buildDefault = String.fromEnvironment('DOTPAD_SERVER');
      final configured = settings.serverUrl.isNotEmpty ? settings.serverUrl : buildDefault;
      Uri? local;
      if (settings.serverMode == ServerMode.auto && platform.canHostLocalServer) {
        try {
          _localStart ??= _startLocal();
          local = _localUri ??= await _localStart!;
        } catch (_) {
          _localStart = null; // let "다시 시도" start it again
          // No embedded .NET here (e.g. a 32-bit Android device): use a configured server if there is one.
          if (configured.isEmpty) rethrow;
        }
      }
      final Uri uri;
      if (local != null) {
        uri = local;
        isLocal = true;
      } else {
        final fallback = platform.defaultServerUri;
        if (configured.isNotEmpty) {
          uri = Uri.parse(configured.contains('://') ? configured : 'http://$configured');
        } else if (settings.serverMode == ServerMode.auto && fallback != null) {
          uri = fallback;
        } else {
          throw StateError('DotPad 서버 주소를 설정에서 입력하세요.');
        }
        isLocal = false;
      }

      final c = DotPadClient(uri, token: settings.token);
      ServerInfo? i;
      Object? lastError;
      // The embedded server answers as soon as it has printed its address; remote ones may need a moment.
      for (var attempt = 0; attempt < 5 && i == null; attempt++) {
        try {
          i = await c.info();
        } catch (e) {
          lastError = e;
          await Future<void>.delayed(Duration(milliseconds: 300 * (attempt + 1)));
        }
        if (gen != _generation) return;
      }
      if (i == null) throw lastError ?? StateError('서버 응답이 없습니다.');
      client?.close();
      client = c;
      info = i;
      status = ConnectionStatus.connected;
      startMessage = null;
      startFraction = null;
      notifyListeners();
      unawaited(_loadConsolas());
    } catch (e) {
      if (gen != _generation) return;
      status = ConnectionStatus.error;
      error = e.toString().replaceFirst(RegExp(r'^(Bad state|StateError): '), '');
      notifyListeners();
    }
  }

  /// Consolas is a Windows font. Elsewhere the server may provide the file (DOTPAD_CONSOLAS or installed fonts).
  Future<void> _loadConsolas() async {
    if (_consolasLoaded || info?.consolasAvailable != true) return;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) return;
    final bytes = await client?.consolasFont();
    if (bytes == null) return;
    final loader = FontLoader('Consolas')..addFont(Future.value(ByteData.sublistView(bytes)));
    await loader.load();
    _consolasLoaded = true;
    notifyListeners();
  }

  Future<void> reconnect() async {
    if (settings.serverMode == ServerMode.remote) {
      client = null;
    }
    await connect();
  }

  @override
  void dispose() {
    platform.stopLocalServer();
    client?.close();
    super.dispose();
  }
}
