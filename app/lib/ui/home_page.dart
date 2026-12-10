import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/language.dart';
import '../core/protocol.dart';
import '../platform/platform.dart' as platform;
import '../platform/window_chrome.dart';
import '../services/connection.dart';
import '../services/editor_keymap.dart';
import '../services/settings.dart';
import '../services/workspace.dart';
import 'camera_hole.dart';
import 'common.dart';
import 'console_panel.dart';
import 'debug_panel.dart';
import 'dialogs.dart';
import 'editor_pane.dart';
import 'sidebar.dart';
import 'vs_keymap.dart';
import 'theme.dart';

class RunIntent extends Intent {
  const RunIntent();
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.settings, required this.connection, required this.workspace});

  final AppSettings settings;
  final ServerConnection connection;
  final Workspace workspace;

  @override
  State<HomePage> createState() => _HomePageState();
}

enum _MobileView { code, console }

class _HomePageState extends State<HomePage> {
  final _scaffold = GlobalKey<ScaffoldState>();
  bool _panelVisible = true;
  late double _sidebarWidth = widget.settings.sidebarWidth;
  late double _panelFraction = widget.settings.panelFraction;
  _MobileView _mobileView = _MobileView.code;

  /// Phones: the problems list above the bottom tabs of the code view is open.
  bool _problemsOpen = false;

  Workspace get ws => widget.workspace;
  AppSettings get settings => widget.settings;

  /// Visual Studio's editor shortcuts and chords (Ctrl+K, Ctrl+C ...), while the editor has focus.
  late final EditorKeymap _keymap = EditorKeymap(
    visualStudioCommands(
      active: () => ws.active,
      goToLine: (s) => showGoToLineDialog(context, s),
      goToAll: () => showQuickSwitcher(context, ws),
      toggleWordWrap: () => settings.wordWrap = !settings.wordWrap,
      showPanel: _showPanel,
      lineHeight: () => settings.editorFontSize * 1.5,
    ),
  );

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onFunctionKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onFunctionKey);
    _keymap.dispose();
    super.dispose();
  }

  /// Run and debugger keys work wherever focus is (the variables view, the console, or nowhere after the focused
  /// field went away), as long as no dialog is open.
  bool _onFunctionKey(KeyEvent e) {
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final s = ws.active;
    if (s != null && s.focusNode.hasFocus) {
      if (_keymap.handle(e, HardwareKeyboard.instance)) return true;
      if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape && s.language.quickInfo.value != null) {
        s.language.hideQuickInfo();
        return true;
      }
    } else {
      _keymap.cancel();
    }
    if (e is! KeyDownEvent) return false;
    for (final MapEntry(key: activator, value: action) in _functionKeys.entries) {
      if (activator.accepts(e, HardwareKeyboard.instance)) {
        action();
        return true;
      }
    }
    return false;
  }

  Map<SingleActivator, VoidCallback> get _functionKeys => {
    const SingleActivator(LogicalKeyboardKey.f5): _startOrContinue,
    const SingleActivator(LogicalKeyboardKey.f5, shift: true): _stop,
    const SingleActivator(LogicalKeyboardKey.f5, control: true): _run,
    const SingleActivator(LogicalKeyboardKey.f5, control: true, shift: true): _restartDebug,
    const SingleActivator(LogicalKeyboardKey.f9): _toggleBreakpoint,
    const SingleActivator(LogicalKeyboardKey.f10): () => _debugAction('stepOver'),
    const SingleActivator(LogicalKeyboardKey.f11): () => _debugAction('stepIn'),
    const SingleActivator(LogicalKeyboardKey.f11, shift: true): () => _debugAction('stepOut'),
  };

  void _run() {
    final s = ws.active;
    if (s == null) return;
    setState(() {
      _panelVisible = true;
      _mobileView = _MobileView.console;
    });
    s.run();
  }

  void _stop() => ws.active?.stop();

  void _showPanel() => setState(() => _panelVisible = true);

  /// F5: continue when paused, otherwise start (debugging when there are breakpoints).
  void _startOrContinue() {
    final s = ws.active;
    if (s == null) return;
    if (s.stopped == null && !s.isBusy && !(s.canDebug && s.project.breakpoints.isNotEmpty)) {
      _run();
      return;
    }
    _showPanel();
    s.startOrContinue();
  }

  void _debug() {
    final s = ws.active;
    if (s == null || !s.canDebug) return;
    _showPanel();
    s.run(debug: true);
  }

  void _restartDebug() {
    final s = ws.active;
    if (s == null) return;
    _showPanel();
    s.run(debug: s.canDebug);
  }

  void _debugAction(String action) {
    final s = ws.active;
    if (s == null) return;
    _showPanel();
    s.debugAction(action);
  }

  void _toggleBreakpoint() {
    final s = ws.active;
    if (s == null) return;
    s.toggleBreakpoint(s.controller.selection.extentIndex);
  }

  Map<ShortcutActivator, VoidCallback> get _bindings {
    // Function keys: see _onFunctionKey.
    final map = <ShortcutActivator, VoidCallback>{};
    for (final mod in [(control: true, meta: false), (control: false, meta: true)]) {
      SingleActivator k(LogicalKeyboardKey key, {bool shift = false}) =>
          SingleActivator(key, control: mod.control, meta: mod.meta, shift: shift);
      map.addAll({
        k(LogicalKeyboardKey.enter): _run,
        k(LogicalKeyboardKey.keyP): () => showQuickSwitcher(context, ws),
        k(LogicalKeyboardKey.keyN): () => showNewProjectDialog(context, ws),
        k(LogicalKeyboardKey.keyS): () => ws.active?.save(),
        k(LogicalKeyboardKey.keyB): () => settings.sidebarVisible = !settings.sidebarVisible,
        k(LogicalKeyboardKey.keyJ): () => setState(() => _panelVisible = !_panelVisible),
        k(LogicalKeyboardKey.comma): () =>
            showSettingsDialog(context, settings, widget.connection, session: widget.workspace.active),
        k(LogicalKeyboardKey.equal): () => settings.editorFontSize += 1,
        k(LogicalKeyboardKey.minus): () => settings.editorFontSize -= 1,
        k(LogicalKeyboardKey.tab): _cycleRecent,
      });
    }
    return map;
  }

  void _cycleRecent() {
    final recent = ws.recent;
    if (recent.length > 1) ws.open(recent[1]);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([ws, settings, widget.connection]),
      builder: (context, _) {
        final wide = MediaQuery.sizeOf(context).width >= 760;
        return CallbackShortcuts(
          bindings: _bindings,
          child: Scaffold(
            key: _scaffold,
            drawer: wide
                ? null
                : Drawer(
                    width: 290,
                    child: SafeArea(
                      child: Sidebar(workspace: ws, onOpened: () => Navigator.of(context).maybePop()),
                    ),
                  ),
            // The top bar takes the top inset itself (status bar, camera cutout), so that its colour reaches the
            // top of the screen.
            body: SafeArea(
              top: false,
              child: Column(
                children: [
                  _TopBar(
                    workspace: ws,
                    connection: widget.connection,
                    settings: settings,
                    wide: wide,
                    onMenu: () => wide
                        ? settings.sidebarVisible = !settings.sidebarVisible
                        : _scaffold.currentState?.openDrawer(),
                    onRun: _run,
                    onDebug: _debug,
                    onStop: _stop,
                  ),
                  if (ws.active case final s?)
                    ListenableBuilder(
                      listenable: s,
                      builder: (context, _) => s.isBusy && s.debugRequested
                          ? DebugToolbar(session: s, onStop: _stop, onRestart: _restartDebug)
                          : const SizedBox.shrink(),
                    ),
                  if (widget.connection.status == ConnectionStatus.error)
                    _ConnectionBanner(connection: widget.connection, settings: settings),
                  Expanded(child: wide ? _wideBody() : _narrowBody()),
                  if (wide && ws.active != null) _StatusBar(session: ws.active!, connection: widget.connection),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _editor() {
    final s = ws.active;
    if (s == null) {
      if (!ws.loaded) return const SizedBox.shrink();
      return Center(
        child: PillButton(icon: Icons.add, label: '새 프로젝트', onPressed: () => showNewProjectDialog(context, ws)),
      );
    }
    return EditorPane(
      session: s,
      fontSize: settings.editorFontSize,
      wordWrap: settings.wordWrap,
      enterAcceptsCompletion: settings.enterAcceptsCompletion,
      keymapHint: _keymap.hint,
    );
  }

  Widget _wideBody() {
    final c = DotPadColors.of(context);
    return Row(
      children: [
        if (settings.sidebarVisible) ...[
          SizedBox(
            width: _sidebarWidth,
            child: Sidebar(workspace: ws),
          ),
          Splitter(
            axis: Axis.horizontal,
            onDrag: (dx) => setState(() => _sidebarWidth = (_sidebarWidth + dx).clamp(170, 480)),
            onDragEnd: () => settings.sidebarWidth = _sidebarWidth,
          ),
        ],
        Expanded(
          // Not a LayoutBuilder: its builder is not re-run when only the active project changes.
          child: Builder(
            builder: (context) {
              final available = MediaQuery.sizeOf(context).height - MediaQuery.paddingOf(context).vertical - 48 - 26;
              final double panelHeight = (available * _panelFraction)
                  .clamp(110.0, math.max(110.0, available - 120))
                  .toDouble();
              return Column(
                children: [
                  Expanded(
                    child: Container(color: c.editor, child: _editor()),
                  ),
                  if (ws.active != null && _panelVisible) ...[
                    Splitter(
                      axis: Axis.vertical,
                      onDrag: (dy) =>
                          setState(() => _panelFraction = ((panelHeight - dy) / available).clamp(0.12, 0.8)),
                      onDragEnd: () => settings.panelFraction = _panelFraction,
                    ),
                    SizedBox(
                      height: panelHeight,
                      child: BottomPanel(
                        session: ws.active!,
                        consoleFontSize: settings.consoleFontSize,
                        onCollapse: () => setState(() => _panelVisible = false),
                      ),
                    ),
                  ] else if (ws.active != null)
                    _CollapsedPanelBar(session: ws.active!, onExpand: () => setState(() => _panelVisible = true)),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _narrowBody() => KeyboardVisibilityBuilder(builder: _narrowBodyFor);

  Widget _narrowBodyFor(BuildContext context, bool keyboard) {
    final c = DotPadColors.of(context);
    final s = ws.active;
    return Column(
      children: [
        Expanded(
          child: IndexedStack(
            index: _mobileView.index,
            children: [
              Container(color: c.editor, child: _editor()),
              if (s != null)
                BottomPanel(session: s, consoleFontSize: settings.consoleFontSize)
              else
                const SizedBox.shrink(),
            ],
          ),
        ),
        if (s != null && keyboard && _mobileView == _MobileView.code) MobileKeyBar(session: s),
        // Problems under the code; hidden while the on-screen keyboard is up (the key bar takes its place).
        if (s != null && !keyboard && _mobileView == _MobileView.code)
          _MobileProblems(
            session: s,
            open: _problemsOpen,
            onToggle: () => setState(() => _problemsOpen = !_problemsOpen),
            onRevealed: () => setState(() => _problemsOpen = false),
          ),
        if (!keyboard || _mobileView == _MobileView.console)
          Container(
            height: 50,
            decoration: BoxDecoration(
              color: c.surface,
              border: Border(top: BorderSide(color: c.border)),
            ),
            child: Row(
              children: [
                _mobileTab(_MobileView.code, Icons.code, '코드'),
                _mobileTab(_MobileView.console, Icons.terminal, s != null && s.isBusy ? '콘솔 •' : '콘솔'),
              ],
            ),
          ),
      ],
    );
  }

  Widget _mobileTab(_MobileView view, IconData icon, String label) {
    final c = DotPadColors.of(context);
    final selected = _mobileView == view;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _mobileView = view),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 20, color: selected ? c.accent : c.textMuted),
            Text(label, style: TextStyle(fontSize: 11, color: selected ? c.accent : c.textMuted)),
          ],
        ),
      ),
    );
  }
}

/// Phones: a bar with the error and warning counts and the first error under the code view; tapping it opens the
/// problems list, and picking a problem moves the caret there.
class _MobileProblems extends StatelessWidget {
  const _MobileProblems({required this.session, required this.open, required this.onToggle, required this.onRevealed});

  final ProjectSession session;
  final bool open;
  final VoidCallback onToggle;
  final VoidCallback onRevealed;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final errors = session.errorCount;
        final warnings = session.warningCount;
        final first =
            session.diagnostics.where((d) => d.severity == Severity.error).firstOrNull ??
            session.diagnostics.where((d) => d.severity == Severity.warning).firstOrNull;
        final style = TextStyle(fontSize: 12.5, color: c.textMuted);
        return Container(
          decoration: BoxDecoration(
            color: c.surface,
            border: Border(top: BorderSide(color: c.border)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: onToggle,
                child: SizedBox(
                  height: 38,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        Icon(Icons.cancel_outlined, size: 15, color: errors > 0 ? c.error : c.textFaint),
                        const SizedBox(width: 4),
                        Text('$errors', style: style),
                        const SizedBox(width: 10),
                        Icon(Icons.warning_amber_rounded, size: 15, color: warnings > 0 ? c.warning : c.textFaint),
                        const SizedBox(width: 4),
                        Text('$warnings', style: style),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            first == null ? '문제 없음' : '${first.startLine + 1}줄: ${first.message.replaceAll('\n', ' ')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: style.copyWith(
                              color: first == null
                                  ? c.textFaint
                                  : (first.severity == Severity.error ? c.error : c.warning),
                            ),
                          ),
                        ),
                        Icon(open ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up, size: 18, color: c.textMuted),
                      ],
                    ),
                  ),
                ),
              ),
              if (open)
                SizedBox(
                  height: (MediaQuery.sizeOf(context).height * 0.32).clamp(120.0, 320.0),
                  child: ProblemsView(session: session, focusEditor: false, onRevealed: onRevealed),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.workspace,
    required this.connection,
    required this.settings,
    required this.wide,
    required this.onMenu,
    required this.onRun,
    required this.onDebug,
    required this.onStop,
  });

  final Workspace workspace;
  final ServerConnection connection;
  final AppSettings settings;
  final bool wide;
  final VoidCallback onMenu;
  final VoidCallback onRun;
  final VoidCallback onDebug;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final chrome = WindowChrome.instance;
    return ListenableBuilder(listenable: chrome, builder: (context, _) => _bar(context, chrome));
  }

  Widget _bar(BuildContext context, WindowChrome chrome) {
    final c = DotPadColors.of(context);
    final s = workspace.active;
    final top = MediaQuery.paddingOf(context).top;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final buttons = chrome.drawsWindowButtons;
    final leftPad = 8 + chrome.leadingInset;
    final span = cameraHoleSpan(context, settings.cameraHole);
    // The camera cuts into a phone's bar: the version and build menus fold into one button, so the file name
    // keeps some room.
    final condensed = span != null && !wide;
    Widget row() => HoleAwareRow(
      // The bar spans the screen, so the row starts at its left padding.
      hole: span == null ? null : (span.$1 - leftPad, span.$2 - leftPad),
      leading: [
        ToolButton(
          icon: wide ? Icons.view_sidebar_outlined : Icons.menu,
          tooltip: wide ? '사이드바 (Ctrl+B)' : '프로젝트',
          onPressed: onMenu,
        ),
        if (wide) const Padding(padding: EdgeInsets.only(right: 12), child: _Wordmark()),
      ],
      flexible: s == null ? null : _fileChip(context, c, s),
      flexibleMinWidth: 66,
      afterFlexible: [
        if (s != null && !condensed) ...[
          Padding(
            padding: const EdgeInsets.only(left: 2),
            child: _VersionMenu(session: s, connection: connection, compact: !wide),
          ),
          _RunOptionsMenu(session: s, connection: connection, compact: !wide),
        ],
      ],
      trailing: [
        if (wide)
          Padding(
            padding: const EdgeInsets.only(right: 2),
            child: _ConnectionChip(connection: connection),
          ),
        if (s != null && condensed) _BuildMenu(session: s, connection: connection),
        if (s != null) _runGroup(c, s),
        // Phones: new projects are made from the project drawer (Ctrl+N with a keyboard); the space goes to the
        // file name and the debug button.
        ToolButton(
          icon: Icons.settings_outlined,
          tooltip: '설정 (Ctrl+,)',
          onPressed: () => showSettingsDialog(context, settings, connection, session: workspace.active),
        ),
        if (buttons) _WindowButtons(chrome: chrome),
      ],
    );
    Widget bar = Container(
      height: 48 + top,
      padding: EdgeInsets.only(left: leftPad, right: buttons ? 0 : 8, top: top),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: s == null ? row() : ListenableBuilder(listenable: s, builder: (context, _) => row()),
    );
    if (chrome.titleBarHidden) {
      // The empty parts of the header move the window; a double click maximizes it.
      bar = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onPanStart: (_) => chrome.startDrag(),
        onDoubleTap: chrome.toggleMaximize,
        child: bar,
      );
      if (defaultTargetPlatform == TargetPlatform.windows && !chrome.maximized) {
        // Windows has no top frame left to resize the window from.
        bar = Stack(
          children: [
            bar,
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 4,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeUp,
                child: GestureDetector(behavior: HitTestBehavior.opaque, onPanStart: (_) => chrome.startResizeTop()),
              ),
            ),
          ],
        );
      }
    }
    // Status bar icons that read on the header (Android, iOS).
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
        statusBarColor: const Color(0x00000000),
        systemNavigationBarColor: c.surface,
      ),
      child: bar,
    );
  }

  Widget _fileChip(BuildContext context, DotPadColors c, ProjectSession s) => InkWell(
    borderRadius: BorderRadius.circular(8),
    onTap: () => showQuickSwitcher(context, workspace),
    child: Tooltip(
      message: '프로젝트 전환 (Ctrl+P)',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: c.surfaceHigh,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            LanguageBadge(s.project.language, size: 20),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                s.project.fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.unfold_more, size: 15, color: c.textFaint),
          ],
        ),
      ),
    ),
  );

  Widget _runGroup(DotPadColors c, ProjectSession s) {
    if (s.isBusy) {
      return PillButton(icon: Icons.stop_rounded, label: wide ? '중지' : '', color: c.error, onPressed: onStop);
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (wide)
          Tooltip(
            message: s.canDebug ? '디버그 (F5: 중단점이 있으면 디버그, F10/F11: 한 단계씩)' : 'F# 은 디버거를 지원하지 않습니다',
            child: PillButton(
              icon: Icons.bug_report_outlined,
              label: '디버그',
              filled: false,
              color: c.warning,
              onPressed: connection.client == null || !s.canDebug ? null : onDebug,
            ),
          )
        else
          ToolButton(
            icon: Icons.bug_report_outlined,
            tooltip: s.canDebug ? '디버그' : 'F# 은 디버거를 지원하지 않습니다',
            color: c.warning,
            onPressed: connection.client == null || !s.canDebug ? null : onDebug,
          ),
        const SizedBox(width: 6),
        Tooltip(
          message: '실행 (Ctrl+Enter, Ctrl+F5)',
          child: PillButton(
            icon: Icons.play_arrow_rounded,
            label: wide ? '실행' : '',
            color: c.success.withValues(alpha: 0.9),
            onPressed: connection.client == null ? null : onRun,
          ),
        ),
      ],
    );
  }
}

/// Minimize, maximize / restore and close, drawn by the app once the title bar is hidden (Windows, Linux).
class _WindowButtons extends StatelessWidget {
  const _WindowButtons({required this.chrome});

  final WindowChrome chrome;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _WindowButton(icon: Icons.remove, tooltip: '최소화', onPressed: chrome.minimize),
        _WindowButton(
          icon: chrome.maximized ? Icons.filter_none : Icons.crop_square,
          iconSize: chrome.maximized ? 13 : 15,
          tooltip: chrome.maximized ? '이전 크기로 복원' : '최대화',
          onPressed: chrome.toggleMaximize,
        ),
        _WindowButton(icon: Icons.close, tooltip: '닫기', onPressed: chrome.close, close: true),
      ],
    );
  }
}

class _WindowButton extends StatefulWidget {
  const _WindowButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.iconSize = 16,
    this.close = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final double iconSize;
  final bool close;

  @override
  State<_WindowButton> createState() => _WindowButtonState();
}

class _WindowButtonState extends State<_WindowButton> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final Color? background = widget.close
        ? (_hover ? (_down ? const Color(0xFFB2271A) : const Color(0xFFC42B1C)) : null)
        : (_hover ? c.text.withValues(alpha: _down ? 0.14 : 0.08) : null);
    final color = widget.close && _hover ? Colors.white : c.textMuted;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 600),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = _down = false),
        child: GestureDetector(
          onTapDown: (_) => setState(() => _down = true),
          onTapCancel: () => setState(() => _down = false),
          onTap: () {
            setState(() => _down = false);
            widget.onPressed();
          },
          child: Container(
            width: 46,
            height: double.infinity,
            color: background,
            alignment: Alignment.center,
            child: Icon(widget.icon, size: widget.iconSize, color: color),
          ),
        ),
      ),
    );
  }
}

class _Wordmark extends StatelessWidget {
  const _Wordmark();

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [c.accent, const Color(0xFF38BDF8)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(6),
          ),
          alignment: Alignment.center,
          child: Container(
            width: 6,
            height: 6,
            decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          'DotPad',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.text, letterSpacing: -0.2),
        ),
      ],
    );
  }
}

class _VersionMenu extends StatelessWidget {
  const _VersionMenu({required this.session, required this.connection, this.compact = false});

  final ProjectSession session;
  final ServerConnection connection;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final lang = session.project.language;
    final versions = connection.info?.languages[lang.id]?.versions ?? lang.fallbackVersions;
    return PopupMenuButton<String>(
      tooltip: '언어 버전',
      initialValue: session.project.languageVersion,
      onSelected: session.setLanguageVersion,
      position: PopupMenuPosition.under,
      itemBuilder: (context) => [
        for (final v in versions)
          PopupMenuItem(
            value: v,
            height: 34,
            child: Text(
              _label(lang, v),
              style: TextStyle(fontWeight: v == session.project.languageVersion ? FontWeight.w700 : FontWeight.w400),
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              compact ? _short(session.project.languageVersion) : _label(lang, session.project.languageVersion),
              style: TextStyle(fontSize: 12.5, color: c.textMuted),
            ),
            const SizedBox(width: 2),
            Icon(Icons.arrow_drop_down, size: 16, color: c.textFaint),
          ],
        ),
      ),
    );
  }

  static String _short(String v) => switch (v) {
    'latest' => '최신',
    'preview' => '미리',
    _ => v,
  };

  static String _label(Language lang, String v) => switch (v) {
    'latest' => '${lang.badge} 최신',
    'preview' => '${lang.badge} 미리 보기',
    _ => '${lang.badge} $v',
  };
}

/// Debug / Release and Native AOT for the next run.
class _RunOptionsMenu extends StatelessWidget {
  const _RunOptionsMenu({required this.session, required this.connection, this.compact = false});

  final ProjectSession session;
  final ServerConnection connection;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final p = session.project;
    return ListenableBuilder(
      listenable: connection,
      builder: (context, _) {
        final info = connection.info;
        return PopupMenuButton<String>(
          tooltip: '빌드 구성 · Native AOT',
          position: PopupMenuPosition.under,
          onSelected: (v) => onSelected(session, v),
          itemBuilder: (context) => items(context, session, info),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.nativeAot ? c.accent.withValues(alpha: 0.6) : c.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (p.nativeAot) ...[Icon(Icons.bolt, size: 14, color: c.accent), const SizedBox(width: 2)],
                Text(
                  compact ? (p.release ? 'Rel' : 'Dbg') : (p.nativeAot ? '${p.configuration} · AOT' : p.configuration),
                  style: TextStyle(fontSize: 12.5, color: c.textMuted),
                ),
                const SizedBox(width: 2),
                Icon(Icons.arrow_drop_down, size: 16, color: c.textFaint),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The build configuration and Native AOT entries; [onSelected] handles their values.
  static List<PopupMenuEntry<String>> items(BuildContext context, ProjectSession session, ServerInfo? info) {
    final p = session.project;
    // Before the server answers, keep the choice available; the run falls back to the JIT if it must.
    final aotAvailable = info == null || info.nativeAot;
    return [
      _header(context, '빌드 구성'),
      CheckedPopupMenuItem(value: 'debug', checked: !p.release, height: 44, child: _item('Debug', '최적화 없음 · DEBUG 정의')),
      CheckedPopupMenuItem(value: 'release', checked: p.release, height: 44, child: _item('Release', '최적화 · DEBUG 없음')),
      const PopupMenuDivider(),
      CheckedPopupMenuItem(
        value: 'aot',
        checked: p.nativeAot,
        enabled: aotAvailable || p.nativeAot,
        height: 44,
        child: _item(
          'Native AOT',
          aotAvailable
              ? (p.language == Language.fsharp
                    ? '네이티브 실행 파일로 빌드 · F# 의 printf 계열은 동작하지 않을 수 있음'
                    : '네이티브 실행 파일로 빌드해서 실행 (빌드에 몇 초 걸림)')
              : nativeAotUnavailableText(info.nativeAotUnavailableReason),
        ),
      ),
    ];
  }

  static void onSelected(ProjectSession session, String value) => switch (value) {
    'debug' => session.setRelease(false),
    'release' => session.setRelease(true),
    'aot' => session.setNativeAot(!session.project.nativeAot),
    _ => null,
  };

  static PopupMenuEntry<String> _header(BuildContext context, String text) => PopupMenuItem<String>(
    enabled: false,
    height: 28,
    child: Text(
      text,
      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: DotPadColors.of(context).textMuted),
    ),
  );

  static Widget _item(String title, String subtitle) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(title, style: const TextStyle(fontSize: 13.5)),
      Text(subtitle, style: const TextStyle(fontSize: 11, color: Color(0xFF8B93A7))),
    ],
  );
}

/// The language version and the build options in one button, for a phone whose camera cuts into the top bar.
class _BuildMenu extends StatelessWidget {
  const _BuildMenu({required this.session, required this.connection});

  final ProjectSession session;
  final ServerConnection connection;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final p = session.project;
    return ListenableBuilder(
      listenable: connection,
      builder: (context, _) {
        final info = connection.info;
        final lang = p.language;
        final versions = info?.languages[lang.id]?.versions ?? lang.fallbackVersions;
        return PopupMenuButton<String>(
          tooltip: '언어 버전 · 빌드 구성',
          position: PopupMenuPosition.under,
          borderRadius: BorderRadius.circular(6),
          onSelected: (v) =>
              v.startsWith('v:') ? session.setLanguageVersion(v.substring(2)) : _RunOptionsMenu.onSelected(session, v),
          itemBuilder: (context) => [
            _RunOptionsMenu._header(context, '언어 버전'),
            for (final v in versions)
              CheckedPopupMenuItem(
                value: 'v:$v',
                checked: v == p.languageVersion,
                height: 36,
                child: Text(_VersionMenu._label(lang, v), style: const TextStyle(fontSize: 13.5)),
              ),
            const PopupMenuDivider(),
            ..._RunOptionsMenu.items(context, session, info),
          ],
          child: SizedBox(
            width: 30,
            height: 30,
            child: Icon(
              p.nativeAot ? Icons.bolt : Icons.tune,
              size: 18,
              color: p.nativeAot ? c.accent : (p.release ? c.text : c.textMuted),
            ),
          ),
        );
      },
    );
  }
}

class _ConnectionChip extends StatelessWidget {
  const _ConnectionChip({required this.connection});

  final ServerConnection connection;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final (Color color, String text) = switch (connection.status) {
      ConnectionStatus.connected => (c.success, '.NET ${connection.info?.runtimeVersion ?? ''}'),
      ConnectionStatus.starting => (
        c.warning,
        switch ((connection.startMessage, connection.startFraction)) {
          (_, final double f) => '.NET 내려받는 중 ${(f * 100).floor()}%',
          (final String m, _) when m.contains('설치') => '.NET 설치 중…',
          _ => connection.isLocal || platform.canHostLocalServer ? '.NET 시작 중…' : '연결 중…',
        },
      ),
      ConnectionStatus.error => (c.error, '오프라인'),
      ConnectionStatus.idle => (c.textFaint, '대기'),
    };
    return Tooltip(
      message: switch (connection.status) {
        ConnectionStatus.connected => connection.description,
        ConnectionStatus.starting => connection.startMessage ?? text,
        _ => connection.error ?? text,
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(text, style: TextStyle(fontSize: 12, color: c.textMuted)),
        ],
      ),
    );
  }
}

class _ConnectionBanner extends StatelessWidget {
  const _ConnectionBanner({required this.connection, required this.settings});

  final ServerConnection connection;
  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    return Container(
      color: c.error.withValues(alpha: 0.12),
      padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
      child: Row(
        children: [
          Icon(Icons.cloud_off, size: 16, color: c.error),
          const SizedBox(width: 10),
          Expanded(
            child: Text(connection.error ?? '서버에 연결할 수 없습니다.', style: TextStyle(fontSize: 12.5, color: c.text)),
          ),
          TextButton(onPressed: connection.reconnect, child: const Text('다시 시도')),
          TextButton(onPressed: () => showSettingsDialog(context, settings, connection), child: const Text('설정')),
        ],
      ),
    );
  }
}

class _CollapsedPanelBar extends StatelessWidget {
  const _CollapsedPanelBar({required this.session, required this.onExpand});

  final ProjectSession session;
  final VoidCallback onExpand;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    return InkWell(
      onTap: onExpand,
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: c.surface,
          border: Border(top: BorderSide(color: c.border)),
        ),
        child: Row(
          children: [
            Icon(Icons.terminal, size: 14, color: c.textMuted),
            const SizedBox(width: 8),
            Text('콘솔 · 입력 · 문제 · 디버그  (Ctrl+J)', style: TextStyle(fontSize: 12, color: c.textMuted)),
            const Spacer(),
            Icon(Icons.keyboard_arrow_up, size: 16, color: c.textMuted),
          ],
        ),
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.session, required this.connection});

  final ProjectSession session;
  final ServerConnection connection;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final style = TextStyle(fontSize: 11.5, color: c.textMuted);
    return ListenableBuilder(
      listenable: Listenable.merge([session, session.editorChanges]),
      builder: (context, _) {
        final sel = session.controller.selection;
        final d = session.diagnosticAtCaret;
        return Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: c.surface,
            border: Border(top: BorderSide(color: c.border)),
          ),
          child: Row(
            children: [
              InkWell(
                onTap: () => session.setTab(BottomTab.problems),
                child: Row(
                  children: [
                    Icon(Icons.cancel_outlined, size: 13, color: session.errorCount > 0 ? c.error : c.textFaint),
                    const SizedBox(width: 3),
                    Text('${session.errorCount}', style: style),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 13,
                      color: session.warningCount > 0 ? c.warning : c.textFaint,
                    ),
                    const SizedBox(width: 3),
                    Text('${session.warningCount}', style: style),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: d == null
                    ? const SizedBox.shrink()
                    : Text(
                        '${d.id}: ${d.message.replaceAll('\n', ' ')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style.copyWith(color: d.severity.index == 0 ? c.error : c.warning),
                      ),
              ),
              const SizedBox(width: 14),
              Text('줄 ${sel.extentIndex + 1}, 열 ${sel.extentOffset + 1}', style: style),
              const SizedBox(width: 14),
              Text(
                '${session.project.language.displayName} ${session.project.languageVersion}  ·  '
                '${session.project.configuration}${session.project.nativeAot ? ' · Native AOT' : ''}',
                style: style,
              ),
              const SizedBox(width: 14),
              Text('UTF-8', style: style),
              if (connection.info?.sdkVersion != null) ...[
                const SizedBox(width: 14),
                Text('.NET SDK ${connection.info!.sdkVersion}', style: style),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Builds [builder] again only when the on-screen keyboard shows or hides, not on every frame of its animation
/// (reading the insets directly would rebuild the whole page, editor included, for each frame).
class KeyboardVisibilityBuilder extends StatefulWidget {
  const KeyboardVisibilityBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, bool keyboardVisible) builder;

  @override
  State<KeyboardVisibilityBuilder> createState() => _KeyboardVisibilityBuilderState();
}

class _KeyboardVisibilityBuilderState extends State<KeyboardVisibilityBuilder> {
  bool? _visible;
  Widget? _child;

  @override
  void didUpdateWidget(KeyboardVisibilityBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    _child = null; // the parent rebuilt: build again
  }

  @override
  Widget build(BuildContext context) {
    final visible = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (visible != _visible || _child == null) {
      _visible = visible;
      _child = widget.builder(context, visible);
    }
    return _child!;
  }
}
