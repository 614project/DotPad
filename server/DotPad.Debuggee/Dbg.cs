using System.Collections;
using System.Globalization;
using System.Net.Sockets;
using System.Reflection;
using System.Text;
using System.Text.Json;

namespace DotPad.Debugging;

/// <summary>
/// The runtime half of DotPad's debugger. DotPad rewrites the program so that every statement starts with
/// <c>Dbg.Step(id, Dbg.Hit(id) ? new object[] { locals... } : null)</c> and every method body with
/// <c>Dbg.Enter(m); try { ... } finally { Dbg.Leave(); }</c>. <see cref="Hit"/> is a few array reads; only when
/// it answers true (breakpoint, stepping, pause) are the locals collected and the thread paused until the
/// server says how to continue.
/// </summary>
/// <remarks>
/// Wire protocol (one JSON object per line over the socket in DOTPAD_DEBUG_PORT):
/// debuggee → server: <c>{"e":"hello","key"}</c>, <c>{"e":"stopped","id","reason","exception"?,"values","stack"}</c>;
/// server → debuggee: <c>{"c":"bp","ids":[...]}</c>, <c>{"c":"go"}</c> (once, after the first breakpoints),
/// <c>{"c":"run"|"in"|"over"|"out"|"pause"}</c>.
/// </remarks>
public static class Dbg
{
    const int Run = 0, StepIn = 1, StepOver = 2, StepOut = 3;

    static volatile bool[] _breakpoints = [];
    static volatile int _mode;
    static int _targetDepth;
    static int _targetThread;
    static readonly bool _connected;
    static readonly bool _vb = Environment.GetEnvironmentVariable("DOTPAD_DEBUG_LANG") == "vb";
    static readonly object _pauseGate = new();
    static readonly SemaphoreSlim _resume = new(0);
    static readonly object _writeGate = new();
    static NetworkStream? _stream;
    static string _pausedReason = "step";
    static volatile bool _paused;
    static volatile bool _connectedLost;

    [ThreadStatic] static int _depth;
    [ThreadStatic] static int[]? _frameMethods;
    [ThreadStatic] static int[]? _frameIds;

    static Dbg()
    {
        if (!int.TryParse(Environment.GetEnvironmentVariable("DOTPAD_DEBUG_PORT"), out var port)) return;
        try
        {
            var client = new TcpClient { NoDelay = true };
            client.Connect(System.Net.IPAddress.Loopback, port);
            _stream = client.GetStream();
            Send(w =>
            {
                w.WriteString("e", "hello");
                w.WriteString("key", Environment.GetEnvironmentVariable("DOTPAD_DEBUG_KEY") ?? "");
            });
            var reader = new StreamReader(_stream, new UTF8Encoding(false));
            // Wait for the initial breakpoints so a breakpoint on the very first statement is honoured.
            while (reader.ReadLine() is { } line)
            {
                if (Apply(line)) break;
            }
            _connected = true;
            var thread = new Thread(() => ReadCommands(reader)) { IsBackground = true, Name = "DotPad debugger" };
            thread.Start();
            AppDomain.CurrentDomain.UnhandledException += (_, e) => OnUnhandled(e.ExceptionObject as Exception);
        }
        catch
        {
            _connected = false;
        }
    }

    /// <summary>Whether the statement <paramref name="id"/> must stop. Also records it as the current statement.</summary>
    public static bool Hit(int id)
    {
        var ids = _frameIds ??= NewFrameIds();
        var depth = _depth;
        if ((uint)depth < (uint)ids.Length) ids[depth] = id;
        if (!_connected || _connectedLost) return false;
        var bps = _breakpoints;
        if ((uint)id < (uint)bps.Length && bps[id])
        {
            _pausedReason = "breakpoint";
            return true;
        }
        switch (_mode)
        {
            case Run:
                return false;
            case StepIn:
                if (_targetThread != 0 && _targetThread != Environment.CurrentManagedThreadId) return false;
                _pausedReason = _targetThread == 0 ? "pause" : "step";
                return true;
            case StepOver:
                if (_targetThread != Environment.CurrentManagedThreadId || depth > _targetDepth) return false;
                _pausedReason = "step";
                return true;
            case StepOut:
                if (_targetThread != Environment.CurrentManagedThreadId || depth >= _targetDepth) return false;
                _pausedReason = "step";
                return true;
        }
        return false;
    }

    /// <summary>Pauses at statement <paramref name="id"/> when <see cref="Hit"/> said so (values not null).</summary>
    public static void Step(int id, object?[]? values)
    {
        if (values is null) return;
        Pause(id, _pausedReason, values, null);
    }

    public static void Enter(int method)
    {
        var depth = ++_depth;
        var methods = _frameMethods ??= new int[64];
        var ids = _frameIds ??= NewFrameIds();
        if (depth >= methods.Length)
        {
            if (depth >= 100_000) return;
            Array.Resize(ref _frameMethods, methods.Length * 2);
            Array.Resize(ref _frameIds, methods.Length * 2);
            methods = _frameMethods!;
            ids = _frameIds!;
        }
        methods[depth] = method;
        ids[depth] = -1;
    }

    /// <summary>Frame 0 holds top-level statements; -1 until one runs, so a program without them shows no such frame.</summary>
    static int[] NewFrameIds()
    {
        var ids = new int[64];
        ids[0] = -1;
        return ids;
    }

    public static void Leave()
    {
        if (_depth > 0) _depth--;
    }

    static void Pause(int id, string reason, object?[] values, string? exception)
    {
        lock (_pauseGate)
        {
            var depth = _depth;
            var thread = Environment.CurrentManagedThreadId;
            _mode = Run;
            _paused = true;
            Send(w =>
            {
                w.WriteString("e", "stopped");
                w.WriteNumber("id", id);
                w.WriteString("reason", reason);
                if (exception is not null) w.WriteString("exception", exception);
                w.WriteNumber("thread", thread);
                w.WriteStartArray("values");
                var budget = new Budget();
                foreach (var v in values) Describe(w, null, v, 2, budget);
                w.WriteEndArray();
                w.WriteStartArray("stack");
                var methods = _frameMethods;
                var ids = _frameIds;
                for (var d = Math.Min(depth, (ids?.Length ?? 1) - 1); d >= 0; d--)
                {
                    w.WriteStartObject();
                    w.WriteNumber("m", d == 0 || methods is null ? -1 : methods[d]);
                    w.WriteNumber("id", ids is null ? -1 : ids[d]);
                    w.WriteEndObject();
                }
                w.WriteEndArray();
            });
            _resume.Wait();
            _paused = false;
            // The command thread has set the mode; remember where stepping started.
            _targetThread = _mode == Run ? 0 : thread;
            _targetDepth = depth;
        }
    }

    static void OnUnhandled(Exception? e)
    {
        if (!_connected || e is null) return;
        var ids = _frameIds;
        var id = ids is null ? -1 : ids[Math.Min(_depth, ids.Length - 1)];
        try
        {
            Pause(id, "exception", [], $"{e.GetType().FullName}: {e.Message}");
        }
        catch
        {
        }
    }

    static void ReadCommands(StreamReader reader)
    {
        try
        {
            while (reader.ReadLine() is { } line) Apply(line);
        }
        catch
        {
        }
        // The server went away: let the program run to completion.
        _breakpoints = [];
        _mode = Run;
        _connectedLost = true;
        if (_paused) _resume.Release();
    }

    /// <summary>Applies one server command; true for "go".</summary>
    static bool Apply(string line)
    {
        using var doc = JsonDocument.Parse(line);
        var root = doc.RootElement;
        switch (root.GetProperty("c").GetString())
        {
            case "bp":
                var max = 0;
                foreach (var id in root.GetProperty("ids").EnumerateArray()) max = Math.Max(max, id.GetInt32() + 1);
                var bps = new bool[max];
                foreach (var id in root.GetProperty("ids").EnumerateArray()) bps[id.GetInt32()] = true;
                _breakpoints = bps;
                return false;
            case "go":
                return true;
            case "pause":
                _targetThread = 0;
                _mode = StepIn;
                return false;
            case "run":
                Resume(Run);
                return false;
            case "in":
                Resume(StepIn);
                return false;
            case "over":
                Resume(StepOver);
                return false;
            case "out":
                Resume(StepOut);
                return false;
        }
        return false;
    }

    static void Resume(int mode)
    {
        _mode = mode;
        if (_paused && _resume.CurrentCount == 0) _resume.Release();
    }

    static void Send(Action<Utf8JsonWriter> body)
    {
        var stream = _stream;
        if (stream is null) return;
        using var buffer = new MemoryStream();
        using (var w = new Utf8JsonWriter(buffer, new JsonWriterOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping }))
        {
            w.WriteStartObject();
            body(w);
            w.WriteEndObject();
        }
        buffer.WriteByte((byte)'\n');
        lock (_writeGate)
        {
            stream.Write(buffer.GetBuffer(), 0, (int)buffer.Length);
            stream.Flush();
        }
    }

    // ------------------------------------------------------------------ values

    sealed class Budget
    {
        public int Nodes = 3000;
    }

    /// <summary>Writes <c>{"n"?, "t", "v", "c"?}</c>: name, type, display value and (up to
    /// <paramref name="depth"/> levels of) members or items.</summary>
    static void Describe(Utf8JsonWriter w, string? name, object? value, int depth, Budget budget)
    {
        budget.Nodes--;
        w.WriteStartObject();
        if (name is not null) w.WriteString("n", name);
        w.WriteString("t", value is null ? "" : TypeName(value.GetType()));
        w.WriteString("v", Summary(value, 1));
        if (depth > 0 && value is not null && budget.Nodes > 0 && HasChildren(value))
        {
            w.WriteStartArray("c");
            try
            {
                foreach (var (childName, child) in Children(value))
                {
                    if (budget.Nodes <= 0)
                    {
                        Describe(w, "…", null, 0, budget);
                        break;
                    }
                    Describe(w, childName, child, depth - 1, budget);
                }
            }
            catch (Exception e)
            {
                Describe(w, "!", $"<{e.GetType().Name}>", 0, budget);
            }
            w.WriteEndArray();
        }
        w.WriteEndObject();
    }

    static bool IsSimple(Type t) =>
        t.IsPrimitive || t.IsEnum || t == typeof(string) || t == typeof(decimal) || t == typeof(DateTime) ||
        t == typeof(DateTimeOffset) || t == typeof(TimeSpan) || t == typeof(Guid) || t == typeof(DateOnly) ||
        t == typeof(TimeOnly) || t == typeof(System.Numerics.BigInteger) || t.IsPointer || typeof(Delegate).IsAssignableFrom(t) ||
        t == typeof(Type) || t.FullName == "System.RuntimeType";

    static bool HasChildren(object value) => !IsSimple(value.GetType());

    static IEnumerable<(string, object?)> Children(object value)
    {
        if (value is IDictionary dict)
        {
            var i = 0;
            foreach (DictionaryEntry e in dict)
            {
                if (i++ >= 200) { yield return ("…", $"({dict.Count - 200} more)"); yield break; }
                yield return ($"[{Summary(e.Key, 0)}]", e.Value);
            }
            yield break;
        }
        if (value is IEnumerable items and not string)
        {
            var i = 0;
            foreach (var item in items)
            {
                if (i >= 200) { yield return ("…", "(more)"); yield break; }
                yield return ($"[{i++}]", item);
            }
            yield break;
        }
        var type = value.GetType();
        var count = 0;
        foreach (var f in type.GetFields(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic))
        {
            if (f.Name.Contains('<')) continue; // backing fields
            if (count++ >= 100) yield break;
            object? v;
            try { v = f.GetValue(value); } catch (Exception e) { v = $"<{e.GetType().Name}>"; }
            yield return (f.Name, v);
        }
        foreach (var p in type.GetProperties(BindingFlags.Instance | BindingFlags.Public))
        {
            if (p.GetIndexParameters().Length > 0 || p.GetMethod is null || p.PropertyType.IsByRefLike) continue;
            if (count++ >= 100) yield break;
            object? v;
            try { v = p.GetValue(value); } catch (TargetInvocationException e) { v = $"<{e.InnerException?.GetType().Name}>"; } catch (Exception e) { v = $"<{e.GetType().Name}>"; }
            yield return (p.Name, v);
        }
    }

    static string Summary(object? value, int depth)
    {
        switch (value)
        {
            case null:
                return _vb ? "Nothing" : "null";
            case string s:
                return Quote(s.Length > 300 ? s[..300] + "…" : s, '"');
            case char c:
                return Quote(c.ToString(), _vb ? '"' : '\'') + (_vb ? "c" : "");
            case bool b:
                return _vb ? (b ? "True" : "False") : (b ? "true" : "false");
            case Enum e:
                return e.ToString();
            case IFormattable f when IsSimple(value.GetType()):
                return f.ToString(null, CultureInfo.InvariantCulture);
            case Delegate d:
                return $"{{{TypeName(d.GetType())}}}";
        }
        var type = value.GetType();
        if (value is IEnumerable items and not IDictionary)
        {
            var sb = new StringBuilder("[");
            var n = 0;
            try
            {
                foreach (var item in items)
                {
                    if (n == 10) { sb.Append(", …"); n++; break; }
                    if (n > 0) sb.Append(", ");
                    sb.Append(depth > 0 ? Summary(item, depth - 1) : "…");
                    n++;
                }
            }
            catch
            {
            }
            sb.Append(']');
            return value is ICollection col ? $"{sb} (Count = {col.Count})" : sb.ToString();
        }
        if (value is IDictionary dict) return $"{{{TypeName(type)}}} (Count = {dict.Count})";
        var toString = type.GetMethod("ToString", Type.EmptyTypes);
        if (toString is not null && toString.DeclaringType != typeof(object) && toString.DeclaringType != typeof(ValueType))
        {
            try
            {
                var s = value.ToString() ?? "";
                return s.Length > 300 ? s[..300] + "…" : s;
            }
            catch (Exception e)
            {
                return $"<{e.GetType().Name}>";
            }
        }
        return $"{{{TypeName(type)}}}";
    }

    static string Quote(string s, char q)
    {
        var sb = new StringBuilder().Append(q);
        foreach (var c in s)
        {
            switch (c)
            {
                case '\n': sb.Append(_vb ? "↵" : "\\n"); break;
                case '\r': sb.Append(_vb ? "" : "\\r"); break;
                case '\t': sb.Append(_vb ? "→" : "\\t"); break;
                case '\\' when !_vb: sb.Append("\\\\"); break;
                default:
                    if (c == q) sb.Append(_vb ? "\"\"" : "\\" + c);
                    else sb.Append(c);
                    break;
            }
        }
        return sb.Append(q).ToString();
    }

    static readonly Dictionary<Type, string> CSharpNames = new()
    {
        [typeof(int)] = "int", [typeof(long)] = "long", [typeof(short)] = "short", [typeof(byte)] = "byte",
        [typeof(uint)] = "uint", [typeof(ulong)] = "ulong", [typeof(ushort)] = "ushort", [typeof(sbyte)] = "sbyte",
        [typeof(float)] = "float", [typeof(double)] = "double", [typeof(decimal)] = "decimal", [typeof(bool)] = "bool",
        [typeof(char)] = "char", [typeof(string)] = "string", [typeof(object)] = "object", [typeof(nint)] = "nint", [typeof(nuint)] = "nuint",
    };

    static readonly Dictionary<Type, string> VbNames = new()
    {
        [typeof(int)] = "Integer", [typeof(long)] = "Long", [typeof(short)] = "Short", [typeof(byte)] = "Byte",
        [typeof(uint)] = "UInteger", [typeof(ulong)] = "ULong", [typeof(ushort)] = "UShort", [typeof(sbyte)] = "SByte",
        [typeof(float)] = "Single", [typeof(double)] = "Double", [typeof(decimal)] = "Decimal", [typeof(bool)] = "Boolean",
        [typeof(char)] = "Char", [typeof(string)] = "String", [typeof(object)] = "Object", [typeof(DateTime)] = "Date",
    };

    static string TypeName(Type t)
    {
        if ((_vb ? VbNames : CSharpNames).TryGetValue(t, out var keyword)) return keyword;
        if (t.IsArray)
        {
            var element = TypeName(t.GetElementType()!);
            var rank = t.GetArrayRank();
            return _vb ? $"{element}({new string(',', rank - 1)})" : $"{element}[{new string(',', rank - 1)}]";
        }
        if (Nullable.GetUnderlyingType(t) is { } inner) return TypeName(inner) + "?";
        var name = t.Name;
        var tick = name.IndexOf('`');
        if (tick >= 0) name = name[..tick];
        if (name.StartsWith("<>", StringComparison.Ordinal) || name.Contains("AnonymousType")) name = _vb ? "익명 형식" : "anonymous";
        if (t.IsGenericType && !t.IsGenericTypeDefinition)
        {
            if (name == "ValueTuple") return "(" + string.Join(", ", t.GetGenericArguments().Select(TypeName)) + ")";
            var args = string.Join(", ", t.GetGenericArguments().Select(TypeName));
            return _vb ? $"{name}(Of {args})" : $"{name}<{args}>";
        }
        return name;
    }
}
