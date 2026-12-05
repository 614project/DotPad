import 'package:dotpad/core/language.dart';
import 'package:dotpad/core/snippets.dart';
import 'package:dotpad/services/completion.dart';
import 'package:dotpad/services/snippet_navigator.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

void main() {
  test('expands placeholders, indentation and escapes', () {
    const s = Snippet(prefix: 'if', body: 'if (\${1:true})\n{\n\t\$0\n}\n\\\$x');
    final e = s.expand(indent: '  ');
    expect(e.text, 'if (true)\n  {\n      \n  }\n  \$x');
    expect(e.stops.length, 2);
    expect((e.stops[0].line, e.stops[0].start, e.stops[0].end), (0, 4, 8));
    expect((e.stops[1].number, e.stops[1].line, e.stops[1].start), (0, 2, 6));
  });

  test('a body without \$0 ends at the end of the snippet', () {
    final e = const Snippet(prefix: 'x', body: r'foo($1)').expand();
    expect(e.text, 'foo()');
    expect(e.stops.map((s) => s.start), [4, 5]);
  });

  test('json round trip keeps languages', () {
    const s = Snippet(prefix: 'p', body: 'b', description: 'd', languages: {Language.vb});
    final back = Snippet.fromJson(s.toJson())!;
    expect((back.prefix, back.body, back.description), ('p', 'b', 'd'));
    expect(back.languages, {Language.vb});
    expect(Snippet.fromJson({'prefix': ' ', 'body': 'x'}), isNull);
  });

  test('insert selects the first placeholder and Tab walks the rest', () {
    final c = CodeLineEditingController.fromText('    ', const CodeLineOptions(indentSize: 4));
    c.selection = const CodeLineSelection.collapsed(index: 0, offset: 4);
    final nav = SnippetNavigator();
    final snippet = builtinSnippets.firstWhere((s) => s.prefix == 'foreach' && s.appliesTo(Language.csharp));
    nav.insert(snippet, c);
    expect(c.text, '    foreach (var item in collection)\n    {\n        \n    }');
    expect(c.selectedText, 'item');

    // Typing over the first placeholder shifts the second one.
    c.replaceSelection('number');
    expect(nav.next(c), isTrue);
    expect(c.selectedText, 'collection');
    c.replaceSelection('list');
    expect(nav.next(c), isTrue);
    expect(c.selection, const CodeLineSelection.collapsed(index: 2, offset: 8));
    expect(nav.active, isFalse);
    expect(nav.next(c), isFalse, reason: 'Tab indents again once the snippet is done');
  });

  test('moving away from the snippet ends it', () {
    final c = CodeLineEditingController.fromText('\nother', const CodeLineOptions(indentSize: 4));
    final nav = SnippetNavigator();
    nav.insert(const Snippet(prefix: 'p', body: r'f(${1:a}, ${2:b})$0'), c);
    expect(c.selectedText, 'a');
    c.selection = const CodeLineSelection.collapsed(index: 1, offset: 2);
    expect(nav.next(c), isFalse);
  });

  testWidgets('choosing a snippet in the completion list replaces the typed prefix', (tester) async {
    final c = CodeLineEditingController.fromText('', const CodeLineOptions(indentSize: 4));
    final nav = SnippetNavigator();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CodeAutocomplete(
            promptsBuilder: _Builder(nav),
            viewBuilder: (context, notifier, onSelected) => _Popup(notifier, onSelected),
            child: CodeEditor(controller: c, autofocus: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The keyboard types "whi" (the editor wraps the line in two invisible markers on Android).
    final setClient = tester.testTextInput.log.lastWhere((m) => m.method == 'TextInput.setClient');
    final client = (setClient.arguments as List)[0] as int;
    final message = const JSONMethodCodec().encodeMethodCall(
      MethodCall('TextInputClient.updateEditingStateWithDeltas', [
        client,
        {
          'deltas': [
            {
              'oldText': '\u200b\u200b',
              'deltaText': 'whi',
              'deltaStart': 1,
              'deltaEnd': 1,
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
    expect(c.text, 'whi');
    await tester.tap(find.text('pick'));
    await tester.pumpAndSettle();
    expect(c.text, 'while (true)\n{\n    \n}');
    expect(c.selectedText, 'true');
  });
}

class _Builder implements CodeAutocompletePromptsBuilder {
  _Builder(this.nav);
  final SnippetNavigator nav;

  @override
  CodeAutocompleteEditingValue? build(BuildContext context, CodeLine codeLine, CodeLineSelection selection) {
    final text = codeLine.text.substring(0, selection.extentOffset);
    final word = RegExp(r'\w+$').stringMatch(text) ?? '';
    if (word.isEmpty) return null;
    final s = builtinSnippets.where((s) => s.appliesTo(Language.csharp) && s.prefix.startsWith(word));
    if (s.isEmpty) return null;
    return CodeAutocompleteEditingValue(input: word, prompts: [for (final x in s) SnippetPrompt(x, nav)], index: 0);
  }
}

class _Popup extends StatelessWidget implements PreferredSizeWidget {
  const _Popup(this.notifier, this.onSelected);
  final ValueNotifier<CodeAutocompleteEditingValue> notifier;
  final ValueChanged<CodeAutocompleteResult> onSelected;

  @override
  Size get preferredSize => const Size(100, 40);

  @override
  Widget build(BuildContext context) =>
      GestureDetector(onTap: () => onSelected(notifier.value.autocomplete), child: const Text('pick'));
}
