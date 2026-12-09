import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/language.dart';
import '../core/protocol.dart';

class ServerException implements Exception {
  ServerException(this.message, [this.statusCode]);
  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// HTTP + WebSocket client for DotPad.Server.
class DotPadClient {
  DotPadClient(this.baseUri, {String? token}) : _token = (token == null || token.isEmpty) ? null : token;

  final Uri baseUri;
  final String? _token;
  final http.Client _http = http.Client();

  Map<String, String> get _headers => {
    'content-type': 'application/json',
    if (_token != null) 'x-dotpad-token': _token,
  };

  Uri _api(String path) => baseUri.replace(path: '${baseUri.path.replaceAll(RegExp(r'/+$'), '')}/api/$path');

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final res = await _http.post(_api(path), headers: _headers, body: jsonEncode(body)).timeout(timeout);
    return _decode(res);
  }

  Map<String, dynamic> _decode(http.Response res) {
    if (res.statusCode == 401) throw ServerException('인증 토큰이 필요하거나 올바르지 않습니다.', 401);
    if (res.statusCode >= 400) {
      String msg = 'HTTP ${res.statusCode}';
      try {
        msg = (jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>)['error'] as String? ?? msg;
      } catch (_) {}
      throw ServerException(msg, res.statusCode);
    }
    return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  }

  Future<ServerInfo> info() async {
    final res = await _http.get(_api('info'), headers: _headers).timeout(const Duration(seconds: 8));
    return ServerInfo.fromJson(_decode(res));
  }

  Future<List<Diagnostic>> diagnostics(Language lang, String version, String code) async {
    final j = await _post('diagnostics', {'language': lang.id, 'languageVersion': version, 'code': code});
    return [for (final d in (j['diagnostics'] as List? ?? const [])) Diagnostic.fromJson(d as Map<String, dynamic>)];
  }

  Future<CompletionList> complete(Language lang, String version, String code, int line, int column) async {
    final j = await _post('completion', {
      'language': lang.id,
      'languageVersion': version,
      'code': code,
      'line': line,
      'column': column,
    });
    return CompletionList.fromJson(j);
  }

  Future<String> describe(Language lang, String version, String code, int line, int column, String label) async {
    final j = await _post('completion/describe', {
      'language': lang.id,
      'languageVersion': version,
      'code': code,
      'line': line,
      'column': column,
      'label': label,
    });
    return j['text'] as String? ?? '';
  }

  Future<SymbolInfo?> symbol(Language lang, String version, String code, int line, int column) async {
    final j = await _post('symbol', {
      'language': lang.id,
      'languageVersion': version,
      'code': code,
      'line': line,
      'column': column,
    });
    final s = j['symbol'];
    return s is Map<String, dynamic> ? SymbolInfo.fromJson(s) : null;
  }

  Future<EditResult> rename(Language lang, String version, String code, int line, int column, String newName) async {
    final j = await _post('rename', {
      'language': lang.id,
      'languageVersion': version,
      'code': code,
      'line': line,
      'column': column,
      'newName': newName,
    });
    return EditResult.fromJson(j);
  }

  /// Formats the code, or only lines [startLine]..[endLine].
  Future<EditResult> format(Language lang, String version, String code, {int? startLine, int? endLine}) async {
    final j = await _post('format', {
      'language': lang.id,
      'languageVersion': version,
      'code': code,
      'line': 0,
      'column': 0,
      'startLine': ?startLine,
      'endLine': ?endLine,
    });
    return EditResult.fromJson(j);
  }

  Future<Uint8List?> consolasFont() async {
    try {
      final res = await _http.get(_api('fonts/consolas'), headers: _headers).timeout(const Duration(seconds: 20));
      return res.statusCode == 200 ? res.bodyBytes : null;
    } catch (_) {
      return null;
    }
  }

  /// Compiles and runs [code]. With [closeStdin] the [stdin] text is the whole input; otherwise the program
  /// stays interactive and more input can be sent with [RunHandle.sendInput].
  RunHandle run({
    required Language language,
    required String languageVersion,
    required String code,
    String? stdin,
    bool closeStdin = false,
    String configuration = 'Debug',
    bool nativeAot = false,
    bool debug = false,
    Iterable<int> breakpoints = const [],
    bool stopOnEntry = false,
  }) {
    final wsBase = baseUri.replace(scheme: baseUri.scheme == 'https' ? 'wss' : 'ws');
    final uri = wsBase.replace(
      path: '${wsBase.path.replaceAll(RegExp(r'/+$'), '')}/api/run',
      queryParameters: _token == null ? null : {'token': _token},
    );
    final channel = WebSocketChannel.connect(uri);
    final handle = RunHandle._(channel);
    channel.ready.then((_) {
      channel.sink.add(
        jsonEncode({
          'type': 'run',
          'language': language.id,
          'languageVersion': languageVersion,
          'code': code,
          if (stdin != null && stdin.isNotEmpty) 'stdin': stdin,
          'closeStdin': closeStdin,
          'configuration': configuration,
          if (nativeAot) 'nativeAot': true,
          if (debug) ...{'debug': true, 'breakpoints': breakpoints.toList(), 'stopOnEntry': stopOnEntry},
        }),
      );
    }, onError: (Object e) => handle._fail('서버에 연결할 수 없습니다: $e'));
    return handle;
  }

  void close() => _http.close();
}

class RunHandle {
  RunHandle._(this._channel) {
    _sub = _channel.stream.listen(_onMessage, onError: (Object e) => _fail('연결 오류: $e'), onDone: _onDone);
  }

  final WebSocketChannel _channel;
  late final StreamSubscription<dynamic> _sub;
  final _events = StreamController<RunEvent>();
  bool _exited = false;
  bool _closed = false;

  Stream<RunEvent> get events => _events.stream;

  void _onMessage(dynamic raw) {
    final m = jsonDecode(raw as String) as Map<String, dynamic>;
    final type = m['type'] as String?;
    final data = m['data'] as String? ?? '';
    final RunEvent? e = switch (type) {
      'status' => RunStatus(data, buildMs: (m['buildMs'] as num?)?.toInt(), success: m['success'] as bool? ?? true),
      'build' => RunBuildOutput(data),
      'diagnostics' => RunDiagnostics([
        for (final d in (m['diagnostics'] as List? ?? const [])) Diagnostic.fromJson(d as Map<String, dynamic>),
      ], (m['compileMs'] as num?)?.toInt() ?? 0),
      'started' => const RunStarted(),
      'stdout' => RunOutput(data),
      'stderr' => RunOutput(data, isError: true),
      'notice' => RunNotice(data),
      'debug' => RunDebug(data, reason: m['reason'] as String?, error: m['error'] as String?),
      'stopped' => RunStopped(DebugStop.fromJson(m)),
      'continued' => const RunContinued(),
      'error' => RunNotice(data, isError: true),
      'exit' => RunExit(
        code: (m['code'] as num?)?.toInt(),
        elapsedMs: (m['elapsedMs'] as num?)?.toInt(),
        compileFailed: m['compileFailed'] as bool? ?? false,
        buildFailed: m['buildFailed'] as bool? ?? false,
      ),
      _ => null,
    };
    if (e == null) return;
    if (e is RunExit) _exited = true;
    _events.add(e);
  }

  void _fail(String message) {
    if (_events.isClosed) return;
    _events.add(RunNotice(message, isError: true));
    _onDone();
  }

  void _onDone() {
    if (_events.isClosed) return;
    if (!_exited) {
      _exited = true;
      _events.add(const RunExit());
    }
    _events.close();
    _closed = true;
  }

  void _send(Map<String, dynamic> m) {
    if (_closed) return;
    try {
      _channel.sink.add(jsonEncode(m));
    } catch (_) {}
  }

  void sendInput(String text) => _send({'type': 'stdin', 'data': text});
  void sendEof() => _send({'type': 'eof'});
  void kill() => _send({'type': 'kill'});

  /// continue, stepIn, stepOver, stepOut or pause.
  void debug(String action) => _send({'type': 'debug', 'action': action});
  void setBreakpoints(Iterable<int> lines) => _send({'type': 'breakpoints', 'lines': lines.toList()});

  void close() {
    _closed = true;
    _sub.cancel();
    _channel.sink.close();
    if (!_events.isClosed) {
      if (!_exited) _events.add(const RunExit());
      _events.close();
    }
  }
}
