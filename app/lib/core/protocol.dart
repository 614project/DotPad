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
    this.nativeAot = false,
    this.nativeAotUnavailableReason,
  });

  /// Whether runs can be built with Native AOT on this server, and if not why
  /// (disabled, android, no-sdk, no-toolchain).
  final bool nativeAot;
  final String? nativeAotUnavailableReason;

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
    nativeAot: (j['nativeAot'] as Map?)?['available'] as bool? ?? false,
    nativeAotUnavailableReason:
        (j['nativeAot'] as Map?)?['reason'] as String? ?? (j['nativeAot'] == null ? 'old-server' : null),
  );
}

/// Events produced while a program runs.
sealed class RunEvent {
  const RunEvent();
}

class RunStatus extends RunEvent {
  const RunStatus(this.phase, {this.buildMs, this.success = true});

  /// compiling, building (Native AOT), built.
  final String phase;
  final int? buildMs;
  final bool success;
}

/// A line of Native AOT build output.
class RunBuildOutput extends RunEvent {
  const RunBuildOutput(this.text);
  final String text;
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
  const RunExit({this.code, this.elapsedMs, this.compileFailed = false, this.buildFailed = false});
  final int? code;
  final int? elapsedMs;
  final bool compileFailed;

  /// The Native AOT build failed (or is unavailable) after a successful compile.
  final bool buildFailed;
}

/// The debugger's state for a run: `on`, or why the run is not debugged (`unavailable` with a [reason],
/// `failed` with an [error]); the program then runs normally.
class RunDebug extends RunEvent {
  const RunDebug(this.state, {this.reason, this.error});
  final String state;
  final String? reason;
  final String? error;
}

class RunStopped extends RunEvent {
  const RunStopped(this.stop);
  final DebugStop stop;
}

class RunContinued extends RunEvent {
  const RunContinued();
}

/// A variable shown while paused: [value] is a one-line summary; collections and objects have [children].
class DebugVariable {
  const DebugVariable({required this.name, required this.type, required this.value, this.children = const []});

  final String name;
  final String type;
  final String value;
  final List<DebugVariable> children;

  factory DebugVariable.fromJson(Map<String, dynamic> j) => DebugVariable(
    name: j['n'] as String? ?? '',
    type: j['t'] as String? ?? '',
    value: j['v'] as String? ?? '',
    children: [for (final c in (j['c'] as List? ?? const [])) DebugVariable.fromJson(c as Map<String, dynamic>)],
  );
}

class DebugFrame {
  const DebugFrame({required this.name, required this.line});

  final String name;

  /// 0-based line of the statement the frame is at.
  final int line;

  factory DebugFrame.fromJson(Map<String, dynamic> j) =>
      DebugFrame(name: j['name'] as String? ?? '', line: (j['line'] as num?)?.toInt() ?? 0);
}

/// Where and why a debugged program paused. Lines and columns are 0-based.
class DebugStop {
  const DebugStop({
    required this.reason,
    required this.line,
    this.column = 0,
    int? endLine,
    this.endColumn = 0,
    this.exception,
    this.locals = const [],
    this.stack = const [],
  }) : endLine = endLine ?? line;

  /// breakpoint, step, pause or exception.
  final String reason;
  final String? exception;
  final int? line;
  final int column;
  final int? endLine;
  final int endColumn;
  final List<DebugVariable> locals;

  /// Innermost frame first.
  final List<DebugFrame> stack;

  /// The same stop with another [reason].
  factory DebugStop.fromStop(DebugStop s, {required String reason}) => DebugStop(
    reason: reason,
    line: s.line,
    column: s.column,
    endLine: s.endLine,
    endColumn: s.endColumn,
    exception: s.exception,
    locals: s.locals,
    stack: s.stack,
  );

  factory DebugStop.fromJson(Map<String, dynamic> j) => DebugStop(
    reason: j['reason'] as String? ?? 'step',
    exception: j['exception'] as String?,
    line: (j['line'] as num?)?.toInt(),
    column: (j['column'] as num?)?.toInt() ?? 0,
    endLine: (j['endLine'] as num?)?.toInt(),
    endColumn: (j['endColumn'] as num?)?.toInt() ?? 0,
    locals: [for (final l in (j['locals'] as List? ?? const [])) DebugVariable.fromJson(l as Map<String, dynamic>)],
    stack: [for (final f in (j['stack'] as List? ?? const [])) DebugFrame.fromJson(f as Map<String, dynamic>)],
  );
}

/// A range of the document; [isDefinition] marks where the symbol is declared.
class SymbolSpan {
  const SymbolSpan(this.line, this.column, this.endLine, this.endColumn, {this.isDefinition = false});

  factory SymbolSpan.fromJson(Map<String, dynamic> j) => SymbolSpan(
    j['line'] as int? ?? 0,
    j['column'] as int? ?? 0,
    j['endLine'] as int? ?? 0,
    j['endColumn'] as int? ?? 0,
    isDefinition: j['isDefinition'] as bool? ?? false,
  );

  final int line;
  final int column;
  final int endLine;
  final int endColumn;
  final bool isDefinition;
}

/// The symbol at a position (rename, go to definition, find all references, quick info).
class SymbolInfo {
  const SymbolInfo({
    required this.name,
    required this.kind,
    required this.display,
    this.documentation = '',
    this.canRename = false,
    this.reason = '',
    this.origin = '',
    this.references = const [],
  });

  factory SymbolInfo.fromJson(Map<String, dynamic> j) => SymbolInfo(
    name: j['name'] as String? ?? '',
    kind: j['kind'] as String? ?? '',
    display: j['display'] as String? ?? '',
    documentation: j['documentation'] as String? ?? '',
    canRename: j['canRename'] as bool? ?? false,
    reason: j['reason'] as String? ?? '',
    origin: j['origin'] as String? ?? '',
    references: [
      for (final r in (j['references'] as List? ?? const [])) SymbolSpan.fromJson(r as Map<String, dynamic>),
    ],
  );

  final String name;
  final String kind;
  final String display;
  final String documentation;
  final bool canRename;
  final String reason;

  /// The assembly that declares the symbol, when it is not this document.
  final String origin;
  final List<SymbolSpan> references;

  SymbolSpan? get definition {
    for (final r in references) {
      if (r.isDefinition) return r;
    }
    return null;
  }
}

/// The new code of a rename or a format, or why it failed.
class EditResult {
  const EditResult({required this.success, this.code = '', this.error = '', this.warning = ''});

  factory EditResult.fromJson(Map<String, dynamic> j) => EditResult(
    success: j['success'] as bool? ?? false,
    code: j['code'] as String? ?? '',
    error: j['error'] as String? ?? '',
    warning: j['warning'] as String? ?? '',
  );

  final bool success;
  final String code;
  final String error;
  final String warning;
}
