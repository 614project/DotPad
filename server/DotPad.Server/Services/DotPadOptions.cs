namespace DotPad.Server.Services;

/// <summary>Runtime configuration, read from command line switches and DOTPAD_* environment variables.</summary>
public sealed class DotPadOptions
{
    /// <summary>Desktop mode: bind to loopback on a free port, announce it on stdout and follow the parent's lifetime.</summary>
    public bool Desktop { get; init; }

    /// <summary>Process id of the launching application; the server exits when it disappears.</summary>
    public int? ParentPid { get; init; }

    /// <summary>Optional shared secret. When set every /api call must carry it.</summary>
    public string? Token { get; init; }

    /// <summary>Wall-clock limit for one program run, in seconds. 0 = unlimited.</summary>
    public int RunTimeoutSeconds { get; init; }

    /// <summary>Maximum characters of program output forwarded per run. 0 = unlimited.</summary>
    public long MaxOutputChars { get; init; }

    /// <summary>Managed heap limit applied to user programs, in MiB. 0 = unlimited.</summary>
    public int RunMemoryMb { get; init; }

    /// <summary>Number of programs that may run at the same time.</summary>
    public int MaxConcurrentRuns { get; init; } = 8;

    /// <summary>Folder with the Flutter web build that is served at "/".</summary>
    public string? WebRoot { get; init; }

    /// <summary>Explicit path to a Consolas font file that web/mobile clients can download.</summary>
    public string? ConsolasPath { get; init; }

    /// <summary>Whether runs may ask for a Native AOT build (needs the full SDK and a native toolchain).
    /// DOTPAD_NATIVE_AOT=0 turns it off, e.g. on shared servers where a build per run costs too much CPU.</summary>
    public bool NativeAot { get; init; } = true;

    public static DotPadOptions Load(string[] args)
    {
        string? Arg(string name)
        {
            for (var i = 0; i < args.Length; i++)
            {
                if (args[i] == name && i + 1 < args.Length) return args[i + 1];
                if (args[i].StartsWith(name + "=", StringComparison.Ordinal)) return args[i][(name.Length + 1)..];
            }
            return null;
        }

        static string? Env(string name) => Environment.GetEnvironmentVariable(name) is { Length: > 0 } v ? v : null;
        static long Num(string? s, long fallback) => long.TryParse(s, out var n) ? n : fallback;

        var desktop = args.Contains("--desktop");
        return new DotPadOptions
        {
            Desktop = desktop,
            ParentPid = int.TryParse(Arg("--parent-pid"), out var pid) ? pid : null,
            Token = Arg("--token") ?? Env("DOTPAD_TOKEN"),
            RunTimeoutSeconds = (int)Num(Arg("--run-timeout") ?? Env("DOTPAD_RUN_TIMEOUT"), desktop ? 0 : 120),
            MaxOutputChars = Num(Arg("--max-output") ?? Env("DOTPAD_MAX_OUTPUT"), desktop ? 0 : 2_000_000),
            RunMemoryMb = (int)Num(Arg("--run-memory") ?? Env("DOTPAD_RUN_MEMORY_MB"), desktop ? 0 : 512),
            MaxConcurrentRuns = (int)Math.Max(1, Num(Env("DOTPAD_MAX_RUNS"), desktop ? 64 : 8)),
            WebRoot = Arg("--web-root") ?? Env("DOTPAD_WEB_ROOT"),
            ConsolasPath = Env("DOTPAD_CONSOLAS"),
            NativeAot = Env("DOTPAD_NATIVE_AOT") is not ("0" or "false" or "False"),
        };
    }
}
