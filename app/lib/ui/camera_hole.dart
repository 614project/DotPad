import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../core/camera_hole.dart';
import '../platform/window_chrome.dart';

export '../core/camera_hole.dart';

/// The horizontal span (in global logical pixels) the top bar keeps clear for the camera, or null when nothing
/// cuts into it: not Android full screen, landscape (the camera is then at a side), no hole.
(double, double)? cameraHoleSpan(BuildContext context, CameraHole setting) {
  if (!WindowChrome.isAndroid || !WindowChrome.instance.fullScreen) return null;
  final size = MediaQuery.sizeOf(context);
  final width = size.width;
  if (size.height < width) return null;
  switch (setting) {
    case CameraHole.none:
      return null;
    case CameraHole.center:
      return (width / 2 - 22, width / 2 + 22);
    case CameraHole.left:
      return (0, 64);
    case CameraHole.right:
      return (width - 64, width);
    case CameraHole.auto:
      for (final feature in MediaQuery.displayFeaturesOf(context)) {
        final b = feature.bounds;
        // A cutout at the top edge, not a fold or a whole-width notch area.
        if (feature.type == ui.DisplayFeatureType.cutout && b.top <= 4 && b.height < 96 && b.width < width * 0.6) {
          return (math.max(0, b.left - 6), math.min(width, b.right + 6));
        }
      }
      return null;
  }
}

/// The top bar's row: [leading] items, then the [flexible] one (it shrinks first, down to [flexibleMinWidth]),
/// then [afterFlexible] on the left; [trailing] items on the right. No item is placed over [hole] (an x range in
/// this row's coordinates): items move past it, and the flexible one takes the room that is left.
class HoleAwareRow extends StatelessWidget {
  const HoleAwareRow({
    super.key,
    this.leading = const [],
    this.flexible,
    this.flexibleMinWidth = 0,
    this.afterFlexible = const [],
    this.trailing = const [],
    this.hole,
    this.gap = 6,
  });

  final List<Widget> leading;
  final Widget? flexible;
  final double flexibleMinWidth;
  final List<Widget> afterFlexible;
  final List<Widget> trailing;
  final (double, double)? hole;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final left = [...leading, ?flexible, ...afterFlexible];
    return CustomMultiChildLayout(
      delegate: _HoleRowDelegate(
        leftCount: left.length,
        rightCount: trailing.length,
        flexIndex: flexible == null ? -1 : leading.length,
        flexMin: flexibleMinWidth,
        hole: hole,
        gap: gap,
      ),
      children: [
        for (final (i, w) in left.indexed) LayoutId(id: ('l', i), child: w),
        for (final (i, w) in trailing.indexed) LayoutId(id: ('r', i), child: w),
      ],
    );
  }
}

class _HoleRowDelegate extends MultiChildLayoutDelegate {
  _HoleRowDelegate({
    required this.leftCount,
    required this.rightCount,
    required this.flexIndex,
    required this.flexMin,
    required this.hole,
    required this.gap,
  });

  final int leftCount;
  final int rightCount;
  final int flexIndex;
  final double flexMin;
  final (double, double)? hole;
  final double gap;

  /// [x] moved past the hole if an item of [width] there would overlap it.
  double _clear(double x, double width, {required bool forward}) {
    final h = hole;
    if (h == null || x >= h.$2 || x + width <= h.$1) return x;
    return forward ? h.$2 : h.$1 - width;
  }

  @override
  void performLayout(Size size) {
    final loose = BoxConstraints.loose(size);
    final widths = <Object, double>{};
    final heights = <Object, double>{};
    void measure(Object id, BoxConstraints constraints) {
      final s = layoutChild(id, constraints);
      widths[id] = s.width;
      heights[id] = s.height;
    }

    void place(Object id, double x) => positionChild(id, Offset(x, (size.height - heights[id]!) / 2));

    // Right side, from the right edge.
    var x = size.width;
    for (var i = rightCount - 1; i >= 0; i--) {
      final id = ('r', i);
      measure(id, loose);
      x = _clear(x - widths[id]!, widths[id]!, forward: false);
      place(id, x);
      x -= gap;
    }
    final limit = x; // left items end before this

    // Left side, from the left edge.
    for (var i = 0; i < leftCount; i++) {
      if (i != flexIndex) measure(('l', i), loose);
    }
    var cursor = 0.0;
    for (var i = 0; i < leftCount; i++) {
      final id = ('l', i);
      if (i == flexIndex) {
        var rest = 0.0;
        for (var j = i + 1; j < leftCount; j++) {
          rest += widths[('l', j)]! + gap;
        }
        final start = _flexibleStart(cursor, limit, rest);
        measure(id, BoxConstraints(maxWidth: math.max(flexMin, start.$2), maxHeight: size.height));
        cursor = start.$1;
      }
      cursor = _clear(cursor, widths[id]!, forward: true);
      place(id, cursor);
      cursor += widths[id]! + gap;
    }
  }

  /// Where the flexible item starts and how wide it may be, with [rest] (the items after it) still fitting
  /// between it and [limit]: before the hole, or after it, whichever leaves it more room.
  (double, double) _flexibleStart(double cursor, double limit, double rest) {
    final h = hole;
    if (h == null || h.$1 >= limit || h.$2 <= cursor) return (cursor, limit - cursor - rest);
    final beforeHole = h.$1 - gap - cursor; // room before the hole
    final afterHole = limit - (h.$2 + gap); // room after it
    final options = <(double, double)>[
      // the flexible item before the hole, the rest after it
      if (rest <= afterHole + gap) (cursor, beforeHole),
      // all of it after the hole
      (math.max(cursor, h.$2 + gap), afterHole - rest),
      // all of it before the hole
      (cursor, beforeHole - rest),
    ];
    return options.reduce((a, b) => b.$2 > a.$2 ? b : a);
  }

  @override
  bool shouldRelayout(_HoleRowDelegate old) =>
      old.leftCount != leftCount ||
      old.rightCount != rightCount ||
      old.flexIndex != flexIndex ||
      old.flexMin != flexMin ||
      old.hole != hole ||
      old.gap != gap;
}
