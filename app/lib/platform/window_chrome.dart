import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The app window's frame: on desktop the content can extend into the title bar (DotPad then draws the
/// window buttons on Windows and Linux, macOS keeps its own), and on Android the status bar can be hidden
/// with the content extended into the space it and the camera cutout leave.
///
/// The desktop side is the "dotpad/window" channel in the runners (windows/runner/flutter_window.cpp,
/// linux/runner/my_application.cc, macos/Runner/MainFlutterWindow.swift).
class WindowChrome extends ChangeNotifier {
  WindowChrome._();

  static final WindowChrome instance = WindowChrome._();

  static const _channel = MethodChannel('dotpad/window');

  static bool get isDesktop =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.macOS);

  static bool get isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// The content reaches the top of the window (desktop: no system title bar).
  bool titleBarHidden = false;

  /// The window is maximized (the maximize button shows "restore").
  bool maximized = false;

  /// Android: the status bar is hidden.
  bool fullScreen = false;

  /// DotPad draws minimize / maximize / close (Windows, Linux).
  bool get drawsWindowButtons => titleBarHidden && defaultTargetPlatform != TargetPlatform.macOS;

  /// Room the macOS traffic lights need at the left of the header.
  double get leadingInset => titleBarHidden && defaultTargetPlatform == TargetPlatform.macOS ? 72 : 0;

  bool _listening = false;
  (bool, bool)? _applied;

  /// Applies the settings. Does not wait for the platform: the window is shown with the first frame.
  void apply({required bool extendIntoTitleBar, required bool fullScreen}) {
    if (_applied == (extendIntoTitleBar, fullScreen)) return;
    _applied = (extendIntoTitleBar, fullScreen);
    if (isDesktop) {
      _listen();
      // Optimistic, so that the first frame already has the right header; the reply confirms it (Linux only
      // changes it at the next start).
      if (titleBarHidden != extendIntoTitleBar) {
        titleBarHidden = extendIntoTitleBar;
        notifyListeners();
      }
      unawaited(
        _invoke<bool>('setTitleBarHidden', extendIntoTitleBar).then((hidden) {
          if (hidden != null && hidden != titleBarHidden) {
            titleBarHidden = hidden;
            notifyListeners();
          }
        }),
      );
      unawaited(_invoke<bool>('isMaximized').then((m) => _setMaximized(m ?? false)));
    } else if (isAndroid) {
      _setFullScreen(fullScreen);
    }
  }

  void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'maximized') _setMaximized(call.arguments == true);
      return null;
    });
  }

  void _setMaximized(bool value) {
    if (maximized == value) return;
    maximized = value;
    notifyListeners();
  }

  Timer? _rehide;

  void _setFullScreen(bool value) {
    fullScreen = value;
    _rehide?.cancel();
    if (value) {
      // The status bar comes back while the user swipes it down; hide it again shortly after.
      SystemChrome.setSystemUIChangeCallback((visible) async {
        _rehide?.cancel();
        if (visible && fullScreen) {
          _rehide = Timer(const Duration(seconds: 3), _hideStatusBar);
        }
      });
      _hideStatusBar();
    } else {
      SystemChrome.setSystemUIChangeCallback(null);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    notifyListeners();
  }

  void _hideStatusBar() {
    if (!fullScreen) return;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: const [SystemUiOverlay.bottom]);
  }

  void startDrag() => _invoke<void>('startDrag');

  /// Resizing from the top edge, which has no system frame once the title bar is gone (Windows).
  void startResizeTop() => _invoke<void>('startResize', 'top');

  void minimize() => _invoke<void>('minimize');

  void toggleMaximize() => _invoke<void>('toggleMaximize');

  void close() => _invoke<void>('close');

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

/// In full screen on Android the app also takes the strips the status bar and the camera cutout leave, in every
/// orientation and on tablets alike: Flutter keeps reporting the cutout as padding (at the top in portrait, at a
/// side in landscape) once the status bar is hidden. Dropping it lets every screen (top bar, sidebar, drawer,
/// sheets) reach the edges. The navigation bar's padding stays, so nothing goes under its buttons.
class FullScreenInsets extends StatelessWidget {
  const FullScreenInsets({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final chrome = WindowChrome.instance;
    return ListenableBuilder(
      listenable: chrome,
      builder: (context, child) {
        if (!WindowChrome.isAndroid || !chrome.fullScreen) return child!;
        final data = MediaQuery.of(context);
        return MediaQuery(data: withoutCutout(data), child: child!);
      },
      child: child,
    );
  }

  /// [data] without the top padding and without the cutout's padding at the other edges.
  @visibleForTesting
  static MediaQueryData withoutCutout(MediaQueryData data) {
    final size = data.size;
    var left = 0.0, right = 0.0, bottom = 0.0;
    for (final f in data.displayFeatures) {
      if (f.type != DisplayFeatureType.cutout) continue;
      final b = f.bounds;
      if (b.left <= 1) left = math.max(left, b.right);
      if (b.right >= size.width - 1) right = math.max(right, size.width - b.left);
      if (b.bottom >= size.height - 1) bottom = math.max(bottom, size.height - b.top);
    }
    // Padding no deeper than the cutout (with a little slack for the system's rounding) is the cutout's alone;
    // deeper padding there is the navigation bar's and stays.
    double strip(double padding, double cutout) => cutout > 0 && padding <= cutout + 8 ? 0 : padding;
    EdgeInsets fix(EdgeInsets e) =>
        EdgeInsets.fromLTRB(strip(e.left, left), 0, strip(e.right, right), strip(e.bottom, bottom));
    return data.copyWith(padding: fix(data.padding), viewPadding: fix(data.viewPadding));
  }
}
