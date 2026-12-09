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

/// A range of the document (0-based lines and UTF-16 columns). IsDefinition marks where the symbol is declared.
[<CLIMutable>]
type SymbolSpan =
    { Line: int
      Column: int
      EndLine: int
      EndColumn: int
      IsDefinition: bool }

/// The symbol at a position: what it is, where it is declared and used in the document, and whether it can be
/// renamed (only symbols declared in the document can).
[<CLIMutable>]
type SymbolInfo =
    { Name: string
      Kind: string
      Display: string
      Documentation: string
      CanRename: bool
      Reason: string
      /// "Assembly.dll" or similar for symbols declared outside the document.
      Origin: string
      References: SymbolSpan[] }

/// The result of a rename or a format: the new code, or why it could not be done. Warning is set when the
/// rename succeeded but the new name causes errors.
[<CLIMutable>]
type EditResult =
    { Success: bool
      Code: string
      Error: string
      Warning: string }

    static member Ok(code: string) = { Success = true; Code = code; Error = ""; Warning = "" }
    static member Fail(error: string) = { Success = false; Code = ""; Error = error; Warning = "" }
