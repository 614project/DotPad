import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/language.dart';
import '../core/project.dart';
import '../services/project_store.dart';
import 'runtime_installer.dart';

Future<ProjectStore> createProjectStore(SharedPreferences prefs) async {
  final override = Platform.environment['DOTPAD_PROJECTS'];
  final Directory dir;
  if (override != null && override.isNotEmpty) {
    dir = Directory(override);
  } else {
    dir = Directory(p.join(await _documentsPath(), 'DotPad'));
  }
  await dir.create(recursive: true);
  return FileProjectStore(dir);
}

/// The documents folder, or a fallback when the system has none (a Linux desktop without XDG user folders):
/// the app must start either way.
Future<String> _documentsPath() async {
  try {
    return (await getApplicationDocumentsDirectory()).path;
  } catch (_) {
    final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (home != null && home.isNotEmpty) return p.join(home, 'Documents');
    return (await getApplicationSupportDirectory()).path;
  }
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
    // Read the files in parallel: with many projects this is most of the start-up time.
    Future<Project?> read(File e, Language lang) async {
      try {
        final (code, modified) = await (e.readAsString(), e.lastModified()).wait;
        final project = Project(
          name: p.basenameWithoutExtension(e.path),
          language: lang,
          code: code,
          modified: modified,
        );
        project.applyMeta(_meta[project.fileName] as Map<String, dynamic>?);
        return project;
      } catch (_) {
        return null; // not UTF-8 or unreadable: skip
      }
    }

    final reads = <Future<Project?>>[];
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final lang = Language.fromExtension(p.extension(e.path));
      if (lang != null) reads.add(read(e, lang));
    }
    final projects = [for (final project in await Future.wait(reads)) ?project];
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

/// Desktop apps run DotPad.Server on an installed .NET 11, or download one; the Android app downloads the .NET
/// runtime for arm64 and x86_64 devices.
bool get canHostLocalServer => Platform.isWindows || Platform.isLinux || Platform.isMacOS || Platform.isAndroid;

bool get isMobilePlatform => Platform.isAndroid || Platform.isIOS;

Uri? get defaultServerUri => null;

Process? _server;

/// Starts DotPad.Server on the local .NET and returns its base URL. A first start may download .NET first;
/// [progress] follows that.
Future<Uri> startLocalServer(void Function(String line) log, {RuntimeProgress? progress}) async {
  final report = progress ?? (_, _) {};
  final layout = Platform.isAndroid ? await _androidServer(report) : await _desktopServer(log, report);
  if (layout == null) {
    throw StateError('이 기기에서는 .NET 을 실행할 수 없습니다 (64비트 ARM · x86_64 기기만 지원). 설정에서 원격 DotPad 서버를 지정하세요.');
  }
  report('.NET 시작 중…', null);
  final env = <String, String>{
    ...layout.environment,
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
    [if (layout.exec) 'exec', layout.dll, '--desktop', '--parent-pid', '$pid'],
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
  _ServerLayout(this.host, this.dll, this.root, {this.exec = false, this.environment = const {}});
  final String host;
  final String dll;
  final String? root;

  /// The host is DotPad's Android host, which takes `exec <app.dll>` like the dotnet muxer.
  final bool exec;
  final Map<String, String> environment;
}

/// Installs [manifest] into [root] unless it is there, turning failures into a message for the user.
Future<void> _ensureRuntime(RuntimeManifest manifest, String root, RuntimeProgress progress) async {
  try {
    await RuntimeInstaller(manifest, root).ensure(progress);
  } on SocketException catch (e) {
    throw StateError('.NET ${manifest.version} 을 내려받지 못했습니다 (${e.message}). 인터넷 연결을 확인하고 다시 시도하세요.');
  } on HttpException catch (e) {
    throw StateError('.NET ${manifest.version} 을 내려받지 못했습니다 (${e.message}). 잠시 뒤 다시 시도하세요.');
  } on TimeoutException {
    throw StateError('.NET ${manifest.version} 을 내려받는 중 연결이 끊겼습니다. 다시 시도하면 이어서 받습니다.');
  }
}

const _runtimeChannel = MethodChannel('dotpad/runtime');

/// Unpacks the server on first start of each app version (MainActivity.kt) and downloads the .NET runtime it runs
/// on the first time (kept across app updates).
Future<_ServerLayout?> _androidServer(RuntimeProgress progress) async {
  final info = await _runtimeChannel.invokeMapMethod<String, String>('prepare');
  if (info == null) return null;
  final manifest = RuntimeManifest.parse(info['manifest']!);
  final root = info['dotnetRoot']!;
  await _ensureRuntime(manifest, root, progress);
  // Versions that shipped the runtime kept the server inside it.
  final legacyServer = Directory(p.join(root, 'server'));
  if (await legacyServer.exists()) await legacyServer.delete(recursive: true);
  final host = info['host']!;
  final framework = p.join(root, 'shared', 'Microsoft.NETCore.App', manifest.version);
  return _ServerLayout(
    host,
    info['server']!,
    root,
    exec: true,
    environment: {
      'DOTPAD_DOTNET_HOST': host,
      // OpenSSL (libssl.so / libcrypto.so) ships in the app's native library folder.
      'LD_LIBRARY_PATH': '$framework:${info['libraryDir']}',
      'TMPDIR': info['tmp']!,
      'HOME': info['home']!,
      'DOTNET_SYSTEM_GLOBALIZATION_INVARIANT': '1',
    },
  );
}

String get _dotnetExe => Platform.isWindows ? 'dotnet.exe' : 'dotnet';

/// The server comes with the app; .NET is an installed one when it fits, else one the app downloads.
Future<_ServerLayout> _desktopServer(void Function(String line) log, RuntimeProgress progress) async {
  final (dll, bundledDotnet) =
      _findServerDll() ?? (throw StateError('DotPad 서버를 찾을 수 없습니다. (server/ 폴더가 앱과 함께 있어야 합니다)'));
  final needs = _requiredFrameworks(dll);
  final installed = findDotnet(needs, preferred: [?Platform.environment['DOTPAD_DOTNET_ROOT'], ?bundledDotnet]);
  if (installed != null) {
    log('.NET: $installed');
    return _ServerLayout(p.join(installed, _dotnetExe), dll, installed);
  }
  final manifestFile = File(p.join(p.dirname(dll), 'dotnet-runtime.json'));
  if (!await manifestFile.exists()) {
    throw StateError('.NET ${needs.values.firstOrNull ?? ''} 을 찾을 수 없습니다. .NET SDK 를 설치하거나 DOTNET_ROOT 를 지정하세요.');
  }
  final manifest = RuntimeManifest.parse(await manifestFile.readAsString());
  final root = p.join((await getApplicationSupportDirectory()).path, 'dotnet');
  await _ensureRuntime(manifest, root, progress);
  log('.NET: $root');
  return _ServerLayout(p.join(root, _dotnetExe), dll, root);
}

/// DotPad.Server.dll, and the .NET folder shipped next to it, if any.
(String, String?)? _findServerDll() {
  final envDll = Platform.environment['DOTPAD_SERVER'];
  // 1. Bundled next to the executable (Windows/Linux) or in the app's Resources (macOS).
  final exeDir = p.dirname(Platform.resolvedExecutable);
  for (final dir in [exeDir, p.normalize(p.join(exeDir, '..', 'Resources')), p.join(exeDir, 'data')]) {
    final dll = envDll ?? p.join(dir, 'server', 'DotPad.Server.dll');
    if (File(dll).existsSync()) {
      final bundled = p.join(dir, 'dotnet');
      return (dll, File(p.join(bundled, _dotnetExe)).existsSync() ? bundled : null);
    }
  }
  if (envDll != null) return null;
  // 2. Development checkout: the server built from ../server.
  for (var dir = Directory.current.absolute; ; dir = dir.parent) {
    for (final config in ['Release', 'Debug']) {
      final candidate = p.join(dir.path, 'server', 'DotPad.Server', 'bin', config, 'net11.0', 'DotPad.Server.dll');
      if (File(candidate).existsSync()) return (candidate, null);
    }
    if (dir.parent.path == dir.path) return null;
  }
}

/// The shared frameworks (name → version) the server's runtimeconfig.json asks for.
Map<String, String> _requiredFrameworks(String dll) {
  try {
    final config = jsonDecode(File(p.setExtension(dll, '.runtimeconfig.json')).readAsStringSync()) as Map;
    final options = config['runtimeOptions'] as Map;
    final list = [?options['framework'], ...?(options['frameworks'] as List?)];
    return {for (final f in list.cast<Map>()) f['name'] as String: f['version'] as String};
  } catch (_) {
    return const {'Microsoft.NETCore.App': '11.0.0', 'Microsoft.AspNetCore.App': '11.0.0'};
  }
}

/// A .NET installation on this machine that has every framework in [needs] (same major.minor, same or later
/// patch). One with the matching SDK wins, since Native AOT needs it. [preferred] folders are tried first.
String? findDotnet(Map<String, String> needs, {List<String> preferred = const []}) {
  final candidates = <String>[...preferred];
  void add(String? dir) {
    if (dir != null && dir.isNotEmpty) candidates.add(p.normalize(dir));
  }

  final env = Platform.environment;
  add(env['DOTNET_ROOT']);
  for (final dir in (env['PATH'] ?? '').split(Platform.isWindows ? ';' : ':')) {
    final exe = File(p.join(dir, _dotnetExe));
    if (dir.isNotEmpty && exe.existsSync()) {
      try {
        add(p.dirname(exe.resolveSymbolicLinksSync())); // /usr/bin/dotnet → /usr/lib/dotnet/dotnet
      } catch (_) {}
    }
  }
  final home = env['HOME'] ?? env['USERPROFILE'] ?? '';
  if (Platform.isWindows) {
    add(env['ProgramFiles'] == null ? null : p.join(env['ProgramFiles']!, 'dotnet'));
    add(env['LOCALAPPDATA'] == null ? null : p.join(env['LOCALAPPDATA']!, 'Microsoft', 'dotnet'));
  } else {
    for (final file in ['/etc/dotnet/install_location', '/etc/dotnet/install_location_${_archName()}']) {
      try {
        add(File(file).readAsLinesSync().firstWhere((l) => l.trim().isNotEmpty).trim());
      } catch (_) {}
    }
    if (Platform.isMacOS) {
      add('/usr/local/share/dotnet');
      add('/opt/homebrew/opt/dotnet/libexec');
      add('/usr/local/opt/dotnet/libexec');
    } else {
      for (final dir in [
        '/usr/share/dotnet',
        '/usr/lib/dotnet',
        '/usr/lib64/dotnet',
        '/usr/local/share/dotnet',
        '/opt/dotnet',
      ]) {
        add(dir);
      }
    }
  }
  if (home.isNotEmpty) add(p.join(home, '.dotnet'));

  final major = needs.values.firstOrNull?.split('.').first;
  String? fallback;
  for (final root in candidates.toSet()) {
    if (!File(p.join(root, _dotnetExe)).existsSync()) continue;
    if (!needs.entries.every((need) => _hasFramework(root, need.key, need.value))) continue;
    if (major != null && _hasSdk(root, major)) return root;
    fallback ??= root;
  }
  return fallback;
}

String _archName() => switch (Abi.current()) {
  Abi.linuxArm64 || Abi.macosArm64 => 'arm64',
  _ => 'x64',
};

bool _hasFramework(String root, String name, String version) {
  final want = _versionParts(version);
  if (want == null) return false;
  try {
    return Directory(p.join(root, 'shared', name)).listSync().any((e) {
      final have = _versionParts(p.basename(e.path));
      return e is Directory &&
          have != null &&
          have.$1 == want.$1 &&
          have.$2 == want.$2 &&
          have.$3 >= want.$3 &&
          File(p.join(e.path, '$name.deps.json')).existsSync();
    });
  } catch (_) {
    return false;
  }
}

bool _hasSdk(String root, String major) {
  try {
    return Directory(p.join(root, 'sdk')).listSync().any((e) => p.basename(e.path).startsWith('$major.'));
  } catch (_) {
    return false;
  }
}

/// 11.0.2 → (11, 0, 2); prereleases (11.0.0-rc.1) count as their release.
(int, int, int)? _versionParts(String version) {
  final m = RegExp(r'^(\d+)\.(\d+)\.(\d+)').firstMatch(version);
  if (m == null) return null;
  return (int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}
