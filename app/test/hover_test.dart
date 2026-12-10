// Buttons on the top bar show the mouse over them, also on the bar's own background colour.
import 'package:dotpad/ui/common.dart';
import 'package:dotpad/ui/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as m;

Color? _background(WidgetTester tester, Finder button) {
  final box = tester.widget<AnimatedContainer>(find.descendant(of: button, matching: find.byType(AnimatedContainer)));
  return (box.decoration as BoxDecoration?)?.color;
}

void main() {
  testWidgets('tool and pill buttons change on hover', (tester) async {
    await tester.pumpWidget(
      m.MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: m.Scaffold(
          body: Container(
            color: const Color(0xFF20232B), // the top bar paints its own colour over the page
            child: Row(
              children: [
                ToolButton(icon: m.Icons.settings_outlined, tooltip: 'settings', onPressed: () {}),
                PillButton(icon: m.Icons.play_arrow_rounded, label: 'run', onPressed: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    final tool = find.byType(ToolButton);
    final pill = find.byType(PillButton);
    final toolBefore = _background(tester, tool);
    final pillBefore = _background(tester, pill);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(tool));
    await tester.pumpAndSettle();
    expect(_background(tester, tool), isNot(toolBefore));

    await mouse.moveTo(tester.getCenter(pill));
    await tester.pumpAndSettle();
    expect(_background(tester, tool), toolBefore, reason: 'hover ends when the mouse leaves');
    expect(_background(tester, pill), isNot(pillBefore));
  });
}
