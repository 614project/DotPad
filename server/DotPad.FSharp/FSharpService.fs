namespace DotPad.FSharp

open System
open System.IO
open System.Threading
open System.Threading.Tasks
open FSharp.Compiler.CodeAnalysis
open FSharp.Compiler.Diagnostics
open FSharp.Compiler.EditorServices
open FSharp.Compiler.Text
open DotPad.Contracts

/// Type checking, completion and compilation for F#, backed by FSharp.Compiler.Service.
type FSharpService(references: string[]) =

    let checker =
        FSharpChecker.Create(
            projectCacheSize = 4,
            keepAssemblyContents = false,
            keepAllBackgroundResolutions = false,
            keepAllBackgroundSymbolUses = false,
            enableBackgroundItemKeyStoreAndSemanticClassification = false,
            enablePartialTypeChecking = true,
            captureIdentifiersWhenParsing = false
        )

    let workDir =
        let d = Path.Combine(Path.GetTempPath(), "dotpad", "fsharp-ls")
        Directory.CreateDirectory d |> ignore
        d

    let fileName = Path.Combine(workDir, "Program.fs")
    let compileLock = new SemaphoreSlim(1, 1)
    let mutable version = 0

    static let knownVersions =
        [| "latest"; "preview"; "11.0"; "10.0"; "9.0"; "8.0"; "7.0"; "6.0"; "5.0"; "4.7"; "4.6" |]

    static let normalizeVersion (v: string | null) =
        match v with
        | null | "" | "default" -> "latest"
        | v -> v

    let commonArgs (langVersion: string) =
        [| yield "--targetprofile:netcore"
           yield "--noframework"
           yield "--simpleresolution"
           yield "--nowin32manifest"
           yield "--nologo"
           yield "--warn:3"
           yield "--nowarn:3370"
           yield "--langversion:" + normalizeVersion langVersion
           for r in references do
               yield "-r:" + r |]

    let projectOptions (langVersion: string) =
        let args = Array.append (commonArgs langVersion) [| fileName |]
        checker.GetProjectOptionsFromCommandLineArgs(Path.Combine(workDir, "Program.fsproj"), args)

    static let toInfo (d: FSharpDiagnostic) =
        { Severity =
            match d.Severity with
            | FSharpDiagnosticSeverity.Error -> "error"
            | FSharpDiagnosticSeverity.Warning -> "warning"
            | FSharpDiagnosticSeverity.Info -> "info"
            | FSharpDiagnosticSeverity.Hidden -> "hidden"
          Id = d.ErrorNumberText
          Message = d.Message
          StartLine = max 0 (d.StartLine - 1)
          StartColumn = d.StartColumn
          EndLine = max 0 (d.EndLine - 1)
          EndColumn = d.EndColumn }

    static let glyphKind (g: FSharpGlyph) =
        match g with
        | FSharpGlyph.Class | FSharpGlyph.Typedef | FSharpGlyph.Type | FSharpGlyph.Exception -> "class"
        | FSharpGlyph.Struct -> "struct"
        | FSharpGlyph.Interface -> "interface"
        | FSharpGlyph.Enum -> "enum"
        | FSharpGlyph.EnumMember -> "enumMember"
        | FSharpGlyph.Union -> "enum"
        | FSharpGlyph.Delegate -> "delegate"
        | FSharpGlyph.Module -> "module"
        | FSharpGlyph.NameSpace -> "namespace"
        | FSharpGlyph.Method | FSharpGlyph.OverridenMethod | FSharpGlyph.ExtensionMethod -> "method"
        | FSharpGlyph.Property -> "property"
        | FSharpGlyph.Field -> "field"
        | FSharpGlyph.Event -> "event"
        | FSharpGlyph.Constant -> "constant"
        | FSharpGlyph.Variable -> "local"
        | FSharpGlyph.TypeParameter -> "typeParameter"
        | _ -> "text"

    let distinctDiagnostics (ds: FSharpDiagnostic seq) =
        ds
        |> Seq.filter (fun d -> d.Severity <> FSharpDiagnosticSeverity.Hidden)
        |> Seq.map toInfo
        |> Seq.distinct
        |> Seq.toArray

    let parseAndCheck (code: string) (langVersion: string) =
        async {
            let v = Interlocked.Increment(&version)
            let! parse, answer =
                checker.ParseAndCheckFileInProject(fileName, v, SourceText.ofString code, projectOptions langVersion)
            let check =
                match answer with
                | FSharpCheckFileAnswer.Succeeded r -> Some r
                | FSharpCheckFileAnswer.Aborted -> None
            return parse, check
        }

    /// Language versions accepted by the compiler (most recent first).
    static member LanguageVersions: string[] = knownVersions

    member _.DiagnoseAsync(code: string, langVersion: string, ct: CancellationToken) : Task<DiagnosticInfo[]> =
        Async.StartAsTask(
            async {
                let! parse, check = parseAndCheck code langVersion
                let all =
                    match check with
                    | Some c -> Seq.append parse.Diagnostics c.Diagnostics
                    | None -> parse.Diagnostics
                return distinctDiagnostics all
            },
            cancellationToken = ct
        )

    member _.CompleteAsync(code: string, langVersion: string, line: int, column: int, ct: CancellationToken) : Task<CompletionResult> =
        Async.StartAsTask(
            async {
                let lines = code.Split('\n')
                if line < 0 || line >= lines.Length then
                    return CompletionResult.Empty(line, column)
                else
                    let lineText = lines[line].TrimEnd('\r')
                    let column = min column lineText.Length
                    let! parse, check = parseAndCheck code langVersion
                    match check with
                    | None -> return CompletionResult.Empty(line, column)
                    | Some check ->
                        let partial = QuickParse.GetPartialLongNameEx(lineText, column - 1)
                        let decls = check.GetDeclarationListInfo(Some parse, line + 1, lineText, partial)
                        let items =
                            decls.Items
                            |> Array.map (fun i ->
                                { Label = i.NameInList
                                  InsertText = i.NameInCode
                                  Kind = glyphKind i.Glyph
                                  Detail = (match i.NamespaceToOpen with Some ns -> ns | None -> "")
                                  SortText = i.NameInList })
                        let startCol = max 0 (column - partial.PartialIdent.Length)
                        return
                            { Items = items
                              StartLine = line
                              StartColumn = startCol
                              EndLine = line
                              EndColumn = column }
            },
            cancellationToken = ct
        )

    /// Compiles <paramref name="code"/> into an executable assembly at <paramref name="outputPath"/>.
    /// <paramref name="release"/> optimizes and leaves DEBUG undefined, like the SDK's Release configuration.
    member _.CompileAsync(code: string, langVersion: string, outputPath: string, release: bool, ct: CancellationToken) : Task<CompileOutput> =
        task {
            do! compileLock.WaitAsync(ct)
            try
                let dir = match Path.GetDirectoryName(outputPath) with | null -> "." | d -> d
                let source = Path.Combine(dir, "Program.fs")
                do! File.WriteAllTextAsync(source, code, ct)
                let argv =
                    Array.concat
                        [ [| "fsc.exe"; "-o:" + outputPath; "--target:exe"; "--debug:embedded" |]
                          (if release then [| "--optimize+"; "--define:TRACE" |]
                           else [| "--optimize-"; "--define:DEBUG"; "--define:TRACE" |])
                          commonArgs langVersion
                          [| source |] ]
                let! diags, ex = Async.StartAsTask(checker.Compile(argv), cancellationToken = ct)
                let infos = distinctDiagnostics diags
                let ok =
                    ex.IsNone
                    && File.Exists outputPath
                    && not (infos |> Array.exists (fun d -> d.Severity = "error"))
                let infos =
                    match ex with
                    | Some e ->
                        Array.append
                            infos
                            [| { Severity = "error"; Id = "FSC"; Message = e.Message
                                 StartLine = 0; StartColumn = 0; EndLine = 0; EndColumn = 0 } |]
                    | None -> infos
                return { Success = ok; Diagnostics = infos }
            finally
                compileLock.Release() |> ignore
        }
