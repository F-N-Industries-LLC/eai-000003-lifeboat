using Lifeboat.Core.Model;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Session;

/// <summary>A Space as the switcher at the foot of the sidebar shows it.</summary>
/// <param name="Number">1 for the first Space; the "Space 1 to 9" shortcuts go by it.</param>
/// <param name="WaitingTabCount">Tabs that were open when the Space's browser quit and reopen when the Space is entered.</param>
public sealed record SpaceTile(
    string Id, string Name, string Color, string? Icon, int Number, bool IsActive, int OpenTabCount, int WaitingTabCount,
    string HomeBrowser, string? ProfileName);

/// <summary>An open tab as a sidebar row.</summary>
/// <param name="IsActive">The tab showing in its window.</param>
/// <param name="IsCurrent">The one tab the user is looking at: the sidebar marks it.</param>
public sealed record SidebarTab(
    TabRef Ref, string Title, string Url, BrowserId Browser, bool IsActive, bool IsCurrent, bool IsLoading, bool IsAudible, bool IsMuted,
    DateTimeOffset LastViewed);

/// <summary>A favorite, a pinned item, a split pair or a folder as a sidebar row.</summary>
/// <param name="Title">What to show: the custom name when there is one, else the page's title.</param>
/// <param name="Depth">0 at the top level of its zone, 1 inside one folder, and so on.</param>
/// <param name="IsOpen">True when the item has a tab. A closed item is shown dimmed.</param>
/// <param name="HasMovedAway">True when its tab shows another page than the pinned one: show the return control.</param>
/// <param name="Tab">Its tab when open.</param>
/// <param name="Children">A folder's contents, in order. Empty for anything else. Given even when collapsed; the UI hides them.</param>
public sealed record SidebarItem(
    string Id, ItemKind Kind, string Title, bool HasCustomTitle, string? Url, string? SecondUrl, string? Icon, int Depth, bool IsCollapsed,
    bool IsOpen, bool IsActive, bool IsCurrent, bool HasMovedAway, SidebarTab? Tab, IReadOnlyList<SidebarItem> Children)
{
    public bool IsFolder => Kind == ItemKind.Folder;

    /// <summary>This row and everything under it, top to bottom, skipping the contents of collapsed folders.</summary>
    /// <remarks>A collapsed folder still shows the item whose tab is active, right under it (X5 item 9).</remarks>
    public IEnumerable<SidebarItem> VisibleRows()
    {
        yield return this;
        if (IsCollapsed)
        {
            foreach (var active in ActiveInside()) yield return active with { Depth = Depth + 1 };
            yield break;
        }
        foreach (var child in Children)
        foreach (var row in child.VisibleRows())
            yield return row;
    }

    /// <summary>The items under this folder, at any depth, whose tab is the one in front in its window.</summary>
    public IEnumerable<SidebarItem> ActiveInside()
    {
        foreach (var child in Children)
        {
            if (child.IsFolder)
            {
                foreach (var deeper in child.ActiveInside()) yield return deeper;
            }
            else if (child.IsOpen && (child.IsCurrent || child.IsActive)) yield return child;
        }
    }

    /// <summary>Every page under this folder, at any depth, top to bottom: what the hover preview of a collapsed folder lists (X5 item 3).</summary>
    public IEnumerable<SidebarItem> PagesInside()
    {
        foreach (var child in Children)
        {
            if (!child.IsFolder) yield return child;
            else
                foreach (var deeper in child.PagesInside()) yield return deeper;
        }
    }
}

/// <summary>
/// Everything the sidebar draws for one Space, ready to bind: three zones from the top, the Space
/// switcher, and at most one problem with its fixing action.
/// </summary>
/// <param name="SpaceId">The Space shown, or null when there are no Spaces yet.</param>
/// <param name="Favorites">The icon grid: at most 12, shared by all Spaces.</param>
/// <param name="FavoritesOverflow">Favorites beyond the 12 the grid holds (a file written elsewhere may carry more). Shown in a "more" row, never hidden.</param>
/// <param name="Pinned">The Space's pinned items and folders, as a tree.</param>
/// <param name="Open">The Space's open tabs that are not the tab of any item, in browser order.</param>
/// <param name="CanClear">True when Clear would close something.</param>
/// <param name="Problem">One sentence when the Space cannot open pages or see tabs, else null.</param>
/// <param name="Fix">The one action that fixes <paramref name="Problem"/>.</param>
/// <param name="Unassigned">Open tabs seen while no Space exists. Empty as soon as there is one.</param>
public sealed record SidebarTree(
    string? SpaceId, IReadOnlyList<SpaceTile> Spaces, IReadOnlyList<SidebarItem> Favorites, IReadOnlyList<SidebarItem> FavoritesOverflow,
    IReadOnlyList<SidebarItem> Pinned, IReadOnlyList<SidebarTab> Open, bool CanClear, string? Problem, FixAction? Fix,
    IReadOnlyList<SidebarTab> Unassigned)
{
    public int OpenTabCount => Open.Count + Favorites.Concat(FavoritesOverflow).Concat(Pinned.SelectMany(p => p.VisibleRows())).Count(i => i.IsOpen);
}

public sealed partial class LifeboatSession
{
    // ---- The render-ready tree (F4) ----

    /// <summary>
    /// What the sidebar shows for a Space (the active one when null). A pure read: cheap enough to
    /// call on every <see cref="Changed"/>, and it stays so with 500 open tabs.
    /// </summary>
    public SidebarTree BuildSidebar(string? spaceId = null)
    {
        var document = Document;
        List<LiveTab> tabs;
        Dictionary<string, LiveTab> byItem;
        List<DormantTab> dormant;
        string? active;
        IReadOnlyList<BrowserConnection> connections;
        var current = CurrentTab?.Ref;
        lock (_gate)
        {
            tabs = _tabs.Values.Where(t => !t.IsMiniWindow).ToList();
            byItem = new Dictionary<string, LiveTab>(_itemTabs.Count, StringComparer.Ordinal);
            foreach (var (itemId, tabRef) in _itemTabs)
                if (_tabs.TryGetValue(tabRef, out var live)) byItem[itemId] = live;
            dormant = _dormant.Where(d => !d.IsMiniWindow).ToList();
            active = _activeSpaceId;
            connections = _connections;
        }
        var shown = document.Space(spaceId ?? active) ?? document.SpacesInOrder().FirstOrDefault();

        SidebarTab Row(LiveTab t) => new(
            t.Ref, t.Title.Length > 0 ? t.Title : t.Url, t.Url, t.Browser, t.IsActive, t.Ref == current, t.IsLoading,
            t.Hints?.Audible ?? false, t.Hints?.Muted ?? false, t.LastViewed);

        var childrenOf = document.Items.Where(i => i.Kind != ItemKind.Favorite)
            .ToLookup(i => (i.SpaceId, i.ParentId));

        SidebarItem ItemRow(Item item, int depth)
        {
            byItem.TryGetValue(item.Id, out var live);
            var movedAway = live is not null && item.Url is not null && !Address.Same(item.Url, live.Url);
            // A page keeps its own latest title while it is open at the pinned address; a custom name always wins.
            var title = !string.IsNullOrEmpty(item.CustomTitle) ? item.CustomTitle
                : live is not null && !movedAway && live.Seen && live.Title.Length > 0 ? live.Title
                : item.Title;
            IReadOnlyList<SidebarItem> children = item.Kind == ItemKind.Folder && depth < 16
                ? childrenOf[(item.SpaceId, item.Id)].OrderBy(i => i.Order).Select(c => ItemRow(c, depth + 1)).ToArray()
                : [];
            return new SidebarItem(
                item.Id, item.Kind, title, !string.IsNullOrEmpty(item.CustomTitle), item.Url, item.SecondUrl, item.Icon, depth,
                item.Collapsed ?? false, live is not null, live?.IsActive ?? false, live is not null && live.Ref == current, movedAway,
                live is null ? null : Row(live), children);
        }

        var favorites = document.Favorites().Select(f => ItemRow(f, 0)).ToList();
        var tiles = document.SpacesInOrder().Select((s, i) => new SpaceTile(
            s.Id, s.Name, s.Color, s.Icon, i + 1, s.Id == shown?.Id,
            tabs.Count(t => t.SpaceId == s.Id), dormant.Count(d => d.SpaceId == s.Id), s.HomeBrowser, s.ProfileName)).ToArray();

        if (shown is null)
        {
            var loose = tabs.OrderBy(t => t.Browser.Value, StringComparer.Ordinal).ThenBy(t => t.Ref.WindowId, NaturalComparer.Instance)
                .ThenBy(t => t.Index).Select(Row).ToArray();
            return new SidebarTree(null, tiles, favorites.Take(SidebarRules.MaxFavorites).ToArray(),
                favorites.Skip(SidebarRules.MaxFavorites).ToArray(), [], [], false, null, null, loose);
        }

        var pinned = childrenOf[(shown.Id, null)].OrderBy(i => i.Order).Select(i => ItemRow(i, 0)).ToArray();
        var open = tabs.Where(t => t.SpaceId == shown.Id && t.ItemId is null)
            .OrderBy(t => t.Browser.Value, StringComparer.Ordinal).ThenBy(t => t.Ref.WindowId, NaturalComparer.Instance).ThenBy(t => t.Index)
            .Select(Row).ToArray();

        string? problem = null;
        FixAction? fix = null;
        var home = connections.FirstOrDefault(c => c.Browser.Value == shown.HomeBrowser);
        bool known;
        lock (_gate) known = _drivers.ContainsKey(shown.HomeBrowser);
        if (!known || home?.Status == ConnectionStatus.NotInstalled)
        {
            problem = $"{home?.Descriptor.DisplayName ?? Guide.DisplayName(shown.HomeBrowser)} is not installed on this PC.";
            fix = new FixAction(FixKind.PickAnotherBrowser, "Pick another browser", SpaceId: shown.Id);
        }
        else if (home is { HasProblem: true })
        {
            problem = home.Message;
            fix = home.Fix;
        }

        return new SidebarTree(shown.Id, tiles, favorites.Take(SidebarRules.MaxFavorites).ToArray(),
            favorites.Skip(SidebarRules.MaxFavorites).ToArray(), pinned, open, open.Any(t => !t.IsActive), problem, fix, []);
    }

    // ---- Items (F4) ----

    /// <summary>
    /// Click a favorite or pinned item: open it if it is closed, or jump to its tab if it is open.
    /// Two clicks in a row open one tab, not two. Returns the tab, or null when the browser could not
    /// say which tab it opened.
    /// </summary>
    public async Task<TabRef?> OpenItemAsync(string itemId, CancellationToken cancellationToken = default)
    {
        TaskCompletionSource<TabRef?> completion;
        Task<TabRef?>? inFlight;
        lock (_gate)
        {
            if (!_opening.TryGetValue(itemId, out inFlight))
            {
                completion = new TaskCompletionSource<TabRef?>(TaskCreationOptions.RunContinuationsAsynchronously);
                _opening[itemId] = completion.Task;
            }
            else completion = null!;
        }
        if (inFlight is not null) return await inFlight.ConfigureAwait(false);
        try
        {
            var result = await OpenItemCoreAsync(itemId, cancellationToken).ConfigureAwait(false);
            completion.TrySetResult(result);
            return result;
        }
        catch (Exception e)
        {
            completion.TrySetException(e);
            _ = completion.Task.Exception;
            throw;
        }
        finally
        {
            lock (_gate) _opening.Remove(itemId);
        }
    }

    private async Task<TabRef?> OpenItemCoreAsync(string itemId, CancellationToken cancellationToken)
    {
        var item = Document.Item(itemId) ?? throw new LifeboatException(LifeboatError.NotFound, "That item no longer exists.");
        if (item.Kind == ItemKind.Folder || item.Url is null) throw new LifeboatException(LifeboatError.InvalidAddress, "A folder has no page to open.");

        if (TabOfItem(itemId) is { } live)
        {
            try
            {
                await FocusTabAsync(live.Ref, cancellationToken).ConfigureAwait(false);
                return live.Ref;
            }
            catch (DriverException e) when (e.Kind is DriverErrorKind.TabNotFound or DriverErrorKind.WindowNotFound)
            {
                // The tab went away without the browser saying so. The item is closed: open it.
                lock (_gate)
                {
                    if (_tabs.Remove(live.Ref, out var gone)) UnlinkLocked(gone);
                }
            }
        }

        var space = item.SpaceId is not null ? Document.Space(item.SpaceId) : ActiveSpace;
        if (space is null)
        {
            // A favorite with no Space to open in: any browser will do.
            var driver = await FirstUsableDriverAsync(cancellationToken).ConfigureAwait(false);
            return await OpenInBrowserCoreAsync(driver, item.Url, null, itemId, activate: true, cancellationToken).ConfigureAwait(false);
        }
        if (item.SpaceId is not null)
        {
            lock (_gate) _activeSpaceId = space.Id;
        }
        var tab = await OpenInSpaceCoreAsync(space, item.Url, itemId, activate: true, cancellationToken).ConfigureAwait(false);
        if (item.Kind == ItemKind.SplitPair && item.SecondUrl is not null)
        {
            var second = await OpenInSpaceCoreAsync(space, item.SecondUrl, itemId: null, activate: false, cancellationToken).ConfigureAwait(false);
            if (tab is { } first && second is { } other && Document.Settings.IsModuleEnabled(Modules.SplitView) &&
                Driver(space.HomeBrowser) is IExtensionFeatures { IsExtensionConnected: true, ExtensionCapabilities.SplitView: true } extension)
            {
                try
                {
                    await extension.CreateSplitAsync(first, other, cancellationToken).ConfigureAwait(false);
                }
                catch (DriverException)
                {
                    // The two pages are open side by side as tabs; only the split itself did not happen.
                }
            }
        }
        RaiseChanged();
        return tab;
    }

    /// <summary>Jump to a tab: it comes to the front and its Space becomes the active one.</summary>
    public async Task FocusTabAsync(TabRef tabRef, CancellationToken cancellationToken = default)
    {
        var driver = Driver(tabRef.Browser) ?? throw new LifeboatException(LifeboatError.NotFound, "That browser is not connected.");
        await driver.FocusAsync(tabRef, cancellationToken).ConfigureAwait(false);
        lock (_gate)
        {
            if (_tabs.TryGetValue(tabRef, out var live))
            {
                _tabs[tabRef] = live with { LastViewed = Now };
                TouchViewOrderLocked(tabRef);
                if (!live.IsMiniWindow && live.SpaceId is not null && live.SpaceId != _activeSpaceId)
                {
                    _activeSpaceId = live.SpaceId;
                    SaveDeviceStateLocked();
                }
            }
        }
        RaiseChanged();
    }

    /// <summary>
    /// Close a tab from the sidebar. An ordinary tab enters the archive. A pinned item's tab at its
    /// own address needs no entry: the item stays, shown as closed.
    /// </summary>
    /// <returns>False when the browser would not close it; it is then still open and nothing was archived.</returns>
    public async Task<bool> CloseTabAsync(TabRef tabRef, CancellationToken cancellationToken = default)
    {
        var live = Tab(tabRef) ?? throw new LifeboatException(LifeboatError.NotFound, "That tab is no longer open.");
        var item = Document.Item(live.ItemId);
        if (item is null || !Address.Same(item.Url, live.Url))
            return await ArchiveAndCloseAsync(live, live.IsMiniWindow ? ArchiveReason.MiniWindow : ArchiveReason.Manual, cancellationToken)
                .ConfigureAwait(false) is not null && Raise();

        var driver = Driver(tabRef.Browser);
        if (driver is null) return false;
        lock (_gate) _closingByUs.Add(tabRef);
        try
        {
            await driver.CloseAsync(tabRef, cancellationToken).ConfigureAwait(false);
        }
        catch (DriverException e) when (e.Kind is not (DriverErrorKind.TabNotFound or DriverErrorKind.WindowNotFound))
        {
            lock (_gate) _closingByUs.Remove(tabRef);
            return false;
        }
        lock (_gate)
        {
            if (_tabs.Remove(tabRef, out var gone))
            {
                UnlinkLocked(gone);
                _closingByUs.Remove(tabRef);
            }
            SaveDeviceStateLocked();
        }
        if (live.Seen && live.Title.Length > 0 && live.Title != item.Title)
            Store.Update(editor => ItemEditing.SetSeenTitle(editor, item.Id, live.Title));
        return Raise();

        bool Raise()
        {
            RaiseChanged();
            return true;
        }
    }

    /// <summary>True when the item's tab shows another page than the pinned one.</summary>
    public bool HasMovedAway(string itemId) =>
        TabOfItem(itemId) is { } live && Document.Item(itemId) is { Url: not null } item && !Address.Same(item.Url, live.Url);

    /// <summary>The return control: load the pinned address in the item's tab again (F4 requirement 3).</summary>
    public async Task ReturnToPinnedAddressAsync(string itemId, CancellationToken cancellationToken = default)
    {
        var item = Document.Item(itemId) ?? throw new LifeboatException(LifeboatError.NotFound, "That item no longer exists.");
        var live = TabOfItem(itemId) ?? throw new LifeboatException(LifeboatError.NotFound, "That item is not open.");
        var uri = Address.ToUri(item.Url) ?? throw new LifeboatException(LifeboatError.InvalidAddress, "The item has no address.");
        var driver = Driver(live.Browser) ?? throw new LifeboatException(LifeboatError.NotFound, "That browser is not connected.");
        await driver.NavigateAsync(live.Ref, uri, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>Make the page the item's tab shows now its pinned address.</summary>
    public void PinCurrentAddress(string itemId)
    {
        var live = TabOfItem(itemId) ?? throw new LifeboatException(LifeboatError.NotFound, "That item is not open.");
        Store.Update(editor =>
        {
            ItemEditing.SetAddress(editor, itemId, live.Url);
            ItemEditing.SetSeenTitle(editor, itemId, live.Title);
        });
    }

    /// <summary>
    /// Drag an open tab above the divider (or onto a folder): it becomes a pinned item of its Space
    /// and stays open as that item's tab. Clear no longer removes it.
    /// </summary>
    /// <param name="parentId">The folder to file it into, or null for the top level.</param>
    /// <param name="index">Position among its siblings from 0, or null for the end.</param>
    public Item PinTab(TabRef tabRef, string? parentId = null, int? index = null)
    {
        var live = Tab(tabRef) ?? throw new LifeboatException(LifeboatError.NotFound, "That tab is no longer open.");
        if (live.ItemId is not null && Document.Item(live.ItemId) is { } existing)
        {
            if (existing.Kind == ItemKind.Favorite)
                Store.Update(editor => ItemEditing.ChangeZone(editor, existing.Id, toFavorites: false, live.SpaceId ?? ActiveSpaceId, parentId, index));
            else Store.Update(editor => ItemEditing.Move(editor, existing.Id, existing.SpaceId, parentId, index));
            return Document.Item(existing.Id)!;
        }
        var spaceId = live.SpaceId ?? ActiveSpaceId ?? throw new LifeboatException(LifeboatError.NotFound, "Create a Space first: a pinned item belongs to one.");
        var item = Store.Update(editor => ItemEditing.AddPin(editor, spaceId, live.Url, live.Title, parentId, index));
        LinkLocked(tabRef, item.Id, spaceId);
        RaiseChanged();
        return item;
    }

    /// <summary>File an open tab into a folder: the same as pinning it there.</summary>
    public Item FileTab(TabRef tabRef, string folderId, int? index = null) => PinTab(tabRef, folderId, index);

    /// <summary>Make an open tab a favorite. Throws <see cref="EditException"/> with FavoritesFull when the grid holds 12.</summary>
    public Item FavoriteTab(TabRef tabRef, int? index = null)
    {
        var live = Tab(tabRef) ?? throw new LifeboatException(LifeboatError.NotFound, "That tab is no longer open.");
        if (live.ItemId is not null && Document.Item(live.ItemId) is { } existing)
        {
            Store.Update(editor => ItemEditing.ChangeZone(editor, existing.Id, toFavorites: true, index: index));
            return Document.Item(existing.Id)!;
        }
        var item = Store.Update(editor => ItemEditing.AddFavorite(editor, live.Url, live.Title, index));
        LinkLocked(tabRef, item.Id, live.SpaceId);
        RaiseChanged();
        return item;
    }

    private void LinkLocked(TabRef tabRef, string itemId, string? spaceId)
    {
        lock (_gate)
        {
            if (_tabs.TryGetValue(tabRef, out var current) && !_itemTabs.ContainsKey(itemId))
            {
                if (current.ItemId is not null) _itemTabs.Remove(current.ItemId);
                _tabs[tabRef] = current with { ItemId = itemId, SpaceId = current.SpaceId ?? spaceId };
                _itemTabs[itemId] = tabRef;
            }
            SaveDeviceStateLocked();
        }
    }

    /// <summary>
    /// Drag a pinned item or favorite below the divider: the item is removed and its tab, if it has
    /// one, stays open as an ordinary tab. Can be undone.
    /// </summary>
    public UndoEntry UnpinItem(string itemId)
    {
        var item = Document.Item(itemId) ?? throw new LifeboatException(LifeboatError.NotFound, "That item no longer exists.");
        if (item.Kind == ItemKind.Folder) throw new EditException(EditError.InvalidMove, "A folder cannot be unpinned; delete it or move its items out.");
        return RemoveItems(itemId, $"“{item.DisplayTitle}” unpinned");
    }

    /// <summary>
    /// Delete an item. A folder's contents move up to where it was (X5 item 10); use
    /// <see cref="DeleteFolderAndItems"/> to delete them with it. No tab is closed: the tab of a
    /// deleted item stays open as an ordinary tab. Can be undone.
    /// </summary>
    public UndoEntry DeleteItem(string itemId)
    {
        var item = Document.Item(itemId) ?? throw new LifeboatException(LifeboatError.NotFound, "That item no longer exists.");
        if (item.Kind == ItemKind.Folder && Document.Children(item.SpaceId!, item.Id).Any()) return DissolveFolder(item);
        return RemoveItems(itemId, $"“{item.DisplayTitle}” deleted");
    }

    private UndoEntry RemoveItems(string itemId, string label)
    {
        Dictionary<string, TabRef> links;
        lock (_gate) links = new Dictionary<string, TabRef>(_itemTabs);
        var removed = Store.Update(editor => ItemEditing.Delete(editor, itemId));
        return Undo.Push(label, () =>
        {
            Store.Update(editor => Restoring.Restore(editor, removed));
            foreach (var gone in removed.Items)
                if (links.TryGetValue(gone.Id, out var tabRef) && Document.Item(gone.Id) is not null)
                    LinkLocked(tabRef, gone.Id, gone.SpaceId);
            RaiseChanged();
            return Task.CompletedTask;
        });
    }

    /// <summary>
    /// Move an item: reorder it, file it into a folder, take it out, or move it to another Space. Its
    /// tab, if it has one, goes to the new Space with it.
    /// </summary>
    public void MoveItem(string itemId, string? spaceId, string? parentId, int? index)
    {
        Store.Update(editor => ItemEditing.Move(editor, itemId, spaceId, parentId, index));
        FollowItemsLocked();
    }

    /// <summary>Turn a pinned item into a favorite.</summary>
    public void MakeFavorite(string itemId, int? index = null) =>
        Store.Update(editor => ItemEditing.ChangeZone(editor, itemId, toFavorites: true, index: index));

    /// <summary>Turn a favorite into a pinned item of a Space.</summary>
    public void MakePinned(string itemId, string spaceId, string? parentId = null, int? index = null)
    {
        Store.Update(editor => ItemEditing.ChangeZone(editor, itemId, toFavorites: false, spaceId, parentId, index));
        FollowItemsLocked();
    }

    /// <summary>The tab of a pinned item belongs to the item's Space.</summary>
    private void FollowItemsLocked()
    {
        var document = Document;
        var changed = false;
        lock (_gate)
        {
            foreach (var (itemId, tabRef) in _itemTabs)
            {
                if (document.Item(itemId) is not { SpaceId: { } spaceId } || !_tabs.TryGetValue(tabRef, out var live) || live.SpaceId == spaceId) continue;
                _tabs[tabRef] = live with { SpaceId = spaceId };
                changed = true;
            }
            if (changed) SaveDeviceStateLocked();
        }
        if (changed) RaiseChanged();
    }

    /// <summary>
    /// Clear: archive and close every open tab of the Space that is not pinned and is not the tab
    /// showing in its window (F4 requirement 8). Each entry is written before its tab is closed, and
    /// removed again if the close fails. Returns the Undo entry, or null when nothing was closed.
    /// </summary>
    public async Task<UndoEntry?> ClearAsync(string? spaceId = null, CancellationToken cancellationToken = default)
    {
        var space = Document.Space(spaceId ?? ActiveSpaceId);
        if (space is null) return null;
        var tabs = TabsOfSpace(space.Id).Where(t => t.ItemId is null && !t.IsActive).ToList();
        var closed = new List<(LiveTab Tab, string EntryId)>();
        foreach (var tab in tabs)
        {
            var entryId = await ArchiveAndCloseAsync(tab, ArchiveReason.Clear, cancellationToken).ConfigureAwait(false);
            if (entryId is not null) closed.Add((tab, entryId));
        }
        if (closed.Count == 0) return null;
        RaiseChanged();
        return Undo.Push(closed.Count == 1 ? "1 tab cleared" : $"{closed.Count} tabs cleared", async () =>
        {
            var target = Document.Space(space.Id);
            if (target is null) return;
            foreach (var (tab, entryId) in closed)
            {
                try
                {
                    await OpenInSpaceCoreAsync(target, tab.Url, itemId: null, activate: false, CancellationToken.None).ConfigureAwait(false);
                    Archive.Remove(entryId);
                }
                catch (Exception e) when (e is DriverException or LifeboatException)
                {
                    // It stays in the archive, where it can be restored later.
                }
            }
            RaiseChanged();
        });
    }

    // ---- Windows, for the docked sidebar ----

    /// <summary>The browser window that shows a Space, or null when it has none open.</summary>
    public WindowRef? WindowOfSpace(string? spaceId)
    {
        var space = Document.Space(spaceId);
        if (space is null) return null;
        lock (_gate) return FindWindowForSpaceLocked(space, anyProfile: true);
    }

    /// <summary>Where a window is and whether it is in front, as last reported.</summary>
    public WindowState? StateOfWindow(WindowRef window)
    {
        lock (_gate) return _frames.GetValueOrDefault(window);
    }

    /// <summary>The Space a window belongs to, or null.</summary>
    public string? SpaceOfWindow(WindowRef window)
    {
        var document = Document;
        lock (_gate) return WindowSpaceLocked(window, document);
    }
}

public enum DockSide { Left, Right }

/// <summary>Where the docked sidebar goes (F4 requirement 10). Pure arithmetic, so that it is the same on every platform.</summary>
public static class SidebarDocking
{
    public const double DefaultWidth = 280;

    /// <summary>The side a "sidebarMode" setting names, or null for a floating sidebar.</summary>
    public static DockSide? SideOf(string sidebarMode) => sidebarMode switch
    {
        "dockedLeft" => DockSide.Left,
        "dockedRight" => DockSide.Right,
        _ => null,
    };

    /// <summary>
    /// The sidebar's frame beside a browser window: outside the chosen edge, as tall as the window.
    /// When a screen is given and there is no room outside that edge, the sidebar sits just inside it
    /// instead, so it is never off screen.
    /// </summary>
    public static WindowFrame Compute(WindowFrame browser, DockSide side, double width = DefaultWidth, WindowFrame? screen = null)
    {
        var x = side == DockSide.Left ? browser.X - width : browser.X + browser.Width;
        if (screen is { } bounds)
        {
            if (side == DockSide.Left && x < bounds.X) x = browser.X;
            if (side == DockSide.Right && x + width > bounds.X + bounds.Width) x = browser.X + browser.Width - width;
        }
        return new WindowFrame(x, browser.Y, width, browser.Height);
    }
}

/// <summary>
/// Keeps the docked sidebar attached to the active Space's browser window: whenever that window
/// moves, resizes, is minimised or gives way to another, <see cref="FrameChanged"/> says where the
/// sidebar belongs now (null: hide it, there is no window to dock to).
/// </summary>
public sealed class SidebarDockController : IDisposable
{
    private readonly LifeboatSession _session;
    private readonly Lock _lock = new();
    private WindowFrame? _frame;
    private bool _started;

    public SidebarDockController(LifeboatSession session, double width = SidebarDocking.DefaultWidth, WindowFrame? screen = null)
    {
        _session = session;
        Width = width;
        Screen = screen;
        session.WindowsChanged += Recompute;
        session.Changed += Recompute;
        Recompute();
        _started = true;
    }

    public double Width { get; set; }
    /// <summary>The work area of the screen, when the shell knows it.</summary>
    public WindowFrame? Screen { get; set; }

    /// <summary>The side from settings, or null while the sidebar floats.</summary>
    public DockSide? Side => SidebarDocking.SideOf(_session.Document.Settings.SidebarMode);

    /// <summary>The window the sidebar is docked to now.</summary>
    public WindowRef? Target { get; private set; }

    /// <summary>Where the sidebar belongs now. Null while it floats or has no window to dock to.</summary>
    public WindowFrame? Frame
    {
        get { lock (_lock) return _frame; }
    }

    /// <summary>Raised with the new frame whenever it changes. May be raised on any thread.</summary>
    public event Action<WindowFrame?>? FrameChanged;

    /// <summary>Work the frame out again, for example after <see cref="Width"/> or the screen changed.</summary>
    public void Recompute()
    {
        WindowFrame? next = null;
        WindowRef? target = null;
        if (Side is { } side && _session.WindowOfSpace(_session.ActiveSpaceId) is { } window &&
            _session.StateOfWindow(window) is { Frame: { } browserFrame, IsMinimized: false })
        {
            target = window;
            next = SidebarDocking.Compute(browserFrame, side, Width, Screen);
        }
        bool changed;
        lock (_lock)
        {
            changed = next != _frame;
            _frame = next;
            Target = target;
        }
        if (changed && _started) FrameChanged?.Invoke(next);
    }

    public void Dispose()
    {
        _session.WindowsChanged -= Recompute;
        _session.Changed -= Recompute;
    }
}
