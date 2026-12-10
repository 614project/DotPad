@TestOn('linux || mac-os')
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dotpad/platform/runtime_installer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Serves the files in [dir], with Range support; counts requests.
class _Server {
  _Server(this.dir);

  final Directory dir;
  late HttpServer _http;
  int requests = 0;
  final ranges = <String>[];

  Future<void> start() async {
    _http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _http.listen((request) async {
      requests++;
      final file = File(p.join(dir.path, request.uri.pathSegments.last));
      final bytes = await file.readAsBytes();
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null) {
        ranges.add(range);
        final start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)![1]!);
        request.response.statusCode = HttpStatus.partialContent;
        request.response.add(bytes.sublist(start));
      } else {
        request.response.add(bytes);
      }
      await request.response.close();
    });
  }

  String url(String name) => 'http://127.0.0.1:${_http.port}/$name';

  Future<void> close() => _http.close(force: true);
}

Future<Map<String, Object>> _archive(_Server server, String name, String format, Map<String, String> map) async {
  final file = File(p.join(server.dir.path, name));
  return {
    'url': server.url(name),
    'sha256': sha256.convert(await file.readAsBytes()).toString(),
    'size': await file.length(),
    'format': format,
    'map': map,
  };
}

void main() {
  late Directory temp;
  late _Server server;
  late RuntimeManifest manifest;
  final longName = 'shared/Microsoft.AspNetCore.App/11.0.0/${'Very.Long.Assembly.Name.' * 4}dll';

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('dotpad_runtime_');
    // A runtime tarball like Microsoft's: ./-prefixed paths, an executable, a name longer than 100 characters.
    final src = Directory(p.join(temp.path, 'src'))..createSync();
    File(p.join(src.path, 'dotnet'))
      ..writeAsStringSync('#!/bin/sh\n')
      ..setLastModifiedSync(DateTime(2026));
    await Process.run('chmod', ['+x', p.join(src.path, 'dotnet')]);
    File(p.join(src.path, longName))
      ..createSync(recursive: true)
      ..writeAsStringSync('long' * 1000);
    File(p.join(src.path, 'shared/Microsoft.NETCore.App/11.0.0/System.Runtime.dll'))
      ..createSync(recursive: true)
      ..writeAsStringSync('runtime');
    final files = Directory(p.join(temp.path, 'files'))..createSync();
    final tar = await Process.run('tar', ['-czf', p.join(files.path, 'runtime.tar.gz'), '-C', src.path, '.']);
    expect(tar.exitCode, 0, reason: '${tar.stderr}');
    // A package like a .nupkg: deflated and stored entries, some outside the mapped folder.
    final zip = await Process.run('python3', [
      '-c',
      '''
import zipfile, sys
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("ref/net11.0/System.Runtime.dll", "ref" * 5000, zipfile.ZIP_DEFLATED)
    z.writestr("ref/net11.0/System.Runtime.xml", "<doc/>", zipfile.ZIP_STORED)
    z.writestr("ref/net11.0/skip.txt", "no")
    z.writestr("data/FrameworkList.xml", "<list/>")
''',
      p.join(files.path, 'ref.nupkg'),
    ]);
    expect(zip.exitCode, 0, reason: '${zip.stderr}');

    server = _Server(files);
    await server.start();
    manifest = RuntimeManifest.fromJson({
      'version': '11.0.0',
      'archives': [
        await _archive(server, 'runtime.tar.gz', 'tar.gz', {'': ''}),
        {
          ...await _archive(server, 'ref.nupkg', 'zip', {'ref/': 'packs/Microsoft.NETCore.App.Ref/11.0.0/ref/'}),
          'exclude': ['ref/net11.0/skip.txt'],
        },
      ],
    });
  });

  tearDown(() async {
    await server.close();
    await temp.delete(recursive: true);
  });

  test('downloads, checks and unpacks once', () async {
    final root = p.join(temp.path, 'dotnet');
    final installer = RuntimeInstaller(manifest, root);
    final progress = <double?>[];
    await installer.ensure((_, f) => progress.add(f));

    expect(File(p.join(root, 'dotnet')).readAsStringSync(), '#!/bin/sh\n');
    expect(File(p.join(root, 'dotnet')).statSync().mode & 0x49, isNot(0), reason: 'executable');
    expect(File(p.join(root, longName)).readAsStringSync(), 'long' * 1000);
    expect(File(p.join(root, 'shared/Microsoft.NETCore.App/11.0.0/System.Runtime.dll')).readAsStringSync(), 'runtime');
    final ref = p.join(root, 'packs/Microsoft.NETCore.App.Ref/11.0.0/ref/net11.0');
    expect(File(p.join(ref, 'System.Runtime.dll')).readAsStringSync(), 'ref' * 5000);
    expect(File(p.join(ref, 'System.Runtime.xml')).readAsStringSync(), '<doc/>');
    expect(File(p.join(ref, 'skip.txt')).existsSync(), isFalse);
    expect(Directory(p.join(root, 'data')).existsSync(), isFalse);
    expect(progress.whereType<double>().last, 1.0);
    expect(Directory('$root.download').existsSync(), isFalse);
    expect(Directory('$root.tmp').existsSync(), isFalse);

    final requests = server.requests;
    expect(await installer.isInstalled, isTrue);
    await RuntimeInstaller(manifest, root).ensure((_, _) {});
    expect(server.requests, requests, reason: 'an installed runtime is not downloaded again');
  });

  test('resumes an interrupted download', () async {
    final root = p.join(temp.path, 'dotnet');
    final archive = manifest.archives.first;
    final whole = File(p.join(server.dir.path, 'runtime.tar.gz')).readAsBytesSync();
    Directory('$root.download').createSync();
    File(p.join('$root.download', '${archive.sha256}.tar.gz.part')).writeAsBytesSync(whole.sublist(0, 100));
    await RuntimeInstaller(manifest, root).ensure((_, _) {});
    expect(server.ranges, ['bytes=100-']);
    expect(File(p.join(root, 'dotnet')).existsSync(), isTrue);
  });

  test('refuses a file whose hash does not match', () async {
    final root = p.join(temp.path, 'dotnet');
    final bad = RuntimeManifest.fromJson({
      'version': '11.0.0',
      'archives': [
        {
          ...await _archive(server, 'ref.nupkg', 'zip', {'ref/': ''}),
          'sha256': '0' * 64,
        },
      ],
    });
    await expectLater(RuntimeInstaller(bad, root).ensure((_, _) {}), throwsA(anything));
    expect(Directory(root).existsSync(), isFalse);
  });

  test('takes over a finished install of the same runtime', () async {
    final root = p.join(temp.path, 'dotnet');
    for (final dir in ['', 'packs/Microsoft.NETCore.App.Ref/11.0.0/ref']) {
      File(p.join(root, dir, 'x')).createSync(recursive: true);
    }
    File(p.join(root, '.stamp')).writeAsStringSync('arm64-v8a 12345'); // an older app version's stamp
    await RuntimeInstaller(manifest, root).ensure((_, _) {});
    expect(server.requests, 0);
    expect(File(p.join(root, '.stamp')).readAsStringSync(), manifest.stamp);
  });

  test('maps archive paths', () {
    final a = RuntimeArchive(
      url: '',
      sha256: '',
      size: 0,
      format: 'zip',
      map: {
        'rt/native/': 'shared/fx/',
        'rt/native/libhostfxr.so': 'host/fxr/1/libhostfxr.so',
        'rt/lib/net11.0/': 'shared/fx/',
      },
      exclude: {'rt/native/libmscordbi.so'},
    );
    expect(a.target('rt/native/libcoreclr.so'), 'shared/fx/libcoreclr.so');
    expect(a.target('rt/native/libhostfxr.so'), 'host/fxr/1/libhostfxr.so');
    expect(a.target('rt/lib/net11.0/System.dll'), 'shared/fx/System.dll');
    expect(a.target('rt/native/libmscordbi.so'), isNull);
    expect(a.target('other/file'), isNull);
  });
}
