part of re_editor;

/// DotPad: Visual Studio style multi-caret editing and box (column) selection.
///
/// The primary caret is the editing controller's own selection; the others are [extraSelections]. Typing,
/// deleting and caret moves apply to every caret, and each edit is one undo step (a run of typed characters
/// is one step). Any change that does not come from here (a click, undo, an edit through the controller)
/// goes back to a single caret.
class CodeMultiCursorController extends ChangeNotifier {
  CodeMultiCursorController(this.controller) : _seen = controller.value {
    controller.addListener(_onValueChanged);
  }

  final CodeLineEditingController controller;

  List<CodeLineSelection> _extra = const [];
  _CodeBox? _box;
  CodeLineEditingValue _seen;
  bool _typing = false;
  _CodeFieldRender? Function()? _render;

  /// The carets and selections besides the controller's own.
  List<CodeLineSelection> get extraSelections => _extra;

  /// Whether more than one caret is active.
  bool get isActive => _extra.isNotEmpty;

  /// Whether a box (column) selection is being made.
  bool get isBox => _box != null;

  /// All selections, the primary one first.
  List<CodeLineSelection> get selections => [controller.selection, ..._extra];

  @override
  void dispose() {
    controller.removeListener(_onValueChanged);
    super.dispose();
  }

  /// Back to the primary caret only. Returns whether there was anything to clear.
  bool clear() {
    if (_extra.isEmpty && _box == null) {
      return false;
    }
    _extra = const [];
    _box = null;
    _typing = false;
    notifyListeners();
    return true;
  }

  void _onValueChanged() {
    final CodeLineEditingValue value = controller.value;
    final bool changed = value.codeLines != _seen.codeLines ||
        value.selection != _seen.selection;
    _seen = value;
    if (changed) {
      clear();
    }
  }

  // ---------------------------------------------------------------------------------------------------------
  // Adding carets

  /// Adds a caret (Ctrl+Alt+click). The new caret becomes the primary one.
  void addCaret(CodeLinePosition position) {
    final _CodeDoc doc = _doc();
    final CodeLinePosition clamped = doc.clamp(position);
    final List<CodeLineSelection> all = selections;
    final int existing = all.indexWhere((s) =>
        s.isCollapsed &&
        s.extent.index == clamped.index &&
        s.extent.offset == clamped.offset);
    if (existing >= 0) {
      // Clicking an existing caret removes it (as long as another remains).
      if (all.length > 1) {
        all.removeAt(existing);
        _setSelections(doc, all.first, all.skip(1).toList());
      }
      return;
    }
    _setSelections(doc, CodeLineSelection.fromPosition(position: clamped), all);
  }

  /// Shift+Alt+. : selects the next occurrence of the selected text (or of the word at the caret).
  bool selectNextMatch() {
    final _CodeDoc doc = _doc();
    final CodeLineSelection primary = controller.selection;
    if (primary.isCollapsed) {
      final CodeLineSelection? word = doc.wordAt(primary.extent);
      if (word == null) {
        return false;
      }
      _setSelections(doc, word, _extra);
      return true;
    }
    final String needle = doc.textOf(primary);
    if (needle.isEmpty) {
      return false;
    }
    final List<CodeLineSelection> all = selections;
    final Set<int> taken = {
      for (final CodeLineSelection s in all) doc.abs(s.start)
    };
    int from = all.map((s) => doc.abs(s.end)).reduce(max);
    for (int pass = 0; pass < 2; pass++) {
      int at = doc.text.indexOf(needle, from);
      while (at >= 0) {
        if (!taken.contains(at)) {
          _setSelections(doc, doc.selection(at, at + needle.length), all);
          return true;
        }
        at = doc.text.indexOf(needle, at + 1);
      }
      from = 0;
    }
    return false;
  }

  /// Shift+Alt+; : selects every occurrence of the selected text (or of the word at the caret).
  bool selectAllMatches() {
    final _CodeDoc doc = _doc();
    CodeLineSelection primary = controller.selection;
    if (primary.isCollapsed) {
      final CodeLineSelection? word = doc.wordAt(primary.extent);
      if (word == null) {
        return false;
      }
      primary = word;
    }
    final String needle = doc.textOf(primary);
    if (needle.isEmpty) {
      return false;
    }
    final int primaryStart = doc.abs(primary.start);
    final List<CodeLineSelection> others = [];
    int at = doc.text.indexOf(needle);
    while (at >= 0) {
      if (at != primaryStart) {
        others.add(doc.selection(at, at + needle.length));
      }
      at = doc.text.indexOf(needle, at + needle.length);
    }
    _setSelections(doc, primary, others);
    return true;
  }

  /// Shift+Alt+, : removes the most recently added caret.
  bool removeLastCaret() {
    if (_extra.isEmpty) {
      return false;
    }
    final _CodeDoc doc = _doc();
    _setSelections(doc, _extra.first, _extra.skip(1).toList());
    return true;
  }

  // ---------------------------------------------------------------------------------------------------------
  // Box selection

  /// Shift+Alt+arrow: starts or grows a box selection from the primary selection.
  void boxExtend(AxisDirection direction) {
    final _CodeDoc doc = _doc();
    final _CodeBox box = _box ?? _CodeBox.fromSelection(controller.selection);
    switch (direction) {
      case AxisDirection.up:
        box.activeLine = max(0, box.activeLine - 1);
        break;
      case AxisDirection.down:
        box.activeLine = min(doc.lines.length - 1, box.activeLine + 1);
        break;
      case AxisDirection.left:
        box.activeColumn = max(0, box.activeColumn - 1);
        break;
      case AxisDirection.right:
        box.activeColumn++;
        break;
    }
    _applyBox(doc, box);
  }

  /// Alt+drag: starts a box selection at a line and column (the column may lie past the line's end).
  void boxStart(CodeLinePosition position) {
    final _CodeDoc doc = _doc();
    final int line = position.index.clamp(0, doc.lines.length - 1);
    _applyBox(doc, _CodeBox(line, position.offset, line, position.offset));
  }

  /// Alt+drag: moves the box's active corner.
  void boxUpdate(CodeLinePosition position) {
    final _CodeBox? box = _box;
    if (box == null) {
      boxStart(position);
      return;
    }
    final _CodeDoc doc = _doc();
    box.activeLine = position.index.clamp(0, doc.lines.length - 1);
    box.activeColumn = max(0, position.offset);
    _applyBox(doc, box);
  }

  void _applyBox(_CodeDoc doc, _CodeBox box) {
    final List<CodeLineSelection> others = [];
    CodeLineSelection? primary;
    final int first = min(box.anchorLine, box.activeLine);
    final int last = max(box.anchorLine, box.activeLine);
    for (int line = first; line <= last; line++) {
      final int length = doc.lines[line].length;
      final CodeLineSelection selection = CodeLineSelection(
        baseIndex: line,
        baseOffset: min(box.anchorColumn, length),
        extentIndex: line,
        extentOffset: min(box.activeColumn, length),
      );
      if (line == box.activeLine) {
        primary = selection;
      } else {
        others.add(selection);
      }
    }
    _setSelections(doc, primary!, others, box: box);
  }

  // ---------------------------------------------------------------------------------------------------------
  // Caret moves

  /// Arrow keys. With [extend], every selection grows instead.
  void move(AxisDirection direction, {bool extend = false}) {
    _moveEach((doc, s) {
      if (!extend &&
          !s.isCollapsed &&
          (direction == AxisDirection.left ||
              direction == AxisDirection.right)) {
        return CodeLineSelection.fromPosition(
            position: direction == AxisDirection.left ? s.start : s.end);
      }
      final CodeLinePosition p = s.extent;
      final CodeLinePosition to;
      switch (direction) {
        case AxisDirection.left:
          to = p.offset > 0
              ? CodeLinePosition(index: p.index, offset: p.offset - 1)
              : p.index > 0
                  ? CodeLinePosition(
                      index: p.index - 1, offset: doc.lines[p.index - 1].length)
                  : p;
          break;
        case AxisDirection.right:
          to = p.offset < doc.lines[p.index].length
              ? CodeLinePosition(index: p.index, offset: p.offset + 1)
              : p.index < doc.lines.length - 1
                  ? CodeLinePosition(index: p.index + 1, offset: 0)
                  : p;
          break;
        case AxisDirection.up:
          to = p.index > 0
              ? CodeLinePosition(
                  index: p.index - 1,
                  offset: min(p.offset, doc.lines[p.index - 1].length))
              : CodeLinePosition(index: 0, offset: 0);
          break;
        case AxisDirection.down:
          to = p.index < doc.lines.length - 1
              ? CodeLinePosition(
                  index: p.index + 1,
                  offset: min(p.offset, doc.lines[p.index + 1].length))
              : CodeLinePosition(
                  index: p.index, offset: doc.lines[p.index].length);
          break;
      }
      return _to(s, to, extend);
    });
  }

  /// Home / End (Home goes to the first non-blank character first, then to the line start).
  void moveLineEdge({required bool end, bool extend = false}) {
    _moveEach((doc, s) {
      final CodeLinePosition p = s.extent;
      final String line = doc.lines[p.index];
      int offset;
      if (end) {
        offset = line.length;
      } else {
        final int indent = line.length - line.trimLeft().length;
        offset = p.offset == indent ? 0 : indent;
      }
      return _to(s, CodeLinePosition(index: p.index, offset: offset), extend);
    });
  }

  /// Ctrl+Left / Ctrl+Right.
  void moveWord({required bool forward, bool extend = false}) {
    _moveEach((doc, s) {
      final int a = doc.abs(s.extent);
      return _to(
          s, doc.pos(forward ? doc.wordEnd(a) : doc.wordStart(a)), extend);
    });
  }

  CodeLineSelection _to(CodeLineSelection s, CodeLinePosition to, bool extend) {
    if (extend) {
      return CodeLineSelection(
          baseIndex: s.baseIndex,
          baseOffset: s.baseOffset,
          extentIndex: to.index,
          extentOffset: to.offset);
    }
    return CodeLineSelection.fromPosition(position: to);
  }

  void _moveEach(
      CodeLineSelection Function(_CodeDoc doc, CodeLineSelection selection)
          move) {
    final _CodeDoc doc = _doc();
    final List<CodeLineSelection> all =
        selections.map((s) => move(doc, s)).toList();
    _setSelections(doc, all.first, all.skip(1).toList());
  }

  // ---------------------------------------------------------------------------------------------------------
  // Edits

  /// Types [text] at every caret, replacing every selection.
  void insertText(String text, {bool typing = true}) {
    _editEach((doc, start, end, s) => _CodeEdit(start, end, text),
        typing: typing);
  }

  /// Keyboard input relative to each caret: deletes [before] characters before it and [after] characters after
  /// it (plus the selection), then inserts [text]. [composingLength] marks the last characters of the primary
  /// insertion as the keyboard's composing text.
  void replaceAround(int before, int after, String text,
      {int composingLength = 0}) {
    _editEach(
        (doc, start, end, s) => _CodeEdit(
            max(0, start - before), min(doc.text.length, end + after), text),
        typing: true,
        composingLength: composingLength);
  }

  /// Backspace.
  void deleteBackward() {
    _editEach((doc, start, end, s) => start != end
        ? _CodeEdit(start, end, '')
        : _CodeEdit(max(0, start - 1), start, ''));
  }

  /// Delete.
  void deleteForward() {
    _editEach((doc, start, end, s) => start != end
        ? _CodeEdit(start, end, '')
        : _CodeEdit(start, min(doc.text.length, start + 1), ''));
  }

  /// Ctrl+Backspace / Ctrl+Delete.
  void deleteWord({required bool forward}) {
    _editEach((doc, start, end, s) => start != end
        ? _CodeEdit(start, end, '')
        : forward
            ? _CodeEdit(start, doc.wordEnd(start), '')
            : _CodeEdit(doc.wordStart(start), start, ''));
  }

  /// Enter: a new line at every caret, keeping the line's indentation.
  void newLine() {
    _editEach((doc, start, end, s) {
      final String line = doc.lines[s.start.index];
      final String indent =
          line.substring(0, line.length - line.trimLeft().length);
      return _CodeEdit(start, end,
          '\n${indent.substring(0, min(indent.length, s.start.offset))}');
    });
  }

  /// Tab: inserts an indent at every caret.
  void indent() {
    final int size = controller.options.indentSize;
    _editEach((doc, start, end, s) {
      final int column = s.start.offset;
      return _CodeEdit(start, end, ' ' * (size - column % size));
    });
  }

  /// Shift+Tab: removes one indent level from every caret's line.
  void outdent() {
    final int size = controller.options.indentSize;
    final _CodeDoc doc = _doc();
    final Set<int> lines = {
      for (final CodeLineSelection s in selections)
        for (int i = s.startIndex; i <= s.endIndex; i++) i
    };
    final List<_CodeEdit> edits = [];
    for (final int line in lines) {
      final String text = doc.lines[line];
      int remove = 0;
      while (remove < size && remove < text.length && text[remove] == ' ') {
        remove++;
      }
      if (remove > 0) {
        edits.add(_CodeEdit(doc.starts[line], doc.starts[line] + remove, ''));
      }
    }
    _commitEdits(doc, edits, keepSelections: true);
  }

  /// Replaces every selection's text with [transform] of it, keeping the selections (Ctrl+U, Ctrl+Shift+U).
  void transform(String Function(String text) transform) {
    _editEach((doc, start, end, s) {
      final String text = transform(doc.text.substring(start, end));
      return _CodeEdit(start, end, text, selectAll: true);
    });
  }

  /// The text that copying puts on the clipboard: the selected texts, one per line.
  String get selectedText {
    final _CodeDoc doc = _doc();
    final List<CodeLineSelection> ordered = selections
      ..sort((a, b) => doc.abs(a.start).compareTo(doc.abs(b.start)));
    return ordered.where((s) => !s.isCollapsed).map(doc.textOf).join('\n');
  }

  /// Pastes [text]. When it has one line per caret, each caret gets its own line.
  void paste(String text) {
    final List<String> parts = text.replaceAll('\r\n', '\n').split('\n');
    final _CodeDoc doc = _doc();
    final List<CodeLineSelection> all = selections;
    if (parts.length == all.length && all.length > 1) {
      final List<int> order = List<int>.generate(all.length, (i) => i)
        ..sort(
            (a, b) => doc.abs(all[a].start).compareTo(doc.abs(all[b].start)));
      final Map<int, String> byStart = {
        for (int i = 0; i < order.length; i++)
          doc.abs(all[order[i]].start): parts[i],
      };
      _editEach(
          (doc, start, end, s) => _CodeEdit(start, end, byStart[start] ?? text),
          doc: doc);
      return;
    }
    insertText(text, typing: false);
  }

  void _editEach(
    _CodeEdit Function(
            _CodeDoc doc, int start, int end, CodeLineSelection selection)
        edit, {
    bool typing = false,
    int composingLength = 0,
    _CodeDoc? doc,
  }) {
    doc ??= _doc();
    final List<_CodeEdit> edits = [];
    for (final CodeLineSelection s in selections) {
      edits.add(edit(doc, doc.abs(s.start), doc.abs(s.end), s));
    }
    _commitEdits(doc, edits, typing: typing, composingLength: composingLength);
  }

  /// Applies [edits] (the first belongs to the primary caret). Each caret ends after its edit's text, or
  /// selects it ([_CodeEdit.selectAll]); with [keepSelections] the selections move with the text instead.
  void _commitEdits(
    _CodeDoc doc,
    List<_CodeEdit> edits, {
    bool typing = false,
    int composingLength = 0,
    bool keepSelections = false,
  }) {
    final List<CodeLineSelection> before = selections;
    final List<int> order = List<int>.generate(edits.length, (i) => i)
      ..sort((a, b) => edits[a].from.compareTo(edits[b].from));
    final StringBuffer sb = StringBuffer();
    int last = 0;
    int shift = 0;
    final Map<int, List<int>> results = {};
    final List<List<int>> applied = [];
    for (final int i in order) {
      final _CodeEdit e = edits[i];
      if (e.from < last) {
        // Overlaps the previous edit: this caret merges into it.
        continue;
      }
      sb.write(doc.text.substring(last, e.from));
      sb.write(e.text);
      final int newFrom = e.from + shift;
      results[i] = e.selectAll
          ? [newFrom, newFrom + e.text.length]
          : [newFrom + e.text.length, newFrom + e.text.length];
      applied.add([e.from, e.to - e.from, e.text.length]);
      shift += e.text.length - (e.to - e.from);
      last = e.to;
    }
    sb.write(doc.text.substring(last));
    final _CodeDoc after = _CodeDoc(sb.toString());

    int map(int a) {
      // Where an old offset ends up after the edits.
      int delta = 0;
      for (final List<int> edit in applied) {
        final int from = edit[0];
        final int removed = edit[1];
        final int inserted = edit[2];
        if (a >= from + removed && (a > from || removed > 0)) {
          delta += inserted - removed;
        } else if (a > from) {
          delta += inserted - (a - from);
        }
      }
      return a + delta;
    }

    final List<CodeLineSelection> selectionsAfter = [];
    for (int i = 0; i < edits.length; i++) {
      if (keepSelections) {
        final CodeLineSelection s = before[i];
        selectionsAfter.add(
            after.selectionFrom(map(doc.abs(s.base)), map(doc.abs(s.extent))));
      } else {
        final List<int>? r = results[i];
        if (r != null) {
          selectionsAfter.add(after.selection(r[0], r[1]));
        }
      }
    }
    if (selectionsAfter.isEmpty) {
      return;
    }
    final CodeLineSelection primary = selectionsAfter.first;
    TextRange composing = TextRange.empty;
    if (composingLength > 0 &&
        primary.isCollapsed &&
        primary.extentOffset >= composingLength) {
      composing = TextRange(
          start: primary.extentOffset - composingLength,
          end: primary.extentOffset);
    }
    final CodeLineEditingValue value = CodeLineEditingValue(
      codeLines: CodeLines.of(after.lines.map((line) => CodeLine(line))),
      selection: primary,
      composing: composing,
    );
    final bool newRecord = !(typing && _typing);
    _seen = value;
    if (newRecord) {
      controller.runRevocableOp(() => controller.value = value);
    } else {
      controller.value = value;
    }
    _typing = typing;
    _box = null;
    _extra = _dedupe(after, primary, selectionsAfter.skip(1));
    notifyListeners();
    controller.makeCursorVisible();
  }

  void _setSelections(_CodeDoc doc, CodeLineSelection primary,
      Iterable<CodeLineSelection> others,
      {_CodeBox? box}) {
    final CodeLineEditingValue value = controller.value
        .copyWith(selection: primary, composing: TextRange.empty);
    _seen = value;
    controller.value = value;
    _typing = false;
    _box = box;
    _extra = _dedupe(doc, primary, others);
    notifyListeners();
    controller.makeCursorVisible();
  }

  List<CodeLineSelection> _dedupe(_CodeDoc doc, CodeLineSelection primary,
      Iterable<CodeLineSelection> others) {
    final List<CodeLineSelection> result = [];
    bool overlaps(CodeLineSelection a, CodeLineSelection b) {
      final int as = doc.abs(a.start),
          ae = doc.abs(a.end),
          bs = doc.abs(b.start),
          be = doc.abs(b.end);
      return as == bs || (as < be && bs < ae);
    }

    for (final CodeLineSelection s in others) {
      if (overlaps(s, primary) || result.any((r) => overlaps(r, s))) {
        continue;
      }
      result.add(s);
    }
    return List.unmodifiable(result);
  }

  /// The document as plain lines. Folded code is unfolded first (carets work on the full text).
  _CodeDoc _doc() {
    final CodeLines codeLines = controller.codeLines;
    if (codeLines.length == codeLines.lineCount) {
      return _CodeDoc.fromLines(
          [for (int i = 0; i < codeLines.length; i++) codeLines[i].text]);
    }
    // Map the selections to the unfolded line numbers.
    final CodeLineSelection s = controller.selection;
    final CodeLineSelection primary = s.copyWith(
      baseIndex: controller.index2lineIndex(s.baseIndex),
      extentIndex: controller.index2lineIndex(s.extentIndex),
    );
    final _CodeDoc doc =
        _CodeDoc(controller.codeLines.asString(TextLineBreak.lf));
    final CodeLineEditingValue value = CodeLineEditingValue(
      codeLines: CodeLines.of(doc.lines.map((line) => CodeLine(line))),
      selection: primary,
    );
    _seen = value;
    controller.value = value;
    _extra = const [];
    return _CodeDoc.fromLines(doc.lines);
  }

  // ---------------------------------------------------------------------------------------------------------
  // Keyboard input (from _CodeInputController)

  /// Applies a keyboard text change of the primary caret's line to every caret. Returns false when the change
  /// is not a text edit around the caret (then the editor handles it as usual).
  bool _applyInput(TextEditingValue old, TextEditingValue now) {
    final String o = old.text;
    final String n = now.text;
    if (o == n || !old.selection.isValid) {
      return false;
    }
    final int s = old.selection.start;
    final int e = old.selection.end;
    int p = 0;
    final int maxP = min(s, n.length);
    while (p < maxP && o.codeUnitAt(p) == n.codeUnitAt(p)) {
      p++;
    }
    int q = 0;
    final int maxQ = min(o.length - e, n.length - p);
    while (q < maxQ &&
        o.codeUnitAt(o.length - 1 - q) == n.codeUnitAt(n.length - 1 - q)) {
      q++;
    }
    final int before = s - p;
    final int after = (o.length - e) - q;
    final String text = n.substring(p, n.length - q).replaceAll(_kPrefix, '');
    if (text == '\n' && before == 0 && after == 0) {
      newLine();
      return true;
    }
    int composingLength = 0;
    if (now.composing.isValid &&
        !now.composing.isCollapsed &&
        now.composing.end == now.selection.extentOffset) {
      composingLength =
          min(text.length, now.composing.end - now.composing.start);
    }
    replaceAround(before, after, text, composingLength: composingLength);
    return true;
  }

  // ---------------------------------------------------------------------------------------------------------
  // Keys

  /// Handles a key for multi-caret editing: Shift+Alt+arrows (box selection) always, the editing keys only
  /// while several carets are active. Returns whether the key was used.
  bool handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return false;
    }
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    final bool shift = keyboard.isShiftPressed;
    final bool alt = keyboard.isAltPressed;
    final bool control = keyboard.isControlPressed || keyboard.isMetaPressed;
    final LogicalKeyboardKey key = event.logicalKey;
    final AxisDirection? arrow = key == LogicalKeyboardKey.arrowUp
        ? AxisDirection.up
        : key == LogicalKeyboardKey.arrowDown
            ? AxisDirection.down
            : key == LogicalKeyboardKey.arrowLeft
                ? AxisDirection.left
                : key == LogicalKeyboardKey.arrowRight
                    ? AxisDirection.right
                    : null;
    if (arrow != null && shift && alt && !control) {
      boxExtend(arrow);
      return true;
    }
    if (shift && alt && !control) {
      final PhysicalKeyboardKey physical = event.physicalKey;
      if (key == LogicalKeyboardKey.period ||
          key == LogicalKeyboardKey.greater ||
          physical == PhysicalKeyboardKey.period) {
        selectNextMatch();
        return true;
      }
      if (key == LogicalKeyboardKey.semicolon ||
          key == LogicalKeyboardKey.colon ||
          physical == PhysicalKeyboardKey.semicolon) {
        selectAllMatches();
        return true;
      }
      if (key == LogicalKeyboardKey.comma ||
          key == LogicalKeyboardKey.less ||
          physical == PhysicalKeyboardKey.comma) {
        removeLastCaret();
        return true;
      }
    }
    if (!isActive) {
      return false;
    }
    if (key == LogicalKeyboardKey.escape) {
      return clear();
    }
    if (alt) {
      return false;
    }
    if (arrow != null) {
      if (control &&
          (arrow == AxisDirection.left || arrow == AxisDirection.right)) {
        moveWord(forward: arrow == AxisDirection.right, extend: shift);
        return true;
      }
      if (control) {
        return false;
      }
      move(arrow, extend: shift);
      return true;
    }
    if (key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end) {
      if (control) {
        return false;
      }
      moveLineEdge(end: key == LogicalKeyboardKey.end, extend: shift);
      return true;
    }
    if (key == LogicalKeyboardKey.backspace) {
      control ? deleteWord(forward: false) : deleteBackward();
      return true;
    }
    if (key == LogicalKeyboardKey.delete) {
      control ? deleteWord(forward: true) : deleteForward();
      return true;
    }
    if ((key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        !control) {
      newLine();
      return true;
    }
    if (key == LogicalKeyboardKey.tab && !control) {
      shift ? outdent() : indent();
      return true;
    }
    if (control && !shift) {
      if (key == LogicalKeyboardKey.keyC) {
        Clipboard.setData(ClipboardData(text: selectedText));
        return true;
      }
      if (key == LogicalKeyboardKey.keyX) {
        Clipboard.setData(ClipboardData(text: selectedText));
        _editEach((doc, start, end, s) => _CodeEdit(start, end, ''));
        return true;
      }
      if (key == LogicalKeyboardKey.keyV) {
        Clipboard.getData(Clipboard.kTextPlain).then((data) {
          final String? text = data?.text;
          if (text != null && text.isNotEmpty && isActive) {
            paste(text);
          }
        });
        return true;
      }
      if (key == LogicalKeyboardKey.keyA) {
        clear();
        controller.selectAll();
        return true;
      }
    }
    return false;
  }

  // ---------------------------------------------------------------------------------------------------------
  // Mouse (from the selection gesture detector)

  void _bindRender(_CodeFieldRender? Function() render) {
    _render = render;
  }

  /// The line and column under a global position, the column not limited to the line's length.
  CodeLinePosition? columnAt(Offset globalPosition) =>
      _render?.call()?.columnPositionAt(globalPosition);
}

class _CodeBox {
  _CodeBox(
      this.anchorLine, this.anchorColumn, this.activeLine, this.activeColumn);

  factory _CodeBox.fromSelection(CodeLineSelection s) =>
      _CodeBox(s.baseIndex, s.baseOffset, s.extentIndex, s.extentOffset);

  int anchorLine;
  int anchorColumn;
  int activeLine;
  int activeColumn;
}

class _CodeEdit {
  const _CodeEdit(this.from, this.to, this.text, {this.selectAll = false});

  final int from;
  final int to;
  final String text;
  final bool selectAll;
}

/// The document as one string with '\n' line breaks.
class _CodeDoc {
  _CodeDoc(this.text) : lines = text.split('\n') {
    _index();
  }

  _CodeDoc.fromLines(this.lines) : text = lines.join('\n') {
    _index();
  }

  final String text;
  final List<String> lines;
  late final List<int> starts;

  void _index() {
    starts = List<int>.filled(lines.length, 0);
    int at = 0;
    for (int i = 0; i < lines.length; i++) {
      starts[i] = at;
      at += lines[i].length + 1;
    }
  }

  CodeLinePosition clamp(CodeLinePosition p) {
    final int index = p.index.clamp(0, lines.length - 1);
    return CodeLinePosition(
        index: index, offset: p.offset.clamp(0, lines[index].length));
  }

  int abs(CodeLinePosition p) {
    final CodeLinePosition c = clamp(p);
    return starts[c.index] + c.offset;
  }

  CodeLinePosition pos(int a) {
    a = a.clamp(0, text.length);
    int lo = 0;
    int hi = lines.length - 1;
    while (lo < hi) {
      final int mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= a) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return CodeLinePosition(index: lo, offset: a - starts[lo]);
  }

  CodeLineSelection selection(int from, int to) => selectionFrom(from, to);

  CodeLineSelection selectionFrom(int base, int extent) {
    final CodeLinePosition b = pos(base);
    final CodeLinePosition e = pos(extent);
    return CodeLineSelection(
        baseIndex: b.index,
        baseOffset: b.offset,
        extentIndex: e.index,
        extentOffset: e.offset);
  }

  String textOf(CodeLineSelection s) =>
      text.substring(abs(s.start), abs(s.end));

  static bool isWordChar(int c) =>
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 95 ||
      c > 127;

  static bool _isSpace(int c) => c == 32 || c == 9;

  /// The word around (or just before) a position, selected.
  CodeLineSelection? wordAt(CodeLinePosition p) {
    final String line = lines[clamp(p).index];
    int start = clamp(p).offset;
    int end = start;
    while (start > 0 && isWordChar(line.codeUnitAt(start - 1))) {
      start--;
    }
    while (end < line.length && isWordChar(line.codeUnitAt(end))) {
      end++;
    }
    if (start == end) {
      return null;
    }
    return CodeLineSelection(
        baseIndex: p.index,
        baseOffset: start,
        extentIndex: p.index,
        extentOffset: end);
  }

  /// Ctrl+Left: the start of the word before [a] (skipping spaces; a line start is a stop of its own).
  int wordStart(int a) {
    if (a == 0) {
      return 0;
    }
    if (text.codeUnitAt(a - 1) == 10) {
      return a - 1;
    }
    while (a > 0 && _isSpace(text.codeUnitAt(a - 1))) {
      a--;
    }
    if (a == 0 || text.codeUnitAt(a - 1) == 10) {
      return a;
    }
    final bool word = isWordChar(text.codeUnitAt(a - 1));
    while (a > 0) {
      final int c = text.codeUnitAt(a - 1);
      if (c == 10 || _isSpace(c) || isWordChar(c) != word) {
        break;
      }
      a--;
    }
    return a;
  }

  /// Ctrl+Right: the start of the next word after [a] (Visual Studio skips the spaces after a word).
  int wordEnd(int a) {
    if (a >= text.length) {
      return text.length;
    }
    if (text.codeUnitAt(a) == 10) {
      return a + 1;
    }
    final bool word = isWordChar(text.codeUnitAt(a));
    if (!_isSpace(text.codeUnitAt(a))) {
      while (a < text.length) {
        final int c = text.codeUnitAt(a);
        if (c == 10 || _isSpace(c) || isWordChar(c) != word) {
          break;
        }
        a++;
      }
    }
    while (a < text.length && _isSpace(text.codeUnitAt(a))) {
      a++;
    }
    return a;
  }
}
