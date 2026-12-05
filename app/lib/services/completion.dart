import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:re_editor/re_editor.dart';

import '../core/language.dart';
import '../core/protocol.dart';
import 'workspace.dart';

/// A completion candidate shown in the editor popup.
class ServerPrompt extends CodePrompt {
  ServerPrompt(this.item) : super(word: item.insertText);

  final CompletionItem item;

  @override
  CodeAutocompleteResult get autocomplete => CodeAutocompleteResult.fromWord(item.insertText);

  @override
  bool match(String input) => true;
}

class _Cache {
  _Cache(this.key, this.prefix, this.line, this.column, this.items);
  final String key;
  final String prefix;
  final int line;
  final int column;
  final List<CompletionItem> items;
}

/// Bridges the editor's synchronous prompt API with the asynchronous language server:
/// the first keystroke of a word (or a '.') fetches candidates, later keystrokes filter them locally,
/// and [refresh] tells the editor to re-query once a response arrives.
class CompletionEngine implements CodeAutocompletePromptsBuilder {
  CompletionEngine(this.session);

  final ProjectSession session;
  final ChangeNotifier refresh = ChangeNotifier();
  _Cache? _cache;
  String? _pending;
  final Map<String, Future<String>> _descriptions = {};

  static bool _isIdent(int c) =>
      (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c > 0x7F;

  void invalidate() {
    _cache = null;
    _descriptions.clear();
  }

  @override
  CodeAutocompleteEditingValue? build(BuildContext context, CodeLine codeLine, CodeLineSelection selection) {
    if (!session.workspace.settings.autoCompletion) return null;
    final text = codeLine.text;
    final col = selection.extentOffset;
    final line = selection.extentIndex;
    if (col > text.length || col == 0) return null;

    var start = col;
    while (start > 0 && _isIdent(text.codeUnitAt(start - 1))) {
      start--;
    }
    final prefix = text.substring(start, col);
    final before = text.substring(0, start);
    final afterDot = before.endsWith('.') && !before.endsWith('..');
    if (prefix.isEmpty && !afterDot) return null;
    if (prefix.isNotEmpty && prefix.codeUnitAt(0) >= 0x30 && prefix.codeUnitAt(0) <= 0x39) return null;
    if (afterDot && before.length >= 2 && RegExp(r'[0-9]\.$').hasMatch(before)) return null;
    if (_inCommentOrString(before, session.project.language)) return null;

    final key = '$line:$start:$before';
    final cache = _cache;
    if (cache != null && cache.key == key && prefix.startsWith(cache.prefix)) {
      return _present(cache.items, prefix);
    }
    _request(key, prefix, line, col);
    return null;
  }

  CodeAutocompleteEditingValue? _present(List<CompletionItem> items, String prefix) {
    final ranked = rank(items, prefix);
    if (ranked.isEmpty) return null;
    if (ranked.length == 1 && ranked.first.insertText == prefix) return null;
    return CodeAutocompleteEditingValue(
      input: prefix,
      prompts: [for (final i in ranked.take(400)) ServerPrompt(i)],
      index: 0,
    );
  }

  void _request(String key, String prefix, int line, int column) {
    final client = session.workspace.connection.client;
    if (client == null || _pending == key) return;
    _pending = key;
    final project = session.project;
    client
        .complete(project.language, project.languageVersion, session.controller.text, line, column)
        .then((list) {
          if (_pending != key) return;
          _pending = null;
          _cache = _Cache(key, prefix, line, column, list.items);
          _descriptions.clear();
          // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
          refresh.notifyListeners();
        })
        .catchError((Object _) {
          if (_pending == key) _pending = null;
        });
  }

  /// Documentation for the highlighted item (C# and VB only).
  Future<String> describe(CompletionItem item) {
    final cache = _cache;
    final client = session.workspace.connection.client;
    if (cache == null || client == null || session.project.language == Language.fsharp) return Future.value('');
    return _descriptions.putIfAbsent(item.label, () {
      final p = session.project;
      return client
          .describe(p.language, p.languageVersion, session.controller.text, cache.line, cache.column, item.label)
          .catchError((Object _) => '');
    });
  }

  static bool _inCommentOrString(String before, Language lang) {
    var inString = false;
    for (var i = 0; i < before.length; i++) {
      final c = before[i];
      if (c == '"') {
        inString = !inString;
      } else if (!inString) {
        if (lang == Language.vb && c == "'") return true;
        if (lang != Language.vb && c == '/' && i + 1 < before.length && before[i + 1] == '/') return true;
      }
    }
    return inString;
  }

  /// Orders candidates: exact-case prefix, case-insensitive prefix, CamelCase humps, then subsequence matches.
  static List<CompletionItem> rank(List<CompletionItem> items, String prefix) {
    if (prefix.isEmpty) return items;
    final lower = prefix.toLowerCase();
    final scored = <(int, CompletionItem)>[];
    for (final item in items) {
      final label = item.insertText.isEmpty ? item.label : item.insertText;
      final int score;
      if (label.startsWith(prefix)) {
        score = 0;
      } else if (label.toLowerCase().startsWith(lower)) {
        score = 1;
      } else if (_humps(label, prefix)) {
        score = 2;
      } else if (_subsequence(label.toLowerCase(), lower)) {
        score = 3;
      } else {
        continue;
      }
      scored.add((score, item));
    }
    scored.sort((a, b) {
      final s = a.$1.compareTo(b.$1);
      if (s != 0) return s;
      final l = a.$2.label.length.compareTo(b.$2.label.length);
      if (l != 0) return l;
      return a.$2.label.compareTo(b.$2.label);
    });
    return [for (final s in scored) s.$2];
  }

  static bool _humps(String label, String prefix) {
    final caps = StringBuffer();
    for (var i = 0; i < label.length; i++) {
      final c = label[i];
      if (i == 0 || (c.toUpperCase() == c && c.toLowerCase() != c)) caps.write(c);
    }
    return caps.toString().toLowerCase().startsWith(prefix.toLowerCase());
  }

  static bool _subsequence(String s, String sub) {
    if (sub.isEmpty) return true;
    if (s.isEmpty || s[0] != sub[0]) return false;
    var j = 0;
    for (var i = 0; i < s.length && j < sub.length; i++) {
      if (s[i] == sub[j]) j++;
    }
    return j == sub.length;
  }

  void dispose() => refresh.dispose();
}
