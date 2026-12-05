using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Lifeboat.Core.Model;
using Lifeboat.Drivers;

namespace Lifeboat.Pairing;

/// <summary>
/// One paired extension, as the driver sees it: something commands can be sent to. The pairing
/// server's connection implements it; a test can too.
/// </summary>
public interface IExtensionLink
{
    ExtensionCapabilities Capabilities { get; }
    /// <summary>The profile's name or email as the extension knows it, or null.</summary>
    string? ProfileHint { get; }

    /// <summary>
    /// Send a command and wait for its result. Returns the result's data. Throws
    /// <see cref="DriverException"/>: Unsupported when the browser cannot do it, TimedOut when no
    /// answer came, Failed with the extension's own error otherwise.
    /// </summary>
    Task<JsonObject?> SendCommandAsync(string name, JsonObject args, CancellationToken cancellationToken = default);

    /// <summary>Ask for a fresh <c>tabs.snapshot</c>.</summary>
    Task RequestSnapshotAsync(CancellationToken cancellationToken = default);
}

/// <summary>
/// The Windows driver for a Chromium-family browser. Without an extension it can do what launch
/// options can: say whether the browser is installed and running, list its profiles, start it, and
/// open an address in a tab, a new window, a profile or a mini window. A paired extension adds the
/// rest: the tabs as they change, focus, close, navigate, move, and the extension-only features.
///
/// Access, in the driver's terms: Granted while a paired extension is connected; Denied after the
/// user declined pairing; BrowserNotRunning when it was paired before and the browser is closed;
/// NotDetermined otherwise (no extension, or not paired yet).
/// </summary>
public sealed class ExtensionBrowserDriver : IBrowserDriver, IExtensionFeatures, IExtensionSources
{
    private sealed class LinkState
    {
        public required IExtensionLink Link;
        public IReadOnlyList<WindowSnapshot> Windows = [];
        public IReadOnlyList<TabGroup> Groups = [];
        public IReadOnlyList<MediaPlayer> Players = [];
        public readonly TaskCompletionSource FirstSnapshot = new(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    private readonly IBrowserLauncher _launcher;
    private readonly Lock _lock = new();
    private readonly List<LinkState> _links = [];
    private readonly List<Action<BrowserEvent>> _handlers = [];
    private bool _declined;
    private bool _everPaired;

    /// <param name="launcher">What works without the extension (Lifeboat.Launch's <c>WindowsBrowserLauncher</c>).</param>
    public ExtensionBrowserDriver(IBrowserLauncher launcher)
    {
        _launcher = launcher;
        Descriptor = launcher.Descriptor with { Capabilities = launcher.Descriptor.Capabilities with { LiveEvents = true, MoveTabs = true } };
    }

    public BrowserDescriptor Descriptor { get; }

    /// <summary>How long to wait after the extension's connection closes before deciding whether the browser quit or only the extension went.</summary>
    public TimeSpan DisconnectGrace { get; init; } = TimeSpan.FromSeconds(1.5);

    /// <summary>How long <see cref="SnapshotAsync"/> waits for the first snapshot of a connection that has just been made.</summary>
    public TimeSpan SnapshotWait { get; init; } = TimeSpan.FromSeconds(2);

    /// <summary>
    /// Set by the pairing server: asks again for a pairing that was declined, on any connection of
    /// this browser that is waiting. Called from <see cref="RequestAccessAsync"/>.
    /// </summary>
    public Func<CancellationToken, Task>? PairingRequested { get; set; }

    // ---- What the pairing server tells the driver ----

    /// <summary>A paired extension is connected.</summary>
    public void Attach(IExtensionLink link)
    {
        lock (_lock)
        {
            if (_links.Any(l => ReferenceEquals(l.Link, link))) return;
            _links.Add(new LinkState { Link = link });
            _declined = false;
            _everPaired = true;
        }
        Emit(new BrowserEvent.AccessChanged(Descriptor.Id, AccessStatus.Granted));
        FeaturesChanged?.Invoke();
    }

    /// <summary>The extension's connection closed: its browser quit, or the extension was removed or stopped.</summary>
    public async Task DetachAsync(IExtensionLink link)
    {
        bool last;
        lock (_lock)
        {
            var state = _links.FirstOrDefault(l => ReferenceEquals(l.Link, link));
            if (state is null) return;
            _links.Remove(state);
            state.FirstSnapshot.TrySetResult();
            last = _links.Count == 0;
        }
        FeaturesChanged?.Invoke();
        if (!last)
        {
            Emit(new BrowserEvent.SnapshotChanged(CurrentSnapshot()));
            return;
        }

        // A browser that is quitting closes the connection a moment before its process goes.
        var deadline = DateTime.UtcNow + DisconnectGrace;
        var running = await SafeIsRunningAsync().ConfigureAwait(false);
        while (running && DateTime.UtcNow < deadline)
        {
            await Task.Delay(TimeSpan.FromMilliseconds(100)).ConfigureAwait(false);
            running = await SafeIsRunningAsync().ConfigureAwait(false);
        }
        lock (_lock)
        {
            if (_links.Count > 0) return; // It came back in the meantime.
        }
        if (running) Emit(new BrowserEvent.AccessChanged(Descriptor.Id, AccessStatus.NotDetermined));
        else Emit(new BrowserEvent.Quit(Descriptor.Id));
    }

    private async Task<bool> SafeIsRunningAsync()
    {
        try
        {
            return await _launcher.IsRunningAsync().ConfigureAwait(false);
        }
        catch (Exception e) when (e is IOException or InvalidOperationException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    /// <summary>The user answered no to the pairing question.</summary>
    public void MarkDeclined()
    {
        lock (_lock) _declined = true;
        Emit(new BrowserEvent.AccessChanged(Descriptor.Id, AccessStatus.Denied));
    }

    /// <summary>Whether an extension in this browser has been paired before, as the token store remembers.</summary>
    public void SetPreviouslyPaired(bool value)
    {
        lock (_lock) _everPaired = value;
    }

    /// <summary>A <c>tabs.snapshot</c> arrived on a link.</summary>
    public void ReportTabs(IExtensionLink link, IReadOnlyList<WindowSnapshot> windows, IReadOnlyList<TabGroup> groups)
    {
        lock (_lock)
        {
            var state = _links.FirstOrDefault(l => ReferenceEquals(l.Link, link));
            if (state is null) return;
            state.Windows = windows;
            state.Groups = groups;
            state.FirstSnapshot.TrySetResult();
        }
        Emit(new BrowserEvent.SnapshotChanged(CurrentSnapshot()));
        FeaturesChanged?.Invoke();
    }

    /// <summary>A <c>media.state</c> arrived on a link.</summary>
    public void ReportPlayers(IExtensionLink link, IReadOnlyList<MediaPlayer> players)
    {
        lock (_lock)
        {
            var state = _links.FirstOrDefault(l => ReferenceEquals(l.Link, link));
            if (state is null) return;
            state.Players = players;
        }
        FeaturesChanged?.Invoke();
    }

    private BrowserSnapshot CurrentSnapshot()
    {
        lock (_lock)
        {
            var windows = _links.SelectMany(l => l.Windows).ToList();
            // With several profiles connected each extension calls its own window focused; one browser has one frontmost window.
            var seenFront = false;
            for (var i = 0; i < windows.Count; i++)
            {
                if (!windows[i].IsFrontmost) continue;
                if (seenFront) windows[i] = windows[i] with { IsFrontmost = false };
                seenFront = true;
            }
            return new BrowserSnapshot(Descriptor.Id, true, windows);
        }
    }

    private void Emit(BrowserEvent e)
    {
        Action<BrowserEvent>[] handlers;
        lock (_lock) handlers = _handlers.ToArray();
        foreach (var handler in handlers) handler(e);
    }

    // ---- IBrowserDriver ----

    public Task<bool> IsInstalledAsync(CancellationToken cancellationToken = default) => _launcher.IsInstalledAsync(cancellationToken);

    public async Task<bool> IsRunningAsync(CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            if (_links.Count > 0) return true;
        }
        return await _launcher.IsRunningAsync(cancellationToken).ConfigureAwait(false);
    }

    public async Task<AccessStatus> GetAccessStatusAsync(CancellationToken cancellationToken = default)
    {
        bool everPaired;
        lock (_lock)
        {
            if (_links.Count > 0) return AccessStatus.Granted;
            if (_declined) return AccessStatus.Denied;
            everPaired = _everPaired;
        }
        if (!await _launcher.IsInstalledAsync(cancellationToken).ConfigureAwait(false)) return AccessStatus.NotInstalled;
        if (everPaired && !await _launcher.IsRunningAsync(cancellationToken).ConfigureAwait(false)) return AccessStatus.BrowserNotRunning;
        return AccessStatus.NotDetermined;
    }

    /// <summary>
    /// There is no system prompt on Windows. Asking for access means: forget an earlier "no", and if
    /// an extension is connected and waiting, put the pairing question again.
    /// </summary>
    public async Task<AccessStatus> RequestAccessAsync(CancellationToken cancellationToken = default)
    {
        bool wasDeclined;
        lock (_lock)
        {
            wasDeclined = _declined;
            _declined = false;
        }
        if (wasDeclined && PairingRequested is { } ask) await ask(cancellationToken).ConfigureAwait(false);
        return await GetAccessStatusAsync(cancellationToken).ConfigureAwait(false);
    }

    public Task<IReadOnlyList<BrowserProfile>> GetProfilesAsync(CancellationToken cancellationToken = default) =>
        _launcher.GetProfilesAsync(cancellationToken);

    public async Task<BrowserSnapshot> SnapshotAsync(CancellationToken cancellationToken = default)
    {
        List<LinkState> waiting;
        lock (_lock) waiting = _links.Where(l => !l.FirstSnapshot.Task.IsCompleted).ToList();
        foreach (var state in waiting)
        {
            try
            {
                await state.Link.RequestSnapshotAsync(cancellationToken).ConfigureAwait(false);
                await state.FirstSnapshot.Task.WaitAsync(SnapshotWait, cancellationToken).ConfigureAwait(false);
            }
            catch (TimeoutException)
            {
                throw new DriverException(DriverErrorKind.TimedOut, "The extension has not sent its tabs yet.");
            }
            catch (IOException)
            {
                // The connection went while we waited; what is left is reported below.
            }
        }
        bool connected;
        lock (_lock) connected = _links.Count > 0;
        if (connected) return CurrentSnapshot();
        if (!await _launcher.IsRunningAsync(cancellationToken).ConfigureAwait(false)) return BrowserSnapshot.NotRunning(Descriptor.Id);
        throw new DriverException(DriverErrorKind.AccessNotDetermined, "No paired extension is connected.");
    }

    public Task LaunchAsync(CancellationToken cancellationToken = default) => _launcher.LaunchAsync(cancellationToken);

    public Task<OpenResult> OpenAsync(OpenRequest request, CancellationToken cancellationToken = default) =>
        OpenAsync(request, null, null, cancellationToken);

    public async Task<OpenResult> OpenAsync(OpenRequest request, string? spaceId, string? itemId, CancellationToken cancellationToken = default)
    {
        var placement = request.EffectivePlacement;
        IExtensionLink? link = null;
        WindowRef? window = null;
        var newWindow = false;
        switch (placement)
        {
            case OpenPlacement.Tab { In: { } target }:
                link = LinkFor(target);
                window = link is null ? null : target;
                break;
            case OpenPlacement.Tab when request.Profile is null:
                link = AnyLink();
                break;
            case OpenPlacement.NewWindow when request.Profile is null:
                link = AnyLink();
                newWindow = true;
                break;
        }

        // A mini window and a named profile are things only launch options can ask for. So is everything, with no extension.
        if (link is null)
        {
            await _launcher.OpenAsync(request, cancellationToken).ConfigureAwait(false);
            return new OpenResult(null, null);
        }

        var args = new JsonObject
        {
            ["url"] = request.Url.AbsoluteUri,
            ["windowId"] = window is { } w && int.TryParse(w.Id, NumberStyles.None, CultureInfo.InvariantCulture, out var windowId) ? windowId : null,
            ["active"] = request.Activate,
            ["spaceId"] = spaceId,
            ["itemId"] = itemId,
            ["newWindow"] = newWindow,
        };
        var data = await link.SendCommandAsync(CommandNames.TabsOpen, args, cancellationToken).ConfigureAwait(false);
        var tabId = ExtensionPayloads.IdText(data?["tabId"]);
        var openedIn = ExtensionPayloads.IdText(data?["windowId"]);
        if (tabId is null || openedIn is null) return new OpenResult(null, null);
        return new OpenResult(new TabRef(Descriptor.Id, openedIn, tabId), new WindowRef(Descriptor.Id, openedIn));
    }

    public Task FocusAsync(TabRef tab, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(tab), CommandNames.TabsFocus, new JsonObject { ["tabId"] = TabNumber(tab) }, cancellationToken);

    public Task FocusAsync(WindowRef window, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(window), CommandNames.WindowsFocus, new JsonObject { ["windowId"] = WindowNumber(window) }, cancellationToken);

    public Task CloseAsync(TabRef tab, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(tab), CommandNames.TabsClose, new JsonObject { ["tabIds"] = new JsonArray(TabNumber(tab)) }, cancellationToken);

    /// <summary>The protocol closes tabs, not windows: closing every tab of a window closes it.</summary>
    public Task CloseAsync(WindowRef window, CancellationToken cancellationToken = default)
    {
        var link = RequireLink(window);
        JsonArray ids;
        lock (_lock)
        {
            var tabs = _links.SelectMany(l => l.Windows).FirstOrDefault(w => w.Ref == window)?.Tabs ?? [];
            ids = new JsonArray(tabs.Select(t => (JsonNode)TabNumber(t.Ref)).ToArray());
        }
        if (ids.Count == 0) throw new DriverException(DriverErrorKind.WindowNotFound);
        return SendAsync(link, CommandNames.TabsClose, new JsonObject { ["tabIds"] = ids }, cancellationToken);
    }

    public Task NavigateAsync(TabRef tab, Uri url, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(tab), CommandNames.TabsNavigate, new JsonObject { ["tabId"] = TabNumber(tab), ["url"] = url.AbsoluteUri }, cancellationToken);

    public Task SetFrameAsync(WindowFrame frame, WindowRef window, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(window), CommandNames.WindowsSetFrame, new JsonObject
        {
            ["windowId"] = WindowNumber(window), ["frame"] = ExtensionPayloads.FrameNode(frame),
        }, cancellationToken);

    public IDisposable Subscribe(Action<BrowserEvent> handler)
    {
        lock (_lock) _handlers.Add(handler);
        return new Subscription(() =>
        {
            lock (_lock) _handlers.Remove(handler);
        });
    }

    private sealed class Subscription(Action dispose) : IDisposable
    {
        private Action? _dispose = dispose;
        public void Dispose() => Interlocked.Exchange(ref _dispose, null)?.Invoke();
    }

    // ---- IExtensionFeatures ----

    public bool IsExtensionConnected
    {
        get { lock (_lock) return _links.Count > 0; }
    }

    public ExtensionCapabilities ExtensionCapabilities
    {
        get { lock (_lock) return _links.FirstOrDefault()?.Link.Capabilities ?? new ExtensionCapabilities(); }
    }

    public IReadOnlyList<MediaPlayer> Players
    {
        get { lock (_lock) return _links.SelectMany(l => l.Players).ToArray(); }
    }

    public IReadOnlyList<TabGroup> Groups
    {
        get { lock (_lock) return _links.SelectMany(l => l.Groups).ToArray(); }
    }

    public event Action? FeaturesChanged;

    public Task ActivateSpaceAsync(string spaceId, CancellationToken cancellationToken = default) =>
        SendToAllAsync(CommandNames.SpacesActivate, () => new JsonObject { ["spaceId"] = spaceId }, cancellationToken);

    public Task MoveTabAsync(TabRef tab, WindowRef? window, int index, string? spaceId, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(tab), CommandNames.TabsMove, new JsonObject
        {
            ["tabId"] = TabNumber(tab), ["windowId"] = WindowNumber(window ?? tab.Window), ["index"] = index, ["spaceId"] = spaceId,
        }, cancellationToken);

    public Task ControlMediaAsync(TabRef tab, MediaAction action, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(tab), CommandNames.MediaControl, new JsonObject
        {
            ["tabId"] = TabNumber(tab), ["action"] = ExtensionPayloads.MediaActionName(action),
        }, cancellationToken);

    public Task OpenPeekAsync(TabRef tab, Uri url, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(tab), CommandNames.PeekOpen, new JsonObject { ["tabId"] = TabNumber(tab), ["url"] = url.AbsoluteUri }, cancellationToken);

    public Task CreateSplitAsync(TabRef tab, TabRef with, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(tab), CommandNames.SplitCreate, new JsonObject { ["tabId"] = TabNumber(tab), ["withTabId"] = TabNumber(with) }, cancellationToken);

    public Task RemoveSplitAsync(TabRef tab, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(tab), CommandNames.SplitRemove, new JsonObject { ["tabId"] = TabNumber(tab) }, cancellationToken);

    public Task SwapSplitAsync(TabRef tab, CancellationToken cancellationToken = default) =>
        SendAsync(RequireLink(tab), CommandNames.SplitSwap, new JsonObject { ["tabId"] = TabNumber(tab) }, cancellationToken);

    public Task SetBoostEnabledAsync(string boostId, bool enabled, CancellationToken cancellationToken = default) =>
        SendToAllAsync(CommandNames.BoostsSetEnabled, () => new JsonObject { ["id"] = boostId, ["enabled"] = enabled }, cancellationToken);

    public Task SetAllBoostsEnabledAsync(bool enabled, CancellationToken cancellationToken = default) =>
        SendToAllAsync(CommandNames.BoostsSetAllEnabled, () => new JsonObject { ["enabled"] = enabled }, cancellationToken);

    // ---- The browser's own bookmarks and history (X9 item 2) ----

    public Task<IReadOnlyList<BrowserPage>> SearchBookmarksAsync(string query, int limit = 20, CancellationToken cancellationToken = default) =>
        SearchAsync(CommandNames.BookmarksSearch, query, limit, cancellationToken);

    public Task<IReadOnlyList<BrowserPage>> SearchHistoryAsync(string query, int limit = 20, CancellationToken cancellationToken = default) =>
        SearchAsync(CommandNames.HistorySearch, query, limit, cancellationToken);

    private async Task<IReadOnlyList<BrowserPage>> SearchAsync(string command, string query, int limit, CancellationToken cancellationToken)
    {
        var link = AnyLink() ?? throw new DriverException(DriverErrorKind.AccessNotDetermined, "No paired extension is connected.");
        var data = await link.SendCommandAsync(command, new JsonObject { ["query"] = query, ["limit"] = limit }, cancellationToken).ConfigureAwait(false);
        var pages = new List<BrowserPage>();
        if (data?["items"] is not JsonArray items) return pages;
        foreach (var node in items)
        {
            if (node is not JsonObject item || ExtensionPayloads.Text(item["url"]) is not { Length: > 0 } url) continue;
            DateTimeOffset? visited = ExtensionPayloads.Text(item["lastVisited"]) is { } text && LifeboatJson.TryParseTime(text, out var time) ? time : null;
            pages.Add(new BrowserPage(ExtensionPayloads.Text(item["title"]) is { Length: > 0 } title ? title : url, url, visited));
            if (pages.Count >= limit) break;
        }
        return pages;
    }

    // ---- Routing commands to the right extension ----

    private static async Task SendAsync(IExtensionLink link, string name, JsonObject args, CancellationToken cancellationToken) =>
        await link.SendCommandAsync(name, args, cancellationToken).ConfigureAwait(false);

    private async Task SendToAllAsync(string name, Func<JsonObject> args, CancellationToken cancellationToken)
    {
        List<IExtensionLink> links;
        lock (_lock) links = _links.Select(l => l.Link).ToList();
        if (links.Count == 0) throw new DriverException(DriverErrorKind.AccessNotDetermined, "No paired extension is connected.");
        foreach (var link in links) await link.SendCommandAsync(name, args(), cancellationToken).ConfigureAwait(false);
    }

    private IExtensionLink? AnyLink()
    {
        lock (_lock)
        {
            // Prefer the extension whose window is in front: that is where a new tab is expected.
            return (_links.FirstOrDefault(l => l.Windows.Any(w => w.IsFrontmost && w.Kind == WindowKind.Normal)) ?? _links.FirstOrDefault())?.Link;
        }
    }

    private IExtensionLink? LinkFor(WindowRef window)
    {
        lock (_lock) return _links.FirstOrDefault(l => l.Windows.Any(w => w.Ref == window))?.Link;
    }

    private IExtensionLink RequireLink(WindowRef window)
    {
        lock (_lock)
        {
            if (_links.Count == 0) throw new DriverException(DriverErrorKind.AccessNotDetermined, "No paired extension is connected.");
            return _links.FirstOrDefault(l => l.Windows.Any(w => w.Ref == window))?.Link
                   ?? (_links.Count == 1 ? _links[0].Link : throw new DriverException(DriverErrorKind.WindowNotFound));
        }
    }

    private IExtensionLink RequireLink(TabRef tab)
    {
        lock (_lock)
        {
            if (_links.Count == 0) throw new DriverException(DriverErrorKind.AccessNotDetermined, "No paired extension is connected.");
            return _links.FirstOrDefault(l => l.Windows.Any(w => w.Tabs.Any(t => t.Ref.Id == tab.Id)))?.Link
                   ?? (_links.Count == 1 ? _links[0].Link : throw new DriverException(DriverErrorKind.TabNotFound));
        }
    }

    private static int TabNumber(TabRef tab) =>
        int.TryParse(tab.Id, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var id) ? id : throw new DriverException(DriverErrorKind.TabNotFound, tab.Id);

    private static int WindowNumber(WindowRef window) =>
        int.TryParse(window.Id, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var id) ? id : throw new DriverException(DriverErrorKind.WindowNotFound, window.Id);
}

/// <summary>Reads and writes the shapes the protocol names: Window, Tab, Group, Player.</summary>
public static class ExtensionPayloads
{
    /// <summary>The windows of a <c>tabs.snapshot</c>. Anything malformed is skipped rather than failing the whole snapshot.</summary>
    public static IReadOnlyList<WindowSnapshot> ParseWindows(BrowserId browser, JsonObject? payload)
    {
        var windows = new List<WindowSnapshot>();
        if (payload?["windows"] is not JsonArray array) return windows;
        foreach (var node in array)
        {
            if (node is not JsonObject window || IdText(window["id"]) is not { } windowId) continue;
            var type = Text(window["type"]) ?? "normal";
            var tabs = new List<TabSnapshot>();
            if (window["tabs"] is JsonArray tabArray)
            {
                foreach (var tabNode in tabArray)
                {
                    if (tabNode is not JsonObject tab || IdText(tab["id"]) is not { } tabId) continue;
                    DateTimeOffset? lastViewed = LifeboatJson.TryParseTime(Text(tab["lastViewed"]), out var viewed) ? viewed : null;
                    tabs.Add(new TabSnapshot(
                        new TabRef(browser, windowId, tabId),
                        Int(tab["index"]) ?? tabs.Count,
                        Text(tab["title"]) ?? "",
                        Text(tab["url"]) ?? "",
                        Bool(tab["active"]),
                        Bool(tab["loading"]),
                        new TabHints
                        {
                            SpaceId = Text(tab["spaceId"]), ItemId = Text(tab["itemId"]), LastViewed = lastViewed, Pinned = Bool(tab["pinned"]),
                            Audible = Bool(tab["audible"]), Muted = Bool(tab["muted"]), GroupId = Int(tab["groupId"]) ?? -1,
                            SplitWith = IdText(tab["splitWith"]), Boosted = Bool(tab["boosted"]),
                        }));
                }
            }
            WindowFrame? frame = window["frame"] is JsonObject f && Number(f["x"]) is { } x && Number(f["y"]) is { } y &&
                                 Number(f["width"]) is { } width && Number(f["height"]) is { } height
                ? new WindowFrame(x, y, width, height)
                : null;
            windows.Add(new WindowSnapshot(
                new WindowRef(browser, windowId),
                type is "app" or "popup" ? WindowKind.App : WindowKind.Normal,
                tabs, frame, Bool(window["focused"]), Text(window["state"]) == "minimized"));
        }
        return windows;
    }

    public static IReadOnlyList<TabGroup> ParseGroups(BrowserId browser, JsonObject? payload)
    {
        var groups = new List<TabGroup>();
        if (payload?["groups"] is not JsonArray array) return groups;
        foreach (var node in array)
        {
            if (node is not JsonObject group || IdText(group["id"]) is not { } id || IdText(group["windowId"]) is not { } windowId) continue;
            groups.Add(new TabGroup(id, new WindowRef(browser, windowId), Text(group["title"]) ?? "", Text(group["color"]) ?? "grey",
                Bool(group["collapsed"]), Text(group["spaceId"])));
        }
        return groups;
    }

    /// <summary>The players of a <c>media.state</c>. The window of each tab is looked up in the windows last reported.</summary>
    public static IReadOnlyList<MediaPlayer> ParsePlayers(BrowserId browser, JsonObject? payload, IEnumerable<WindowSnapshot> windows)
    {
        var players = new List<MediaPlayer>();
        if (payload?["players"] is not JsonArray array) return players;
        var windowOfTab = windows.SelectMany(w => w.Tabs).GroupBy(t => t.Ref.Id).ToDictionary(g => g.Key, g => g.First().Ref.WindowId);
        foreach (var node in array)
        {
            if (node is not JsonObject player || IdText(player["tabId"]) is not { } tabId) continue;
            players.Add(new MediaPlayer(
                new TabRef(browser, windowOfTab.GetValueOrDefault(tabId, ""), tabId), Text(player["title"]) ?? "", Text(player["artist"]),
                Bool(player["playing"]), Bool(player["muted"]), Bool(player["hasNext"]), Bool(player["hasPrevious"]),
                Bool(player["canPictureInPicture"]), Bool(player["inPictureInPicture"])));
        }
        return players;
    }

    public static ExtensionCapabilities ParseCapabilities(JsonNode? node) => node is JsonObject c
        ? new ExtensionCapabilities(Bool(c["sidePanel"]), Bool(c["tabGroups"]), Bool(c["splitView"]), Bool(c["userScripts"]), Bool(c["tabsMove"]))
        : new ExtensionCapabilities();

    public static JsonObject FrameNode(WindowFrame frame) => new()
    {
        ["x"] = frame.X, ["y"] = frame.Y, ["width"] = frame.Width, ["height"] = frame.Height,
    };

    public static string MediaActionName(MediaAction action) => action switch
    {
        MediaAction.Play => "play",
        MediaAction.Pause => "pause",
        MediaAction.Toggle => "toggle",
        MediaAction.Mute => "mute",
        MediaAction.Unmute => "unmute",
        MediaAction.Next => "next",
        MediaAction.Previous => "previous",
        MediaAction.PictureInPicture => "pictureInPicture",
        _ => throw new ArgumentOutOfRangeException(nameof(action)),
    };

    /// <summary>A browser's numeric id as text. Null for anything that is not a whole number.</summary>
    internal static string? IdText(JsonNode? node)
    {
        if (node is not JsonValue value || value.GetValueKind() != JsonValueKind.Number) return null;
        var text = value.ToJsonString();
        return long.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var id) ? id.ToString(CultureInfo.InvariantCulture) : null;
    }

    internal static string? Text(JsonNode? node) =>
        node is JsonValue value && value.GetValueKind() == JsonValueKind.String ? value.GetValue<string>() : null;

    internal static bool Bool(JsonNode? node) => node is JsonValue value && value.GetValueKind() == JsonValueKind.True;

    internal static int? Int(JsonNode? node) =>
        node is JsonValue value && value.GetValueKind() == JsonValueKind.Number &&
        int.TryParse(value.ToJsonString(), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var number)
            ? number
            : null;

    internal static double? Number(JsonNode? node) =>
        node is JsonValue value && value.GetValueKind() == JsonValueKind.Number &&
        double.TryParse(value.ToJsonString(), NumberStyles.Float, CultureInfo.InvariantCulture, out var number)
            ? number
            : null;
}
