using System.Collections.ObjectModel;
using Lifeboat.App.Platform;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;

namespace Lifeboat.App.ViewModels;

/// <summary>A Space in the switcher at the foot of the sidebar.</summary>
public sealed class SpaceTileViewModel(SpaceTile tile) : ObservableObject
{
    public SpaceTile Tile { get; private set; } = tile;
    public string Id => Tile.Id;
    public string Name => Tile.Name;
    public string Color => Tile.Color;
    public string Icon => IconText.For(Tile.Icon, Tile.Name);
    public int Number => Tile.Number;
    public bool IsActive => Tile.IsActive;
    public int OpenTabCount => Tile.OpenTabCount;
    public bool HasWaitingTabs => Tile.WaitingTabCount > 0;

    public string AutomationName
    {
        get
        {
            var parts = new List<string> { $"Space {Tile.Name}" };
            if (Tile.IsActive) parts.Add("current");
            parts.Add(Tile.OpenTabCount == 1 ? "1 open tab" : $"{Tile.OpenTabCount} open tabs");
            if (Tile.WaitingTabCount > 0) parts.Add($"{Tile.WaitingTabCount} waiting to reopen");
            return string.Join(", ", parts);
        }
    }

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;

    internal void Update(SpaceTile tile)
    {
        if (tile == Tile) return;
        Tile = tile;
        RaiseAll();
    }
}

/// <summary>A favorite, a pinned item, a pinned split pair or a folder as a sidebar row.</summary>
public sealed class ItemRowViewModel(SidebarItem item, bool boosted = false) : ObservableObject
{
    private bool _isEditing;
    private string _editText = "";
    private bool _boosted = boosted;

    public SidebarItem Item { get; private set; } = item;
    public string Id => Item.Id;
    public ItemKind Kind => Item.Kind;
    public string Title => Item.Title;
    public string? Url => Item.Url;
    public bool IsFolder => Item.IsFolder;
    public bool IsFavorite => Item.Kind == ItemKind.Favorite;
    public bool IsSplitPair => Item.Kind == ItemKind.SplitPair;
    public bool IsCollapsed => Item.IsCollapsed;
    public bool IsExpanded => Item.IsFolder && !Item.IsCollapsed;
    public bool IsOpen => Item.IsOpen;
    /// <summary>A closed item is drawn dimmed.</summary>
    public bool IsClosed => !Item.IsFolder && !Item.IsOpen;
    public bool IsCurrent => Item.IsCurrent;
    /// <summary>Its tab shows another page than the pinned one: the return control is offered (F4 requirement 3).</summary>
    public bool HasMovedAway => Item.HasMovedAway;
    public bool IsAudible => Item.Tab?.IsAudible ?? false;
    public bool IsBoosted => _boosted;
    public TabRef? Tab => Item.Tab?.Ref;
    public int Depth => Item.Depth;
    /// <summary>Left indent in device-independent pixels.</summary>
    public double Indent => Item.Depth * 16.0;
    public string Icon => Item.IsFolder ? (Item.IsCollapsed ? "▸" : "▾") : !string.IsNullOrEmpty(Item.Icon) ? IconText.For(Item.Icon, Item.Title) : IconText.ForSite(Item.Url, Item.Title);
    public string SecondIcon => IconText.ForSite(Item.SecondUrl, Item.Title);
    public string ToolTip => Item.IsFolder ? Item.Title : Item.HasMovedAway && Item.Tab is { } tab ? $"{Item.Title}\nShowing {tab.Url}\nPinned at {Item.Url}" : $"{Item.Title}\n{Item.Url}";

    public bool IsEditing { get => _isEditing; internal set => Set(ref _isEditing, value); }
    public string EditText { get => _editText; set => Set(ref _editText, value); }

    public string AutomationName
    {
        get
        {
            if (Item.IsFolder) return $"{Item.Title}, folder, {(Item.IsCollapsed ? "collapsed" : "expanded")}, level {Item.Depth + 1}";
            var parts = new List<string> { Item.Title, Item.Kind switch { ItemKind.Favorite => "favorite", ItemKind.SplitPair => "pinned split pair", _ => "pinned tab" } };
            parts.Add(Item.IsOpen ? "open" : "closed");
            if (Item.IsCurrent) parts.Add("current tab");
            if (Item.HasMovedAway) parts.Add("showing another page");
            if (IsAudible) parts.Add("playing sound");
            if (Item.Depth > 0) parts.Add($"level {Item.Depth + 1}");
            return string.Join(", ", parts);
        }
    }

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;

    internal void Update(SidebarItem item, bool boosted)
    {
        // The children are not drawn from the row (the list is flat), so a change in them alone is no reason to redraw it.
        var same = Item with { Children = item.Children } == item && boosted == _boosted;
        Item = item;
        _boosted = boosted;
        if (!same) RaiseAll();
    }
}

/// <summary>An open tab as a sidebar row. Two tabs the browser shows side by side are one row with two halves (E3 requirement 2).</summary>
public sealed class TabRowViewModel(SidebarTab tab, string browserName, bool boosted, SidebarTab? partner) : ObservableObject
{
    public SidebarTab Tab { get; private set; } = tab;
    public SidebarTab? Partner { get; private set; } = partner;
    public string BrowserName { get; private set; } = browserName;
    public bool IsBoosted { get; private set; } = boosted;

    private bool _isSelected;

    public TabRef Ref => Tab.Ref;
    public string Key => Tab.Ref.Browser.Value + "\n" + Tab.Ref.Id;
    /// <summary>Part of the selection of several tabs (X9 item 3).</summary>
    public bool IsSelected { get => _isSelected; internal set { if (Set(ref _isSelected, value)) Raise(nameof(AutomationName)); } }
    public string Title => Tab.Title;
    public string Url => Tab.Url;
    public bool IsCurrent => Tab.IsCurrent || (Partner?.IsCurrent ?? false);
    public bool IsActive => Tab.IsActive;
    public bool IsLoading => Tab.IsLoading;
    public bool IsAudible => Tab.IsAudible || (Partner?.IsAudible ?? false);
    public bool IsMuted => Tab.IsMuted;
    public bool IsSplit => Partner is not null;
    public string? PartnerTitle => Partner?.Title;
    public string Icon => IconText.ForSite(Tab.Url, Tab.Title);
    public string PartnerIcon => Partner is null ? "" : IconText.ForSite(Partner.Url, Partner.Title);
    public string ToolTip => Partner is null ? $"{Tab.Title}\n{Tab.Url}" : $"{Tab.Title}\n{Tab.Url}\n\n{Partner.Title}\n{Partner.Url}";

    public string AutomationName
    {
        get
        {
            var parts = new List<string> { Partner is null ? Tab.Title : $"{Tab.Title} beside {Partner.Title}", Partner is null ? "open tab" : "split view" };
            if (IsCurrent) parts.Add("current tab");
            if (IsLoading) parts.Add("loading");
            if (IsAudible) parts.Add(IsMuted ? "muted" : "playing sound");
            if (IsBoosted) parts.Add("boosted site");
            if (IsSelected) parts.Add("selected");
            parts.Add(BrowserName);
            return string.Join(", ", parts);
        }
    }

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;

    internal void Update(SidebarTab tab, string browserName, bool boosted, SidebarTab? partner)
    {
        if (tab == Tab && partner == Partner && boosted == IsBoosted && browserName == BrowserName) return;
        Tab = tab;
        Partner = partner;
        BrowserName = browserName;
        IsBoosted = boosted;
        RaiseAll();
    }
}

/// <summary>Something playing in a tab, with its controls (E5). Shown only while an extension is paired.</summary>
public sealed class MediaRowViewModel(MediaPlayer player) : ObservableObject
{
    public MediaPlayer Player { get; private set; } = player;
    public string Key => Player.Tab.Browser.Value + "\n" + Player.Tab.Id;
    public string Title => Player.Title;
    public string? Artist => Player.Artist;
    public bool HasArtist => !string.IsNullOrEmpty(Player.Artist);
    public bool IsPlaying => Player.Playing;
    public bool IsMuted => Player.Muted;
    public bool HasNext => Player.HasNext;
    public bool HasPrevious => Player.HasPrevious;
    public bool CanPictureInPicture => Player.CanPictureInPicture;
    public string PlayPauseGlyph => Player.Playing ? "⏸" : "▶";
    public string PlayPauseLabel => Player.Playing ? $"Pause {Player.Title}" : $"Play {Player.Title}";
    public string MuteGlyph => Player.Muted ? "🔇" : "🔊";
    public string MuteLabel => Player.Muted ? $"Unmute {Player.Title}" : $"Mute {Player.Title}";
    public string AutomationName => $"{Player.Title}{(HasArtist ? ", " + Player.Artist : "")}, {(Player.Playing ? "playing" : "paused")}{(Player.Muted ? ", muted" : "")}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;

    internal void Update(MediaPlayer player)
    {
        if (player == Player) return;
        Player = player;
        RaiseAll();
    }
}

public enum SidebarZone { Favorites, Pinned, Open, SpaceTile }

public enum DropPosition { Before, After, Into }

/// <summary>What is being dragged: a favorite, pinned item or folder (by id), an open tab, or several selected tabs.</summary>
public sealed record DragPayload(string? ItemId, TabRef? Tab)
{
    /// <summary>Every tab that moves with the dragged one, in sidebar order. Null for a single tab.</summary>
    public IReadOnlyList<TabRef>? Tabs { get; init; }
    public static DragPayload OfItem(string id) => new(id, null);
    public static DragPayload OfTab(TabRef tab) => new(null, tab);
    public static DragPayload OfTabs(TabRef dragged, IReadOnlyList<TabRef> all) => new(null, dragged) { Tabs = all.Count > 1 ? all : null };
}

/// <summary>Where it is dropped.</summary>
/// <param name="RowId">The row dropped on: an item id in Favorites and Pinned, a Space id on a Space tile. Null is the end of the zone.</param>
public sealed record DropTarget(SidebarZone Zone, string? RowId = null, DropPosition Position = DropPosition.After);

/// <summary>
/// The sidebar (F4): Favorites, Pinned and Open from the top, the Space switcher at the foot. It
/// redraws from <see cref="LifeboatSession.BuildSidebar"/> whenever the session says something
/// changed, and every gesture a view offers (click, drag, rename, Clear) is a method here.
/// </summary>
public sealed class SidebarViewModel : ObservableObject, IDisposable
{
    private readonly AppServices _services;
    private readonly LifeboatSession _session;
    private readonly RefreshGate _gate;
    private readonly List<IExtensionFeatures> _subscribed = [];
    private SidebarTree _tree;
    private ThemePalette _theme;
    private bool _isVisible;
    private string? _problem;
    private FixAction? _fix;

    public SidebarViewModel(AppServices services)
    {
        _services = services;
        _session = services.Session;
        _tree = _session.BuildSidebar();
        _theme = ThemePalette.Create(null, services.Appearance.IsDark, services.Appearance.IsHighContrast);
        _isVisible = services.Preferences.SidebarVisible;
        _gate = new RefreshGate(services.Ui, Refresh);

        ActivateRowCommand = Async(p => p switch
        {
            ItemRowViewModel item => ActivateAsync(item),
            TabRowViewModel tab => FocusAsync(tab),
            _ => Task.CompletedTask,
        });
        CloseTabCommand = Async(p => p switch
        {
            TabRowViewModel tab => CloseAsync(tab.Ref),
            ItemRowViewModel { Tab: { } tab } => CloseAsync(tab),
            _ => Task.CompletedTask,
        });
        ReturnToPinnedCommand = Async(p => p is ItemRowViewModel row ? _session.ReturnToPinnedAddressAsync(row.Id) : Task.CompletedTask);
        ToggleFolderCommand = new RelayCommand(p => Guard(() => { if (p is ItemRowViewModel row) ToggleFolder(row); }));
        BeginRenameCommand = new RelayCommand(p => { if (p is ItemRowViewModel row) BeginRename(row); });
        CommitRenameCommand = new RelayCommand(p => Guard(() => { if (p is ItemRowViewModel row) CommitRename(row); }));
        CancelRenameCommand = new RelayCommand(p => { if (p is ItemRowViewModel row) row.IsEditing = false; });
        DeleteItemCommand = new RelayCommand(p => Guard(() => { if (p is ItemRowViewModel row) _session.DeleteItem(row.Id); }));
        DeleteFolderAndItemsCommand = new RelayCommand(p => Guard(() => { if (p is ItemRowViewModel { IsFolder: true } row) _session.DeleteFolderAndItems(row.Id); }));
        OpenWithCommand = new RelayCommand(p =>
        {
            var (url, title) = p switch
            {
                ItemRowViewModel item => (item.Tab is { } t ? _session.Tab(t)?.Url ?? item.Url : item.Url, item.Title),
                TabRowViewModel tab => (tab.Url, tab.Title),
                _ => (null, ""),
            };
            if (p is ItemRowViewModel or TabRowViewModel) OpenWithActions.Ask(services, url, title);
        });
        ToggleCompactCommand = Async(_ => services.Commands.RunAsync(CommandIds.SidebarToggleCompact));
        DockLeftCommand = new RelayCommand(() => SetMode("dockedLeft"));
        DockRightCommand = new RelayCommand(() => SetMode("dockedRight"));
        FloatCommand = new RelayCommand(() => SetMode("floating"));
        ToggleSpaceDrawerCommand = new RelayCommand(() => IsSpaceDrawerOpen = !IsSpaceDrawerOpen);
        PickSpaceInDrawerCommand = Async(async p =>
        {
            if (p is not SpaceTileViewModel tile) return;
            IsSpaceDrawerOpen = false;
            await _session.ActivateSpaceAsync(tile.Id).ConfigureAwait(true);
        });
        MoveSpaceUpCommand = new RelayCommand(p => Guard(() => { if (p is SpaceTileViewModel tile) MoveSpaceBy(tile.Id, -1); }));
        MoveSpaceDownCommand = new RelayCommand(p => Guard(() => { if (p is SpaceTileViewModel tile) MoveSpaceBy(tile.Id, +1); }));
        SelectAllCommand = new RelayCommand(SelectAllOpenTabs);
        ClearSelectionCommand = new RelayCommand(ClearSelection);
        PinSelectedCommand = new RelayCommand(() => Guard(PinSelected));
        CloseSelectedCommand = Async(_ => CloseSelectedAsync());
        MoveSelectedToSpaceCommand = new RelayCommand(PromptMoveSelected);
        DismissGuideCommand = new RelayCommand(_session.DismissGuide);
        RunGuideStepCommand = Async(p => p is GuideLineViewModel line ? RunGuideStepAsync(line.Step) : Task.CompletedTask);
        ImportBookmarksCommand = Async(_ => services.Commands.RunAsync(CommandIds.ImportBookmarks));
        HideFolderPreviewCommand = new RelayCommand(HideFolderPreview);
        UnpinCommand = new RelayCommand(p => Guard(() => { if (p is ItemRowViewModel row) _session.UnpinItem(row.Id); }));
        PinTabCommand = new RelayCommand(p => Guard(() => { if (p is TabRowViewModel row) _session.PinTab(row.Ref); }));
        FavoriteTabCommand = new RelayCommand(p => Guard(() => { if (p is TabRowViewModel row) _session.FavoriteTab(row.Ref); }));
        MoveUpCommand = new RelayCommand(p => Guard(() => { if (p is ItemRowViewModel row) MoveBy(row, -1); }));
        MoveDownCommand = new RelayCommand(p => Guard(() => { if (p is ItemRowViewModel row) MoveBy(row, +1); }));
        CopyAddressCommand = new RelayCommand(p =>
        {
            var url = p switch { ItemRowViewModel item => item.Tab is { } t ? _session.Tab(t)?.Url ?? item.Url : item.Url, TabRowViewModel tab => tab.Url, _ => null };
            if (url is not null) services.Clipboard.SetText(url);
        });
        // Through the command, so that Clear says how many tabs it will close when there are more than a handful (X9 item 4).
        ClearCommand = Async(_ => services.Commands.RunAsync(CommandIds.SidebarClear), _ => CanClear);
        ActivateSpaceCommand = Async(p => p is SpaceTileViewModel tile ? _session.ActivateSpaceAsync(tile.Id) : Task.CompletedTask);
        EditSpaceCommand = Async(p => EditSpaceAsync((p as SpaceTileViewModel)?.Id ?? _tree.SpaceId));
        NextSpaceCommand = Async(_ => _session.ActivateNextSpaceAsync());
        PreviousSpaceCommand = Async(_ => _session.ActivatePreviousSpaceAsync());
        NewSpaceCommand = Async(_ => services.Commands.RunAsync(CommandIds.SpaceNew));
        NewFolderCommand = Async(_ => services.Commands.RunAsync(CommandIds.SidebarNewFolder));
        ImportFromArcCommand = Async(_ => services.Commands.RunAsync(CommandIds.ArcImportStart));
        OpenCommandBarCommand = Async(_ => services.Commands.RunAsync(CommandIds.CommandBarOpen));
        OpenArchiveCommand = Async(_ => services.Commands.RunAsync(CommandIds.ArchiveOpen));
        OpenSettingsCommand = Async(_ => services.Commands.RunAsync(CommandIds.SettingsOpen));
        HideCommand = new RelayCommand(() => IsVisible = false);
        RunFixCommand = Async(_ => Fix is { } fix && services.Notices.FixRequested is { } run ? run(fix) : Task.CompletedTask);
        MoveTabToSpaceCommand = Async(p => p is TabRowViewModel row ? PromptMoveTabAsync(row) : Task.CompletedTask);
        MediaCommand = Async(p => p is MediaRequest request ? ControlMediaAsync(request.Row, request.Action) : Task.CompletedTask);
        JumpToPlayerCommand = Async(p => p is MediaRowViewModel row ? _session.FocusTabAsync(row.Player.Tab) : Task.CompletedTask);
        UnsplitCommand = Async(p => p is TabRowViewModel row ? SplitAsync(row.Ref, (f, c) => f.RemoveSplitAsync(row.Ref, c)) : Task.CompletedTask);
        SwapSplitCommand = Async(p => p is TabRowViewModel row ? SplitAsync(row.Ref, (f, c) => f.SwapSplitAsync(row.Ref, c)) : Task.CompletedTask);
        SplitWithCurrentCommand = Async(p => p is TabRowViewModel row ? SplitWithCurrentAsync(row) : Task.CompletedTask);

        _session.Changed += _gate.Request;
        services.Appearance.Changed += _gate.Request;
        services.Preferences.Changed += OnPreferencesChanged;
        Refresh();
    }

    private AsyncCommand Async(Func<object?, Task> run, Func<object?, bool>? canRun = null) => new(run, canRun, _services.Report);

    private void Guard(Action action)
    {
        try
        {
            action();
        }
        catch (Exception e) when (e is EditException or LifeboatException or DriverException)
        {
            _services.Notices.Report(e);
        }
    }

    // ---- What the view binds to ----

    public NoticeCenter Notices => _services.Notices;
    public ObservableCollection<ItemRowViewModel> Favorites { get; } = [];
    /// <summary>Favorites beyond the 12 the grid holds, from a file written elsewhere. Listed, never hidden.</summary>
    public ObservableCollection<ItemRowViewModel> FavoritesOverflow { get; } = [];
    /// <summary>The Space's pinned items and folders as a flat list of the rows that show, each with its depth.</summary>
    public ObservableCollection<ItemRowViewModel> Pinned { get; } = [];
    public ObservableCollection<TabRowViewModel> OpenTabs { get; } = [];
    public ObservableCollection<SpaceTileViewModel> Spaces { get; } = [];
    public ObservableCollection<MediaRowViewModel> Players { get; } = [];

    public string? SpaceId => _tree.SpaceId;
    public bool HasSpaces => _tree.Spaces.Count > 0;
    public bool HasNoSpaces => _tree.Spaces.Count == 0;
    public string SpaceName => _session.Document.Space(_tree.SpaceId)?.Name ?? "Lifeboat";
    public string SpaceIcon => _session.Document.Space(_tree.SpaceId) is { } space ? IconText.For(space.Icon, space.Name) : "L";
    public string SpaceSubtitle
    {
        get
        {
            if (_session.Document.Space(_tree.SpaceId) is not { } space) return "";
            var browser = _session.Driver(space.HomeBrowser)?.Descriptor.DisplayName ?? _session.Guide.DisplayName(space.HomeBrowser);
            return string.IsNullOrEmpty(space.ProfileName) ? browser : $"{browser} · {space.ProfileName}";
        }
    }

    public bool HasFavorites => Favorites.Count > 0;
    public bool HasFavoritesOverflow => FavoritesOverflow.Count > 0;
    public bool HasPinned => Pinned.Count > 0;
    public bool HasOpenTabs => OpenTabs.Count > 0;
    public bool HasPlayers => Players.Count > 0;
    public string OpenHeading => OpenTabs.Count == 1 ? "1 open tab" : $"{OpenTabs.Count} open tabs";
    public bool CanClear => _tree.CanClear;
    public string EmptyOpenText => HasNoSpaces
        ? "Create a Space, or import your Arc sidebar, to get started."
        : "No open tabs in this Space. Tabs you open while it is active appear here.";

    /// <summary>One sentence when the Space cannot open pages or see tabs, with the one action that fixes it (F1 requirement 5).</summary>
    public string? Problem { get => _problem; private set { if (Set(ref _problem, value)) Raise(nameof(HasProblem)); } }
    public bool HasProblem => _problem is not null;
    public FixAction? Fix { get => _fix; private set { if (Set(ref _fix, value)) { Raise(nameof(HasFix)); Raise(nameof(FixLabel)); } } }
    public bool HasFix => _fix is not null;
    public string? FixLabel => _fix?.Label;

    /// <summary>The colours of the active Space (F3).</summary>
    public ThemePalette Theme { get => _theme; private set => Set(ref _theme, value); }
    public bool ReduceMotion => _services.Appearance.ReduceMotion;
    /// <summary>Icons only (X5 item 1). The view narrows and hides the titles; every row keeps its name for screen readers and its tooltip.</summary>
    public bool IsCompact => _session.Document.Settings.CompactSidebar;
    public bool IsFull => !IsCompact;
    public string CompactToggleLabel => IsCompact ? "Show titles" : "Show icons only";
    /// <summary>The width the sidebar takes in compact mode, in device-independent pixels.</summary>
    public const double CompactWidth = 56;
    /// <summary>How much larger or smaller than usual the sidebar's text is (X5 item 2): 0.9, 1, 1.15 or 1.3.</summary>
    public double TextScale => _session.Document.Settings.SidebarTextScale;
    public double RowFontSize => Math.Round(13 * TextScale, 1);
    public double HeadingFontSize => Math.Round(11 * TextScale, 1);
    public double RowHeight => Math.Round(30 * TextScale);
    public bool IsFloating => !IsDocked;
    public bool IsDockedLeft => SidebarDocking.SideOf(Mode) == DockSide.Left;
    public bool IsDockedRight => SidebarDocking.SideOf(Mode) == DockSide.Right;
    /// <summary>"floating", "dockedLeft" or "dockedRight".</summary>
    public string Mode => _session.Document.Settings.SidebarMode;
    public bool IsDocked => SidebarDocking.SideOf(Mode) is not null;
    public bool IsModuleOn => _session.IsModuleEnabled(Modules.Sidebar);
    public string ClearShortcutText => ShortcutText(CommandIds.SidebarClear);
    public string CommandBarShortcutText => ShortcutText(CommandIds.CommandBarOpen);

    /// <summary>Whether the sidebar is showing. The shortcut and the tray icon toggle it; it is remembered across runs.</summary>
    public bool IsVisible
    {
        get => _isVisible && IsModuleOn;
        set
        {
            if (!Set(ref _isVisible, value)) return;
            _services.Preferences.SidebarVisible = value;
        }
    }

    public void Toggle() => IsVisible = !IsVisible;

    public AsyncCommand ActivateRowCommand { get; }
    public AsyncCommand CloseTabCommand { get; }
    public AsyncCommand ReturnToPinnedCommand { get; }
    public RelayCommand ToggleFolderCommand { get; }
    public RelayCommand BeginRenameCommand { get; }
    public RelayCommand CommitRenameCommand { get; }
    public RelayCommand CancelRenameCommand { get; }
    public RelayCommand DeleteItemCommand { get; }
    /// <summary>"Delete folder and its items" (X5 item 10): one action, one Undo. Plain Delete moves the contents up instead.</summary>
    public RelayCommand DeleteFolderAndItemsCommand { get; }
    /// <summary>Open a row's page in another browser, a profile or the mini window (X3).</summary>
    public RelayCommand OpenWithCommand { get; }
    public AsyncCommand ToggleCompactCommand { get; }
    public RelayCommand DockLeftCommand { get; }
    public RelayCommand DockRightCommand { get; }
    public RelayCommand FloatCommand { get; }
    public RelayCommand ToggleSpaceDrawerCommand { get; }
    public AsyncCommand PickSpaceInDrawerCommand { get; }
    public RelayCommand MoveSpaceUpCommand { get; }
    public RelayCommand MoveSpaceDownCommand { get; }
    public RelayCommand SelectAllCommand { get; }
    public RelayCommand ClearSelectionCommand { get; }
    public RelayCommand PinSelectedCommand { get; }
    public AsyncCommand CloseSelectedCommand { get; }
    public RelayCommand MoveSelectedToSpaceCommand { get; }
    public RelayCommand DismissGuideCommand { get; }
    public AsyncCommand RunGuideStepCommand { get; }
    public AsyncCommand ImportBookmarksCommand { get; }
    public RelayCommand HideFolderPreviewCommand { get; }
    public RelayCommand UnpinCommand { get; }
    public RelayCommand PinTabCommand { get; }
    public RelayCommand FavoriteTabCommand { get; }
    public RelayCommand MoveUpCommand { get; }
    public RelayCommand MoveDownCommand { get; }
    public RelayCommand CopyAddressCommand { get; }
    public AsyncCommand ClearCommand { get; }
    public AsyncCommand ActivateSpaceCommand { get; }
    public AsyncCommand EditSpaceCommand { get; }
    public AsyncCommand NextSpaceCommand { get; }
    public AsyncCommand PreviousSpaceCommand { get; }
    public AsyncCommand NewSpaceCommand { get; }
    public AsyncCommand NewFolderCommand { get; }
    public AsyncCommand ImportFromArcCommand { get; }
    public AsyncCommand OpenCommandBarCommand { get; }
    public AsyncCommand OpenArchiveCommand { get; }
    public AsyncCommand OpenSettingsCommand { get; }
    public RelayCommand HideCommand { get; }
    public AsyncCommand RunFixCommand { get; }
    public AsyncCommand MoveTabToSpaceCommand { get; }
    public AsyncCommand MediaCommand { get; }
    public AsyncCommand JumpToPlayerCommand { get; }
    public AsyncCommand UnsplitCommand { get; }
    public AsyncCommand SwapSplitCommand { get; }
    public AsyncCommand SplitWithCurrentCommand { get; }

    private string ShortcutText(string commandId) => _services.Commands.Shortcuts.For(commandId)?.DisplayText ?? "";

    private void OnPreferencesChanged()
    {
        var visible = _services.Preferences.SidebarVisible;
        _services.Ui.Post(() =>
        {
            if (_isVisible == visible) return;
            _isVisible = visible;
            Raise(nameof(IsVisible));
        });
    }

    // ---- Redrawing ----

    /// <summary>Redraw from the session. Rows that are still there keep their objects, so selection and focus in the view survive.</summary>
    public void Refresh()
    {
        var tree = _session.BuildSidebar();
        _tree = tree;
        var settings = _session.Document.Settings;
        var boosted = _session.Tabs.Where(t => t.Hints?.Boosted == true).Select(t => t.Ref).ToHashSet();

        Sync(Favorites, tree.Favorites, i => i.Id, r => r.Id, i => new ItemRowViewModel(i, IsBoosted(i)), (r, i) => r.Update(i, IsBoosted(i)));
        Sync(FavoritesOverflow, tree.FavoritesOverflow, i => i.Id, r => r.Id, i => new ItemRowViewModel(i, IsBoosted(i)), (r, i) => r.Update(i, IsBoosted(i)));
        var rows = tree.Pinned.SelectMany(p => p.VisibleRows()).ToList();
        Sync(Pinned, rows, i => i.Id, r => r.Id, i => new ItemRowViewModel(i, IsBoosted(i)), (r, i) => r.Update(i, IsBoosted(i)));

        var open = BuildOpenRows(tree.SpaceId is null ? tree.Unassigned : tree.Open);
        Sync(OpenTabs, open, o => o.Tab.Ref.Browser.Value + "\n" + o.Tab.Ref.Id, r => r.Key,
            o => new TabRowViewModel(o.Tab, BrowserName(o.Tab.Browser), boosted.Contains(o.Tab.Ref), o.Partner),
            (r, o) => r.Update(o.Tab, BrowserName(o.Tab.Browser), boosted.Contains(o.Tab.Ref), o.Partner));
        Sync(Spaces, tree.Spaces, s => s.Id, r => r.Id, s => new SpaceTileViewModel(s), (r, s) => r.Update(s));

        SubscribeToFeatures();
        var players = settings.IsModuleEnabled(Modules.Media)
            ? _session.Drivers.OfType<IExtensionFeatures>().Where(f => f.IsExtensionConnected).SelectMany(f => f.Players).ToList()
            : [];
        Sync(Players, players, p => p.Tab.Browser.Value + "\n" + p.Tab.Id, r => r.Key, p => new MediaRowViewModel(p), (r, p) => r.Update(p));

        PruneSelection();
        RefreshGuide();
        if (_previewFolderId is { } previewing) ShowFolderPreview(previewing);

        Problem = tree.Problem;
        Fix = tree.Fix;
        Theme = ThemePalette.Create(_session.Document.Space(tree.SpaceId)?.Color, _services.Appearance.IsDark, _services.Appearance.IsHighContrast);
        ClearCommand.RaiseCanExecuteChanged();
        foreach (var name in (string[])
                 [
                     nameof(SpaceId), nameof(HasSpaces), nameof(HasNoSpaces), nameof(SpaceName), nameof(SpaceIcon), nameof(SpaceSubtitle), nameof(HasFavorites),
                     nameof(HasFavoritesOverflow), nameof(HasPinned), nameof(HasOpenTabs), nameof(HasPlayers), nameof(OpenHeading), nameof(CanClear),
                     nameof(EmptyOpenText), nameof(IsCompact), nameof(Mode), nameof(IsDocked), nameof(IsModuleOn), nameof(IsVisible), nameof(ReduceMotion),
                     nameof(ClearShortcutText), nameof(CommandBarShortcutText), nameof(IsFull), nameof(CompactToggleLabel), nameof(TextScale),
                     nameof(RowFontSize), nameof(HeadingFontSize), nameof(RowHeight), nameof(IsFloating), nameof(IsDockedLeft), nameof(IsDockedRight),
                     nameof(OffersMultiSelect), nameof(OffersOpenWith), nameof(OffersFolderPreview), nameof(OffersBookmarksImport),
                 ])
            Raise(name);

        bool IsBoosted(SidebarItem item) => item.Tab is { } tab && boosted.Contains(tab.Ref);
    }

    private string BrowserName(BrowserId browser) => _session.Driver(browser)?.Descriptor.DisplayName ?? _session.Guide.DisplayName(browser.Value);

    private sealed record OpenRow(SidebarTab Tab, SidebarTab? Partner);

    /// <summary>The open tabs as rows: two tabs the browser shows as a split become one row.</summary>
    private List<OpenRow> BuildOpenRows(IReadOnlyList<SidebarTab> tabs)
    {
        var rows = new List<OpenRow>(tabs.Count);
        if (!_session.IsModuleEnabled(Modules.SplitView))
        {
            foreach (var tab in tabs) rows.Add(new OpenRow(tab, null));
            return rows;
        }
        var byRef = tabs.ToDictionary(t => t.Ref);
        var taken = new HashSet<TabRef>();
        foreach (var tab in tabs)
        {
            if (taken.Contains(tab.Ref)) continue;
            SidebarTab? partner = null;
            if (_session.Tab(tab.Ref)?.Hints?.SplitWith is { } with &&
                byRef.TryGetValue(tab.Ref with { Id = with }, out var other) && !taken.Contains(other.Ref) && other.Ref != tab.Ref)
            {
                partner = other;
                taken.Add(other.Ref);
            }
            taken.Add(tab.Ref);
            rows.Add(new OpenRow(tab, partner));
        }
        return rows;
    }

    private void SubscribeToFeatures()
    {
        foreach (var features in _session.Drivers.OfType<IExtensionFeatures>())
        {
            if (_subscribed.Contains(features)) continue;
            features.FeaturesChanged += _gate.Request;
            _subscribed.Add(features);
        }
    }

    /// <summary>Make a collection hold one row per source, in the source's order, reusing the rows it already has.</summary>
    internal static void Sync<TSource, TRow>(
        ObservableCollection<TRow> rows, IReadOnlyList<TSource> sources, Func<TSource, string> keyOfSource, Func<TRow, string> keyOfRow,
        Func<TSource, TRow> create, Action<TRow, TSource> update)
    {
        var sameOrder = rows.Count == sources.Count;
        for (var i = 0; sameOrder && i < rows.Count; i++) sameOrder = keyOfRow(rows[i]) == keyOfSource(sources[i]);
        if (sameOrder)
        {
            for (var i = 0; i < rows.Count; i++) update(rows[i], sources[i]);
            return;
        }
        var existing = new Dictionary<string, TRow>(rows.Count, StringComparer.Ordinal);
        foreach (var row in rows) existing.TryAdd(keyOfRow(row), row);
        for (var i = 0; i < sources.Count; i++)
        {
            var key = keyOfSource(sources[i]);
            if (i < rows.Count && keyOfRow(rows[i]) == key)
            {
                update(rows[i], sources[i]);
                continue;
            }
            if (existing.TryGetValue(key, out var reused) && rows.IndexOf(reused) is var at and >= 0 && at > i)
            {
                rows.Move(at, i);
                update(reused, sources[i]);
            }
            else rows.Insert(i, create(sources[i]));
        }
        while (rows.Count > sources.Count) rows.RemoveAt(rows.Count - 1);
    }

    // ---- Gestures ----

    /// <summary>Click a favorite or pinned item: open it, or jump to its tab (F4 requirement 2). Click a folder: fold or unfold it.</summary>
    public async Task ActivateAsync(ItemRowViewModel row)
    {
        if (row.IsFolder)
        {
            ToggleFolder(row);
            return;
        }
        await _session.OpenItemAsync(row.Id).ConfigureAwait(true);
    }

    public Task FocusAsync(TabRowViewModel row) => _session.FocusTabAsync(row.Ref);

    /// <summary>Close a tab. It goes to the archive first; a pinned item's tab closes and the item stays, shown as closed (F4 requirement 4).</summary>
    public async Task CloseAsync(TabRef tab) => await _session.CloseTabAsync(tab).ConfigureAwait(true);

    public void ToggleFolder(ItemRowViewModel row)
    {
        if (row.IsFolder) _session.Edit(e => ItemEditing.SetCollapsed(e, row.Id, !row.IsCollapsed));
    }

    public void BeginRename(ItemRowViewModel row)
    {
        foreach (var other in Favorites.Concat(FavoritesOverflow).Concat(Pinned)) other.IsEditing = false;
        row.EditText = row.Title;
        row.IsEditing = true;
    }

    /// <summary>Take the typed name. For a page it becomes the custom name, which survives title changes; blank removes it (F4 requirement 7).</summary>
    public void CommitRename(ItemRowViewModel row)
    {
        if (!row.IsEditing) return;
        row.IsEditing = false;
        if (row.EditText.Trim() == row.Title && (row.IsFolder || row.Item.HasCustomTitle)) return;
        _session.Edit(e => ItemEditing.Rename(e, row.Id, row.EditText));
    }

    /// <summary>Move a row one place among its siblings: the keyboard's way of dragging to reorder.</summary>
    public void MoveBy(ItemRowViewModel row, int by)
    {
        var document = _session.Document;
        if (document.Item(row.Id) is not { } item) return;
        var siblings = (item.Kind == ItemKind.Favorite ? document.Favorites() : document.Children(item.SpaceId!, item.ParentId)).Select(i => i.Id).ToList();
        var index = siblings.IndexOf(item.Id);
        var target = index + by;
        if (index < 0 || target < 0 || target >= siblings.Count) return;
        _session.MoveItem(item.Id, item.SpaceId, item.ParentId, target);
    }

    // ---- X5: the comforts ----

    private bool _isSpaceDrawerOpen;
    private string? _previewFolderId;

    private void SetMode(string mode)
    {
        if (_session.Document.Settings.SidebarMode != mode) _session.UpdateSettings(s => s.SidebarMode = mode);
    }

    /// <summary>The Space drawer (X5 item 5): opened from the Space mark; switch, reorder, add.</summary>
    public bool IsSpaceDrawerOpen { get => _isSpaceDrawerOpen; set => Set(ref _isSpaceDrawerOpen, value); }

    /// <summary>Move a Space one place in the drawer: the keyboard's way of dragging it.</summary>
    public void MoveSpaceBy(string spaceId, int by)
    {
        var order = _session.Document.SpacesInOrder().Select(s => s.Id).ToList();
        var index = order.IndexOf(spaceId);
        var target = index + by;
        if (index < 0 || target < 0 || target >= order.Count) return;
        _session.Edit(e => SpaceEditing.Move(e, spaceId, target));
    }

    /// <summary>Drop a Space on another in the drawer: it takes the place before or after it.</summary>
    public void DropSpace(string spaceId, string ontoSpaceId, DropPosition position)
    {
        if (spaceId == ontoSpaceId) return;
        var others = _session.Document.SpacesInOrder().Select(s => s.Id).Where(id => id != spaceId).ToList();
        var index = others.IndexOf(ontoSpaceId);
        if (index < 0 || _session.Document.Space(spaceId) is null) return;
        Guard(() => _session.Edit(e => SpaceEditing.Move(e, spaceId, position == DropPosition.Before ? index : index + 1)));
    }

    public bool OffersFolderPreview => _session.Document.Settings.FolderHoverPreview;
    /// <summary>The pages of the collapsed folder the pointer rests on (X5 item 3). Each can be clicked like its own row.</summary>
    public ObservableCollection<ItemRowViewModel> FolderPreview { get; } = [];
    public bool HasFolderPreview => FolderPreview.Count > 0;
    public string? FolderPreviewTitle { get; private set; }

    /// <summary>The pointer came to rest on a folder. Only a collapsed folder with pages in it has a preview.</summary>
    public void ShowFolderPreview(ItemRowViewModel folder) => ShowFolderPreview(folder.Id);

    private void ShowFolderPreview(string folderId)
    {
        var row = OffersFolderPreview ? Pinned.FirstOrDefault(r => r.Id == folderId) : null;
        var pages = row is { IsFolder: true, IsCollapsed: true } ? row.Item.PagesInside().Select(p => p with { Depth = 0 }).ToList() : [];
        _previewFolderId = pages.Count > 0 ? folderId : null;
        Sync(FolderPreview, pages, i => i.Id, r => r.Id, i => new ItemRowViewModel(i), (r, i) => r.Update(i, false));
        FolderPreviewTitle = pages.Count > 0 ? row!.Title : null;
        Raise(nameof(HasFolderPreview));
        Raise(nameof(FolderPreviewTitle));
    }

    public void HideFolderPreview()
    {
        if (_previewFolderId is null && FolderPreview.Count == 0) return;
        _previewFolderId = null;
        FolderPreview.Clear();
        FolderPreviewTitle = null;
        Raise(nameof(HasFolderPreview));
        Raise(nameof(FolderPreviewTitle));
    }

    public bool OffersOpenWith => _session.IsModuleEnabled(Modules.OpenInBrowser) && _session.OpenWithChoices().Count > 0;
    public bool OffersBookmarksImport => _session.IsModuleEnabled(Modules.OtherImports);

    // ---- X9 item 3: several tabs at once ----

    private readonly List<string> _selection = [];
    private string? _anchor;

    public bool OffersMultiSelect => _session.IsModuleEnabled(Modules.MultiSelect);
    public int SelectionCount => _selection.Count;
    public bool HasSelection => _selection.Count > 0;
    public string SelectionText => _selection.Count == 1 ? "1 tab selected" : $"{_selection.Count} tabs selected";

    /// <summary>The selected tabs, top to bottom as the sidebar shows them. A split pair counts both its tabs.</summary>
    public IReadOnlyList<TabRef> SelectedTabs =>
        OpenTabs.Where(r => r.IsSelected).SelectMany(r => r.Partner is { } partner ? new[] { r.Ref, partner.Ref } : [r.Ref]).ToList();

    /// <summary>
    /// A click on an open tab (X9 item 3). Plain: go to the tab and drop the selection. With Ctrl:
    /// add it to the selection or take it out. With Shift: select from the last tab clicked to this
    /// one. Selection is offered only while the feature is on.
    /// </summary>
    public async Task ClickTabAsync(TabRowViewModel row, bool control, bool shift)
    {
        if (!OffersMultiSelect || (!control && !shift))
        {
            ClearSelection();
            _anchor = row.Key;
            await FocusAsync(row).ConfigureAwait(true);
            return;
        }
        if (shift && _anchor is { } anchor && OpenTabs.FirstOrDefault(r => r.Key == anchor) is { } from)
        {
            var a = OpenTabs.IndexOf(from);
            var b = OpenTabs.IndexOf(row);
            if (!control) _selection.Clear();
            for (var i = Math.Min(a, b); i <= Math.Max(a, b); i++)
                if (!_selection.Contains(OpenTabs[i].Key)) _selection.Add(OpenTabs[i].Key);
        }
        else
        {
            if (!_selection.Remove(row.Key)) _selection.Add(row.Key);
            _anchor = row.Key;
        }
        ApplySelection();
    }

    /// <summary>Select every open tab of the Space ("Select every open tab in the Space").</summary>
    public void SelectAllOpenTabs()
    {
        if (!OffersMultiSelect) return;
        _selection.Clear();
        _selection.AddRange(OpenTabs.Select(r => r.Key));
        ApplySelection();
    }

    public void ClearSelection()
    {
        if (_selection.Count == 0) return;
        _selection.Clear();
        ApplySelection();
    }

    private void PruneSelection()
    {
        var before = _selection.Count;
        var keys = OpenTabs.Select(r => r.Key).ToHashSet(StringComparer.Ordinal);
        _selection.RemoveAll(k => !keys.Contains(k));
        if (!OffersMultiSelect) _selection.Clear();
        if (before != _selection.Count || OpenTabs.Any(r => r.IsSelected != _selection.Contains(r.Key))) ApplySelection();
    }

    private void ApplySelection()
    {
        foreach (var row in OpenTabs) row.IsSelected = _selection.Contains(row.Key);
        Raise(nameof(SelectionCount));
        Raise(nameof(HasSelection));
        Raise(nameof(SelectionText));
    }

    /// <summary>What a drag that starts on this row carries: the whole selection when the row is part of it, else the row alone.</summary>
    public DragPayload DragOf(TabRowViewModel row) =>
        row.IsSelected && _selection.Count > 1 ? DragPayload.OfTabs(row.Ref, SelectedTabs) : DragPayload.OfTab(row.Ref);

    /// <summary>Pin every selected tab, in order. One Undo unpins them all.</summary>
    public void PinSelected()
    {
        var tabs = SelectedTabs;
        ClearSelection();
        Announce(_session.PinTabs(tabs), "pinned");
    }

    /// <summary>Close every selected tab, in order. One Undo reopens them all where they were.</summary>
    public async Task CloseSelectedAsync()
    {
        var tabs = SelectedTabs;
        ClearSelection();
        Announce(await _session.CloseTabsAsync(tabs).ConfigureAwait(true), "closed");
    }

    /// <summary>Move every selected tab to a Space, in order. One Undo moves them all back.</summary>
    public async Task MoveSelectedToSpaceAsync(string spaceId)
    {
        var tabs = SelectedTabs;
        ClearSelection();
        Announce(await _session.MoveTabsToSpaceAsync(tabs, spaceId).ConfigureAwait(true), "moved");
    }

    private void PromptMoveSelected()
    {
        if (!HasSelection) return;
        _services.Windows.Show(new SpacePickerViewModel(_services, "Move tabs to Space", $"Move {SelectionText.Replace(" selected", "", StringComparison.Ordinal)} to:", MoveSelectedToSpaceAsync));
    }

    private void Announce(BulkOutcome outcome, string verb)
    {
        if (outcome.Count == 0) _services.Notices.Show("None of the selected tabs could be " + verb + ".");
    }

    // ---- X9 item 7: the getting-started guide ----

    public ObservableCollection<GuideLineViewModel> GuideLines { get; } = [];
    public bool IsGuideVisible { get; private set; }
    public string GuideSummary { get; private set; } = "";
    public bool IsGuideComplete { get; private set; }

    private void RefreshGuide()
    {
        var guide = _session.FirstRunGuide;
        Sync(GuideLines, guide.Lines, l => l.Step.ToString(), r => r.Step.ToString(), l => new GuideLineViewModel(l), (r, l) => r.Update(l));
        IsGuideVisible = guide.IsVisible;
        GuideSummary = guide.IsComplete ? "All done. You can close this list." : guide.Summary;
        IsGuideComplete = guide.IsComplete;
        Raise(nameof(IsGuideVisible));
        Raise(nameof(GuideSummary));
        Raise(nameof(IsGuideComplete));
    }

    /// <summary>A line of the guide was pressed: do the thing it describes.</summary>
    public Task RunGuideStepAsync(GuideStep step) => step switch
    {
        GuideStep.MakeSpace => _services.Commands.RunAsync(CommandIds.SpaceNew),
        GuideStep.PinTab => _services.Commands.RunAsync(CommandIds.TabPin),
        GuideStep.OpenCommandBar => _services.Commands.RunAsync(CommandIds.CommandBarOpen),
        _ => _services.Commands.RunAsync(CommandIds.ArcImportStart),
    };

    /// <summary>True when dropping the payload on the target would do something.</summary>
    public bool CanDrop(DragPayload payload, DropTarget target)
    {
        var document = _session.Document;
        if (payload.Tab is { } tab)
        {
            if (_session.Tab(tab) is null) return false;
            return target.Zone switch
            {
                SidebarZone.Open => false,
                SidebarZone.Pinned or SidebarZone.Favorites => _tree.SpaceId is not null || target.Zone == SidebarZone.Favorites,
                SidebarZone.SpaceTile => target.RowId is not null && document.Space(target.RowId) is not null,
                _ => false,
            };
        }
        if (document.Item(payload.ItemId) is not { } item) return false;
        if (target.RowId == item.Id) return false;
        return target.Zone switch
        {
            SidebarZone.Favorites => item.Kind is ItemKind.Favorite or ItemKind.Pin,
            SidebarZone.Pinned => _tree.SpaceId is not null && !(target.RowId is { } over && document.Item(over) is { } onto && document.Subtree(item).Any(i => i.Id == onto.Id)),
            SidebarZone.Open => item.Kind != ItemKind.Folder,
            SidebarZone.SpaceTile => target.RowId is not null && document.Space(target.RowId) is not null,
            _ => false,
        };
    }

    /// <summary>
    /// Carry out a drop (F4 requirement 5): reorder; an open tab above the divider is pinned, onto a
    /// folder it is filed; an item below the divider is unpinned; onto a Space tile it moves there.
    /// </summary>
    public async Task DropAsync(DragPayload payload, DropTarget target)
    {
        if (!CanDrop(payload, target)) return;
        try
        {
            var document = _session.Document;
            if (payload is { Tabs: { Count: > 1 } several })
            {
                // Several tabs travel together and act in order; one Undo reverses the lot (X9 item 3).
                ClearSelection();
                switch (target.Zone)
                {
                    case SidebarZone.Pinned:
                        var (folder, first) = Place(document, target, _tree.SpaceId, movingId: null);
                        _session.PinTabs(several, folder, first);
                        break;
                    case SidebarZone.SpaceTile:
                        await _session.MoveTabsToSpaceAsync(several, target.RowId!).ConfigureAwait(true);
                        break;
                    case SidebarZone.Favorites:
                        _services.Notices.Show("Favorites are added one at a time. Drag a single tab there.");
                        break;
                }
                return;
            }
            if (payload.Tab is { } tab)
            {
                switch (target.Zone)
                {
                    case SidebarZone.Favorites:
                        _session.FavoriteTab(tab, Place(document, target, null, movingId: null).Index);
                        break;
                    case SidebarZone.Pinned:
                        var (parent, index) = Place(document, target, _tree.SpaceId, movingId: null);
                        _session.PinTab(tab, parent, index);
                        break;
                    case SidebarZone.SpaceTile:
                        await _session.MoveTabToSpaceAsync(tab, target.RowId!).ConfigureAwait(true);
                        break;
                }
                return;
            }

            var item = document.Item(payload.ItemId)!;
            switch (target.Zone)
            {
                case SidebarZone.Favorites:
                    var favoriteIndex = Place(document, target, null, item.Id).Index;
                    if (item.Kind == ItemKind.Favorite) _session.MoveItem(item.Id, null, null, favoriteIndex);
                    else _session.MakeFavorite(item.Id, favoriteIndex);
                    break;
                case SidebarZone.Pinned:
                    var spaceId = _tree.SpaceId!;
                    var (parentId, at) = Place(document, target, spaceId, item.Id);
                    if (item.Kind == ItemKind.Favorite) _session.MakePinned(item.Id, spaceId, parentId, at);
                    else _session.MoveItem(item.Id, spaceId, parentId, at);
                    break;
                case SidebarZone.Open:
                    _session.UnpinItem(item.Id);
                    break;
                case SidebarZone.SpaceTile:
                    if (item.Kind == ItemKind.Favorite) _session.MakePinned(item.Id, target.RowId!);
                    else _session.MoveItem(item.Id, target.RowId, null, null);
                    break;
            }
        }
        catch (Exception e) when (e is EditException or LifeboatException or DriverException)
        {
            _services.Notices.Report(e);
        }
    }

    /// <summary>The folder and position a drop lands in. The position counts the siblings without the item being moved.</summary>
    private static (string? Parent, int? Index) Place(LifeboatDocument document, DropTarget target, string? spaceId, string? movingId)
    {
        if (target.RowId is null || document.Item(target.RowId) is not { } over) return (null, null);
        if (over.Kind == ItemKind.Folder && target.Position == DropPosition.Into) return (over.Id, null);
        var siblings = (over.Kind == ItemKind.Favorite ? document.Favorites() : document.Children(over.SpaceId ?? spaceId ?? "", over.ParentId))
            .Where(i => i.Id != movingId).Select(i => i.Id).ToList();
        var index = siblings.IndexOf(over.Id);
        if (index < 0) return (over.Kind == ItemKind.Favorite ? null : over.ParentId, null);
        return (over.Kind == ItemKind.Favorite ? null : over.ParentId, target.Position == DropPosition.Before ? index : index + 1);
    }

    private async Task EditSpaceAsync(string? spaceId)
    {
        if (spaceId is null) return;
        var editor = new SpaceEditorViewModel(_services, spaceId);
        await editor.LoadAsync().ConfigureAwait(true);
        _services.Windows.Show(editor);
    }

    private Task PromptMoveTabAsync(TabRowViewModel row)
    {
        _services.Windows.Show(new SpacePickerViewModel(_services, "Move tab to Space", $"Move “{row.Title}” to:",
            spaceId => _session.MoveTabToSpaceAsync(row.Ref, spaceId)));
        return Task.CompletedTask;
    }

    // ---- What a paired extension adds (E3, E5) ----

    private IExtensionFeatures? FeaturesOf(BrowserId browser) =>
        _session.Driver(browser) is IExtensionFeatures { IsExtensionConnected: true } features ? features : null;

    /// <summary>True when the browser of this tab can show two tabs side by side. The split controls are hidden otherwise (constitution principle 5).</summary>
    public bool CanSplit(TabRef tab) =>
        _session.IsModuleEnabled(Modules.SplitView) && FeaturesOf(tab.Browser) is { ExtensionCapabilities.SplitView: true };

    public bool OffersSplit => _session.IsModuleEnabled(Modules.SplitView) &&
                               _session.Drivers.OfType<IExtensionFeatures>().Any(f => f.IsExtensionConnected && f.ExtensionCapabilities.SplitView);

    public Task ControlMediaAsync(MediaRowViewModel row, MediaAction action) =>
        FeaturesOf(row.Player.Tab.Browser) is { } features ? features.ControlMediaAsync(row.Player.Tab, action) : Task.CompletedTask;

    private Task SplitAsync(TabRef tab, Func<IExtensionFeatures, CancellationToken, Task> act) =>
        CanSplit(tab) ? act(FeaturesOf(tab.Browser)!, CancellationToken.None) : Task.CompletedTask;

    /// <summary>"Split with": show this tab beside the current one, in the browser's own Split View.</summary>
    public Task SplitWithCurrentAsync(TabRowViewModel row)
    {
        var current = _session.CurrentTab;
        if (current is null || current.Ref == row.Ref || current.Browser != row.Ref.Browser || !CanSplit(row.Ref))
        {
            _services.Notices.Show("Open the tab you want beside this one first, in the same browser.");
            return Task.CompletedTask;
        }
        return FeaturesOf(row.Ref.Browser)!.CreateSplitAsync(current.Ref, row.Ref);
    }

    public void Dispose()
    {
        _session.Changed -= _gate.Request;
        _services.Appearance.Changed -= _gate.Request;
        _services.Preferences.Changed -= OnPreferencesChanged;
        foreach (var features in _subscribed) features.FeaturesChanged -= _gate.Request;
        _subscribed.Clear();
    }
}

/// <summary>A press on one of a player's buttons.</summary>
public sealed record MediaRequest(MediaRowViewModel Row, MediaAction Action);
