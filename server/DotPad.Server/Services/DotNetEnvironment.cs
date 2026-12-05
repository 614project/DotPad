using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;
using System.Runtime.InteropServices;
using Microsoft.CodeAnalysis;

namespace DotPad.Server.Services;

/// <summary>Locates the .NET installation the server runs on: the host executable used to launch
/// user programs and the reference assemblies they are compiled against.</summary>
public sealed class DotNetEnvironment
{
    public string DotnetRoot { get; }
    public string HostPath { get; }
    public string RuntimeVersion { get; }
    public string TargetFramework { get; }
    public string? SdkVersion { get; }
    public string ReferenceDirectory { get; }
    public string FSharpCorePath { get; }
    public IReadOnlyList<string> ReferencePaths { get; }
    public IReadOnlyList<MetadataReference> References { get; }

    public DotNetEnvironment(ILogger<DotNetEnvironment> log)
    {
        var runtimeDir = RuntimeEnvironment.GetRuntimeDirectory().TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        DotnetRoot = Environment.GetEnvironmentVariable("DOTPAD_DOTNET_ROOT") is { Length: > 0 } r
            ? r
            : Path.GetFullPath(Path.Combine(runtimeDir, "..", "..", ".."));
        HostPath = Path.Combine(DotnetRoot, OperatingSystem.IsWindows() ? "dotnet.exe" : "dotnet");
        RuntimeVersion = Path.GetFileName(runtimeDir);
        TargetFramework = $"net{Environment.Version.Major}.{Environment.Version.Minor}";

        var sdkDir = Path.Combine(DotnetRoot, "sdk");
        SdkVersion = Directory.Exists(sdkDir)
            ? Directory.GetDirectories(sdkDir).Select(Path.GetFileName)
                .Where(n => n!.StartsWith($"{Environment.Version.Major}.", StringComparison.Ordinal))
                .OrderByDescending(n => n, StringComparer.Ordinal).FirstOrDefault()
            : null;

        ReferenceDirectory = FindReferencePack() ?? runtimeDir;
        ReferencePaths = Directory.GetFiles(ReferenceDirectory, "*.dll").Where(IsManagedAssembly).OrderBy(p => p).ToArray();
        FSharpCorePath = Path.Combine(AppContext.BaseDirectory, "FSharp.Core.dll");

        References = ReferencePaths.Select(p =>
        {
            var xml = Path.ChangeExtension(p, ".xml");
            return (MetadataReference)MetadataReference.CreateFromFile(p,
                documentation: File.Exists(xml) ? XmlDocumentationProvider.CreateFromFile(xml) : null);
        }).ToArray();

        log.LogInformation(".NET root {Root}, runtime {Runtime}, SDK {Sdk}, references from {Refs} ({Count})",
            DotnetRoot, RuntimeVersion, SdkVersion ?? "-", ReferenceDirectory, ReferencePaths.Count);
    }

    string? FindReferencePack()
    {
        var packs = Path.Combine(DotnetRoot, "packs", "Microsoft.NETCore.App.Ref");
        if (!Directory.Exists(packs)) return null;
        var prefix = $"{Environment.Version.Major}.{Environment.Version.Minor}.";
        return Directory.GetDirectories(packs)
            .Where(d => Path.GetFileName(d).StartsWith(prefix, StringComparison.Ordinal))
            .OrderByDescending(d => Version.TryParse(Path.GetFileName(d).Split('-')[0], out var v) ? v : new Version())
            .Select(d => Path.Combine(d, "ref", TargetFramework))
            .FirstOrDefault(Directory.Exists);
    }

    static bool IsManagedAssembly(string path)
    {
        try
        {
            using var stream = File.OpenRead(path);
            using var pe = new PEReader(stream);
            return pe.HasMetadata && pe.GetMetadataReader().IsAssembly;
        }
        catch
        {
            return false;
        }
    }

    /// <summary>runtimeconfig.json for a framework-dependent console app on the current runtime.</summary>
    public string RuntimeConfigJson =>
        $$"""
        {
          "runtimeOptions": {
            "tfm": "{{TargetFramework}}",
            "framework": { "name": "Microsoft.NETCore.App", "version": "{{RuntimeVersion}}" },
            "configProperties": {
              "System.Globalization.Invariant": false,
              "System.Runtime.TieredPGO": true
            }
          }
        }
        """;
}
