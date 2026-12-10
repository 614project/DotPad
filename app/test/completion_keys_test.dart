// Tab accepts the selected completion; Enter only when DotPad's "Enter accepts completion" setting is on.
import 'package:material_ui/material_ui.dart' as m;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';

final _desktop = TargetPlatformVariant.only(TargetPlatform.windows);

class _Prompts extends m.StatelessWidget implements m.PreferredSizeWidget {
  const _Prompts(this.notifier);

  final m.ValueNotifier<CodeAutocompleteEditingValue> notifier;

  @override
  Size get preferredSize => const Size(200, 100);

  @override
  m.Widget build(m.BuildContext context) =>
      m.Text('prompts: ${notifier.value.prompts.map((p) => p.word).join(',')}', textDirection: m.TextDirection.ltr);
}

Future<CodeLineEditingController> _typeWithPopup(
  WidgetTester tester, {
  required bool acceptWithEnter,
  Map<Type, m.Action<m.Intent>>? overrides,
}) async {
  final controller = CodeLineEditingController();
  await tester.pumpWidget(
    m.MaterialApp(
      home: m.Scaffold(
        body: CodeAutocomplete(
          acceptWithEnter: acceptWithEnter,
          promptsBuilder: DefaultCodeAutocompletePromptsBuilder(
            keywordPrompts: const [CodeKeywordPrompt(word: 'Console')],
          ),
          viewBuilder: (context, notifier, onSelected) => _Prompts(notifier),
          child: CodeEditor(controller: controller, autofocus: true, shortcutOverrideActions: overrides),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final setClient = tester.testTextInput.log.lastWhere((c) => c.method == 'TextInput.setClient');
  final client = (setClient.arguments as List)[0] as int;
  final message = const JSONMethodCodec().encodeMethodCall(
    MethodCall('TextInputClient.updateEditingStateWithDeltas', [
      client,
      {
        'deltas': [
          {
            'oldText': '',
            'deltaText': 'Cons',
            'deltaStart': 0,
            'deltaEnd': 0,
            'selectionBase': 4,
            'selectionExtent': 4,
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
  expect(find.textContaining('prompts: Console'), findsOneWidget);
  return controller;
}

void main() {
  testWidgets('Enter starts a new line while the popup shows; Tab accepts', (tester) async {
    var controller = await _typeWithPopup(tester, acceptWithEnter: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.text, 'Cons\n');

    controller = await _typeWithPopup(tester, acceptWithEnter: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(controller.text, 'Console');
  }, variant: _desktop);

  testWidgets('with the setting on, Enter accepts too', (tester) async {
    final controller = await _typeWithPopup(tester, acceptWithEnter: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.text, 'Console');
  }, variant: _desktop);

  testWidgets('Tab accepts even when the app overrides Tab (DotPad: snippet fields, indent)', (tester) async {
    var indented = 0;
    final overrides = <Type, m.Action<m.Intent>>{
      CodeShortcutIndentIntent: m.CallbackAction<CodeShortcutIndentIntent>(onInvoke: (_) => indented++),
    };
    final controller = await _typeWithPopup(tester, acceptWithEnter: false, overrides: overrides);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(controller.text, 'Console');
    expect(indented, 0);
    expect(find.textContaining('prompts:'), findsNothing);

    // With no popup, the override runs.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(indented, 1);
  }, variant: _desktop);

  testWidgets('Esc closes the popup and keeps the text', (tester) async {
    final controller = await _typeWithPopup(tester, acceptWithEnter: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.textContaining('prompts:'), findsNothing);
    expect(controller.text, 'Cons');
    // Tab now indents instead of completing.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(controller.text, isNot('Console'));
  }, variant: _desktop);
}
