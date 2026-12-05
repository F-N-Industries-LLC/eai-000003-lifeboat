using System.Text.Json.Nodes;
using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;
using Lifeboat.Core.Archive;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;
using Lifeboat.Launch;
using Lifeboat.Pairing;

namespace Lifeboat.App.Tests;

/// <summary>Finds files of the repository that live outside this directory and are never copied.</summary>
internal static class Repository
{
    public static string Root { get; } = Find();

    private static string Find()
    {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory is not null; directory = directory.Parent)
            if (Directory.Exists(Path.Combine(directory.FullName, "shared", "fixtures")))
                return directory.FullName;
        throw new DirectoryNotFoundException("shared/fixtures was not found above " + AppContext.BaseDirectory);
    }

    public static string Fixture(params string[] parts) => Path.Combine([Root, "shared", "fixtures", .. parts]);
    public static string Windows(params string[] parts) => Path.Combine([Root, "windows", .. parts]);
}

/// <summary>A clock the test moves by hand. Its timers fire only when the test moves time past them.</summary>
internal sealed class ManualClock(DateTimeOffset start) : TimeProvider
{
    private sealed class ManualTimer(ManualClock clock, TimerCallback callback, object? state) : ITimer
    {
        public DateTimeOffset? Due;
        public TimeSpan Period;

        public void Fire() => callback(state);

        public bool Change(TimeSpan dueTime, TimeSpan period)
        {
            Due = dueTime == Timeout.InfiniteTimeSpan ? null : clock.GetUtcNow() + dueTime;
            Period = period;
            return true;
        }

        public void Dispose()
        {
            lock (clock._lock) clock._timers.Remove(this);
        }

        public ValueTask DisposeAsync()
        {
            Dispose();
            return ValueTask.CompletedTask;
        }
    }

    private readonly Lock _lock = new();
    private readonly List<ManualTimer> _timers = [];
    private DateTimeOffset _now = start;

    public ManualClock() : this(new DateTimeOffset(2026, 11, 20, 9, 0, 0, TimeSpan.Zero)) { }

    public override DateTimeOffset GetUtcNow()
    {
        lock (_lock) return _now;
    }

    public override TimeZoneInfo LocalTimeZone => TimeZoneInfo.Utc;

    public int TimerCount
    {
        get { lock (_lock) return _timers.Count; }
    }

    public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
    {
        var timer = new ManualTimer(this, callback, state);
        timer.Change(dueTime, period);
        lock (_lock) _timers.Add(timer);
        return timer;
    }

    /// <summary>Move time on, firing each timer that falls due (once per call, however long the jump).</summary>
    public void Advance(TimeSpan by)
    {
        List<ManualTimer> due;
        lock (_lock)
        {
            _now += by;
            due = _timers.Where(t => t.Due is { } at && at <= _now).ToList();
            foreach (var timer in due)
                timer.Due = timer.Period > TimeSpan.Zero && timer.Period != Timeout.InfiniteTimeSpan ? _now + timer.Period : null;
        }
        foreach (var timer in due) timer.Fire();
    }
}

internal sealed class TempDirectory : IDisposable
{
    public TempDirectory()
    {
        Path = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "lifeboat-app-tests-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(Path);
    }

    public string Path { get; }
    public string File(string name) => System.IO.Path.Combine(Path, name);

    public void Dispose()
    {
        try
        {
            Directory.Delete(Path, recursive: true);
        }
        catch (IOException)
        {
            // A file still open on a slow machine; the system clears its temporary folder.
        }
    }
}

/// <summary>
/// Stands in for the UI thread. The session and the pairing server raise events on any thread; the
/// real app hands them to WPF's dispatcher, which runs them one at a time. Here they run where they
/// are raised, one at a time, and <see cref="Wait.UntilAsync"/> looks at view models under the same
/// gate, so that no test reads a collection while another thread redraws it.
/// </summary>
internal sealed class TestUi : IUiDispatcher
{
    public static readonly object Gate = new();
    public bool HasAccess => true;

    public void Post(Action action)
    {
        lock (Gate) action();
    }

    public static T Read<T>(Func<T> read)
    {
        lock (Gate) return read();
    }
}

/// <summary>Every fake the app's platform is made of, in one place.</summary>
internal sealed class FakePlatform
{
    public const string ExePath = @"C:\Users\sam\AppData\Local\Programs\Lifeboat\Lifeboat.exe";
    public const string HostPath = @"C:\Users\sam\AppData\Local\Programs\Lifeboat\lifeboat-host.exe";
    public const string ChromePath = @"C:\Program Files\Google\Chrome\Application\chrome.exe";
    public const string EdgePath = @"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe";

    public ManualClock Clock { get; } = new();
    public FakeClipboard Clipboard { get; } = new();
    public FakeShellOpener Opener { get; } = new();
    public FakeFileDialogs Dialogs { get; } = new();
    public FakeWindowManager Windows { get; } = new();
    public FakeSystemAppearance Appearance { get; } = new();
    public FakeHotkeyRegistrar Hotkeys { get; } = new();
    public FakeKeyboardHook Hook { get; } = new();
    public FakeNativeWindows Native { get; } = new();
    public FakeRegistry Registry { get; } = new();
    public FakeFileSystem Files { get; } = new();
    public FakeEnvironment Environment { get; } = FakeEnvironment.Typical();
    public FakeProcessRunner Processes { get; } = new();

    public AppPlatform Build() => new()
    {
        Ui = new TestUi(), Clipboard = Clipboard, Opener = Opener, Dialogs = Dialogs, Windows = Windows, Appearance = Appearance,
        Hotkeys = Hotkeys, KeyboardHook = Hook, NativeWindows = Native, WindowEvents = Native, Foreground = Native, Registry = Registry, Files = Files,
        ExecutablePath = ExePath, Clock = Clock,
    };

    public static string? PathOf(BrowserId browser) =>
        browser == BrowserId.Chrome ? ChromePath : browser == BrowserId.Edge ? EdgePath : null;
}

/// <summary>
/// The whole app over fake browsers that report their tabs, as browsers with a paired extension do:
/// a document store in a temporary folder, the controller, and every view model it makes.
/// </summary>
internal sealed class AppWorld : IAsyncDisposable
{
    public TempDirectory Directory { get; } = new();
    public FakePlatform Platform { get; } = new();
    public DocumentStore Store { get; }
    public ArchiveStore Archive { get; }
    public LifeboatSession Session { get; }
    public ShellPreferences Preferences { get; }
    public NativeMiniWindows MiniWindows { get; }
    public InMemoryPairingTokenStore Tokens { get; } = new();
    public AppController App { get; }
    public IReadOnlyList<IBrowserDriver> Drivers { get; }

    public AppWorld(params IBrowserDriver[] drivers)
    {
        Drivers = drivers;
        Store = new DocumentStore(Directory.Path, Clock);
        Archive = new ArchiveStore(Directory.File(ArchiveStore.FileName));
        Session = new LifeboatSession(Store, Archive, drivers, Clock);
        Preferences = ShellPreferences.In(Directory.Path);
        MiniWindows = new NativeMiniWindows(Platform.Native, Clock) { Delay = (_, _) => Task.CompletedTask };
        App = new AppController(Platform.Build(), new AppParts
        {
            Session = Session, Preferences = Preferences, ExtensionIds = ExtensionIds.Load(), ExecutablePathOf = FakePlatform.PathOf,
            MiniWindows = MiniWindows, Tokens = Tokens,
            // Never the machine's own Arc: whether it runs, or its sidebar, is not the test's business.
            IsArcRunning = () => false, FindArcSidebars = () => [],
            NativeHost = new NativeHostSetup(Platform.Registry, Platform.Files,
                new BrowserLocator(Platform.Registry, Platform.Files, Platform.Environment), ExtensionIds.Load(), FakePlatform.HostPath),
        });
    }

    public ManualClock Clock => Platform.Clock;
    public AppServices Services => App.Services;
    public SidebarViewModel Sidebar => App.Sidebar;
    public FakeWindowManager Windows => Platform.Windows;

    public static AppWorld WithChromeAndEdge(out FakeBrowserDriver chrome, out FakeBrowserDriver edge)
    {
        chrome = FakeBrowserDriver.Chrome();
        edge = FakeBrowserDriver.Edge();
        return new AppWorld(chrome, edge);
    }

    /// <summary>Finish setup with the browsers given (all of them when none is named) and start the app in the background.</summary>
    public async Task<AppWorld> StartAsync(params BrowserId[] chosen)
    {
        var ids = chosen.Length > 0 ? chosen : Drivers.Select(d => d.Descriptor.Id).ToArray();
        await Session.CompleteSetupAsync(ids);
        await App.StartAsync(LaunchRequest.Parse([LaunchRequest.BackgroundSwitch]));
        return this;
    }

    public Space AddSpace(string name, string browser, string? profile = null, string? profileName = null, ArchivePeriod? period = null)
    {
        var space = Session.CreateSpace(name, browser, profile: profile, profileName: profileName);
        if (period is { } p) Session.Edit(e => SpaceEditing.SetArchivePeriod(e, space.Id, p));
        return Session.Document.Space(space.Id)!;
    }

    public Item AddPin(Space space, string title, string url, string? parentId = null) =>
        Session.Edit(e => ItemEditing.AddPin(e, space.Id, url, title, parentId));

    public Item AddFavorite(string title, string url) => Session.Edit(e => ItemEditing.AddFavorite(e, url, title));

    public Item AddFolder(Space space, string title, string? parentId = null) =>
        Session.Edit(e => ItemEditing.CreateFolder(e, space.Id, title, parentId));

    public async ValueTask DisposeAsync()
    {
        await App.DisposeAsync();
        Directory.Dispose();
    }
}

/// <summary>
/// The app composed exactly as it is on a PC (<see cref="AppComposition.Create"/>), over a fake
/// registry, file system and process list: browsers are started with real command lines and no
/// extension is paired, so Lifeboat sees no tabs.
/// </summary>
internal sealed class PcWorld : IAsyncDisposable
{
    public TempDirectory Directory { get; } = new();
    public FakePlatform Platform { get; } = new();
    public AppParts Parts { get; }
    public AppController App { get; }

    /// <param name="browsers">The executables installed on this PC.</param>
    public PcWorld(params string[] browsers)
    {
        foreach (var path in browsers) Platform.Files.AddFile(path);
        Platform.Files.AddFile(FakePlatform.HostPath);
        var minis = new NativeMiniWindows(Platform.Native, Platform.Clock)
        {
            Delay = (_, _) =>
            {
                WhileLookingForMiniWindow?.Invoke();
                return Task.CompletedTask;
            },
        };
        // Everything as composed, except that the pairing host connects in memory instead of over a named pipe.
        Parts = AppComposition.Create(Platform.Build(), Platform.Environment, Platform.Processes, Directory.Path, minis, () => Listener);
        App = new AppController(Platform.Build(), Parts);
    }

    public InMemoryPairingListener Listener { get; } = new();

    /// <summary>The Lifeboat extension of a browser on this PC, connecting through the pairing host.</summary>
    public TestExtension Extension(string browser = "chrome") => new(Listener.Connect(), browser, "chrome-extension://" + Parts.ExtensionIds.For("chrome") + "/");

    /// <summary>Called each time the app looks for a mini window it has just asked a browser to open and has not found yet.</summary>
    public Action? WhileLookingForMiniWindow { get; set; }

    public LifeboatSession Session => Parts.Session;
    public ManualClock Clock => Platform.Clock;
    public NativeMiniWindows MiniWindows => Parts.MiniWindows!;

    public async Task<PcWorld> StartAsync(params BrowserId[] chosen)
    {
        await Session.CompleteSetupAsync(chosen);
        await App.StartAsync(LaunchRequest.Parse([LaunchRequest.BackgroundSwitch]));
        return this;
    }

    /// <summary>The command line of the last browser process started, as one string.</summary>
    public string LastCommandLine => Platform.Processes.Started.Count == 0
        ? ""
        : Platform.Processes.Started[^1].FileName + " " + string.Join(' ', Platform.Processes.Started[^1].Arguments);

    public async ValueTask DisposeAsync()
    {
        await App.DisposeAsync();
        Directory.Dispose();
    }
}

internal static class Wait
{
    public static async Task UntilAsync(Func<bool> condition, string what, int timeoutMs = 5000)
    {
        var started = Environment.TickCount64;
        while (!TestUi.Read(condition))
        {
            if (Environment.TickCount64 - started > timeoutMs) Assert.Fail("Timed out waiting for " + what);
            await Task.Delay(5);
        }
    }
}

/// <summary>
/// The other end of the pairing protocol: what the Lifeboat extension and its native host send, and
/// a browser's worth of windows and tabs to report. It speaks the real framing over the stream.
/// </summary>
internal sealed class TestExtension : IAsyncDisposable
{
    private readonly Stream _stream;
    private readonly string _origin;
    private readonly Task _pump;
    private readonly ChunkAssembler _chunks = new();
    private readonly SemaphoreSlim _writing = new(1, 1);
    private readonly Lock _lock = new();
    private readonly List<PairingMessage> _received = [];
    private int _nextId = 100;

    public TestExtension(Stream stream, string browser, string origin)
    {
        _stream = stream;
        _origin = origin;
        Browser = browser;
        _pump = Task.Run(PumpAsync);
    }

    public string Browser { get; }
    public string? Token { get; set; }
    public bool SplitView { get; set; } = true;
    public JsonArray Windows { get; } = [];
    public List<(string Name, JsonObject Args)> Commands { get; } = [];

    public IReadOnlyList<PairingMessage> Received
    {
        get { lock (_lock) return _received.ToArray(); }
    }

    public async Task SendAsync(string type, JsonObject? payload = null, string? id = null)
    {
        await _writing.WaitAsync();
        try
        {
            foreach (var part in Chunking.Split(new PairingMessage(type, payload ?? new JsonObject(), id))) await MessageFraming.WriteAsync(_stream, part.ToUtf8());
        }
        finally
        {
            _writing.Release();
        }
    }

    public async Task<PairingMessage> WaitForAsync(string type)
    {
        await Wait.UntilAsync(() => Received.Any(m => m.Type == type), $"{type} (got: {string.Join(", ", Received.Select(m => m.Type))})");
        return Received.First(m => m.Type == type);
    }

    /// <summary>The host announces the browser, the extension says hello. Returns once the app has answered.</summary>
    public async Task<PairingMessage> HelloAsync(string? profileHint = null)
    {
        await SendAsync(MessageTypes.HostHello, new JsonObject { ["browser"] = Browser, ["origin"] = _origin });
        await SendAsync(MessageTypes.Hello, new JsonObject
        {
            ["extensionVersion"] = "1.0.0", ["browser"] = Browser,
            ["capabilities"] = new JsonObject { ["sidePanel"] = true, ["tabGroups"] = true, ["splitView"] = SplitView, ["userScripts"] = false, ["tabsMove"] = true },
            ["token"] = Token, ["profileHint"] = profileHint,
        }, "hello-1");
        return await WaitForAsync(MessageTypes.Welcome);
    }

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
            foreach (var (tabId, title, url) in tabs) AddTabLocked(window, tabId, title, url, tabId == tabs[^1].Id);
        }
        return window;
    }

    public int OpenTab(int windowId, string title, string url)
    {
        lock (_lock)
        {
            var id = _nextId++;
            AddTabLocked(Windows.Select(w => w!.AsObject()).Single(w => w["id"]!.GetValue<int>() == windowId), id, title, url, true);
            return id;
        }
    }

    public JsonObject Tab(int tabId)
    {
        lock (_lock) return Windows.SelectMany(w => w!["tabs"]!.AsArray()).Select(t => t!.AsObject()).Single(t => t["id"]!.GetValue<int>() == tabId);
    }

    private static void AddTabLocked(JsonObject window, int id, string title, string url, bool active)
    {
        var tabs = window["tabs"]!.AsArray();
        if (active) foreach (var other in tabs) other!["active"] = false;
        tabs.Add(new JsonObject
        {
            ["id"] = id, ["index"] = tabs.Count, ["title"] = title, ["url"] = url, ["active"] = active, ["loading"] = false, ["pinned"] = false,
            ["audible"] = false, ["muted"] = false, ["groupId"] = -1, ["splitWith"] = null, ["spaceId"] = null, ["itemId"] = null,
            ["boosted"] = false, ["lastViewed"] = null,
        });
    }

    public Task SendSnapshotAsync()
    {
        JsonObject payload;
        lock (_lock) payload = new JsonObject { ["windows"] = Windows.DeepClone(), ["groups"] = new JsonArray() };
        return SendAsync(MessageTypes.TabsSnapshot, payload);
    }

    private async Task PumpAsync()
    {
        try
        {
            while (true)
            {
                var frame = await MessageFraming.ReadAsync(_stream, PairingProtocol.MaxBytesTowardsExtension);
                if (frame is null) break;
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
                    case MessageTypes.Ping:
                        await SendAsync(MessageTypes.Pong);
                        break;
                    case MessageTypes.SnapshotRequest:
                        await SendSnapshotAsync();
                        break;
                    case MessageTypes.PairConfirmed:
                        Token = message.Payload?["token"]?.GetValue<string>();
                        break;
                    case MessageTypes.Command:
                        lock (Commands) Commands.Add((message.Payload!["name"]!.GetValue<string>(), (JsonObject)(message.Payload["args"]?.DeepClone() ?? new JsonObject())));
                        await _writing.WaitAsync();
                        try
                        {
                            foreach (var part in Chunking.Split(PairingMessage.ResultFor(message, true, null, null))) await MessageFraming.WriteAsync(_stream, part.ToUtf8());
                        }
                        finally
                        {
                            _writing.Release();
                        }
                        break;
                }
            }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or EndOfStreamException or InvalidDataException)
        {
            // The app went away.
        }
    }

    public async ValueTask DisposeAsync()
    {
        await _stream.DisposeAsync();
        await _pump.WaitAsync(TimeSpan.FromSeconds(5));
    }
}
