using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security;
using System.Text;

namespace DotPad.Server.Services;

/// <summary>
/// Builds a program with .NET Native AOT: writes a small SDK project around the code and runs
/// <c>dotnet publish -p:PublishAot=true</c>. This needs the full .NET SDK (MSBuild), the platform's native
/// toolchain (clang or gcc on Linux, Xcode command line tools on macOS, Visual C++ build tools on Windows) and,
/// the first time, network access to download the ILCompiler package from NuGet.
/// </summary>
public sealed class AotBuilder(DotNetEnvironment env, DotPadOptions options, ILogger<AotBuilder> log)
{
    readonly SemaphoreSlim _gate = new(1, 1);
    readonly Lazy<(bool Available, string? Reason, string? Linker)> _availability = new(() => Probe(env, options));

    /// <summary>Null when Native AOT builds work here; otherwise why not: <c>disabled</c>, <c>android</c>,
    /// <c>no-sdk</c> (no MSBuild, e.g. a slim desktop bundle) or <c>no-toolchain</c>.</summary>
    public string? UnavailableReason => _availability.Value.Reason;

    public bool Available => _availability.Value.Available;

    public sealed record Result(string? Executable, long ElapsedMs);

    /// <summary>Builds <paramref name="code"/> and copies the native executable into <paramref name="outputDir"/>.
    /// Build output is reported line by line through <paramref name="output"/>.</summary>
    public async Task<Result> BuildAsync(string language, string code, string? version, bool release, string outputDir,
        Action<string> output, CancellationToken ct)
    {
        var sw = Stopwatch.StartNew();
        var key = $"{language}-{(release ? "release" : "debug")}-{Sanitize(version)}";
        var dir = Path.Combine(Path.GetTempPath(), "dotpad", "aot", key);

        if (!await _gate.WaitAsync(0, ct))
        {
            output("Waiting for another Native AOT build to finish...");
            await _gate.WaitAsync(ct);
        }
        try
        {
            Directory.CreateDirectory(dir);
            WriteProject(dir, language, code, version, release);
            var publish = Path.Combine(dir, "publish");
            if (Directory.Exists(publish)) Directory.Delete(publish, true);

            var psi = new ProcessStartInfo(Path.Combine(env.DotnetRoot, OperatingSystem.IsWindows() ? "dotnet.exe" : "dotnet"))
            {
                WorkingDirectory = dir,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8,
                UseShellExecute = false,
                CreateNoWindow = true,
            };
            foreach (var arg in new[]
            {
                "publish", ProjectFile(language), "-c", release ? "Release" : "Debug", "-r", RuntimeInformation.RuntimeIdentifier,
                "-o", publish, "-nologo", "-v:q", "-clp:NoSummary", "-p:GenerateFullPaths=false",
            })
            {
                psi.ArgumentList.Add(arg);
            }
            if (_availability.Value.Linker is { } linker) psi.ArgumentList.Add($"-p:CppCompilerAndLinker={linker}");
            psi.Environment["DOTNET_ROOT"] = env.DotnetRoot;
            psi.Environment["DOTNET_NOLOGO"] = "1";
            psi.Environment["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1";
            psi.Environment["DOTNET_SKIP_FIRST_TIME_EXPERIENCE"] = "1";
            psi.Environment["DOTNET_GENERATE_ASPNET_CERTIFICATE"] = "false";
            psi.Environment["MSBuildEnableWorkloadResolver"] = "false";
            foreach (var name in new[] { "DOTNET_STARTUP_HOOKS", "DOTPAD_TOKEN", "ASPNETCORE_URLS", "DOTPAD_DOTNET_HOST" })
                psi.Environment.Remove(name);

            using var process = Process.Start(psi) ?? throw new InvalidOperationException("Could not start dotnet publish.");
            using var kill = ct.Register(() => { try { process.Kill(true); } catch { } });
            using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(10));
            using var killOnTimeout = timeout.Token.Register(() => { try { process.Kill(true); } catch { } });

            async Task Pump(StreamReader reader)
            {
                while (await reader.ReadLineAsync(CancellationToken.None) is { } line)
                {
                    line = line.Replace(dir + Path.DirectorySeparatorChar, "").TrimEnd();
                    if (line.Length > 0) output(line.TrimStart());
                }
            }

            await Task.WhenAll(Pump(process.StandardOutput), Pump(process.StandardError), process.WaitForExitAsync(CancellationToken.None));
            ct.ThrowIfCancellationRequested();
            if (timeout.IsCancellationRequested) output("The Native AOT build took longer than 10 minutes and was stopped.");

            var exe = Path.Combine(publish, OperatingSystem.IsWindows() ? "Program.exe" : "Program");
            log.LogInformation("Native AOT build of {Key}: exit {Code} in {Elapsed} ms", key, process.ExitCode, sw.ElapsedMilliseconds);
            if (process.ExitCode != 0 || !File.Exists(exe)) return new(null, sw.ElapsedMilliseconds);

            var target = Path.Combine(outputDir, Path.GetFileName(exe));
            File.Copy(exe, target, true);
            return new(target, sw.ElapsedMilliseconds);
        }
        finally
        {
            _gate.Release();
        }
    }

    static string ProjectFile(string language) => language switch
    {
        "fsharp" => "Program.fsproj",
        "vb" => "Program.vbproj",
        _ => "Program.csproj",
    };

    static string Sanitize(string? version) =>
        string.IsNullOrWhiteSpace(version) ? "latest" : new string(version.Trim().ToLowerInvariant().Select(c => char.IsLetterOrDigit(c) || c == '.' ? c : '_').ToArray());

    void WriteProject(string dir, string language, string code, string? version, bool release)
    {
        var langVersion = SecurityElement.Escape(string.IsNullOrWhiteSpace(version) ? "latest" : version.Trim());
        var common = $"""
                <OutputType>Exe</OutputType>
                <TargetFramework>{env.TargetFramework}</TargetFramework>
                <AssemblyName>Program</AssemblyName>
                <RootNamespace>Program</RootNamespace>
                <PublishAot>true</PublishAot>
                <SelfContained>true</SelfContained>
                <LangVersion>{langVersion}</LangVersion>
                <Optimize>{(release ? "true" : "false")}</Optimize>
                <InvariantGlobalization>{(DotNetEnvironment.IsAndroid ? "true" : "false")}</InvariantGlobalization>
                <SatelliteResourceLanguages>en</SatelliteResourceLanguages>
                <GenerateDocumentationFile>false</GenerateDocumentationFile>
                <TreatWarningsAsErrors>false</TreatWarningsAsErrors>
                <StripSymbols>true</StripSymbols>
                <EnableDefaultCompileItems>false</EnableDefaultCompileItems>
        """;

        string project;
        switch (language)
        {
            case "csharp":
                File.WriteAllText(Path.Combine(dir, "Program.cs"), code);
                project = $"""
                    <Project Sdk="Microsoft.NET.Sdk">
                      <PropertyGroup>
                    {common}
                        <ImplicitUsings>{(RoslynLanguage.UsesImplicitUsings(version) ? "enable" : "disable")}</ImplicitUsings>
                        <Nullable>{(RoslynLanguage.UsesNullable(version) ? "enable" : "disable")}</Nullable>
                        <AllowUnsafeBlocks>true</AllowUnsafeBlocks>
                        <NoWarn>$(NoWarn);CS1701;CS1702</NoWarn>
                      </PropertyGroup>
                      <ItemGroup>
                        <Compile Include="Program.cs" />
                      </ItemGroup>
                    </Project>
                    """;
                break;
            case "vb":
                File.WriteAllText(Path.Combine(dir, "Program.vb"), code);
                project = $"""
                    <Project Sdk="Microsoft.NET.Sdk">
                      <PropertyGroup>
                    {common}
                        <OptionStrict>Off</OptionStrict>
                        <OptionInfer>On</OptionInfer>
                        <OptionExplicit>On</OptionExplicit>
                        <OptionCompare>Binary</OptionCompare>
                        <MyType>Empty</MyType>
                        <NoWarn>$(NoWarn);41999;42016;42017;42018;42019;42020;42021;42022;42032;42036</NoWarn>
                      </PropertyGroup>
                      <ItemGroup>
                        <Import Remove="@(Import)" />
                    {string.Join("\n", RoslynLanguage.VisualBasicImports.Select(i => $"    <Import Include=\"{i}\" />"))}
                        <Compile Include="Program.vb" />
                      </ItemGroup>
                    </Project>
                    """;
                break;
            case "fsharp":
                File.WriteAllText(Path.Combine(dir, "Program.fs"), code);
                project = $"""
                    <Project Sdk="Microsoft.NET.Sdk">
                      <PropertyGroup>
                    {common}
                        <WarningLevel>3</WarningLevel>
                        <NoWarn>$(NoWarn);3370</NoWarn>
                      </PropertyGroup>
                      <ItemGroup>
                        <Compile Include="Program.fs" />
                      </ItemGroup>
                    </Project>
                    """;
                break;
            default:
                throw new ArgumentException($"Unsupported language '{language}'.");
        }

        // The SDK picks the compiler from the project's extension. A fixed name keeps restore and incremental build
        // state between runs.
        var path = Path.Combine(dir, ProjectFile(language));
        if (!File.Exists(path) || File.ReadAllText(path) != project) File.WriteAllText(path, project);
    }

    static (bool, string?, string?) Probe(DotNetEnvironment env, DotPadOptions options)
    {
        if (!options.NativeAot) return (false, "disabled", null);
        if (DotNetEnvironment.IsAndroid) return (false, "android", null);
        if (env.SdkVersion is null || !File.Exists(Path.Combine(env.DotnetRoot, "sdk", env.SdkVersion, "MSBuild.dll")))
            return (false, "no-sdk", null);

        if (OperatingSystem.IsWindows())
        {
            var vswhere = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
                "Microsoft Visual Studio", "Installer", "vswhere.exe");
            var path = File.Exists(vswhere)
                ? Run(vswhere, "-latest", "-products", "*", "-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64", "-property", "installationPath")
                : null;
            return string.IsNullOrWhiteSpace(path) ? (false, "no-toolchain", null) : (true, null, null);
        }
        if (OperatingSystem.IsMacOS())
            return string.IsNullOrWhiteSpace(Run("/usr/bin/xcrun", "--find", "clang")) ? (false, "no-toolchain", null) : (true, null, null);

        if (FindOnPath("clang") is not null) return (true, null, null);
        if (FindOnPath("gcc") is not null) return (true, null, "gcc");
        return (false, "no-toolchain", null);
    }

    static string? FindOnPath(string name) =>
        (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .Select(d => Path.Combine(d, name)).FirstOrDefault(File.Exists);

    static string? Run(string file, params string[] args)
    {
        try
        {
            var psi = new ProcessStartInfo(file) { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true };
            foreach (var a in args) psi.ArgumentList.Add(a);
            using var p = Process.Start(psi);
            if (p is null) return null;
            var text = p.StandardOutput.ReadToEnd();
            if (!p.WaitForExit(15000)) { p.Kill(); return null; }
            return p.ExitCode == 0 ? text.Trim() : null;
        }
        catch
        {
            return null;
        }
    }
}
