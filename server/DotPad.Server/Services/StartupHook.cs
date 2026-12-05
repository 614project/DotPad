using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.CSharp;

namespace DotPad.Server.Services;

/// <summary>A tiny assembly injected into every user program via DOTNET_STARTUP_HOOKS. It switches the
/// redirected console streams to UTF-8 so non-ASCII input and output survive on every OS (Windows would
/// otherwise use the OEM code page for pipes).</summary>
public static class StartupHook
{
    const string Source = """
        using System;
        using System.IO;
        using System.Text;

        internal static class StartupHook
        {
            public static void Initialize()
            {
                try
                {
                    var utf8 = new UTF8Encoding(false);
                    if (Console.IsInputRedirected)
                        Console.SetIn(new StreamReader(Console.OpenStandardInput(), utf8, false, 4096));
                    if (Console.IsOutputRedirected)
                        Console.SetOut(new StreamWriter(Console.OpenStandardOutput(), utf8, 4096) { AutoFlush = true });
                    if (Console.IsErrorRedirected)
                        Console.SetError(new StreamWriter(Console.OpenStandardError(), utf8, 1024) { AutoFlush = true });
                }
                catch
                {
                }
            }
        }
        """;

    public static string EnsureBuilt(DotNetEnvironment env)
    {
        var dir = Path.Combine(Path.GetTempPath(), "dotpad", "hook", env.RuntimeVersion);
        var path = Path.Combine(dir, "DotPad.StartupHook.dll");
        if (File.Exists(path)) return path;

        Directory.CreateDirectory(dir);
        var compilation = CSharpCompilation.Create("DotPad.StartupHook",
            [CSharpSyntaxTree.ParseText(Source)],
            env.References,
            new CSharpCompilationOptions(OutputKind.DynamicallyLinkedLibrary, optimizationLevel: OptimizationLevel.Release));
        var tmp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        using (var stream = File.Create(tmp))
        {
            var result = compilation.Emit(stream);
            if (!result.Success)
                throw new InvalidOperationException("Startup hook failed to compile: " + string.Join("; ", result.Diagnostics));
        }
        try { File.Move(tmp, path, overwrite: true); } catch (IOException) { File.Delete(tmp); }
        return path;
    }
}
