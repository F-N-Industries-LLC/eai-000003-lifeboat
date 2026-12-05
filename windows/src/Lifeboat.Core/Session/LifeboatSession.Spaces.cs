using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Session;

/// <summary>A browser as setup lists it (F1 requirement 1).</summary>
/// <param name="Descriptor">The browser.</param>
/// <param name="IsInstalled">False shows it as not installed, with <paramref name="Fix"/> to download it.</param>
/// <param name="IsRunning">Whether it is running now. Setup starts a chosen browser that is not.</param>
/// <param name="Profiles">Its profiles by the names the browser shows, for information (F1 requirement 3).</param>
/// <param name="AccessReason">The one sentence to show before access is asked for.</param>
/// <param name="Message">Set when it cannot be chosen, saying why.</param>
/// <param name="Fix">The one action that fixes <paramref name="Message"/>.</param>
public sealed record SetupCandidate(
    BrowserDescriptor Descriptor, bool IsInstalled, bool IsRunning, IReadOnlyList<BrowserProfile> Profiles,
    string AccessReason, string? Message, FixAction? Fix);

/// <summary>What a Space's settings offer for its home browser (F3 requirement 3).</summary>
/// <param name="BrowserId">The Space's home browser.</param>
/// <param name="DisplayName">Its name.</param>
/// <param name="IsAvailable">False when the browser is not on this device.</param>
/// <param name="OffersProfileChoice">True only for a browser whose profiles can be targeted.</param>
/// <param name="Profiles">The profiles to choose from. Empty when no choice is offered.</param>
/// <param name="ProfileNote">Shown instead of the choice, for example "Safari profiles cannot be targeted."</param>
/// <param name="Problem">Set when the browser is not on this device: "Safari is not installed on this PC."</param>
/// <param name="Fix">The control that goes with <paramref name="Problem"/>: pick another browser.</param>
/// <param name="Alternatives">The browsers that can be picked instead.</param>
public sealed record SpaceBrowserInfo(
    string BrowserId, string DisplayName, bool IsAvailable, bool OffersProfileChoice, IReadOnlyList<BrowserProfile> Profiles,
    string? ProfileNote, string? Problem, FixAction? Fix, IReadOnlyList<BrowserDescriptor> Alternatives);

public sealed partial class LifeboatSession
{
    private IReadOnlyList<BrowserConnection> _connections = [];

    // ---- Connections and setup (F1) ----

    private bool IsChosenLocked(BrowserId browser) =>
        _drivers.ContainsKey(browser) && Document.Settings.ConnectedBrowsers.Contains(browser.Value);

    /// <summary>The connected browsers that this device has, in connection order. The first is "the first connected browser".</summary>
    public IReadOnlyList<BrowserId> ConnectedBrowsers
    {
        get
        {
            lock (_gate)
                return Document.Settings.ConnectedBrowsers.Select(id => new BrowserId(id)).Where(_drivers.ContainsKey).ToArray();
        }
    }

    public bool IsSetupCompleted
    {
        get { lock (_gate) return _setupCompleted; }
    }

    /// <summary>True until starting at login has been offered once (F1 requirement 4).</summary>
    public bool ShouldOfferStartAtLogin
    {
        get { lock (_gate) return !_startAtLoginOffered; }
    }

    public void MarkStartAtLoginOffered()
    {
        lock (_gate)
        {
            _startAtLoginOffered = true;
            SaveDeviceStateLocked();
        }
    }

    /// <summary>The browsers setup lists: every one this device has a driver for, installed or not.</summary>
    public async Task<IReadOnlyList<SetupCandidate>> GetSetupCandidatesAsync(CancellationToken cancellationToken = default)
    {
        var candidates = new List<SetupCandidate>();
        foreach (var driver in Drivers)
        {
            var installed = await driver.IsInstalledAsync(cancellationToken).ConfigureAwait(false);
            var running = installed && await driver.IsRunningAsync(cancellationToken).ConfigureAwait(false);
            var profiles = installed ? await driver.GetProfilesAsync(cancellationToken).ConfigureAwait(false) : [];
            var (message, fix) = installed ? (null, null) : Guide.Explain(driver.Descriptor, ConnectionStatus.NotInstalled);
            candidates.Add(new SetupCandidate(driver.Descriptor, installed, running, profiles, Guide.AccessReason(driver.Descriptor), message, fix));
        }
        return candidates;
    }

    /// <summary>
    /// Finish setup with the browsers the user chose. A chosen browser that is not running is started,
    /// so that access can be asked for right then; this is the only time Lifeboat starts a browser by
    /// itself. Setup finishes with any number of browsers, including none.
    /// </summary>
    public async Task<IReadOnlyList<BrowserConnection>> CompleteSetupAsync(IEnumerable<BrowserId> chosen, CancellationToken cancellationToken = default)
    {
        foreach (var browser in chosen.Distinct().ToList())
            await ConnectAsync(browser, startIfNotRunning: true, cancellationToken).ConfigureAwait(false);
        lock (_gate)
        {
            _setupCompleted = true;
            _started = true;
            SaveDeviceStateLocked();
        }
        return await RefreshConnectionsAsync(cancellationToken).ConfigureAwait(false);
    }

    /// <summary>
    /// Connect a browser: remember the choice, ask for access, and read its tabs. Outside setup a
    /// browser that is not running is not started; access is asked for when the user opens it.
    /// </summary>
    public async Task<BrowserConnection?> ConnectAsync(BrowserId browser, bool startIfNotRunning = false, CancellationToken cancellationToken = default)
    {
        var driver = Driver(browser);
        if (driver is null) return null;
        if (await driver.IsInstalledAsync(cancellationToken).ConfigureAwait(false))
        {
            if (!Document.Settings.ConnectedBrowsers.Contains(browser.Value))
                Store.Update(editor => editor.Document.Settings.ConnectedBrowsers = [.. editor.Document.Settings.ConnectedBrowsers, browser.Value]);
            lock (_gate)
            {
                if (!_subscriptions.ContainsKey(browser)) _subscriptions[browser] = driver.Subscribe(OnDriverEvent);
                // Tabs set aside when the browser was disconnected come back as they were with its first snapshot.
                if (!_tabs.Keys.Any(t => t.Browser == browser)) _awaitingFirstSnapshot.Add(browser);
            }
            if (startIfNotRunning && !await driver.IsRunningAsync(cancellationToken).ConfigureAwait(false))
            {
                try
                {
                    await driver.LaunchAsync(cancellationToken).ConfigureAwait(false);
                }
                catch (DriverException)
                {
                    // It could not be started. The connection then says so; setup still completes.
                }
            }
            var status = await driver.RequestAccessAsync(cancellationToken).ConfigureAwait(false);
            lock (_gate) _access[browser] = status;
            await RefreshAsync(browser, cancellationToken).ConfigureAwait(false);
        }
        var connections = await RefreshConnectionsAsync(cancellationToken).ConfigureAwait(false);
        RaiseChanged();
        return connections.FirstOrDefault(c => c.Browser == browser);
    }

    /// <summary>
    /// Disconnect a browser. Lifeboat keeps everything it has saved for it and only stops contacting
    /// it: its tabs leave the sidebar, and connecting again brings everything back (F1 requirement 8).
    /// </summary>
    public async Task DisconnectAsync(BrowserId browser, CancellationToken cancellationToken = default)
    {
        if (Document.Settings.ConnectedBrowsers.Contains(browser.Value))
            Store.Update(editor => editor.Document.Settings.ConnectedBrowsers =
                editor.Document.Settings.ConnectedBrowsers.Where(id => id != browser.Value).ToList());
        lock (_gate)
        {
            if (_subscriptions.Remove(browser, out var subscription)) subscription.Dispose();
            SetAsideLocked(browser);
            _awaitingFirstSnapshot.Remove(browser);
            SaveDeviceStateLocked();
        }
        await RefreshConnectionsAsync(cancellationToken).ConfigureAwait(false);
        RaiseChanged();
    }

    /// <summary>How each browser stands, as last worked out. Refreshed at start, on every connection change and by <see cref="RefreshConnectionsAsync"/>.</summary>
    public IReadOnlyList<BrowserConnection> Connections
    {
        get { lock (_gate) return _connections; }
    }

    /// <summary>Work out how each browser stands now: one message and one fixing action at most for each.</summary>
    public async Task<IReadOnlyList<BrowserConnection>> RefreshConnectionsAsync(CancellationToken cancellationToken = default)
    {
        var result = new List<BrowserConnection>();
        foreach (var driver in Drivers)
        {
            var id = driver.Descriptor.Id;
            bool chosen;
            lock (_gate) chosen = IsChosenLocked(id);
            var installed = await driver.IsInstalledAsync(cancellationToken).ConfigureAwait(false);
            ConnectionStatus status;
            if (!installed) status = ConnectionStatus.NotInstalled;
            else if (!chosen) status = ConnectionStatus.NotConnected;
            else
            {
                var access = await driver.GetAccessStatusAsync(cancellationToken).ConfigureAwait(false);
                lock (_gate) _access[id] = access;
                status = access switch
                {
                    AccessStatus.Granted => await driver.IsRunningAsync(cancellationToken).ConfigureAwait(false)
                        ? ConnectionStatus.Connected
                        : ConnectionStatus.NotRunning,
                    AccessStatus.BrowserNotRunning => ConnectionStatus.NotRunning,
                    AccessStatus.Denied => ConnectionStatus.AccessRefused,
                    AccessStatus.NotInstalled => ConnectionStatus.NotInstalled,
                    _ => ConnectionStatus.AccessNeeded,
                };
            }
            var profiles = installed ? await driver.GetProfilesAsync(cancellationToken).ConfigureAwait(false) : [];
            if (status == ConnectionStatus.Connected) result.Add(new BrowserConnection(driver.Descriptor, chosen, status, null, null, profiles));
            else
            {
                var (message, fix) = Guide.Explain(driver.Descriptor, status);
                result.Add(new BrowserConnection(driver.Descriptor, chosen, status, message, fix, profiles));
            }
        }
        bool changed;
        lock (_gate)
        {
            changed = !_connections.SequenceEqual(result, ConnectionComparer.Instance);
            _connections = result;
        }
        if (changed) RaiseChanged();
        return result;
    }

    private sealed class ConnectionComparer : IEqualityComparer<BrowserConnection>
    {
        public static ConnectionComparer Instance { get; } = new();

        public bool Equals(BrowserConnection? x, BrowserConnection? y) =>
            x is not null && y is not null && x.Browser == y.Browser && x.IsChosen == y.IsChosen && x.Status == y.Status &&
            x.Message == y.Message && x.Profiles.SequenceEqual(y.Profiles);

        public int GetHashCode(BrowserConnection obj) => HashCode.Combine(obj.Browser, obj.Status);
    }

    /// <summary>
    /// Carry out a fixing action. True when the session did it; false when it is the shell's to do
    /// (a picker to show, a system pane to open, a page to open when no browser is installed).
    /// </summary>
    public async Task<bool> RunFixAsync(FixAction fix, CancellationToken cancellationToken = default)
    {
        switch (fix.Kind)
        {
            case FixKind.ConnectBrowser when fix.Browser is { } browser:
                await ConnectAsync(browser, startIfNotRunning: false, cancellationToken).ConfigureAwait(false);
                return true;

            case FixKind.PairAgain when fix.Browser is { } browser && Driver(browser) is { } driver:
                await driver.RequestAccessAsync(cancellationToken).ConfigureAwait(false);
                await RefreshInBackground(browser).ConfigureAwait(false);
                await RefreshConnectionsAsync(cancellationToken).ConfigureAwait(false);
                return true;

            case FixKind.InstallExtension when fix.Url is not null && fix.Browser is { } browser && Driver(browser) is { } driver:
                await driver.OpenAsync(new OpenRequest(fix.Url), cancellationToken).ConfigureAwait(false);
                return true;

            case FixKind.DownloadBrowser when fix.Url is not null:
                // In a browser the user already has.
                foreach (var candidate in Drivers)
                {
                    if (!await candidate.IsInstalledAsync(cancellationToken).ConfigureAwait(false)) continue;
                    try
                    {
                        await candidate.OpenAsync(new OpenRequest(fix.Url), cancellationToken).ConfigureAwait(false);
                        return true;
                    }
                    catch (DriverException)
                    {
                        // Try the next one.
                    }
                }
                return false;

            default:
                return false;
        }
    }

    /// <summary>The home browser a new Space gets: the first connected browser, else the first installed one this device knows.</summary>
    public string DefaultHomeBrowser()
    {
        lock (_gate)
        {
            var connected = Document.Settings.ConnectedBrowsers.FirstOrDefault(id => _drivers.ContainsKey(id));
            return connected ?? _driverOrder.Select(id => id.Value).FirstOrDefault() ?? BrowserId.Chrome.Value;
        }
    }

    // ---- Spaces (F3) ----

    public string? ActiveSpaceId
    {
        get { lock (_gate) return _activeSpaceId; }
    }

    public Space? ActiveSpace => Document.Space(ActiveSpaceId);

    /// <summary>Create a Space. With no browser named, its home is the first connected browser.</summary>
    public Space CreateSpace(string name, string? homeBrowser = null, string? color = null, string? icon = null, string? profile = null, string? profileName = null)
    {
        var browser = homeBrowser ?? DefaultHomeBrowser();
        var offersProfiles = Driver(browser)?.Descriptor.Capabilities.Profiles ?? !new BrowserId(browser).IsSafari;
        var space = Store.Update(editor => SpaceEditing.Create(editor, name, browser, color, icon,
            offersProfiles ? profile : null, offersProfiles ? profileName : null));
        lock (_gate)
        {
            if (_activeSpaceId is null) _activeSpaceId = space.Id;
            SaveDeviceStateLocked();
        }
        return space;
    }

    /// <summary>What the Space's settings show for its home browser, including the note where no profile can be chosen.</summary>
    public async Task<SpaceBrowserInfo> GetSpaceBrowserInfoAsync(string spaceId, CancellationToken cancellationToken = default)
    {
        var space = Document.Space(spaceId) ?? throw new LifeboatException(LifeboatError.NotFound, "That Space no longer exists.");
        var driver = Driver(space.HomeBrowser);
        var name = driver?.Descriptor.DisplayName ?? Guide.DisplayName(space.HomeBrowser);
        var available = driver is not null && await driver.IsInstalledAsync(cancellationToken).ConfigureAwait(false);
        var offersProfiles = driver?.Descriptor.Capabilities.Profiles ?? false;
        var targetable = driver is not null ? offersProfiles : !new BrowserId(space.HomeBrowser).IsSafari;
        var profiles = available && offersProfiles ? await driver!.GetProfilesAsync(cancellationToken).ConfigureAwait(false) : [];

        var alternatives = new List<BrowserDescriptor>();
        foreach (var candidate in Drivers)
            if (candidate.Descriptor.Id.Value != space.HomeBrowser && await candidate.IsInstalledAsync(cancellationToken).ConfigureAwait(false))
                alternatives.Add(candidate.Descriptor);

        return new SpaceBrowserInfo(
            space.HomeBrowser, name, available,
            OffersProfileChoice: available && offersProfiles,
            profiles,
            ProfileNote: targetable ? null : $"{name} profiles cannot be targeted.",
            Problem: available ? null : $"{name} is not installed on this PC.",
            Fix: available ? null : new FixAction(FixKind.PickAnotherBrowser, "Pick another browser", SpaceId: spaceId),
            alternatives);
    }

    /// <summary>
    /// Switch Space: the sidebar shows only that Space's tabs and its browser window comes to the
    /// front. Tabs that were open when its browser quit are reopened now, and only now.
    /// </summary>
    public async Task ActivateSpaceAsync(string spaceId, bool bringForward = true, CancellationToken cancellationToken = default)
    {
        var space = Document.Space(spaceId) ?? throw new LifeboatException(LifeboatError.NotFound, "That Space no longer exists.");
        WindowRef? window;
        List<DormantTab> dormant;
        lock (_gate)
        {
            _activeSpaceId = spaceId;
            window = FindWindowForSpaceLocked(space, anyProfile: true);
            dormant = bringForward ? _dormant.Where(d => d.SpaceId == spaceId && !d.IsMiniWindow && !d.FromLastRun && d.Browser == space.HomeBrowser).ToList() : [];
            foreach (var d in dormant) _dormant.Remove(d);
            SaveDeviceStateLocked();
        }
        RaiseChanged();
        if (!bringForward) return;
        var driver = Driver(space.HomeBrowser);
        if (driver is null) return;

        if (dormant.Count > 0)
        {
            for (var i = 0; i < dormant.Count; i++)
            {
                var d = dormant[i];
                try
                {
                    var itemId = d.ItemId is not null && Document.Item(d.ItemId) is not null && TabOfItem(d.ItemId) is null ? d.ItemId : null;
                    await OpenInSpaceCoreAsync(space, d.Url, itemId, activate: i == 0, cancellationToken).ConfigureAwait(false);
                }
                catch (Exception e) when (e is DriverException or LifeboatException)
                {
                    // Could not be reopened now: it keeps waiting.
                    lock (_gate)
                    {
                        _dormant.AddRange(dormant.Skip(i));
                        SaveDeviceStateLocked();
                    }
                    break;
                }
            }
            return;
        }

        if (window is not { } target) return;
        try
        {
            if (driver is IExtensionFeatures { IsExtensionConnected: true, ExtensionCapabilities.TabGroups: true } extension)
                await extension.ActivateSpaceAsync(spaceId, cancellationToken).ConfigureAwait(false);
            await driver.FocusAsync(target, cancellationToken).ConfigureAwait(false);
        }
        catch (DriverException)
        {
            // The window went away or the browser is not reachable. The Space is still the active one.
        }
    }

    /// <summary>Switch to the next Space in order, wrapping round.</summary>
    public Task ActivateNextSpaceAsync(CancellationToken cancellationToken = default) => StepSpaceAsync(+1, cancellationToken);

    /// <summary>Switch to the previous Space in order, wrapping round.</summary>
    public Task ActivatePreviousSpaceAsync(CancellationToken cancellationToken = default) => StepSpaceAsync(-1, cancellationToken);

    /// <summary>Switch to Space 1 to 9. Does nothing when there is no such Space.</summary>
    public Task ActivateSpaceNumberAsync(int number, CancellationToken cancellationToken = default)
    {
        var spaces = Document.SpacesInOrder().ToList();
        return number >= 1 && number <= spaces.Count ? ActivateSpaceAsync(spaces[number - 1].Id, true, cancellationToken) : Task.CompletedTask;
    }

    private Task StepSpaceAsync(int step, CancellationToken cancellationToken)
    {
        var spaces = Document.SpacesInOrder().ToList();
        if (spaces.Count == 0) return Task.CompletedTask;
        var index = spaces.FindIndex(s => s.Id == ActiveSpaceId);
        var wanted = index < 0 ? 0 : index + step;
        // Past the last Space comes round to the first only when the user wants that (X5 item 6).
        if ((wanted < 0 || wanted >= spaces.Count) && !Document.Settings.SpaceWrapAround) return Task.CompletedTask;
        var next = spaces[(wanted % spaces.Count + spaces.Count) % spaces.Count];
        return ActivateSpaceAsync(next.Id, true, cancellationToken);
    }

    /// <summary>
    /// Delete a Space. Its open tabs are archived first and then closed (F3 requirement 8). The
    /// returned entry undoes all of it for 10 seconds: the Space, its pinned items and its tabs come back.
    /// </summary>
    public async Task<UndoEntry> DeleteSpaceAsync(string spaceId, CancellationToken cancellationToken = default)
    {
        var space = Document.Space(spaceId) ?? throw new LifeboatException(LifeboatError.NotFound, "That Space no longer exists.");
        List<LiveTab> tabs;
        List<DormantTab> dormant;
        bool wasActive;
        lock (_gate)
        {
            tabs = _tabs.Values.Where(t => t.SpaceId == spaceId && !t.IsMiniWindow)
                .OrderBy(t => t.Ref.WindowId, NaturalComparer.Instance).ThenBy(t => t.Index).ToList();
            dormant = _dormant.Where(d => d.SpaceId == spaceId && !d.IsMiniWindow).ToList();
            wasActive = _activeSpaceId == spaceId;
        }

        var closed = new List<(LiveTab Tab, string EntryId)>();
        foreach (var tab in tabs)
        {
            var entryId = await ArchiveAndCloseAsync(tab, ArchiveReason.SpaceDeleted, cancellationToken).ConfigureAwait(false);
            if (entryId is not null) closed.Add((tab, entryId));
        }
        var dormantEntries = dormant.Select(d => new ArchiveEntry
        {
            Id = LifeboatJson.NewId(), Title = d.Title, Url = d.Url, SpaceId = spaceId, SpaceName = space.Name, Browser = d.Browser,
            ClosedAt = LifeboatJson.Stamp(Now), Reason = ArchiveReason.SpaceDeleted,
        }).ToList();
        Archive.AddRange(dormantEntries);
        lock (_gate)
        {
            foreach (var d in dormant) _dormant.Remove(d);
        }

        var removed = Store.Update(editor => SpaceEditing.Delete(editor, spaceId));

        return Undo.Push($"Space “{space.Name}” deleted", async () =>
        {
            Store.Update(editor => Restoring.Restore(editor, removed));
            Archive.RemoveRange(closed.Select(c => c.EntryId).Concat(dormantEntries.Select(e => e.Id)));
            var restored = Document.Space(spaceId);
            if (restored is null) return;
            lock (_gate)
            {
                _dormant.AddRange(dormant);
                if (wasActive) _activeSpaceId = spaceId;
                SaveDeviceStateLocked();
            }
            foreach (var (tab, _) in closed)
            {
                try
                {
                    var itemId = tab.ItemId is not null && Document.Item(tab.ItemId) is not null ? tab.ItemId : null;
                    await OpenInSpaceCoreAsync(restored, tab.Url, itemId, activate: tab.IsActive, CancellationToken.None).ConfigureAwait(false);
                }
                catch (Exception e) when (e is DriverException or LifeboatException)
                {
                    // The browser cannot open it now: keep it for when the user enters the Space.
                    lock (_gate) _dormant.Add(ToDormant(tab, fromLastRun: false));
                }
            }
            RaiseChanged();
        }, SpaceDeleteUndoLifetime);
    }

    /// <summary>
    /// Move an open tab to another Space (F3 requirement 6). If that Space uses a different browser,
    /// or a window of its own, the page is reopened there and the original is closed.
    /// </summary>
    public Task MoveTabToSpaceAsync(TabRef tabRef, string spaceId, CancellationToken cancellationToken = default) =>
        MoveTabCoreAsync(tabRef, spaceId, cancellationToken);

    /// <summary>Move a tab and say what it is called afterwards: the same reference, a new one when the page was reopened, or null when the browser did not say.</summary>
    private async Task<TabRef?> MoveTabCoreAsync(TabRef tabRef, string spaceId, CancellationToken cancellationToken)
    {
        var target = Document.Space(spaceId) ?? throw new LifeboatException(LifeboatError.NotFound, "That Space no longer exists.");
        LiveTab tab;
        WindowRef? targetWindow;
        lock (_gate)
        {
            if (!_tabs.TryGetValue(tabRef, out var found)) throw new LifeboatException(LifeboatError.NotFound, "That tab is no longer open.");
            tab = found;
            if (tab.SpaceId == spaceId) return tabRef;
            targetWindow = FindWindowForSpaceLocked(target, anyProfile: false);
        }
        var sameBrowser = target.HomeBrowser == tab.Browser.Value;
        var driver = Driver(tab.Browser);
        var staysInPlace = sameBrowser && ((targetWindow is null && target.Profile is null) || targetWindow == tab.Window);

        if (sameBrowser && driver is IExtensionFeatures { IsExtensionConnected: true, ExtensionCapabilities.TabsMove: true } extension &&
            (staysInPlace || targetWindow is not null))
        {
            await extension.MoveTabAsync(tabRef, staysInPlace ? null : targetWindow, -1, spaceId, cancellationToken).ConfigureAwait(false);
            staysInPlace = true;
        }

        if (staysInPlace)
        {
            lock (_gate)
            {
                // The tab may have a new reference if the browser moved it to another window.
                var current = _tabs.Values.FirstOrDefault(t => t.Browser == tabRef.Browser && t.Ref.Id == tabRef.Id);
                if (current is not null)
                {
                    if (current.ItemId is not null) _itemTabs.Remove(current.ItemId);
                    _tabs[current.Ref] = current with { SpaceId = spaceId, ItemId = null };
                }
                SaveDeviceStateLocked();
            }
            RaiseChanged();
            lock (_gate) return _tabs.Values.FirstOrDefault(t => t.Browser == tabRef.Browser && t.Ref.Id == tabRef.Id)?.Ref;
        }

        // Reopen there first; close here only once that worked. The page is never without a tab.
        var reopened = await OpenInSpaceCoreAsync(target, tab.Url, itemId: null, activate: false, cancellationToken).ConfigureAwait(false);
        if (driver is null) return reopened;
        lock (_gate) _closingByUs.Add(tabRef);
        try
        {
            await driver.CloseAsync(tabRef, cancellationToken).ConfigureAwait(false);
            lock (_gate)
            {
                if (_tabs.Remove(tabRef, out var gone)) UnlinkLocked(gone);
                SaveDeviceStateLocked();
            }
        }
        catch (DriverException)
        {
            lock (_gate) _closingByUs.Remove(tabRef);
        }
        RaiseChanged();
        return reopened;
    }

    // ---- Opening pages in a Space ----

    /// <summary>The Space's window to open into, or null when a new one is needed.</summary>
    private WindowRef? FindWindowForSpaceLocked(Space space, bool anyProfile)
    {
        var home = new BrowserId(space.HomeBrowser);
        DateTimeOffset Recency(WindowRef window) =>
            _tabs.Values.Where(t => t.Window == window).Select(t => t.LastViewed).DefaultIfEmpty(DateTimeOffset.MinValue).Max();

        var assigned = _windows.Where(w => w.Value.SpaceId == space.Id && w.Key.Browser == home &&
                                           (anyProfile || space.Profile is null || (w.Value.OpenedByLifeboat && w.Value.Profile == space.Profile)) &&
                                           _tabs.Values.Any(t => t.Window == w.Key && !t.IsMiniWindow))
            .Select(w => w.Key).OrderByDescending(Recency).ToList();
        if (assigned.Count > 0) return assigned[0];
        if (space.Profile is not null && !anyProfile) return null;

        // With a paired extension a Space can be tab groups inside a shared window.
        var recent = _tabs.Values.Where(t => t.SpaceId == space.Id && t.Browser == home && !t.IsMiniWindow)
            .OrderByDescending(t => t.LastViewed).FirstOrDefault();
        return recent?.Window;
    }

    private async Task<IBrowserDriver> RequireDriverAsync(string browserId, string? spaceId, CancellationToken cancellationToken)
    {
        var driver = Driver(browserId);
        if (driver is not null && await driver.IsInstalledAsync(cancellationToken).ConfigureAwait(false)) return driver;
        var name = driver?.Descriptor.DisplayName ?? Guide.DisplayName(browserId);
        throw new LifeboatException(LifeboatError.BrowserNotInstalled, $"{name} is not installed on this PC.",
            spaceId is null
                ? driver is null ? null : Guide.Explain(driver.Descriptor, ConnectionStatus.NotInstalled).Fix
                : new FixAction(FixKind.PickAnotherBrowser, "Pick another browser", SpaceId: spaceId));
    }

    private async Task<TabRef?> OpenInSpaceCoreAsync(Space space, string url, string? itemId, bool activate, CancellationToken cancellationToken)
    {
        var uri = Address.ToUri(url) ?? throw new LifeboatException(LifeboatError.InvalidAddress, $"“{url}” is not an address.");
        var driver = await RequireDriverAsync(space.HomeBrowser, space.Id, cancellationToken).ConfigureAwait(false);
        var profile = driver.Descriptor.Capabilities.Profiles ? space.Profile : null;
        WindowRef? window;
        Pending pending;
        lock (_gate)
        {
            window = FindWindowForSpaceLocked(space, anyProfile: false);
            pending = new Pending
            {
                Browser = driver.Descriptor.Id, NormalizedUrl = Address.Normalize(url), SpaceId = space.Id, ItemId = itemId,
                AssignWindow = window is null, Profile = profile, Expires = Now + PendingLifetime,
            };
            _pending.Add(pending);
        }
        OpenResult result;
        try
        {
            var request = new OpenRequest(uri, profile, window is { } target ? new OpenPlacement.Tab(target) : new OpenPlacement.NewWindow(), activate);
            result = driver is IExtensionFeatures { IsExtensionConnected: true } extension
                ? await extension.OpenAsync(request, space.Id, itemId, cancellationToken).ConfigureAwait(false)
                : await driver.OpenAsync(request, cancellationToken).ConfigureAwait(false);
        }
        catch
        {
            lock (_gate) _pending.Remove(pending);
            throw;
        }
        return ResolveOpened(pending, result, url);
    }

    /// <summary>Tie the tab a driver says it opened to what it was opened for, whether or not a snapshot has shown it yet.</summary>
    private TabRef? ResolveOpened(Pending pending, OpenResult result, string url)
    {
        if (result.Tab is not { } tabRef) return null;
        lock (_gate)
        {
            var stillPending = _pending.Remove(pending);
            var isMini = pending.MiniId is not null;
            if (_tabs.TryGetValue(tabRef, out var live))
            {
                if (stillPending)
                {
                    // A snapshot showed the tab before its address matched (a redirect). Put it where it belongs.
                    if (live.ItemId is not null && live.ItemId != pending.ItemId) _itemTabs.Remove(live.ItemId);
                    _tabs[tabRef] = live with { SpaceId = isMini ? null : pending.SpaceId, ItemId = isMini ? null : pending.ItemId, IsMiniWindow = isMini };
                }
            }
            else
            {
                var now = Now;
                _tabs[tabRef] = new LiveTab
                {
                    Ref = tabRef, Title = url, Url = url, IsActive = false, SpaceId = isMini ? null : pending.SpaceId,
                    ItemId = isMini ? null : pending.ItemId, LastViewed = now, FirstSeen = now, IsMiniWindow = isMini, Seen = false,
                };
                _viewOrder.Add(tabRef);
            }
            if (!isMini && pending.ItemId is not null && Document.Item(pending.ItemId) is not null) _itemTabs[pending.ItemId] = tabRef;
            if (pending.AssignWindow && pending.SpaceId is not null && result.Window is { } window)
                AssignWindowLocked(window, pending.SpaceId, pending.Profile, openedByLifeboat: true);
            if (isMini)
            {
                var index = _minis.FindIndex(m => m.Id == pending.MiniId);
                if (index >= 0) _minis[index] = _minis[index] with { Tab = tabRef };
            }
            SaveDeviceStateLocked();
        }
        RaiseChanged();
        return tabRef;
    }

    /// <summary>
    /// Write the archive entry, then close the tab. If the close fails the entry is removed again
    /// (F8 requirement 4). Returns the entry's id, or null when the tab is still open.
    /// </summary>
    private async Task<string?> ArchiveAndCloseAsync(LiveTab tab, ArchiveReason reason, CancellationToken cancellationToken)
    {
        var driver = Driver(tab.Browser);
        if (driver is null) return null;
        var entry = EntryFor(tab, reason, Now, Document);
        Archive.Add(entry);
        lock (_gate) _closingByUs.Add(tab.Ref);
        try
        {
            if (tab.IsMiniWindow) await driver.CloseAsync(tab.Window, cancellationToken).ConfigureAwait(false);
            else await driver.CloseAsync(tab.Ref, cancellationToken).ConfigureAwait(false);
        }
        catch (DriverException e) when (e.Kind is DriverErrorKind.TabNotFound or DriverErrorKind.WindowNotFound)
        {
            // Already gone: the entry stands.
        }
        catch (Exception e) when (e is DriverException or OperationCanceledException)
        {
            Archive.Remove(entry.Id);
            lock (_gate) _closingByUs.Remove(tab.Ref);
            return null;
        }
        lock (_gate)
        {
            if (_tabs.Remove(tab.Ref, out var gone))
            {
                UnlinkLocked(gone);
                // The snapshot that reports the close finds nothing left to do.
                _closingByUs.Remove(tab.Ref);
            }
            if (tab.IsMiniWindow) _minis.RemoveAll(m => m.Tab == tab.Ref);
            SaveDeviceStateLocked();
        }
        return entry.Id;
    }
}
