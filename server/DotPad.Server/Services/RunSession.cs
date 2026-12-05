using System.Diagnostics;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;

namespace DotPad.Server.Services;

/// <summary>
/// One program run over a WebSocket.
/// Client → server: <c>{type:"run", language, languageVersion, code, stdin?, closeStdin?, configuration?, nativeAot?,
/// debug?, breakpoints?}</c>, then any number of <c>{type:"stdin", data}</c>, <c>{type:"eof"}</c>, <c>{type:"kill"}</c>,
/// and while debugging <c>{type:"debug", action}</c> (continue, stepIn, stepOver, stepOut, pause) and
/// <c>{type:"breakpoints", lines}</c>.
/// Server → client: <c>status</c>, <c>diagnostics</c>, <c>build</c> (Native AOT build output), <c>debug</c>
/// (debugger state: on, unavailable, failed), <c>started</c>, <c>stdout</c>, <c>stderr</c>, <c>notice</c>,
/// <c>stopped</c> / <c>continued</c> (debugger), <c>exit</c>.
/// </summary>
public sealed class RunSession(WebSocket socket, LanguageHub hub, AotBuilder aot, DotPadOptions options, string hookPath, ILogger log)
{
    static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    static readonly UTF8Encoding Utf8 = new(false);

    readonly Channel<Message> _outbox = Channel.CreateUnbounded<Message>(new() { SingleReader = true });
    Process? _process;
    DebugSession? _debug;
    Task? _input;
    long _outputChars;
    bool _limitHit;

    sealed record Message(string Type, string? Data = null, object? Extra = null);

    sealed class Request
    {
        public string? Type { get; set; }
        public string? Language { get; set; }
        public string? LanguageVersion { get; set; }
        public string? Code { get; set; }
        public string? Stdin { get; set; }
        public bool CloseStdin { get; set; }
        public string? Data { get; set; }

        /// <summary>"Debug" (default) or "Release".</summary>
        public string? Configuration { get; set; }
        public bool NativeAot { get; set; }

        public bool Debug { get; set; }

        /// <summary>Breakpoint lines (0-based), for "run" with debug and for "breakpoints".</summary>
        public int[]? Breakpoints { get; set; }

        /// <summary>Pause at the first statement (starting a debug run with step in / step over).</summary>
        public bool StopOnEntry { get; set; }
        public int[]? Lines { get; set; }
        public string? Action { get; set; }
    }

    public async Task RunAsync(SemaphoreSlim runSlots, CancellationToken aborted)
    {
        var sender = Task.Run(() => SendLoopAsync(aborted), aborted);
        string? workDir = null;
        try
        {
            var first = await ReceiveAsync(aborted);
            if (first?.Type != "run" || first.Code is null || first.Language is null)
            {
                Post(new("error", "Expected a 'run' message."));
                return;
            }

            var language = LanguageHub.Normalize(first.Language);
            workDir = Path.Combine(Path.GetTempPath(), "dotpad", "runs", Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(workDir);
            var dll = Path.Combine(workDir, "Program.dll");

            Post(new("status", "compiling"));
            var sw = Stopwatch.StartNew();
            var release = string.Equals(first.Configuration, "Release", StringComparison.OrdinalIgnoreCase);
            var compiled = await hub.CompileAsync(language, first.Code, first.LanguageVersion, dll, release, aborted);
            Post(new("diagnostics", null, new { diagnostics = compiled.Diagnostics, compileMs = sw.ElapsedMilliseconds }));
            if (!compiled.Success)
            {
                Post(new("exit", null, new { code = (int?)null, compileFailed = true }));
                return;
            }

            string? native = null;
            if (first.Debug)
            {
                if (language == "fsharp")
                {
                    Post(new("debug", "unavailable", new { reason = "fsharp" }));
                }
                else
                {
                    var debuggee = Path.Combine(AppContext.BaseDirectory, "DotPad.Debuggee.dll");
                    var debugDll = Path.Combine(workDir, "Program.debug.dll");
                    var (ok, map, error) = await hub.CompileForDebugAsync(language, first.Code, first.LanguageVersion, debugDll, release, debuggee, aborted);
                    if (ok && map is not null)
                    {
                        File.Copy(debuggee, Path.Combine(workDir, "DotPad.Debuggee.dll"), true);
                        File.Move(debugDll, dll, true);
                        _debug = new DebugSession(map, first.Breakpoints ?? [], first.StopOnEntry,
                            stopped => Post(new("stopped", null, stopped)),
                            () => Post(new("continued")), log);
                        Post(new("debug", "on"));
                    }
                    else
                    {
                        log.LogWarning("Debug instrumentation failed: {Error}", error);
                        Post(new("debug", "failed", new { error }));
                    }
                }
            }

            if (first.NativeAot && _debug is null)
            {
                if (!aot.Available)
                {
                    Post(new("error", $"Native AOT is not available on this server ({aot.UnavailableReason})."));
                    Post(new("exit", null, new { code = (int?)null, compileFailed = true, buildFailed = true }));
                    return;
                }
                // The checked compile above reports errors in a fraction of a second; only then pay for the native build.
                Post(new("status", "building"));
                var built = await aot.BuildAsync(language, first.Code, first.LanguageVersion, release, workDir,
                    line => Post(new("build", line)), aborted);
                Post(new("status", "built", new { buildMs = built.ElapsedMs, success = built.Executable is not null }));
                if (built.Executable is null)
                {
                    Post(new("exit", null, new { code = (int?)null, compileFailed = true, buildFailed = true }));
                    return;
                }
                native = built.Executable;
            }
            else
            {
                await File.WriteAllTextAsync(Path.Combine(workDir, "Program.runtimeconfig.json"), hub.Environment.RuntimeConfigJson, aborted);
                if (language == "fsharp") File.Copy(hub.Environment.FSharpCorePath, Path.Combine(workDir, "FSharp.Core.dll"), true);
            }

            if (!await runSlots.WaitAsync(TimeSpan.FromSeconds(30), aborted))
            {
                Post(new("error", "The server is busy. Try again in a moment."));
                return;
            }

            try
            {
                await ExecuteAsync(workDir, dll, native, first, aborted);
            }
            finally
            {
                runSlots.Release();
            }
        }
        catch (OperationCanceledException) when (aborted.IsCancellationRequested)
        {
        }
        catch (Exception e)
        {
            log.LogWarning(e, "Run failed");
            Post(new("error", e.Message));
        }
        finally
        {
            Kill();
            if (_debug is not null) await _debug.DisposeAsync();
            _outbox.Writer.TryComplete();
            try { await sender; } catch { /* socket gone */ }
            if (socket.State == WebSocketState.Open)
            {
                try { await socket.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, "done", CancellationToken.None); } catch { }
            }
            if (_input is not null)
            {
                try { await _input.WaitAsync(TimeSpan.FromSeconds(3)); } catch { }
            }
            if (workDir is not null) _ = Task.Run(() => DeleteLater(workDir));
        }
    }

    async Task ExecuteAsync(string workDir, string dll, string? native, Request request, CancellationToken aborted)
    {
        var psi = new ProcessStartInfo(native ?? hub.Environment.HostPath)
        {
            WorkingDirectory = workDir,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Utf8,
            StandardErrorEncoding = Utf8,
            StandardInputEncoding = Utf8,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        if (native is null)
        {
            psi.ArgumentList.Add("exec");
            psi.ArgumentList.Add(dll);
            psi.Environment["DOTNET_STARTUP_HOOKS"] = hookPath;
        }
        else if (OperatingSystem.IsWindows())
        {
            // Native AOT programs cannot load the startup hook that switches the console to UTF-8;
            // start them from a console whose code page is UTF-8 instead.
            psi.FileName = System.Environment.GetEnvironmentVariable("ComSpec") ?? "cmd.exe";
            psi.Arguments = $"/d /s /c \"chcp 65001 >nul & \"{native}\"\"";
        }
        psi.Environment["DOTNET_ROOT"] = hub.Environment.DotnetRoot;
        psi.Environment["DOTNET_NOLOGO"] = "1";
        psi.Environment["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1";
        psi.Environment["DOTNET_gcServer"] = "0";
        if (_debug is not null)
        {
            psi.Environment["DOTPAD_DEBUG_PORT"] = _debug.Port.ToString(System.Globalization.CultureInfo.InvariantCulture);
            psi.Environment["DOTPAD_DEBUG_KEY"] = _debug.Key;
            psi.Environment["DOTPAD_DEBUG_LANG"] = LanguageHub.Normalize(request.Language);
            _debug.Start();
        }
        foreach (var key in new[] { "DOTPAD_TOKEN", "ASPNETCORE_URLS", "DOTNET_STARTUP_HOOKS_OLD" }) psi.Environment.Remove(key);
        if (options.RunMemoryMb > 0)
            psi.Environment["DOTNET_GCHeapHardLimit"] = ((long)options.RunMemoryMb * 1024 * 1024).ToString("X");

        var sw = Stopwatch.StartNew();
        _process = Process.Start(psi) ?? throw new InvalidOperationException("Could not start the program.");
        Post(new("started"));

        var stdin = _process.StandardInput;
        stdin.AutoFlush = true;
        var stdinOpen = true;
        if (!string.IsNullOrEmpty(request.Stdin))
        {
            try { await stdin.WriteAsync(request.Stdin.Replace("\r\n", "\n")); } catch (IOException) { }
        }
        if (request.CloseStdin)
        {
            stdinOpen = false;
            try { stdin.Close(); } catch (IOException) { }
        }

        using var timeout = new CancellationTokenSource();
        if (options.RunTimeoutSeconds > 0)
        {
            var limit = TimeSpan.FromSeconds(options.RunTimeoutSeconds);
            if (_debug is null)
            {
                timeout.CancelAfter(limit);
            }
            else
            {
                // Time paused at a breakpoint does not count.
                var debug = _debug;
                _ = Task.Run(async () =>
                {
                    var started = Stopwatch.StartNew();
                    while (!timeout.IsCancellationRequested && !aborted.IsCancellationRequested)
                    {
                        if (started.Elapsed - debug.PausedTime > limit) { try { timeout.Cancel(); } catch (ObjectDisposedException) { } return; }
                        try { await Task.Delay(1000, aborted); } catch (OperationCanceledException) { return; }
                    }
                }, CancellationToken.None);
            }
        }
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(aborted, timeout.Token);

        var stdout = PumpAsync(_process.StandardOutput, "stdout");
        var stderr = PumpAsync(_process.StandardError, "stderr");
        _input = Task.Run(async () =>
        {
            while (true)
            {
                Request? msg;
                try { msg = await ReceiveAsync(aborted); }
                catch (Exception e) when (e is WebSocketException or OperationCanceledException) { msg = null; }
                if (msg is null) { Kill(); return; }
                switch (msg.Type)
                {
                    case "stdin" when stdinOpen && msg.Data is not null:
                        try { await stdin.WriteAsync(msg.Data.Replace("\r\n", "\n")); } catch (IOException) { }
                        break;
                    case "eof" when stdinOpen:
                        stdinOpen = false;
                        try { stdin.Close(); } catch (IOException) { }
                        break;
                    case "kill":
                        Post(new("notice", "Stopped by user."));
                        Kill();
                        return;
                    case "debug" when msg.Action is not null:
                        _debug?.Command(msg.Action);
                        break;
                    case "breakpoints" when msg.Lines is not null:
                        _debug?.SetBreakpoints(msg.Lines);
                        break;
                }
            }
        }, CancellationToken.None);

        try
        {
            await _process.WaitForExitAsync(linked.Token);
        }
        catch (OperationCanceledException)
        {
            if (timeout.IsCancellationRequested)
                Post(new("notice", $"Time limit of {options.RunTimeoutSeconds} s exceeded; the program was stopped."));
            Kill();
            await _process.WaitForExitAsync(CancellationToken.None);
        }

        await Task.WhenAll(stdout, stderr);
        sw.Stop();
        var code = _process.ExitCode;
        Post(new("exit", null, new { code, elapsedMs = (long)(sw.Elapsed - (_debug?.PausedTime ?? TimeSpan.Zero)).TotalMilliseconds, compileFailed = false }));
    }

    async Task PumpAsync(StreamReader reader, string kind)
    {
        var buffer = new char[8192];
        try
        {
            int n;
            while ((n = await reader.ReadAsync(buffer)) > 0)
            {
                if (_limitHit) continue;
                if (options.MaxOutputChars > 0 && Interlocked.Add(ref _outputChars, n) > options.MaxOutputChars)
                {
                    _limitHit = true;
                    Post(new("notice", $"Output limit of {options.MaxOutputChars:N0} characters exceeded; the program was stopped."));
                    Kill();
                    continue;
                }
                Post(new(kind, new string(buffer, 0, n)));
            }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException)
        {
        }
    }

    void Post(Message message) => _outbox.Writer.TryWrite(message);

    /// <summary>Single writer for the socket. Consecutive output chunks of the same stream are merged so a chatty
    /// program produces a handful of large frames instead of thousands of tiny ones.</summary>
    async Task SendLoopAsync(CancellationToken ct)
    {
        var reader = _outbox.Reader;
        var pending = new StringBuilder();
        string? pendingKind = null;

        async Task FlushAsync()
        {
            if (pendingKind is null) return;
            await SendAsync(new Dictionary<string, object?> { ["type"] = pendingKind, ["data"] = pending.ToString() }, ct);
            pending.Clear();
            pendingKind = null;
        }

        while (await reader.WaitToReadAsync(ct))
        {
            while (reader.TryRead(out var m))
            {
                if (m.Type is "stdout" or "stderr")
                {
                    if (pendingKind != m.Type || pending.Length > 64 * 1024) await FlushAsync();
                    pendingKind = m.Type;
                    pending.Append(m.Data);
                    continue;
                }

                await FlushAsync();
                var payload = new Dictionary<string, object?> { ["type"] = m.Type };
                if (m.Data is not null) payload["data"] = m.Data;
                if (m.Extra is JsonObject json)
                    foreach (var (name, value) in json) payload[name] = value?.DeepClone();
                else if (m.Extra is not null)
                    foreach (var p in m.Extra.GetType().GetProperties()) payload[p.Name] = p.GetValue(m.Extra);
                await SendAsync(payload, ct);
            }
            await FlushAsync();
        }
    }

    async Task SendAsync(object payload, CancellationToken ct)
    {
        if (socket.State != WebSocketState.Open) return;
        var bytes = JsonSerializer.SerializeToUtf8Bytes(payload, Json);
        await socket.SendAsync(bytes, WebSocketMessageType.Text, true, ct);
    }

    async Task<Request?> ReceiveAsync(CancellationToken ct)
    {
        var buffer = new byte[16 * 1024];
        using var ms = new MemoryStream();
        while (true)
        {
            if (socket.State != WebSocketState.Open) return null;
            var result = await socket.ReceiveAsync(buffer, ct);
            if (result.MessageType == WebSocketMessageType.Close) return null;
            ms.Write(buffer, 0, result.Count);
            if (ms.Length > 8 * 1024 * 1024) throw new InvalidOperationException("Message too large.");
            if (result.EndOfMessage) break;
        }
        return JsonSerializer.Deserialize<Request>(ms.GetBuffer().AsSpan(0, (int)ms.Length), Json);
    }

    void Kill()
    {
        try
        {
            if (_process is { HasExited: false }) _process.Kill(entireProcessTree: true);
        }
        catch
        {
        }
    }

    static async Task DeleteLater(string dir)
    {
        for (var attempt = 0; attempt < 5; attempt++)
        {
            try
            {
                Directory.Delete(dir, true);
                return;
            }
            catch
            {
                await Task.Delay(1000);
            }
        }
    }
}
