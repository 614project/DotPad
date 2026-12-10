// The gutter: a tap on a line number toggles a breakpoint; a tap on a fold marker only folds.
import 'package:dotpad/core/language.dart';
import 'package:dotpad/core/project.dart';
import 'package:dotpad/services/connection.dart';
import 'package:dotpad/services/project_store.dart';
import 'package:dotpad/services/settings.dart';
import 'package:dotpad/services/workspace.dart';
import 'package:dotpad/ui/editor_pane.dart';
import 'package:dotpad/ui/theme.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as m;
import 'package:re_editor/re_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('folding does not toggle breakpoints', (tester) async {
    SharedPreferences.setMockInitialValues({'autoCompletion': false});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings(prefs);
    final workspace = Workspace(settings, ServerConnection(settings), PrefsProjectStore(prefs));
    final project = Project(
      name: 'Fold',
      language: Language.csharp,
      code: 'class A\n{\n    void M()\n    {\n        int x = 1;\n    }\n}\n',
    );
    final session = workspace.sessionFor(project);
    await tester.pumpWidget(
      m.MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: m.Scaffold(body: EditorPane(session: session, fontSize: 14, wordWrap: false)),
      ),
    );
    await tester.pumpAndSettle();
    // Foldable blocks are found in a background isolate.
    final chunks = tester.widget<DefaultCodeChunkIndicator>(find.byType(DefaultCodeChunkIndicator)).controller;
    for (var i = 0; i < 20 && chunks.value.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
    }

    // The fold marker of line 2 ("{"): the right edge of the gutter, at that line's height.
    final indicator = find.byType(DefaultCodeChunkIndicator);
    final rect = tester.getRect(indicator);
    final lineNumbers = tester.getRect(find.byType(DefaultCodeLineNumber));
    final lineHeight = 14 * 1.5;
    final line2 = rect.top + 10 + lineHeight * 1.5;
    await tester.tapAt(Offset(rect.center.dx, line2));
    await tester.pumpAndSettle();
    expect(project.breakpoints, isEmpty, reason: 'a fold marker tap is not a breakpoint');
    expect(session.controller.codeLines.length, lessThan(8), reason: 'the block folded');

    await tester.tapAt(Offset(lineNumbers.center.dx, rect.top + 10 + lineHeight * 0.5));
    await tester.pumpAndSettle();
    expect(project.breakpoints, {0});
  });
}
