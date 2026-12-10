import 'package:dotpad/core/language.dart';
import 'package:dotpad/core/project.dart';
import 'package:dotpad/platform/window_chrome.dart';
import 'package:dotpad/services/connection.dart';
import 'package:dotpad/services/project_store.dart';
import 'package:dotpad/services/settings.dart';
import 'package:dotpad/services/workspace.dart';
import 'package:dotpad/ui/camera_hole.dart';
import 'package:dotpad/ui/common.dart';
import 'package:dotpad/ui/home_page.dart';
import 'package:dotpad/ui/theme.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as m;
import 'package:shared_preferences/shared_preferences.dart';

bool _overlaps(Rect r, (double, double) span) => r.left < span.$2 && r.right > span.$1;

void main() {
  group('HoleAwareRow', () {
    Future<List<Rect>> layout(WidgetTester tester, double width, (double, double)? hole) async {
      Widget box(String key, double w) => SizedBox(key: ValueKey(key), width: w, height: 30);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: 48,
              child: HoleAwareRow(
                hole: hole,
                leading: [box('menu', 30)],
                flexible: box('chip', 160),
                flexibleMinWidth: 66,
                trailing: [box('menu2', 30), box('run', 70), box('settings', 30)],
              ),
            ),
          ),
        ),
      );
      return [
        for (final k in ['menu', 'chip', 'menu2', 'run', 'settings']) tester.getRect(find.byKey(ValueKey(k))),
      ];
    }

    testWidgets('keeps every item off the hole and inside the row', (tester) async {
      for (final width in [344.0, 396.0]) {
        for (final hole in <(double, double)?>[
          null,
          (width / 2 - 28, width / 2 + 28),
          (-8, 56),
          (width - 56, width + 8),
        ]) {
          final rects = await layout(tester, width, hole);
          for (final (i, r) in rects.indexed) {
            expect(r.left, greaterThanOrEqualTo(0), reason: 'item $i at $width, hole $hole');
            expect(r.right, lessThanOrEqualTo(width), reason: 'item $i at $width, hole $hole');
            if (hole != null) expect(_overlaps(r, hole), isFalse, reason: 'item $i $r at $width, hole $hole');
            for (final other in rects.skip(i + 1)) {
              expect(r.overlaps(other), isFalse, reason: '$r and $other at $width, hole $hole');
            }
          }
          // The file name keeps room for a few characters.
          expect(rects[1].width, greaterThanOrEqualTo(66), reason: 'chip at $width, hole $hole');
        }
      }
    });

    testWidgets('the flexible item takes the larger side of the hole', (tester) async {
      // Hole near the right: the trailing button there moves before it, the chip ends before that button.
      var rects = await layout(tester, 396, (230, 270));
      expect(rects[2].right, lessThanOrEqualTo(230));
      expect(rects[1].right, lessThanOrEqualTo(rects[2].left - 6));
      // Hole left of the middle: more room after it than before it, so the chip goes after it.
      rects = await layout(tester, 396, (120, 160));
      expect(rects[1].left, greaterThanOrEqualTo(160));
      expect(rects[1].width, greaterThan(120 - 6 - 36)); // the room before it
      // Without a hole the chip follows the menu.
      rects = await layout(tester, 396, null);
      expect(rects[1].left, 36);
    });
  });

  group('top bar', () {
    tearDown(() => WindowChrome.instance.fullScreen = false);
    final android = TargetPlatformVariant.only(TargetPlatform.android);

    Future<(AppSettings, Workspace)> pumpHome(WidgetTester tester, Size size, CameraHole hole) async {
      WindowChrome.instance.fullScreen = true;
      tester.view.physicalSize = size * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'serverMode': 'remote', 'cameraHole': hole.name});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettings(prefs);
      final conn = ServerConnection(settings);
      final ws = Workspace(settings, conn, PrefsProjectStore(prefs));
      ws.projects = [Project(name: 'HelloWorld', language: Language.csharp, code: 'x')];
      ws.loaded = true;
      ws.open(ws.projects.first);
      await tester.pumpWidget(
        m.MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: HomePage(settings: settings, connection: conn, workspace: ws),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      return (settings, ws);
    }

    List<Rect> barItems(WidgetTester tester) => [
      for (final f in [
        find.byType(ToolButton),
        find.byType(PillButton),
        find.byType(m.PopupMenuButton<String>),
        find.byTooltip('프로젝트 전환 (Ctrl+P)'),
      ])
        for (final e in f.evaluate())
          if (tester.getRect(find.byWidget(e.widget)).top < 48) tester.getRect(find.byWidget(e.widget)),
    ];

    for (final size in [const Size(360, 780), const Size(412, 915)]) {
      for (final hole in [CameraHole.center, CameraHole.left, CameraHole.right]) {
        testWidgets('${size.width.round()}dp, camera ${hole.name}: no button under the camera', (tester) async {
          final (settings, _) = await pumpHome(tester, size, hole);
          final span = switch (hole) {
            CameraHole.center => (size.width / 2 - 22, size.width / 2 + 22),
            CameraHole.left => (0.0, 64.0),
            _ => (size.width - 64, size.width),
          };
          final items = barItems(tester);
          // Menu, file, build menu, debug, run, settings.
          expect(items.length, greaterThanOrEqualTo(6));
          for (final r in items) {
            expect(_overlaps(r, span), isFalse, reason: '$r under the camera $span');
            expect(r.left, greaterThanOrEqualTo(0));
            expect(r.right, lessThanOrEqualTo(size.width));
          }
          // The version and build menus are folded into one button.
          expect(find.byTooltip('언어 버전 · 빌드 구성'), findsOneWidget);
          expect(find.byTooltip('언어 버전'), findsNothing);

          // "None" restores the usual bar.
          settings.cameraHole = CameraHole.none;
          await tester.pump();
          expect(find.byTooltip('언어 버전 · 빌드 구성'), findsNothing);
          expect(find.byTooltip('언어 버전'), findsOneWidget);
        }, variant: android);
      }
    }

    testWidgets('the folded menu changes the version and the configuration', (tester) async {
      final (_, ws) = await pumpHome(tester, const Size(412, 915), CameraHole.center);
      await tester.tap(find.byTooltip('언어 버전 · 빌드 구성'));
      await tester.pumpAndSettle();
      expect(find.text('Release'), findsOneWidget);
      await tester.tap(find.text('Release'));
      await tester.pumpAndSettle();
      expect(ws.active!.project.release, isTrue);
    }, variant: android);

    testWidgets('not full screen: the bar ignores the setting', (tester) async {
      final (settings, _) = await pumpHome(tester, const Size(412, 915), CameraHole.center);
      WindowChrome.instance.fullScreen = false;
      settings.cameraHole = CameraHole.right; // rebuilds the page
      await tester.pump();
      expect(find.byTooltip('언어 버전'), findsOneWidget);
    }, variant: android);
  });
}
