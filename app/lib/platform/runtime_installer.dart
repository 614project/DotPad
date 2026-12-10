import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Progress of a runtime download: what is happening and how far along (0–1, null when unknown).
typedef RuntimeProgress = void Function(String message, double? fraction);

/// The .NET runtime an app build downloads instead of shipping it (scripts/runtime-manifest.py writes it).
class RuntimeManifest {
  RuntimeManifest(this.version, this.archives);

  factory RuntimeManifest.fromJson(Map<String, dynamic> json) => RuntimeManifest(json['version'] as String, [
    for (final a in json['archives'] as List) RuntimeArchive.fromJson(a as Map<String, dynamic>),
  ]);

  static RuntimeManifest parse(String text) => RuntimeManifest.fromJson(jsonDecode(text) as Map<String, dynamic>);

  final String version;
  final List<RuntimeArchive> archives;

  /// Written next to an installed runtime: an install with the same stamp needs no download.
  String get stamp => [version, for (final a in archives) a.sha256].join(' ');

  int get totalBytes => archives.fold(0, (sum, a) => sum + a.size);
}

class RuntimeArchive {
  RuntimeArchive({
    required this.url,
    required this.sha256,
    required this.size,
    required this.format,
    required this.map,
    this.exclude = const {},
  });

  factory RuntimeArchive.fromJson(Map<String, dynamic> json) => RuntimeArchive(
    url: json['url'] as String,
    sha256: json['sha256'] as String,
    size: json['size'] as int,
    format: json['format'] as String,
    map: (json['map'] as Map).cast<String, String>(),
    exclude: {...((json['exclude'] as List?) ?? const []).cast<String>()},
  );

  final String url;
  final String sha256;
  final int size;

  /// `zip` or `tar.gz`.
  final String format;

  /// Archive path prefix → path under the runtime folder. Entries outside every prefix are skipped.
  final Map<String, String> map;
  final Set<String> exclude;

  /// Where [entry] goes under the runtime folder, or null to skip it.
  String? target(String entry) {
    if (entry.startsWith('./')) entry = entry.substring(2);
    if (entry.isEmpty || exclude.contains(entry)) return null;
    String? best;
    for (final prefix in map.keys) {
      if (entry.startsWith(prefix) && (best == null || prefix.length > best.length)) best = prefix;
    }
    if (best == null) return null;
    final rest = entry.substring(best.length);
    final mapped = map[best]!;
    // A prefix that names one file maps to a file; a folder prefix keeps the rest of the path.
    return rest.isEmpty ? mapped : '$mapped$rest';
  }
}

/// Installs a [RuntimeManifest] into a folder the app owns, once: later starts (and app updates that keep the
/// same runtime) find it there.
class RuntimeInstaller {
  RuntimeInstaller(this.manifest, this.root);

  final RuntimeManifest manifest;

  /// The .NET folder (DOTNET_ROOT) to install into.
  final String root;

  File get _stampFile => File(p.join(root, '.stamp'));

  /// True when this runtime is already in [root].
  Future<bool> get isInstalled async {
    try {
      return (await _stampFile.readAsString()).trim() == manifest.stamp;
    } catch (_) {
      return false;
    }
  }

  /// Takes over an earlier install of the same runtime (for example from an app version that shipped it in the
  /// package) when every folder and file the manifest maps to is already there.
  Future<bool> adoptExisting() async {
    if (!await _stampFile.exists()) return false; // an install that never finished
    for (final archive in manifest.archives) {
      for (final target in archive.map.values) {
        final path = p.join(root, target);
        final found = target.endsWith('/') || target.isEmpty
            ? await Directory(path).exists() && !await Directory(path).list().isEmpty
            : await File(path).exists();
        if (!found) return false;
      }
    }
    await _stampFile.writeAsString(manifest.stamp);
    return true;
  }

  /// Downloads, checks and unpacks the runtime unless it is installed. The work runs in a background isolate.
  Future<void> ensure(RuntimeProgress progress) async {
    if (await isInstalled || await adoptExisting()) return;
    final port = ReceivePort();
    final sub = port.listen((message) {
      final (String text, double? fraction) = message as (String, double?);
      progress(text, fraction);
    });
    try {
      await Isolate.run(_installTask(manifest, root, port.sendPort));
    } finally {
      await sub.cancel();
      port.close();
    }
  }
}

/// The isolate's work, built apart from [RuntimeInstaller.ensure] so that it captures only what can be sent.
Future<void> Function() _installTask(RuntimeManifest manifest, String root, SendPort send) =>
    () => _install(manifest, root, (text, fraction) => send.send((text, fraction)));

Future<void> _install(RuntimeManifest manifest, String root, RuntimeProgress progress) async {
  final downloads = Directory('$root.download');
  await downloads.create(recursive: true);
  final total = manifest.totalBytes;
  var done = 0;
  final files = <File>[];
  for (final archive in manifest.archives) {
    final file = File(p.join(downloads.path, '${archive.sha256}.${archive.format}'));
    await _download(archive, file, (received) {
      progress('.NET ${manifest.version} 내려받는 중… ${_mb(done + received)} / ${_mb(total)}', (done + received) / total);
    });
    done += archive.size;
    files.add(file);
  }

  progress('.NET ${manifest.version} 설치 중…', null);
  final staging = Directory('$root.tmp');
  if (await staging.exists()) await staging.delete(recursive: true);
  await staging.create(recursive: true);
  final executables = <String>[];
  for (var i = 0; i < files.length; i++) {
    final archive = manifest.archives[i];
    if (archive.format == 'zip') {
      await _extractZip(files[i], archive, staging.path);
    } else {
      await _extractTarGz(files[i], archive, staging.path, executables);
    }
  }
  if (executables.isNotEmpty && !Platform.isWindows) {
    final result = await Process.run('chmod', ['+x', ...executables]);
    if (result.exitCode != 0) throw StateError('chmod: ${result.stderr}');
  }
  await File(p.join(staging.path, '.stamp')).writeAsString(manifest.stamp);

  final target = Directory(root);
  if (await target.exists()) await target.delete(recursive: true);
  await staging.rename(root);
  await downloads.delete(recursive: true);
}

String _mb(int bytes) => '${(bytes / 1048576).toStringAsFixed(0)}MB';

/// Downloads [archive] into [file], resuming an interrupted download, and checks its hash.
Future<void> _download(RuntimeArchive archive, File file, void Function(int received) onProgress) async {
  if (await file.exists() && await file.length() == archive.size && await _sha256(file) == archive.sha256) {
    onProgress(archive.size);
    return;
  }
  final part = File('${file.path}.part');
  var have = await part.exists() ? await part.length() : 0;
  if (have > archive.size) {
    await part.delete();
    have = 0;
  }
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 30)
    ..userAgent = 'DotPad';
  try {
    if (have < archive.size) {
      final request = await client.getUrl(Uri.parse(archive.url));
      if (have > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      final response = await request.close();
      final resumed = response.statusCode == HttpStatus.partialContent;
      if (response.statusCode != HttpStatus.ok && !resumed) {
        throw HttpException('HTTP ${response.statusCode}', uri: Uri.parse(archive.url));
      }
      if (!resumed) have = 0;
      final sink = part.openWrite(mode: resumed ? FileMode.append : FileMode.write);
      var received = have;
      var lastReport = 0;
      try {
        await for (final chunk in response.timeout(const Duration(seconds: 60))) {
          sink.add(chunk);
          received += chunk.length;
          if (received - lastReport >= 256 * 1024) {
            lastReport = received;
            onProgress(received);
          }
        }
      } finally {
        await sink.close();
      }
      onProgress(received);
    }
    if (await part.length() != archive.size || await _sha256(part) != archive.sha256) {
      await part.delete();
      throw StateError('내려받은 파일이 손상되었습니다: ${archive.url}');
    }
    await part.rename(file.path);
  } finally {
    client.close(force: true);
  }
}

Future<String> _sha256(File file) async => (await sha256.bind(file.openRead()).first).toString();

/// The path [entry] maps to under [root], refusing paths that would leave it.
String? _outputPath(RuntimeArchive archive, String entry, String root) {
  final target = archive.target(entry.replaceAll('\\', '/'));
  if (target == null) return null;
  final path = p.normalize(p.join(root, target));
  if (!p.isWithin(root, path)) throw StateError('bad archive entry $entry');
  return path;
}

// --- zip (central directory, stored or deflated entries) ---

Future<void> _extractZip(File file, RuntimeArchive archive, String root) async {
  final raf = await file.open();
  try {
    final length = await raf.length();
    final tailSize = math.min(length, 65536 + 22);
    await raf.setPosition(length - tailSize);
    final tail = await raf.read(tailSize);
    var eocd = -1;
    for (var i = tail.length - 22; i >= 0; i--) {
      if (tail[i] == 0x50 && tail[i + 1] == 0x4b && tail[i + 2] == 0x05 && tail[i + 3] == 0x06) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) throw const FormatException('not a zip file');
    final end = ByteData.sublistView(tail, eocd);
    var count = end.getUint16(10, Endian.little);
    var cdSize = end.getUint32(12, Endian.little);
    var cdOffset = end.getUint32(16, Endian.little);
    if (cdOffset == 0xFFFFFFFF || count == 0xFFFF) {
      // Zip64: the locator just before the end record points at the zip64 end record.
      final locator = ByteData.sublistView(tail, eocd - 20, eocd);
      if (locator.getUint32(0, Endian.little) != 0x07064b50) throw const FormatException('bad zip64 locator');
      await raf.setPosition(locator.getUint64(8, Endian.little));
      final end64 = ByteData.sublistView(await raf.read(56));
      count = end64.getUint64(32, Endian.little);
      cdSize = end64.getUint64(40, Endian.little);
      cdOffset = end64.getUint64(48, Endian.little);
    }
    await raf.setPosition(cdOffset);
    final cd = await raf.read(cdSize);
    final dir = ByteData.sublistView(cd);
    var pos = 0;
    for (var i = 0; i < count; i++) {
      if (dir.getUint32(pos, Endian.little) != 0x02014b50) throw const FormatException('bad zip directory');
      final method = dir.getUint16(pos + 10, Endian.little);
      var compressed = dir.getUint32(pos + 20, Endian.little);
      var size = dir.getUint32(pos + 24, Endian.little);
      final nameLength = dir.getUint16(pos + 28, Endian.little);
      final extraLength = dir.getUint16(pos + 30, Endian.little);
      final commentLength = dir.getUint16(pos + 32, Endian.little);
      var offset = dir.getUint32(pos + 42, Endian.little);
      final name = utf8.decode(cd.sublist(pos + 46, pos + 46 + nameLength), allowMalformed: true);
      // Zip64 sizes and offset live in the extra field when the 32-bit ones are saturated.
      var extra = pos + 46 + nameLength;
      final extraEnd = extra + extraLength;
      while (extra + 4 <= extraEnd) {
        final id = dir.getUint16(extra, Endian.little);
        final len = dir.getUint16(extra + 2, Endian.little);
        if (id == 1) {
          var q = extra + 4;
          if (size == 0xFFFFFFFF) (size, q) = (dir.getUint64(q, Endian.little), q + 8);
          if (compressed == 0xFFFFFFFF) (compressed, q) = (dir.getUint64(q, Endian.little), q + 8);
          if (offset == 0xFFFFFFFF) offset = dir.getUint64(q, Endian.little);
        }
        extra += 4 + len;
      }
      pos = extraEnd + commentLength;

      if (name.endsWith('/')) continue;
      final out = _outputPath(archive, name, root);
      if (out == null) continue;
      await raf.setPosition(offset);
      final local = ByteData.sublistView(await raf.read(30));
      if (local.getUint32(0, Endian.little) != 0x04034b50) throw FormatException('bad zip entry $name');
      await raf.setPosition(offset + 30 + local.getUint16(26, Endian.little) + local.getUint16(28, Endian.little));
      final data = await raf.read(compressed);
      final List<int> bytes = switch (method) {
        0 => data,
        8 => ZLibDecoder(raw: true).convert(data),
        _ => throw FormatException('unsupported zip compression $method in $name'),
      };
      if (bytes.length != size) throw FormatException('bad zip entry $name');
      await File(out).parent.create(recursive: true);
      await File(out).writeAsBytes(bytes, flush: false);
    }
  } finally {
    await raf.close();
  }
}

// --- tar.gz (ustar, GNU long names, pax headers) ---

Future<void> _extractTarGz(File file, RuntimeArchive archive, String root, List<String> executables) async {
  final reader = _ChunkReader(file.openRead().transform(gzip.decoder));
  String? longName;
  String? longLink;
  Map<String, String> pax = const {};
  try {
    while (true) {
      final header = await reader.read(512);
      if (header == null || header.every((b) => b == 0)) break;
      String field(int start, int length) {
        var end = start;
        while (end < start + length && header[end] != 0) {
          end++;
        }
        return utf8.decode(header.sublist(start, end), allowMalformed: true);
      }

      int octal(int start, int length) {
        if (header[start] & 0x80 != 0) {
          // base-256 for large values
          var v = 0;
          for (var i = start + 1; i < start + length; i++) {
            v = (v << 8) | header[i];
          }
          return v;
        }
        final text = field(start, length).trim();
        return text.isEmpty ? 0 : int.parse(text, radix: 8);
      }

      final type = header[156] == 0 ? '0' : String.fromCharCode(header[156]);
      var size = octal(124, 12);
      if (pax['size'] != null) size = int.parse(pax['size']!);
      final mode = octal(100, 8);
      final prefix = field(257, 6).startsWith('ustar') ? field(345, 155) : '';
      final name = longName ?? pax['path'] ?? (prefix.isEmpty ? field(0, 100) : '$prefix/${field(0, 100)}');
      final link = longLink ?? pax['linkpath'] ?? field(157, 100);
      longName = null;
      longLink = null;
      pax = const {};
      final padded = (size + 511) & ~511;

      switch (type) {
        case 'L' || 'K':
          final data = await reader.read(padded) ?? (throw const FormatException('truncated tar'));
          final value = utf8.decode(data.sublist(0, size).takeWhile((b) => b != 0).toList());
          if (type == 'L') {
            longName = value;
          } else {
            longLink = value;
          }
        case 'x':
          final data = await reader.read(padded) ?? (throw const FormatException('truncated tar'));
          pax = _parsePax(utf8.decode(data.sublist(0, size), allowMalformed: true));
        case '0' || '7':
          final out = _outputPath(archive, name, root);
          if (out == null) {
            await reader.skip(padded);
            break;
          }
          await File(out).parent.create(recursive: true);
          final sink = File(out).openWrite();
          var left = size;
          while (left > 0) {
            final chunk = await reader.chunk(left) ?? (throw const FormatException('truncated tar'));
            sink.add(chunk);
            left -= chunk.length;
          }
          await sink.close();
          await reader.skip(padded - size);
          if (mode & 0x49 != 0) executables.add(out);
        case '2':
          final out = _outputPath(archive, name, root);
          await reader.skip(padded);
          if (out != null && !Platform.isWindows) {
            await File(out).parent.create(recursive: true);
            await Link(out).create(link);
          }
        default:
          // folders are created with their files; global pax headers, hard links and devices are not used
          await reader.skip(padded);
      }
    }
  } finally {
    await reader.cancel();
  }
}

Map<String, String> _parsePax(String text) {
  final values = <String, String>{};
  var pos = 0;
  while (pos < text.length) {
    final space = text.indexOf(' ', pos);
    if (space < 0) break;
    final length = int.tryParse(text.substring(pos, space));
    if (length == null || length <= 0) break;
    final record = text.substring(space + 1, math.min(text.length, pos + length - 1));
    final eq = record.indexOf('=');
    if (eq > 0) values[record.substring(0, eq)] = record.substring(eq + 1);
    pos += length;
  }
  return values;
}

/// Reads a byte stream in pieces of a chosen size.
class _ChunkReader {
  _ChunkReader(Stream<List<int>> stream) : _it = StreamIterator(stream);

  final StreamIterator<List<int>> _it;
  List<int> _buffer = const [];
  int _pos = 0;

  /// Up to [max] bytes (at least one), or null at the end.
  Future<List<int>?> chunk(int max) async {
    while (_pos >= _buffer.length) {
      if (!await _it.moveNext()) return null;
      _buffer = _it.current;
      _pos = 0;
    }
    final n = math.min(max, _buffer.length - _pos);
    final out = _buffer is Uint8List
        ? Uint8List.sublistView(_buffer as Uint8List, _pos, _pos + n)
        : _buffer.sublist(_pos, _pos + n);
    _pos += n;
    return out;
  }

  /// Exactly [n] bytes, or null if the stream ends first.
  Future<Uint8List?> read(int n) async {
    final out = BytesBuilder(copy: true);
    while (out.length < n) {
      final c = await chunk(n - out.length);
      if (c == null) return null;
      out.add(c);
    }
    return out.takeBytes();
  }

  Future<void> skip(int n) async {
    while (n > 0) {
      final c = await chunk(n) ?? (throw const FormatException('truncated tar'));
      n -= c.length;
    }
  }

  Future<void> cancel() => _it.cancel();
}
