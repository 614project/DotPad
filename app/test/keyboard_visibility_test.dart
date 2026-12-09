// The phone layout is rebuilt when the keyboard shows or hides, not on every frame of its animation.
import 'package:dotpad/ui/home_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('KeyboardVisibilityBuilder builds once per show / hide', (tester) async {
    final seen = <bool>[];
    // One instance: only the inherited insets change, as when the page above it does not rebuild.
    final builder = KeyboardVisibilityBuilder(
      builder: (context, visible) {
        seen.add(visible);
        return const SizedBox();
      },
    );
    for (final inset in [0.0, 40.0, 120.0, 260.0, 300.0, 200.0, 50.0, 0.0]) {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(viewInsets: EdgeInsets.only(bottom: inset)),
          child: builder,
        ),
      );
    }
    expect(seen, [false, true, false]);
  });
}
