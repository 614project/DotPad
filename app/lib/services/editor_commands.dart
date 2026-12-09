import 'package:flutter/services.dart';
import 'package:re_editor/re_editor.dart';

import '../core/text_edits.dart' as te;
import '../core/text_edits.dart' show TextPos, TextSel, TextState;

/// Visual Studio editing commands applied to an editor controller. Each change is one undo step.
class EditorCommands {
  EditorCommands(this.controller, {required this.lineComment, this.multiCursor});

  final CodeLineEditingController controller;
  final String lineComment;
  final CodeMultiCursorController? multiCursor;

  /// Selections Shift+Alt+- goes back to (Shift+Alt+= pushes the one it replaced).
  final List<CodeLineSelection> _expandHistory = [];
  CodeLineSelection? _expanded;

  /// The text and selection as plain lines. Folded code is unfolded first.
  TextState get state {
    expandAll();
    final lines = [for (var i = 0; i < controller.codeLines.length; i++) controller.codeLines[i].text];
    final s = controller.selection;
    return TextState(lines, TextSel(TextPos(s.baseIndex, s.baseOffset), TextPos(s.extentIndex, s.extentOffset)));
  }

  void apply(TextState next, {bool record = true}) {
    final sel = next.selection;
    final value = CodeLineEditingValue(
      codeLines: CodeLines.of(next.lines.map(CodeLine.new)),
      selection: CodeLineSelection(
        baseIndex: sel.base.line,
        baseOffset: sel.base.column,
        extentIndex: sel.extent.line,
        extentOffset: sel.extent.column,
      ),
    );
    if (record) {
      controller.runRevocableOp(() => controller.value = value);
    } else {
      controller.value = value;
    }
    controller.makeCursorVisible();
  }

  void _select(TextSel sel) {
    controller.selection = CodeLineSelection(
      baseIndex: sel.base.line,
      baseOffset: sel.base.column,
      extentIndex: sel.extent.line,
      extentOffset: sel.extent.column,
    );
    controller.makeCursorVisible();
  }

  void duplicate() => apply(te.duplicate(state));

  void deleteLine() => apply(te.deleteLines(state).$1);

  void cutLine() {
    final (next, removed) = te.deleteLines(state);
    Clipboard.setData(ClipboardData(text: removed));
    apply(next);
  }

  void openLineBelow() => apply(te.openLine(state, below: true));

  void openLineAbove() => apply(te.openLine(state, below: false));

  void comment() => apply(te.commentLines(state, lineComment, comment: true));

  void uncomment() => apply(te.commentLines(state, lineComment, comment: false));

  void toggleComment() => apply(te.commentLines(state, lineComment));

  /// Returns false when the caret is not next to a brace with a match.
  bool gotoBrace({bool extend = false}) {
    final next = te.gotoBrace(state, extend: extend);
    if (next == null) return false;
    _select(next.selection);
    return true;
  }

  void lowercase() => _changeCase(upper: false);

  void uppercase() => _changeCase(upper: true);

  void _changeCase({required bool upper}) {
    final multi = multiCursor;
    if (multi != null && multi.isActive) {
      multi.transform((t) => upper ? t.toUpperCase() : t.toLowerCase());
      return;
    }
    apply(te.changeCase(state, upper: upper));
  }

  void selectWord() => _select(te.selectWord(state).selection);

  void expandSelection() {
    final current = controller.selection;
    if (_expanded != current) _expandHistory.clear();
    final next = te.expandSelection(state);
    if (next == null) return;
    _expandHistory.add(current);
    _select(next);
    _expanded = controller.selection;
  }

  void shrinkSelection() {
    if (_expanded != controller.selection || _expandHistory.isEmpty) {
      _expandHistory.clear();
      return;
    }
    controller.selection = _expandHistory.removeLast();
    controller.makeCursorVisible();
    _expanded = controller.selection;
  }

  // Folding (Ctrl+M chords). Regions are the editor's brace regions.

  List<CodeChunk> get _regions => const DefaultCodeChunkAnalyzer().run(controller.codeLines);

  bool get _hasFolded {
    for (var i = 0; i < controller.codeLines.length; i++) {
      if (controller.codeLines[i].chunkParent) return true;
    }
    return false;
  }

  /// Ctrl+M, Ctrl+P (stop outlining): unfolds everything.
  void expandAll() {
    while (_hasFolded) {
      for (var i = controller.codeLines.length - 1; i >= 0; i--) {
        if (controller.codeLines[i].chunkParent) controller.expandChunk(i);
      }
    }
  }

  /// Ctrl+M, Ctrl+M: folds the innermost region around the caret, or unfolds the folded line it is on.
  void toggleFold() {
    final line = controller.selection.extentIndex;
    if (controller.codeLines[line].chunkParent) {
      controller.expandChunk(line);
      return;
    }
    CodeChunk? best;
    for (final r in _regions) {
      if (r.index <= line && line <= r.end && (best == null || r.index > best.index)) best = r;
    }
    if (best != null) controller.collapseChunk(best.index, best.end);
  }

  /// Ctrl+M, Ctrl+L: unfolds everything when something is folded, otherwise folds every region.
  void toggleAllFolds() {
    if (_hasFolded) {
      expandAll();
      return;
    }
    final regions = _regions.toList()..sort((a, b) => b.index.compareTo(a.index));
    for (final r in regions) {
      controller.collapseChunk(r.index, r.end);
    }
  }

  /// Ctrl+M, Ctrl+O: folds method and property bodies.
  void collapseToDefinitions() {
    expandAll();
    final lines = [for (var i = 0; i < controller.codeLines.length; i++) controller.codeLines[i].text];
    final regions = te.definitionRegions(lines, [for (final r in _regions) (r.index, r.end)])
      ..sort((a, b) => b.$1.compareTo(a.$1));
    for (final r in regions) {
      controller.collapseChunk(r.$1, r.$2);
    }
  }
}
