import 'language.dart';

/// A DotPad project is exactly one source file plus a little metadata.
class Project {
  Project({
    required this.name,
    required this.language,
    required this.code,
    this.languageVersion = 'latest',
    this.stdin = '',
    this.useStdin = false,
    this.release = false,
    this.nativeAot = false,
    DateTime? modified,
  }) : modified = modified ?? DateTime.now();

  String name;
  Language language;
  String code;
  String languageVersion;

  /// Input prepared ahead of time. When [useStdin] is set it is piped to the program and stdin is closed.
  String stdin;
  bool useStdin;

  /// Build configuration: Release (optimized, no DEBUG symbol) instead of Debug.
  bool release;

  /// Build a native executable with .NET Native AOT instead of running on the JIT.
  bool nativeAot;

  /// 0-based lines with a breakpoint.
  Set<int> breakpoints = {};
  DateTime modified;

  /// Stable key: the file name, e.g. `Hello.cs`.
  String get fileName => '$name${language.extension}';

  String get configuration => release ? 'Release' : 'Debug';

  Map<String, dynamic> metaToJson() => {
    'languageVersion': languageVersion,
    'stdin': stdin,
    'useStdin': useStdin,
    if (release) 'configuration': 'Release',
    if (nativeAot) 'nativeAot': true,
    if (breakpoints.isNotEmpty) 'breakpoints': (breakpoints.toList()..sort()),
  };

  void applyMeta(Map<String, dynamic>? json) {
    if (json == null) return;
    languageVersion = json['languageVersion'] as String? ?? languageVersion;
    stdin = json['stdin'] as String? ?? stdin;
    useStdin = json['useStdin'] as bool? ?? useStdin;
    release = (json['configuration'] as String?)?.toLowerCase() == 'release';
    nativeAot = json['nativeAot'] as bool? ?? false;
    breakpoints = {for (final l in (json['breakpoints'] as List? ?? const [])) (l as num).toInt()};
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'language': language.id,
    'code': code,
    'modified': modified.toIso8601String(),
    ...metaToJson(),
  };

  static Project fromJson(Map<String, dynamic> json) => Project(
    name: json['name'] as String,
    language: Language.fromId(json['language'] as String?),
    code: json['code'] as String? ?? '',
    modified: DateTime.tryParse(json['modified'] as String? ?? ''),
  )..applyMeta(json);

  static final RegExp _invalid = RegExp(r'[\\/:*?"<>|\x00-\x1F]');

  /// Turns user input into a safe file stem.
  static String sanitizeName(String raw) {
    var s = raw.trim().replaceAll(_invalid, '_');
    for (final l in Language.values) {
      if (s.toLowerCase().endsWith(l.extension)) s = s.substring(0, s.length - l.extension.length);
    }
    s = s.replaceAll(RegExp(r'^\.+'), '').trim();
    return s.isEmpty ? 'Untitled' : s;
  }
}
