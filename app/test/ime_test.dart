// Keyboard (IME) behaviour of the editor on Android: the keyboard only sees the current line between two
// invisible markers, so caret moves onto a marker must continue on the neighbouring line (space-bar drag),
// and word composition must not hide the completion prompts.
import 'package:material_ui/material_ui.dart' as m;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';

const _marker = '\u200b';
final _android = TargetPlatformVariant.only(TargetPlatform.android);

class _Prompts extends m.StatelessWidget implements m.PreferredSizeWidget {
  const _Prompts(this.notifier);

  final m.ValueNotifier<CodeAutocompleteEditingValue> notifier;

  @override
  Size get preferredSize => const Size(200, 100);

  @override
  m.Widget build(m.BuildContext context) =>
      m.Text('prompts: ${notifier.value.prompts.map((p) => p.word).join(',')}', textDirection: m.TextDirection.ltr);
}

Future<int> _pumpEditor(WidgetTester tester, CodeLineEditingController controller) async {
  await tester.pumpWidget(
    m.MaterialApp(
      home: m.Scaffold(
        body: CodeAutocomplete(
          promptsBuilder: DefaultCodeAutocompletePromptsBuilder(
            keywordPrompts: const [
              CodeKeywordPrompt(word: 'Console'),
              CodeKeywordPrompt(word: 'Convert'),
            ],
          ),
          viewBuilder: (context, notifier, onSelected) => _Prompts(notifier),
          child: CodeEditor(controller: controller, autofocus: true),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final setClient = tester.testTextInput.log.lastWhere((c) => c.method == 'TextInput.setClient');
  return (setClient.arguments as List)[0] as int;
}

Future<void> _sendDelta(
  WidgetTester tester,
  int client, {
  required String oldText,
  String deltaText = '',
  int deltaStart = -1,
  int deltaEnd = -1,
  required int selection,
  int composingBase = -1,
  int composingExtent = -1,
}) async {
  final message = const JSONMethodCodec().encodeMethodCall(
    MethodCall('TextInputClient.updateEditingStateWithDeltas', [
      client,
      {
        'deltas': [
          {
            'oldText': oldText,
            'deltaText': deltaText,
            'deltaStart': deltaStart,
            'deltaEnd': deltaEnd,
            'selectionBase': selection,
            'selectionExtent': selection,
            'selectionAffinity': 'TextAffinity.downstream',
            'selectionIsDirectional': false,
            'composingBase': composingBase,
            'composingExtent': composingExtent,
          },
        ],
      },
    ]),
  );
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage('flutter/textinput', message, (_) {});
  await tester.pumpAndSettle();
}

String _lastSentText(WidgetTester tester) {
  final call = tester.testTextInput.log.lastWhere((c) => c.method == 'TextInput.setEditingState');
  return (call.arguments as Map)['text'] as String;
}

void main() {
  testWidgets('dragging the caret before the line start continues on the previous line', (tester) async {
    final controller = CodeLineEditingController.fromText('abc\ndef');
    final client = await _pumpEditor(tester, controller);
    controller.selection = const CodeLineSelection.collapsed(index: 1, offset: 0);
    await tester.pumpAndSettle();
    expect(_lastSentText(tester), '${_marker}def$_marker');

    // Gboard space-bar drag: caret moves onto the leading marker.
    await _sendDelta(tester, client, oldText: '${_marker}def$_marker', selection: 0);
    expect(controller.text, 'abc\ndef', reason: 'must not delete the line break');
    expect(controller.selection, const CodeLineSelection.collapsed(index: 0, offset: 3));
    expect(_lastSentText(tester), '${_marker}abc$_marker');
  }, variant: _android);

  testWidgets('dragging the caret past the line end continues on the next line', (tester) async {
    final controller = CodeLineEditingController.fromText('abc\ndef');
    final client = await _pumpEditor(tester, controller);
    controller.selection = const CodeLineSelection.collapsed(index: 0, offset: 3);
    await tester.pumpAndSettle();

    await _sendDelta(tester, client, oldText: '${_marker}abc$_marker', selection: 5);
    expect(controller.text, 'abc\ndef');
    expect(controller.selection, const CodeLineSelection.collapsed(index: 1, offset: 0));
  }, variant: _android);

  testWidgets('arrow keys from the space-bar drag move the caret, not the focus', (tester) async {
    final controller = CodeLineEditingController.fromText('abc\ndef');
    await _pumpEditor(tester, controller);
    controller.selection = const CodeLineSelection.collapsed(index: 1, offset: 1);
    await tester.pumpAndSettle();

    // Gboard sends DPAD keys while the space bar is dragged.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft, platform: 'android');
    await tester.pumpAndSettle();
    expect(controller.selection, const CodeLineSelection.collapsed(index: 1, offset: 0));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft, platform: 'android');
    await tester.pumpAndSettle();
    expect(controller.selection, const CodeLineSelection.collapsed(index: 0, offset: 3));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown, platform: 'android');
    await tester.pumpAndSettle();
    expect(controller.selection.extentIndex, 1);
    expect(_lastSentText(tester), '${_marker}def$_marker', reason: 'the keyboard follows the caret');
  }, variant: _android);

  testWidgets('caret moves inside the line stay on the line', (tester) async {
    final controller = CodeLineEditingController.fromText('abc\ndef');
    final client = await _pumpEditor(tester, controller);
    controller.selection = const CodeLineSelection.collapsed(index: 1, offset: 0);
    await tester.pumpAndSettle();

    await _sendDelta(tester, client, oldText: '${_marker}def$_marker', selection: 3);
    expect(controller.selection, const CodeLineSelection.collapsed(index: 1, offset: 2));
  }, variant: _android);

  testWidgets('backspace at the line start joins the lines', (tester) async {
    final controller = CodeLineEditingController.fromText('abc\ndef');
    final client = await _pumpEditor(tester, controller);
    controller.selection = const CodeLineSelection.collapsed(index: 1, offset: 0);
    await tester.pumpAndSettle();

    await _sendDelta(tester, client, oldText: '${_marker}def$_marker', deltaStart: 0, deltaEnd: 1, selection: 0);
    expect(controller.text, 'abcdef');
  }, variant: _android);

  testWidgets('forward delete at the line end joins the lines', (tester) async {
    final controller = CodeLineEditingController.fromText('abc\ndef');
    final client = await _pumpEditor(tester, controller);
    controller.selection = const CodeLineSelection.collapsed(index: 0, offset: 3);
    await tester.pumpAndSettle();

    await _sendDelta(tester, client, oldText: '${_marker}abc$_marker', deltaStart: 4, deltaEnd: 5, selection: 4);
    expect(controller.text, 'abcdef');
  }, variant: _android);

  testWidgets('typing inserts before the trailing marker', (tester) async {
    final controller = CodeLineEditingController.fromText('ab');
    final client = await _pumpEditor(tester, controller);
    controller.selection = const CodeLineSelection.collapsed(index: 0, offset: 2);
    await tester.pumpAndSettle();

    await _sendDelta(
      tester,
      client,
      oldText: '${_marker}ab$_marker',
      deltaText: 'c',
      deltaStart: 3,
      deltaEnd: 3,
      selection: 4,
    );
    expect(controller.text, 'abc');
    expect(controller.selection, const CodeLineSelection.collapsed(index: 0, offset: 3));
  }, variant: _android);

  testWidgets('prompts show while the keyboard composes a word', (tester) async {
    final controller = CodeLineEditingController.fromText('');
    final client = await _pumpEditor(tester, controller);

    // Gboard: "Co" typed as composing text.
    await _sendDelta(
      tester,
      client,
      oldText: '$_marker$_marker',
      deltaText: 'Co',
      deltaStart: 1,
      deltaEnd: 1,
      selection: 3,
      composingBase: 1,
      composingExtent: 3,
    );
    expect(controller.text, 'Co');
    expect(find.textContaining('prompts: Console,Convert'), findsOneWidget);
  }, variant: _android);
}
