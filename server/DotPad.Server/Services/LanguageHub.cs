using DotPad.Contracts;
using DotPad.FSharp;

namespace DotPad.Server.Services;

public sealed record LanguageDescriptor(string Id, string Name, string Extension, IReadOnlyList<string> Versions, string DefaultVersion);

/// <summary>Routes requests to the service of each supported language.</summary>
public sealed class LanguageHub
{
    readonly RoslynLanguage _csharp;
    readonly RoslynLanguage _vb;
    readonly Lazy<FSharpService> _fsharp;
    readonly ILogger<LanguageHub> _log;

    public DotNetEnvironment Environment { get; }

    public LanguageHub(DotNetEnvironment env, ILogger<LanguageHub> log)
    {
        Environment = env;
        _log = log;
        _csharp = new RoslynLanguage("csharp", env);
        _vb = new RoslynLanguage("vb", env);
        _fsharp = new Lazy<FSharpService>(() =>
            new FSharpService([.. env.ReferencePaths, env.FSharpCorePath]), LazyThreadSafetyMode.ExecutionAndPublication);
    }

    public IReadOnlyList<LanguageDescriptor> Languages =>
    [
        new("csharp", "C#", ".cs", _csharp.Versions, "latest"),
        new("fsharp", "F#", ".fs", FSharpService.LanguageVersions, "latest"),
        new("vb", "Visual Basic", ".vb", _vb.Versions, "latest"),
    ];

    public static string Normalize(string? language) => (language ?? "").Trim().ToLowerInvariant() switch
    {
        "c#" or "cs" or "csharp" => "csharp",
        "f#" or "fs" or "fsharp" => "fsharp",
        "vb" or "vbnet" or "vb.net" or "visualbasic" => "vb",
        var other => throw new ArgumentException($"Unsupported language '{other}'."),
    };

    RoslynLanguage Roslyn(string language) => language == "csharp" ? _csharp : _vb;

    public Task<DiagnosticInfo[]> DiagnoseAsync(string language, string code, string? version, CancellationToken ct) =>
        Normalize(language) switch
        {
            "fsharp" => _fsharp.Value.DiagnoseAsync(code, version ?? "latest", ct),
            var l => Roslyn(l).DiagnoseAsync(code, version, ct),
        };

    public async Task<CompletionResult> CompleteAsync(string language, string code, string? version, int line, int column, CancellationToken ct)
    {
        var lang = Normalize(language);
        if (lang != "fsharp") return await Roslyn(lang).CompleteAsync(code, version, line, column, ct);

        var result = await _fsharp.Value.CompleteAsync(code, version ?? "latest", line, column, ct);
        var lines = code.Split('\n');
        if (result.StartLine != result.EndLine || result.StartLine >= lines.Length) return result;
        var lineText = lines[result.StartLine];
        var end = Math.Min(result.EndColumn, lineText.Length);
        var typed = result.StartColumn < end ? lineText[result.StartColumn..end] : "";
        return typed.Length == 0 ? result : new CompletionResult(result.Items.Where(i => Fuzzy.IsMatch(i.Label, typed)).ToArray(), result.StartLine, result.StartColumn, result.EndLine, result.EndColumn);
    }

    public Task<string> DescribeAsync(string language, string code, string? version, int line, int column, string label, CancellationToken ct) =>
        Normalize(language) switch
        {
            "fsharp" => Task.FromResult(""),
            var l => Roslyn(l).DescribeAsync(code, version, line, column, label, ct),
        };

    /// <summary>The symbol at a position, with its uses in the document (rename, go to definition, references).</summary>
    public async Task<SymbolInfo?> SymbolAsync(string language, string code, string? version, int line, int column, CancellationToken ct) =>
        Normalize(language) switch
        {
            "fsharp" => await _fsharp.Value.SymbolAsync(code, version ?? "latest", line, column, ct),
            var l => await Roslyn(l).SymbolAsync(code, version, line, column, ct),
        };

    public Task<EditResult> RenameAsync(string language, string code, string? version, int line, int column, string newName, CancellationToken ct) =>
        Normalize(language) switch
        {
            "fsharp" => _fsharp.Value.RenameAsync(code, version ?? "latest", line, column, newName, ct),
            var l => Roslyn(l).RenameAsync(code, version, line, column, newName, ct),
        };

    /// <summary>Formats the document, or the lines <paramref name="startLine"/>..<paramref name="endLine"/> (C# and VB).</summary>
    public Task<EditResult> FormatAsync(string language, string code, string? version, int? startLine, int? endLine, CancellationToken ct) =>
        Normalize(language) switch
        {
            "fsharp" => Task.FromResult(EditResult.Fail("F# 코드 서식은 지원하지 않습니다.")),
            var l => Roslyn(l).FormatAsync(code, version, startLine, endLine, ct),
        };

    /// <summary>Compiles to an assembly; <paramref name="release"/> optimizes and leaves DEBUG undefined.</summary>
    public Task<CompileOutput> CompileAsync(string language, string code, string? version, string outputPath, bool release, CancellationToken ct) =>
        Normalize(language) switch
        {
            "fsharp" => _fsharp.Value.CompileAsync(code, version ?? "latest", outputPath, release, ct),
            var l => Roslyn(l).CompileAsync(code, version, outputPath, release, ct),
        };

    /// <summary>Compiles for the debugger (C# and VB only).</summary>
    public Task<(bool Success, DebugMap? Map, string? Error)> CompileForDebugAsync(string language, string code, string? version,
        string outputPath, bool release, string debuggeePath, CancellationToken ct) =>
        Normalize(language) switch
        {
            "fsharp" => Task.FromResult<(bool, DebugMap?, string?)>((false, null, "F# is not supported.")),
            var l => Roslyn(l).CompileForDebugAsync(code, version, outputPath, release, debuggeePath, ct),
        };

    /// <summary>JIT-compiles the hot paths of every language service in the background so the first
    /// keystroke and the first run do not pay for it.</summary>
    public async Task WarmUpAsync(CancellationToken ct)
    {
        var samples = new (string Lang, string Code)[]
        {
            ("csharp", "var xs = new List<int> { 1, 2, 3 };\nConsole.WriteLine(xs.Sum());\n"),
            ("vb", "Module Program\n    Sub Main()\n        Console.WriteLine(1)\n    End Sub\nEnd Module\n"),
            ("fsharp", "let xs = [1; 2; 3]\nprintfn \"%d\" (List.sum xs)\n"),
        };
        var dir = Path.Combine(Path.GetTempPath(), "dotpad", "warmup");
        Directory.CreateDirectory(dir);
        foreach (var (lang, code) in samples)
        {
            var sw = System.Diagnostics.Stopwatch.StartNew();
            try
            {
                await DiagnoseAsync(lang, code, null, ct);
                await CompleteAsync(lang, code, null, 1, 0, ct);
                await CompileAsync(lang, code, null, Path.Combine(dir, $"{lang}.dll"), false, ct);
                _log.LogInformation("Warmed up {Language} in {Elapsed} ms", lang, sw.ElapsedMilliseconds);
            }
            catch (Exception e) when (!ct.IsCancellationRequested)
            {
                _log.LogWarning(e, "Warm-up of {Language} failed", lang);
            }
        }
    }
}
