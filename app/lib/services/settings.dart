import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/camera_hole.dart';
import '../core/snippets.dart';

/// Where DotPad gets its compiler from.
enum ServerMode {
  /// Desktop: the embedded server. Web: the server that served the page.
  auto,

  /// A DotPad server at [AppSettings.serverUrl].
  remote,
}

class AppSettings extends ChangeNotifier {
  AppSettings(this._prefs);

  final SharedPreferences _prefs;

  static Future<AppSettings> load() async => AppSettings(await SharedPreferences.getInstance());

  ServerMode get serverMode => ServerMode.values.asNameMap()[_prefs.getString('serverMode')] ?? ServerMode.auto;
  set serverMode(ServerMode v) => _set('serverMode', v.name);

  String get serverUrl => _prefs.getString('serverUrl') ?? '';
  set serverUrl(String v) => _set('serverUrl', v.trim());

  String get token => _prefs.getString('token') ?? '';
  set token(String v) => _set('token', v.trim());

  double get editorFontSize => _prefs.getDouble('editorFontSize') ?? 15;
  set editorFontSize(double v) => _set('editorFontSize', v.clamp(9, 32).toDouble());

  double get consoleFontSize => _prefs.getDouble('consoleFontSize') ?? 14;
  set consoleFontSize(double v) => _set('consoleFontSize', v.clamp(9, 32).toDouble());

  ThemeMode get themeMode => ThemeMode.values.asNameMap()[_prefs.getString('themeMode')] ?? ThemeMode.dark;
  set themeMode(ThemeMode v) => _set('themeMode', v.name);

  bool get wordWrap => _prefs.getBool('wordWrap') ?? false;
  set wordWrap(bool v) => _set('wordWrap', v);

  bool get autoCompletion => _prefs.getBool('autoCompletion') ?? true;
  set autoCompletion(bool v) => _set('autoCompletion', v);

  /// Enter also accepts the selected completion (Tab always does). Off by default: Enter starts a new line.
  bool get enterAcceptsCompletion => _prefs.getBool('enterAcceptsCompletion') ?? false;
  set enterAcceptsCompletion(bool v) => _set('enterAcceptsCompletion', v);

  /// Desktop: the app draws into the title bar (Linux: from the next start).
  bool get extendTitleBar => _prefs.getBool('extendTitleBar') ?? true;
  set extendTitleBar(bool v) => _set('extendTitleBar', v);

  /// Android: the status bar is hidden and the app uses the whole screen.
  bool get fullScreen => _prefs.getBool('fullScreen') ?? true;
  set fullScreen(bool v) => _set('fullScreen', v);

  /// Where the front camera cuts into the screen, so that the top bar keeps it clear (Android full screen).
  CameraHole get cameraHole => CameraHole.parse(_prefs.getString('cameraHole'));
  set cameraHole(CameraHole v) => _set('cameraHole', v.name);

  bool get liveDiagnostics => _prefs.getBool('liveDiagnostics') ?? true;
  set liveDiagnostics(bool v) => _set('liveDiagnostics', v);

  String? get lastProject => _prefs.getString('lastProject');
  set lastProject(String? v) => v == null ? _prefs.remove('lastProject') : _prefs.setString('lastProject', v);

  double get sidebarWidth => _prefs.getDouble('sidebarWidth') ?? 240;
  set sidebarWidth(double v) => _prefs.setDouble('sidebarWidth', v);

  double get panelFraction => _prefs.getDouble('panelFraction') ?? 0.34;
  set panelFraction(double v) => _prefs.setDouble('panelFraction', v);

  bool get sidebarVisible => _prefs.getBool('sidebarVisible') ?? true;
  set sidebarVisible(bool v) => _set('sidebarVisible', v);

  /// Snippets the user registered (Settings → 코드 조각).
  List<Snippet> get snippets => _snippets ??= _loadSnippets();
  List<Snippet>? _snippets;

  List<Snippet> _loadSnippets() {
    final raw = _prefs.getString('snippets');
    if (raw == null) return const [];
    try {
      return [
        for (final j in jsonDecode(raw) as List)
          if (Snippet.fromJson(j) case final Snippet s) s,
      ];
    } catch (_) {
      return const [];
    }
  }

  set snippets(List<Snippet> v) {
    _snippets = List.unmodifiable(v);
    _set('snippets', jsonEncode([for (final s in v) s.toJson()]));
  }

  SharedPreferences get prefs => _prefs;

  void _set(String key, Object value) {
    switch (value) {
      case final String s:
        _prefs.setString(key, s);
      case final bool b:
        _prefs.setBool(key, b);
      case final double d:
        _prefs.setDouble(key, d);
      case final int i:
        _prefs.setInt(key, i);
    }
    notifyListeners();
  }
}
