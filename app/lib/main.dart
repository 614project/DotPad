import 'dart:async';

import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';

import 'platform/platform.dart' as platform;
import 'platform/window_chrome.dart';
import 'services/connection.dart';
import 'services/settings.dart';
import 'services/workspace.dart';
import 'ui/home_page.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await AppSettings.load();
  void applyChrome() =>
      WindowChrome.instance.apply(extendIntoTitleBar: settings.extendTitleBar, fullScreen: settings.fullScreen);
  applyChrome();
  settings.addListener(applyChrome);

  // Start the embedded compiler before anything else: it boots while the UI builds.
  final connection = ServerConnection(settings)..prestart();
  final store = await platform.createProjectStore(settings.prefs);
  final workspace = Workspace(settings, connection, store);

  runApp(DotPadApp(settings: settings, connection: connection, workspace: workspace));
  unawaited(workspace.load());
  unawaited(connection.connect());
}

class DotPadApp extends StatefulWidget {
  const DotPadApp({super.key, required this.settings, required this.connection, required this.workspace});

  final AppSettings settings;
  final ServerConnection connection;
  final Workspace workspace;

  @override
  State<DotPadApp> createState() => _DotPadAppState();
}

class _DotPadAppState extends State<DotPadApp> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onPause: widget.workspace.saveAll,
      onHide: widget.workspace.saveAll,
      onExitRequested: () async {
        await widget.workspace.saveAll();
        await platform.stopLocalServer();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.settings,
      builder: (context, _) => MaterialApp(
        title: 'DotPad',
        debugShowCheckedModeBanner: false,
        themeMode: widget.settings.themeMode,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        builder: (context, child) => FullScreenInsets(child: child!),
        home: HomePage(settings: widget.settings, connection: widget.connection, workspace: widget.workspace),
      ),
    );
  }
}
