import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/project.dart';

/// Persists projects. On desktop and mobile every project is a plain source file in a folder;
/// in the browser they live in local storage.
abstract class ProjectStore {
  /// Human readable location, e.g. a folder path. Null when not meaningful.
  String? get location;

  Future<List<Project>> loadAll();
  Future<void> saveCode(Project p);
  Future<void> saveMeta(Project p);
  Future<void> delete(Project p);

  /// Renames [p] to [newName] (a sanitized stem) and updates it in place.
  Future<void> rename(Project p, String newName);
}

class PrefsProjectStore implements ProjectStore {
  PrefsProjectStore(this._prefs);

  static const _key = 'dotpad.projects.v1';
  final SharedPreferences _prefs;
  late final Map<String, Map<String, dynamic>> _all = _read();

  Map<String, Map<String, dynamic>> _read() {
    final raw = _prefs.getString(_key);
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map<String, dynamic>).map((k, v) => MapEntry(k, v as Map<String, dynamic>));
    } catch (_) {
      return {};
    }
  }

  Future<void> _flush() => _prefs.setString(_key, jsonEncode(_all));

  @override
  String? get location => null;

  @override
  Future<List<Project>> loadAll() async => [for (final j in _all.values) Project.fromJson(j)];

  @override
  Future<void> saveCode(Project p) {
    _all[p.fileName] = p.toJson();
    return _flush();
  }

  @override
  Future<void> saveMeta(Project p) => saveCode(p);

  @override
  Future<void> delete(Project p) {
    _all.remove(p.fileName);
    return _flush();
  }

  @override
  Future<void> rename(Project p, String newName) {
    _all.remove(p.fileName);
    p.name = newName;
    _all[p.fileName] = p.toJson();
    return _flush();
  }
}
