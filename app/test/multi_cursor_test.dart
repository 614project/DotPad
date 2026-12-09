// Visual Studio style multi-caret editing: box selection (Shift+Alt+arrows), carets at matches (Shift+Alt+. and
// Shift+Alt+;), and typing / deleting / pasting at every caret as one undo step.
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

final _desktop = TargetPlatformVariant.only(TargetPlatform.windows);

class _Editor {
  _Editor(this.controller, this.multi, this.client);

  final CodeLineEditingController controller;
  final CodeMultiCursorController multi;
  final int client;
}

Future<_Editor> _pump(WidgetTester tester, String text) async {
  final controller = CodeLineEditingController.fromText(text);
  final multi = CodeMultiCursorController(controller);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: CodeEditor(
          controller: controller,
          multiCursorController: multi,
          autofocus: true,
          style: const CodeEditorStyle(fontSize: 16),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final setClient = tester.testTextInput.log.lastWhere((c) => c.method == 'TextInput.setClient');
  return _Editor(controller, multi, (setClient.arguments as List)[0] as int);
}

/// What the keyboard last saw (the primary caret's line).
TextEditingValue _remote(WidgetTester tester) {
  final call = tester.testTextInput.log.lastWhere((c) => c.method == 'TextInput.setEditingState');
  return TextEditingValue.fromJSON(Map<String, dynamic>.from(call.arguments as Map));
}

/// Types [text] at the keyboard's caret, as the platform text input does.
Future<void> _type(WidgetTester tester, _Editor e, String text) async {
  final old = _remote(tester);
  final message = const JSONMethodCodec().encodeMethodCall(
    MethodCall('TextInputClient.updateEditingStateWithDeltas', [
      e.client,
      {
        'deltas': [
          {
            'oldText': old.text,
            'deltaText': text,
            'deltaStart': old.selection.start,
            'deltaEnd': old.selection.end,
            'selectionBase': old.selection.start + text.length,
            'selectionExtent': old.selection.start + text.length,
            'selectionAffinity': 'TextAffinity.downstream',
            'selectionIsDirectional': false,
            'composingBase': -1,
            'composingExtent': -1,
          },
        ],
      },
    ]),
  );
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage('flutter/textinput', message, (_) {});
  await tester.pumpAndSettle();
}

Future<void> _keys(WidgetTester tester, List<LogicalKeyboardKey> modifiers, LogicalKeyboardKey key) async {
  for (final m in modifiers) {
    await tester.sendKeyDownEvent(m);
  }
  await tester.sendKeyEvent(key);
  for (final m in modifiers.reversed) {
    await tester.sendKeyUpEvent(m);
  }
  await tester.pumpAndSettle();
}

const _shiftAlt = [LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.altLeft];

void main() {
  testWidgets('Shift+Alt+Down makes a box of carets; typing goes to every line as one undo step', (tester) async {
    final e = await _pump(tester, 'int a;\nint b;\nint c;');
    e.controller.selection = const CodeLineSelection.collapsed(index: 0, offset: 0);
    await tester.pumpAndSettle();

    await _keys(tester, _shiftAlt, LogicalKeyboardKey.arrowDown);
    await _keys(tester, _shiftAlt, LogicalKeyboardKey.arrowDown);
    expect(e.multi.selections.length, 3);

    await _type(tester, e, 'u');
    await _type(tester, e, 'i');
    expect(e.controller.text, 'uiint a;\nuiint b;\nuiint c;');

    await _keys(tester, const [], LogicalKeyboardKey.backspace);
    expect(e.controller.text, 'uint a;\nuint b;\nuint c;');

    await _keys(tester, const [LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.keyZ);
    expect(e.controller.text, 'uiint a;\nuiint b;\nuiint c;', reason: 'backspace is one step');
    expect(e.multi.isActive, isFalse, reason: 'undo goes back to one caret');
    await _keys(tester, const [LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.keyZ);
    expect(e.controller.text, 'int a;\nint b;\nint c;', reason: 'the typed run is one step');
  }, variant: _desktop);

  testWidgets('a box with width replaces each line\'s part; arrows and End move every caret', (tester) async {
    final e = await _pump(tester, 'var x = 1;\nvar y = 2;');
    e.controller.selection = const CodeLineSelection.collapsed(index: 0, offset: 0);
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await _keys(tester, _shiftAlt, LogicalKeyboardKey.arrowRight);
    }
    await _keys(tester, _shiftAlt, LogicalKeyboardKey.arrowDown);
    expect(e.multi.selections.length, 2);

    await _type(tester, e, 'int');
    expect(e.controller.text, 'int x = 1;\nint y = 2;');

    await _keys(tester, const [], LogicalKeyboardKey.end);
    await _type(tester, e, ' // ok');
    expect(e.controller.text, 'int x = 1; // ok\nint y = 2; // ok');

    await _keys(tester, const [], LogicalKeyboardKey.escape);
    expect(e.multi.isActive, isFalse);
    await _type(tester, e, '!');
    expect(e.controller.text, 'int x = 1; // ok\nint y = 2; // ok!', reason: 'only the primary caret is left');
  }, variant: _desktop);

  testWidgets('Shift+Alt+; selects every match, Shift+Alt+. the next one', (tester) async {
    final e = await _pump(tester, 'total = total + total;\nprint(total);');
    e.controller.selection = const CodeLineSelection.collapsed(index: 0, offset: 2);
    await tester.pumpAndSettle();

    await _keys(tester, _shiftAlt, LogicalKeyboardKey.period);
    expect(e.controller.selectedText, 'total', reason: 'the first press selects the word');
    await _keys(tester, _shiftAlt, LogicalKeyboardKey.period);
    expect(e.multi.selections.length, 2);

    await _keys(tester, _shiftAlt, LogicalKeyboardKey.semicolon);
    expect(e.multi.selections.length, 4);
    await _type(tester, e, 'sum');
    expect(e.controller.text, 'sum = sum + sum;\nprint(sum);');
  }, variant: _desktop);

  testWidgets('copy puts one line per caret; pasting as many lines gives one to each', (tester) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String?;
      if (call.method == 'Clipboard.getData') return {'text': clipboard};
      return null;
    });
    final e = await _pump(tester, 'a1 b2\nc3 d4');
    e.controller.selection = const CodeLineSelection(baseIndex: 0, baseOffset: 0, extentIndex: 0, extentOffset: 2);
    await tester.pumpAndSettle();
    await _keys(tester, _shiftAlt, LogicalKeyboardKey.arrowDown);
    await _keys(tester, const [LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.keyC);
    expect(clipboard, 'a1\nc3');

    await _keys(tester, const [], LogicalKeyboardKey.end);
    await _type(tester, e, ' ');
    await _keys(tester, const [LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.keyV);
    await tester.pumpAndSettle();
    expect(e.controller.text, 'a1 b2 a1\nc3 d4 c3');
  }, variant: _desktop);

  testWidgets('Enter keeps each line\'s indentation; Ctrl+Left moves by words', (tester) async {
    final e = await _pump(tester, '  foo(1);\n    bar(2);');
    e.controller.selection = const CodeLineSelection.collapsed(index: 0, offset: 9);
    await tester.pumpAndSettle();
    e.multi.addCaret(const CodeLinePosition(index: 1, offset: 11));
    await tester.pumpAndSettle();
    expect(e.multi.selections.length, 2);

    await _keys(tester, const [], LogicalKeyboardKey.enter);
    expect(e.controller.text, '  foo(1);\n  \n    bar(2);\n    ');
    await _type(tester, e, 'x');
    expect(e.controller.text, '  foo(1);\n  x\n    bar(2);\n    x');

    await _keys(tester, const [LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.arrowLeft);
    await _type(tester, e, 'y');
    expect(e.controller.text, '  foo(1);\n  yx\n    bar(2);\n    yx');
  }, variant: _desktop);

  testWidgets('Alt+drag selects a box; Ctrl+Alt+click adds a caret', (tester) async {
    final e = await _pump(tester, 'aaaaaa\nbb\ncccccc');
    final editor = tester.getTopLeft(find.byType(CodeEditor));
    // Line height and character width of the 16px test font.
    const lineHeight = 16 * 1.4;
    final charWidth =
        (TextPainter(
          text: const TextSpan(text: 'MMMMMMMMMM', style: TextStyle(fontSize: 16)),
          textDirection: TextDirection.ltr,
        )..layout()).width /
        10;
    Offset at(int row, int column) => editor + Offset(5 + charWidth * column, 5 + lineHeight * row + lineHeight / 2);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    final gesture = await tester.startGesture(at(0, 1), kind: PointerDeviceKind.mouse);
    await tester.pump();
    await gesture.moveTo(at(1, 3));
    await tester.pump();
    await gesture.moveTo(at(2, 4));
    await tester.pump();
    await gesture.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(e.multi.selections.length, 3);
    await _type(tester, e, 'X');
    expect(e.controller.text, 'aXaa\nbX\ncXcc', reason: 'the short middle line is cut at its end');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.tapAt(at(0, 0), kind: PointerDeviceKind.mouse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(e.multi.selections.length, 2);
    await _type(tester, e, '-');
    expect(e.controller.text, '-aXaa\nbX\ncX-cc');
  }, variant: _desktop);

  testWidgets('Ctrl+Shift+drag selects whole words', (tester) async {
    final e = await _pump(tester, 'alpha beta gamma\ndelta epsilon');
    final editor = tester.getTopLeft(find.byType(CodeEditor));
    const lineHeight = 16 * 1.4;
    final charWidth =
        (TextPainter(
          text: const TextSpan(text: 'MMMMMMMMMM', style: TextStyle(fontSize: 16)),
          textDirection: TextDirection.ltr,
        )..layout()).width /
        10;
    Offset at(int row, int column) => editor + Offset(5 + charWidth * column, 5 + lineHeight * row + lineHeight / 2);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    final gesture = await tester.startGesture(at(0, 7), kind: PointerDeviceKind.mouse); // in "beta"
    await tester.pump();
    expect(e.controller.selectedText, 'beta');
    await gesture.moveTo(at(0, 10));
    await tester.pump();
    await gesture.moveTo(at(0, 12)); // in "gamma"
    await tester.pump();
    expect(e.controller.selectedText, 'beta gamma');
    await gesture.moveTo(at(1, 2)); // in "delta" on the next line
    await tester.pump();
    expect(e.controller.selectedText, 'beta gamma\ndelta');
    await gesture.moveTo(at(0, 2)); // back before the anchor word: "alpha beta"
    await tester.pump();
    expect(e.controller.selectedText, 'alpha beta');
    await gesture.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(e.controller.selectedText, 'alpha beta');
  }, variant: _desktop);
}
