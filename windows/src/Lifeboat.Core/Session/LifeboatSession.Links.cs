using Lifeboat.Core.ArcImport;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Import;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Session;

/// <summary>What settings show about mini windows (F5 requirements 2 and 3).</summary>
/// <param name="Browser">The browser mini windows open in, or null when there is none to use.</param>
/// <param name="IsChromeless">True when its mini window has no tab strip or address bar.</param>
/// <param name="Note">Said in settings when it is not: "In Safari the mini window is a small standard window."</param>
/// <param name="CanCloseByItself">False when nothing reports that browser's tabs, so an idle mini window cannot be archived and closed.</param>
/// <param name="IdleNote">Said in settings when <paramref name="CanCloseByItself"/> is false.</param>
public sealed record MiniWindowInfo(BrowserDescriptor? Browser, bool IsChromeless, string? Note, bool CanCloseByItself, string? IdleNote);

/// <summary>What one maintenance pass did.</summary>
public sealed record MaintenanceReport(int TabsArchived, int MiniWindowsArchived, int ArchiveEntriesExpired, string? DailyBackupWritten);

/// <summary>What an import would do, shown before it is applied (F9 requirement 2).</summary>
/// <param name="Read">The file as read: counts, or the refusal and its message.</param>
/// <param name="Plan">The result of applying it, or null when the file was refused.</param>
public sealed record ImportPreview(BackupReadResult Read, ImportPlan? Plan)
{
    public bool IsOk => Plan is not null;
    /// <summary>The message to show when the file was refused.</summary>
    public string? Message => Read.Message;
}

public sealed partial class LifeboatSession
{
    // ---- Opening outside any Space ----

    /// <summary>The first browser that can open a page: connected ones first, then any installed one.</summary>
    private async Task<IBrowserDriver> FirstUsableDriverAsync(CancellationToken cancellationToken)
    {
        List<IBrowserDriver> candidates;
        lock (_gate)
        {
            candidates = Document.Settings.ConnectedBrowsers.Where(id => _drivers.ContainsKey(id)).Select(id => _drivers[id])
                .Concat(_driverOrder.Select(id => _drivers[id])).Distinct().ToList();
        }
        foreach (var candidate in candidates)
            if (await candidate.IsInstalledAsync(cancellationToken).ConfigureAwait(false)) return candidate;
        throw new LifeboatException(LifeboatError.NoBrowser, "No browser that Lifeboat can use is installed on this PC.",
            candidates.Count > 0 ? Guide.Explain(candidates[0].Descriptor, ConnectionStatus.NotInstalled).Fix : null);
    }

    private async Task<TabRef?> OpenInBrowserCoreAsync(
        IBrowserDriver driver, string url, string? profile, string? itemId, bool activate, CancellationToken cancellationToken)
    {
        var uri = Address.ToUri(url) ?? throw new LifeboatException(LifeboatError.InvalidAddress, $"“{url}” is not an address.");
        var browser = driver.Descriptor.Id;
        if (!driver.Descriptor.Capabilities.Profiles) profile = null;
        WindowRef? window = null;
        Pending pending;
        lock (_gate)
        {
            if (profile is not null)
            {
                // A window Lifeboat opened with this profile is known to be signed in to it.
                var known = _windows.FirstOrDefault(w => w.Key.Browser == browser && w.Value.OpenedByLifeboat && w.Value.Profile == profile &&
                                                         _tabs.Values.Any(t => t.Window == w.Key && !t.IsMiniWindow));
                if (known.Value is not null) window = known.Key;
            }
            pending = new Pending
            {
                Browser = browser, NormalizedUrl = Address.Normalize(url), SpaceId = null, ItemId = itemId, Profile = profile,
                Expires = Now + PendingLifetime,
            };
            _pending.Add(pending);
        }
        OpenResult result;
        try
        {
            result = await driver.OpenAsync(new OpenRequest(uri, profile, new OpenPlacement.Tab(window), activate), cancellationToken)
                .ConfigureAwait(false);
        }
        catch
        {
            lock (_gate) _pending.Remove(pending);
            throw;
        }
        var tab = ResolveOpened(pending, result, url);
        if (tab is not null)
        {
            // It belongs to the Space of the window it landed in.
            var document = Document;
            lock (_gate) NormalizeLocked(document);
        }
        return tab;
    }

    // ---- Mini windows (F5) ----

    public IReadOnlyList<MiniWindow> MiniWindows
    {
        get { lock (_gate) return _minis.ToArray(); }
    }

    /// <summary>The browser mini windows open in: the one chosen in settings, else the first connected one, else any installed one.</summary>
    public async Task<IBrowserDriver?> GetMiniWindowDriverAsync(CancellationToken cancellationToken = default)
    {
        if (Document.Settings.MiniWindowBrowser is { } chosen && Driver(chosen) is { } driver &&
            await driver.IsInstalledAsync(cancellationToken).ConfigureAwait(false)) return driver;
        try
        {
            return await FirstUsableDriverAsync(cancellationToken).ConfigureAwait(false);
        }
        catch (LifeboatException)
        {
            return null;
        }
    }

    public async Task<MiniWindowInfo> GetMiniWindowInfoAsync(CancellationToken cancellationToken = default)
    {
        var driver = await GetMiniWindowDriverAsync(cancellationToken).ConfigureAwait(false);
        if (driver is null) return new MiniWindowInfo(null, false, null, false, null);
        var name = driver.Descriptor.DisplayName;
        var chromeless = driver.Descriptor.Capabilities.ChromelessMiniWindow;
        var seesTabs = await driver.GetAccessStatusAsync(cancellationToken).ConfigureAwait(false) is AccessStatus.Granted or AccessStatus.BrowserNotRunning;
        return new MiniWindowInfo(driver.Descriptor, chromeless,
            chromeless ? null : $"In {name} the mini window is a small standard window.",
            seesTabs,
            seesTabs ? null : $"Until the Lifeboat extension is paired in {name}, a mini window stays open until you close it.");
    }

    /// <summary>
    /// Open an address in a mini window. Starts the browser if it is not running (F5 requirement 8).
    /// The mini window belongs to no Space.
    /// </summary>
    public async Task<MiniWindow> OpenMiniWindowAsync(string url, WindowFrame? frame = null, CancellationToken cancellationToken = default)
    {
        var uri = Address.ToUri(url) ?? throw new LifeboatException(LifeboatError.InvalidAddress, $"“{url}” is not an address.");
        var driver = await GetMiniWindowDriverAsync(cancellationToken).ConfigureAwait(false)
                     ?? throw new LifeboatException(LifeboatError.NoBrowser, "No browser that Lifeboat can use is installed on this PC.");
        var now = Now;
        var mini = new MiniWindow { Id = LifeboatJson.NewId(), Browser = driver.Descriptor.Id, Url = url, OpenedAt = now, LastUsed = now, CurrentUrl = url };
        var pending = new Pending
        {
            Browser = driver.Descriptor.Id, NormalizedUrl = Address.Normalize(url), MiniId = mini.Id, Expires = now + PendingLifetime,
        };
        lock (_gate)
        {
            _minis.Add(mini);
            _pending.Add(pending);
        }
        try
        {
            var result = await driver.OpenAsync(new OpenRequest(uri, null, new OpenPlacement.MiniWindow(frame), Activate: true), cancellationToken)
                .ConfigureAwait(false);
            ResolveOpened(pending, result, url);
        }
        catch
        {
            lock (_gate)
            {
                _pending.Remove(pending);
                _minis.RemoveAll(m => m.Id == mini.Id);
            }
            throw;
        }
        RaiseChanged();
        lock (_gate) return _minis.FirstOrDefault(m => m.Id == mini.Id) ?? mini;
    }

    /// <summary>
    /// "Open in Space": the mini window's page becomes an open tab in the Space, and the mini window
    /// closes (F5 requirement 4). The page is opened first, so it is never lost.
    /// </summary>
    public async Task<TabRef?> SendMiniWindowToSpaceAsync(string miniWindowId, string spaceId, CancellationToken cancellationToken = default)
    {
        MiniWindow? mini;
        lock (_gate) mini = _minis.FirstOrDefault(m => m.Id == miniWindowId);
        if (mini is null) throw new LifeboatException(LifeboatError.NotFound, "That mini window is no longer open.");
        var space = Document.Space(spaceId) ?? throw new LifeboatException(LifeboatError.NotFound, "That Space no longer exists.");
        var url = mini.Tab is { } shown && Tab(shown) is { } live ? live.Url : mini.CurrentUrl ?? mini.Url;

        var opened = await OpenInSpaceCoreAsync(space, url, itemId: null, activate: true, cancellationToken).ConfigureAwait(false);
        lock (_gate)
        {
            _activeSpaceId = space.Id;
            _minis.RemoveAll(m => m.Id == miniWindowId);
        }
        if (mini.Tab is { } tabRef && Driver(mini.Browser) is { } driver)
        {
            lock (_gate) _closingByUs.Add(tabRef);
            try
            {
                await driver.CloseAsync(tabRef.Window, cancellationToken).ConfigureAwait(false);
                lock (_gate)
                {
                    if (_tabs.Remove(tabRef, out var gone))
                    {
                        UnlinkLocked(gone);
                        _closingByUs.Remove(tabRef);
                    }
                }
            }
            catch (DriverException)
            {
                // It could not be closed. The page is in the Space all the same; the window stays for the user to close.
                lock (_gate) _closingByUs.Remove(tabRef);
            }
        }
        lock (_gate) SaveDeviceStateLocked();
        RaiseChanged();
        return opened;
    }

    /// <summary>The mini window in front of the user, for the "send to Space" shortcut: the one used last.</summary>
    public MiniWindow? CurrentMiniWindow
    {
        get { lock (_gate) return _minis.OrderByDescending(m => m.LastUsed).FirstOrDefault(); }
    }

    // ---- Links from other apps (F5, F6) ----

    /// <summary>
    /// A link clicked in another app. The first matching rule decides where it opens; with no match
    /// the fallback does. A link is never dropped: when its destination cannot be used, it opens in
    /// the nearest place that can, and <see cref="LinkOutcome.Note"/> says so.
    /// </summary>
    /// <param name="source">The app the link came from, when the system says.</param>
    public async Task<LinkOutcome> OpenLinkAsync(string url, SourceApp? source = null, CancellationToken cancellationToken = default)
    {
        if (!Address.IsWeb(url)) throw new LifeboatException(LifeboatError.InvalidAddress, $"“{url}” is not a web address.");
        var document = Document;
        var decision = document.Settings.IsModuleEnabled(Modules.Routing)
            ? Router.Route(url, source, document)
            : new RouteDecision(null, document.RoutingFallback.Kind == FallbackKind.ActiveSpace ? RouteKind.ActiveSpace : RouteKind.MiniWindow, null);
        return await FollowAsync(decision, url, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>What a pasted address would do (the test field, F6 requirement 6). Opens nothing.</summary>
    public RouteTest TestRoute(string address, SourceApp? source = null)
    {
        var document = Document;
        var decision = Router.Route(address, source, document);
        var where = Describe(decision, document);
        if (decision.IsFallback) return new RouteTest(decision, null, $"No rule matches: opens in {where}");
        var rules = document.RulesInOrder().ToList();
        var rule = document.Rule(decision.RuleId);
        var number = rules.FindIndex(r => r.Id == decision.RuleId) + 1;
        return new RouteTest(decision, rule, $"Rule {number}: opens in {where}");
    }

    private string Describe(RouteDecision decision, LifeboatDocument document)
    {
        switch (decision.Kind)
        {
            case RouteKind.Space:
                return document.Space(decision.Value)?.Name ?? "a Space that no longer exists";
            case RouteKind.Browser:
                return NameOf(decision.Value ?? "");
            case RouteKind.Profile when decision.ProfileTarget is { } target:
                var profileName = document.Spaces.FirstOrDefault(s => s.HomeBrowser == target.Browser && s.Profile == target.Profile)?.ProfileName;
                return $"{NameOf(target.Browser)}, profile {profileName ?? target.Profile}";
            case RouteKind.MiniWindow:
                return "the mini window";
            default:
                return "the active Space";
        }

        string NameOf(string browserId) => Driver(browserId)?.Descriptor.DisplayName ?? Guide.DisplayName(browserId);
    }

    private async Task<LinkOutcome> FollowAsync(RouteDecision decision, string url, CancellationToken cancellationToken)
    {
        var document = Document;
        string? note = null;
        try
        {
            switch (decision.Kind)
            {
                case RouteKind.Space when document.Space(decision.Value) is { } space:
                    return await InSpaceAsync(space).ConfigureAwait(false);

                case RouteKind.Browser when decision.Value is { } browserId:
                {
                    var driver = await RequireDriverAsync(browserId, null, cancellationToken).ConfigureAwait(false);
                    var tab = await OpenInBrowserCoreAsync(driver, url, null, null, activate: true, cancellationToken).ConfigureAwait(false);
                    return new LinkOutcome(decision, LinkPlace.Browser, tab is { } opened ? Tab(opened)?.SpaceId : null, driver.Descriptor.Id, tab);
                }

                case RouteKind.Profile when decision.ProfileTarget is { } target:
                {
                    var driver = await RequireDriverAsync(target.Browser, null, cancellationToken).ConfigureAwait(false);
                    var tab = await OpenInBrowserCoreAsync(driver, url, target.Profile, null, activate: true, cancellationToken).ConfigureAwait(false);
                    return new LinkOutcome(decision, LinkPlace.Profile, tab is { } opened ? Tab(opened)?.SpaceId : null, driver.Descriptor.Id, tab);
                }

                case RouteKind.MiniWindow when document.Settings.MiniWindowEnabled && document.Settings.IsModuleEnabled(Modules.MiniWindow):
                {
                    var mini = await OpenMiniWindowAsync(url, null, cancellationToken).ConfigureAwait(false);
                    return new LinkOutcome(decision, LinkPlace.MiniWindow, null, mini.Browser, mini.Tab);
                }

                case RouteKind.Space:
                    note = "The rule's Space no longer exists, so the link opened in the active Space.";
                    break;
            }
        }
        catch (LifeboatException e) when (e.Error is LifeboatError.BrowserNotInstalled)
        {
            note = $"{e.Message} The link opened elsewhere.";
        }

        // Mini windows switched off, the active Space asked for, or the destination could not be used.
        if (ActiveSpace is { } active)
        {
            try
            {
                return await InSpaceAsync(active).ConfigureAwait(false) with { Note = note };
            }
            catch (LifeboatException e) when (e.Error is LifeboatError.BrowserNotInstalled)
            {
                note = $"{e.Message} The link opened elsewhere.";
            }
        }
        var any = await FirstUsableDriverAsync(cancellationToken).ConfigureAwait(false);
        var loose = await OpenInBrowserCoreAsync(any, url, null, null, activate: true, cancellationToken).ConfigureAwait(false);
        return new LinkOutcome(decision, LinkPlace.Browser, loose is { } t ? Tab(t)?.SpaceId : null, any.Descriptor.Id, loose, note);

        async Task<LinkOutcome> InSpaceAsync(Space space)
        {
            var tab = await OpenInSpaceCoreAsync(space, url, itemId: null, activate: true, cancellationToken).ConfigureAwait(false);
            lock (_gate)
            {
                _activeSpaceId = space.Id;
                SaveDeviceStateLocked();
            }
            RaiseChanged();
            return new LinkOutcome(decision, LinkPlace.Space, space.Id, new BrowserId(space.HomeBrowser), tab);
        }
    }

    /// <summary>
    /// Open an address the user typed (command bar): a tab in the current Space, or a mini window
    /// when asked (Alt+Return).
    /// </summary>
    public Task<LinkOutcome> OpenAddressAsync(string url, bool inMiniWindow = false, CancellationToken cancellationToken = default)
    {
        if (Address.ToUri(url) is null) throw new LifeboatException(LifeboatError.InvalidAddress, $"“{url}” is not an address.");
        return FollowAsync(new RouteDecision(null, inMiniWindow ? RouteKind.MiniWindow : RouteKind.ActiveSpace, null), url, cancellationToken);
    }

    // ---- Archive (F8) ----

    /// <summary>
    /// Restore an archive entry: it reopens as an open tab in its Space, subject to routing rules
    /// (F8 requirement 8): a rule that matches its address decides; otherwise its original Space;
    /// otherwise the active Space. The entry leaves the archive once the page is open.
    /// </summary>
    public async Task<LinkOutcome> RestoreFromArchiveAsync(string entryId, CancellationToken cancellationToken = default)
    {
        var entry = Archive.Get(entryId) ?? throw new LifeboatException(LifeboatError.NotFound, "That archive entry no longer exists.");
        var document = Document;
        var routed = document.Settings.IsModuleEnabled(Modules.Routing) ? Router.Route(entry.Url, null, document) : null;
        var decision = routed is { IsFallback: false }
            ? routed
            : document.Space(entry.SpaceId) is { } original
                ? new RouteDecision(null, RouteKind.Space, original.Id)
                : new RouteDecision(null, RouteKind.ActiveSpace, null);
        var outcome = await FollowAsync(decision, entry.Url, cancellationToken).ConfigureAwait(false);
        Archive.Remove(entryId);
        return outcome;
    }

    /// <summary>Empty the archive. The shell asks for confirmation first (F8 requirement 9). Can be undone.</summary>
    public UndoEntry? ClearArchive()
    {
        var removed = Archive.Clear();
        if (removed.Count == 0) return null;
        return Undo.Push("Archive cleared", () =>
        {
            Archive.AddRange(removed);
            return Task.CompletedTask;
        });
    }

    /// <summary>
    /// The archive check (F8): every open tab not viewed for its Space's period is saved to the
    /// archive and then closed. Favorites, pinned items and the tab showing in each window are never
    /// archived. Returns how many tabs were archived.
    /// </summary>
    public async Task<int> RunArchiveCheckAsync(CancellationToken cancellationToken = default)
    {
        var document = Document;
        if (!document.Settings.IsModuleEnabled(Modules.AutoArchive)) return 0;
        var now = Now;
        List<LiveTab> due;
        lock (_gate)
        {
            // A tab known to be playing audio is not due (X7). Only a paired extension can tell.
            bool IsDue(LiveTab t) =>
                !t.IsMiniWindow && t.ItemId is null && !t.IsActive && t.Seen && t.SpaceId is not null && t.Hints?.Audible != true &&
                document.Space(t.SpaceId)?.ArchivePeriod.Duration() is { } period && now - t.LastViewed >= period;

            // The two tabs of a split pair are due only when both are, and then go together (X7).
            bool PairIsDue(LiveTab t)
            {
                if (t.Hints?.SplitWith is not { } otherId) return true;
                var other = _tabs.Values.FirstOrDefault(o => o.Browser == t.Browser && o.Ref.Id == otherId);
                return other is not null && IsDue(other);
            }

            due = _tabs.Values.Where(t => IsDue(t) && PairIsDue(t)).OrderBy(t => t.LastViewed).ToList();
            // Partners sit next to each other in the archive, the one viewed longer ago first.
            for (var i = 0; i < due.Count; i++)
            {
                if (due[i].Hints?.SplitWith is not { } otherId) continue;
                var at = due.FindIndex(i + 1, o => o.Browser == due[i].Browser && o.Ref.Id == otherId);
                if (at <= i + 1) continue;
                var partner = due[at];
                due.RemoveAt(at);
                due.Insert(i + 1, partner);
            }
        }
        var count = 0;
        foreach (var tab in due)
            if (await ArchiveAndCloseAsync(tab, ArchiveReason.Auto, cancellationToken).ConfigureAwait(false) is not null) count++;
        if (count > 0) RaiseChanged();
        return count;
    }

    /// <summary>A mini window not used for the idle period is archived and closed (F5 requirement 6).</summary>
    public async Task<int> RunMiniWindowCheckAsync(CancellationToken cancellationToken = default)
    {
        var idle = TimeSpan.FromHours(Document.Settings.MiniWindowIdleHours);
        if (idle <= TimeSpan.Zero) return 0;
        var now = Now;
        List<MiniWindow> due;
        lock (_gate) due = _minis.Where(m => now - m.LastUsed >= idle).ToList();
        var count = 0;
        foreach (var mini in due)
        {
            if (mini.Tab is { } tabRef && Tab(tabRef) is { } live)
            {
                if (await ArchiveAndCloseAsync(live, ArchiveReason.MiniWindow, cancellationToken).ConfigureAwait(false) is not null) count++;
            }
            else
            {
                // Nothing reports this window, so it can be neither read nor closed. Lifeboat only stops keeping track of it.
                lock (_gate) _minis.RemoveAll(m => m.Id == mini.Id);
            }
        }
        if (count > 0) RaiseChanged();
        return count;
    }

    /// <summary>
    /// Everything that runs on a timer: the archive check, idle mini windows, archive retention and
    /// the daily backup. The shell calls it about once a minute and once at start.
    /// </summary>
    public async Task<MaintenanceReport> RunMaintenanceAsync(CancellationToken cancellationToken = default)
    {
        var tabs = await RunArchiveCheckAsync(cancellationToken).ConfigureAwait(false);
        tabs += await RunHandoffCheckAsync(cancellationToken).ConfigureAwait(false);
        var minis = await RunMiniWindowCheckAsync(cancellationToken).ConfigureAwait(false);
        var expired = Archive.Prune(Now, Document.Settings.ArchiveRetentionDays);
        string? backup = null;
        if (Document.Settings.IsModuleEnabled(Modules.Backup))
        {
            try
            {
                backup = DailyBackups.RunIfDue(Document);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                BackgroundError?.Invoke(e);
            }
        }
        return new MaintenanceReport(tabs, minis, expired, backup);
    }

    // ---- Arc import (F2) ----

    /// <summary>
    /// Work out what importing an Arc sidebar would add. Nothing changes until <see cref="ApplyArcImport"/>.
    /// </summary>
    /// <param name="homes">The home browser chosen for each Space, by Space name. A Space not named gets the first connected browser.</param>
    public ArcImportPlan PlanArcImport(ArcSidebar sidebar, IReadOnlySet<string>? untickedSpaces = null, IReadOnlyDictionary<string, SpaceHome>? homes = null) =>
        ArcImportPlanner.Plan(Document, sidebar, new ArcImportOptions
        {
            UntickedSpaces = untickedSpaces, Homes = homes, DefaultHome = new SpaceHome(DefaultHomeBrowser()),
        }, Now);

    /// <summary>Apply an Arc import. It opens no tabs. One Undo removes everything it added.</summary>
    public UndoEntry? ApplyArcImport(ArcImportPlan plan)
    {
        var undo = ApplySidebarImport(plan, "Arc import");
        NoteGuideStep(GuideStep.ImportFromArc);
        return undo;
    }

    // ---- Other imports (X2) ----

    /// <summary>What importing a bookmarks file into one Space would add. Changes nothing.</summary>
    public BookmarksImportPlan PlanBookmarksImport(BookmarksFile file, string spaceId) => BookmarksImporter.Plan(Document, file, spaceId, Now);

    /// <summary>What importing a search-spaces file would add. Changes nothing.</summary>
    public SearchImportPlan PlanSearchImport(SearchSpacesFile file, IReadOnlySet<string>? untickedSpaces = null, IReadOnlyDictionary<string, SpaceHome>? homes = null) =>
        SearchSpacesImporter.Plan(Document, file, new SidebarImportOptions { Homes = homes, DefaultHome = new SpaceHome(DefaultHomeBrowser()) }, Now, untickedSpaces);

    /// <summary>Apply a bookmarks import. It opens no tabs. One Undo removes everything it added.</summary>
    public UndoEntry? ApplyBookmarksImport(BookmarksImportPlan plan) => ApplySidebarImport(plan, "Bookmarks import");

    /// <summary>Apply a search-spaces import. It opens no tabs. One Undo removes everything it added.</summary>
    public UndoEntry? ApplySearchImport(SearchImportPlan plan) => ApplySidebarImport(plan, "Spaces import");

    /// <summary>
    /// Apply an import of any kind (Arc, a bookmarks file, a search-spaces file). Only what the plan
    /// adds is taken from it, so an edit made since the preview is kept; nothing that was already here
    /// is modified, except that a record the plan matched by name or address takes the source id it
    /// was matched with. It opens no tabs. One Undo removes everything it added.
    /// </summary>
    /// <returns>The Undo entry, or null when the plan changes nothing.</returns>
    public UndoEntry? ApplySidebarImport(SidebarImportPlan plan, string label)
    {
        if (plan.ChangesNothing) return null;
        var added = plan.AddedIds.ToHashSet(StringComparer.Ordinal);
        var adopted = new List<AdoptedId>();
        Store.Update(editor =>
        {
            var document = editor.Document;
            foreach (var space in plan.Document.Spaces.Where(s => added.Contains(s.Id) && document.Space(s.Id) is null))
                document.Spaces.Add(LifeboatJson.Clone(space));
            foreach (var item in plan.Document.Items.Where(i => added.Contains(i.Id) && document.Item(i.Id) is null))
            {
                // A parent or Space deleted since the preview leaves nowhere to put the item.
                if (item.Kind != ItemKind.Favorite && document.Space(item.SpaceId) is null) continue;
                if (item.ParentId is not null && document.Item(item.ParentId) is null) continue;
                document.Items.Add(LifeboatJson.Clone(item));
            }
            if (plan.IdProperty is not { } property) return;
            foreach (var adoption in plan.Adopted)
            {
                if (adoption.IsSpace)
                {
                    if (document.Space(adoption.RecordId) is not { } space || SourceIds.Of(space, property) is not null) continue;
                    SourceIds.Give(space, property, adoption.SourceId);
                }
                else
                {
                    if (document.Item(adoption.RecordId) is not { } item || SourceIds.Of(item, property) is not null) continue;
                    SourceIds.Give(item, property, adoption.SourceId);
                }
                adopted.Add(adoption);
            }
        });
        lock (_gate)
        {
            _activeSpaceId ??= Document.SpacesInOrder().FirstOrDefault()?.Id;
            SaveDeviceStateLocked();
        }
        RaiseChanged();
        if (added.Count == 0 && adopted.Count == 0) return null;
        return Undo.Push(label, () =>
        {
            Store.Update(editor =>
            {
                var document = editor.Document;
                foreach (var gone in document.Items.Where(i => added.Contains(i.Id)).ToList())
                {
                    document.Items.Remove(gone);
                    editor.Tombstone(gone.Id);
                }
                // A Space the import created goes too, unless something has been put in it since.
                foreach (var space in document.Spaces.Where(s => added.Contains(s.Id)).ToList())
                {
                    if (document.Items.Any(i => i.SpaceId == space.Id)) continue;
                    document.Spaces.Remove(space);
                    editor.Tombstone(space.Id);
                }
                if (plan.IdProperty is not { } property) return;
                foreach (var adoption in adopted)
                {
                    if (adoption.IsSpace)
                    {
                        if (document.Space(adoption.RecordId) is { } space && SourceIds.Of(space, property) == adoption.SourceId) SourceIds.Take(space, property);
                    }
                    else if (document.Item(adoption.RecordId) is { } item && SourceIds.Of(item, property) == adoption.SourceId) SourceIds.Take(item, property);
                }
            });
            return Task.CompletedTask;
        });
    }

    // ---- Backup (F9) ----

    /// <summary>Write everything to one file. The archive is included on request.</summary>
    public void ExportBackup(string path, bool includeArchive = false) =>
        BackupExporter.Write(path, BackupExporter.Build(Document, Now, includeArchive ? Archive.All() : null));

    /// <summary>The bytes of a backup file, for a caller that writes it itself.</summary>
    public byte[] ExportBackupBytes(bool includeArchive = false) =>
        BackupExporter.ToBytes(BackupExporter.Build(Document, Now, includeArchive ? Archive.All() : null));

    /// <summary>Read a backup file and work out what Merge or Replace would do. Nothing changes.</summary>
    public ImportPreview PreviewImport(ReadOnlySpan<byte> file, bool merge)
    {
        var read = BackupReader.Default.Read(file);
        if (!read.IsOk) return new ImportPreview(read, null);
        var held = Archive.Count();
        var plan = merge
            ? BackupMerger.PlanMerge(Document, read.Document!, MergeMode.Import, held)
            : BackupMerger.PlanReplace(Document, read.Document!, held);
        return new ImportPreview(read, plan);
    }

    /// <summary>
    /// Apply an import. Open tabs of a Space the plan removes are archived first and then closed,
    /// exactly as when a Space is deleted (F3 requirement 8). Can be undone for
    /// <see cref="ImportUndoLifetime"/>: the Undo takes back what the import did and nothing else, so
    /// whatever was changed after it stays, and the tabs it closed open again.
    /// </summary>
    public async Task<UndoEntry> ApplyImportAsync(ImportPlan plan, CancellationToken cancellationToken = default)
    {
        var changes = ImportChanges.Between(Document, plan.Document);
        var applied = await ApplyPlanAsync(plan, cancellationToken).ConfigureAwait(false);
        return Undo.Push(plan.IsMerge ? "Import (Merge)" : "Import (Replace)", async () =>
        {
            Store.Update(changes.Revert);
            // A tab goes back only to a Space that is back; one whose Space stays gone stays in the archive.
            var document = Document;
            var reopen = applied.Closed.Where(c => document.Space(c.Tab.SpaceId) is not null).ToList();
            var waiting = applied.Waiting.Where(w => document.Space(w.Tab.SpaceId) is not null).ToList();
            Archive.RemoveRange(applied.AddedToArchive.Select(e => e.Id)
                .Concat(reopen.Select(c => c.EntryId))
                .Concat(waiting.Select(w => w.EntryId)));
            lock (_gate)
            {
                _dormant.AddRange(waiting.Select(w => w.Tab));
                SaveDeviceStateLocked();
            }
            foreach (var (tab, _) in reopen)
            {
                if (Document.Space(tab.SpaceId) is not { } restored) continue;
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
        }, ImportUndoLifetime);
    }

    /// <summary>
    /// Apply what a paired extension sent, merged (E6). The same as an import, but it is not the
    /// user's action, so it leaves no Undo entry.
    /// </summary>
    public Task ApplyPairedSyncAsync(ImportPlan plan, CancellationToken cancellationToken = default) => ApplyPlanAsync(plan, cancellationToken);

    /// <summary>What applying a plan did outside the document, so that an Undo can take it back.</summary>
    /// <param name="AddedToArchive">Archive entries that came from the file.</param>
    /// <param name="Closed">Open tabs of removed Spaces, archived and closed, with their archive entry.</param>
    /// <param name="Waiting">Tabs that waited for a removed Space, taken out and archived, with their archive entry.</param>
    private sealed record AppliedPlan(
        IReadOnlyList<ArchiveEntry> AddedToArchive, IReadOnlyList<(LiveTab Tab, string EntryId)> Closed, IReadOnlyList<(DormantTab Tab, string EntryId)> Waiting);

    private async Task<AppliedPlan> ApplyPlanAsync(ImportPlan plan, CancellationToken cancellationToken)
    {
        var closed = new List<(LiveTab Tab, string EntryId)>();
        var waitingClosed = new List<(DormantTab Tab, string EntryId)>();
        foreach (var space in plan.DeletedSpaces)
        {
            foreach (var tab in TabsOfSpace(space.Id))
            {
                var entryId = await ArchiveAndCloseAsync(tab, ArchiveReason.SpaceDeleted, cancellationToken).ConfigureAwait(false);
                if (entryId is not null) closed.Add((tab, entryId));
            }
            List<DormantTab> waiting;
            lock (_gate)
            {
                waiting = _dormant.Where(d => d.SpaceId == space.Id && !d.IsMiniWindow).ToList();
                foreach (var d in waiting) _dormant.Remove(d);
            }
            var entries = waiting.Select(d => (Tab: d, Entry: new ArchiveEntry
            {
                Id = LifeboatJson.NewId(), Title = d.Title, Url = d.Url, SpaceId = space.Id, SpaceName = space.Name, Browser = d.Browser,
                ClosedAt = LifeboatJson.Stamp(Now), Reason = ArchiveReason.SpaceDeleted,
            })).ToList();
            Archive.AddRange(entries.Select(e => e.Entry));
            waitingClosed.AddRange(entries.Select(e => (e.Tab, e.Entry.Id)));
        }
        var addedToArchive = plan.ArchiveToAdd.Where(e => Archive.Get(e.Id) is null).ToList();
        Archive.AddRange(addedToArchive);
        Store.Replace(plan.Document);
        RaiseChanged();
        return new AppliedPlan(addedToArchive, closed, waitingClosed);
    }

    // ---- Settings and modules ----

    public Settings Settings => Document.Settings;

    /// <summary>Change settings. A key that is set counts as changed on this device from then on.</summary>
    public void UpdateSettings(Action<Settings> change) => Store.Update(editor => change(editor.Document.Settings));

    public bool IsModuleEnabled(string module) => Document.Settings.IsModuleEnabled(module);

    /// <summary>Switch a feature off or on (constitution principle 13). A feature that is off does nothing and shows nothing.</summary>
    public void SetModuleEnabled(string module, bool enabled) =>
        Store.Update(editor => editor.Document.Settings.SetModuleEnabled(module, enabled));

    /// <summary>Choose another home browser for a Space, for example when its own is not on this device.</summary>
    public void SetSpaceHome(string spaceId, string browserId, string? profile = null, string? profileName = null)
    {
        var offersProfiles = Driver(browserId)?.Descriptor.Capabilities.Profiles ?? !new BrowserId(browserId).IsSafari;
        Store.Update(editor => SpaceEditing.SetHome(editor, spaceId, browserId, offersProfiles ? profile : null, offersProfiles ? profileName : null));
    }
}
