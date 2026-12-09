using System.Collections.Concurrent;
using System.Collections.Immutable;
using DotPad.Contracts;
using SymbolInfo = DotPad.Contracts.SymbolInfo;
using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.Completion;
using Microsoft.CodeAnalysis.Emit;
using Microsoft.CodeAnalysis.FindSymbols;
using Microsoft.CodeAnalysis.Formatting;
using Microsoft.CodeAnalysis.Rename;
using Microsoft.CodeAnalysis.Tags;
using Microsoft.CodeAnalysis.Text;
using CS = Microsoft.CodeAnalysis.CSharp;
using VB = Microsoft.CodeAnalysis.VisualBasic;

namespace DotPad.Server.Services;

/// <summary>C# and Visual Basic support built on a Roslyn workspace. One project per language version is created
/// lazily and then reused: every request works on an immutable snapshot with the document text swapped in.</summary>
public sealed class RoslynLanguage
{
    const string ImplicitUsings = """
        global using global::System;
        global using global::System.Collections.Generic;
        global using global::System.IO;
        global using global::System.Linq;
        global using global::System.Net.Http;
        global using global::System.Threading;
        global using global::System.Threading.Tasks;
        """;

    /// <summary>C# 10+ gets the SDK's implicit global usings.</summary>
    public static bool UsesImplicitUsings(string? version) => EffectiveCSharp(version) >= CS.LanguageVersion.CSharp10;

    /// <summary>C# 8+ compiles with nullable reference types enabled, like a new SDK project.</summary>
    public static bool UsesNullable(string? version) => EffectiveCSharp(version) >= CS.LanguageVersion.CSharp8;

    static CS.LanguageVersion EffectiveCSharp(string? version) =>
        CS.LanguageVersionFacts.MapSpecifiedToEffectiveVersion(
            CS.LanguageVersionFacts.TryParse(string.IsNullOrWhiteSpace(version) ? "latest" : version.Trim(), out var lv) ? lv : CS.LanguageVersion.Latest);

    public static IReadOnlyList<string> VisualBasicImports => VbImports;

    static readonly string[] VbImports =
    [
        "Microsoft.VisualBasic", "System", "System.Collections", "System.Collections.Generic",
        "System.Diagnostics", "System.Linq", "System.Xml.Linq", "System.Threading.Tasks",
    ];

    readonly DotNetEnvironment _env;
    readonly AdhocWorkspace _workspace = new();
    readonly object _gate = new();
    readonly ConcurrentDictionary<string, DocumentId> _documents = new();

    public string Id { get; }
    public bool IsCSharp { get; }
    public string LanguageName => IsCSharp ? LanguageNames.CSharp : LanguageNames.VisualBasic;

    public RoslynLanguage(string id, DotNetEnvironment env)
    {
        Id = id;
        IsCSharp = id == "csharp";
        _env = env;
    }

    public IReadOnlyList<string> Versions => IsCSharp ? CSharpVersions() : VisualBasicVersions();

    static IReadOnlyList<string> CSharpVersions()
    {
        var numbered = Enum.GetValues<CS.LanguageVersion>()
            .Where(v => (int)v >= (int)CS.LanguageVersion.CSharp7_3 && (int)v < 10000)
            .OrderByDescending(v => (int)v)
            .Select(v => CS.LanguageVersionFacts.ToDisplayString(v));
        return ["latest", "preview", .. numbered];
    }

    static IReadOnlyList<string> VisualBasicVersions()
    {
        var numbered = Enum.GetValues<VB.LanguageVersion>()
            .Where(v => (int)v >= (int)VB.LanguageVersion.VisualBasic14 && (int)v < 10000)
            .OrderByDescending(v => (int)v)
            .Select(v => VB.LanguageVersionFacts.ToDisplayString(v));
        return ["latest", .. numbered];
    }

    Document GetDocument(string code, string? version, bool release = false)
    {
        var normalized = string.IsNullOrWhiteSpace(version) ? "latest" : version.Trim().ToLowerInvariant();
        var key = release ? normalized + "|release" : normalized;
        if (!_documents.TryGetValue(key, out var docId))
        {
            lock (_gate)
            {
                if (!_documents.TryGetValue(key, out docId))
                {
                    docId = CreateProject(normalized, release);
                    _documents[key] = docId;
                }
            }
        }

        return _workspace.CurrentSolution.WithDocumentText(docId, SourceText.From(code, System.Text.Encoding.UTF8)).GetDocument(docId)!;
    }

    DocumentId CreateProject(string version, bool release)
    {
        var optimization = release ? OptimizationLevel.Release : OptimizationLevel.Debug;
        var projectId = ProjectId.CreateNewId();
        ParseOptions parse;
        CompilationOptions compilation;
        var extraDocs = new List<(string Name, string Text)>();

        if (IsCSharp)
        {
            if (!CS.LanguageVersionFacts.TryParse(version, out var lv)) lv = CS.LanguageVersion.Latest;
            var effective = CS.LanguageVersionFacts.MapSpecifiedToEffectiveVersion(lv);
            parse = new CS.CSharpParseOptions(lv, DocumentationMode.Parse,
                preprocessorSymbols: PreprocessorSymbols(release));
            compilation = new CS.CSharpCompilationOptions(OutputKind.ConsoleApplication,
                allowUnsafe: true,
                optimizationLevel: optimization,
                warningLevel: 9999,
                nullableContextOptions: effective >= CS.LanguageVersion.CSharp8 ? NullableContextOptions.Enable : NullableContextOptions.Disable,
                specificDiagnosticOptions: new Dictionary<string, ReportDiagnostic>
                {
                    ["CS1701"] = ReportDiagnostic.Suppress,
                    ["CS1702"] = ReportDiagnostic.Suppress,
                });
            if (effective >= CS.LanguageVersion.CSharp10) extraDocs.Add(("ImplicitUsings.g.cs", ImplicitUsings));
        }
        else
        {
            var lv = VB.LanguageVersion.Latest;
            if (!VB.LanguageVersionFacts.TryParse(version, ref lv)) lv = VB.LanguageVersion.Latest;
            parse = new VB.VisualBasicParseOptions(lv, DocumentationMode.Parse,
                preprocessorSymbols: PreprocessorSymbols(release).Select(s => new KeyValuePair<string, object>(s, true))
                    .Append(new("_MyType", "Empty")));
            compilation = new VB.VisualBasicCompilationOptions(OutputKind.ConsoleApplication,
                globalImports: VB.GlobalImport.Parse(VbImports),
                optionStrict: VB.OptionStrict.Off,
                optionInfer: true,
                optionExplicit: true,
                optionCompareText: false,
                optimizationLevel: optimization,
                specificDiagnosticOptions: new[] { "41999", "42016", "42017", "42018", "42019", "42020", "42021", "42022", "42032", "42036" }
                    .ToDictionary(id => "BC" + id, _ => ReportDiagnostic.Suppress));
        }

        var ext = IsCSharp ? ".cs" : ".vb";
        var docId = DocumentId.CreateNewId(projectId);
        var solution = _workspace.CurrentSolution
            .AddProject(ProjectInfo.Create(projectId, VersionStamp.Create(), $"Program-{Id}-{version}{(release ? "-release" : "")}", "Program", LanguageName,
                compilationOptions: compilation, parseOptions: parse, metadataReferences: _env.References))
            .AddDocument(docId, "Program" + ext, SourceText.From("", System.Text.Encoding.UTF8), filePath: "Program" + ext);
        foreach (var (name, text) in extraDocs)
            solution = solution.AddDocument(DocumentId.CreateNewId(projectId), name, SourceText.From(text, System.Text.Encoding.UTF8), filePath: name);
        if (!_workspace.TryApplyChanges(solution)) throw new InvalidOperationException("Could not create the workspace project.");
        return docId;
    }

    /// <summary>The symbols the SDK defines for a console app (DEBUG only in the Debug configuration).</summary>
    internal static string[] PreprocessorSymbols(bool release)
    {
        var major = Environment.Version.Major;
        var symbols = new List<string> { "TRACE", "NET", "NETCOREAPP", $"NET{major}_0" };
        if (!release) symbols.Insert(0, "DEBUG");
        for (var v = 5; v <= major; v++) symbols.Add($"NET{v}_0_OR_GREATER");
        return [.. symbols];
    }

    public async Task<DiagnosticInfo[]> DiagnoseAsync(string code, string? version, CancellationToken ct)
    {
        var doc = GetDocument(code, version);
        var compilation = await doc.Project.GetCompilationAsync(ct).ConfigureAwait(false);
        var tree = await doc.GetSyntaxTreeAsync(ct).ConfigureAwait(false);
        return ToInfos(compilation!.GetDiagnostics(ct), tree!);
    }

    static DiagnosticInfo[] ToInfos(IEnumerable<Diagnostic> diagnostics, SyntaxTree tree) =>
        diagnostics
            .Where(d => d.Severity != DiagnosticSeverity.Hidden)
            .Where(d => !d.Location.IsInSource || d.Location.SourceTree == tree)
            .OrderBy(d => d.Location.SourceSpan.Start)
            .Select(d =>
            {
                var span = d.Location.IsInSource ? d.Location.GetLineSpan() : default;
                return new DiagnosticInfo(
                    d.Severity switch
                    {
                        DiagnosticSeverity.Error => "error",
                        DiagnosticSeverity.Warning => "warning",
                        _ => "info",
                    },
                    d.Id,
                    d.GetMessage(),
                    span.StartLinePosition.Line, span.StartLinePosition.Character,
                    span.EndLinePosition.Line, span.EndLinePosition.Character);
            })
            .ToArray();

    public async Task<CompletionResult> CompleteAsync(string code, string? version, int line, int column, CancellationToken ct)
    {
        var doc = GetDocument(code, version);
        var text = await doc.GetTextAsync(ct).ConfigureAwait(false);
        var position = ToPosition(text, line, column);
        var service = CompletionService.GetService(doc);
        if (service is null) return CompletionResult.Empty(line, column);

        var list = await service.GetCompletionsAsync(doc, position, cancellationToken: ct).ConfigureAwait(false);
        var span = list.Span;
        var typed = text.ToString(TextSpan.FromBounds(span.Start, Math.Max(span.Start, position)));
        var items = list.ItemsList
            .Where(i => typed.Length == 0 || Fuzzy.IsMatch(i.FilterText, typed))
            .Select(i => new CompletionEntry(
                i.DisplayTextPrefix + i.DisplayText + i.DisplayTextSuffix,
                i.Properties.TryGetValue("InsertionText", out var insert) ? insert : i.DisplayText,
                KindOf(i.Tags),
                i.InlineDescription,
                i.SortText))
            .ToArray();

        var start = text.Lines.GetLinePosition(span.Start);
        var end = text.Lines.GetLinePosition(Math.Max(span.End, position));
        return new CompletionResult(items, start.Line, start.Character, end.Line, end.Character);
    }

    public async Task<string> DescribeAsync(string code, string? version, int line, int column, string label, CancellationToken ct)
    {
        var doc = GetDocument(code, version);
        var text = await doc.GetTextAsync(ct).ConfigureAwait(false);
        var service = CompletionService.GetService(doc);
        if (service is null) return "";
        var list = await service.GetCompletionsAsync(doc, ToPosition(text, line, column), cancellationToken: ct).ConfigureAwait(false);
        var item = list.ItemsList.FirstOrDefault(i => i.DisplayTextPrefix + i.DisplayText + i.DisplayTextSuffix == label);
        if (item is null) return "";
        var description = await service.GetDescriptionAsync(doc, item, ct).ConfigureAwait(false);
        return description?.Text ?? "";
    }

    /// <summary>The symbol at a position (or just before it, for a caret right after a name): its description and
    /// where it is declared and used in the document. Null when there is no named symbol there.</summary>
    public async Task<SymbolInfo?> SymbolAsync(string code, string? version, int line, int column, CancellationToken ct)
    {
        var doc = GetDocument(code, version);
        var found = await FindSymbolAsync(doc, line, column, ct).ConfigureAwait(false);
        if (found is not var (symbol, token)) return null;
        var tree = (await doc.GetSyntaxTreeAsync(ct).ConfigureAwait(false))!;
        var text = await doc.GetTextAsync(ct).ConfigureAwait(false);

        var spans = new Dictionary<TextSpan, bool>();
        foreach (var location in symbol.Locations)
            if (location.IsInSource && location.SourceTree == tree) spans[location.SourceSpan] = true;
        var references = await SymbolFinder.FindReferencesAsync(symbol, doc.Project.Solution, ImmutableHashSet.Create(doc), ct).ConfigureAwait(false);
        foreach (var r in references)
        {
            foreach (var location in r.Definition.Locations)
                if (location.IsInSource && location.SourceTree == tree) spans[location.SourceSpan] = true;
            foreach (var location in r.Locations)
                if (location.Document.Id == doc.Id && !location.IsImplicit) spans.TryAdd(location.Location.SourceSpan, false);
        }

        var declaredHere = symbol.Locations.Any(l => l.IsInSource && l.SourceTree == tree);
        var name = token.ValueText;
        var reason = declaredHere ? ""
            : symbol.Locations.Any(l => l.IsInSource) ? $"'{name}'은(는) 이 파일 밖에 정의되어 있어 이름을 바꿀 수 없습니다."
            : $"'{name}'은(는) {symbol.ContainingAssembly?.Name ?? "참조 어셈블리"}에 정의되어 있어 이름을 바꿀 수 없습니다.";
        if (declaredHere && symbol.IsImplicitlyDeclared) reason = $"'{name}'은(는) 컴파일러가 만든 기호라 이름을 바꿀 수 없습니다.";

        return new SymbolInfo(
            name,
            KindName(symbol),
            symbol.ToDisplayString(SymbolDisplayFormat.MinimallyQualifiedFormat),
            Summary(symbol.GetDocumentationCommentXml(cancellationToken: ct)),
            reason.Length == 0,
            reason,
            declaredHere ? "" : symbol.ContainingAssembly?.Name ?? "",
            spans.OrderBy(p => p.Key.Start).Select(p =>
            {
                var span = text.Lines.GetLinePositionSpan(p.Key);
                return new SymbolSpan(span.Start.Line, span.Start.Character, span.End.Line, span.End.Character, p.Value);
            }).ToArray());
    }

    /// <summary>Renames the symbol at a position throughout the document, as Visual Studio does (Roslyn's renamer,
    /// which also resolves conflicts the new name would cause).</summary>
    public async Task<EditResult> RenameAsync(string code, string? version, int line, int column, string newName, CancellationToken ct)
    {
        newName = newName.Trim();
        if (!IsValidIdentifier(newName)) return EditResult.Fail($"'{newName}'은(는) 올바른 식별자가 아닙니다.");
        var doc = GetDocument(code, version);
        var found = await FindSymbolAsync(doc, line, column, ct).ConfigureAwait(false);
        if (found is not var (symbol, _)) return EditResult.Fail("이 위치에는 이름을 바꿀 기호가 없습니다.");
        var tree = (await doc.GetSyntaxTreeAsync(ct).ConfigureAwait(false))!;
        if (!symbol.Locations.Any(l => l.IsInSource && l.SourceTree == tree) || symbol.IsImplicitlyDeclared)
            return EditResult.Fail($"'{symbol.Name}'은(는) 이 파일에 정의되어 있지 않아 이름을 바꿀 수 없습니다.");

        var before = await ErrorCountAsync(doc, ct).ConfigureAwait(false);
        var solution = await Renamer.RenameSymbolAsync(doc.Project.Solution, symbol, new SymbolRenameOptions(), newName, ct).ConfigureAwait(false);
        var renamed = solution.GetDocument(doc.Id)!;
        var result = EditResult.Ok((await renamed.GetTextAsync(ct).ConfigureAwait(false)).ToString().Replace("\r\n", "\n"));
        var after = await ErrorCountAsync(renamed, ct).ConfigureAwait(false);
        return after > before ? new EditResult(true, result.Code, "", $"이름을 바꾸면 오류가 {after - before}개 생깁니다.") : result;
    }

    /// <summary>Formats the document, or only lines <paramref name="startLine"/>..<paramref name="endLine"/>.</summary>
    public async Task<EditResult> FormatAsync(string code, string? version, int? startLine, int? endLine, CancellationToken ct)
    {
        var doc = GetDocument(code, version);
        var text = await doc.GetTextAsync(ct).ConfigureAwait(false);
        Document formatted;
        if (startLine is int first && endLine is int last && text.Lines.Count > 0)
        {
            first = Math.Clamp(first, 0, text.Lines.Count - 1);
            last = Math.Clamp(last, first, text.Lines.Count - 1);
            var span = TextSpan.FromBounds(text.Lines[first].Start, text.Lines[last].End);
            formatted = await Formatter.FormatAsync(doc, span, cancellationToken: ct).ConfigureAwait(false);
        }
        else
        {
            formatted = await Formatter.FormatAsync(doc, cancellationToken: ct).ConfigureAwait(false);
        }
        return EditResult.Ok((await formatted.GetTextAsync(ct).ConfigureAwait(false)).ToString().Replace("\r\n", "\n"));
    }

    async Task<(ISymbol Symbol, SyntaxToken Token)?> FindSymbolAsync(Document doc, int line, int column, CancellationToken ct)
    {
        var text = await doc.GetTextAsync(ct).ConfigureAwait(false);
        var root = (await doc.GetSyntaxRootAsync(ct).ConfigureAwait(false))!;
        var model = (await doc.GetSemanticModelAsync(ct).ConfigureAwait(false))!;
        var position = ToPosition(text, line, column);
        foreach (var at in new[] { position, position - 1 })
        {
            if (at < 0) continue;
            var token = root.FindToken(at);
            if (!IsIdentifier(token) || at < token.Span.Start || at > token.Span.End) continue;
            var symbol = await SymbolFinder.FindSymbolAtPositionAsync(model, token.SpanStart, doc.Project.Solution.Workspace, ct).ConfigureAwait(false);
            symbol ??= model.GetDeclaredSymbol(token.Parent!, ct);
            if (symbol is null) continue;
            if (symbol is IMethodSymbol { ReducedFrom: { } reduced }) symbol = reduced;
            if (symbol is IMethodSymbol { MethodKind: MethodKind.Constructor or MethodKind.StaticConstructor } ctor) symbol = ctor.ContainingType;
            if (symbol is IAliasSymbol alias) symbol = alias.Target;
            return (symbol.OriginalDefinition, token);
        }
        return null;
    }

    bool IsIdentifier(SyntaxToken token) => IsCSharp
        ? CS.CSharpExtensions.Kind(token) == CS.SyntaxKind.IdentifierToken
        : VB.VisualBasicExtensions.Kind(token) == VB.SyntaxKind.IdentifierToken;

    bool IsValidIdentifier(string name)
    {
        if (IsCSharp)
        {
            var bare = name.StartsWith('@') ? name[1..] : name;
            return CS.SyntaxFacts.IsValidIdentifier(bare) &&
                (name.StartsWith('@') || CS.SyntaxFacts.GetKeywordKind(name) == CS.SyntaxKind.None);
        }
        var plain = name.StartsWith('[') && name.EndsWith(']') ? name[1..^1] : name;
        return VB.SyntaxFacts.IsValidIdentifier(plain) && (plain != name || VB.SyntaxFacts.GetKeywordKind(name) == VB.SyntaxKind.None);
    }

    static async Task<int> ErrorCountAsync(Document doc, CancellationToken ct)
    {
        var compilation = await doc.Project.GetCompilationAsync(ct).ConfigureAwait(false);
        return compilation!.GetDiagnostics(ct).Count(d => d.Severity == DiagnosticSeverity.Error);
    }

    static string KindName(ISymbol symbol) => symbol switch
    {
        INamedTypeSymbol t => t.TypeKind switch
        {
            TypeKind.Class => t.IsRecord ? "record" : "class",
            TypeKind.Struct => t.IsRecord ? "record struct" : "struct",
            TypeKind.Interface => "interface",
            TypeKind.Enum => "enum",
            TypeKind.Delegate => "delegate",
            _ => "type",
        },
        IMethodSymbol m => m.MethodKind is MethodKind.LocalFunction ? "local function" : "method",
        IPropertySymbol => "property",
        IFieldSymbol f => f.IsConst ? "constant" : f.ContainingType?.TypeKind == TypeKind.Enum ? "enum member" : "field",
        IEventSymbol => "event",
        ILocalSymbol l => l.IsConst ? "local constant" : "local",
        IParameterSymbol => "parameter",
        ITypeParameterSymbol => "type parameter",
        INamespaceSymbol => "namespace",
        ILabelSymbol => "label",
        IRangeVariableSymbol => "range variable",
        _ => symbol.Kind.ToString().ToLowerInvariant(),
    };

    /// <summary>The summary of an XML documentation comment, as plain text.</summary>
    static string Summary(string? xml)
    {
        if (string.IsNullOrWhiteSpace(xml)) return "";
        try
        {
            var element = System.Xml.Linq.XElement.Parse(xml.Trim().StartsWith('<') ? xml : $"<doc>{xml}</doc>");
            var summary = element.Element("summary") ?? (element.Name == "summary" ? element : null);
            if (summary is null) return "";
            var parts = summary.Nodes().Select(n => n switch
            {
                System.Xml.Linq.XText t => t.Value,
                System.Xml.Linq.XElement e when e.Attribute("cref") is { } cref => ShortCref(cref.Value),
                System.Xml.Linq.XElement e when e.Attribute("langword") is { } word => word.Value,
                System.Xml.Linq.XElement e when e.Attribute("name") is { } param => param.Value,
                System.Xml.Linq.XElement e => e.Value,
                _ => "",
            });
            return System.Text.RegularExpressions.Regex.Replace(string.Concat(parts), @"\s+", " ").Trim();
        }
        catch (System.Xml.XmlException)
        {
            return "";
        }
    }

    static string ShortCref(string cref)
    {
        var name = cref.Length > 2 && cref[1] == ':' ? cref[2..] : cref;
        var paren = name.IndexOf('(');
        if (paren >= 0) name = name[..paren];
        var dot = name.LastIndexOf('.');
        return dot >= 0 ? name[(dot + 1)..] : name;
    }

    public async Task<CompileOutput> CompileAsync(string code, string? version, string outputPath, bool release, CancellationToken ct)
    {
        var doc = GetDocument(code, version, release);
        var compilation = (await doc.Project.GetCompilationAsync(ct).ConfigureAwait(false))!;
        var tree = (await doc.GetSyntaxTreeAsync(ct).ConfigureAwait(false))!;
        await using var file = File.Create(outputPath);
        var result = compilation.Emit(file,
            options: new EmitOptions(debugInformationFormat: DebugInformationFormat.Embedded),
            cancellationToken: ct);
        return new CompileOutput(result.Success, ToInfos(result.Diagnostics, tree));
    }

    /// <summary>Compiles the program instrumented for the debugger (see <see cref="DebugInstrumenter"/>), against
    /// <paramref name="debuggeePath"/>. Errors here mean the instrumentation failed, not the user's code: compile
    /// with <see cref="CompileAsync"/> first.</summary>
    public async Task<(bool Success, DebugMap? Map, string? Error)> CompileForDebugAsync(string code, string? version, string outputPath,
        bool release, string debuggeePath, CancellationToken ct)
    {
        var doc = GetDocument(code, version, release);
        var compilation = (await doc.Project.GetCompilationAsync(ct).ConfigureAwait(false))!;
        var tree = (await doc.GetSyntaxTreeAsync(ct).ConfigureAwait(false))!;
        var model = compilation.GetSemanticModel(tree);
        var (text, map) = IsCSharp ? DebugInstrumenter.InstrumentCSharp(model, ct) : DebugInstrumenter.InstrumentVisualBasic(model, ct);
        if (Environment.GetEnvironmentVariable("DOTPAD_DEBUG_DUMP") is { Length: > 0 } dump) File.WriteAllText(dump, text.ToString());
        var instrumented = compilation
            .ReplaceSyntaxTree(tree, tree.WithChangedText(text))
            .AddReferences(MetadataReference.CreateFromFile(debuggeePath));
        instrumented = instrumented.WithOptions(instrumented.Options
            .WithOptimizationLevel(OptimizationLevel.Debug)
            .WithGeneralDiagnosticOption(ReportDiagnostic.Suppress));
        await using var file = File.Create(outputPath);
        var result = instrumented.Emit(file, options: new EmitOptions(debugInformationFormat: DebugInformationFormat.Embedded), cancellationToken: ct);
        if (result.Success) return (true, map, null);
        var first = result.Diagnostics.FirstOrDefault(d => d.Severity == DiagnosticSeverity.Error);
        var line = first?.Location.GetLineSpan().StartLinePosition.Line ?? 0;
        var source = text.Lines.Count > line ? text.Lines[line].ToString() : "";
        return (false, null, $"{first}\n{source}");
    }

    static int ToPosition(SourceText text, int line, int column)
    {
        if (line < 0) return 0;
        if (line >= text.Lines.Count) return text.Length;
        var l = text.Lines[line];
        return l.Start + Math.Clamp(column, 0, l.End - l.Start);
    }

    static string KindOf(ImmutableArray<string> tags)
    {
        foreach (var tag in tags)
        {
            switch (tag)
            {
                case WellKnownTags.Class: case WellKnownTags.Module: return tag == WellKnownTags.Module ? "module" : "class";
                case WellKnownTags.Structure: return "struct";
                case WellKnownTags.Interface: return "interface";
                case WellKnownTags.Enum: return "enum";
                case WellKnownTags.EnumMember: return "enumMember";
                case WellKnownTags.Delegate: return "delegate";
                case WellKnownTags.Namespace: return "namespace";
                case WellKnownTags.Method: case WellKnownTags.ExtensionMethod: return "method";
                case WellKnownTags.Property: return "property";
                case WellKnownTags.Field: return "field";
                case WellKnownTags.Event: return "event";
                case WellKnownTags.Constant: return "constant";
                case WellKnownTags.Local: case WellKnownTags.Parameter: case WellKnownTags.RangeVariable: return "local";
                case WellKnownTags.TypeParameter: return "typeParameter";
                case WellKnownTags.Keyword: return "keyword";
                case WellKnownTags.Snippet: return "snippet";
            }
        }
        return "text";
    }
}

/// <summary>Subsequence matching with a case-insensitive anchor on the first character.</summary>
public static class Fuzzy
{
    public static bool IsMatch(string candidate, string typed)
    {
        if (typed.Length == 0) return true;
        if (candidate.Length == 0 || char.ToLowerInvariant(candidate[0]) != char.ToLowerInvariant(typed[0])) return false;
        var j = 1;
        for (var i = 1; i < candidate.Length && j < typed.Length; i++)
            if (char.ToLowerInvariant(candidate[i]) == char.ToLowerInvariant(typed[j])) j++;
        return j == typed.Length;
    }
}
