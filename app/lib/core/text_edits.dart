/// Plain-text editing commands behind the Visual Studio shortcuts (duplicate, delete line, comment, matching
/// brace, change case, expand selection, ...). They work on lines and a selection, so they are easy to test;
/// `EditorCommands` applies them to the editor.
library;

import 'dart:math' as math;

/// A position in the text: line and column (both from 0).
class TextPos implements Comparable<TextPos> {
  const TextPos(this.line, this.column);

  final int line;
  final int column;

  @override
  int compareTo(TextPos other) => line != other.line ? line - other.line : column - other.column;

  @override
  bool operator ==(Object other) => other is TextPos && other.line == line && other.column == column;

  @override
  int get hashCode => Object.hash(line, column);

  @override
  String toString() => '$line:$column';
}

/// A selection: [base] stays put, [extent] is where the caret is.
class TextSel {
  const TextSel(this.base, this.extent);

  const TextSel.collapsed(TextPos at) : base = at, extent = at;

  final TextPos base;
  final TextPos extent;

  TextPos get start => base.compareTo(extent) <= 0 ? base : extent;
  TextPos get end => base.compareTo(extent) <= 0 ? extent : base;
  bool get isCollapsed => base == extent;

  @override
  bool operator ==(Object other) => other is TextSel && other.base == base && other.extent == extent;

  @override
  int get hashCode => Object.hash(base, extent);

  @override
  String toString() => '[$base → $extent]';
}

/// The text (as lines) and the selection.
class TextState {
  const TextState(this.lines, this.selection);

  factory TextState.of(String text, TextSel selection) => TextState(text.split('\n'), selection);

  final List<String> lines;
  final TextSel selection;

  String get text => lines.join('\n');

  int offsetOf(TextPos p) {
    var at = 0;
    for (var i = 0; i < p.line && i < lines.length; i++) {
      at += lines[i].length + 1;
    }
    return at + p.column;
  }

  TextPos posOf(int offset) {
    var line = 0;
    while (line < lines.length - 1 && offset > lines[line].length) {
      offset -= lines[line].length + 1;
      line++;
    }
    return TextPos(line, math.min(offset, lines[line].length));
  }

  String textOf(TextSel s) => text.substring(offsetOf(s.start), offsetOf(s.end));

  /// The lines the selection touches (a selection ending at column 0 does not take that last line).
  (int, int) get selectedLines {
    final s = selection.start;
    final e = selection.end;
    final last = e.line > s.line && e.column == 0 ? e.line - 1 : e.line;
    return (s.line, last);
  }

  TextState copyWith({List<String>? lines, TextSel? selection}) =>
      TextState(lines ?? this.lines, selection ?? this.selection);
}

String _indentOf(String line) => line.substring(0, line.length - line.trimLeft().length);

/// Ctrl+D (Edit.Duplicate): duplicates the selection, or the caret's line when nothing is selected.
TextState duplicate(TextState s) {
  if (s.selection.isCollapsed) {
    final line = s.selection.extent.line;
    final lines = [...s.lines]..insert(line + 1, s.lines[line]);
    return TextState(lines, TextSel.collapsed(TextPos(line + 1, s.selection.extent.column)));
  }
  final text = s.text;
  final start = s.offsetOf(s.selection.start);
  final end = s.offsetOf(s.selection.end);
  final copy = text.substring(start, end);
  final next = TextState.of(text.substring(0, end) + copy + text.substring(end), s.selection);
  return next.copyWith(selection: TextSel(next.posOf(end), next.posOf(end + copy.length)));
}

/// Ctrl+Shift+L (Edit.LineDelete), and Ctrl+L (Edit.LineCut) with the returned text put on the clipboard.
(TextState, String) deleteLines(TextState s) {
  final (first, last) = s.selectedLines;
  final removed = '${s.lines.sublist(first, last + 1).join('\n')}\n';
  final lines = [...s.lines]..removeRange(first, last + 1);
  if (lines.isEmpty) lines.add('');
  final line = math.min(first, lines.length - 1);
  final column = math.min(s.selection.extent.column, lines[line].length);
  return (TextState(lines, TextSel.collapsed(TextPos(line, column))), removed);
}

/// Ctrl+Shift+Enter (Edit.LineOpenBelow) and Ctrl+Enter (Edit.LineOpenAbove): a new line with the same indentation.
TextState openLine(TextState s, {required bool below}) {
  final line = s.selection.extent.line;
  final indent = _indentOf(s.lines[line]);
  final at = below ? line + 1 : line;
  final lines = [...s.lines]..insert(at, indent);
  return TextState(lines, TextSel.collapsed(TextPos(at, indent.length)));
}

/// Ctrl+K, Ctrl+C / Ctrl+K, Ctrl+U / Ctrl+K, Ctrl+/: comments, uncomments or toggles the selected lines.
/// [comment] null toggles (uncomments when every non-blank line is commented).
TextState commentLines(TextState s, String prefix, {bool? comment}) {
  final (first, last) = s.selectedLines;
  final body = [for (var i = first; i <= last; i++) i].where((i) => s.lines[i].trim().isNotEmpty).toList();
  if (body.isEmpty) return s;
  comment ??= !body.every((i) => s.lines[i].trimLeft().startsWith(prefix));
  final lines = [...s.lines];
  final shifts = <int, (int, int)>{}; // line -> (column of the change, characters added)
  if (comment) {
    final column = body.map((i) => _indentOf(s.lines[i]).length).reduce(math.min);
    for (final i in body) {
      lines[i] = '${lines[i].substring(0, column)}$prefix${lines[i].substring(column)}';
      shifts[i] = (column, prefix.length);
    }
  } else {
    for (final i in body) {
      final line = lines[i];
      final column = _indentOf(line).length;
      if (!line.startsWith(prefix, column)) continue;
      lines[i] = line.substring(0, column) + line.substring(column + prefix.length);
      shifts[i] = (column, -prefix.length);
    }
  }
  TextPos move(TextPos p) {
    final shift = shifts[p.line];
    if (shift == null || p.column < shift.$1) return p;
    return TextPos(p.line, math.max(shift.$1, p.column + shift.$2));
  }

  return TextState(lines, TextSel(move(s.selection.base), move(s.selection.extent)));
}

const _open = '([{';
const _close = ')]}';

/// Ctrl+] (Edit.GotoBrace) and Ctrl+Shift+] (Edit.GotoBraceExtend): the brace matching the one next to the caret.
/// Returns null when the caret is not next to a brace or it has no match.
TextState? gotoBrace(TextState s, {bool extend = false}) {
  final text = s.text;
  final caret = s.offsetOf(s.selection.extent);
  int? from;
  for (final at in [caret, caret - 1]) {
    if (at >= 0 && at < text.length && (_open.contains(text[at]) || _close.contains(text[at]))) {
      from = at;
      break;
    }
  }
  if (from == null) return null;
  final to = matchBrace(text, from);
  if (to == null) return null;
  // Visual Studio puts the caret before an opening brace and after a closing one.
  final target = _close.contains(text[to]) ? to + 1 : to;
  final pos = s.posOf(target);
  if (extend) {
    final anchor = s.posOf(target > from ? math.min(from, caret) : math.max(from + 1, caret));
    return s.copyWith(selection: TextSel(anchor, pos));
  }
  return s.copyWith(selection: TextSel.collapsed(pos));
}

/// The offset of the brace matching the one at [at], skipping strings, character literals and comments.
int? matchBrace(String text, int at) {
  final tokens = _braceTokens(text);
  final index = tokens.indexWhere((t) => t.$1 == at);
  if (index < 0) return null;
  final c = text[at];
  final forward = _open.contains(c);
  final pair = forward ? _close[_open.indexOf(c)] : _open[_close.indexOf(c)];
  var depth = 0;
  for (var i = index; forward ? i < tokens.length : i >= 0; i += forward ? 1 : -1) {
    final ch = tokens[i].$2;
    if (ch == c) depth++;
    if (ch == pair) {
      depth--;
      if (depth == 0) return tokens[i].$1;
    }
  }
  return null;
}

/// The braces of [text] outside strings and comments ("//", "'" for VB is not handled: it rarely holds braces).
List<(int, String)> _braceTokens(String text) {
  final result = <(int, String)>[];
  var i = 0;
  while (i < text.length) {
    final c = text[i];
    if (c == '/' && i + 1 < text.length && text[i + 1] == '/') {
      while (i < text.length && text[i] != '\n') {
        i++;
      }
      continue;
    }
    if (c == '/' && i + 1 < text.length && text[i + 1] == '*') {
      final end = text.indexOf('*/', i + 2);
      i = end < 0 ? text.length : end + 2;
      continue;
    }
    if (c == '"' || c == "'") {
      i++;
      while (i < text.length && text[i] != c && text[i] != '\n') {
        if (text[i] == '\\') i++;
        i++;
      }
      i++;
      continue;
    }
    if (_open.contains(c) || _close.contains(c)) result.add((i, c));
    i++;
  }
  return result;
}

/// Ctrl+U / Ctrl+Shift+U (Edit.MakeLowercase / MakeUppercase): the selection, or the character at the caret.
TextState changeCase(TextState s, {required bool upper}) {
  String apply(String t) => upper ? t.toUpperCase() : t.toLowerCase();
  if (s.selection.isCollapsed) {
    final p = s.selection.extent;
    final line = s.lines[p.line];
    if (p.column >= line.length) return s;
    final lines = [...s.lines];
    lines[p.line] = line.substring(0, p.column) + apply(line[p.column]) + line.substring(p.column + 1);
    return TextState(lines, TextSel.collapsed(TextPos(p.line, p.column + 1)));
  }
  final start = s.offsetOf(s.selection.start);
  final end = s.offsetOf(s.selection.end);
  final text = s.text;
  return TextState.of(text.substring(0, start) + apply(text.substring(start, end)) + text.substring(end), s.selection);
}

bool _isWord(String c) => RegExp(r'[A-Za-z0-9_\u0080-￿]').hasMatch(c);

/// The word at (or just before) [p], or null.
TextSel? wordAt(TextState s, TextPos p) {
  final line = s.lines[p.line];
  var start = math.min(p.column, line.length);
  var end = start;
  while (start > 0 && _isWord(line[start - 1])) {
    start--;
  }
  while (end < line.length && _isWord(line[end])) {
    end++;
  }
  if (start == end) return null;
  return TextSel(TextPos(p.line, start), TextPos(p.line, end));
}

/// Ctrl+W (Edit.SelectCurrentWord).
TextState selectWord(TextState s) {
  final word = wordAt(s, s.selection.extent);
  return word == null ? s : s.copyWith(selection: word);
}

/// Shift+Alt+= (Edit.ExpandSelection): the next larger syntactic range around the selection: the word, the
/// string, the inside of the brackets, the brackets themselves, the whole lines, ... up to the whole text.
TextSel? expandSelection(TextState s) {
  final text = s.text;
  final start = s.offsetOf(s.selection.start);
  final end = s.offsetOf(s.selection.end);
  final candidates = <(int, int)>[];
  final word = wordAt(s, s.selection.start);
  if (word != null) candidates.add((s.offsetOf(word.start), s.offsetOf(word.end)));
  // Strings on the line.
  final lineStart = s.offsetOf(TextPos(s.selection.start.line, 0));
  final line = s.lines[s.selection.start.line];
  for (final m in RegExp(r'"(?:[^"\\]|\\.)*"').allMatches(line)) {
    candidates.add((lineStart + m.start + 1, lineStart + m.end - 1));
    candidates.add((lineStart + m.start, lineStart + m.end));
  }
  // Enclosing brackets.
  final tokens = _braceTokens(text);
  final stack = <int>[];
  for (final (at, c) in tokens) {
    if (_open.contains(c)) {
      stack.add(at);
    } else if (stack.isNotEmpty) {
      final open = stack.removeLast();
      if (open < start && at >= end) {
        candidates.add((open + 1, at));
        // Inside the brackets without the surrounding blank space and line breaks.
        var a = open + 1;
        var b = at;
        while (a < b && ' \t\r\n'.contains(text[a])) {
          a++;
        }
        while (b > a && ' \t\r\n'.contains(text[b - 1])) {
          b--;
        }
        candidates.add((a, b));
        candidates.add((open, at + 1));
      }
    }
  }
  // The lines (without and with indentation), then everything.
  final (first, last) = (s.selection.start.line, s.selection.end.line);
  final firstStart = s.offsetOf(TextPos(first, 0));
  final lastEnd = s.offsetOf(TextPos(last, s.lines[last].length));
  candidates.add((firstStart + _indentOf(s.lines[first]).length, lastEnd));
  candidates.add((firstStart, lastEnd));
  candidates.add((0, text.length));
  (int, int)? best;
  for (final c in candidates) {
    if (c.$1 <= start && c.$2 >= end && (c.$1 < start || c.$2 > end)) {
      if (best == null || c.$2 - c.$1 < best.$2 - best.$1) best = c;
    }
  }
  if (best == null) return null;
  return TextSel(s.posOf(best.$1), s.posOf(best.$2));
}

/// The code folding regions that Ctrl+M, Ctrl+O collapses: bodies of methods, properties and lambdas, not of
/// types, namespaces or statements. Takes the brace regions (start line, end line) of the editor.
List<(int, int)> definitionRegions(List<String> lines, List<(int, int)> regions) {
  const statements = {
    'if',
    'else',
    'for',
    'foreach',
    'while',
    'do',
    'switch',
    'try',
    'catch',
    'finally',
    'using',
    'lock',
    'fixed',
    'checked',
    'unchecked',
    'unsafe',
    'case',
    'default',
  };
  const types = {'class', 'struct', 'record', 'interface', 'enum', 'namespace'};
  final result = <(int, int)>[];
  for (final r in regions) {
    var header = lines[r.$1].trim();
    if (header == '{' && r.$1 > 0) header = lines[r.$1 - 1].trim();
    final words = RegExp(r'[A-Za-z_]+').allMatches(header).map((m) => m[0]!).toList();
    if (words.isEmpty || statements.contains(words.first) || words.any(types.contains)) continue;
    if (!header.contains('(') && !header.contains('=>') && !RegExp(r'\b(get|set|init)\b').hasMatch(header)) {
      // A property: "int X" followed by a "{ get; set; }" body.
      if (!RegExp(r'^[\w<>\[\],?. ]+\s+\w+\s*\{?$').hasMatch(header)) continue;
    }
    // Only the outermost: a region inside one already taken is hidden with it.
    if (result.any((o) => o.$1 < r.$1 && o.$2 >= r.$2)) continue;
    result.removeWhere((o) => r.$1 < o.$1 && r.$2 >= o.$2);
    result.add(r);
  }
  return result;
}
