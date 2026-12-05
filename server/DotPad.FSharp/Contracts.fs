namespace DotPad.Contracts

/// A compiler diagnostic. Lines and columns are 0-based, measured in UTF-16 code units.
[<CLIMutable>]
type DiagnosticInfo =
    { Severity: string
      Id: string
      Message: string
      StartLine: int
      StartColumn: int
      EndLine: int
      EndColumn: int }

[<CLIMutable>]
type CompletionEntry =
    { Label: string
      InsertText: string
      Kind: string
      Detail: string
      SortText: string }

/// Completion candidates and the (0-based) range of text they replace.
[<CLIMutable>]
type CompletionResult =
    { Items: CompletionEntry[]
      StartLine: int
      StartColumn: int
      EndLine: int
      EndColumn: int }

    static member Empty(line: int, column: int) =
        { Items = [||]; StartLine = line; StartColumn = column; EndLine = line; EndColumn = column }

[<CLIMutable>]
type CompileOutput =
    { Success: bool
      Diagnostics: DiagnosticInfo[] }
