using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text.Json.Nodes;
using Lifeboat.Core.Model;
using Lifeboat.Drivers;
using Lifeboat.Launch;
using Lifeboat.Pairing;

namespace Lifeboat.Tests;

internal static class Wait
{
    /// <summary>Wait for something another thread does. Fails the test with <paramref name="what"/> after the timeout.</summary>
    public static async Task UntilAsync(Func<bool> condition, string what, int timeoutMs = 5000)
    {
        var clock = Stopwatch.StartNew();
        while (!condition())
        {
            Assert.True(clock.ElapsedMilliseconds < timeoutMs, "Timed out waiting for: " + what);
            await Task.Delay(5);
        }
    }
}

internal sealed class FakeConfirmation(bool answer) : IPairingConfirmation
{
    public bool Answer { get; set; } = answer;
    public List<(BrowserId Browser, string? ProfileHint)> Asked { get; } = [];
    /// <summary>When set, the answer waits for it: the user has not clicked yet.</summary>
    public TaskCompletionSource<bool>? Pending { get; set; }

    public async Task<bool> ConfirmAsync(BrowserDescriptor browser, string? profileHint, CancellationToken cancellationToken = default)
    {
        lock (Asked) Asked.Add((browser.Id, profileHint));
        return Pending is { } pending ? await pending.Task.WaitAsync(cancellationToken) : Answer;
    }
}

/// <summary>
/// The extension's end of the pairing protocol, written from shared/schema/pairing-protocol.md alone:
/// it frames messages, keeps a window and tab model, answers commands and ping, and reassembles chunks.
/// </summary>
internal sealed class FakeExtension : IAsyncDisposable
{
    private readonly Stream _stream;
    private readonly Task _pump;
    private readonly ChunkAssembler _chunks = new();
    private readonly SemaphoreSlim _writing = new(1, 1);
    private readonly Lock _lock = new();
    private readonly List<PairingMessage> _received = [];
    private int _nextId = 100;

    public string Browser { get; }
    public string? Token { get; set; }
    public bool AnswersPing { get; set; } = true;
    public bool AnswersCommands { get; set; } = true;
    /// <summary>Commands by name that fail with this error.</summary>
    public ConcurrentDictionary<string, string> Failing { get; } = new();
    public List<(string Name, JsonObject Args)> Commands { get; } = [];
    public JsonArray Windows { get; } = [];
    /// <summary>The browser's own bookmarks, answered to bookmarks.search (X9 item 2). Null: the source is off, so the answer is "unsupported".</summary>
    public List<(string Title, string Url)>? Bookmarks { get; set; }
    /// <summary>The browser's own history, answered to history.search. Null: the source is off.</summary>
    public List<(string Title, string Url)>? History { get; set; }
    public bool Closed { get; private set; }
    public int FramesReceived { get; private set; }

    public FakeExtension(Stream stream, string browser = "chrome")
    {
        _stream = stream;
        Browser = browser;
        _pump = Task.Run(PumpAsync);
    }

    public IReadOnlyList<PairingMessage> Received
    {
        get { lock (_lock) return _received.ToArray(); }
    }

    public IEnumerable<PairingMessage> Of(string type) => Received.Where(m => m.Type == type);

    public async Task SendAsync(PairingMessage message)
    {
        await _writing.WaitAsync();
        try
        {
            foreach (var part in Chunking.Split(message)) await MessageFraming.WriteAsync(_stream, part.ToUtf8());
        }
        finally
        {
            _writing.Release();
        }
    }

    public Task SendAsync(string type, JsonObject? payload = null, string? id = null) => SendAsync(new PairingMessage(type, payload ?? new JsonObject(), id));

    /// <summary>What the native host puts first on every connection.</summary>
    public Task HostHelloAsync(string? origin = "chrome-extension://abcdefghijklmnopabcdefghijklmnop/") =>
        SendAsync(HostRelay.HostHello(Browser, origin));

    public Task HelloAsync(string? profileHint = null, int version = 1) => SendAsync(new PairingMessage(MessageTypes.Hello, new JsonObject
    {
        ["extensionVersion"] = "1.0.0", ["browser"] = Browser,
        ["capabilities"] = new JsonObject { ["sidePanel"] = true, ["tabGroups"] = true, ["splitView"] = true, ["userScripts"] = false, ["tabsMove"] = true },
        ["token"] = Token, ["profileHint"] = profileHint,
    }, id: "hello-1") { V = version });

    public async Task<PairingMessage> WaitForAsync(string type, int count = 1, int timeoutMs = 5000)
    {
        await Wait.UntilAsync(() => Of(type).Count() >= count, $"{count} × {type} (got: {string.Join(", ", Received.Select(m => m.Type))})", timeoutMs);
        return Of(type).ElementAt(count - 1);
    }

    /// <summary>Handshake to the paired state, storing the token the app hands out.</summary>
    public async Task<PairingMessage> PairAsync(string? profileHint = null)
    {
        await HostHelloAsync();
        await HelloAsync(profileHint);
        var welcome = await WaitForAsync(MessageTypes.Welcome);
        if (welcome.Payload!["paired"]!.GetValue<bool>()) return welcome;
        var confirmed = await WaitForAsync(MessageTypes.PairConfirmed);
        Token = confirmed.Payload!["token"]!.GetValue<string>();
        return welcome;
    }

    // ---- The browser this extension lives in ----

    public JsonObject AddWindow(int id, params (int Id, string Title, string Url)[] tabs)
    {
        var window = new JsonObject
        {
            ["id"] = id, ["focused"] = true, ["type"] = "normal", ["state"] = "normal",
            ["frame"] = new JsonObject { ["x"] = 0, ["y"] = 0, ["width"] = 1280, ["height"] = 800 }, ["tabs"] = new JsonArray(),
        };
        lock (_lock)
        {
            foreach (var other in Windows) other!["focused"] = false;
            Windows.Add(window);
            foreach (var (tabId, title, url) in tabs) AddTabLocked(window, tabId, title, url, active: tabId == tabs[^1].Id);
        }
        return window;
    }

    private JsonObject AddTabLocked(JsonObject window, int id, string title, string url, bool active, string? spaceId = null, string? itemId = null)
    {
        var tabs = window["tabs"]!.AsArray();
        if (active) foreach (var other in tabs) other!["active"] = false;
        var tab = new JsonObject
        {
            ["id"] = id, ["index"] = tabs.Count, ["title"] = title, ["url"] = url, ["active"] = active, ["loading"] = false, ["pinned"] = false,
            ["audible"] = false, ["muted"] = false, ["groupId"] = -1, ["splitWith"] = null, ["spaceId"] = spaceId, ["itemId"] = itemId,
            ["boosted"] = false, ["lastViewed"] = null,
        };
        tabs.Add(tab);
        return tab;
    }

    public int OpenTab(int windowId, string title, string url)
    {
        lock (_lock)
        {
            var id = _nextId++;
            AddTabLocked(Windows.Select(w => w!.AsObject()).Single(w => w["id"]!.GetValue<int>() == windowId), id, title, url, active: true);
            return id;
        }
    }

    public void CloseTab(int tabId)
    {
        lock (_lock)
        {
            foreach (var window in Windows.Select(w => w!.AsObject()).ToList())
            {
                var tabs = window["tabs"]!.AsArray();
                var tab = tabs.FirstOrDefault(t => t!["id"]!.GetValue<int>() == tabId);
                if (tab is null) continue;
                tabs.Remove(tab);
                for (var i = 0; i < tabs.Count; i++) tabs[i]!["index"] = i;
                if (tabs.Count == 0) Windows.Remove(window);
                else if (!tabs.Any(t => t!["active"]!.GetValue<bool>())) tabs[^1]!["active"] = true;
            }
        }
    }

    public Task SendSnapshotAsync()
    {
        JsonObject payload;
        lock (_lock) payload = new JsonObject { ["windows"] = Windows.DeepClone(), ["groups"] = new JsonArray() };
        return SendAsync(MessageTypes.TabsSnapshot, payload);
    }

    public Task SendDocumentAsync(LifeboatDocument document)
    {
        var node = LifeboatJson.ToNode(document)!.AsObject();
        node.Remove("archive");
        return SendAsync(MessageTypes.DataChanged, new JsonObject { ["document"] = node });
    }

    /// <summary>The document in the latest data.replace, as the extension would store it.</summary>
    public LifeboatDocument? LatestDocument =>
        Of(MessageTypes.DataReplace).LastOrDefault()?.Payload?["document"] is { } node ? LifeboatJson.Deserialize<LifeboatDocument>(node) : null;

    private async Task PumpAsync()
    {
        try
        {
            while (true)
            {
                var frame = await MessageFraming.ReadAsync(_stream, PairingProtocol.MaxBytesTowardsExtension);
                if (frame is null) break;
                FramesReceived++;
                var message = PairingMessage.TryParse(frame);
                if (message is null) continue;
                if (message.Type == MessageTypes.DataChunk)
                {
                    message = _chunks.Add(message.Payload);
                    if (message is null) continue;
                }
                lock (_lock) _received.Add(message);
                switch (message.Type)
                {
                    case MessageTypes.Ping when AnswersPing:
                        await SendAsync(MessageTypes.Pong);
                        break;
                    case MessageTypes.SnapshotRequest:
                        await SendSnapshotAsync();
                        break;
                    case MessageTypes.Command when AnswersCommands:
                        await AnswerAsync(message);
                        break;
                }
            }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or EndOfStreamException or InvalidDataException)
        {
            // The app went away.
        }
        Closed = true;
    }

    private async Task AnswerAsync(PairingMessage command)
    {
        var name = command.Payload!["name"]!.GetValue<string>();
        var args = command.Payload["args"]?.AsObject() ?? new JsonObject();
        lock (Commands) Commands.Add((name, (JsonObject)args.DeepClone()));
        if (Failing.TryGetValue(name, out var error))
        {
            await SendAsync(PairingMessage.ResultFor(command, false, error));
            return;
        }
        JsonObject? data = null;
        var changed = false;
        if (name is CommandNames.BookmarksSearch or CommandNames.HistorySearch)
        {
            var source = name == CommandNames.BookmarksSearch ? Bookmarks : History;
            if (source is null)
            {
                await SendAsync(PairingMessage.ResultFor(command, false, PairingErrors.Unsupported));
                return;
            }
            var query = args["query"]!.GetValue<string>();
            var limit = args["limit"]?.GetValue<int>() ?? 20;
            var items = new JsonArray(source.Where(p => p.Title.Contains(query, StringComparison.OrdinalIgnoreCase) || p.Url.Contains(query, StringComparison.OrdinalIgnoreCase))
                .Take(limit).Select(p => (JsonNode)new JsonObject { ["title"] = p.Title, ["url"] = p.Url }).ToArray());
            await SendAsync(PairingMessage.ResultFor(command, true, null, new JsonObject { ["items"] = items }));
            return;
        }
        lock (_lock)
        {
            switch (name)
            {
                case CommandNames.TabsOpen:
                {
                    var windowId = args["windowId"]?.GetValue<int>();
                    var window = args["newWindow"]?.GetValue<bool>() == true ? null
                        : Windows.Select(w => w!.AsObject()).FirstOrDefault(w => windowId is null || w["id"]!.GetValue<int>() == windowId);
                    if (window is null)
                    {
                        window = new JsonObject
                        {
                            ["id"] = _nextId++, ["focused"] = true, ["type"] = "normal", ["state"] = "normal",
                            ["frame"] = new JsonObject { ["x"] = 10, ["y"] = 10, ["width"] = 1000, ["height"] = 700 }, ["tabs"] = new JsonArray(),
                        };
                        foreach (var other in Windows) other!["focused"] = false;
                        Windows.Add(window);
                    }
                    var url = args["url"]!.GetValue<string>();
                    var tab = AddTabLocked(window, _nextId++, new Uri(url).Host, url, args["active"]?.GetValue<bool>() ?? true,
                        args["spaceId"]?.GetValue<string>(), args["itemId"]?.GetValue<string>());
                    data = new JsonObject { ["tabId"] = tab["id"]!.GetValue<int>(), ["windowId"] = window["id"]!.GetValue<int>() };
                    changed = true;
                    break;
                }
                case CommandNames.TabsFocus:
                    foreach (var window in Windows.Select(w => w!.AsObject()))
                    {
                        var tabs = window["tabs"]!.AsArray();
                        if (!tabs.Any(t => t!["id"]!.GetValue<int>() == args["tabId"]!.GetValue<int>())) continue;
                        foreach (var other in Windows) other!["focused"] = ReferenceEquals(other, window);
                        foreach (var tab in tabs) tab!["active"] = tab["id"]!.GetValue<int>() == args["tabId"]!.GetValue<int>();
                        changed = true;
                    }
                    break;
                case CommandNames.TabsNavigate:
                    foreach (var tab in Windows.SelectMany(w => w!["tabs"]!.AsArray()))
                        if (tab!["id"]!.GetValue<int>() == args["tabId"]!.GetValue<int>())
                        {
                            tab["url"] = args["url"]!.GetValue<string>();
                            changed = true;
                        }
                    break;
            }
        }
        if (name == CommandNames.TabsClose)
        {
            foreach (var id in args["tabIds"]!.AsArray()) CloseTab(id!.GetValue<int>());
            changed = true;
        }
        await SendAsync(PairingMessage.ResultFor(command, true, null, data));
        if (changed) await SendSnapshotAsync();
    }

    public async ValueTask DisposeAsync()
    {
        await _stream.DisposeAsync();
        await _pump.WaitAsync(TimeSpan.FromSeconds(5));
    }
}

/// <summary>A Lifeboat on Windows as it is really put together: launchers over a fake registry and disk, extension-backed drivers, and the pairing server.</summary>
internal sealed class PairedWorld : IAsyncDisposable
{
    public const string ChromeExe = @"C:\Program Files\Google\Chrome\Application\chrome.exe";
    public const string EdgeExe = @"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe";

    public FakeProcessRunner Processes { get; } = new();
    public FakeFileSystem Files { get; } = new();
    public FakeRegistry Registry { get; } = new();
    public ExtensionBrowserDriver Chrome { get; }
    public ExtensionBrowserDriver Edge { get; }
    public World World { get; }
    public InMemoryPairingListener Listener { get; } = new();
    public FakeConfirmation Confirmation { get; } = new(true);
    public InMemoryPairingTokenStore Tokens { get; } = new();
    public PairingServer Server { get; private set; }
    public Lifeboat.Core.Session.LifeboatSession Session => World.Session;

    public PairedWorld(PairingOptions? options = null)
    {
        Files.AddFile(ChromeExe).AddFile(EdgeExe);
        Processes.SetRunning(ChromeExe, true);
        var launchers = WindowsBrowsers.CreateLaunchers(Registry, Files, FakeEnvironment.Typical(), Processes);
        Chrome = Driver(launchers, BrowserId.Chrome);
        Edge = Driver(launchers, BrowserId.Edge);
        World = new World(Chrome, Edge);
        Server = new PairingServer(World.Session, Listener, Confirmation, Tokens, [Chrome, Edge], options ?? Fast);
        Server.Start();
    }

    public static PairingOptions Fast { get; } = new() { CommandTimeout = TimeSpan.FromMilliseconds(600) };

    private static ExtensionBrowserDriver Driver(IReadOnlyList<WindowsBrowserLauncher> launchers, BrowserId id) =>
        new(launchers.Single(l => l.Browser.Id == id)) { DisconnectGrace = TimeSpan.FromMilliseconds(150), SnapshotWait = TimeSpan.FromMilliseconds(500) };

    public FakeExtension Connect(string browser = "chrome") => new(Listener.Connect(), browser);

    public async Task<FakeExtension> PairedExtensionAsync(string browser = "chrome")
    {
        var extension = Connect(browser);
        await extension.PairAsync();
        await Wait.UntilAsync(() => Server.IsPaired(new BrowserId(browser)), "the server to report the pairing");
        return extension;
    }

    public async ValueTask DisposeAsync()
    {
        await Server.DisposeAsync();
        World.Dispose();
    }
}
