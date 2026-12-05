import 'package:dotpad/core/breakpoints.dart';
import 'package:dotpad/core/language.dart';
import 'package:dotpad/core/project.dart';
import 'package:dotpad/core/protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const text = 'a\nb\nc\nd\ne';

  group('shiftBreakpoints', () {
    test('a line inserted above moves the breakpoint down', () {
      expect(shiftBreakpoints({3}, text, 'a\nb\nc\nnew\nd\ne'), {4});
      expect(shiftBreakpoints({3}, text, 'new\na\nb\nc\nd\ne'), {4});
    });

    test('a line inserted below leaves it in place', () {
      expect(shiftBreakpoints({3}, text, 'a\nb\nc\nd\nnew\ne'), {3});
      expect(shiftBreakpoints({1}, text, 'a\nb\nc\nd\ne\nnew'), {1});
    });

    test('Enter at the end of the breakpoint line keeps it on that line', () {
      expect(shiftBreakpoints({2}, text, 'a\nb\nc\n\nd\ne'), {2});
    });

    test('deleting the line removes its breakpoint and moves the ones below up', () {
      expect(shiftBreakpoints({2, 4}, text, 'a\nb\nd\ne'), {3});
    });

    test('deleting lines above moves it up', () {
      expect(shiftBreakpoints({4}, text, 'c\nd\ne'), {2});
    });

    test('edits within a line change nothing', () {
      final bps = {1, 3};
      expect(shiftBreakpoints(bps, text, 'a\nbb\nc\nd\ne'), same(bps));
    });
  });

  test('breakpoints are kept in the project metadata', () {
    final p = Project(name: 'X', language: Language.csharp, code: '')..breakpoints = {7, 2};
    expect(p.metaToJson()['breakpoints'], [2, 7]);
    final q = Project(name: 'X', language: Language.csharp, code: '')..applyMeta(p.metaToJson());
    expect(q.breakpoints, {2, 7});
    expect(Project(name: 'Y', language: Language.vb, code: '').metaToJson().containsKey('breakpoints'), isFalse);
  });

  test('a stopped event is parsed', () {
    final stop = DebugStop.fromJson({
      'type': 'stopped',
      'reason': 'breakpoint',
      'line': 3,
      'column': 4,
      'endLine': 3,
      'endColumn': 20,
      'locals': [
        {
          'n': 'list',
          't': 'List<int>',
          'v': '[1, 2] (Count = 2)',
          'c': [
            {'n': '[0]', 't': 'int', 'v': '1'},
            {'n': '[1]', 't': 'int', 'v': '2'},
          ],
        },
      ],
      'stack': [
        {'name': 'Square', 'line': 3},
        {'name': '<최상위 문>', 'line': 10},
      ],
    });
    expect(stop.reason, 'breakpoint');
    expect((stop.line, stop.column, stop.endLine, stop.endColumn), (3, 4, 3, 20));
    expect(stop.locals.single.name, 'list');
    expect(stop.locals.single.children.map((c) => c.value), ['1', '2']);
    expect(stop.stack.map((f) => f.line), [3, 10]);
    expect(DebugStop.fromStop(stop, reason: 'entry').reason, 'entry');
  });
}
