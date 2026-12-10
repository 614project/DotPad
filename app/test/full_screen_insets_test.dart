import 'package:dotpad/platform/window_chrome.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // What Flutter reports with the status bar hidden on a phone with a camera cutout: the cutout stays as padding.
  const cutout = MediaQueryData(
    padding: EdgeInsets.only(top: 36, bottom: 24),
    viewPadding: EdgeInsets.only(top: 36, bottom: 24),
  );

  Future<EdgeInsets> paddingSeen(WidgetTester tester) async {
    late EdgeInsets seen;
    await tester.pumpWidget(
      MediaQuery(
        data: cutout,
        child: FullScreenInsets(
          child: Builder(
            builder: (context) {
              seen = MediaQuery.paddingOf(context);
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    return seen;
  }

  tearDown(() => WindowChrome.instance.fullScreen = false);

  testWidgets('full screen on Android uses the strip the status bar left', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    WindowChrome.instance.fullScreen = true;
    final padding = await paddingSeen(tester);
    expect(padding.top, 0);
    expect(padding.bottom, 24, reason: 'the navigation bar stays');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('without full screen the status bar keeps its room', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    WindowChrome.instance.fullScreen = false;
    expect((await paddingSeen(tester)).top, 36);
    debugDefaultTargetPlatformOverride = null;
  });
}
