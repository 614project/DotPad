import 'language.dart';

/// A code snippet: typing [prefix] offers [body] in the completion list.
///
/// The body uses the familiar tab-stop syntax: `$1`, `${1:default}` and `$0` (final caret);
/// `\$` is a literal dollar sign. A tab in the body is one indent level, and every line after the first
/// gets the indentation of the line the snippet is inserted on.
class Snippet {
  const Snippet({
    required this.prefix,
    required this.body,
    this.description = '',
    this.languages = const {},
    this.builtin = false,
  });

  final String prefix;
  final String body;
  final String description;

  /// Empty: every language.
  final Set<Language> languages;
  final bool builtin;

  bool appliesTo(Language l) => languages.isEmpty || languages.contains(l);

  Snippet copyWith({String? prefix, String? body, String? description, Set<Language>? languages}) => Snippet(
    prefix: prefix ?? this.prefix,
    body: body ?? this.body,
    description: description ?? this.description,
    languages: languages ?? this.languages,
  );

  Map<String, dynamic> toJson() => {
    'prefix': prefix,
    'body': body,
    'description': description,
    'languages': [for (final l in languages) l.id],
  };

  static Snippet? fromJson(Object? json) {
    if (json is! Map) return null;
    final prefix = json['prefix'];
    final body = json['body'];
    if (prefix is! String || body is! String || prefix.trim().isEmpty) return null;
    final langs = json['languages'];
    return Snippet(
      prefix: prefix.trim(),
      body: body,
      description: json['description'] as String? ?? '',
      languages: {
        if (langs is List)
          for (final id in langs.whereType<String>())
            if (Language.values.any((l) => l.id == id)) Language.fromId(id),
      },
    );
  }

  /// Expands the body for insertion at a line indented with [indent].
  SnippetExpansion expand({String indent = '', String indentUnit = '    '}) {
    final out = StringBuffer();
    var line = 0;
    var col = 0;

    void write(String s) {
      for (var i = 0; i < s.length; i++) {
        final c = s[i];
        if (c == '\n') {
          out.write('\n$indent');
          line++;
          col = indent.length;
        } else if (c == '\t') {
          out.write(indentUnit);
          col += indentUnit.length;
        } else if (c != '\r') {
          out.write(c);
          col++;
        }
      }
    }

    final positions = <int, SnippetStop>{};
    final b = body;
    var i = 0;
    while (i < b.length) {
      final c = b[i];
      if (c == r'\' && i + 1 < b.length && (b[i + 1] == r'$' || b[i + 1] == r'\' || b[i + 1] == '}')) {
        write(b[i + 1]);
        i += 2;
        continue;
      }
      if (c == r'$') {
        final simple = RegExp(r'\$(\d+)').matchAsPrefix(b, i);
        if (simple != null) {
          final n = int.parse(simple.group(1)!);
          positions.putIfAbsent(n, () => SnippetStop(n, line, col, col));
          i = simple.end;
          continue;
        }
        final braced = RegExp(r'\$\{(\d+)(?::((?:[^}\\]|\\.)*))?\}').matchAsPrefix(b, i);
        if (braced != null) {
          final n = int.parse(braced.group(1)!);
          final text = (braced.group(2) ?? '').replaceAllMapped(RegExp(r'\\(.)'), (m) => m.group(1)!);
          final startLine = line;
          final startCol = col;
          write(text);
          // Multi-line defaults are inserted but not selected.
          final sameLine = line == startLine;
          positions.putIfAbsent(n, () => SnippetStop(n, startLine, startCol, sameLine ? col : startCol));
          i = braced.end;
          continue;
        }
      }
      write(c);
      i++;
    }
    final ordered = positions.values.where((s) => s.number > 0).toList()..sort((a, b) => a.number.compareTo(b.number));
    final last = positions[0] ?? SnippetStop(0, line, col, col);
    return SnippetExpansion(out.toString(), [...ordered, last]);
  }
}

/// A tab stop in an expanded snippet, relative to the insertion point: [line] 0 is the line the snippet starts on
/// (its columns there are relative to the insertion column).
class SnippetStop {
  const SnippetStop(this.number, this.line, this.start, this.end);
  final int number;
  final int line;
  final int start;
  final int end;
}

class SnippetExpansion {
  const SnippetExpansion(this.text, this.stops);
  final String text;

  /// In visiting order; the last one is the final caret (`$0`, or the end of the snippet).
  final List<SnippetStop> stops;
}

/// Snippets DotPad ships with.
const List<Snippet> builtinSnippets = [
  // C#
  Snippet(
    prefix: 'cw',
    description: 'Console.WriteLine',
    body: r'Console.WriteLine($0);',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'cr',
    description: 'Console.ReadLine',
    body: r'var ${1:line} = Console.ReadLine();$0',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'for',
    description: 'for 반복문',
    body: 'for (int \${1:i} = 0; \${1:i} < \${2:length}; \${1:i}++)\n{\n\t\$0\n}',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'forr',
    description: '거꾸로 도는 for 반복문',
    body: 'for (int \${1:i} = \${2:length} - 1; \${1:i} >= 0; \${1:i}--)\n{\n\t\$0\n}',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'foreach',
    description: 'foreach 반복문',
    body: 'foreach (var \${1:item} in \${2:collection})\n{\n\t\$0\n}',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'if',
    description: 'if 문',
    body: 'if (\${1:true})\n{\n\t\$0\n}',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'ife',
    description: 'if / else 문',
    body: 'if (\${1:true})\n{\n\t\$2\n}\nelse\n{\n\t\$0\n}',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'while',
    description: 'while 반복문',
    body: 'while (\${1:true})\n{\n\t\$0\n}',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'try',
    description: 'try / catch',
    body: 'try\n{\n\t\$1\n}\ncatch (\${2:Exception} \${3:ex})\n{\n\t\$0\n}',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'switch',
    description: 'switch 문',
    body: 'switch (\${1:value})\n{\n\tcase \${2:0}:\n\t\t\$0\n\t\tbreak;\n\tdefault:\n\t\tbreak;\n}',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'class',
    description: '클래스',
    body: 'class \${1:Name}\n{\n\t\$0\n}',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'record',
    description: '레코드',
    body: r'record ${1:Name}(${2:int Value});$0',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'main',
    description: 'Main 메서드가 있는 Program 클래스',
    body: 'class Program\n{\n\tstatic void Main(string[] args)\n\t{\n\t\t\$0\n\t}\n}',
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'readints',
    description: '한 줄의 정수들을 읽기',
    body: "var \${1:nums} = Console.ReadLine()!.Split(' ', StringSplitOptions.RemoveEmptyEntries).Select(int.Parse).ToArray();\$0",
    languages: {Language.csharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'prop',
    description: '자동 구현 속성',
    body: r'public ${1:int} ${2:Name} { get; set; }$0',
    languages: {Language.csharp},
    builtin: true,
  ),

  // F#
  Snippet(
    prefix: 'pn',
    description: 'printfn',
    body: r'printfn "${1:%A}" $0',
    languages: {Language.fsharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'for',
    description: 'for ... in 반복문',
    body: 'for \${1:x} in \${2:xs} do\n\t\$0',
    languages: {Language.fsharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'forto',
    description: 'for ... to 반복문',
    body: 'for \${1:i} in \${2:0} .. \${3:n} do\n\t\$0',
    languages: {Language.fsharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'match',
    description: 'match 식',
    body: 'match \${1:value} with\n| \${2:pattern} -> \$3\n| _ -> \$0',
    languages: {Language.fsharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'letf',
    description: '함수 정의',
    body: 'let \${1:name} \${2:x} =\n\t\$0',
    languages: {Language.fsharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'type',
    description: '레코드 타입',
    body: 'type \${1:Name} =\n\t{ \${2:Field}: \${3:int} }\$0',
    languages: {Language.fsharp},
    builtin: true,
  ),
  Snippet(
    prefix: 'readints',
    description: '한 줄의 정수들을 읽기',
    body: "let \${1:nums} = stdin.ReadLine().Split(' ', System.StringSplitOptions.RemoveEmptyEntries) |> Array.map int\$0",
    languages: {Language.fsharp},
    builtin: true,
  ),

  // VB
  Snippet(
    prefix: 'cw',
    description: 'Console.WriteLine',
    body: r'Console.WriteLine($0)',
    languages: {Language.vb},
    builtin: true,
  ),
  Snippet(
    prefix: 'for',
    description: 'For 반복문',
    body: 'For \${1:i} As Integer = \${2:0} To \${3:10}\n\t\$0\nNext',
    languages: {Language.vb},
    builtin: true,
  ),
  Snippet(
    prefix: 'foreach',
    description: 'For Each 반복문',
    body: 'For Each \${1:item} In \${2:collection}\n\t\$0\nNext',
    languages: {Language.vb},
    builtin: true,
  ),
  Snippet(
    prefix: 'if',
    description: 'If 문',
    body: 'If \${1:True} Then\n\t\$0\nEnd If',
    languages: {Language.vb},
    builtin: true,
  ),
  Snippet(
    prefix: 'while',
    description: 'While 반복문',
    body: 'While \${1:True}\n\t\$0\nEnd While',
    languages: {Language.vb},
    builtin: true,
  ),
  Snippet(
    prefix: 'try',
    description: 'Try / Catch',
    body: 'Try\n\t\$1\nCatch \${2:ex} As \${3:Exception}\n\t\$0\nEnd Try',
    languages: {Language.vb},
    builtin: true,
  ),
  Snippet(
    prefix: 'sub',
    description: 'Sub 프로시저',
    body: 'Sub \${1:Name}(\$2)\n\t\$0\nEnd Sub',
    languages: {Language.vb},
    builtin: true,
  ),
  Snippet(
    prefix: 'function',
    description: 'Function 프로시저',
    body: 'Function \${1:Name}(\$2) As \${3:Integer}\n\t\$0\nEnd Function',
    languages: {Language.vb},
    builtin: true,
  ),
  Snippet(
    prefix: 'module',
    description: 'Main 이 있는 Module',
    body: 'Module Program\n\tSub Main()\n\t\t\$0\n\tEnd Sub\nEnd Module',
    languages: {Language.vb},
    builtin: true,
  ),
];
