using Lifeboat.Core.Archive;
using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Session;

/// <summary>
/// The live layer over the browser drivers: which tab is open where, which Space and item each tab
/// belongs to, when it was last viewed, and how each browser stands with Lifeboat. Everything the
/// sidebar, the command bar and the link catcher do goes through here, and everything here reaches
/// a browser only through <see cref="IBrowserDriver"/> (constitution principle 2).
///
/// Thread-safe. Methods may be called from any thread; <see cref="Changed"/> may be raised on any
/// thread, so a UI marshals it to its own.
/// </summary>
public sealed partial class LifeboatSession : IDisposable
{
    private static readonly TimeSpan PendingLifetime = TimeSpan.FromSeconds(30);
    private static readonly TimeSpan UnseenGrace = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan RestoreWindow = TimeSpan.FromSeconds(15);
    public static readonly TimeSpan SpaceDeleteUndoLifetime = TimeSpan.FromSeconds(10);
    /// <summary>How long a backup import can be undone. Its Undo only takes back what is still as the import left it, so it can stay a while.</summary>
    public static readonly TimeSpan ImportUndoLifetime = TimeSpan.FromMinutes(10);

    private sealed class Pending
    {
        public required BrowserId Browser;
        public required string NormalizedUrl;
        public string? SpaceId;
        public string? ItemId;
        public string? MiniId;
        public bool AssignWindow;
        public string? Profile;
        public required DateTimeOffset Expires;
    }

    private readonly Lock _gate = new();
    private readonly Dictionary<BrowserId, IBrowserDriver> _drivers = [];
    private readonly List<BrowserId> _driverOrder = [];
    private readonly Dictionary<BrowserId, IDisposable> _subscriptions = [];
    private readonly Dictionary<TabRef, LiveTab> _tabs = [];
    private readonly Dictionary<string, TabRef> _itemTabs = new(StringComparer.Ordinal);
    private readonly Dictionary<WindowRef, WindowAssignment> _windows = [];
    private readonly List<DormantTab> _dormant = [];
    private readonly List<Pending> _pending = [];
    private readonly HashSet<TabRef> _closingByUs = [];
    private readonly Dictionary<BrowserId, bool> _running = [];
    private readonly Dictionary<BrowserId, DateTimeOffset> _launchedAt = [];
    private readonly HashSet<BrowserId> _awaitingFirstSnapshot = [];
    private readonly Dictionary<BrowserId, AccessStatus> _access = [];
    private readonly List<MiniWindow> _minis = [];
    private readonly Dictionary<WindowRef, WindowState> _frames = [];
    private readonly List<TabRef> _viewOrder = [];
    private readonly Dictionary<string, Task<TabRef?>> _opening = new(StringComparer.Ordinal);
    private readonly string _devicePath;
    private string? _activeSpaceId;
    private bool _setupCompleted;
    private bool _startAtLoginOffered;
    private BrowserId? _frontmostBrowser;
    private bool _started;
    private bool _disposed;

    /// <param name="store">The document store.</param>
    /// <param name="archive">The archive.</param>
    /// <param name="drivers">One driver per browser this device can reach, in the order setup lists them.</param>
    /// <param name="clock">The clock. Null means the system clock.</param>
    /// <param name="guide">The platform's wording for connection problems. Null means the Windows wording.</param>
    public LifeboatSession(
        DocumentStore store, ArchiveStore archive, IEnumerable<IBrowserDriver> drivers, TimeProvider? clock = null,
        IConnectionGuide? guide = null)
    {
        Store = store;
        Archive = archive;
        Clock = clock ?? TimeProvider.System;
        Guide = guide ?? new WindowsConnectionGuide();
        Undo = new UndoStack(Clock);
        DailyBackups = new Backup.DailyBackups(Path.Combine(store.Directory, "Backups"), Clock);
        foreach (var driver in drivers)
        {
            if (_drivers.TryAdd(driver.Descriptor.Id, driver)) _driverOrder.Add(driver.Descriptor.Id);
        }
        _devicePath = Path.Combine(store.Directory, DeviceState.FileName);
        LoadDeviceState();
        Store.Changed += OnDocumentChanged;
        Undo.Changed += RaiseChanged;
    }

    public DocumentStore Store { get; }
    public ArchiveStore Archive { get; }
    public TimeProvider Clock { get; }
    public IConnectionGuide Guide { get; }
    public UndoStack Undo { get; }
    public Backup.DailyBackups DailyBackups { get; }

    /// <summary>The current document. Read-only; change it through <see cref="Edit"/> or the session's own methods.</summary>
    public LifeboatDocument Document => Store.Document;

    /// <summary>Raised when anything the sidebar shows may have changed: tabs, items, Spaces, connections, Undo.</summary>
    public event Action? Changed;

    /// <summary>Raised when a browser window moved, resized, came to the front or went away. The docked sidebar follows it.</summary>
    public event Action? WindowsChanged;

    /// <summary>Raised when an operation that nobody awaits fails, for example a refresh after a browser event.</summary>
    public event Action<Exception>? BackgroundError;

    private DateTimeOffset Now => Clock.GetUtcNow();

    /// <summary>Every driver, in setup order.</summary>
    public IReadOnlyList<IBrowserDriver> Drivers
    {
        get { lock (_gate) return _driverOrder.Select(id => _drivers[id]).ToArray(); }
    }

    public IBrowserDriver? Driver(BrowserId browser)
    {
        lock (_gate) return _drivers.GetValueOrDefault(browser);
    }

    /// <summary>Add a driver for a browser found after start, or replace the one for its browser.</summary>
    public void AddDriver(IBrowserDriver driver)
    {
        bool chosen;
        lock (_gate)
        {
            var id = driver.Descriptor.Id;
            if (_subscriptions.Remove(id, out var old)) old.Dispose();
            if (!_drivers.ContainsKey(id)) _driverOrder.Add(id);
            _drivers[id] = driver;
            chosen = _started && IsChosenLocked(id);
            if (chosen)
            {
                _subscriptions[id] = driver.Subscribe(OnDriverEvent);
                _awaitingFirstSnapshot.Add(id);
            }
        }
        if (chosen) _ = RefreshInBackground(driver.Descriptor.Id);
    }

    /// <summary>Apply an edit to the document (see <c>SpaceEditing</c>, <c>ItemEditing</c>, <c>RuleEditing</c>). If it throws, nothing changes.</summary>
    public void Edit(Action<DocumentEditor> edit) => Store.Update(edit);

    public T Edit<T>(Func<DocumentEditor, T> edit) => Store.Update(edit);

    /// <summary>
    /// Begin: subscribe to every connected browser and read its tabs. Never starts a browser and never
    /// asks for access (F1: a browser is started only during setup).
    /// </summary>
    public async Task StartAsync(CancellationToken cancellationToken = default)
    {
        List<BrowserId> chosen;
        lock (_gate)
        {
            if (_started) return;
            _started = true;
            chosen = _driverOrder.Where(IsChosenLocked).ToList();
            foreach (var id in chosen)
            {
                _subscriptions[id] = _drivers[id].Subscribe(OnDriverEvent);
                _awaitingFirstSnapshot.Add(id);
            }
        }
        foreach (var id in chosen) await RefreshAsync(id, cancellationToken).ConfigureAwait(false);
        RaiseChanged();
    }

    /// <summary>Read every connected browser's tabs again. The shell calls this on a timer as a safety net; changes normally arrive as events.</summary>
    public async Task RefreshAsync(CancellationToken cancellationToken = default)
    {
        List<BrowserId> chosen;
        lock (_gate) chosen = _driverOrder.Where(IsChosenLocked).ToList();
        foreach (var id in chosen) await RefreshAsync(id, cancellationToken).ConfigureAwait(false);
    }

    private async Task RefreshAsync(BrowserId browser, CancellationToken cancellationToken)
    {
        var driver = Driver(browser);
        if (driver is null) return;
        var status = await driver.GetAccessStatusAsync(cancellationToken).ConfigureAwait(false);
        var changed = false;
        lock (_gate)
        {
            if (!_access.TryGetValue(browser, out var old) || old != status)
            {
                _access[browser] = status;
                changed = true;
            }
        }
        if (status is AccessStatus.Granted or AccessStatus.BrowserNotRunning)
        {
            try
            {
                ApplySnapshot(await driver.SnapshotAsync(cancellationToken).ConfigureAwait(false));
            }
            catch (DriverException e) when (e.Kind is DriverErrorKind.NotRunning or DriverErrorKind.NotInstalled)
            {
                ApplySnapshot(BrowserSnapshot.NotRunning(browser));
            }
            catch (DriverException)
            {
                // Access went away between the two calls, or the browser is busy. The next event or refresh settles it.
            }
        }
        else if (status is AccessStatus.NotInstalled)
        {
            ApplySnapshot(BrowserSnapshot.NotRunning(browser));
        }
        else
        {
            // No access: nothing can be said about its tabs. Leave them until access returns.
            lock (_gate) _awaitingFirstSnapshot.Remove(browser);
        }
        if (changed) RaiseChanged();
    }

    private async Task RefreshInBackground(BrowserId browser)
    {
        try
        {
            await RefreshAsync(browser, CancellationToken.None).ConfigureAwait(false);
        }
        catch (Exception e) when (e is DriverException or IOException or OperationCanceledException)
        {
            BackgroundError?.Invoke(e);
        }
    }

    private void OnDriverEvent(BrowserEvent e)
    {
        switch (e)
        {
            case BrowserEvent.SnapshotChanged snapshot:
                ApplySnapshot(snapshot.Snapshot);
                break;
            case BrowserEvent.Launched launched:
                lock (_gate)
                {
                    if (!_running.GetValueOrDefault(launched.Browser)) _launchedAt[launched.Browser] = Now;
                }
                break;
            case BrowserEvent.Quit quit:
                ApplySnapshot(BrowserSnapshot.NotRunning(quit.Browser));
                break;
            case BrowserEvent.AccessChanged access:
                lock (_gate)
                {
                    _access[access.Browser] = access.Status;
                    // Without access nothing can be said about its tabs: they are set aside, not closed and not lost.
                    if (access.Status is not (AccessStatus.Granted or AccessStatus.BrowserNotRunning)) SetAsideLocked(access.Browser);
                }
                RaiseChanged();
                if (access.Status == AccessStatus.Granted) _ = RefreshInBackground(access.Browser);
                _ = RefreshConnectionsInBackground();
                break;
        }
    }

    private async Task RefreshConnectionsInBackground()
    {
        try
        {
            await RefreshConnectionsAsync(CancellationToken.None).ConfigureAwait(false);
        }
        catch (Exception e) when (e is DriverException or IOException or OperationCanceledException)
        {
            BackgroundError?.Invoke(e);
        }
    }

    /// <summary>
    /// Stop showing a browser's tabs without treating them as closed. When the browser is seen again
    /// they are matched up again; one that is gone by then was closed in the meantime.
    /// </summary>
    private void SetAsideLocked(BrowserId browser)
    {
        var any = false;
        foreach (var tab in _tabs.Values.Where(t => t.Browser == browser).ToList())
        {
            _tabs.Remove(tab.Ref);
            UnlinkLocked(tab);
            _dormant.Add(ToDormant(tab, fromLastRun: true));
            any = true;
        }
        _minis.RemoveAll(m => m.Browser == browser);
        foreach (var window in _frames.Keys.Where(w => w.Browser == browser).ToList()) _frames.Remove(window);
        _running.Remove(browser);
        _awaitingFirstSnapshot.Add(browser);
        if (any) SaveDeviceStateLocked();
    }

    // ---- Live tabs ----

    /// <summary>Every tab Lifeboat knows to be open, in no particular order.</summary>
    public IReadOnlyList<LiveTab> Tabs
    {
        get { lock (_gate) return _tabs.Values.ToArray(); }
    }

    public LiveTab? Tab(TabRef tab)
    {
        lock (_gate) return _tabs.GetValueOrDefault(tab);
    }

    /// <summary>The tab of a favorite or pinned item, or null when the item is closed.</summary>
    public LiveTab? TabOfItem(string itemId)
    {
        lock (_gate) return _itemTabs.TryGetValue(itemId, out var tab) ? _tabs.GetValueOrDefault(tab) : null;
    }

    /// <summary>The open tabs of a Space, in browser order: by window, then by position.</summary>
    public IReadOnlyList<LiveTab> TabsOfSpace(string spaceId)
    {
        lock (_gate)
            return _tabs.Values.Where(t => t.SpaceId == spaceId && !t.IsMiniWindow)
                .OrderBy(t => t.Browser.Value, StringComparer.Ordinal).ThenBy(t => t.Ref.WindowId, NaturalComparer.Instance).ThenBy(t => t.Index)
                .ToArray();
    }

    /// <summary>Tabs that were open when their browser quit and wait for the user to enter their Space again.</summary>
    public IReadOnlyList<DormantTab> DormantTabs
    {
        get { lock (_gate) return _dormant.ToArray(); }
    }

    /// <summary>
    /// The tab the user is looking at: the active tab of the frontmost window of the frontmost
    /// browser. The shell says which browser is frontmost through <see cref="NoteFrontmostBrowser"/>;
    /// without that, it is the tab viewed most recently.
    /// </summary>
    public LiveTab? CurrentTab
    {
        get
        {
            lock (_gate)
            {
                if (_frontmostBrowser is { } front)
                {
                    var active = _tabs.Values.Where(t => t.Browser == front && t.IsActive && t.InFrontmostWindow).ToList();
                    if (active.Count > 0) return active.OrderByDescending(t => t.LastViewed).First();
                }
                foreach (var tab in _viewOrder)
                    if (_tabs.TryGetValue(tab, out var live)) return live;
                return _tabs.Values.Where(t => t.IsActive).OrderByDescending(t => t.LastViewed).FirstOrDefault();
            }
        }
    }

    /// <summary>The tab used before the current one, for the "switch to previous tab" quick key.</summary>
    public LiveTab? PreviousTab
    {
        get
        {
            var current = CurrentTab;
            lock (_gate)
            {
                foreach (var tab in _viewOrder)
                    if (_tabs.TryGetValue(tab, out var live) && live.Ref != current?.Ref) return live;
                return null;
            }
        }
    }

    /// <summary>Tell the session which browser is the foreground app, or null when it is none of them.</summary>
    public void NoteFrontmostBrowser(BrowserId? browser)
    {
        lock (_gate)
        {
            if (_frontmostBrowser == browser) return;
            _frontmostBrowser = browser;
            if (browser is not { } front) return;
            // Coming back to a browser is viewing its showing tab: it is the current tab again, and its idle period restarts.
            var showing = _tabs.Values.Where(t => t.Browser == front && t.IsActive && t.InFrontmostWindow)
                .OrderByDescending(t => t.LastViewed).FirstOrDefault();
            if (showing is null) return;
            _tabs[showing.Ref] = showing with { LastViewed = Now };
            TouchViewOrderLocked(showing.Ref);
        }
    }

    /// <summary>
    /// The connected browser whose executable name (or bundle identifier) this is, compared without
    /// case. A full path to the executable is accepted too: only its last part is compared.
    /// </summary>
    public BrowserId? ConnectedBrowserByApplication(string? applicationId)
    {
        if (string.IsNullOrEmpty(applicationId)) return null;
        var separator = applicationId.LastIndexOfAny(['\\', '/']);
        if (separator >= 0) applicationId = applicationId[(separator + 1)..];
        if (applicationId.Length == 0) return null;
        lock (_gate)
        {
            foreach (var id in _driverOrder)
                if (IsChosenLocked(id) && string.Equals(_drivers[id].Descriptor.ApplicationId, applicationId, StringComparison.OrdinalIgnoreCase))
                    return id;
            return null;
        }
    }

    /// <summary>Take in one browser's state. Called for every driver event; public so that a driver-less caller (a test, a replay) can feed one.</summary>
    public void ApplySnapshot(BrowserSnapshot snapshot)
    {
        var entries = new List<ArchiveEntry>();
        var seenTitles = new List<(string ItemId, string Title)>();
        bool changed = false, structural = false, framesChanged = false;
        lock (_gate)
        {
            var browser = snapshot.Browser;
            if (_disposed || !IsChosenLocked(browser)) return;
            var now = Now;
            var document = Document;
            var wasRunning = _running.GetValueOrDefault(browser);
            var first = _awaitingFirstSnapshot.Remove(browser);

            if (!snapshot.IsRunning)
            {
                // The browser quit. Its tabs are not closed tabs: they wait for the user to come back.
                foreach (var tab in _tabs.Values.Where(t => t.Browser == browser).ToList())
                {
                    _tabs.Remove(tab.Ref);
                    UnlinkLocked(tab);
                    if (tab.IsMiniWindow) entries.Add(EntryFor(tab, ArchiveReason.MiniWindow, now, document));
                    else _dormant.Add(ToDormant(tab, fromLastRun: false));
                    changed = structural = true;
                }
                _minis.RemoveAll(m => m.Browser == browser);
                foreach (var d in _dormant.Where(d => d.Browser == browser.Value)) d.FromLastRun = false;
                foreach (var window in _windows.Keys.Where(w => w.Browser == browser).ToList()) _windows.Remove(window);
                foreach (var window in _frames.Keys.Where(w => w.Browser == browser).ToList())
                {
                    _frames.Remove(window);
                    framesChanged = true;
                }
                _pending.RemoveAll(p => p.Browser == browser && p.Expires <= now);
                if (wasRunning) changed = true;
                _running[browser] = false;
            }
            else
            {
                if (!wasRunning)
                {
                    if (!_launchedAt.TryGetValue(browser, out var launched) || now - launched > RestoreWindow) _launchedAt[browser] = now;
                    changed = true;
                }
                _running[browser] = true;
                _pending.RemoveAll(p => p.Expires <= now);
                var restoring = first || now - _launchedAt.GetValueOrDefault(browser, DateTimeOffset.MinValue) <= RestoreWindow;

                var present = new HashSet<TabRef>(snapshot.Windows.SelectMany(w => w.Tabs).Select(t => t.Ref));
                var gone = _tabs.Values.Where(t => t.Browser == browser && !present.Contains(t.Ref)).ToList();

                foreach (var window in snapshot.Windows)
                {
                    foreach (var tab in window.Tabs)
                    {
                        if (_tabs.TryGetValue(tab.Ref, out var live))
                        {
                            changed |= UpdateLocked(live, tab, window, now, document);
                            continue;
                        }
                        // The same tab in another window is a tab that was dragged there, not a close and an open.
                        var moved = gone.FirstOrDefault(g => g.Ref.Id == tab.Ref.Id && g.Seen);
                        if (moved is not null)
                        {
                            gone.Remove(moved);
                            _tabs.Remove(moved.Ref);
                            var carried = moved with { Ref = tab.Ref };
                            _tabs[tab.Ref] = carried;
                            if (carried.ItemId is not null) _itemTabs[carried.ItemId] = tab.Ref;
                            ReplaceInViewOrderLocked(moved.Ref, tab.Ref);
                            ReplaceMiniTabLocked(moved.Ref, tab.Ref);
                            if (!carried.IsMiniWindow && WindowSpaceLocked(window.Ref, document) is { } spaceOfWindow && tab.Hints?.SpaceId is null)
                                _tabs[tab.Ref] = carried = carried with { SpaceId = spaceOfWindow };
                            UpdateLocked(carried, tab, window, now, document);
                            changed = structural = true;
                            continue;
                        }
                        if (AdoptLocked(tab, window, now, document, first, restoring))
                            changed = structural = true;
                    }
                }

                foreach (var tab in gone)
                {
                    if (!tab.Seen && now - tab.FirstSeen < UnseenGrace) continue;
                    _tabs.Remove(tab.Ref);
                    changed = structural = true;
                    var movedAway = tab.ItemId is not null && document.Item(tab.ItemId) is { } item && !Address.Same(item.Url, tab.Url);
                    var wasLinked = tab.ItemId is not null;
                    // The item keeps the title its page last had.
                    if (tab.ItemId is not null && !movedAway && tab.Seen && tab.Title.Length > 0 &&
                        document.Item(tab.ItemId) is { } linked && linked.Title != tab.Title)
                        seenTitles.Add((tab.ItemId, tab.Title));
                    UnlinkLocked(tab);
                    if (tab.IsMiniWindow) _minis.RemoveAll(m => m.Tab == tab.Ref);
                    if (_closingByUs.Remove(tab.Ref)) continue;
                    // Closed by hand. A pinned item's tab at its own address needs no entry: the item is still there.
                    if (!wasLinked || movedAway) entries.Add(EntryFor(tab, ArchiveReason.Manual, now, document));
                }

                if (first)
                {
                    // Tabs that were open when Lifeboat last stopped and are gone now were closed while it was away.
                    foreach (var d in _dormant.Where(d => d.Browser == browser.Value && d.FromLastRun).ToList())
                    {
                        _dormant.Remove(d);
                        structural = true;
                        if (d.ItemId is not null && document.Item(d.ItemId) is { } item && Address.Same(item.Url, d.Url)) continue;
                        entries.Add(new ArchiveEntry
                        {
                            Id = LifeboatJson.NewId(), Title = d.Title, Url = d.Url, SpaceId = d.SpaceId,
                            SpaceName = document.Space(d.SpaceId)?.Name, Browser = d.Browser, ClosedAt = LifeboatJson.Stamp(now),
                            Reason = ArchiveReason.Manual,
                        });
                    }
                }

                var windowsNow = snapshot.Windows.Select(w => w.Ref).ToHashSet();
                foreach (var window in snapshot.Windows)
                {
                    var state = new WindowState(window.Frame, window.IsFrontmost, window.IsMinimized, window.Kind);
                    if (_frames.TryGetValue(window.Ref, out var known) && known == state) continue;
                    _frames[window.Ref] = state;
                    framesChanged = true;
                }
                foreach (var window in _frames.Keys.Where(w => w.Browser == browser && !windowsNow.Contains(w)).ToList())
                {
                    _frames.Remove(window);
                    framesChanged = true;
                }
                foreach (var window in _windows.Keys.Where(w => w.Browser == browser && !windowsNow.Contains(w)).ToList())
                {
                    // A window Lifeboat has just opened may not be in this snapshot yet.
                    if (_tabs.Values.Any(t => t.Window == window)) continue;
                    _windows.Remove(window);
                    structural = true;
                }
            }

            changed |= NormalizeLocked(document);
            TrackHandoffLocked(now, document);
            if (structural) SaveDeviceStateLocked();
        }

        if (entries.Count > 0) Archive.AddRange(entries);
        if (seenTitles.Count > 0)
            Store.Update(editor =>
            {
                foreach (var (itemId, title) in seenTitles) ItemEditing.SetSeenTitle(editor, itemId, title);
            });
        if (changed) RaiseChanged();
        if (framesChanged) WindowsChanged?.Invoke();
    }

    private bool UpdateLocked(LiveTab live, TabSnapshot tab, WindowSnapshot window, DateTimeOffset now, LifeboatDocument document)
    {
        var lastViewed = live.LastViewed;
        var becameFront = tab.IsActive && window.IsFrontmost && !(live.IsActive && live.InFrontmostWindow);
        if (tab.IsActive != live.IsActive || becameFront) lastViewed = now;
        if (tab.Hints?.LastViewed is { } hinted && hinted > lastViewed && hinted <= now) lastViewed = hinted;

        var spaceId = live.SpaceId;
        var itemId = live.ItemId;
        if (!live.IsMiniWindow && tab.Hints is { } hints)
        {
            if (hints.SpaceId is { } hintedSpace && hintedSpace != spaceId && document.Space(hintedSpace) is not null) spaceId = hintedSpace;
            if (hints.ItemId is { } hintedItem && hintedItem != itemId && document.Item(hintedItem) is { Kind: not ItemKind.Folder } &&
                !_itemTabs.ContainsKey(hintedItem))
            {
                if (itemId is not null) _itemTabs.Remove(itemId);
                itemId = hintedItem;
                _itemTabs[hintedItem] = live.Ref;
            }
        }

        var next = live with
        {
            Title = tab.Title, Url = tab.Url, Index = tab.Index, IsActive = tab.IsActive, IsLoading = tab.IsLoading,
            InFrontmostWindow = window.IsFrontmost, LastViewed = lastViewed, Hints = tab.Hints, SpaceId = spaceId, ItemId = itemId, Seen = true,
        };
        var visible = next.Title != live.Title || next.Url != live.Url || next.Index != live.Index || next.IsActive != live.IsActive ||
                      next.IsLoading != live.IsLoading || next.InFrontmostWindow != live.InFrontmostWindow || next.SpaceId != live.SpaceId ||
                      next.ItemId != live.ItemId || !Equals(next.Hints, live.Hints);
        _tabs[live.Ref] = next;
        if (becameFront) TouchViewOrderLocked(live.Ref);

        if (live.IsMiniWindow)
        {
            var index = _minis.FindIndex(m => m.Tab == live.Ref);
            if (index >= 0)
            {
                var mini = _minis[index];
                var used = becameFront || next.Url != live.Url;
                _minis[index] = mini with { CurrentUrl = next.Url, Title = next.Title, LastUsed = used ? now : mini.LastUsed };
            }
        }
        return visible;
    }

    /// <summary>Take in a tab seen for the first time. False when it is none of Lifeboat's business (another app's window).</summary>
    private bool AdoptLocked(TabSnapshot tab, WindowSnapshot window, DateTimeOffset now, LifeboatDocument document, bool first, bool restoring)
    {
        var browser = tab.Ref.Browser;
        var normalized = Address.Normalize(tab.Url);
        string? spaceId = null, itemId = null, miniId = null;
        var lastViewed = now;
        var isMini = false;

        var pending = _pending.FirstOrDefault(p => p.Browser == browser && p.NormalizedUrl == normalized)
                      ?? (window.Kind == WindowKind.App ? _pending.FirstOrDefault(p => p.Browser == browser && p.MiniId is not null) : null);
        DormantTab? dormant = null;
        if (pending is not null)
        {
            _pending.Remove(pending);
            spaceId = pending.SpaceId;
            itemId = pending.ItemId;
            miniId = pending.MiniId;
            isMini = miniId is not null;
            if (pending.AssignWindow && spaceId is not null) AssignWindowLocked(window.Ref, spaceId, pending.Profile, openedByLifeboat: true);
        }
        else if (tab.Hints?.SpaceId is { } hintedSpace && document.Space(hintedSpace) is not null)
        {
            spaceId = hintedSpace;
            itemId = tab.Hints.ItemId;
        }
        else if (restoring && (dormant = FindDormantLocked(tab, first)) is not null)
        {
            _dormant.Remove(dormant);
            spaceId = dormant.SpaceId;
            itemId = dormant.ItemId;
            isMini = dormant.IsMiniWindow;
            // The idle clock is wall-clock time: it kept running while Lifeboat or the browser was quit (X7).
            if (dormant.LastViewed != default && dormant.LastViewed <= now) lastViewed = dormant.LastViewed;
            if (isMini) miniId = LifeboatJson.NewId();
        }
        else if (window.Kind == WindowKind.App)
        {
            return false;
        }
        else
        {
            spaceId = WindowSpaceLocked(window.Ref, document) ?? ChooseSpaceForWindowLocked(window.Ref, document);
            itemId = tab.Hints?.ItemId;
        }

        if (itemId is not null && (document.Item(itemId) is not { Kind: not ItemKind.Folder } || _itemTabs.ContainsKey(itemId))) itemId = null;
        if (!isMini && spaceId is not null && document.Space(spaceId) is null) spaceId = null;
        if (tab.Hints?.LastViewed is { } hinted && hinted <= now && pending is null && dormant is null) lastViewed = hinted;

        var live = new LiveTab
        {
            Ref = tab.Ref, Title = tab.Title, Url = tab.Url, Index = tab.Index, IsActive = tab.IsActive, IsLoading = tab.IsLoading,
            InFrontmostWindow = window.IsFrontmost, SpaceId = isMini ? null : spaceId, ItemId = isMini ? null : itemId,
            LastViewed = lastViewed, FirstSeen = now, IsMiniWindow = isMini, Hints = tab.Hints,
        };
        _tabs[tab.Ref] = live;
        if (live.ItemId is not null) _itemTabs[live.ItemId] = tab.Ref;
        if (tab.IsActive && window.IsFrontmost) TouchViewOrderLocked(tab.Ref);
        else if (!_viewOrder.Contains(tab.Ref)) _viewOrder.Add(tab.Ref);

        if (isMini)
        {
            var index = _minis.FindIndex(m => m.Id == miniId);
            if (index >= 0) _minis[index] = _minis[index] with { Tab = tab.Ref, CurrentUrl = tab.Url, Title = tab.Title };
            else
                _minis.Add(new MiniWindow
                {
                    Id = miniId ?? LifeboatJson.NewId(), Browser = browser, Url = tab.Url, Tab = tab.Ref, OpenedAt = lastViewed,
                    LastUsed = lastViewed, CurrentUrl = tab.Url, Title = tab.Title,
                });
        }
        return true;
    }

    private DormantTab? FindDormantLocked(TabSnapshot tab, bool first)
    {
        var browser = tab.Ref.Browser.Value;
        if (first)
        {
            var exact = _dormant.FirstOrDefault(d => d.Browser == browser && d.FromLastRun && d.WindowId == tab.Ref.WindowId &&
                                                     d.TabId == tab.Ref.Id && Address.Same(d.Url, tab.Url));
            if (exact is not null) return exact;
            var fromLastRun = _dormant.FirstOrDefault(d => d.Browser == browser && d.FromLastRun && Address.Same(d.Url, tab.Url));
            if (fromLastRun is not null) return fromLastRun;
        }
        return _dormant.FirstOrDefault(d => d.Browser == browser && !d.FromLastRun && !d.IsMiniWindow && Address.Same(d.Url, tab.Url));
    }

    /// <summary>Make sure every tab has a Space that exists, every link an item that exists, and the active Space is real.</summary>
    private bool NormalizeLocked(LifeboatDocument document)
    {
        var changed = false;
        foreach (var (itemId, tabRef) in _itemTabs.ToList())
        {
            if (document.Item(itemId) is { Kind: not ItemKind.Folder } && _tabs.ContainsKey(tabRef)) continue;
            _itemTabs.Remove(itemId);
            if (_tabs.TryGetValue(tabRef, out var tab) && tab.ItemId == itemId) _tabs[tabRef] = tab with { ItemId = null };
            changed = true;
        }
        foreach (var assignment in _windows.Where(w => w.Value.SpaceId is not null && document.Space(w.Value.SpaceId) is null).ToList())
            _windows.Remove(assignment.Key);

        if (_activeSpaceId is null || document.Space(_activeSpaceId) is null)
        {
            var firstSpace = document.SpacesInOrder().FirstOrDefault()?.Id;
            if (firstSpace != _activeSpaceId)
            {
                _activeSpaceId = firstSpace;
                changed = true;
            }
        }
        if (document.Spaces.Count == 0) return changed;

        foreach (var tab in _tabs.Values.Where(t => !t.IsMiniWindow && (t.SpaceId is null || document.Space(t.SpaceId) is null)).ToList())
        {
            var spaceId = WindowSpaceLocked(tab.Window, document) ?? ChooseSpaceForWindowLocked(tab.Window, document);
            if (spaceId == tab.SpaceId) continue;
            _tabs[tab.Ref] = tab with { SpaceId = spaceId };
            changed = true;
        }
        _dormant.RemoveAll(d => d.SpaceId is not null && document.Space(d.SpaceId) is null && !d.IsMiniWindow && DropDormant(d));
        return changed;

        // A dormant tab whose Space is gone joins the first Space rather than vanishing.
        bool DropDormant(DormantTab d)
        {
            d.SpaceId = document.SpacesInOrder().First().Id;
            return false;
        }
    }

    private string? WindowSpaceLocked(WindowRef window, LifeboatDocument document) =>
        _windows.TryGetValue(window, out var assignment) && assignment.SpaceId is { } id && document.Space(id) is not null ? id : null;

    /// <summary>
    /// A window nobody has claimed: it joins the active Space when that Space lives in this browser;
    /// otherwise the first Space of this browser that has no window yet; otherwise the active Space,
    /// so that no tab is ever hidden.
    /// </summary>
    private string? ChooseSpaceForWindowLocked(WindowRef window, LifeboatDocument document)
    {
        if (document.Spaces.Count == 0) return null;
        var active = document.Space(_activeSpaceId);
        string? chosen = null;
        if (active is not null && active.HomeBrowser == window.Browser.Value) chosen = active.Id;
        chosen ??= document.SpacesInOrder()
            .FirstOrDefault(s => s.HomeBrowser == window.Browser.Value && !_windows.Values.Any(w => w.SpaceId == s.Id && w.Browser == window.Browser.Value))?.Id;
        chosen ??= document.SpacesInOrder().FirstOrDefault(s => s.HomeBrowser == window.Browser.Value)?.Id;
        chosen ??= active?.Id ?? document.SpacesInOrder().First().Id;
        AssignWindowLocked(window, chosen, profile: null, openedByLifeboat: false);
        return chosen;
    }

    private void AssignWindowLocked(WindowRef window, string spaceId, string? profile, bool openedByLifeboat)
    {
        _windows[window] = new WindowAssignment
        {
            Browser = window.Browser.Value, WindowId = window.Id, SpaceId = spaceId, Profile = profile, OpenedByLifeboat = openedByLifeboat,
        };
    }

    private void UnlinkLocked(LiveTab tab)
    {
        _viewOrder.Remove(tab.Ref);
        if (tab.ItemId is null) return;
        if (_itemTabs.TryGetValue(tab.ItemId, out var linked) && linked == tab.Ref) _itemTabs.Remove(tab.ItemId);
    }

    private void TouchViewOrderLocked(TabRef tab)
    {
        _viewOrder.Remove(tab);
        _viewOrder.Insert(0, tab);
    }

    private void ReplaceInViewOrderLocked(TabRef old, TabRef replacement)
    {
        var index = _viewOrder.IndexOf(old);
        if (index >= 0) _viewOrder[index] = replacement;
    }

    private void ReplaceMiniTabLocked(TabRef old, TabRef replacement)
    {
        var index = _minis.FindIndex(m => m.Tab == old);
        if (index >= 0) _minis[index] = _minis[index] with { Tab = replacement };
    }

    private static DormantTab ToDormant(LiveTab tab, bool fromLastRun) => new()
    {
        Browser = tab.Browser.Value, WindowId = tab.Ref.WindowId, TabId = tab.Ref.Id, Title = tab.Title, Url = tab.Url,
        SpaceId = tab.SpaceId, ItemId = tab.ItemId, LastViewed = tab.LastViewed, IsMiniWindow = tab.IsMiniWindow, FromLastRun = fromLastRun,
    };

    private static ArchiveEntry EntryFor(LiveTab tab, ArchiveReason reason, DateTimeOffset now, LifeboatDocument document) => new()
    {
        Id = LifeboatJson.NewId(),
        Title = tab.Title.Length > 0 ? tab.Title : tab.Url,
        Url = tab.Url,
        SpaceId = tab.SpaceId,
        SpaceName = document.Space(tab.SpaceId)?.Name,
        Browser = tab.Browser.Value,
        ClosedAt = LifeboatJson.Stamp(now),
        Reason = reason,
    };

    // ---- Document changes made elsewhere (an import, a paired sync, an edit) ----

    private void OnDocumentChanged(LifeboatDocument document)
    {
        var structural = false;
        lock (_gate)
        {
            if (_disposed) return;
            structural = NormalizeLocked(document);
            if (structural) SaveDeviceStateLocked();
        }
        RaiseChanged();
    }

    private void RaiseChanged()
    {
        if (!_disposed) Changed?.Invoke();
    }

    // ---- Device state ----

    private void LoadDeviceState()
    {
        DeviceState state;
        try
        {
            state = File.Exists(_devicePath) ? LifeboatJson.Deserialize<DeviceState>(File.ReadAllText(_devicePath)) : new DeviceState();
        }
        catch (Exception e) when (e is System.Text.Json.JsonException or IOException or UnauthorizedAccessException)
        {
            // Device state is a convenience. If it cannot be read, tabs are simply assigned afresh.
            state = new DeviceState();
        }
        _setupCompleted = state.SetupCompleted;
        _startAtLoginOffered = state.StartAtLoginOffered;
        _activeSpaceId = state.ActiveSpaceId;
        _guide = state.Guide ?? new GuideState();
        foreach (var tab in state.Tabs)
        {
            tab.FromLastRun = true;
            _dormant.Add(tab);
        }
        foreach (var tab in state.Dormant)
        {
            tab.FromLastRun = false;
            _dormant.Add(tab);
        }
        foreach (var window in state.Windows)
            _windows[new WindowRef(window.Browser, window.WindowId)] = window;
    }

    private void SaveDeviceStateLocked()
    {
        var state = new DeviceState
        {
            SetupCompleted = _setupCompleted,
            StartAtLoginOffered = _startAtLoginOffered,
            ActiveSpaceId = _activeSpaceId,
            Tabs = _tabs.Values.Select(t => ToDormant(t, fromLastRun: true)).Concat(_dormant.Where(d => d.FromLastRun)).ToList(),
            Dormant = _dormant.Where(d => !d.FromLastRun).ToList(),
            Windows = _windows.Values.ToList(),
            Guide = _guide.Dismissed || _guide.Done.Count > 0 ? _guide : null,
        };
        try
        {
            AtomicFile.WriteText(_devicePath, LifeboatJson.Serialize(state));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            BackgroundError?.Invoke(e);
        }
    }

    /// <summary>Write what the device remembers now. Called by the shell before it exits.</summary>
    public void Flush()
    {
        lock (_gate) SaveDeviceStateLocked();
    }

    public void Dispose()
    {
        lock (_gate)
        {
            if (_disposed) return;
            SaveDeviceStateLocked();
            _disposed = true;
            foreach (var subscription in _subscriptions.Values) subscription.Dispose();
            _subscriptions.Clear();
        }
        Store.Changed -= OnDocumentChanged;
        Undo.Changed -= RaiseChanged;
    }
}

/// <summary>What is known of a browser window besides its tabs.</summary>
public sealed record WindowState(WindowFrame? Frame, bool IsFrontmost, bool IsMinimized, WindowKind Kind);

/// <summary>Compares "w2" before "w10": text with numbers in it, the way a person orders it.</summary>
public sealed class NaturalComparer : IComparer<string>
{
    public static NaturalComparer Instance { get; } = new();

    public int Compare(string? x, string? y)
    {
        if (ReferenceEquals(x, y)) return 0;
        if (x is null) return -1;
        if (y is null) return 1;
        int i = 0, j = 0;
        while (i < x.Length && j < y.Length)
        {
            if (char.IsDigit(x[i]) && char.IsDigit(y[j]))
            {
                var si = i;
                var sj = j;
                while (i < x.Length && char.IsDigit(x[i])) i++;
                while (j < y.Length && char.IsDigit(y[j])) j++;
                var a = x.AsSpan(si, i - si).TrimStart('0');
                var b = y.AsSpan(sj, j - sj).TrimStart('0');
                if (a.Length != b.Length) return a.Length.CompareTo(b.Length);
                var compared = a.SequenceCompareTo(b);
                if (compared != 0) return compared;
                continue;
            }
            if (x[i] != y[j]) return x[i].CompareTo(y[j]);
            i++;
            j++;
        }
        return (x.Length - i).CompareTo(y.Length - j);
    }
}
