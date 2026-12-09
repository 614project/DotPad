// Visual Studio key bindings: chords (Ctrl+K, Ctrl+C; Ctrl+R, Ctrl+R), line commands as one undo step, and the
// editor's VS-style caret keys.
import 'package:dotpad/core/protocol.dart';
import 'package:dotpad/services/editor_commands.dart';
import 'package:dotpad/services/editor_keymap.dart';
import 'package:dotpad/services/language_commands.dart';
import 'package:dotpad/ui/editor_pane.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

final _desktop = TargetPlatformVariant.only(TargetPlatform.windows);

class _Harness {
  _Harness(this.controller, this.commands, this.keymap, this.log);

  final CodeLineEditingController controller;
  final EditorCommands commands;
  final EditorKeymap keymap;
  final List<String> log;
}

SingleActivator _ctrl(LogicalKeyboardKey k, {bool shift = false}) => SingleActivator(k, control: true, shift: shift);

Future<_Harness> _pump(WidgetTester tester, String text) async {
  final controller = CodeLineEditingController.fromText(text);
  final commands = EditorCommands(controller, lineComment: '//');
  final log = <String>[];
  final keymap = EditorKeymap([
    KeyCommand(KeyBinding(_ctrl(LogicalKeyboardKey.keyD)), '줄 복제', commands.duplicate),
    KeyCommand(KeyBinding(_ctrl(LogicalKeyboardKey.keyL, shift: true)), '줄 삭제', commands.deleteLine),
    KeyCommand(KeyBinding(_ctrl(LogicalKeyboardKey.keyK), _ctrl(LogicalKeyboardKey.keyC)), '주석', commands.comment),
    KeyCommand(KeyBinding(_ctrl(LogicalKeyboardKey.keyK), _ctrl(LogicalKeyboardKey.keyU)), '주석 제거', commands.uncomment),
    KeyCommand(KeyBinding(_ctrl(LogicalKeyboardKey.keyM), _ctrl(LogicalKeyboardKey.keyM)), '개요', commands.toggleFold),
    KeyCommand(
      KeyBinding(_ctrl(LogicalKeyboardKey.keyR), _ctrl(LogicalKeyboardKey.keyR)),
      '이름 바꾸기',
      () => log.add('rename'),
    ),
    KeyCommand(
      KeyBinding(const SingleActivator(LogicalKeyboardKey.equal, shift: true, alt: true)),
      '선택 영역 확장',
      commands.expandSelection,
    ),
  ]);
  bool handler(KeyEvent e) => keymap.handle(e, HardwareKeyboard.instance);
  HardwareKeyboard.instance.addHandler(handler);
  addTearDown(() => HardwareKeyboard.instance.removeHandler(handler));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: CodeEditor(
          controller: controller,
          autofocus: true,
          shortcutsActivatorsBuilder: const DotPadShortcuts(),
          style: const CodeEditorStyle(fontSize: 16),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return _Harness(controller, commands, keymap, log);
}

Future<void> _press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool ctrl = false,
  bool shift = false,
  bool alt = false,
}) async {
  if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(key);
  if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

void main() {
  testWidgets('Ctrl+D duplicates the line; Ctrl+Z undoes it in one step; Ctrl+Shift+L deletes it', (tester) async {
    final h = await _pump(tester, 'first\nsecond');
    h.controller.selection = const CodeLineSelection.collapsed(index: 0, offset: 2);
    await _press(tester, LogicalKeyboardKey.keyD, ctrl: true);
    expect(h.controller.text, 'first\nfirst\nsecond');
    expect(h.controller.selection.extentIndex, 1);
    await _press(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    expect(h.controller.text, 'first\nsecond');
    await _press(tester, LogicalKeyboardKey.keyY, ctrl: true); // Visual Studio's redo
    expect(h.controller.text, 'first\nfirst\nsecond');
    await _press(tester, LogicalKeyboardKey.keyL, ctrl: true, shift: true);
    expect(h.controller.text, 'first\nsecond');
  }, variant: _desktop);

  testWidgets('Ctrl+K, Ctrl+C and Ctrl+K, U (second key without Ctrl) comment and uncomment', (tester) async {
    final h = await _pump(tester, 'a();\nb();');
    h.controller.selectAll();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    expect(h.keymap.hint.value, contains('Ctrl+K'));
    expect(h.keymap.hint.value, contains('두 번째 키'));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(h.controller.text, '//a();\n//b();');
    expect(h.keymap.hint.value, isNull);

    await _press(tester, LogicalKeyboardKey.keyK, ctrl: true);
    await _press(tester, LogicalKeyboardKey.keyU);
    expect(h.controller.text, 'a();\nb();');
  }, variant: _desktop);

  testWidgets('an unknown chord says so and types nothing', (tester) async {
    final h = await _pump(tester, 'x');
    await _press(tester, LogicalKeyboardKey.keyK, ctrl: true);
    await _press(tester, LogicalKeyboardKey.keyQ, ctrl: true);
    expect(h.keymap.hint.value, '(Ctrl+K, Ctrl+Q) 키 조합은 명령이 아닙니다.');
    expect(h.controller.text, 'x');
    await tester.pump(const Duration(seconds: 4));
    expect(h.keymap.hint.value, isNull);
  }, variant: _desktop);

  testWidgets('Ctrl+R, Ctrl+R starts rename; a single Ctrl+R only waits', (tester) async {
    final h = await _pump(tester, 'int total = 0;');
    await _press(tester, LogicalKeyboardKey.keyR, ctrl: true);
    expect(h.log, isEmpty);
    expect(h.keymap.isWaitingForChord, isTrue);
    await _press(tester, LogicalKeyboardKey.keyR, ctrl: true);
    expect(h.log, ['rename']);
    expect(h.keymap.isWaitingForChord, isFalse);
  }, variant: _desktop);

  testWidgets('Ctrl+M, Ctrl+M folds the block around the caret and unfolds it again', (tester) async {
    final h = await _pump(tester, 'void F()\n{\n    a();\n}\nint x;');
    h.controller.selection = const CodeLineSelection.collapsed(index: 1, offset: 0);
    await _press(tester, LogicalKeyboardKey.keyM, ctrl: true);
    await _press(tester, LogicalKeyboardKey.keyM, ctrl: true);
    expect(h.controller.codeLines.length, lessThan(5));
    expect(h.controller.codeLines[1].chunkParent, isTrue);
    await _press(tester, LogicalKeyboardKey.keyM, ctrl: true);
    await _press(tester, LogicalKeyboardKey.keyM, ctrl: true);
    expect(h.controller.codeLines.length, 5);
  }, variant: _desktop);

  testWidgets('Visual Studio caret keys: Ctrl+→ by word, Home/End, Ctrl+Shift+← selects a word', (tester) async {
    final h = await _pump(tester, 'var value = other;\nnext');
    h.controller.selection = const CodeLineSelection.collapsed(index: 0, offset: 0);
    await _press(tester, LogicalKeyboardKey.arrowRight, ctrl: true);
    expect(h.controller.selection.extentOffset, greaterThan(0));
    expect(h.controller.selection.extentOffset, lessThan(5));
    await _press(tester, LogicalKeyboardKey.end);
    expect(h.controller.selection.extentOffset, 18);
    await _press(tester, LogicalKeyboardKey.arrowLeft, ctrl: true, shift: true);
    expect(h.controller.selection.isCollapsed, isFalse);
    expect(h.controller.selection.extentOffset, lessThan(18));
    expect(h.controller.selection.baseOffset, 18);
    await _press(tester, LogicalKeyboardKey.home);
    expect(h.controller.selection, const CodeLineSelection.collapsed(index: 0, offset: 0));
  }, variant: _desktop);

  testWidgets('Shift+Alt+= expands the selection', (tester) async {
    final h = await _pump(tester, 'f(alpha + beta);');
    h.controller.selection = const CodeLineSelection.collapsed(index: 0, offset: 3);
    await _press(tester, LogicalKeyboardKey.equal, shift: true, alt: true);
    expect(
      h.controller.selection,
      const CodeLineSelection(baseIndex: 0, baseOffset: 2, extentIndex: 0, extentOffset: 7),
    );
    await _press(tester, LogicalKeyboardKey.equal, shift: true, alt: true);
    expect(h.controller.selection.start.offset, 2);
    expect(h.controller.selection.end.offset, 14);
  }, variant: _desktop);

  test('rename preview replaces every reference and tracks their new columns', () {
    const code = 'int total = 0;\ntotal = total + 1;';
    const symbol = SymbolInfo(
      name: 'total',
      kind: 'local',
      display: 'int total',
      documentation: '',
      canRename: true,
      reason: '',
      origin: '',
      references: [SymbolSpan(0, 4, 0, 9, isDefinition: true), SymbolSpan(1, 0, 1, 5), SymbolSpan(1, 8, 1, 13)],
    );
    final r = RenameState(
      symbol,
      code,
      const CodeLineSelection.collapsed(index: 0, offset: 4),
      symbol.references.toList(),
    );
    r.name = 'sum';
    expect(r.preview, 'int sum = 0;\nsum = sum + 1;');
    expect([for (final s in r.currentSpans) '${s.line}:${s.column}-${s.endColumn}'], ['0:4-7', '1:0-3', '1:6-9']);
  });
}
