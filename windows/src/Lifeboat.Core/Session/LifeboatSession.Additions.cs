using System.Text.Json.Serialization;
using Lifeboat.Core.Archive;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Session;

// The additions of build document section X that live in the session: opening a page somewhere
// else (X3), lifeboat:// links (X4), the sidebar comforts that are logic (X5), and the PrismArc
// ideas (X9): recent tabs, several tabs at once, hand-off tabs, moving within a Space, the guide.

/// <summary>Where "Open With" can send a page (X3).</summary>
public enum OpenWithKind { MiniWindow, Browser, Profile }

/// <summary>One choice of the Open With list: the mini window, a connected browser, or one profile of a Chromium browser.</summary>
/// <param name="Browser">The browser id, or null for the mini window.</param>
/// <param name="Profile">The profile directory, for a profile choice.</param>
/// <param name="Title">What the list shows, for example "Open in Microsoft Edge, profile Work".</param>
public sealed record OpenWithChoice(OpenWithKind Kind, string? Browser, string? Profile, string Title);

/// <summary>Where a page-opened or outside link comes from (X8).</summary>
public enum LinkOrigin
{
    /// <summary>Another app handed the link over. The fallback applies when no rule matches.</summary>
    OtherApp,
    /// <summary>A page opened it inside the browser. Only a matching rule moves it; with none it stays where it opened.</summary>
    Page,
}

/// <summary>The steps of the first-run guide (X9 item 7), in the order the checklist shows them.</summary>
public enum GuideStep { MakeSpace, PinTab, OpenCommandBar, ImportFromArc }

/// <summary>One line of the guide's checklist.</summary>
public sealed record GuideLine(GuideStep Step, string Title, string Hint, bool IsDone);

/// <summary>The guide as the sidebar shows it.</summary>
/// <param name="IsVisible">False once dismissed, or when the feature is switched off. Reopened from settings.</param>
public sealed record GuideProgress(IReadOnlyList<GuideLine> Lines, bool IsVisible, bool IsDismissed)
{
    public int Done => Lines.Count(l => l.IsDone);
    public bool IsComplete => Done == Lines.Count;
    public string Summary => $"{Done} of {Lines.Count} done";
}

/// <summary>What the guide remembers on this device. Part of device.json, never of the shared data file.</summary>
public sealed class GuideState
{
    [JsonPropertyName("dismissed")] public bool Dismissed { get; set; }
    /// <summary>Steps that were done once. A step stays ticked even if what ticked it is later undone.</summary>
    [JsonPropertyName("done")] public List<string> Done { get; set; } = [];
}

/// <summary>What a bulk action on several tabs did (X9 item 3).</summary>
/// <param name="Count">How many tabs it acted on.</param>
/// <param name="Undo">The one entry that reverses all of it, or null when nothing was done.</param>
public sealed record BulkOutcome(int Count, UndoEntry? Undo);

public sealed partial class LifeboatSession
{
    // ---- X3: open in another browser ----

    /// <summary>
    /// The Open With choices now: the mini window (when it is on), then every connected browser that
    /// is installed, and under a Chromium browser with more than one profile, each profile.
    /// </summary>
    public IReadOnlyList<OpenWithChoice> OpenWithChoices()
    {
        var settings = Document.Settings;
        var choices = new List<OpenWithChoice>();
        if (!settings.IsModuleEnabled(Modules.OpenInBrowser)) return choices;
        if (settings.MiniWindowEnabled && settings.IsModuleEnabled(Modules.MiniWindow))
            choices.Add(new OpenWithChoice(OpenWithKind.MiniWindow, null, null, "Open in a mini window"));
        foreach (var connection in Connections)
        {
            if (!connection.IsChosen || connection.Status == ConnectionStatus.NotInstalled) continue;
            var name = connection.Descriptor.DisplayName;
            choices.Add(new OpenWithChoice(OpenWithKind.Browser, connection.Descriptor.Id.Value, null, $"Open in {name}"));
            if (!connection.Descriptor.Capabilities.Profiles || connection.Profiles.Count < 2) continue;
            foreach (var profile in connection.Profiles)
                choices.Add(new OpenWithChoice(OpenWithKind.Profile, connection.Descriptor.Id.Value, profile.Directory, $"Open in {name}, profile {profile.Name}"));
        }
        return choices;
    }

    /// <summary>
    /// Open an address where the user chose (X3). It goes straight there: routing rules are not asked.
    /// The page it came from stays as it is.
    /// </summary>
    public Task<LinkOutcome> OpenWithAsync(string url, OpenWithChoice choice, CancellationToken cancellationToken = default)
    {
        if (!Address.IsWeb(url)) throw new LifeboatException(LifeboatError.InvalidAddress, $"“{url}” is not a web address.");
        var decision = choice.Kind switch
        {
            OpenWithKind.MiniWindow => new RouteDecision(null, RouteKind.MiniWindow, null),
            OpenWithKind.Profile when choice.Browser is not null && choice.Profile is not null =>
                new RouteDecision(null, RouteKind.Profile, $"{choice.Browser}:{choice.Profile}"),
            _ => new RouteDecision(null, RouteKind.Browser, choice.Browser),
        };
        return FollowAsync(decision, url, cancellationToken);
    }

    /// <summary>Open an archive entry somewhere else. The entry stays in the archive: nothing was restored to its Space.</summary>
    public Task<LinkOutcome> OpenArchiveEntryWithAsync(string entryId, OpenWithChoice choice, CancellationToken cancellationToken = default)
    {
        var entry = Archive.Get(entryId) ?? throw new LifeboatException(LifeboatError.NotFound, "That archive entry no longer exists.");
        return OpenWithAsync(entry.Url, choice, cancellationToken);
    }

    // ---- X8: links a page opens ----

    /// <summary>
    /// A link with its origin. From another app it is <see cref="OpenLinkAsync(string, SourceApp?, CancellationToken)"/>.
    /// From a page it is moved only when a rule matches; with no match nothing is opened and null is
    /// returned, because the tab stays where the page opened it (shared/schema/README.md, routing rule 8).
    /// </summary>
    public async Task<LinkOutcome?> OpenLinkAsync(string url, SourceApp? source, LinkOrigin origin, CancellationToken cancellationToken = default)
    {
        if (origin == LinkOrigin.OtherApp) return await OpenLinkAsync(url, source, cancellationToken).ConfigureAwait(false);
        if (!Address.IsWeb(url)) throw new LifeboatException(LifeboatError.InvalidAddress, $"“{url}” is not a web address.");
        var document = Document;
        if (!document.Settings.IsModuleEnabled(Modules.Routing)) return null;
        var decision = Router.Route(url, source, document);
        return decision.IsFallback ? null : await FollowAsync(decision, url, cancellationToken).ConfigureAwait(false);
    }

    // ---- X4: lifeboat:// links ----

    /// <summary>
    /// Open an address exactly where a <c>lifeboat://open</c> link says: the mini window, a named
    /// browser and profile, or a Space. Routing rules are not asked. The caller has already checked
    /// the link against the allow-list (<see cref="Links.LifeboatLink"/>).
    /// </summary>
    /// <exception cref="LifeboatException"><see cref="LifeboatError.NotFound"/> when a profile is named that the browser does not list:
    /// a Chromium browser handed an unknown profile directory would create it, so nothing is opened.</exception>
    public async Task<LinkOutcome> OpenDirectAsync(string url, string? spaceId, string? browser, string? profile, bool mini, CancellationToken cancellationToken = default)
    {
        if (!Address.IsWeb(url)) throw new LifeboatException(LifeboatError.InvalidAddress, $"“{url}” is not a web address.");
        if (!mini && browser is not null && profile is not null && Driver(browser) is { } named && named.Descriptor.Capabilities.Profiles)
        {
            IReadOnlyList<BrowserProfile> profiles;
            try
            {
                profiles = await named.GetProfilesAsync(cancellationToken).ConfigureAwait(false);
            }
            catch (DriverException)
            {
                profiles = [];
            }
            if (!Links.LifeboatLinks.IsListedProfile(profiles, profile))
                throw new LifeboatException(LifeboatError.NotFound, $"{named.Descriptor.DisplayName} has no profile “{profile}”, so nothing was opened.");
        }
        RouteDecision decision;
        if (mini) decision = new RouteDecision(null, RouteKind.MiniWindow, null);
        else if (browser is not null) decision = profile is null ? new RouteDecision(null, RouteKind.Browser, browser) : new RouteDecision(null, RouteKind.Profile, $"{browser}:{profile}");
        else if (spaceId is not null) decision = new RouteDecision(null, RouteKind.Space, spaceId);
        else decision = new RouteDecision(null, RouteKind.ActiveSpace, null);
        return await FollowAsync(decision, url, cancellationToken).ConfigureAwait(false);
    }

    // ---- X5 item 10: deleting a folder ----

    /// <summary>
    /// Delete a folder together with everything in it. One Undo brings all of it back. No tab is
    /// closed: the tabs of deleted items stay open as ordinary tabs.
    /// </summary>
    public UndoEntry DeleteFolderAndItems(string folderId)
    {
        var folder = Document.Item(folderId) ?? throw new LifeboatException(LifeboatError.NotFound, "That item no longer exists.");
        if (folder.Kind != ItemKind.Folder) return DeleteItem(folderId);
        var count = Document.Subtree(folder).Count() - 1;
        return RemoveItems(folderId, count == 0 ? $"“{folder.DisplayTitle}” deleted" : $"“{folder.DisplayTitle}” and its {Plural(count, "item", "items")} deleted");
    }

    /// <summary>Delete a folder and keep what is in it: its contents move up to where the folder was. Can be undone.</summary>
    private UndoEntry DissolveFolder(Item folder)
    {
        var dissolved = Store.Update(editor => ItemEditing.DeleteFolderKeepingContents(editor, folder.Id));
        return Undo.Push($"“{folder.DisplayTitle}” deleted", () =>
        {
            Store.Update(editor => ItemEditing.RestoreFolder(editor, dissolved));
            RaiseChanged();
            return Task.CompletedTask;
        });
    }

    private static string Plural(int count, string one, string many) => count == 1 ? $"1 {one}" : $"{count} {many}";

    // ---- X9 item 1: recently used tabs ----

    /// <summary>
    /// Open tabs in the order they were last looked at, the current one first, from every connected
    /// browser and every Space in one list. Mini windows are left out.
    /// </summary>
    public IReadOnlyList<LiveTab> RecentTabs(int limit = 12)
    {
        var current = CurrentTab;
        lock (_gate)
        {
            var result = new List<LiveTab>();
            if (current is { IsMiniWindow: false }) result.Add(current);
            foreach (var tab in _viewOrder)
            {
                if (result.Count >= limit) break;
                if (_tabs.TryGetValue(tab, out var live) && !live.IsMiniWindow && live.Ref != current?.Ref) result.Add(live);
            }
            return result;
        }
    }

    // ---- X9 item 6: moving within a Space ----

    /// <summary>The open tabs the sidebar shows for a Space, top to bottom: favorites, pinned items (also inside collapsed folders), then open tabs.</summary>
    public IReadOnlyList<TabRef> TabsInSidebarOrder(string? spaceId = null)
    {
        var tree = BuildSidebar(spaceId);
        var result = new List<TabRef>();
        foreach (var favorite in tree.Favorites.Concat(tree.FavoritesOverflow))
            if (favorite.Tab is { } tab) result.Add(tab.Ref);
        var todo = new Stack<SidebarItem>(tree.Pinned.Reverse());
        while (todo.Count > 0)
        {
            var row = todo.Pop();
            if (row.Tab is { } tab) result.Add(tab.Ref);
            for (var i = row.Children.Count - 1; i >= 0; i--) todo.Push(row.Children[i]);
        }
        result.AddRange(tree.Open.Select(t => t.Ref));
        return result;
    }

    /// <summary>
    /// Go to the next (+1) or previous (-1) open tab of the current Space, in sidebar order, coming
    /// round at either end. False when the Space has no other tab to go to.
    /// </summary>
    public async Task<bool> FocusNeighbourTabAsync(int step, CancellationToken cancellationToken = default)
    {
        var tabs = TabsInSidebarOrder();
        if (tabs.Count == 0) return false;
        var current = CurrentTab?.Ref;
        var index = current is { } now ? tabs.ToList().IndexOf(now) : -1;
        if (index >= 0 && tabs.Count == 1) return false;
        var next = index < 0 ? (step > 0 ? 0 : tabs.Count - 1) : ((index + step) % tabs.Count + tabs.Count) % tabs.Count;
        await FocusTabAsync(tabs[next], cancellationToken).ConfigureAwait(false);
        return true;
    }

    // ---- X9 item 3: several tabs at once ----

    /// <summary>Pin several open tabs, in the order given. One Undo unpins the lot; the tabs stay open either way.</summary>
    /// <param name="parentId">The folder to file them into, or null for the top level.</param>
    /// <param name="index">Where the first one goes among its siblings, or null for the end.</param>
    public BulkOutcome PinTabs(IReadOnlyList<TabRef> tabs, string? parentId = null, int? index = null)
    {
        var created = new List<string>();
        var at = index;
        foreach (var tabRef in tabs)
        {
            if (Tab(tabRef) is not { IsMiniWindow: false, ItemId: null }) continue;
            created.Add(PinTab(tabRef, parentId, at).Id);
            if (at is not null) at++;
        }
        if (created.Count == 0) return new BulkOutcome(0, null);
        var undo = Undo.Push($"{Plural(created.Count, "tab", "tabs")} pinned", () =>
        {
            Store.Update(editor =>
            {
                foreach (var id in created)
                    if (editor.Document.Item(id) is not null) ItemEditing.Delete(editor, id);
            });
            RaiseChanged();
            return Task.CompletedTask;
        });
        return new BulkOutcome(created.Count, undo);
    }

    /// <summary>Move several open tabs to another Space, in the order given. One Undo moves them all back.</summary>
    public async Task<BulkOutcome> MoveTabsToSpaceAsync(IReadOnlyList<TabRef> tabs, string spaceId, CancellationToken cancellationToken = default)
    {
        var target = Document.Space(spaceId) ?? throw new LifeboatException(LifeboatError.NotFound, "That Space no longer exists.");
        var moved = new List<(TabRef? Now, string From)>();
        foreach (var tabRef in tabs)
        {
            if (Tab(tabRef) is not { IsMiniWindow: false, SpaceId: { } from } || from == spaceId) continue;
            var now = await MoveTabCoreAsync(tabRef, spaceId, cancellationToken).ConfigureAwait(false);
            moved.Add((now, from));
        }
        if (moved.Count == 0) return new BulkOutcome(0, null);
        var undo = Undo.Push($"{Plural(moved.Count, "tab", "tabs")} moved to {target.Name}", async () =>
        {
            foreach (var (now, from) in moved)
            {
                if (now is not { } tabRef || Tab(tabRef) is null || Document.Space(from) is null) continue;
                try
                {
                    await MoveTabCoreAsync(tabRef, from, CancellationToken.None).ConfigureAwait(false);
                }
                catch (Exception e) when (e is DriverException or LifeboatException)
                {
                    // It stays where it is; the others still go back.
                }
            }
        });
        return new BulkOutcome(moved.Count, undo);
    }

    /// <summary>
    /// Close several tabs, in the order given. Ordinary tabs enter the archive; a pinned item's tab at
    /// its own address just closes. One Undo reopens every one of them where it was.
    /// </summary>
    public async Task<BulkOutcome> CloseTabsAsync(IReadOnlyList<TabRef> tabs, CancellationToken cancellationToken = default)
    {
        var closed = new List<(LiveTab Tab, string? EntryId)>();
        foreach (var tabRef in tabs)
        {
            if (Tab(tabRef) is not { } live) continue;
            var item = Document.Item(live.ItemId);
            if (item is not null && Address.Same(item.Url, live.Url))
            {
                if (await CloseTabAsync(tabRef, cancellationToken).ConfigureAwait(false)) closed.Add((live, null));
                continue;
            }
            var entryId = await ArchiveAndCloseAsync(live, live.IsMiniWindow ? ArchiveReason.MiniWindow : ArchiveReason.Manual, cancellationToken)
                .ConfigureAwait(false);
            if (entryId is not null) closed.Add((live, entryId));
        }
        if (closed.Count == 0) return new BulkOutcome(0, null);
        RaiseChanged();
        var undo = Undo.Push($"{Plural(closed.Count, "tab", "tabs")} closed", () => ReopenAsync(closed));
        return new BulkOutcome(closed.Count, undo);
    }

    /// <summary>Reopen tabs that were archived and closed together, each in its own Space, in their old order.</summary>
    private async Task ReopenAsync(IReadOnlyList<(LiveTab Tab, string? EntryId)> closed)
    {
        foreach (var (tab, entryId) in closed)
        {
            try
            {
                if (entryId is null)
                {
                    if (tab.ItemId is not null && Document.Item(tab.ItemId) is not null && TabOfItem(tab.ItemId) is null)
                        await OpenItemAsync(tab.ItemId, CancellationToken.None).ConfigureAwait(false);
                    continue;
                }
                if (Document.Space(tab.SpaceId) is not { } space) continue;
                await OpenInSpaceCoreAsync(space, tab.Url, itemId: null, activate: false, CancellationToken.None).ConfigureAwait(false);
                Archive.Remove(entryId);
            }
            catch (Exception e) when (e is DriverException or LifeboatException)
            {
                // It stays in the archive, where it can be restored later.
            }
        }
        RaiseChanged();
    }

    // ---- X9 item 4: Clear says what it will do ----

    /// <summary>Clear asks first when it would close more than this many tabs.</summary>
    public const int ClearConfirmationThreshold = 5;

    /// <summary>How many tabs Clear would archive and close in a Space (the active one when null).</summary>
    public int ClearCount(string? spaceId = null) =>
        Document.Space(spaceId ?? ActiveSpaceId) is { } space ? TabsOfSpace(space.Id).Count(t => t.ItemId is null && !t.IsActive) : 0;

    /// <summary>The question Clear asks before it acts on more than a handful of tabs.</summary>
    public static string ClearQuestion(int count, string spaceName) =>
        $"Clear will archive and close {Plural(count, "tab", "tabs")} in {spaceName}. Pinned tabs and the tab you are looking at stay. Undo reopens them.";

    // ---- X9 item 5: leftover hand-off tabs ----

    /// <summary>How long a hand-off tab stays before it is archived and closed.</summary>
    public static readonly TimeSpan HandoffDelay = TimeSpan.FromSeconds(60);

    private readonly Dictionary<TabRef, DateTimeOffset> _handoffSince = [];

    private bool HandoffIsOn(Settings settings) => settings.CloseHandoffTabs && settings.IsModuleEnabled(Modules.AutoArchive);

    /// <summary>Start a tab's minute when it first shows a hand-off address, and forget it when it shows another.</summary>
    private void TrackHandoffLocked(DateTimeOffset now, LifeboatDocument document)
    {
        if (!HandoffIsOn(document.Settings))
        {
            _handoffSince.Clear();
            return;
        }
        var patterns = document.Settings.HandoffPatterns;
        foreach (var gone in _handoffSince.Keys.Where(k => !_tabs.ContainsKey(k)).ToList()) _handoffSince.Remove(gone);
        foreach (var tab in _tabs.Values)
        {
            var matches = !tab.IsMiniWindow && tab.Seen && Handoff.IsHandoffAddress(tab.Url, patterns);
            if (!matches) _handoffSince.Remove(tab.Ref);
            else _handoffSince.TryAdd(tab.Ref, now);
        }
    }

    /// <summary>The moment the next hand-off tab is due, or null when none is waiting. The shell may use it to wake up on time.</summary>
    public DateTimeOffset? NextHandoffDue
    {
        get { lock (_gate) return _handoffSince.Count == 0 ? null : _handoffSince.Values.Min() + HandoffDelay; }
    }

    /// <summary>
    /// Archive and close every tab that has shown a hand-off address for a minute. Left alone: a
    /// pinned item's tab, and the only tab of its window (closing it would close the window).
    /// </summary>
    public async Task<int> RunHandoffCheckAsync(CancellationToken cancellationToken = default)
    {
        var document = Document;
        var now = Now;
        List<LiveTab> due;
        lock (_gate)
        {
            TrackHandoffLocked(now, document);
            due = _handoffSince.Where(p => now - p.Value >= HandoffDelay).Select(p => _tabs[p.Key])
                .Where(t => t.ItemId is null && _tabs.Values.Count(o => o.Window == t.Window) > 1).ToList();
        }
        var count = 0;
        foreach (var tab in due)
        {
            if (await ArchiveAndCloseAsync(tab, ArchiveReason.Auto, cancellationToken).ConfigureAwait(false) is null) continue;
            lock (_gate) _handoffSince.Remove(tab.Ref);
            count++;
        }
        if (count > 0) RaiseChanged();
        return count;
    }

    // ---- X9 item 7: the first-run guide ----

    private GuideState _guide = new();

    /// <summary>The guide's checklist. A step ticks itself when the user does it, and stays ticked.</summary>
    public GuideProgress FirstRunGuide
    {
        get
        {
            var document = Document;
            GuideState state;
            lock (_gate) state = _guide;
            bool Sticky(GuideStep step) => state.Done.Contains(step.ToString());
            var lines = new List<GuideLine>
            {
                new(GuideStep.MakeSpace, "Make a Space", "A Space keeps its own pinned tabs and open tabs. Use New Space at the foot of the sidebar.",
                    Sticky(GuideStep.MakeSpace) || document.Spaces.Count > 0),
                new(GuideStep.PinTab, "Pin a tab", "Drag an open tab above the divider, or use Pin the current tab.",
                    Sticky(GuideStep.PinTab) || document.Items.Any(i => i.Kind is ItemKind.Pin or ItemKind.Favorite)),
                new(GuideStep.OpenCommandBar, "Open the command bar", "One shortcut finds any tab, pinned item or archived page and runs any action.",
                    Sticky(GuideStep.OpenCommandBar)),
            };
            if (document.Settings.IsModuleEnabled(Modules.ArcImport))
                lines.Add(new GuideLine(GuideStep.ImportFromArc, "Import from Arc", "Bring your Spaces, folders, pinned tabs and favorites across. Optional.",
                    Sticky(GuideStep.ImportFromArc)));
            return new GuideProgress(lines, !state.Dismissed && document.Settings.IsModuleEnabled(Modules.Guide), state.Dismissed);
        }
    }

    /// <summary>Tick a step of the guide. The shell calls it when the command bar opens; imports call it themselves.</summary>
    public void NoteGuideStep(GuideStep step)
    {
        lock (_gate)
        {
            if (_guide.Done.Contains(step.ToString())) return;
            _guide = new GuideState { Dismissed = _guide.Dismissed, Done = [.. _guide.Done, step.ToString()] };
            SaveDeviceStateLocked();
        }
        RaiseChanged();
    }

    /// <summary>Hide the guide. It can be brought back from settings.</summary>
    public void DismissGuide() => SetGuideDismissed(true);

    /// <summary>Show the guide again, with whatever is already ticked.</summary>
    public void ReopenGuide() => SetGuideDismissed(false);

    private void SetGuideDismissed(bool dismissed)
    {
        lock (_gate)
        {
            if (_guide.Dismissed == dismissed) return;
            _guide = new GuideState { Dismissed = dismissed, Done = _guide.Done };
            SaveDeviceStateLocked();
        }
        RaiseChanged();
    }
}

/// <summary>
/// Leftover hand-off tabs (X9 item 5): a tab whose only job was to launch another app. Pure pattern
/// matching, the same in all three products. A pattern is "host/path": the host matches itself and
/// its subdomains; in the path "*" stands for anything, and a pattern with no path matches every
/// page of the host. Only http and https pages are ever matched.
/// </summary>
public static class Handoff
{
    /// <summary>The built-in kinds, as settings writes them down.</summary>
    public static IReadOnlyList<(string Name, string Shown)> BuiltIn { get; } = [("Zoom join links", "zoom.us/j/<digits>")];

    public const int MaxPatterns = 50;

    private static bool HostIs(string host, string @base) => host == @base || host.EndsWith("." + @base, StringComparison.Ordinal);

    private static (string Host, string Path, string PathAndQuery)? Parse(string? address)
    {
        if (string.IsNullOrEmpty(address) || !Uri.TryCreate(address, UriKind.Absolute, out var uri)) return null;
        if (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps) return null;
        var host = uri.Host.ToLowerInvariant();
        if (host.StartsWith("www.", StringComparison.Ordinal)) host = host[4..];
        return (host, uri.AbsolutePath, uri.AbsolutePath + uri.Query);
    }

    private static bool IsZoomJoin(string host, string path)
    {
        if (!HostIs(host, "zoom.us") || !path.StartsWith("/j/", StringComparison.Ordinal)) return false;
        var digits = path.AsSpan(3).TrimEnd('/');
        if (digits.Length == 0 || digits.Length != path.Length - 3 && digits.Length != path.Length - 4) return false;
        foreach (var c in digits)
            if (c is < '0' or > '9') return false;
        return true;
    }

    /// <summary>
    /// What a pattern the user typed is saved as: no scheme, no "www.", the host in lowercase. Null
    /// when there is no host to match, or the host is so broad (a bare "*", a single label) that it
    /// would close ordinary tabs.
    /// </summary>
    public static string? Clean(string input)
    {
        var text = input.Trim();
        var scheme = text.IndexOf("://", StringComparison.Ordinal);
        if (scheme > 0 && text[..scheme].All(c => char.IsAsciiLetterOrDigit(c) || c is '+' or '.' or '-')) text = text[(scheme + 3)..];
        var firstSlash = text.IndexOf('/');
        var at = text.IndexOf('@');
        if (at >= 0 && (firstSlash < 0 || at < firstSlash)) text = text[(at + 1)..];
        if (text.Length == 0) return null;
        var slash = text.IndexOf('/');
        var host = (slash < 0 ? text : text[..slash]).ToLowerInvariant();
        if (host.StartsWith("*.", StringComparison.Ordinal)) host = host[2..];
        if (host.StartsWith("www.", StringComparison.Ordinal)) host = host[4..];
        var colon = host.LastIndexOf(':');
        if (colon > 0 && colon < host.Length - 1 && host[(colon + 1)..].All(char.IsAsciiDigit)) host = host[..colon];
        var path = slash < 0 ? "" : text[slash..];
        var hash = path.IndexOf('#');
        if (hash >= 0) path = path[..hash];
        var labels = host.Split('.');
        if (labels.Length < 2 || labels.Any(l => l.Length == 0 || !l.All(c => c is >= 'a' and <= 'z' or >= '0' and <= '9' or '-'))) return null;
        var clean = path is "" or "/" or "/*" ? host : host + path;
        return clean.Length <= 200 ? clean : null;
    }

    /// <summary>The user's patterns as they are saved: cleaned, without repeats, in the order given.</summary>
    public static IReadOnlyList<string> CleanAll(IEnumerable<string> patterns)
    {
        var result = new List<string>();
        foreach (var raw in patterns)
            if (Clean(raw) is { } clean && !result.Contains(clean)) result.Add(clean);
        return result.Take(MaxPatterns).ToArray();
    }

    /// <summary>Whether one saved pattern matches an address.</summary>
    public static bool Matches(string pattern, string? address)
    {
        if (Parse(address) is not var (host, path, rest) || Clean(pattern) is not { } clean) return false;
        var slash = clean.IndexOf('/');
        if (!HostIs(host, slash < 0 ? clean : clean[..slash])) return false;
        if (slash < 0) return true;
        var glob = clean[slash..];
        // A pattern without a query matches the path whatever follows the question mark.
        return Glob(glob, glob.Contains('?') ? rest : path) || Glob(glob.TrimEnd('/'), path.TrimEnd('/'));
    }

    /// <summary>Whether an address is a hand-off page: a built-in kind, or one of the user's patterns.</summary>
    public static bool IsHandoffAddress(string? address, IEnumerable<string>? userPatterns = null)
    {
        if (Parse(address) is not var (host, path, _)) return false;
        if (IsZoomJoin(host, path)) return true;
        return userPatterns is not null && userPatterns.Any(p => Matches(p, address));
    }

    /// <summary>"*" stands for any run of characters; everything else is itself. Linear in the two lengths' product, no backtracking blow-up.</summary>
    private static bool Glob(string pattern, string text)
    {
        int p = 0, t = 0, star = -1, mark = 0;
        while (t < text.Length)
        {
            if (p < pattern.Length && pattern[p] == '*')
            {
                star = p++;
                mark = t;
            }
            else if (p < pattern.Length && pattern[p] == text[t])
            {
                p++;
                t++;
            }
            else if (star >= 0)
            {
                p = star + 1;
                t = ++mark;
            }
            else return false;
        }
        while (p < pattern.Length && pattern[p] == '*') p++;
        return p == pattern.Length;
    }
}
