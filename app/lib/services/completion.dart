import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:re_editor/re_editor.dart';

import '../core/language.dart';
import '../core/protocol.dart';
import '../core/snippets.dart';
import 'snippet_navigator.dart';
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

/// A snippet in the completion list; choosing it inserts the expanded body and selects its first placeholder.
class SnippetPrompt extends CodePrompt {
  SnippetPrompt(this.snippet, this.navigator) : super(word: snippet.prefix);

  final Snippet snippet;
  final SnippetNavigator navigator;

  @override
  CodeAutocompleteResult get autocomplete => CodeAutocompleteResult(
    input: '',
    word: snippet.prefix,
    selection: const TextSelection.collapsed(offset: 0),
    apply: (controller) => navigator.insert(snippet, controller),
  );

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

  /// Tab stops of the last inserted snippet.
  final SnippetNavigator snippets = SnippetNavigator();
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

    final snippets = afterDot ? const <Snippet>[] : matchingSnippets(prefix);
    final key = '$line:$start:$before';
    final cache = _cache;
    if (cache != null && cache.key == key && prefix.startsWith(cache.prefix)) {
      return _present(cache.items, prefix, snippets);
    }
    _request(key, prefix, line, col);
    // Snippets need no server: show them right away.
    return _present(const [], prefix, snippets);
  }

  /// Snippets for this project's language whose prefix starts with [prefix] (exact matches first).
  List<Snippet> matchingSnippets(String prefix) {
    if (prefix.isEmpty) return const [];
    final lower = prefix.toLowerCase();
    final lang = session.project.language;
    final seen = <String>{};
    final found = <Snippet>[];
    // User snippets win over built-in ones with the same prefix.
    for (final s in [...session.workspace.settings.snippets, ...builtinSnippets]) {
      if (!s.appliesTo(lang) || !s.prefix.toLowerCase().startsWith(lower)) continue;
      if (seen.add(s.prefix)) found.add(s);
    }
    found.sort((a, b) {
      final ea = a.prefix == prefix ? 0 : 1;
      final eb = b.prefix == prefix ? 0 : 1;
      if (ea != eb) return ea.compareTo(eb);
      return a.prefix.length.compareTo(b.prefix.length);
    });
    return found;
  }

  CodeAutocompleteEditingValue? _present(List<CompletionItem> items, String prefix, List<Snippet> snippets) {
    // The server's own snippet entries only insert their keyword; DotPad's snippets take their place.
    var ranked = rank([
      for (final i in items)
        if (i.kind != 'snippet') i,
    ], prefix);
    if (ranked.length == 1 && ranked.first.insertText == prefix) ranked = const [];
    if (ranked.isEmpty && snippets.isEmpty) return null;
    // Snippets sort among the server's candidates by the same rules (a snippet first on a tie).
    final entries = <(int, String, int, CodePrompt)>[
      for (final s in snippets)
        (s.prefix == prefix ? -1 : score(s.prefix, prefix) ?? 3, s.prefix, 0, SnippetPrompt(s, this.snippets)),
      for (final (i, item) in ranked.take(400).indexed)
        (score(_labelOf(item), prefix) ?? 3, _labelOf(item), i + 1, ServerPrompt(item)),
    ];
    entries.sort((a, b) {
      if (a.$1 != b.$1) return a.$1.compareTo(b.$1);
      // Server items keep their order; a snippet goes before items with a longer label.
      if (a.$3 == 0 || b.$3 == 0) {
        final l = a.$2.length.compareTo(b.$2.length);
        if (l != 0) return l;
        final t = a.$2.compareTo(b.$2);
        if (t != 0) return t;
      }
      return a.$3.compareTo(b.$3);
    });
    return CodeAutocompleteEditingValue(input: prefix, prompts: [for (final e in entries) e.$4], index: 0);
  }

  static String _labelOf(CompletionItem item) => item.insertText.isEmpty ? item.label : item.insertText;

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

  /// How well [label] matches what was typed: 0 exact-case prefix, 1 case-insensitive prefix, 2 CamelCase humps,
  /// 3 subsequence, null no match.
  static int? score(String label, String prefix) {
    if (prefix.isEmpty || label.startsWith(prefix)) return 0;
    final lower = prefix.toLowerCase();
    if (label.toLowerCase().startsWith(lower)) return 1;
    if (_humps(label, prefix)) return 2;
    if (_subsequence(label.toLowerCase(), lower)) return 3;
    return null;
  }

  /// Orders candidates by [score], then shorter labels, then alphabetically.
  static List<CompletionItem> rank(List<CompletionItem> items, String prefix) {
    if (prefix.isEmpty) return items;
    final scored = <(int, CompletionItem)>[
      for (final item in items)
        if (score(_labelOf(item), prefix) case final int s) (s, item),
    ];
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
