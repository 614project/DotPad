import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/language.dart';
import '../core/project.dart';
import '../services/project_store.dart';

Future<ProjectStore> createProjectStore(SharedPreferences prefs) async {
  final override = Platform.environment['DOTPAD_PROJECTS'];
  final Directory dir;
  if (override != null && override.isNotEmpty) {
    dir = Directory(override);
  } else {
    final docs = await getApplicationDocumentsDirectory();
    dir = Directory(p.join(docs.path, 'DotPad'));
  }
  await dir.create(recursive: true);
  return FileProjectStore(dir);
}

/// Each project is `<name>.<ext>` in [dir]; per-project settings live in `.dotpad.json`.
class FileProjectStore implements ProjectStore {
  FileProjectStore(this.dir);

  final Directory dir;
  Map<String, dynamic> _meta = {};

  File get _metaFile => File(p.join(dir.path, '.dotpad.json'));

  @override
  String get location => dir.path;

  @override
  Future<List<Project>> loadAll() async {
    try {
      _meta = jsonDecode(await _metaFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      _meta = {};
    }
    final projects = <Project>[];
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final lang = Language.fromExtension(p.extension(e.path));
      if (lang == null) continue;
      try {
        final project = Project(
          name: p.basenameWithoutExtension(e.path),
          language: lang,
          code: await e.readAsString(),
          modified: await e.lastModified(),
        );
        project.applyMeta(_meta[project.fileName] as Map<String, dynamic>?);
        projects.add(project);
      } catch (_) {
        // Not UTF-8 or unreadable: skip.
      }
    }
    return projects;
  }

  File _file(Project p0) => File(p.join(dir.path, p0.fileName));

  @override
  Future<void> saveCode(Project project) async {
    final f = _file(project);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(project.code, flush: true);
    await tmp.rename(f.path);
  }

  Timer? _metaTimer;

  @override
  Future<void> saveMeta(Project project) async {
    _meta[project.fileName] = project.metaToJson();
    _metaTimer?.cancel();
    _metaTimer = Timer(const Duration(milliseconds: 300), () {
      _metaFile.writeAsString(const JsonEncoder.withIndent('  ').convert(_meta)).ignore();
    });
  }

  @override
  Future<void> delete(Project project) async {
    final f = _file(project);
    if (await f.exists()) await f.delete();
    _meta.remove(project.fileName);
    await _metaFile.writeAsString(const JsonEncoder.withIndent('  ').convert(_meta));
  }

  @override
  Future<void> rename(Project project, String newName) async {
    final old = _file(project);
    final oldKey = project.fileName;
    project.name = newName;
    if (await old.exists()) await old.rename(_file(project).path);
    _meta.remove(oldKey);
    await saveMeta(project);
  }
}

bool get canHostLocalServer => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

bool get isMobilePlatform => Platform.isAndroid || Platform.isIOS;

Uri? get defaultServerUri => null;

Process? _server;

/// Starts the embedded DotPad.Server (bundled .NET SDK + server assembly) and returns its base URL.
Future<Uri> startLocalServer(void Function(String line) log) async {
  final layout = _findServer();
  if (layout == null) {
    throw StateError('내장 .NET SDK 를 찾을 수 없습니다. (dotnet/ 및 server/ 폴더가 앱과 함께 있어야 합니다)');
  }
  final env = <String, String>{
    'DOTNET_CLI_TELEMETRY_OPTOUT': '1',
    'DOTNET_NOLOGO': '1',
    'DOTNET_SKIP_FIRST_TIME_EXPERIENCE': '1',
    'DOTNET_TieredPGO': '1',
    'DOTNET_TC_QuickJitForLoops': '1',
    'DOTNET_ReadyToRun': '1',
    if (layout.root != null) 'DOTNET_ROOT': layout.root!,
    if (layout.root != null) 'DOTNET_MULTILEVEL_LOOKUP': '0',
  };
  final process = await Process.start(
    layout.host,
    [layout.dll, '--desktop', '--parent-pid', '$pid'],
    environment: env,
    workingDirectory: p.dirname(layout.dll),
  );
  _server = process;
  final completer = Completer<Uri>();
  process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
    log(line);
    const marker = 'DOTPAD_LISTENING ';
    if (!completer.isCompleted && line.startsWith(marker)) {
      completer.complete(Uri.parse(line.substring(marker.length).trim()));
    }
  });
  process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(log);
  process.exitCode.then((code) {
    if (!completer.isCompleted) completer.completeError(StateError('내장 서버가 종료되었습니다 (코드 $code).'));
  });
  return completer.future.timeout(const Duration(seconds: 60));
}

Future<void> stopLocalServer() async {
  _server?.kill();
  _server = null;
}

Future<void> revealInFileManager(String path) async {
  if (Platform.isWindows) {
    await Process.run('explorer', [path]);
  } else if (Platform.isMacOS) {
    await Process.run('open', [path]);
  } else if (Platform.isLinux) {
    await Process.run('xdg-open', [path]);
  }
}

class _ServerLayout {
  _ServerLayout(this.host, this.dll, this.root);
  final String host;
  final String dll;
  final String? root;
}

_ServerLayout? _findServer() {
  final exe = Platform.isWindows ? 'dotnet.exe' : 'dotnet';
  final envDll = Platform.environment['DOTPAD_SERVER'];
  final envRoot = Platform.environment['DOTPAD_DOTNET_ROOT'];

  // 1. Bundled next to the executable (Windows/Linux) or in the app's Resources (macOS).
  final exeDir = p.dirname(Platform.resolvedExecutable);
  final bundleDirs = [exeDir, p.normalize(p.join(exeDir, '..', 'Resources')), p.join(exeDir, 'data')];
  for (final dir in bundleDirs) {
    final host = p.join(dir, 'dotnet', exe);
    final dll = envDll ?? p.join(dir, 'server', 'DotPad.Server.dll');
    if (File(host).existsSync() && File(dll).existsSync()) return _ServerLayout(host, dll, p.join(dir, 'dotnet'));
  }

  // 2. Development checkout: server built from ../server, dotnet from DOTPAD_DOTNET_ROOT, DOTNET_ROOT or PATH.
  String? dll = envDll;
  if (dll == null) {
    for (var dir = Directory.current.absolute; ; dir = dir.parent) {
      for (final config in ['Release', 'Debug']) {
        final candidate = p.join(dir.path, 'server', 'DotPad.Server', 'bin', config, 'net11.0', 'DotPad.Server.dll');
        if (File(candidate).existsSync()) {
          dll = candidate;
          break;
        }
      }
      if (dll != null || dir.parent.path == dir.path) break;
    }
  }
  if (dll == null) return null;

  for (final root in [envRoot, Platform.environment['DOTNET_ROOT']]) {
    if (root != null && File(p.join(root, exe)).existsSync()) return _ServerLayout(p.join(root, exe), dll, root);
  }
  final pathDirs = (Platform.environment['PATH'] ?? '').split(Platform.isWindows ? ';' : ':');
  for (final dir in pathDirs) {
    final host = p.join(dir, exe);
    if (dir.isNotEmpty && File(host).existsSync()) return _ServerLayout(host, dll, null);
  }
  return null;
}
