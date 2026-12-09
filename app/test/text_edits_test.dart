// Visual Studio line, comment, brace, case and selection commands (pure text functions).
import 'package:dotpad/core/text_edits.dart';
import 'package:flutter_test/flutter_test.dart';

TextState _at(String text, int line, int column, [int? toLine, int? toColumn]) =>
    TextState.of(text, TextSel(TextPos(line, column), TextPos(toLine ?? line, toColumn ?? column)));

void main() {
  test('Ctrl+D duplicates the line, or the selection after itself', () {
    final line = duplicate(_at('a\n  bc\nd', 1, 3));
    expect(line.text, 'a\n  bc\n  bc\nd');
    expect(line.selection.extent, const TextPos(2, 3));

    final sel = duplicate(_at('hello world', 0, 0, 0, 5));
    expect(sel.text, 'hellohello world');
    expect(sel.selection.start, const TextPos(0, 5));
    expect(sel.selection.end, const TextPos(0, 10));
  });

  test('Ctrl+Shift+L deletes the selected lines and Ctrl+L returns them for the clipboard', () {
    final (s, removed) = deleteLines(_at('one\ntwo\nthree\nfour', 1, 1, 2, 2));
    expect(s.text, 'one\nfour');
    expect(removed, 'two\nthree\n');
    expect(s.selection.extent, const TextPos(1, 2));
    // A selection ending at column 0 does not take that line.
    expect(deleteLines(_at('a\nb\nc', 0, 0, 1, 0)).$1.text, 'b\nc');
    expect(deleteLines(_at('only', 0, 2)).$1.text, '');
  });

  test('Ctrl+Shift+Enter opens an indented line below, Ctrl+Alt+Enter above', () {
    final below = openLine(_at('    x = 1;\ny', 0, 2), below: true);
    expect(below.text, '    x = 1;\n    \ny');
    expect(below.selection.extent, const TextPos(1, 4));
    final above = openLine(_at('a\n  b', 1, 3), below: false);
    expect(above.text, 'a\n  \n  b');
    expect(above.selection.extent, const TextPos(1, 2));
  });

  test('Ctrl+K, Ctrl+C comments at the common indentation; Ctrl+K, Ctrl+U and Ctrl+/ undo it', () {
    const code = 'void F()\n{\n    a();\n\n        b();\n}';
    final commented = commentLines(_at(code, 2, 4, 4, 9), '//', comment: true);
    expect(commented.text, 'void F()\n{\n    //a();\n\n    //    b();\n}');
    expect(commented.selection.base, const TextPos(2, 6));
    final back = commentLines(commented, '//', comment: false);
    expect(back.text, code);
    // Toggle: all commented -> uncomment; otherwise comment.
    expect(commentLines(commented, '//').text, code);
    expect(commentLines(_at("x = 1", 0, 0), "'").text, "'x = 1");
  });

  test('Ctrl+] jumps between matching braces, skipping strings and comments', () {
    const code = 'f(a, "(", g(b)) // )';
    final s = gotoBrace(_at(code, 0, 1))!;
    expect(s.selection.extent, const TextPos(0, 15)); // after the closing one
    final back = gotoBrace(s)!;
    expect(back.selection.extent, const TextPos(0, 1)); // before the opening one
    final ext = gotoBrace(_at(code, 0, 1), extend: true)!;
    expect(ext.selection.start, const TextPos(0, 1));
    expect(ext.selection.end, const TextPos(0, 15));
    expect(gotoBrace(_at('abc', 0, 1)), isNull);
    expect(matchBrace('{ "}" }', 0), 6);
  });

  test('Ctrl+U / Ctrl+Shift+U change the case of the selection or the next character', () {
    expect(changeCase(_at('Hello World', 0, 0, 0, 5), upper: true).text, 'HELLO World');
    final one = changeCase(_at('abc', 0, 1), upper: true);
    expect(one.text, 'aBc');
    expect(one.selection.extent, const TextPos(0, 2));
    expect(changeCase(_at('ABC', 0, 0, 0, 3), upper: false).text, 'abc');
  });

  test('Ctrl+W selects the word; Shift+Alt+= grows the selection step by step', () {
    const code = 'Console.WriteLine("hi there");';
    final word = selectWord(_at(code, 0, 10));
    expect(word.selection.start, const TextPos(0, 8));
    expect(word.selection.end, const TextPos(0, 17));

    var s = _at(code, 0, 20);
    final steps = <String>[];
    for (var i = 0; i < 5; i++) {
      final next = expandSelection(s);
      if (next == null) break;
      s = s.copyWith(selection: next);
      steps.add(s.textOf(next));
    }
    expect(steps, ['hi', 'hi there', '"hi there"', '("hi there")', code]);
  });

  test('Ctrl+M, Ctrl+O folds method bodies, not types or statements', () {
    final lines = [
      'class A', // 0
      '{', // 1
      '    int X { get; set; }', // 2
      '    void F()', // 3
      '    {', // 4
      '        if (x)', // 5
      '        {', // 6
      '        }', // 7
      '    }', // 8
      '}', // 9
    ];
    final regions = definitionRegions(lines, [(1, 9), (2, 2), (4, 8), (6, 7)]);
    expect(regions, contains((4, 8)));
    expect(regions, isNot(contains((1, 9))));
    expect(regions, isNot(contains((6, 7))));
  });
}
