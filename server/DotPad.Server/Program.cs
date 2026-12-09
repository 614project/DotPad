using System.Diagnostics;
using DotPad.Server.Services;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
using Microsoft.AspNetCore.StaticFiles;
using Microsoft.Extensions.FileProviders;

var options = DotPadOptions.Load(args);
var builder = WebApplication.CreateSlimBuilder(new WebApplicationOptions
{
    Args = args.Where(a => !a.StartsWith("--desktop", StringComparison.Ordinal)).ToArray(),
    ContentRootPath = AppContext.BaseDirectory,
    WebRootPath = ResolveWebRoot(options),
});

if (options.Desktop)
{
    builder.WebHost.UseUrls("http://127.0.0.1:0");
    builder.Logging.SetMinimumLevel(LogLevel.Warning);
}
else if (string.IsNullOrEmpty(builder.Configuration["urls"]) && string.IsNullOrEmpty(Environment.GetEnvironmentVariable("ASPNETCORE_URLS")))
{
    builder.WebHost.UseUrls("http://0.0.0.0:8080");
}

builder.Services.AddSingleton(options);
builder.Services.AddSingleton<DotNetEnvironment>();
builder.Services.AddSingleton<LanguageHub>();
builder.Services.AddSingleton<AotBuilder>();
builder.Services.AddCors(o => o.AddDefaultPolicy(p => p.AllowAnyOrigin().AllowAnyHeader().AllowAnyMethod()));
builder.Services.ConfigureHttpJsonOptions(o => o.SerializerOptions.PropertyNameCaseInsensitive = true);

var app = builder.Build();
var log = app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("DotPad");
var hub = app.Services.GetRequiredService<LanguageHub>();
var hookPath = StartupHook.EnsureBuilt(hub.Environment);
var aot = app.Services.GetRequiredService<AotBuilder>();
_ = Task.Run(() => aot.Available);
var runSlots = new SemaphoreSlim(options.MaxConcurrentRuns, options.MaxConcurrentRuns);

app.UseCors();
app.UseWebSockets(new WebSocketOptions { KeepAliveInterval = TimeSpan.FromSeconds(20) });

// Optional shared-secret check for everything under /api except the public handshake.
if (!string.IsNullOrEmpty(options.Token))
{
    app.Use(async (ctx, next) =>
    {
        var path = ctx.Request.Path;
        if (path.StartsWithSegments("/api") && !path.StartsWithSegments("/api/info") && !path.StartsWithSegments("/api/health"))
        {
            var supplied = ctx.Request.Headers["X-DotPad-Token"].FirstOrDefault() ?? ctx.Request.Query["token"].FirstOrDefault();
            if (!string.Equals(supplied, options.Token, StringComparison.Ordinal))
            {
                ctx.Response.StatusCode = StatusCodes.Status401Unauthorized;
                return;
            }
        }
        await next();
    });
}

var api = app.MapGroup("/api");

api.MapGet("/health", () => Results.Ok(new { ok = true }));

api.MapGet("/info", () => new
{
    name = "DotPad",
    serverVersion = typeof(Program).Assembly.GetName().Version?.ToString(3),
    runtimeVersion = hub.Environment.RuntimeVersion,
    sdkVersion = hub.Environment.SdkVersion,
    targetFramework = hub.Environment.TargetFramework,
    os = System.Runtime.InteropServices.RuntimeInformation.OSDescription,
    authRequired = !string.IsNullOrEmpty(options.Token),
    runTimeoutSeconds = options.RunTimeoutSeconds,
    consolasAvailable = FindConsolas(options) is not null,
    languages = hub.Languages,
    nativeAot = new { available = aot.Available, reason = aot.UnavailableReason },
});

api.MapPost("/diagnostics", async (CodeRequest req, CancellationToken ct) =>
    Results.Ok(new { diagnostics = await hub.DiagnoseAsync(req.Language, req.Code ?? "", req.LanguageVersion, ct) }));

api.MapPost("/completion", async (CodeRequest req, CancellationToken ct) =>
    Results.Ok(await hub.CompleteAsync(req.Language, req.Code ?? "", req.LanguageVersion, req.Line, req.Column, ct)));

api.MapPost("/completion/describe", async (CodeRequest req, CancellationToken ct) =>
    Results.Ok(new { text = await hub.DescribeAsync(req.Language, req.Code ?? "", req.LanguageVersion, req.Line, req.Column, req.Label ?? "", ct) }));

api.MapPost("/symbol", async (CodeRequest req, CancellationToken ct) =>
    Results.Ok(new { symbol = await hub.SymbolAsync(req.Language, req.Code ?? "", req.LanguageVersion, req.Line, req.Column, ct) }));

api.MapPost("/rename", async (CodeRequest req, CancellationToken ct) =>
    Results.Ok(await hub.RenameAsync(req.Language, req.Code ?? "", req.LanguageVersion, req.Line, req.Column, req.NewName ?? "", ct)));

api.MapPost("/format", async (CodeRequest req, CancellationToken ct) =>
    Results.Ok(await hub.FormatAsync(req.Language, req.Code ?? "", req.LanguageVersion, req.StartLine, req.EndLine, ct)));

api.Map("/run", async (HttpContext ctx) =>
{
    if (!ctx.WebSockets.IsWebSocketRequest)
    {
        ctx.Response.StatusCode = StatusCodes.Status400BadRequest;
        return;
    }
    using var socket = await ctx.WebSockets.AcceptWebSocketAsync();
    var session = new RunSession(socket, hub, aot, options, hookPath, log);
    await session.RunAsync(runSlots, ctx.RequestAborted);
});

api.MapGet("/fonts/consolas", () => FindConsolas(options) is { } path
    ? Results.File(path, "font/ttf", enableRangeProcessing: false)
    : Results.NotFound());

// Exceptions from the language services surface as 400 with a message instead of a bare 500.
app.Use(async (ctx, next) =>
{
    try { await next(); }
    catch (ArgumentException e) when (!ctx.Response.HasStarted)
    {
        ctx.Response.StatusCode = StatusCodes.Status400BadRequest;
        await ctx.Response.WriteAsJsonAsync(new { error = e.Message });
    }
});

// The Flutter web build, when present, is served from the same origin as the API.
if (app.Environment.WebRootPath is { } webRoot && File.Exists(Path.Combine(webRoot, "index.html")))
{
    var types = new FileExtensionContentTypeProvider();
    types.Mappings[".wasm"] = "application/wasm";
    types.Mappings[".mjs"] = "text/javascript";
    types.Mappings[".symbols"] = "text/plain";
    app.UseDefaultFiles();
    app.UseStaticFiles(new StaticFileOptions
    {
        ContentTypeProvider = types,
        OnPrepareResponse = c =>
        {
            var name = c.File.Name;
            c.Context.Response.Headers.CacheControl = name is "index.html" or "flutter_service_worker.js" or "version.json" or "flutter_bootstrap.js"
                ? "no-cache"
                : "public, max-age=3600";
        },
    });
    app.MapFallbackToFile("index.html");
    log.LogInformation("Serving the web client from {WebRoot}", webRoot);
}

app.Lifetime.ApplicationStarted.Register(() =>
{
    var addresses = app.Services.GetRequiredService<IServer>().Features.Get<IServerAddressesFeature>()?.Addresses ?? [];
    foreach (var address in addresses)
    {
        // The desktop client reads this line to find the port.
        Console.Out.WriteLine($"DOTPAD_LISTENING {address}");
    }
    Console.Out.Flush();
    _ = Task.Run(() => hub.WarmUpAsync(app.Lifetime.ApplicationStopping));
});

if (options.Desktop)
{
    WatchParent(app, options);
}

app.Run();

static string? ResolveWebRoot(DotPadOptions options)
{
    var candidates = new[] { options.WebRoot, Path.Combine(AppContext.BaseDirectory, "wwwroot") };
    return candidates.FirstOrDefault(c => c is not null && Directory.Exists(c)) is { } root ? Path.GetFullPath(root) : null;
}

static string? FindConsolas(DotPadOptions options)
{
    if (options.ConsolasPath is { } p && File.Exists(p)) return p;
    var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    var candidates = new List<string>
    {
        Path.Combine(AppContext.BaseDirectory, "fonts", "consola.ttf"),
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Fonts), "consola.ttf"),
        Path.Combine(home, "Library", "Fonts", "consola.ttf"),
        "/Library/Fonts/consola.ttf", "/Library/Fonts/Microsoft/Consolas.ttf",
        "/Applications/Microsoft Word.app/Contents/Resources/DFonts/consola.ttf",
    };
    foreach (var dir in new[] { "/usr/share/fonts", "/usr/local/share/fonts", Path.Combine(home, ".fonts"), Path.Combine(home, ".local", "share", "fonts") })
    {
        if (!Directory.Exists(dir)) continue;
        try
        {
            candidates.AddRange(Directory.EnumerateFiles(dir, "*", new EnumerationOptions { RecurseSubdirectories = true, MaxRecursionDepth = 4, IgnoreInaccessible = true, MatchCasing = MatchCasing.CaseInsensitive })
                .Where(f => Path.GetFileName(f).Equals("consola.ttf", StringComparison.OrdinalIgnoreCase)));
        }
        catch { }
    }
    return candidates.FirstOrDefault(File.Exists);
}

static void WatchParent(WebApplication app, DotPadOptions options)
{
    // Exit with the desktop app: when its pipe to our stdin closes or its process disappears.
    _ = Task.Run(async () =>
    {
        try { while (await Console.In.ReadLineAsync() is not null) { } } catch { }
        app.Lifetime.StopApplication();
    });
    if (options.ParentPid is { } pid)
    {
        _ = Task.Run(async () =>
        {
            while (true)
            {
                await Task.Delay(2000);
                try
                {
                    using var parent = Process.GetProcessById(pid);
                    if (parent.HasExited) break;
                }
                catch (ArgumentException) { break; }
            }
            app.Lifetime.StopApplication();
        });
    }
}

sealed record CodeRequest(string Language, string? LanguageVersion, string? Code, int Line, int Column, string? Label,
    string? NewName = null, int? StartLine = null, int? EndLine = null);
