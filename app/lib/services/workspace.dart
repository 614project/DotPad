import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

import '../core/console_buffer.dart';
import '../core/language.dart';
import '../core/project.dart';
import '../core/protocol.dart';
import 'client.dart';
import 'completion.dart';
import 'connection.dart';
import 'project_store.dart';
import 'settings.dart';

enum RunPhase {
  idle,
  compiling,

  /// Native AOT build.
  building,
  running,
}

enum BottomTab { console, input, problems }

/// Everything DotPad keeps for an open project: the editing controller (with its undo history),
/// diagnostics, console output and the running program.
class ProjectSession extends ChangeNotifier {
  ProjectSession(this.workspace, this.project) {
    controller = CodeLineEditingController.fromTextWithSpanBuilder(
      project.code,
      options: const CodeLineOptions(indentSize: 4),
      spanBuilder: _buildSpan,
    );
    _lastText = project.code;
    controller.addListener(_onChanged);
    completion = CompletionEngine(this);
  }

  final Workspace workspace;
  final Project project;
  late final CodeLineEditingController controller;
  late final CompletionEngine completion;
  final ConsoleBuffer console = ConsoleBuffer();
  final CodeScrollController scroll = CodeScrollController();
  final FocusNode focusNode = FocusNode(debugLabel: 'editor');

  List<Diagnostic> diagnostics = const [];
  RunPhase phase = RunPhase.idle;
  bool stdinOpen = false;
  int? lastExitCode;
  int? lastCompileMs;
  int? lastRunMs;
  BottomTab tab = BottomTab.console;

  RunHandle? _run;
  String _lastText = '';
  Timer? _saveTimer;
  Timer? _diagTimer;
  int _diagSeq = 0;

  int get errorCount => diagnostics.where((d) => d.severity == Severity.error).length;
  int get warningCount => diagnostics.where((d) => d.severity == Severity.warning).length;
  bool get isBusy => phase != RunPhase.idle;

  void _onChanged() {
    final text = controller.text;
    if (text == _lastText) {
      notifyListeners(); // caret moved: status bar
      return;
    }
    _lastText = text;
    project.code = text;
    project.modified = DateTime.now();
    completion.invalidate();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), save);
    scheduleDiagnostics();
    notifyListeners();
  }

  Future<void> save() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    await workspace.store.saveCode(project);
  }

  void setTab(BottomTab t) {
    tab = t;
    notifyListeners();
  }

  void setLanguageVersion(String v) {
    project.languageVersion = v;
    workspace.store.saveMeta(project);
    completion.invalidate();
    scheduleDiagnostics(immediate: true);
    notifyListeners();
  }

  void setRelease(bool release) {
    project.release = release;
    workspace.store.saveMeta(project);
    notifyListeners();
  }

  void setNativeAot(bool nativeAot) {
    project.nativeAot = nativeAot;
    workspace.store.saveMeta(project);
    notifyListeners();
  }

  void setStdin(String text) {
    project.stdin = text;
    workspace.store.saveMeta(project);
  }

  void setUseStdin(bool v) {
    project.useStdin = v;
    workspace.store.saveMeta(project);
    notifyListeners();
  }

  void scheduleDiagnostics({bool immediate = false}) {
    _diagTimer?.cancel();
    if (!workspace.settings.liveDiagnostics && !immediate) return;
    _diagTimer = Timer(Duration(milliseconds: immediate ? 0 : 350), refreshDiagnostics);
  }

  Future<void> refreshDiagnostics() async {
    final client = workspace.connection.client;
    if (client == null) return;
    final seq = ++_diagSeq;
    final code = controller.text;
    try {
      final result = await client.diagnostics(project.language, project.languageVersion, code);
      if (seq != _diagSeq || code != controller.text) return;
      _setDiagnostics(result);
    } catch (_) {
      // Transient: the next edit retries.
    }
  }

  void _setDiagnostics(List<Diagnostic> d) {
    diagnostics = d;
    controller.forceRepaint();
    notifyListeners();
  }

  // ---------------------------------------------------------------- run

  Future<void> run() async {
    final client = workspace.connection.client;
    if (client == null) {
      console.clear();
      console.appendLine(ConsoleKind.systemError, '서버에 연결되지 않았습니다. ${workspace.connection.error ?? ''}');
      setTab(BottomTab.console);
      return;
    }
    if (isBusy) stop();
    await save();
    _diagTimer?.cancel();
    _diagSeq++;

    final usePreset = project.useStdin;
    final info = workspace.connection.info;
    var nativeAot = project.nativeAot;
    console.clear();
    if (nativeAot && info != null && !info.nativeAot) {
      nativeAot = false;
      console.appendLine(
        ConsoleKind.systemError,
        'Native AOT 를 쓸 수 없어 JIT 로 실행합니다: ${nativeAotUnavailableText(info.nativeAotUnavailableReason)}',
      );
    }
    console.appendLine(
      ConsoleKind.system,
      '▶ ${project.fileName}  ·  ${project.language.displayName} ${project.languageVersion}  ·  ${project.configuration}'
      '${nativeAot ? '  ·  Native AOT' : ''}${usePreset ? '  ·  미리 지정한 입력 사용' : ''}',
    );
    int? buildMs;
    phase = RunPhase.compiling;
    stdinOpen = false;
    lastExitCode = null;
    tab = BottomTab.console;
    notifyListeners();

    final handle = client.run(
      language: project.language,
      languageVersion: project.languageVersion,
      code: controller.text,
      stdin: usePreset ? project.stdin : null,
      closeStdin: usePreset,
      configuration: project.configuration,
      nativeAot: nativeAot,
    );
    _run = handle;
    await for (final e in handle.events) {
      if (!identical(_run, handle)) break;
      switch (e) {
        case RunStatus(phase: 'building'):
          phase = RunPhase.building;
          console.appendLine(ConsoleKind.system, '⚙ Native AOT 빌드 중… (처음 한 번은 패키지를 내려받느라 오래 걸릴 수 있습니다)');
          notifyListeners();
        case RunStatus(phase: 'built', buildMs: final ms?, :final success):
          if (success) {
            console.appendLine(ConsoleKind.system, '✓ 네이티브 빌드 ${(ms / 1000).toStringAsFixed(1)} 초');
            buildMs = ms;
          }
        case RunStatus():
          break;
        case RunBuildOutput(:final text):
          final isError = RegExp(r'\berror\b', caseSensitive: false).hasMatch(text);
          console.appendLine(isError ? ConsoleKind.systemError : ConsoleKind.system, '  $text');
        case RunDiagnostics(:final diagnostics, :final compileMs):
          lastCompileMs = compileMs;
          _setDiagnostics(diagnostics);
        case RunStarted():
          phase = RunPhase.running;
          stdinOpen = !usePreset;
          notifyListeners();
        case RunOutput(:final text, :final isError):
          console.append(isError ? ConsoleKind.stderr : ConsoleKind.stdout, text);
        case RunNotice(:final text, :final isError):
          console.appendLine(isError ? ConsoleKind.systemError : ConsoleKind.system, text);
        case RunExit(:final code, :final elapsedMs, :final compileFailed, :final buildFailed):
          if (buildFailed) {
            console.appendLine(ConsoleKind.systemError, '✕ Native AOT 빌드 실패');
          } else if (compileFailed) {
            final errors = diagnostics.where((d) => d.severity == Severity.error).toList();
            console.appendLine(ConsoleKind.systemError, '✕ 빌드 실패 — 오류 ${errors.length}개');
            for (final d in errors.take(20)) {
              console.appendLine(
                ConsoleKind.stderr,
                '  (${d.startLine + 1},${d.startColumn + 1}) ${d.id}: ${d.message}',
              );
            }
          } else if (code != null) {
            lastExitCode = code;
            lastRunMs = elapsedMs;
            console.appendLine(
              code == 0 ? ConsoleKind.success : ConsoleKind.systemError,
              '■ 종료 코드 $code  ·  ${elapsedMs ?? 0} ms${lastCompileMs != null ? '  ·  컴파일 $lastCompileMs ms' : ''}'
              '${buildMs != null ? '  ·  네이티브 빌드 ${(buildMs / 1000).toStringAsFixed(1)} 초' : ''}',
            );
          }
      }
      if (e is RunExit) break;
    }
    if (identical(_run, handle)) {
      _run = null;
      phase = RunPhase.idle;
      stdinOpen = false;
      notifyListeners();
    }
    handle.close();
  }

  void stop() {
    final h = _run;
    if (h == null) return;
    h.kill();
    Timer(const Duration(seconds: 2), () {
      if (identical(_run, h)) {
        h.close();
        _run = null;
        phase = RunPhase.idle;
        stdinOpen = false;
        notifyListeners();
      }
    });
  }

  void sendInput(String line) {
    final h = _run;
    if (h == null || !stdinOpen) return;
    console.append(ConsoleKind.input, '$line\n');
    h.sendInput('$line\n');
  }

  void sendEof() {
    final h = _run;
    if (h == null || !stdinOpen) return;
    stdinOpen = false;
    console.appendLine(ConsoleKind.system, '^Z (입력 종료)');
    h.sendEof();
    notifyListeners();
  }

  /// Moves the caret to a diagnostic and focuses the editor.
  void reveal(int line, int column) {
    if (controller.lineCount == 0) return;
    final l = line.clamp(0, controller.lineCount - 1);
    final c = column.clamp(0, controller.codeLines[l].text.length);
    controller.selection = CodeLineSelection.collapsed(index: l, offset: c);
    controller.makeCursorCenterIfInvisible();
    focusNode.requestFocus();
  }

  /// The most severe diagnostic touching the caret line.
  Diagnostic? get diagnosticAtCaret {
    final line = controller.selection.extentIndex;
    Diagnostic? best;
    for (final d in diagnostics) {
      if (line < d.startLine || line > d.endLine) continue;
      if (best == null || d.severity.index < best.severity.index) best = d;
    }
    return best;
  }

  // ---------------------------------------------------------------- squiggles

  TextSpan _buildSpan({
    required BuildContext context,
    required int index,
    required CodeLine codeLine,
    required TextSpan textSpan,
    required TextStyle style,
  }) {
    if (diagnostics.isEmpty) return textSpan;
    final length = codeLine.text.length;
    final ranges = <(int, int, Severity)>[];
    for (final d in diagnostics) {
      if (index < d.startLine || index > d.endLine) continue;
      var s = index == d.startLine ? d.startColumn : 0;
      var e = index == d.endLine ? d.endColumn : length;
      s = s.clamp(0, length);
      e = e.clamp(0, length);
      if (e <= s) {
        // Zero-width diagnostics (e.g. "; expected") get one character of underline.
        if (length == 0) continue;
        if (s >= length) s = length - 1;
        e = s + 1;
      }
      ranges.add((s, e, d.severity));
    }
    if (ranges.isEmpty) return textSpan;

    final segments = <(String, TextStyle)>[];
    void flatten(InlineSpan span, TextStyle inherited) {
      if (span is! TextSpan) return;
      final st = span.style == null ? inherited : inherited.merge(span.style);
      if (span.text != null && span.text!.isNotEmpty) segments.add((span.text!, st));
      for (final c in span.children ?? const <InlineSpan>[]) {
        flatten(c, st);
      }
    }

    flatten(textSpan, style);

    Severity? severityAt(int i) {
      Severity? best;
      for (final r in ranges) {
        if (i >= r.$1 && i < r.$2 && (best == null || r.$3.index < best.index)) best = r.$3;
      }
      return best;
    }

    final children = <TextSpan>[];
    var pos = 0;
    for (final (text, st) in segments) {
      var runStart = 0;
      Severity? current = severityAt(pos);
      for (var i = 1; i <= text.length; i++) {
        final next = i < text.length ? severityAt(pos + i) : null;
        if (i == text.length || next != current) {
          final piece = text.substring(runStart, i);
          children.add(
            TextSpan(
              text: piece,
              style: current == null
                  ? st
                  : st.copyWith(
                      decoration: TextDecoration.underline,
                      decorationStyle: TextDecorationStyle.wavy,
                      decorationThickness: 1.4,
                      decorationColor: switch (current) {
                        Severity.error => const Color(0xFFF87171),
                        Severity.warning => const Color(0xFFFBBF24),
                        Severity.info => const Color(0xFF60A5FA),
                      },
                    ),
            ),
          );
          runStart = i;
          current = next;
        }
      }
      pos += text.length;
    }
    return TextSpan(style: style, children: children);
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _diagTimer?.cancel();
    _run?.close();
    controller.removeListener(_onChanged);
    controller.dispose();
    scroll.dispose();
    focusNode.dispose();
    completion.dispose();
    console.dispose();
    super.dispose();
  }
}

/// Why a server cannot build with Native AOT, for people.
String nativeAotUnavailableText(String? reason) => switch (reason) {
  'android' => 'Android 에서는 지원되지 않습니다',
  'no-sdk' => '.NET SDK(MSBuild)가 없습니다',
  'no-toolchain' => switch (defaultTargetPlatform) {
    TargetPlatform.windows => 'Visual Studio 의 "C++를 사용한 데스크톱 개발" 구성 요소가 필요합니다',
    TargetPlatform.macOS => 'Xcode 명령줄 도구가 필요합니다 (xcode-select --install)',
    _ => 'clang (또는 gcc) 과 zlib 개발 패키지가 필요합니다',
  },
  'disabled' => '서버에서 꺼져 있습니다 (DOTPAD_NATIVE_AOT=0)',
  'old-server' => '서버가 Native AOT 를 지원하지 않는 버전입니다',
  _ => '지원되지 않습니다',
};

/// The set of projects and the active one.
class Workspace extends ChangeNotifier {
  Workspace(this.settings, this.connection, this.store) {
    connection.addListener(_onConnection);
  }

  final AppSettings settings;
  final ServerConnection connection;
  final ProjectStore store;

  List<Project> projects = [];
  ProjectSession? active;
  final Map<Project, ProjectSession> _sessions = {};
  final List<Project> _mru = [];
  bool loaded = false;

  ConnectionStatus _lastStatus = ConnectionStatus.idle;

  void _onConnection() {
    final status = connection.status;
    if (status == ConnectionStatus.connected && _lastStatus != ConnectionStatus.connected) {
      for (final s in _sessions.values) {
        s.completion.invalidate();
      }
      active?.scheduleDiagnostics(immediate: true);
    }
    _lastStatus = status;
    notifyListeners();
  }

  /// Projects ordered by most recent use (for the quick switcher).
  List<Project> get recent => [..._mru.where(projects.contains), ...projects.where((p) => !_mru.contains(p))];

  List<Project> get sorted => [...projects]
    ..sort((a, b) {
      final n = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return n != 0 ? n : a.language.index.compareTo(b.language.index);
    });

  Future<void> load() async {
    projects = await store.loadAll();
    if (projects.isEmpty) {
      for (final lang in Language.values) {
        final p = Project(name: 'Hello', language: lang, code: lang.template);
        if (lang == Language.csharp) {
          p.stdin = 'DotPad';
        }
        projects.add(p);
        await store.saveCode(p);
        await store.saveMeta(p);
      }
    }
    loaded = true;
    final last = settings.lastProject;
    final first = projects.firstWhere((p) => p.fileName == last, orElse: () => sorted.first);
    open(first);
  }

  ProjectSession sessionFor(Project p) => _sessions.putIfAbsent(p, () => ProjectSession(this, p));

  void open(Project p) {
    if (active?.project == p) return;
    active?.save();
    final s = sessionFor(p);
    active = s;
    _mru
      ..remove(p)
      ..insert(0, p);
    settings.lastProject = p.fileName;
    s.scheduleDiagnostics(immediate: true);
    _evict();
    notifyListeners();
  }

  /// Keeps the most recently used sessions (and their undo history) in memory.
  void _evict() {
    const keep = 24;
    if (_sessions.length <= keep) return;
    for (final p in _mru.skip(keep).toList()) {
      final s = _sessions.remove(p);
      if (s != null && !s.isBusy) {
        s.save();
        s.dispose();
      } else if (s != null) {
        _sessions[p] = s;
      }
    }
  }

  String uniqueName(String base, Language lang, {Project? except}) {
    var name = base;
    var i = 2;
    while (projects.any((p) => p != except && p.language == lang && p.name.toLowerCase() == name.toLowerCase())) {
      name = '$base$i';
      i++;
    }
    return name;
  }

  Future<Project> create(String rawName, Language lang, {String? code, String? languageVersion}) async {
    final name = uniqueName(Project.sanitizeName(rawName), lang);
    final p = Project(
      name: name,
      language: lang,
      code: code ?? lang.template,
      languageVersion: languageVersion ?? 'latest',
    );
    projects.add(p);
    await store.saveCode(p);
    await store.saveMeta(p);
    open(p);
    return p;
  }

  Future<void> duplicate(Project src) async {
    await sessionFor(src).save();
    final p = await create('${src.name}_copy', src.language, code: src.code, languageVersion: src.languageVersion);
    p
      ..stdin = src.stdin
      ..useStdin = src.useStdin;
    await store.saveMeta(p);
  }

  Future<void> rename(Project p, String rawName) async {
    final name = uniqueName(Project.sanitizeName(rawName), p.language, except: p);
    if (name == p.name) return;
    await _sessions[p]?.save();
    await store.rename(p, name);
    if (active?.project == p) settings.lastProject = p.fileName;
    notifyListeners();
  }

  Future<void> delete(Project p) async {
    final s = _sessions.remove(p);
    s?.stop();
    projects.remove(p);
    _mru.remove(p);
    await store.delete(p);
    if (active?.project == p) {
      active = null;
      if (projects.isNotEmpty) {
        open(recent.first);
      }
    }
    s?.dispose();
    notifyListeners();
  }

  Future<void> saveAll() async {
    for (final s in _sessions.values) {
      await s.save();
    }
  }

  @override
  void dispose() {
    connection.removeListener(_onConnection);
    for (final s in _sessions.values) {
      s.dispose();
    }
    super.dispose();
  }
}
