import 'package:flutter/painting.dart';
import 'package:re_highlight/languages/csharp.dart';
import 'package:re_highlight/languages/fsharp.dart';
import 'package:re_highlight/languages/vbnet.dart';
import 'package:re_highlight/re_highlight.dart';

/// The three .NET languages DotPad understands.
enum Language {
  csharp('csharp', 'C#', 'C#', '.cs', Color(0xFFA78BFA)),
  fsharp('fsharp', 'F#', 'F#', '.fs', Color(0xFF38BDF8)),
  vb('vb', 'Visual Basic', 'VB', '.vb', Color(0xFFF59E0B));

  const Language(this.id, this.displayName, this.badge, this.extension, this.color);

  final String id;
  final String displayName;
  final String badge;
  final String extension;
  final Color color;

  Mode get highlightMode => switch (this) {
    Language.csharp => langCsharp,
    Language.fsharp => langFsharp,
    Language.vb => langVbnet,
  };

  /// Single-line comment prefix, used by the toggle-comment shortcut.
  String get lineComment => switch (this) {
    Language.csharp || Language.fsharp => '//',
    Language.vb => "'",
  };

  static Language? fromExtension(String ext) {
    final lower = ext.toLowerCase();
    for (final l in Language.values) {
      if (l.extension == lower) return l;
    }
    return null;
  }

  static Language fromId(String? id) => Language.values.firstWhere((l) => l.id == id, orElse: () => Language.csharp);

  /// Language versions offered before the server reports its own list.
  List<String> get fallbackVersions => switch (this) {
    Language.csharp => const ['latest', 'preview', '15.0', '14.0', '13.0', '12.0', '11.0', '10.0', '9.0', '8.0', '7.3'],
    Language.fsharp => const ['latest', 'preview', '11.0', '10.0', '9.0', '8.0', '7.0', '6.0', '5.0'],
    Language.vb => const ['latest', '17.13', '16.9', '16', '15.5', '15.3', '15', '14'],
  };

  String get template => switch (this) {
    Language.csharp =>
      '''// DotPad · C#
// F5 또는 Ctrl+Enter 로 실행합니다.

Console.Write("이름을 입력하세요: ");
var name = Console.ReadLine();

Console.WriteLine(\$"Hello, {name}! 👋");

var squares = Enumerable.Range(1, 5).Select(n => n * n);
Console.WriteLine(string.Join(", ", squares));
''',
    Language.fsharp =>
      '''// DotPad · F#
// F5 또는 Ctrl+Enter 로 실행합니다.

printf "이름을 입력하세요: "
let name = stdin.ReadLine()

printfn \$"Hello, {name}! 👋"

[1..5]
|> List.map (fun n -> n * n)
|> List.map string
|> String.concat ", "
|> printfn "%s"
''',
    Language.vb =>
      '''' DotPad · Visual Basic
' F5 또는 Ctrl+Enter 로 실행합니다.

Module Program
    Sub Main()
        Console.Write("이름을 입력하세요: ")
        Dim name = Console.ReadLine()

        Console.WriteLine(\$"Hello, {name}! 👋")

        Dim squares = Enumerable.Range(1, 5).Select(Function(n) n * n)
        Console.WriteLine(String.Join(", ", squares))
    End Sub
End Module
''',
  };
}
