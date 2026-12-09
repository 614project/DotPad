import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

import '../core/protocol.dart';
import 'workspace.dart';

/// "Find All References" results.
class ReferenceList {
  const ReferenceList(this.symbol, this.lines);

  final SymbolInfo symbol;

  /// The text of each reference's line, in the order of [SymbolInfo.references].
  final List<String> lines;
}

/// Inline rename in progress (Ctrl+R, Ctrl+R / F2): the editor shows the new name at every reference while
/// it is typed; Enter applies it through the language server, Esc puts the old text back.
class RenameState {
  RenameState(this.symbol, this.original, this.selection, this.spans) : name = symbol.name;

  final SymbolInfo symbol;
  final String original;
  final CodeLineSelection selection;

  /// The references (single-line spans) in the original text, sorted.
  final List<SymbolSpan> spans;

  String name;
  bool busy = false;

  /// The first preview started an undo step; the later ones and the result share it.
  bool recorded = false;

  /// The references with [name] in place.
  List<SymbolSpan> get currentSpans {
    final delta = name.length - symbol.name.length;
    final result = <SymbolSpan>[];
    var line = -1;
    var shift = 0;
    for (final s in spans) {
      if (s.line != line) {
        line = s.line;
        shift = 0;
      }
      result.add(SymbolSpan(s.line, s.column + shift, s.line, s.column + shift + name.length));
      shift += delta;
    }
    return result;
  }

  /// [original] with every reference renamed to [name].
  String get preview {
    final lines = original.split('\n');
    for (final s in spans.reversed) {
      final text = lines[s.line];
      lines[s.line] = text.substring(0, s.column) + name + text.substring(s.endColumn);
    }
    return lines.join('\n');
  }
}

/// Language-server commands of the editor: rename, format, go to definition, find all references, quick info.
class LanguageCommands extends ChangeNotifier {
  LanguageCommands(this.session) {
    _controller.addListener(_onEditorChanged);
  }

  final ProjectSession session;

  /// A short message for the editor's status line (cleared after a few seconds).
  final ValueNotifier<String?> message = ValueNotifier<String?>(null);
  Timer? _messageTimer;

  /// Quick info (Ctrl+K, Ctrl+I) of the symbol at the caret.
  final ValueNotifier<SymbolInfo?> quickInfo = ValueNotifier<SymbolInfo?>(null);

  ReferenceList? references;
  RenameState? rename;

  CodeLineEditingController get _controller => session.controller;

  CodeLineSelection? _quickInfoAt;

  /// Quick info closes when the caret moves.
  void _onEditorChanged() {
    if (quickInfo.value != null && _controller.selection != _quickInfoAt) hideQuickInfo();
    // The text was edited some other way (the editor, undo): the rename is abandoned and the text kept.
    final r = rename;
    if (r != null && !r.busy && _controller.text != r.preview) {
      rename = null;
      _controller.forceRepaint();
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onEditorChanged);
    _messageTimer?.cancel();
    message.dispose();
    quickInfo.dispose();
    super.dispose();
  }

  void flash(String text, {int seconds = 4}) {
    _messageTimer?.cancel();
    message.value = text;
    _messageTimer = Timer(Duration(seconds: seconds), () => message.value = null);
  }

  Future<SymbolInfo?> _symbolAtCaret() async {
    final client = session.workspace.connection.client;
    if (client == null) {
      flash('서버에 연결되지 않았습니다.');
      return null;
    }
    final caret = _controller.selection.extent;
    try {
      final symbol = await client.symbol(
        session.project.language,
        session.project.languageVersion,
        _controller.text,
        caret.index,
        caret.offset,
      );
      if (symbol == null) flash('커서 위치에 기호가 없습니다.');
      return symbol;
    } catch (e) {
      flash('기호를 찾지 못했습니다: $e');
      return null;
    }
  }

  // ------------------------------------------------------------------------------------------- navigation

  /// F12: moves the caret to the symbol's declaration.
  Future<void> goToDefinition() async {
    final symbol = await _symbolAtCaret();
    if (symbol == null) return;
    final def = symbol.definition;
    if (def == null) {
      flash('${symbol.display} — ${symbol.origin.isEmpty ? '이 파일 밖' : symbol.origin}에 정의되어 있습니다.', seconds: 6);
      return;
    }
    _select(def);
  }

  /// Shift+F12: lists every reference in the references tab.
  Future<void> findAllReferences() async {
    final symbol = await _symbolAtCaret();
    if (symbol == null) return;
    final lines = _controller.text.split('\n');
    references = ReferenceList(symbol, [for (final r in symbol.references) r.line < lines.length ? lines[r.line] : '']);
    session.setTab(BottomTab.references);
    notifyListeners();
  }

  void _select(SymbolSpan s) {
    _controller.selection = CodeLineSelection(
      baseIndex: s.line,
      baseOffset: s.column,
      extentIndex: s.endLine,
      extentOffset: s.endColumn,
    );
    _controller.makeCursorCenterIfInvisible();
    session.focusNode.requestFocus();
  }

  /// Picks a reference from the list.
  void revealReference(SymbolSpan s, {bool focus = true}) {
    _controller.selection = CodeLineSelection(
      baseIndex: s.line,
      baseOffset: s.column,
      extentIndex: s.endLine,
      extentOffset: s.endColumn,
    );
    _controller.makeCursorCenterIfInvisible();
    if (focus) session.focusNode.requestFocus();
  }

  /// Ctrl+K, Ctrl+I: shows the symbol's signature and documentation.
  Future<void> showQuickInfo() async {
    final at = _controller.selection;
    final symbol = await _symbolAtCaret();
    if (_controller.selection != at) return;
    _quickInfoAt = at;
    quickInfo.value = symbol;
  }

  void hideQuickInfo() => quickInfo.value = null;

  // ------------------------------------------------------------------------------------------------ format

  /// Ctrl+K, Ctrl+D (whole document) and Ctrl+K, Ctrl+F (selected lines).
  Future<void> format({bool selectionOnly = false}) async {
    final client = session.workspace.connection.client;
    if (client == null) {
      flash('서버에 연결되지 않았습니다.');
      return;
    }
    final code = _controller.text;
    final sel = _controller.selection;
    final unfold = _controller.unfoldLineSelection;
    try {
      final result = await client.format(
        session.project.language,
        session.project.languageVersion,
        code,
        startLine: selectionOnly ? unfold.startIndex : null,
        endLine: selectionOnly ? unfold.endIndex : null,
      );
      if (!result.success) {
        flash(result.error);
        return;
      }
      if (_controller.text != code) return; // edited meanwhile
      if (result.code == code) {
        flash('서식이 이미 맞습니다.');
        return;
      }
      _replaceText(result.code, sel.extentIndex, sel.extentOffset);
      flash(selectionOnly ? '선택 영역의 서식을 맞췄습니다.' : '문서 서식을 맞췄습니다.');
    } catch (e) {
      flash('서식을 맞추지 못했습니다: $e');
    }
  }

  /// Replaces the whole text as one undo step, keeping the caret near where it was.
  void _replaceText(String text, int line, int column, {bool record = true}) {
    final lines = text.split('\n');
    final l = line.clamp(0, lines.length - 1);
    final value = CodeLineEditingValue(
      codeLines: CodeLines.of(lines.map(CodeLine.new)),
      selection: CodeLineSelection.collapsed(index: l, offset: column.clamp(0, lines[l].length)),
    );
    if (record) {
      _controller.runRevocableOp(() => _controller.value = value);
    } else {
      _controller.value = value;
    }
    _controller.makeCursorVisible();
  }

  // ------------------------------------------------------------------------------------------------ rename

  /// Ctrl+R, Ctrl+R / F2: starts renaming the symbol at the caret.
  Future<void> startRename() async {
    if (rename != null) return;
    final symbol = await _symbolAtCaret();
    if (symbol == null) return;
    if (!symbol.canRename) {
      flash(symbol.reason.isEmpty ? '이 기호는 이름을 바꿀 수 없습니다.' : symbol.reason, seconds: 6);
      return;
    }
    final spans = [
      for (final s in symbol.references)
        if (s.line == s.endLine) s,
    ]..sort((a, b) => a.line != b.line ? a.line - b.line : a.column - b.column);
    if (spans.isEmpty) return;
    session.multiCursor.clear();
    final original = _controller.text;
    rename = RenameState(symbol, original, _controller.selection, spans);
    _controller.forceRepaint();
    notifyListeners();
  }

  /// Shows [name] at every reference while it is typed.
  void updateRename(String name) {
    final r = rename;
    if (r == null || r.busy) return;
    r.name = name;
    final caret = _caretSpan(r);
    _replaceText(r.preview, caret.line, caret.endColumn, record: !r.recorded);
    r.recorded = true;
    notifyListeners();
  }

  /// The reference the caret was on (or the first one), with the current name.
  SymbolSpan _caretSpan(RenameState r) {
    final at = r.selection.extent;
    final current = r.currentSpans;
    for (var i = 0; i < r.spans.length; i++) {
      final s = r.spans[i];
      if (s.line == at.index && s.column <= at.offset && at.offset <= s.endColumn) return current[i];
    }
    return current.first;
  }

  /// Enter: renames through the language server (which also fixes conflicts), or reports why it cannot.
  Future<void> commitRename() async {
    final r = rename;
    if (r == null || r.busy) return;
    if (r.name == r.symbol.name) {
      cancelRename();
      return;
    }
    final client = session.workspace.connection.client;
    if (client == null) {
      flash('서버에 연결되지 않았습니다.');
      return;
    }
    r.busy = true;
    notifyListeners();
    final at = r.spans.firstWhere(
      (s) =>
          s.line == r.selection.extentIndex &&
          s.column <= r.selection.extentOffset &&
          r.selection.extentOffset <= s.endColumn,
      orElse: () => r.spans.first,
    );
    try {
      final result = await client.rename(
        session.project.language,
        session.project.languageVersion,
        r.original,
        at.line,
        at.column,
        r.name,
      );
      r.busy = false;
      if (rename != r) return;
      if (!result.success) {
        flash(result.error, seconds: 6);
        notifyListeners();
        return;
      }
      final caret = _caretSpan(r);
      rename = null;
      _replaceText(result.code, caret.line, caret.endColumn, record: !r.recorded);
      _controller.forceRepaint();
      flash(
        result.warning.isNotEmpty
            ? '${result.warning} (Ctrl+Z 로 되돌릴 수 있습니다)'
            : "'${r.symbol.name}' → '${r.name}' (${r.spans.length}곳)",
        seconds: result.warning.isNotEmpty ? 8 : 4,
      );
      notifyListeners();
      session.focusNode.requestFocus();
    } catch (e) {
      r.busy = false;
      flash('이름을 바꾸지 못했습니다: $e');
      notifyListeners();
    }
  }

  /// Esc: puts the original text back.
  void cancelRename() {
    final r = rename;
    if (r == null) return;
    rename = null;
    if (r.recorded) {
      _controller.undo(); // back to before the first preview
    }
    if (_controller.text != r.original) {
      _controller.value = CodeLineEditingValue(
        codeLines: CodeLines.of(r.original.split('\n').map(CodeLine.new)),
        selection: r.selection,
      );
    } else {
      _controller.selection = r.selection;
    }
    _controller.forceRepaint();
    notifyListeners();
    session.focusNode.requestFocus();
  }
}
