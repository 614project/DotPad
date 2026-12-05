/// Data exchanged with DotPad.Server.
library;

enum Severity { error, warning, info }

class Diagnostic {
  const Diagnostic({
    required this.severity,
    required this.id,
    required this.message,
    required this.startLine,
    required this.startColumn,
    required this.endLine,
    required this.endColumn,
  });

  final Severity severity;
  final String id;
  final String message;
  final int startLine;
  final int startColumn;
  final int endLine;
  final int endColumn;

  factory Diagnostic.fromJson(Map<String, dynamic> j) => Diagnostic(
    severity: switch (j['severity']) {
      'error' => Severity.error,
      'warning' => Severity.warning,
      _ => Severity.info,
    },
    id: j['id'] as String? ?? '',
    message: j['message'] as String? ?? '',
    startLine: j['startLine'] as int? ?? 0,
    startColumn: j['startColumn'] as int? ?? 0,
    endLine: j['endLine'] as int? ?? 0,
    endColumn: j['endColumn'] as int? ?? 0,
  );
}

class CompletionItem {
  const CompletionItem({
    required this.label,
    required this.insertText,
    required this.kind,
    this.detail = '',
    this.sortText = '',
  });

  final String label;
  final String insertText;
  final String kind;
  final String detail;
  final String sortText;

  factory CompletionItem.fromJson(Map<String, dynamic> j) => CompletionItem(
    label: j['label'] as String? ?? '',
    insertText: j['insertText'] as String? ?? j['label'] as String? ?? '',
    kind: j['kind'] as String? ?? 'text',
    detail: j['detail'] as String? ?? '',
    sortText: j['sortText'] as String? ?? '',
  );
}

class CompletionList {
  const CompletionList({required this.items, required this.line, required this.startColumn});

  final List<CompletionItem> items;
  final int line;
  final int startColumn;

  factory CompletionList.fromJson(Map<String, dynamic> j) => CompletionList(
    items: [for (final i in (j['items'] as List? ?? const [])) CompletionItem.fromJson(i as Map<String, dynamic>)],
    line: j['startLine'] as int? ?? 0,
    startColumn: j['startColumn'] as int? ?? 0,
  );
}

class LanguageInfo {
  const LanguageInfo({required this.id, required this.name, required this.versions, required this.defaultVersion});

  final String id;
  final String name;
  final List<String> versions;
  final String defaultVersion;

  factory LanguageInfo.fromJson(Map<String, dynamic> j) => LanguageInfo(
    id: j['id'] as String,
    name: j['name'] as String? ?? j['id'] as String,
    versions: [for (final v in (j['versions'] as List? ?? const [])) v as String],
    defaultVersion: j['defaultVersion'] as String? ?? 'latest',
  );
}

class ServerInfo {
  const ServerInfo({
    required this.serverVersion,
    required this.runtimeVersion,
    required this.sdkVersion,
    required this.os,
    required this.authRequired,
    required this.consolasAvailable,
    required this.languages,
  });

  final String serverVersion;
  final String runtimeVersion;
  final String? sdkVersion;
  final String os;
  final bool authRequired;
  final bool consolasAvailable;
  final Map<String, LanguageInfo> languages;

  factory ServerInfo.fromJson(Map<String, dynamic> j) => ServerInfo(
    serverVersion: j['serverVersion'] as String? ?? '',
    runtimeVersion: j['runtimeVersion'] as String? ?? '',
    sdkVersion: j['sdkVersion'] as String?,
    os: j['os'] as String? ?? '',
    authRequired: j['authRequired'] as bool? ?? false,
    consolasAvailable: j['consolasAvailable'] as bool? ?? false,
    languages: {
      for (final l in (j['languages'] as List? ?? const []))
        (l as Map<String, dynamic>)['id'] as String: LanguageInfo.fromJson(l),
    },
  );
}

/// Events produced while a program runs.
sealed class RunEvent {
  const RunEvent();
}

class RunStatus extends RunEvent {
  const RunStatus(this.phase);
  final String phase;
}

class RunDiagnostics extends RunEvent {
  const RunDiagnostics(this.diagnostics, this.compileMs);
  final List<Diagnostic> diagnostics;
  final int compileMs;
}

class RunStarted extends RunEvent {
  const RunStarted();
}

class RunOutput extends RunEvent {
  const RunOutput(this.text, {this.isError = false});
  final String text;
  final bool isError;
}

class RunNotice extends RunEvent {
  const RunNotice(this.text, {this.isError = false});
  final String text;
  final bool isError;
}

class RunExit extends RunEvent {
  const RunExit({this.code, this.elapsedMs, this.compileFailed = false});
  final int? code;
  final int? elapsedMs;
  final bool compileFailed;
}
