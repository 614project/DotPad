import 'dart:math' as math;

import 'package:re_editor/re_editor.dart';

import '../core/snippets.dart';

/// The placeholders of the last inserted snippet, visited with Tab.
class _ActiveSnippet {
  _ActiveSnippet(this.stops, this.lineCount, this.lineLengths);

  /// Absolute positions: (line, start, end).
  final List<(int, int, int)> stops;
  final int lineCount;
  final Map<int, int> lineLengths;
  int current = 0;
}

/// Inserts snippets and walks their placeholders with Tab.
class SnippetNavigator {
  _ActiveSnippet? _snippet;

  bool get active => _snippet != null;

  /// Replaces the selection with [snippet] and selects its first placeholder.
  void insert(Snippet snippet, CodeLineEditingController controller) {
    if (!controller.selection.isCollapsed) controller.deleteSelection();
    final sel = controller.selection;
    final line = sel.extentIndex;
    final column = sel.extentOffset;
    final lineText = controller.codeLines[line].text;
    final indent = RegExp(r'^[ \t]*').firstMatch(lineText)!.group(0)!;
    final expansion = snippet.expand(indent: indent, indentUnit: ' ' * controller.options.indentSize);
    controller.replaceSelection(expansion.text);
    final stops = [
      for (final s in expansion.stops)
        (line + s.line, s.line == 0 ? column + s.start : s.start, s.line == 0 ? column + s.end : s.end),
    ];
    final active = _ActiveSnippet(stops, controller.lineCount, {
      for (final s in stops) s.$1: controller.codeLines[s.$1].text.length,
    });
    _select(controller, stops.first);
    _snippet = stops.length > 1 ? active : null;
  }

  /// Tab inside an inserted snippet: moves to the next placeholder. Returns false when no snippet is active
  /// (or the caret left it), so Tab indents as usual.
  bool next(CodeLineEditingController controller) {
    final active = _snippet;
    if (active == null) return false;
    final sel = controller.selection;
    final (line, start, _) = active.stops[active.current];
    if (controller.lineCount != active.lineCount || sel.baseIndex != line || sel.extentIndex != line) {
      _snippet = null;
      return false;
    }
    // Typing in the current placeholder shifts the later ones on the same line.
    final delta = controller.codeLines[line].text.length - active.lineLengths[line]!;
    if (sel.startOffset < start || sel.endOffset > active.stops[active.current].$3 + delta) {
      _snippet = null;
      return false;
    }
    if (delta != 0) {
      for (var i = active.current + 1; i < active.stops.length; i++) {
        final (l, s, e) = active.stops[i];
        if (l == line && s >= start) active.stops[i] = (l, s + delta, e + delta);
      }
      active.lineLengths[line] = active.lineLengths[line]! + delta;
    }
    active.current++;
    _select(controller, active.stops[active.current]);
    if (active.current == active.stops.length - 1) _snippet = null;
    return true;
  }

  static void _select(CodeLineEditingController controller, (int, int, int) stop) {
    final (line, start, end) = stop;
    final length = controller.codeLines[line].text.length;
    controller.selection = CodeLineSelection(
      baseIndex: line,
      baseOffset: math.min(start, length),
      extentIndex: line,
      extentOffset: math.min(end, length),
    );
    controller.makeCursorVisible();
  }
}
