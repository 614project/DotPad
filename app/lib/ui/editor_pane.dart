import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

import '../core/language.dart';
import '../services/completion.dart';
import '../services/workspace.dart';
import 'common.dart';
import 'find_bar.dart';
import 'theme.dart';

class EditorPane extends StatelessWidget {
  const EditorPane({super.key, required this.session, required this.fontSize, required this.wordWrap});

  final ProjectSession session;
  final double fontSize;
  final bool wordWrap;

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
    return CodeAutocomplete(
      promptsBuilder: session.completion,
      refreshListenable: session.completion.refresh,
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
        scrollController: session.scroll,
        focusNode: session.focusNode,
        autofocus: true,
        wordWrap: wordWrap,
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
          // Tapping the gutter or a line number toggles a breakpoint (the fold markers keep their own taps).
          return GestureDetector(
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
                DefaultCodeChunkIndicator(width: 18, controller: chunkController, notifier: notifier),
              ],
            ),
          );
        },
        findBuilder: (context, controller, readOnly) => FindBar(controller: controller, readOnly: readOnly),
        shortcutsActivatorsBuilder: const DotPadShortcuts(),
        shortcutOverrideActions: {
          CodeShortcutSaveIntent: CallbackAction<CodeShortcutSaveIntent>(onInvoke: (_) => session.save()),
          CodeShortcutIndentIntent: CallbackAction<CodeShortcutIndentIntent>(
            onInvoke: (_) {
              if (!session.completion.snippets.next(session.controller)) session.controller.applyIndent();
              return null;
            },
          ),
        },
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

/// The editor's default key bindings, minus Ctrl/Cmd+Enter which DotPad uses for "run".
class DotPadShortcuts extends CodeShortcutsActivatorsBuilder {
  const DotPadShortcuts();

  static const _default = DefaultCodeShortcutsActivatorsBuilder();

  @override
  List<ShortcutActivator>? build(CodeShortcutType type) {
    final list = _default.build(type);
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

/// Left of the line numbers: breakpoints (red dots), the statement the debugger is paused at (yellow arrow) and
/// lines with errors or warnings (a colored bar at the edge).
class _Gutter extends StatelessWidget {
  const _Gutter({required this.session, required this.notifier, required this.fontSize});

  final ProjectSession session;
  final CodeIndicatorValueNotifier notifier;
  final double fontSize;

  static const breakpointColor = Color(0xFFE5484D);
  static const pausedColor = Color(0xFFEAB308);

  @override
  Widget build(BuildContext context) {
    final c = DotPadColors.of(context);
    final dot = (fontSize * 0.72).clamp(9.0, 14.0);
    return ListenableBuilder(
      listenable: Listenable.merge([notifier, session]),
      builder: (context, _) {
        final value = notifier.value;
        final marks = <Widget>[];
        if (value != null) {
          final byLine = <int, int>{};
          for (final d in session.diagnostics) {
            final current = byLine[d.startLine];
            if (current == null || d.severity.index < current) byLine[d.startLine] = d.severity.index;
          }
          final breakpoints = session.project.breakpoints;
          final paused = session.stopped?.line;
          for (final p in value.paragraphs) {
            final sev = byLine[p.index];
            if (sev != null) {
              marks.add(
                Positioned(
                  top: p.offset.dy + 3,
                  left: 0,
                  child: Container(
                    width: 3,
                    height: (p.height - 6).clamp(4.0, 100.0),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(2),
                      color: sev == 0 ? c.error : (sev == 1 ? c.warning : c.accent),
                    ),
                  ),
                ),
              );
            }
            if (breakpoints.contains(p.index)) {
              marks.add(
                Positioned(
                  top: p.offset.dy + (p.height - dot) / 2,
                  left: 6,
                  child: Container(
                    width: dot,
                    height: dot,
                    decoration: const BoxDecoration(shape: BoxShape.circle, color: breakpointColor),
                  ),
                ),
              );
            }
            if (paused == p.index) {
              marks.add(
                Positioned(
                  top: p.offset.dy + (p.height - dot - 6) / 2,
                  left: 3,
                  child: Icon(Icons.play_arrow_rounded, size: dot + 6, color: pausedColor),
                ),
              );
            }
          }
        }
        return SizedBox(
          width: dot + 10,
          child: ClipRect(
            child: Stack(clipBehavior: Clip.none, children: marks),
          ),
        );
      },
    );
  }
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
                    if (!session.completion.snippets.next(ctrl)) ctrl.applyIndent();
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
