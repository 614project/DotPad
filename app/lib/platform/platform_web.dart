import 'package:shared_preferences/shared_preferences.dart';

import '../services/project_store.dart';

Future<ProjectStore> createProjectStore(SharedPreferences prefs) async => PrefsProjectStore(prefs);

/// Browsers cannot host the compiler; the page talks to the server it came from.
bool get canHostLocalServer => false;

bool get isMobilePlatform => false;

Future<Uri> startLocalServer(
  void Function(String line) log, {
  void Function(String message, double? fraction)? progress,
}) => Future.error(UnsupportedError('The embedded compiler is not available in the browser.'));

Future<void> stopLocalServer() async {}

Future<void> revealInFileManager(String path) async {}

/// Same-origin server URL when served by DotPad.Server.
Uri? get defaultServerUri {
  final base = Uri.base;
  if (base.scheme != 'http' && base.scheme != 'https') return null;
  return Uri(
    scheme: base.scheme,
    host: base.host,
    port: base.port,
    path: base.path.endsWith('/') ? base.path.substring(0, base.path.length - 1) : '',
  );
}
