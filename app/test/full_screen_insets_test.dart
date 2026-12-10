import 'dart:ui';

import 'package:dotpad/platform/window_chrome.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

MediaQueryData _data(Size size, EdgeInsets padding, [List<Rect> cutouts = const []]) => MediaQueryData(
  size: size,
  padding: padding,
  viewPadding: padding,
  displayFeatures: [
    for (final r in cutouts)
      DisplayFeature(bounds: r, type: DisplayFeatureType.cutout, state: DisplayFeatureState.unknown),
  ],
);

void main() {
  test('portrait: the top strip goes, the navigation bar stays', () {
    final d = FullScreenInsets.withoutCutout(
      _data(const Size(412, 915), const EdgeInsets.only(top: 32, bottom: 24), [const Rect.fromLTRB(190, 0, 222, 32)]),
    );
    expect(d.padding, const EdgeInsets.only(bottom: 24));
    expect(d.viewPadding, const EdgeInsets.only(bottom: 24));
  });

  test('landscape: the camera side fills, the navigation bar side keeps its padding', () {
    final d = FullScreenInsets.withoutCutout(
      _data(const Size(915, 412), const EdgeInsets.only(left: 32, right: 48), [const Rect.fromLTRB(0, 190, 30, 222)]),
    );
    expect(d.padding, EdgeInsets.zero.copyWith(right: 48));
  });

  test('landscape, navigation bar on the camera side: its padding stays', () {
    final d = FullScreenInsets.withoutCutout(
      _data(const Size(915, 412), const EdgeInsets.only(left: 48), [const Rect.fromLTRB(0, 190, 30, 222)]),
    );
    expect(d.padding.left, 48);
  });

  test('camera on the right in landscape', () {
    final d = FullScreenInsets.withoutCutout(
      _data(const Size(915, 412), const EdgeInsets.only(right: 34), [const Rect.fromLTRB(885, 190, 915, 222)]),
    );
    expect(d.padding, EdgeInsets.zero);
  });

  test('tablet without a cutout: the top strip goes', () {
    final d = FullScreenInsets.withoutCutout(_data(const Size(1280, 800), const EdgeInsets.only(top: 24, bottom: 48)));
    expect(d.padding, const EdgeInsets.only(bottom: 48));
  });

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
