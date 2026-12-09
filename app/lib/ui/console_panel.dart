import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/console_buffer.dart';
import '../core/protocol.dart';
import '../services/workspace.dart';
import 'common.dart';
import 'debug_panel.dart';
import 'theme.dart';

/// Console, prepared input and problems for the active project.
class BottomPanel extends StatelessWidget {
  const BottomPanel({super.key, required this.session, required this.consoleFontSize, this.onCollapse});

  final ProjectSession session;
  final double consoleFontSize;
  final VoidCallback? onCollapse;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([session, session.language]),
      builder: (context, _) {
        return Container(
          color: c.consoleBackground,
          child: Column(
            children: [
              _Header(session: session, onCollapse: onCollapse),
              Expanded(
                child: switch (session.tab) {
                  BottomTab.console => ConsoleView(key: ValueKey(session), session: session, fontSize: consoleFontSize),
                  BottomTab.input => InputEditor(key: ValueKey(session), session: session, fontSize: consoleFontSize),
                  BottomTab.problems => ProblemsView(session: session),
                  BottomTab.debug => DebugView(key: ValueKey(session), session: session, fontSize: consoleFontSize),
                  BottomTab.references => ReferencesView(session: session),
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.session, this.onCollapse});

  final ProjectSession session;
  final VoidCallback? onCollapse;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final problems = session.diagnostics.where((d) => d.severity != Severity.info).length;
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          _tab(context, BottomTab.console, Icons.terminal, '콘솔'),
          _tab(context, BottomTab.input, Icons.input, session.project.useStdin ? '입력 ●' : '입력'),
          _tab(context, BottomTab.problems, Icons.error_outline, problems == 0 ? '문제' : '문제 $problems'),
          _tab(context, BottomTab.debug, Icons.bug_report_outlined, session.stopped != null ? '디버그 ●' : '디버그'),
          if (session.language.references != null || session.tab == BottomTab.references)
            _tab(context, BottomTab.references, Icons.link, '참조'),
          const Spacer(),
          _status(context),
          const SizedBox(width: 4),
          if (session.tab == BottomTab.console) ...[
            ToolButton(
              icon: Icons.copy_all_outlined,
              tooltip: '출력 복사',
              onPressed: () => Clipboard.setData(ClipboardData(text: session.console.plainText)),
            ),
            ToolButton(icon: Icons.delete_sweep_outlined, tooltip: '지우기', onPressed: session.console.clear),
          ],
          if (onCollapse != null) ToolButton(icon: Icons.keyboard_arrow_down, tooltip: '패널 숨기기', onPressed: onCollapse),
        ],
      ),
    );
  }

  Widget _status(BuildContext context) {
    final c = DotPadColors.of(context);
    final (String text, Color color) = switch (session.phase) {
      RunPhase.compiling => ('컴파일 중…', c.warning),
      RunPhase.building => ('네이티브 빌드 중…', c.warning),
      RunPhase.running when session.stopped != null => ('일시 중지됨', c.warning),
      RunPhase.running => (session.stdinOpen ? '실행 중 · 입력 대기 가능' : '실행 중', c.success),
      RunPhase.idle => session.lastExitCode == null ? ('', c.textFaint) : ('종료 ${session.lastExitCode}', c.textFaint),
    };
    if (text.isEmpty) return const SizedBox.shrink();
    return Row(
      children: [
        if (session.phase != RunPhase.idle && session.stopped == null)
          SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.6, color: color)),
        const SizedBox(width: 6),
        Text(text, style: TextStyle(fontSize: 12, color: color)),
      ],
    );
  }

  Widget _tab(BuildContext context, BottomTab tab, IconData icon, String label) {
    final c = DotPadColors.of(context);
    final selected = session.tab == tab;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => session.setTab(tab),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
        decoration: BoxDecoration(color: selected ? c.surfaceHigh : null, borderRadius: BorderRadius.circular(6)),
        child: Row(
          children: [
            Icon(icon, size: 15, color: selected ? c.accent : c.textMuted),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? c.text : c.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

TextStyle consoleStyle(BuildContext context, double size) => TextStyle(
  fontFamily: DotPadFonts.console,
  fontFamilyFallback: DotPadFonts.consoleFallback,
  fontSize: size,
  height: 1.45,
  color: DotPadColors.of(context).consoleText,
);

class ConsoleView extends StatefulWidget {
  const ConsoleView({super.key, required this.session, required this.fontSize});

  final ProjectSession session;
  final double fontSize;

  @override
  State<ConsoleView> createState() => _ConsoleViewState();
}

class _ConsoleViewState extends State<ConsoleView> {
  final _scroll = ScrollController();
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final List<String> _history = [];
  int _historyIndex = -1;
  bool _stick = true;
  RunPhase _lastPhase = RunPhase.idle;

  ConsoleBuffer get _console => widget.session.console;

  @override
  void initState() {
    super.initState();
    _console.addListener(_onOutput);
    widget.session.addListener(_onSession);
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      _stick = _scroll.position.pixels >= _scroll.position.maxScrollExtent - 24;
    });
  }

  @override
  void dispose() {
    _console.removeListener(_onOutput);
    widget.session.removeListener(_onSession);
    _scroll.dispose();
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _onSession() {
    final s = widget.session;
    if (_lastPhase != RunPhase.running && s.phase == RunPhase.running && s.stdinOpen) {
      // The field is enabled by the rebuild this change triggers; focus it afterwards.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _inputFocus.requestFocus();
      });
    }
    _lastPhase = s.phase;
  }

  void _onOutput() {
    if (!mounted) return;
    setState(() {});
    if (_stick) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }
  }

  void _submit() {
    final text = _input.text;
    widget.session.sendInput(text);
    if (text.isNotEmpty) _history.insert(0, text);
    _historyIndex = -1;
    _input.clear();
    _stick = true;
    _inputFocus.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final ctrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
    if (ctrl &&
        (e.logicalKey == LogicalKeyboardKey.keyD || e.logicalKey == LogicalKeyboardKey.keyZ) &&
        _input.text.isEmpty) {
      widget.session.sendEof();
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowUp && _history.isNotEmpty) {
      _historyIndex = (_historyIndex + 1).clamp(0, _history.length - 1);
      _input.text = _history[_historyIndex];
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowDown && _historyIndex >= 0) {
      _historyIndex--;
      _input.text = _historyIndex < 0 ? '' : _history[_historyIndex];
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final s = widget.session;
    final base = consoleStyle(context, widget.fontSize);
    final lines = _console.lines;
    final showEmpty = _console.isEmpty && s.phase == RunPhase.idle;
    return Column(
      children: [
        Expanded(
          child: showEmpty
              ? Center(
                  child: Text(
                    'Ctrl+Enter(또는 F5)로 실행하면 출력이 여기에 표시됩니다.',
                    style: TextStyle(color: c.textFaint, fontSize: 13),
                  ),
                )
              : SelectionArea(
                  child: Scrollbar(
                    controller: _scroll,
                    child: ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                      itemCount: lines.length,
                      itemBuilder: (context, i) {
                        final line = lines[i];
                        if (line.segments.isEmpty) return Text(' ', style: base);
                        return Text.rich(
                          TextSpan(
                            children: [
                              for (final seg in line.segments)
                                TextSpan(text: seg.text, style: _style(c, base, seg.kind)),
                            ],
                          ),
                          style: base,
                        );
                      },
                    ),
                  ),
                ),
        ),
        if (s.phase != RunPhase.idle || !s.project.useStdin)
          Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: c.border)),
            ),
            padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
            child: Row(
              children: [
                Text(
                  '›',
                  style: base.copyWith(color: s.stdinOpen ? c.consoleInput : c.textFaint, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Focus(
                    onKeyEvent: _onKey,
                    child: TextField(
                      controller: _input,
                      focusNode: _inputFocus,
                      enabled: s.stdinOpen,
                      style: base.copyWith(color: c.consoleInput),
                      cursorColor: c.consoleInput,
                      decoration: InputDecoration(
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(vertical: 8),
                        hintText: s.stdinOpen
                            ? '입력 후 Enter  ·  Ctrl+D 입력 종료'
                            : (s.project.useStdin ? '미리 지정한 입력으로 실행 중' : '프로그램이 실행되면 여기에서 입력할 수 있습니다'),
                        hintStyle: TextStyle(
                          color: c.textFaint,
                          fontSize: 12.5,
                          fontFamily: DotPadFonts.ui,
                          fontFamilyFallback: DotPadFonts.uiFallback,
                        ),
                      ),
                      onSubmitted: (_) => _submit(),
                    ),
                  ),
                ),
                if (s.stdinOpen) ...[
                  ToolButton(icon: Icons.keyboard_return, tooltip: '보내기 (Enter)', onPressed: _submit),
                  ToolButton(icon: Icons.block, tooltip: '입력 종료 (EOF)', onPressed: s.sendEof),
                ],
              ],
            ),
          ),
      ],
    );
  }

  TextStyle _style(DotPadColors c, TextStyle base, ConsoleKind kind) => switch (kind) {
    ConsoleKind.stdout => base,
    ConsoleKind.stderr => base.copyWith(color: c.error),
    ConsoleKind.input => base.copyWith(color: c.consoleInput),
    ConsoleKind.system => base.copyWith(color: c.textFaint, fontSize: base.fontSize! * 0.92),
    ConsoleKind.systemError => base.copyWith(color: c.error, fontSize: base.fontSize! * 0.92),
    ConsoleKind.success => base.copyWith(color: c.success, fontSize: base.fontSize! * 0.92),
  };
}

/// Input prepared ahead of time; piped to stdin when "use" is on.
class InputEditor extends StatefulWidget {
  const InputEditor({super.key, required this.session, required this.fontSize});

  final ProjectSession session;
  final double fontSize;

  @override
  State<InputEditor> createState() => _InputEditorState();
}

class _InputEditorState extends State<InputEditor> {
  late final TextEditingController _text = TextEditingController(text: widget.session.project.stdin);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final s = widget.session;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 10, 4),
          child: Row(
            children: [
              Switch(
                value: s.project.useStdin,
                onChanged: s.setUseStdin,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.project.useStdin
                      ? '실행할 때 아래 내용을 표준 입력으로 전달합니다 (끝나면 EOF).'
                      : '꺼짐: 실행 중 콘솔에서 직접 입력합니다. 켜면 아래 내용을 미리 입력으로 사용합니다.',
                  style: TextStyle(fontSize: 12.5, color: c.textMuted),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: TextField(
              controller: _text,
              onChanged: s.setStdin,
              expands: true,
              maxLines: null,
              textAlignVertical: TextAlignVertical.top,
              style: consoleStyle(context, widget.fontSize),
              decoration: const InputDecoration(hintText: '예)\n3\n10 20 30'),
            ),
          ),
        ),
      ],
    );
  }
}

class ProblemsView extends StatelessWidget {
  const ProblemsView({super.key, required this.session, this.focusEditor = true, this.onRevealed});

  final ProjectSession session;

  /// Whether picking a problem focuses the editor (phones: no, that would open the keyboard).
  final bool focusEditor;
  final VoidCallback? onRevealed;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final items = [...session.diagnostics]
      ..sort((a, b) {
        final s = a.severity.index.compareTo(b.severity.index);
        return s != 0 ? s : a.startLine.compareTo(b.startLine);
      });
    if (items.isEmpty) {
      return Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_outline, size: 18, color: c.success),
            const SizedBox(width: 8),
            Text('문제가 없습니다', style: TextStyle(color: c.textMuted, fontSize: 13)),
          ],
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final d = items[i];
        final (icon, color) = switch (d.severity) {
          Severity.error => (Icons.cancel, c.error),
          Severity.warning => (Icons.warning_amber_rounded, c.warning),
          Severity.info => (Icons.info_outline, c.accent),
        };
        return InkWell(
          onTap: () {
            session.reveal(d.startLine, d.startColumn, focus: focusEditor);
            onRevealed?.call();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(icon, size: 16, color: color),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(d.message, style: TextStyle(fontSize: 13, color: c.text, height: 1.35)),
                ),
                const SizedBox(width: 10),
                Text(
                  '${d.id}  ${d.startLine + 1}:${d.startColumn + 1}',
                  style: TextStyle(fontSize: 12, color: c.textFaint),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Find All References (Shift+F12) results; picking one moves the caret there.
class ReferencesView extends StatelessWidget {
  const ReferencesView({super.key, required this.session, this.focusEditor = true});

  final ProjectSession session;
  final bool focusEditor;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final list = session.language.references;
    if (list == null) {
      return Center(
        child: Text('기호에서 Shift+F12 를 누르면 참조를 모두 찾습니다', style: TextStyle(color: c.textMuted, fontSize: 13)),
      );
    }
    final refs = list.symbol.references;
    final code = TextStyle(
      fontFamily: DotPadFonts.console,
      fontFamilyFallback: DotPadFonts.consoleFallback,
      fontSize: 12.5,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          child: Text(
            "'${list.symbol.display}' — 참조 ${refs.length}개",
            style: TextStyle(fontSize: 12.5, color: c.textMuted, fontWeight: FontWeight.w600),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.only(bottom: 4),
            itemCount: refs.length,
            itemBuilder: (context, i) {
              final r = refs[i];
              final line = list.lines[i];
              final start = r.column.clamp(0, line.length);
              final end = (r.line == r.endLine ? r.endColumn : line.length).clamp(start, line.length);
              final trim = line.length - line.trimLeft().length;
              final from = trim <= start ? trim : 0;
              return InkWell(
                onTap: () => session.language.revealReference(r, focus: focusEditor),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        r.isDefinition ? Icons.flag_outlined : Icons.subdirectory_arrow_right,
                        size: 15,
                        color: r.isDefinition ? c.accent : c.textFaint,
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 64,
                        child: Text(
                          '${r.line + 1}:${r.column + 1}',
                          style: TextStyle(fontSize: 12, color: c.textFaint),
                        ),
                      ),
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            style: code.copyWith(color: c.text),
                            children: [
                              TextSpan(text: line.substring(from, start)),
                              TextSpan(
                                text: line.substring(start, end),
                                style: TextStyle(
                                  backgroundColor: c.accent.withValues(alpha: 0.25),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              TextSpan(text: line.substring(end)),
                            ],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
