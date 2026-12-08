// The phone editor shows a cut / copy / paste popup after a long press selects a word.
import 'package:dotpad/ui/selection_toolbar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

void main() {
  testWidgets('long press selects a word and offers cut, copy and paste', (tester) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String?;
      if (call.method == 'Clipboard.getData') return {'text': clipboard};
      return null;
    });
    final controller = CodeLineEditingController.fromText('hello world\nsecond');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CodeEditor(
            controller: controller,
            autofocus: true,
            style: const CodeEditorStyle(fontSize: 20),
            toolbarController: mobileSelectionToolbar,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPressAt(tester.getTopLeft(find.byType(CodeEditor)) + const Offset(20, 12));
    await tester.pumpAndSettle();
    expect(controller.selectedText, 'hello');
    expect(find.text('잘라내기'), findsOneWidget);
    expect(find.text('복사'), findsOneWidget);
    expect(find.text('붙여넣기'), findsOneWidget);
    expect(find.text('모두 선택'), findsOneWidget);

    await tester.tap(find.text('복사'));
    await tester.pumpAndSettle();
    expect(clipboard, 'hello');
    expect(find.text('복사'), findsNothing, reason: 'the popup closes after an action');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('tapping the caret offers paste', (tester) async {
    final controller = CodeLineEditingController.fromText('hello world');
    await _pump(tester, controller);
    final at = tester.getTopLeft(find.byType(CodeEditor)) + const Offset(30, 12);
    await tester.tapAt(at);
    await tester.pumpAndSettle();
    expect(find.text('붙여넣기'), findsNothing, reason: 'the first tap only places the caret');
    // The editor times double taps with the wall clock.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await tester.tapAt(at);
    await tester.pumpAndSettle();
    expect(find.text('붙여넣기'), findsOneWidget);
    expect(find.text('복사'), findsNothing, reason: 'nothing is selected');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('hardware keys on a phone: Tab, Ctrl+A', (tester) async {
    final controller = CodeLineEditingController.fromText('ab\ncd');
    await _pump(tester, controller);
    controller.selection = const CodeLineSelection.collapsed(index: 1, offset: 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab, platform: 'android');
    await tester.pumpAndSettle();
    expect(controller.text, 'ab\n  cd');
    expect(controller.selection, const CodeLineSelection.collapsed(index: 1, offset: 2));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft, platform: 'android');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, platform: 'android');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft, platform: 'android');
    await tester.pumpAndSettle();
    expect(controller.selectedText, 'ab\n  cd');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

Future<void> _pump(WidgetTester tester, CodeLineEditingController controller) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: CodeEditor(
          controller: controller,
          autofocus: true,
          style: const CodeEditorStyle(fontSize: 20),
          toolbarController: mobileSelectionToolbar,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
