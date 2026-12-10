import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

import '../core/language.dart';
import '../core/protocol.dart';
import '../services/completion.dart';
import '../services/language_commands.dart';
import '../services/workspace.dart';
import 'common.dart';
import 'find_bar.dart';
import 'selection_toolbar.dart';
import 'theme.dart';

class EditorPane extends StatelessWidget {
  const EditorPane({
    super.key,
    required this.session,
    required this.fontSize,
    required this.wordWrap,
    this.enterAcceptsCompletion = false,
    this.keymapHint,
  });

  final ProjectSession session;
  final double fontSize;
  final bool wordWrap;

  /// Enter accepts the selected completion too (Tab always does).
  final bool enterAcceptsCompletion;

  /// The keymap's chord message ("(Ctrl+K)을(를) 눌렀습니다...").
  final ValueListenable<String?>? keymapHint;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final lang = session.project.language;
    final codeStyle = TextStyle(
      fontFamily: DotPadFonts.ui,
      fontFamilyFallback: DotPadFonts.uiFallback,
      fontSize: fontSize,
      height: 1.5,
      color: c.text,
    );
    final editor = CodeAutocomplete(
      promptsBuilder: session.completion,
      refreshListenable: session.completion.refresh,
      acceptWithEnter: enterAcceptsCompletion,
      viewBuilder: (context, notifier, onSelected) => CompletionPopup(
        notifier: notifier,
        onSelected: onSelected,
        engine: session.completion,
        fontSize: fontSize,
        maxWidth: MediaQuery.sizeOf(context).width - 16,
      ),
      child: CodeEditor(
        key: ValueKey(session),
        controller: session.controller,
        multiCursorController: session.multiCursor,
        findController: session.find,
        scrollController: session.scroll,
        focusNode: session.focusNode,
        autofocus: true,
        wordWrap: wordWrap,
        toolbarController: isTouchPlatform ? mobileSelectionToolbar : null,
        padding: const EdgeInsets.fromLTRB(8, 10, 24, 120),
        style: CodeEditorStyle(
          fontSize: fontSize,
          fontFamily: DotPadFonts.ui,
          fontFamilyFallback: DotPadFonts.uiFallback,
          fontHeight: 1.5,
          textColor: c.text,
          hintTextColor: c.textFaint,
          backgroundColor: c.editor,
          selectionColor: c.selection,
          highlightColor: c.accent.withValues(alpha: 0.18),
          cursorColor: c.accent,
          cursorWidth: 2,
          cursorLineColor: c.currentLine,
          chunkIndicatorColor: c.textFaint,
          codeTheme: CodeHighlightTheme(
            languages: {lang.id: CodeHighlightThemeMode(mode: lang.highlightMode)},
            theme: c.syntax,
          ),
        ),
        hint: '여기에 코드를 입력하세요…',
        indicatorBuilder: (context, editingController, chunkController, notifier) {
          // Tapping the gutter or a line number toggles a breakpoint. The fold markers are outside that area: they
          // act on the pointer press itself, so a tap there would otherwise fold and toggle a breakpoint at once.
          return Row(
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) => _toggleBreakpointAt(notifier, d.localPosition.dy),
                child: Row(
                  children: [
                    _Gutter(session: session, notifier: notifier, fontSize: fontSize),
                    DefaultCodeLineNumber(
                      controller: editingController,
                      notifier: notifier,
                      minNumberCount: 3,
                      textStyle: codeStyle.copyWith(color: c.textFaint, fontSize: fontSize * 0.86),
                      focusedTextStyle: codeStyle.copyWith(color: c.textMuted, fontSize: fontSize * 0.86),
                    ),
                  ],
                ),
              ),
              DefaultCodeChunkIndicator(width: 18, controller: chunkController, notifier: notifier),
            ],
          );
        },
        findBuilder: (context, controller, readOnly) => FindBar(controller: controller, readOnly: readOnly),
        shortcutsActivatorsBuilder: const DotPadShortcuts(),
        shortcutOverrideActions: {
          CodeShortcutSaveIntent: CallbackAction<CodeShortcutSaveIntent>(onInvoke: (_) => session.save()),
          CodeShortcutIndentIntent: CallbackAction<CodeShortcutIndentIntent>(
            onInvoke: (_) {
              if (!session.completion.snippets.next(session.controller)) session.controller.applyIndent();
              return true;
            },
          ),
        },
      ),
    );
    return Stack(
      children: [
        Positioned.fill(child: editor),
        Positioned(
          top: 8,
          right: 18,
          child: ListenableBuilder(
            listenable: session.language,
            builder: (context, _) {
              final r = session.language.rename;
              return r == null ? const SizedBox.shrink() : RenameBox(key: ObjectKey(r), session: session, state: r);
            },
          ),
        ),
        Positioned.fill(child: _QuickInfoLayer(session: session)),
        Positioned(
          left: 12,
          bottom: 10,
          right: 12,
          child: IgnorePointer(
            child: ListenableBuilder(
              listenable: Listenable.merge([session.language.message, ?keymapHint]),
              builder: (context, _) {
                final text = keymapHint?.value ?? session.language.message.value;
                if (text == null) return const SizedBox.shrink();
                return Align(
                  alignment: Alignment.bottomLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      color: c.surfaceHigh,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.border),
                      boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 10, offset: Offset(0, 3))],
                    ),
                    child: Text(text, style: TextStyle(fontSize: 12.5, color: c.text)),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// Inline rename (Ctrl+R, Ctrl+R): the new name, previewed at every reference as it is typed.
class RenameBox extends StatefulWidget {
  const RenameBox({super.key, required this.session, required this.state});

  final ProjectSession session;
  final RenameState state;

  @override
  State<RenameBox> createState() => _RenameBoxState();
}

class _RenameBoxState extends State<RenameBox> {
  late final TextEditingController _name = TextEditingController(text: widget.state.symbol.name)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.state.symbol.name.length);
  final FocusNode _focus = FocusNode(debugLabel: 'rename');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final lang = widget.session.language;
    final r = widget.state;
    return Material(
      color: c.surfaceHigh,
      elevation: 8,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 300,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.accent.withValues(alpha: 0.6)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "이름 바꾸기: '${r.symbol.name}'  ·  ${r.spans.length}곳",
              style: TextStyle(fontSize: 12, color: c.textMuted, fontWeight: FontWeight.w600),
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            Focus(
              onKeyEvent: (node, e) {
                if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
                  lang.cancelRename();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: TextField(
                controller: _name,
                focusNode: _focus,
                enabled: !r.busy,
                autocorrect: false,
                enableSuggestions: false,
                style: TextStyle(fontFamily: DotPadFonts.ui, fontFamilyFallback: DotPadFonts.uiFallback, fontSize: 14),
                decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                onChanged: lang.updateRename,
                onSubmitted: (_) => lang.commitRename(),
                onTapOutside: (_) {},
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    r.busy ? '적용 중…' : 'Enter 적용 · Esc 취소',
                    style: TextStyle(fontSize: 11.5, color: c.textFaint),
                  ),
                ),
                TextButton(onPressed: r.busy ? null : lang.cancelRename, child: const Text('취소')),
                const SizedBox(width: 4),
                FilledButton(onPressed: r.busy ? null : lang.commitRename, child: const Text('적용')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Shows [QuickInfoCard] under the caret.
class _QuickInfoLayer extends StatefulWidget {
  const _QuickInfoLayer({required this.session});

  final ProjectSession session;

  @override
  State<_QuickInfoLayer> createState() => _QuickInfoLayerState();
}

class _QuickInfoLayerState extends State<_QuickInfoLayer> {
  Offset _at = const Offset(60, 8);

  ValueNotifier<SymbolInfo?> get _info => widget.session.language.quickInfo;

  @override
  void initState() {
    super.initState();
    _info.addListener(_place);
  }

  @override
  void didUpdateWidget(_QuickInfoLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.language.quickInfo.removeListener(_place);
      _info.addListener(_place);
    }
  }

  @override
  void dispose() {
    _info.removeListener(_place);
    super.dispose();
  }

  void _place() {
    final box = context.findRenderObject() as RenderBox?;
    final ctrl = widget.session.controller;
    final global = ctrl.positionScreenOffset(ctrl.selection.extent, bottom: true);
    var at = const Offset(60, 8);
    if (box != null && box.hasSize && global != null) {
      final local = box.globalToLocal(global);
      final maxLeft = math.max(8.0, box.size.width - 360);
      final top = local.dy + 4 > box.size.height - 140 ? math.max(8.0, local.dy - 150) : local.dy + 4;
      at = Offset(local.dx.clamp(8.0, maxLeft), top);
    }
    setState(() => _at = at);
  }

  @override
  Widget build(BuildContext context) {
    final info = _info.value;
    return Stack(
      children: [
        if (info != null)
          Positioned(
            left: _at.dx,
            top: _at.dy,
            right: 12,
            child: Align(
              alignment: Alignment.topLeft,
              child: QuickInfoCard(info: info, onClose: widget.session.language.hideQuickInfo),
            ),
          ),
      ],
    );
  }
}

/// Quick info (Ctrl+K, Ctrl+I): the symbol's signature and summary.
class QuickInfoCard extends StatelessWidget {
  const QuickInfoCard({super.key, required this.info, required this.onClose});

  final SymbolInfo info;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    return Material(
      color: c.surfaceHigh,
      elevation: 8,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 260),
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.border),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      info.display,
                      style: TextStyle(
                        fontFamily: DotPadFonts.ui,
                        fontFamilyFallback: DotPadFonts.uiFallback,
                        fontSize: 13,
                        color: c.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (info.documentation.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(info.documentation, style: TextStyle(fontSize: 12.5, color: c.textMuted, height: 1.4)),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      [
                        info.kind,
                        if (info.origin.isNotEmpty) info.origin,
                        '참조 ${info.references.length}개',
                      ].join('  ·  '),
                      style: TextStyle(fontSize: 11.5, color: c.textFaint),
                    ),
                  ],
                ),
              ),
            ),
            ToolButton(icon: Icons.close, tooltip: '닫기 (Esc)', onPressed: onClose),
          ],
        ),
      ),
    );
  }
}

extension on EditorPane {
  void _toggleBreakpointAt(CodeIndicatorValueNotifier notifier, double dy) {
    final value = notifier.value;
    if (value == null) return;
    for (final p in value.paragraphs) {
      if (dy >= p.offset.dy && dy < p.offset.dy + p.height) {
        session.toggleBreakpoint(p.index);
        return;
      }
    }
  }
}

/// The editor's key bindings. Windows and Linux follow Visual Studio (Ctrl+←/→ by word, Home/End, Ctrl+Y redo,
/// Ctrl+H replace); the line, comment, case and folding commands and the chords are in [buildEditorKeymap].
/// Ctrl/Cmd+Enter is left out of "new line": DotPad uses it for "run".
class DotPadShortcuts extends CodeShortcutsActivatorsBuilder {
  const DotPadShortcuts({this.platform});

  /// For tests; null means the current platform.
  final TargetPlatform? platform;

  static const _default = DefaultCodeShortcutsActivatorsBuilder();

  static const _visualStudio = <CodeShortcutType, List<ShortcutActivator>>{
    CodeShortcutType.redo: [
      SingleActivator(LogicalKeyboardKey.keyY, control: true),
      SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true),
    ],
    CodeShortcutType.cursorMoveLineStart: [SingleActivator(LogicalKeyboardKey.home)],
    CodeShortcutType.cursorMoveLineEnd: [SingleActivator(LogicalKeyboardKey.end)],
    CodeShortcutType.cursorMovePageStart: [SingleActivator(LogicalKeyboardKey.home, control: true)],
    CodeShortcutType.cursorMovePageEnd: [SingleActivator(LogicalKeyboardKey.end, control: true)],
    CodeShortcutType.cursorMoveWordBoundaryBackward: [SingleActivator(LogicalKeyboardKey.arrowLeft, control: true)],
    CodeShortcutType.cursorMoveWordBoundaryForward: [SingleActivator(LogicalKeyboardKey.arrowRight, control: true)],
    CodeShortcutType.selectionExtendWordBoundaryBackward: [
      SingleActivator(LogicalKeyboardKey.arrowLeft, control: true, shift: true),
    ],
    CodeShortcutType.selectionExtendWordBoundaryForward: [
      SingleActivator(LogicalKeyboardKey.arrowRight, control: true, shift: true),
    ],
    CodeShortcutType.wordDeleteBackward: [
      SingleActivator(LogicalKeyboardKey.backspace, control: true),
      SingleActivator(LogicalKeyboardKey.backspace, control: true, shift: true),
    ],
    CodeShortcutType.wordDeleteForward: [
      SingleActivator(LogicalKeyboardKey.delete, control: true),
      SingleActivator(LogicalKeyboardKey.delete, control: true, shift: true),
    ],
    // Ctrl+L / Ctrl+Shift+L / Ctrl+D / Ctrl+T / Ctrl+/ are keymap commands (cut line, delete line, duplicate,
    // go to all, toggle comment).
    CodeShortcutType.lineSelect: [],
    CodeShortcutType.lineDelete: [],
    CodeShortcutType.lineDeleteForward: [],
    CodeShortcutType.lineDeleteBackward: [],
    CodeShortcutType.transposeCharacters: [],
    CodeShortcutType.singleLineComment: [],
    CodeShortcutType.multiLineComment: [],
    CodeShortcutType.replace: [SingleActivator(LogicalKeyboardKey.keyH, control: true)],
  };

  @override
  List<ShortcutActivator>? build(CodeShortcutType type) {
    final mac = (platform ?? defaultTargetPlatform) == TargetPlatform.macOS;
    final list = (mac ? null : _visualStudio[type]) ?? _default.build(type);
    if (type != CodeShortcutType.newLine || list == null) return list;
    return [
      for (final a in list)
        if (!(a is SingleActivator &&
            (a.control || a.meta) &&
            (a.trigger == LogicalKeyboardKey.enter || a.trigger == LogicalKeyboardKey.numpadEnter)))
          a,
    ];
  }
}

/// Left of the line numbers: breakpoints (red dots) and the statement the debugger is paused at (yellow arrow).
/// Errors and warnings are shown in the text only, as wavy underlines.
class _Gutter extends StatelessWidget {
  const _Gutter({required this.session, required this.notifier, required this.fontSize});

  final ProjectSession session;
  final CodeIndicatorValueNotifier notifier;
  final double fontSize;

  static const breakpointColor = Color(0xFFE5484D);
  static const pausedColor = Color(0xFFEAB308);

  @override
  Widget build(BuildContext context) {
    final dot = (fontSize * 0.72).clamp(9.0, 14.0);
    // Painted, not built: the editor updates [notifier] while it lays out, when widgets may not rebuild.
    return SizedBox(
      width: dot + 10,
      child: CustomPaint(
        painter: _GutterPainter(session: session, notifier: notifier, dot: dot),
        size: Size.infinite,
      ),
    );
  }
}

class _GutterPainter extends CustomPainter {
  _GutterPainter({required this.session, required this.notifier, required this.dot})
    : super(repaint: Listenable.merge([notifier, session]));

  final ProjectSession session;
  final CodeIndicatorValueNotifier notifier;
  final double dot;

  @override
  void paint(Canvas canvas, Size size) {
    final value = notifier.value;
    if (value == null) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final breakpoints = session.project.breakpoints;
    final paused = session.stopped?.line;
    final red = Paint()..color = _Gutter.breakpointColor;
    final yellow = Paint()..color = _Gutter.pausedColor;
    for (final p in value.paragraphs) {
      final center = Offset(5 + dot / 2, p.offset.dy + p.height / 2);
      if (breakpoints.contains(p.index)) canvas.drawCircle(center, dot / 2, red);
      if (paused == p.index) {
        // The statement the debugger stopped at: a yellow arrow over the dot.
        final h = dot + 2;
        final left = 4.0;
        final arrow = Path()
          ..moveTo(left, center.dy - h / 2)
          ..lineTo(left + h * 0.9, center.dy)
          ..lineTo(left, center.dy + h / 2)
          ..close();
        canvas.drawPath(arrow, yellow);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GutterPainter old) => old.session != session || old.notifier != notifier || old.dot != dot;
}

class CompletionPopup extends StatefulWidget implements PreferredSizeWidget {
  const CompletionPopup({
    super.key,
    required this.notifier,
    required this.onSelected,
    required this.engine,
    required this.fontSize,
    this.maxWidth = double.infinity,
  });

  final ValueNotifier<CodeAutocompleteEditingValue> notifier;
  final ValueChanged<CodeAutocompleteResult> onSelected;
  final CompletionEngine engine;
  final double fontSize;

  /// Phones: never wider than the screen.
  final double maxWidth;

  static const double rowHeight = 28;
  static const int visibleRows = 9;
  static const double docHeight = 72;

  bool get _hasDocs =>
      engine.session.project.language != Language.fsharp || notifier.value.prompts.any((p) => p is SnippetPrompt);

  @override
  Size get preferredSize {
    final rows = math.min(notifier.value.prompts.length, visibleRows);
    return Size(math.min(440, maxWidth), rows * rowHeight + 8 + (_hasDocs ? docHeight : 0));
  }

  @override
  State<CompletionPopup> createState() => _CompletionPopupState();
}

class _CompletionPopupState extends State<CompletionPopup> {
  final ScrollController _scroll = ScrollController();
  Timer? _docTimer;
  String _doc = '';
  String? _docFor;

  @override
  void initState() {
    super.initState();
    widget.notifier.addListener(_onChange);
    _onChange(initial: true);
  }

  @override
  void dispose() {
    widget.notifier.removeListener(_onChange);
    _docTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onChange({bool initial = false}) {
    final v = widget.notifier.value;
    if (v.prompts.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final top = v.index * CompletionPopup.rowHeight;
      final bottom = top + CompletionPopup.rowHeight;
      final viewTop = _scroll.offset;
      final viewBottom = viewTop + _scroll.position.viewportDimension;
      if (top < viewTop) {
        _scroll.jumpTo(top);
      } else if (bottom > viewBottom) {
        _scroll.jumpTo(bottom - _scroll.position.viewportDimension);
      }
    });
    final prompt = v.prompts[v.index];
    if (prompt is SnippetPrompt) {
      _docTimer?.cancel();
      _docFor = null;
      _doc = prompt.snippet.expand().text;
      if (!initial) setState(() {});
      return;
    }
    if (!widget._hasDocs) return;
    if (prompt is! ServerPrompt || _docFor == prompt.item.label) return;
    _docTimer?.cancel();
    _docTimer = Timer(const Duration(milliseconds: 120), () async {
      final label = prompt.item.label;
      final text = await widget.engine.describe(prompt.item);
      if (!mounted) return;
      setState(() {
        _docFor = label;
        _doc = text;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final size = widget.preferredSize;
    // The editor overlay hosts this popup under its own Material (from package:flutter/material),
    // which ink effects from material_ui do not see; give them a Material of their own.
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: size.width,
        height: size.height,
        margin: const EdgeInsets.only(top: 4),
        decoration: BoxDecoration(
          color: c.surfaceHigh,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.border),
          boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 18, offset: Offset(0, 6))],
        ),
        clipBehavior: Clip.antiAlias,
        child: ValueListenableBuilder<CodeAutocompleteEditingValue>(
          valueListenable: widget.notifier,
          builder: (context, value, _) {
            return Column(
              children: [
                Expanded(
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemExtent: CompletionPopup.rowHeight,
                    itemCount: value.prompts.length,
                    itemBuilder: (context, i) {
                      final prompt = value.prompts[i];
                      final item = prompt is ServerPrompt ? prompt.item : null;
                      final snippet = prompt is SnippetPrompt ? prompt.snippet : null;
                      final selected = i == value.index;
                      final kind = snippet != null ? 'snippet' : (item?.kind ?? 'text');
                      final detail = snippet?.description ?? item?.detail ?? '';
                      return InkWell(
                        onTap: () => widget.onSelected(value.copyWith(index: i).autocomplete),
                        child: Container(
                          color: selected ? c.accent.withValues(alpha: 0.22) : null,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Row(
                            children: [
                              Icon(kindIcon(kind), size: 15, color: kindColor(kind)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text.rich(
                                  _highlight(item?.label ?? prompt.word, value.input, c),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: widget.fontSize * 0.9, color: c.text),
                                ),
                              ),
                              if (detail.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(left: 8),
                                  child: Text(
                                    detail,
                                    style: TextStyle(fontSize: widget.fontSize * 0.78, color: c.textFaint),
                                    maxLines: 1,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                if (widget._hasDocs)
                  Container(
                    height: CompletionPopup.docHeight,
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: c.border)),
                    ),
                    child: SingleChildScrollView(
                      child: Text(
                        _doc.isEmpty ? ' ' : _doc.replaceAll('\r\n', '\n').replaceAll(' ', ' '),
                        style: TextStyle(fontSize: 12, color: c.textMuted, height: 1.4),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  TextSpan _highlight(String label, String input, DotPadColors c) {
    if (input.isNotEmpty && label.toLowerCase().startsWith(input.toLowerCase())) {
      return TextSpan(
        children: [
          TextSpan(
            text: label.substring(0, input.length),
            style: TextStyle(color: c.accent, fontWeight: FontWeight.w700),
          ),
          TextSpan(text: label.substring(input.length)),
        ],
      );
    }
    return TextSpan(text: label);
  }
}

/// Extra keys for touch keyboards that hide brackets and symbols.
class MobileKeyBar extends StatelessWidget {
  const MobileKeyBar({super.key, required this.session});

  final ProjectSession session;

  static const _keys = [
    '⇥',
    '←',
    '→',
    '(',
    ')',
    '{',
    '}',
    '[',
    ']',
    ';',
    '.',
    ',',
    '"',
    '=',
    '<',
    '>',
    '+',
    '-',
    '*',
    '/',
    '|',
    '&',
    '!',
    ':',
    '\'',
    '_',
    '\$',
  ];

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final ctrl = session.controller;
    // Part of the editor's tap region: tapping a key must not take focus away from the editor,
    // which would close the on-screen keyboard.
    return CodeEditorTapRegion(
      child: Container(
        height: 42,
        decoration: BoxDecoration(
          color: c.surface,
          border: Border(top: BorderSide(color: c.border)),
        ),
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
          children: [
            _key(context, Icons.undo, () => ctrl.undo()),
            _key(context, Icons.redo, () => ctrl.redo()),
            for (final k in _keys)
              _textKey(context, k, () {
                // Commit the keyboard's composing word first, or it would be re-applied around the inserted key.
                if (ctrl.isComposing) ctrl.clearComposing();
                switch (k) {
                  case '⇥':
                    // As the Tab key: accepts the completion shown, else the next snippet field, else indents.
                    final focus = session.focusNode.context;
                    if (focus == null || Actions.maybeInvoke(focus, const CodeShortcutIndentIntent()) == null) {
                      if (!session.completion.snippets.next(ctrl)) ctrl.applyIndent();
                    }
                  case '←':
                    ctrl.moveCursor(AxisDirection.left);
                  case '→':
                    ctrl.moveCursor(AxisDirection.right);
                  default:
                    ctrl.replaceSelection(k);
                }
                HapticFeedback.selectionClick();
              }),
          ],
        ),
      ),
    );
  }

  Widget _key(BuildContext context, IconData icon, VoidCallback onTap) {
    final c = DotPadColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Material(
        color: c.surfaceHigh,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: SizedBox(width: 38, child: Icon(icon, size: 17, color: c.textMuted)),
        ),
      ),
    );
  }

  Widget _textKey(BuildContext context, String label, VoidCallback onTap) {
    final c = DotPadColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Material(
        color: c.surfaceHigh,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: SizedBox(
            width: 34,
            child: Center(
              child: Text(
                label,
                style: TextStyle(fontSize: 16, color: c.text, fontWeight: FontWeight.w500),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
