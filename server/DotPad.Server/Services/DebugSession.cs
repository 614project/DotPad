using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace DotPad.Server.Services;

/// <summary>
/// The server end of one debugged run: listens on a loopback port for the program's debuggee runtime
/// (<c>DotPad.Debugging.Dbg</c>), turns its "stopped" events into line numbers, local names and a call stack for
/// the client, and forwards the client's continue / step / pause commands and breakpoint changes.
/// </summary>
public sealed class DebugSession : IAsyncDisposable
{
    readonly TcpListener _listener = new(IPAddress.Loopback, 0);
    readonly DebugMap _map;
    readonly Action<JsonObject> _onStopped;
    readonly Action _onContinued;
    readonly ILogger _log;
    readonly string _key = Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
    readonly CancellationTokenSource _cts = new();
    readonly object _writeGate = new();
    readonly TaskCompletionSource<NetworkStream> _connected = new(TaskCreationOptions.RunContinuationsAsynchronously);
    HashSet<int> _lines;
    Task? _loop;
    long _pausedSince;
    long _pausedTotal;

    readonly bool _stopOnEntry;

    public DebugSession(DebugMap map, IEnumerable<int> breakpointLines, bool stopOnEntry, Action<JsonObject> onStopped,
        Action onContinued, ILogger log)
    {
        _stopOnEntry = stopOnEntry;
        _map = map;
        _lines = [.. breakpointLines];
        _onStopped = onStopped;
        _onContinued = onContinued;
        _log = log;
        _listener.Start(1);
    }

    public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;
    public string Key => _key;
    public bool Paused => Interlocked.Read(ref _pausedSince) != 0;

    /// <summary>Time spent paused, which does not count against the run's time limit.</summary>
    public TimeSpan PausedTime => TimeSpan.FromTicks(Interlocked.Read(ref _pausedTotal) +
        (Paused ? Environment.TickCount64 * TimeSpan.TicksPerMillisecond - Interlocked.Read(ref _pausedSince) : 0));

    public void Start() => _loop = Task.Run(LoopAsync);

    async Task LoopAsync()
    {
        try
        {
            using var client = await _listener.AcceptTcpClientAsync(_cts.Token);
            _listener.Stop();
            client.NoDelay = true;
            var stream = client.GetStream();
            var reader = new StreamReader(stream, new UTF8Encoding(false));
            var hello = JsonNode.Parse(await reader.ReadLineAsync(_cts.Token) ?? "{}");
            _log.LogDebug("Debuggee connected");
            if ((string?)hello?["key"] != _key)
            {
                _log.LogWarning("Debuggee sent the wrong key");
                return;
            }
            _connected.TrySetResult(stream);
            SendBreakpoints();
            if (_stopOnEntry) Send(new JsonObject { ["c"] = "pause" });
            Send(new JsonObject { ["c"] = "go" });

            while (await reader.ReadLineAsync(_cts.Token) is { } line)
            {
                var e = JsonNode.Parse(line)?.AsObject();
                if (e is null || (string?)e["e"] != "stopped") continue;
                Interlocked.Exchange(ref _pausedSince, Environment.TickCount64 * TimeSpan.TicksPerMillisecond);
                _onStopped(Describe(e));
            }
        }
        catch (Exception e) when (e is OperationCanceledException or IOException or SocketException or ObjectDisposedException)
        {
            _log.LogDebug(e, "Debug connection closed");
        }
        catch (Exception e)
        {
            _log.LogWarning(e, "Debug session failed");
        }
    }

    JsonObject Describe(JsonObject e)
    {
        var id = (int?)e["id"] ?? -1;
        var statement = id >= 0 && id < _map.Statements.Count ? _map.Statements[id] : null;
        var locals = new JsonArray();
        if (e["values"] is JsonArray values && statement is not null)
        {
            for (var i = 0; i < values.Count && i < statement.Locals.Count; i++)
            {
                var node = values[i]!.DeepClone().AsObject();
                node["n"] = statement.Locals[i];
                locals.Add(node);
            }
        }
        var stack = new JsonArray();
        if (e["stack"] is JsonArray frames)
        {
            foreach (var frame in frames)
            {
                var frameId = (int?)frame?["id"] ?? -1;
                var method = (int?)frame?["m"] ?? -1;
                if (frameId < 0 || frameId >= _map.Statements.Count) continue;
                var s = _map.Statements[frameId];
                var m = s.Method >= 0 ? s.Method : method;
                stack.Add(new JsonObject
                {
                    ["name"] = m >= 0 && m < _map.Methods.Count ? _map.Methods[m] : "<최상위 문>",
                    ["line"] = s.Line,
                });
            }
        }
        return new JsonObject
        {
            ["reason"] = (string?)e["reason"] ?? "step",
            ["exception"] = (string?)e["exception"],
            ["line"] = statement?.Line,
            ["column"] = statement?.Column,
            ["endLine"] = statement?.EndLine,
            ["endColumn"] = statement?.EndColumn,
            ["locals"] = locals,
            ["stack"] = stack,
        };
    }

    /// <summary>continue, stepIn, stepOver, stepOut or pause.</summary>
    public void Command(string action)
    {
        var c = action switch
        {
            "continue" => "run",
            "stepIn" => "in",
            "stepOver" => "over",
            "stepOut" => "out",
            "pause" => "pause",
            _ => null,
        };
        if (c is null) return;
        if (c != "pause" && Paused)
        {
            var since = Interlocked.Exchange(ref _pausedSince, 0);
            if (since != 0) Interlocked.Add(ref _pausedTotal, Environment.TickCount64 * TimeSpan.TicksPerMillisecond - since);
            _onContinued();
        }
        Send(new JsonObject { ["c"] = c });
    }

    public void SetBreakpoints(IEnumerable<int> lines)
    {
        _lines = [.. lines];
        SendBreakpoints();
    }

    void SendBreakpoints()
    {
        var ids = new JsonArray();
        foreach (var id in _lines.SelectMany(_map.IdsForLine).Distinct()) ids.Add(id);
        Send(new JsonObject { ["c"] = "bp", ["ids"] = ids });
    }

    void Send(JsonObject message)
    {
        if (!_connected.Task.IsCompletedSuccessfully) return;
        var bytes = Encoding.UTF8.GetBytes(message.ToJsonString() + "\n");
        try
        {
            lock (_writeGate) _connected.Task.Result.Write(bytes);
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException)
        {
        }
    }

    public async ValueTask DisposeAsync()
    {
        _cts.Cancel();
        try { _listener.Stop(); } catch { }
        if (_loop is not null)
        {
            try { await _loop.WaitAsync(TimeSpan.FromSeconds(2)); } catch { }
        }
        _cts.Dispose();
    }
}
