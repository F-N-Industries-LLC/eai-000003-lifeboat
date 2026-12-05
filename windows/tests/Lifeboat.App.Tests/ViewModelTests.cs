using System.Text.Json.Nodes;
using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;
using Lifeboat.Launch;
using Lifeboat.Pairing;

namespace Lifeboat.App.Tests;

public class SidebarGestureTests
{
    private static async Task<(AppWorld World, FakeBrowserDriver Chrome, Space Work)> WorkAsync()
    {
        var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        return (world, chrome, work);
    }

    [Fact]
    public async Task The_three_zones_show_favorites_then_pinned_items_with_their_folders_then_open_tabs()
    {
        var (world, chrome, work) = await WorkAsync();
        await using var _ = world;
        world.AddFavorite("Calendar", "https://calendar.example.com/");
        var folder = world.AddFolder(work, "Planning");
        var inner = world.AddFolder(work, "Q3", folder.Id);
        world.AddPin(work, "Roadmap", "https://docs.example.com/roadmap", folder.Id);
        world.AddPin(work, "Budget", "https://sheets.example.com/q3", inner.Id);
        world.AddPin(work, "Mail", "https://mail.example.com/");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);

        Assert.Equal(["Calendar"], world.Sidebar.Favorites.Select(f => f.Title));
        var rows = world.Sidebar.Pinned.Select(p => (p.Title, p.Depth, p.IsFolder)).ToList();
        Assert.Contains(("Planning", 0, true), rows);
        Assert.Contains(("Q3", 1, true), rows);
        Assert.Contains(("Roadmap", 1, false), rows);
        Assert.Contains(("Budget", 2, false), rows);
        Assert.Contains(("Mail", 0, false), rows);
        Assert.True(rows.IndexOf(("Planning", 0, true)) < rows.IndexOf(("Roadmap", 1, false)));
        Assert.Equal(32, world.Sidebar.Pinned.Single(p => p.Title == "Budget").Indent);
        Assert.Equal(["Docs"], world.Sidebar.OpenTabs.Select(t => t.Title));
        Assert.Equal("1 open tab", world.Sidebar.OpenHeading);
        Assert.True(world.Sidebar.HasFavorites && world.Sidebar.HasPinned && world.Sidebar.HasOpenTabs);
        Assert.All(world.Sidebar.Pinned, p => Assert.False(string.IsNullOrWhiteSpace(p.AutomationName)));
        Assert.Contains("folder, expanded, level 1", world.Sidebar.Pinned.Single(p => p.Title == "Planning").AutomationName);
    }

    [Fact]
    public async Task Clicking_a_folder_folds_it_away_with_everything_inside_and_clicking_again_brings_it_back()
    {
        var (world, _, work) = await WorkAsync();
        await using var _ = world;
        var folder = world.AddFolder(work, "Planning");
        world.AddPin(work, "Roadmap", "https://docs.example.com/roadmap", folder.Id);
        world.AddPin(work, "Mail", "https://mail.example.com/");
        var row = world.Sidebar.Pinned.Single(p => p.IsFolder);
        Assert.Equal(3, world.Sidebar.Pinned.Count);

        await world.Sidebar.ActivateRowCommand.ExecuteAsync(row);

        Assert.Equal(["Planning", "Mail"], world.Sidebar.Pinned.Select(p => p.Title).Order().Reverse());
        Assert.Same(row, world.Sidebar.Pinned.Single(p => p.IsFolder)); // The same row object: focus stays where it was.
        Assert.True(row.IsCollapsed);
        Assert.Contains("collapsed", row.AutomationName);

        world.Sidebar.ToggleFolderCommand.Execute(row);
        Assert.Equal(3, world.Sidebar.Pinned.Count);
        Assert.True(row.IsExpanded);
    }

    [Fact]
    public async Task Renaming_a_pinned_item_gives_it_a_name_that_survives_title_changes_and_a_blank_name_takes_it_away()
    {
        var (world, chrome, work) = await WorkAsync();
        await using var _ = world;
        world.AddPin(work, "Inbox (3) - Example Mail", "https://mail.example.com/");
        var row = world.Sidebar.Pinned.Single();

        world.Sidebar.BeginRenameCommand.Execute(row);
        Assert.True(row.IsEditing);
        Assert.Equal("Inbox (3) - Example Mail", row.EditText);
        row.EditText = "Mail";
        world.Sidebar.CommitRenameCommand.Execute(row);

        Assert.False(row.IsEditing);
        Assert.Equal("Mail", world.Sidebar.Pinned.Single().Title);
        await world.Sidebar.ActivateRowCommand.ExecuteAsync(world.Sidebar.Pinned.Single());
        chrome.SimNavigate(chrome.State.Windows.Single().Tabs.Single().Ref, "Inbox (7) - Example Mail");
        Assert.Equal("Mail", world.Sidebar.Pinned.Single().Title);

        row = world.Sidebar.Pinned.Single();
        world.Sidebar.BeginRenameCommand.Execute(row);
        row.EditText = "  ";
        world.Sidebar.CommitRenameCommand.Execute(row);
        Assert.NotEqual("Mail", world.Sidebar.Pinned.Single().Title);

        // Escape leaves the name as it was.
        row = world.Sidebar.Pinned.Single();
        var title = row.Title;
        world.Sidebar.BeginRenameCommand.Execute(row);
        row.EditText = "Something else";
        world.Sidebar.CancelRenameCommand.Execute(row);
        Assert.False(row.IsEditing);
        Assert.Equal(title, world.Sidebar.Pinned.Single().Title);
    }

    [Fact]
    public async Task Dragging_reorders_pinned_items_and_files_them_into_and_out_of_folders()
    {
        var (world, _, work) = await WorkAsync();
        await using var _ = world;
        var a = world.AddPin(work, "A", "https://a.example.com/");
        var b = world.AddPin(work, "B", "https://b.example.com/");
        var c = world.AddPin(work, "C", "https://c.example.com/");
        var folder = world.AddFolder(work, "Folder");
        string[] Top() => world.Session.Document.Children(work.Id, null).Select(i => i.Title).ToArray();
        Assert.Equal(["A", "B", "C", "Folder"], Top());

        await world.Sidebar.DropAsync(DragPayload.OfItem(c.Id), new DropTarget(SidebarZone.Pinned, a.Id, DropPosition.Before));
        Assert.Equal(["C", "A", "B", "Folder"], Top());

        await world.Sidebar.DropAsync(DragPayload.OfItem(c.Id), new DropTarget(SidebarZone.Pinned, b.Id, DropPosition.After));
        Assert.Equal(["A", "B", "C", "Folder"], Top());

        await world.Sidebar.DropAsync(DragPayload.OfItem(a.Id), new DropTarget(SidebarZone.Pinned, folder.Id, DropPosition.Into));
        Assert.Equal(["B", "C", "Folder"], Top());
        Assert.Equal(["A"], world.Session.Document.Children(work.Id, folder.Id).Select(i => i.Title));
        Assert.Equal(1, world.Sidebar.Pinned.Single(p => p.Title == "A").Depth);

        await world.Sidebar.DropAsync(DragPayload.OfItem(a.Id), new DropTarget(SidebarZone.Pinned));
        Assert.Equal(["B", "C", "Folder", "A"], Top());

        // A folder cannot be dropped into itself, and dropping a row on itself does nothing.
        Assert.False(world.Sidebar.CanDrop(DragPayload.OfItem(folder.Id), new DropTarget(SidebarZone.Pinned, folder.Id, DropPosition.Into)));
        Assert.False(world.Sidebar.CanDrop(DragPayload.OfItem("no-such-item"), new DropTarget(SidebarZone.Pinned)));

        // The keyboard does the same one step at a time.
        world.Sidebar.MoveUpCommand.Execute(world.Sidebar.Pinned.Single(p => p.Title == "A"));
        Assert.Equal(["B", "C", "A", "Folder"], Top());
        world.Sidebar.MoveDownCommand.Execute(world.Sidebar.Pinned.Single(p => p.Title == "B"));
        Assert.Equal(["C", "B", "A", "Folder"], Top());
    }

    [Fact]
    public async Task An_open_tab_dropped_on_a_folder_is_filed_there_and_a_pinned_item_dragged_below_the_divider_is_unpinned()
    {
        var (world, chrome, work) = await WorkAsync();
        await using var _ = world;
        var folder = world.AddFolder(work, "Reading");
        chrome.SimOpenWindow([("Article", "https://news.example.com/article"), ("Docs", "https://docs.example.com/")]);
        var article = world.Sidebar.OpenTabs.Single(t => t.Title == "Article");

        await world.Sidebar.DropAsync(DragPayload.OfTab(article.Ref), new DropTarget(SidebarZone.Pinned, folder.Id, DropPosition.Into));

        var pinned = world.Sidebar.Pinned.Single(p => p.Title == "Article");
        Assert.Equal(1, pinned.Depth);
        Assert.True(pinned.IsOpen);
        Assert.Equal(["Docs"], world.Sidebar.OpenTabs.Select(t => t.Title));

        await world.Sidebar.DropAsync(DragPayload.OfItem(pinned.Id), new DropTarget(SidebarZone.Open));

        Assert.DoesNotContain(world.Sidebar.Pinned, p => p.Title == "Article");
        Assert.Equal(["Article", "Docs"], world.Sidebar.OpenTabs.Select(t => t.Title).Order());
        Assert.Equal(2, chrome.State.Windows.Single().Tabs.Count); // Unpinning closes nothing.
        // A folder cannot be unpinned by dragging it down.
        Assert.False(world.Sidebar.CanDrop(DragPayload.OfItem(folder.Id), new DropTarget(SidebarZone.Open)));
    }

    [Fact]
    public async Task Favorites_take_twelve_and_the_thirteenth_is_refused_with_the_reason()
    {
        var (world, chrome, work) = await WorkAsync();
        await using var _ = world;
        for (var i = 1; i <= 12; i++) world.AddFavorite($"Fav {i}", $"https://fav{i}.example.com/");
        var pin = world.AddPin(work, "Mail", "https://mail.example.com/");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        Assert.Equal(12, world.Sidebar.Favorites.Count);

        await world.Sidebar.DropAsync(DragPayload.OfItem(pin.Id), new DropTarget(SidebarZone.Favorites));
        Assert.Equal("Favorites holds 12 at most. Remove one to add another.", world.App.Notices.Message);
        Assert.Equal(12, world.Sidebar.Favorites.Count);
        Assert.Single(world.Sidebar.Pinned);

        world.App.Notices.DismissCommand.Execute(null);
        world.Sidebar.FavoriteTabCommand.Execute(world.Sidebar.OpenTabs.Single());
        Assert.Contains("12 at most", world.App.Notices.Message);

        // With one removed there is room, and a favorite can be dragged to a place in the grid.
        world.Sidebar.DeleteItemCommand.Execute(world.Sidebar.Favorites[11]);
        await world.Sidebar.DropAsync(DragPayload.OfItem(pin.Id), new DropTarget(SidebarZone.Favorites, world.Sidebar.Favorites[0].Id, DropPosition.Before));
        Assert.Equal("Mail", world.Sidebar.Favorites[0].Title);
        Assert.Empty(world.Sidebar.Pinned);
        await world.Sidebar.DropAsync(DragPayload.OfItem(pin.Id), new DropTarget(SidebarZone.Favorites, world.Sidebar.Favorites[2].Id, DropPosition.After));
        Assert.Equal("Mail", world.Sidebar.Favorites[2].Title);
    }

    [Fact]
    public async Task Dropping_on_a_Space_tile_moves_a_tab_or_a_pinned_item_to_that_Space()
    {
        var (world, chrome, work) = await WorkAsync();
        await using var _ = world;
        var home = world.AddSpace("Home", "chrome");
        await world.Session.ActivateSpaceAsync(work.Id, bringForward: false);
        var pin = world.AddPin(work, "Recipes", "https://food.example.com/");
        chrome.SimOpenWindow([("Films", "https://films.example.com/"), ("Docs", "https://docs.example.com/")]);
        var films = world.Sidebar.OpenTabs.Single(t => t.Title == "Films");
        var tile = new DropTarget(SidebarZone.SpaceTile, home.Id);
        Assert.True(world.Sidebar.CanDrop(DragPayload.OfTab(films.Ref), tile));
        Assert.False(world.Sidebar.CanDrop(DragPayload.OfTab(films.Ref), new DropTarget(SidebarZone.SpaceTile, "gone")));

        await world.Sidebar.DropAsync(DragPayload.OfTab(films.Ref), tile);
        await world.Sidebar.DropAsync(DragPayload.OfItem(pin.Id), tile);

        Assert.Equal(["Docs"], world.Sidebar.OpenTabs.Select(t => t.Title));
        Assert.Empty(world.Sidebar.Pinned);
        Assert.Equal(1, world.Sidebar.Spaces.Single(s => s.Name == "Home").OpenTabCount);
        await world.Sidebar.ActivateSpaceCommand.ExecuteAsync(world.Sidebar.Spaces.Single(s => s.Name == "Home"));
        Assert.Equal(["Recipes"], world.Sidebar.Pinned.Select(p => p.Title));
        Assert.Equal(["Films"], world.Sidebar.OpenTabs.Select(t => t.Title));
    }

    [Fact]
    public async Task Closing_a_pinned_items_tab_keeps_the_item_and_closing_an_open_tab_sends_it_to_the_archive()
    {
        var (world, chrome, work) = await WorkAsync();
        await using var _ = world;
        world.AddPin(work, "Mail", "https://mail.example.com/");
        await world.Sidebar.ActivateRowCommand.ExecuteAsync(world.Sidebar.Pinned.Single());
        chrome.SimOpenTab(chrome.State.Windows.Single().Ref, "Docs", "https://docs.example.com/");

        await world.Sidebar.CloseTabCommand.ExecuteAsync(world.Sidebar.Pinned.Single());
        Assert.True(world.Sidebar.Pinned.Single().IsClosed);
        Assert.Equal(0, world.Archive.Count()); // A pinned item is not lost by closing its tab, so nothing is archived.

        await world.Sidebar.CloseTabCommand.ExecuteAsync(world.Sidebar.OpenTabs.Single());
        Assert.Empty(world.Sidebar.OpenTabs);
        Assert.Equal("https://docs.example.com/", world.Archive.All().Single().Url);
    }

    [Fact]
    public async Task The_sidebar_can_be_hidden_and_shown_and_remembers_which_across_runs()
    {
        var (world, _, _) = await WorkAsync();
        await using var _ = world;
        world.Sidebar.IsVisible = true;

        world.Sidebar.HideCommand.Execute(null);
        Assert.False(world.Sidebar.IsVisible);
        Assert.False(ShellPreferences.In(world.Directory.Path).SidebarVisible);

        await world.App.Commands.RunAsync(CommandIds.SidebarToggle);
        Assert.True(world.Sidebar.IsVisible);
        Assert.True(ShellPreferences.In(world.Directory.Path).SidebarVisible);

        // With the feature switched off there is no sidebar, whatever was remembered.
        world.Session.SetModuleEnabled(Modules.Sidebar, false);
        Assert.False(world.Sidebar.IsVisible);
        world.Session.SetModuleEnabled(Modules.Sidebar, true);
        Assert.True(world.Sidebar.IsVisible);
    }

    [Fact]
    public async Task With_no_Space_yet_the_sidebar_says_how_to_start_and_lists_the_tabs_that_belong_to_none()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);

        Assert.True(world.Sidebar.HasNoSpaces);
        Assert.Equal("Lifeboat", world.Sidebar.SpaceName);
        Assert.Equal(["Docs"], world.Sidebar.OpenTabs.Select(t => t.Title));
        Assert.Equal(ThemePalette.DefaultAccent, world.Sidebar.Theme.Accent);

        await world.Sidebar.NewSpaceCommand.ExecuteAsync();
        Assert.NotNull(world.Windows.Showing<SpaceEditorViewModel>());

        chrome.SimCloseTab(world.Sidebar.OpenTabs.Single().Ref);
        Assert.Contains("Create a Space", world.Sidebar.EmptyOpenText);
    }

    [Fact]
    public async Task New_folder_asks_for_a_name_and_refuses_an_empty_one_in_the_prompt()
    {
        var (world, _, work) = await WorkAsync();
        await using var _ = world;

        await world.Sidebar.NewFolderCommand.ExecuteAsync();
        var prompt = world.Windows.Showing<TextPromptViewModel>()!;
        Assert.Equal("New folder", prompt.Title);
        prompt.AcceptCommand.Execute(null);
        Assert.Equal("A name is needed.", prompt.Error);
        Assert.NotNull(world.Windows.Showing<TextPromptViewModel>());

        prompt.Text = "Reading";
        prompt.AcceptCommand.Execute(null);
        Assert.Null(world.Windows.Showing<TextPromptViewModel>());
        Assert.Equal(["Reading"], world.Sidebar.Pinned.Select(p => p.Title));
        Assert.True(world.Sidebar.Pinned.Single().IsFolder);
        Assert.Equal(work.Id, world.Session.Document.Items.Single().SpaceId);
    }

    [Fact]
    public async Task Rows_keep_their_objects_across_refreshes_and_follow_the_order_of_the_browser()
    {
        var (world, chrome, _) = await WorkAsync();
        await using var _ = world;
        var window = chrome.SimOpenWindow([("One", "https://one.example.com/"), ("Two", "https://two.example.com/")]);
        var one = world.Sidebar.OpenTabs[0];
        var two = world.Sidebar.OpenTabs[1];

        chrome.SimOpenTab(window.Ref, "Three", "https://three.example.com/");
        chrome.SimNavigate(one.Ref, "One, renamed");

        Assert.Same(one, world.Sidebar.OpenTabs[0]);
        Assert.Same(two, world.Sidebar.OpenTabs[1]);
        Assert.Equal("One, renamed", one.Title);
        Assert.Equal(["One, renamed", "Two", "Three"], world.Sidebar.OpenTabs.Select(t => t.Title));

        chrome.SimCloseTab(one.Ref);
        Assert.Same(two, world.Sidebar.OpenTabs[0]);
        Assert.Equal(2, world.Sidebar.OpenTabs.Count);
    }

    [Fact]
    public void Synchronising_a_list_reuses_moves_inserts_and_removes_rows()
    {
        var rows = new System.Collections.ObjectModel.ObservableCollection<string>(["a", "b", "c", "d"]);
        var created = new List<string>();
        void Sync(params string[] wanted) => SidebarViewModel.Sync(rows, wanted, s => s, r => r, s =>
        {
            created.Add(s);
            return s;
        }, (_, _) => { });

        Sync("d", "a", "x", "c");
        Assert.Equal(["d", "a", "x", "c"], rows);
        Assert.Equal(["x"], created);
        Sync();
        Assert.Empty(rows);
        Sync("q", "q2");
        Assert.Equal(["q", "q2"], rows);
    }
}

public class SettingsTests
{
    private static async Task<(AppWorld World, SettingsViewModel Settings)> OpenAsync()
    {
        var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        world.App.ShowSettings();
        var settings = world.Windows.Showing<SettingsViewModel>()!;
        await settings.LoadAsync();
        return (world, settings);
    }

    [Fact]
    public async Task Every_feature_is_listed_with_a_switch_and_switching_one_off_takes_its_commands_away()
    {
        var (world, settings) = await OpenAsync();
        await using var _ = world;

        Assert.Equal(Modules.All.Order(), settings.Features.Select(f => f.Id).Order());
        Assert.All(settings.Features, f => Assert.True(f.IsEnabled));
        Assert.All(settings.Features, f => Assert.False(string.IsNullOrWhiteSpace(f.Description)));

        var archive = settings.Features.Single(f => f.Id == Modules.AutoArchive);
        archive.IsEnabled = false;

        Assert.False(world.Session.IsModuleEnabled(Modules.AutoArchive));
        Assert.False(world.App.Commands.IsAvailable(CommandIds.ArchiveOpen));
        Assert.True(world.App.Commands.IsAvailable(CommandIds.CommandBarOpen));
        archive.IsEnabled = true;
        Assert.True(world.App.Commands.IsAvailable(CommandIds.ArchiveOpen));
    }

    [Fact]
    public async Task What_a_feature_cannot_do_on_Windows_is_stated_beside_it()
    {
        var (world, settings) = await OpenAsync();
        await using var _ = world;

        string Limit(string module) => settings.Features.Single(f => f.Id == module).Limit ?? "";
        Assert.Contains("only for browsers where the Lifeboat extension is paired", Limit(Modules.Sidebar));
        Assert.Contains("Needs Lifeboat to be the default browser", Limit(Modules.MiniWindow));
        Assert.Contains("the app in front when the link arrives", Limit(Modules.Routing));
        Assert.Contains("Opera profiles cannot be targeted", Limit(Modules.Routing));
        Assert.Contains("keyboard hook", Limit(Modules.CommandBar));
        Assert.Contains("Opera cannot pair", Limit(Modules.Pairing));
        Assert.All([Modules.Peek, Modules.SplitView, Modules.Boosts, Modules.Media], m => Assert.Contains("Needs the paired extension", Limit(m)));
        Assert.Null(settings.Features.Single(f => f.Id == Modules.Spaces).Limit);
    }

    [Fact]
    public async Task Each_browser_is_listed_with_how_it_stands_its_profiles_and_its_limits()
    {
        var opera = FakeBrowserDriver.Chromium(BrowserId.Opera, "Opera", "opera.exe", "https://www.opera.com/download");
        var chrome = FakeBrowserDriver.Chrome();
        var missing = FakeBrowserDriver.Edge(installed: false, running: false);
        await using var world = new AppWorld(chrome, missing, opera);
        await world.StartAsync(BrowserId.Chrome);
        world.App.ShowSettings();
        var settings = world.Windows.Showing<SettingsViewModel>()!;
        await settings.LoadAsync();

        var chromeRow = settings.Browsers.Single(b => b.Id == BrowserId.Chrome);
        Assert.True(chromeRow.IsConnected);
        Assert.Equal("Profiles: Personal, Company", chromeRow.ProfilesText);
        Assert.Contains(chromeRow.Limits, l => l.Contains("only while the Lifeboat extension is paired"));
        Assert.False(chromeRow.CanConnect);
        Assert.True(chromeRow.CanDisconnect);

        var edgeRow = settings.Browsers.Single(b => b.Id == BrowserId.Edge);
        Assert.Equal("Not installed", edgeRow.StatusText);
        Assert.False(edgeRow.CanConnect);
        Assert.Equal(FixKind.DownloadBrowser, edgeRow.Fix!.Kind);

        var operaRow = settings.Browsers.Single(b => b.Id == BrowserId.Opera);
        Assert.True(operaRow.CanConnect);
        Assert.Contains(operaRow.Limits, l => l.Contains("cannot pair with the extension"));
    }

    [Fact]
    public async Task The_download_button_for_a_missing_browser_opens_its_page_in_a_browser_the_user_has()
    {
        var chrome = FakeBrowserDriver.Chrome();
        var missing = FakeBrowserDriver.Edge(installed: false, running: false);
        await using var world = new AppWorld(chrome, missing);
        await world.StartAsync(BrowserId.Chrome);
        world.App.ShowSettings();
        var settings = world.Windows.Showing<SettingsViewModel>()!;
        await settings.LoadAsync();

        await settings.RunFixCommand.ExecuteAsync(settings.Browsers.Single(b => b.Id == BrowserId.Edge));

        Assert.Equal("https://www.microsoft.com/edge/download", chrome.Calls.OfType<FakeBrowserDriver.Call.Open>().Single().Request.Url.ToString());
    }

    [Fact]
    public async Task While_a_shortcut_is_being_recorded_no_hotkey_is_registered_so_that_the_key_press_reaches_settings()
    {
        var (world, settings) = await OpenAsync();
        await using var _ = world;
        var before = world.Platform.Hotkeys.Registered.Values.ToHashSet();
        Assert.NotEmpty(before);
        var row = settings.Shortcuts.Single(s => s.CommandId == CommandIds.SidebarToggle);

        settings.RecordShortcutCommand.Execute(row);
        Assert.Empty(world.Platform.Hotkeys.Registered);
        Assert.True(world.App.Hotkeys.IsPaused);
        // A change to settings elsewhere must not bring them back while the row is still waiting.
        world.App.Hotkeys.Apply();
        Assert.Empty(world.Platform.Hotkeys.Registered);
        // A refused combination keeps the row waiting, and the hotkeys paused.
        Assert.False(settings.OfferKey(new KeyChord(HotkeyModifiers.None, 'A')));
        Assert.Empty(world.Platform.Hotkeys.Registered);

        settings.CancelRecording();
        Assert.False(world.App.Hotkeys.IsPaused);
        Assert.Equal(before, world.Platform.Hotkeys.Registered.Values.ToHashSet());

        // Pressing Change twice stops recording; taking a key ends it; closing settings ends it. Each brings the hotkeys back.
        settings.RecordShortcutCommand.Execute(row);
        settings.RecordShortcutCommand.Execute(row);
        Assert.False(settings.IsRecordingShortcut);
        Assert.Equal(before, world.Platform.Hotkeys.Registered.Values.ToHashSet());

        settings.RecordShortcutCommand.Execute(settings.Shortcuts.Single(s => s.CommandId == CommandIds.SidebarToggle));
        Assert.True(settings.OfferKey(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'B')));
        Assert.Contains(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'B'), world.Platform.Hotkeys.Registered.Values);
        Assert.Equal(before.Count, world.Platform.Hotkeys.Registered.Count);

        settings.RecordShortcutCommand.Execute(settings.Shortcuts.Single(s => s.CommandId == CommandIds.CommandBarOpen));
        Assert.Empty(world.Platform.Hotkeys.Registered);
        settings.NotifyClosed();
        Assert.Equal(before.Count, world.Platform.Hotkeys.Registered.Count);
    }

    [Fact]
    public async Task A_shortcut_is_rebound_by_pressing_the_new_keys_and_takes_effect_at_once()
    {
        var (world, settings) = await OpenAsync();
        await using var _ = world;
        var row = settings.Shortcuts.Single(s => s.CommandId == CommandIds.SidebarToggle);
        Assert.Equal("Ctrl + Alt + S", row.ShortcutText);
        Assert.True(row.IsDefault);

        settings.RecordShortcutCommand.Execute(row);
        Assert.True(row.IsRecording);
        Assert.True(settings.IsRecordingShortcut);
        Assert.Equal("Press the new shortcut…", row.RecordLabel);
        Assert.False(settings.OfferKey(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 0x11))); // Still holding only modifiers.
        Assert.True(settings.OfferKey(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'B')));

        row = settings.Shortcuts.Single(s => s.CommandId == CommandIds.SidebarToggle);
        Assert.Equal("Ctrl + Alt + B", row.ShortcutText);
        Assert.False(row.IsRecording);
        Assert.False(settings.IsRecordingShortcut);
        Assert.True(row.CanReset);
        Assert.Contains(world.Platform.Hotkeys.Registered.Values, c => c == new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'B'));
        Assert.Equal(Shortcut.Parse("Ctrl+Alt+B"), world.App.Commands.Shortcuts.For(CommandIds.SidebarToggle));

        settings.ResetShortcutCommand.Execute(row);
        Assert.Equal("Ctrl + Alt + S", settings.Shortcuts.Single(s => s.CommandId == CommandIds.SidebarToggle).ShortcutText);

        settings.ClearShortcutCommand.Execute(settings.Shortcuts.Single(s => s.CommandId == CommandIds.SidebarToggle));
        row = settings.Shortcuts.Single(s => s.CommandId == CommandIds.SidebarToggle);
        Assert.Equal("None", row.ShortcutText);
        Assert.DoesNotContain(world.Platform.Hotkeys.Registered.Values, c => c == new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'S'));
    }

    [Fact]
    public async Task A_shortcut_two_commands_share_is_shown_as_a_conflict_on_both_saying_which_one_the_key_works_for()
    {
        var (world, settings) = await OpenAsync();
        await using var _ = world;

        settings.RecordShortcutCommand.Execute(settings.Shortcuts.Single(s => s.CommandId == CommandIds.ArchiveOpen));
        Assert.True(settings.OfferKey(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'S'))); // The sidebar's key.

        var archive = settings.Shortcuts.Single(s => s.CommandId == CommandIds.ArchiveOpen);
        var sidebar = settings.Shortcuts.Single(s => s.CommandId == CommandIds.SidebarToggle);
        Assert.True(archive.HasProblem);
        Assert.True(sidebar.HasProblem);
        Assert.Contains("Show or hide the sidebar", archive.Conflict);
        Assert.Contains("Open the archive", sidebar.Conflict);
        Assert.Single(new[] { archive, sidebar }, r => r.Conflict!.Contains("The key works for this command"));
        Assert.Contains(archive.Problem!, archive.AutomationName);

        // Changing one of them clears the conflict on both.
        settings.RecordShortcutCommand.Execute(archive);
        settings.OfferKey(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'Y'));
        Assert.All(settings.Shortcuts, s => Assert.Null(s.Conflict));
    }

    [Fact]
    public async Task Keys_Windows_keeps_for_itself_and_keys_you_type_with_are_refused_with_the_reason_and_recording_goes_on()
    {
        var (world, settings) = await OpenAsync();
        await using var _ = world;
        var row = settings.Shortcuts.Single(s => s.CommandId == CommandIds.ArchiveOpen);
        settings.RecordShortcutCommand.Execute(row);

        Assert.False(settings.OfferKey(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 0x2E))); // Ctrl+Alt+Del
        Assert.Contains("Windows keeps", row.Message);
        Assert.False(settings.OfferKey(new KeyChord(HotkeyModifiers.Shift, 'A')));
        Assert.Contains("Add Ctrl or Alt", row.Message);
        Assert.False(settings.OfferKey(new KeyChord(HotkeyModifiers.None, 'A')));
        Assert.True(row.IsRecording);
        Assert.Equal("Ctrl + Alt + Y", row.ShortcutText);

        settings.CancelRecording();
        Assert.False(row.IsRecording);
        Assert.False(settings.OfferKey(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'K'))); // Nobody is recording.
        Assert.Equal("Ctrl + Alt + Y", settings.Shortcuts.Single(s => s.CommandId == CommandIds.ArchiveOpen).ShortcutText);
    }

    [Fact]
    public async Task A_shortcut_Windows_would_not_register_is_marked_on_its_row()
    {
        await using var world = AppWorld.WithChromeAndEdge(out _, out _);
        world.Platform.Hotkeys.Taken.Add(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'Y'));
        await world.StartAsync();
        world.App.ShowSettings();
        var settings = world.Windows.Showing<SettingsViewModel>()!;

        var row = settings.Shortcuts.Single(s => s.CommandId == CommandIds.ArchiveOpen);
        Assert.Contains("already taken", row.Failure);
        Assert.True(row.HasProblem);
        Assert.All(settings.Shortcuts.Where(s => s.CommandId != CommandIds.ArchiveOpen), s => Assert.Null(s.Failure));

        // Freed by the other app and rebound, the mark goes.
        settings.RecordShortcutCommand.Execute(row);
        settings.OfferKey(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt, 'H'));
        Assert.Null(settings.Shortcuts.Single(s => s.CommandId == CommandIds.ArchiveOpen).Failure);
    }

    [Fact]
    public async Task General_settings_write_through_to_the_document_or_to_this_PCs_own_preferences()
    {
        var (world, settings) = await OpenAsync();
        await using var _ = world;

        settings.Appearance = settings.Appearances.Single(a => a.Id == "dark");
        settings.SidebarMode = settings.SidebarModes.Single(m => m.Id == "dockedRight");
        settings.CompactSidebar = true;
        settings.ShowInTaskbar = false;
        settings.FloatingSidebarOnTop = false;
        settings.SearchEngine = "https://search.example.com/?q=%s";

        var stored = world.Session.Document.Settings;
        Assert.Equal(("dark", "dockedRight", true, "https://search.example.com/?q=%s"), (stored.Appearance, stored.SidebarMode, stored.CompactSidebar, stored.SearchEngine));
        Assert.True(world.Sidebar.IsCompact);
        Assert.False(world.Preferences.ShowInTaskbar);
        Assert.False(world.Preferences.FloatingSidebarOnTop);
        // Taskbar presence is this PC's business: it is not in the file that travels.
        Assert.DoesNotContain("showInTaskbar", File.ReadAllText(world.Store.DocumentPath));

        settings.SearchEngine = "search.example.com";
        Assert.True(settings.HasSearchEngineError);
        Assert.Equal("https://search.example.com/?q=%s", world.Session.Document.Settings.SearchEngine);
        settings.SearchEngine = "";
        Assert.False(settings.HasSearchEngineError);
        Assert.NotEqual("https://search.example.com/?q=%s", world.Session.Document.Settings.SearchEngine);
    }

    [Fact]
    public async Task Start_at_login_can_be_changed_in_settings_at_any_time()
    {
        var (world, settings) = await OpenAsync();
        await using var _ = world;
        Assert.False(settings.StartAtLogin);

        settings.StartAtLogin = true;
        Assert.True(world.Services.StartAtLogin.IsEnabled);
        Assert.Contains("--background", world.Platform.Registry.GetString(RegistryHive.CurrentUser, StartAtLogin.RunKey, StartAtLogin.ValueName));

        settings.StartAtLogin = false;
        Assert.False(world.Services.StartAtLogin.IsEnabled);
    }

    [Fact]
    public async Task Settings_say_plainly_what_Lifeboat_is_and_that_nothing_leaves_the_PC()
    {
        var (world, settings) = await OpenAsync();
        await using var _ = world;

        Assert.Contains("Lifeboat is not a browser", settings.AboutText);
        Assert.Contains("no telemetry", settings.AboutText);
        Assert.Equal(world.Directory.Path, settings.DataFolder);
        settings.OpenDataFolderCommand.Execute(null);
        Assert.Equal([world.Directory.Path], world.Platform.Opener.Opened);
        Assert.Contains("AltGr", settings.ShortcutsNote);
        Assert.Contains("follows the browser window", settings.DockingNote);
    }

    [Fact]
    public async Task Only_one_settings_window_exists_and_closing_it_lets_go_of_everything_it_held()
    {
        var (world, settings) = await OpenAsync();
        await using var _ = world;

        world.App.ShowSettings();
        Assert.Same(settings, world.Windows.Showing<SettingsViewModel>());
        Assert.Single(world.Windows.Open.OfType<SettingsViewModel>());

        settings.RecordShortcutCommand.Execute(settings.Shortcuts[0]);
        settings.CloseCommand.Execute(null);
        Assert.Null(world.Windows.Showing<SettingsViewModel>());
        Assert.False(settings.IsRecordingShortcut);

        world.App.ShowSettings();
        Assert.NotSame(settings, world.Windows.Showing<SettingsViewModel>());
    }
}

public class ControllerTests
{
    [Fact]
    public async Task Started_by_the_user_the_sidebar_shows_and_started_at_sign_in_it_stays_as_it_was_left()
    {
        await using var byUser = AppWorld.WithChromeAndEdge(out _, out _);
        await byUser.Session.CompleteSetupAsync([BrowserId.Chrome]);
        byUser.Preferences.SidebarVisible = false;
        await byUser.App.StartAsync(LaunchRequest.Empty);
        Assert.True(byUser.Sidebar.IsVisible);

        await using var atSignIn = AppWorld.WithChromeAndEdge(out _, out _);
        await atSignIn.Session.CompleteSetupAsync([BrowserId.Chrome]);
        atSignIn.Preferences.SidebarVisible = false;
        await atSignIn.App.StartAsync(LaunchRequest.Parse(["--background"]));
        Assert.False(atSignIn.Sidebar.IsVisible);
        Assert.Empty(atSignIn.Windows.Open);
    }

    [Fact]
    public async Task Starting_Lifeboat_again_brings_the_sidebar_forward_and_a_background_start_does_not()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.Sidebar.IsVisible = false;

        world.App.Receive(new HandoffMessage([], true, null));
        Assert.False(world.Sidebar.IsVisible);

        world.App.Receive(new HandoffMessage([], false, null));
        Assert.True(world.Sidebar.IsVisible);
    }

    [Fact]
    public async Task A_link_handed_to_the_first_launch_is_opened_once_the_app_is_up()
    {
        await using var world = AppWorld.WithChromeAndEdge(out var chrome, out _);
        await world.Session.CompleteSetupAsync([BrowserId.Chrome]);
        world.Session.CreateSpace("Work", "chrome");

        await world.App.StartAsync(LaunchRequest.Parse(["--link", "--", "https://news.example.com/article"]), new SourceApp("slack.exe", "Slack"));

        Assert.Equal("https://news.example.com/article", chrome.State.Windows.Single(w => w.Kind == WindowKind.App).Tabs.Single().Url);
    }

    [Fact]
    public async Task What_the_tray_icon_offers_works_before_setup_too()
    {
        await using var world = AppWorld.WithChromeAndEdge(out _, out _);
        await world.App.StartAsync(LaunchRequest.Parse(["--background"]));
        Assert.NotNull(world.Windows.Showing<SetupViewModel>());
        world.Windows.Showing<SetupViewModel>()!.FinishCommand.Execute(null);

        world.App.ShowSidebar();
        Assert.NotNull(world.Windows.Showing<SetupViewModel>()); // No sidebar before setup: setup comes forward instead.
        world.App.ToggleSidebar();
        Assert.Single(world.Windows.Open.OfType<SetupViewModel>());

        var quit = 0;
        world.App.QuitRequested += () => quit++;
        world.App.Quit();
        Assert.Equal(1, quit);
    }

    [Fact]
    public async Task Registry_entries_written_earlier_follow_the_app_when_it_has_moved_and_nothing_new_is_written()
    {
        await using var world = AppWorld.WithChromeAndEdge(out _, out _);
        await world.Session.CompleteSetupAsync([BrowserId.Chrome]);
        new DefaultBrowserRegistration(world.Platform.Registry, @"C:\Old\Lifeboat.exe").Register();
        new StartAtLogin(world.Platform.Registry, @"C:\Old\Lifeboat.exe").SetEnabled(true);

        await world.App.StartAsync(LaunchRequest.Parse(["--background"]));

        Assert.True(world.Services.DefaultBrowser.IsRegistered);
        Assert.Equal(world.Services.StartAtLogin.Command, world.Platform.Registry.GetString(RegistryHive.CurrentUser, StartAtLogin.RunKey, StartAtLogin.ValueName));
        Assert.DoesNotContain(world.Platform.Registry.Values.Values, v => v.Contains(@"C:\Old", StringComparison.Ordinal));

        await using var fresh = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        Assert.False(fresh.Services.DefaultBrowser.IsRegistered);
        Assert.False(fresh.Services.StartAtLogin.IsEnabled);
    }

    [Fact]
    public async Task With_pairing_switched_off_the_pairing_host_is_not_registered()
    {
        await using var world = AppWorld.WithChromeAndEdge(out _, out _);
        world.Platform.Files.AddFile(FakePlatform.HostPath).AddFile(FakePlatform.ChromePath);
        await world.Session.CompleteSetupAsync([BrowserId.Chrome]);
        world.Session.SetModuleEnabled(Modules.Pairing, false);

        await world.App.StartAsync(LaunchRequest.Parse(["--background"]));

        // Only Lifeboat's own lifeboat:// scheme (X4) is written; no browser is told where a pairing host is.
        Assert.DoesNotContain(world.Platform.Registry.Values.Keys, key => key.Contains("NativeMessagingHosts", StringComparison.OrdinalIgnoreCase));
        Assert.All(world.Platform.Registry.Values.Keys, key => Assert.Contains(@"Software\Classes\lifeboat", key, StringComparison.OrdinalIgnoreCase));
    }

    [Fact]
    public async Task A_failure_nobody_awaits_is_shown_in_the_notice_strip_and_kept_in_its_history()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddPin(work, "Mail", "https://mail.example.com/");
        chrome.SimFail(FakeBrowserDriver.Operation.Open, new DriverException(DriverErrorKind.TimedOut));

        await world.Sidebar.ActivateRowCommand.ExecuteAsync(world.Sidebar.Pinned.Single());

        Assert.True(world.App.Notices.HasMessage);
        Assert.Single(world.App.Notices.History);
        world.App.Notices.DismissCommand.Execute(null);
        Assert.False(world.App.Notices.HasMessage);
        Assert.Single(world.App.Notices.History);
    }

    [Fact]
    public async Task Commands_reach_the_clipboard_and_the_notice_strip_through_the_shell()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();

        world.App.SetClipboardText("https://example.com/");
        world.App.Notify("Something to know.", new FixAction(FixKind.OpenSystemSettings, "Open Windows settings"));

        Assert.Equal("https://example.com/", world.Platform.Clipboard.Text);
        Assert.Equal("Something to know.", world.App.Notices.Message);
        Assert.Equal("Open Windows settings", world.App.Notices.FixLabel);
        await world.App.Notices.RunFixCommand.ExecuteAsync();
        Assert.Equal([DefaultBrowserRegistration.SettingsPage], world.Platform.Opener.Opened);
    }

    [Fact]
    public async Task Stopping_writes_what_is_unsaved_and_leaves_the_browsers_exactly_as_they_are()
    {
        var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/"), ("Mail", "https://mail.example.com/")]);
        chrome.ResetCalls();
        var timers = world.Clock.TimerCount;
        Assert.True(timers >= 1);

        await world.App.DisposeAsync();

        Assert.Equal(0, world.Clock.TimerCount);
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.CloseTab or FakeBrowserDriver.Call.CloseWindow);
        Assert.Equal(2, chrome.State.Windows.Single().Tabs.Count);
        Assert.Contains(work.Id, File.ReadAllText(Path.Combine(world.Directory.Path, "lifeboat.json")));
        world.Directory.Dispose();
    }
}

public class PairingTests
{
    [Fact]
    public async Task The_pairing_question_is_asked_in_a_window_and_the_answer_goes_back_to_the_one_who_asked()
    {
        var windows = new FakeWindowManager();
        var confirmer = new PairingConfirmer(new ImmediateDispatcher(), windows);
        var chrome = FakeBrowserDriver.Chrome().Descriptor;

        var asking = confirmer.ConfirmAsync(chrome, "Company");
        var question = windows.Showing<PairingConfirmationViewModel>()!;
        Assert.Equal(IPairingConfirmation.Question(chrome), question.Question);
        Assert.Contains("Google Chrome", question.Question);
        Assert.Equal("Profile: Company", question.ProfileText);
        Assert.Contains("Your data stays on this PC", question.Explanation);
        Assert.False(asking.IsCompleted);
        question.PairCommand.Execute(null);
        Assert.True(await asking);
        Assert.Empty(windows.Open);

        var declining = confirmer.ConfirmAsync(chrome, null);
        var second = windows.Showing<PairingConfirmationViewModel>()!;
        Assert.False(second.HasProfile);
        second.DeclineCommand.Execute(null);
        Assert.False(await declining);

        // Closing the window without answering is a no.
        var closing = confirmer.ConfirmAsync(chrome, null);
        windows.Close(windows.Showing<PairingConfirmationViewModel>()!);
        Assert.False(await closing);

        // When the extension goes away while the question is up, the window goes too.
        using var cancel = new CancellationTokenSource();
        var cancelled = confirmer.ConfirmAsync(chrome, null, cancel.Token);
        Assert.NotNull(windows.Showing<PairingConfirmationViewModel>());
        cancel.Cancel();
        Assert.False(await cancelled);
        Assert.Empty(windows.Open);
    }

    [Fact]
    public async Task Given_both_are_installed_when_the_extension_connects_the_user_is_asked_once_and_once_paired_a_tab_opened_in_Chrome_appears_in_the_sidebar_within_200_ms()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        world.Session.CreateSpace("Work", "chrome");
        Assert.True(world.App.Sidebar.HasProblem); // Not paired yet: the sidebar says so.
        await using var extension = world.Extension();
        extension.AddWindow(1, (11, "Docs", "https://docs.example.com/"));

        var hello = extension.HelloAsync("Company");
        await Wait.UntilAsync(() => world.Platform.Windows.Showing<PairingConfirmationViewModel>() is not null, "the pairing question");
        var question = world.Platform.Windows.Showing<PairingConfirmationViewModel>()!;
        Assert.Contains("Google Chrome", question.Question);
        Assert.Equal("Profile: Company", question.ProfileText);
        Assert.Empty(world.App.Sidebar.OpenTabs); // Nothing is shared before the user agrees.
        question.PairCommand.Execute(null);
        await hello;
        await extension.WaitForAsync(MessageTypes.PairConfirmed);

        await Wait.UntilAsync(() => world.App.Sidebar.OpenTabs.Count == 1, "the first tab list");
        Assert.False(world.App.Sidebar.HasProblem);
        Assert.Equal(["Docs"], TestUi.Read(() => world.App.Sidebar.OpenTabs.Select(t => t.Title).ToList()));

        var clock = System.Diagnostics.Stopwatch.StartNew();
        extension.OpenTab(1, "Q3 budget", "https://sheets.example.com/q3");
        await extension.SendSnapshotAsync();
        await Wait.UntilAsync(() => world.App.Sidebar.OpenTabs.Count == 2, "the new tab", 1000);
        clock.Stop();

        Assert.True(clock.Elapsed < TimeSpan.FromMilliseconds(200), clock.Elapsed.ToString());
        Assert.Contains(TestUi.Read(() => world.App.Sidebar.OpenTabs.ToList()), t => t.Title == "Q3 budget");
        Assert.Single(world.Platform.Windows.Log, l => l == "show:PairingConfirmationViewModel");

        // Settings show the pair and what it adds.
        var pairing = new PairingViewModel(world.App.Services, world.Parts.Tokens);
        var row = TestUi.Read(() => pairing.Browsers.Single(b => b.Id == BrowserId.Chrome));
        Assert.True(row.IsPaired);
        Assert.Equal("Paired", row.StateText);
        Assert.Contains("live tabs", row.CapabilitiesText);
        Assert.Contains("Split View", row.CapabilitiesText);
        Assert.Contains("Boost scripts", row.CapabilitiesText);
        Assert.True(row.CanUnpair);
    }

    [Fact]
    public async Task Declining_shares_nothing_and_settings_offer_to_ask_again()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        world.Session.CreateSpace("Work", "chrome");
        await using var extension = world.Extension();
        extension.AddWindow(1, (11, "Docs", "https://docs.example.com/"));

        var hello = extension.HelloAsync();
        await Wait.UntilAsync(() => world.Platform.Windows.Showing<PairingConfirmationViewModel>() is not null, "the pairing question");
        world.Platform.Windows.Showing<PairingConfirmationViewModel>()!.DeclineCommand.Execute(null);
        await hello;
        await extension.WaitForAsync(MessageTypes.PairDeclined);

        Assert.Empty(world.App.Sidebar.OpenTabs);
        Assert.Null(extension.Token);
        var pairing = new PairingViewModel(world.App.Services, world.Parts.Tokens);
        await Wait.UntilAsync(() =>
        {
            pairing.Refresh();
            return pairing.Browsers.Single(b => b.Id == BrowserId.Chrome).StateText == "Declined";
        }, "the declined state");
        Assert.True(TestUi.Read(() => pairing.Browsers.Single(b => b.Id == BrowserId.Chrome).CanPairAgain));
    }

    [Fact]
    public async Task Given_the_extension_goes_away_then_the_app_loses_no_data_and_says_what_is_missing_and_unpairing_forgets_it()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        var work = world.Session.CreateSpace("Work", "chrome");
        world.Session.Edit(e => ItemEditing.AddPin(e, work.Id, "https://mail.example.com/", "Mail"));
        var extension = world.Extension();
        extension.AddWindow(1, (11, "Docs", "https://docs.example.com/"));
        var hello = extension.HelloAsync();
        await Wait.UntilAsync(() => world.Platform.Windows.Showing<PairingConfirmationViewModel>() is not null, "the pairing question");
        world.Platform.Windows.Showing<PairingConfirmationViewModel>()!.PairCommand.Execute(null);
        await hello;
        await Wait.UntilAsync(() => world.App.Sidebar.OpenTabs.Count == 1, "the tab list");
        var pairing = new PairingViewModel(world.App.Services, world.Parts.Tokens);

        await extension.DisposeAsync(); // The extension is removed, or its browser quits.

        await Wait.UntilAsync(() => world.App.Sidebar.OpenTabs.Count == 0, "the tab list to empty");
        Assert.Equal(["Mail"], world.App.Sidebar.Pinned.Select(p => p.Title));
        Assert.NotNull(world.Session.Document.Space(work.Id));
        await Wait.UntilAsync(() =>
        {
            pairing.Refresh();
            return !pairing.Browsers.Single(b => b.Id == BrowserId.Chrome).IsPaired;
        }, "the pairing row to change");
        var row = pairing.Browsers.Single(b => b.Id == BrowserId.Chrome);
        Assert.Equal("Paired before. The extension is not connected now.", row.StateText);
        Assert.True(row.CanUnpair);
        // Links still open: the launcher needs no extension.
        world.Platform.Processes.Started.Clear();
        await world.App.Sidebar.ActivateRowCommand.ExecuteAsync(world.App.Sidebar.Pinned.Single());
        Assert.Contains("https://mail.example.com/", world.LastCommandLine);

        await pairing.UnpairCommand.ExecuteAsync(row);
        Assert.False(world.Parts.Tokens!.HasAny(BrowserId.Chrome));
        Assert.Equal("The extension is not connected", pairing.Browsers.Single(b => b.Id == BrowserId.Chrome).StateText);
    }

    [Fact]
    public async Task Paired_the_sidebar_gains_media_rows_and_split_rows_and_drives_them_through_the_extension()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        world.Session.CreateSpace("Work", "chrome");
        var sidebar = world.App.Sidebar;
        Assert.False(sidebar.HasPlayers);
        Assert.False(sidebar.OffersSplit);
        await using var extension = world.Extension();
        extension.AddWindow(1, (11, "Docs", "https://docs.example.com/"), (12, "Sheet", "https://sheets.example.com/"), (13, "Radio", "https://radio.example.com/"));
        var hello = extension.HelloAsync();
        await Wait.UntilAsync(() => world.Platform.Windows.Showing<PairingConfirmationViewModel>() is not null, "the pairing question");
        world.Platform.Windows.Showing<PairingConfirmationViewModel>()!.PairCommand.Execute(null);
        await hello;
        await Wait.UntilAsync(() => sidebar.OpenTabs.Count == 3, "the tab list");
        Assert.True(sidebar.OffersSplit);

        // Something starts playing in a background tab.
        await extension.SendAsync(MessageTypes.MediaState, new JsonObject
        {
            ["players"] = new JsonArray(new JsonObject
            {
                ["tabId"] = 13, ["title"] = "Morning show", ["artist"] = "Example Radio", ["playing"] = true, ["muted"] = false, ["hasNext"] = true,
                ["hasPrevious"] = false, ["canPictureInPicture"] = false, ["inPictureInPicture"] = false,
            }),
        });
        await Wait.UntilAsync(() => sidebar.Players.Count == 1, "the media row");
        var player = sidebar.Players.Single();
        Assert.Equal(("Morning show", "Example Radio", true), (player.Title, player.Artist, player.IsPlaying));
        Assert.Equal("Pause Morning show", player.PlayPauseLabel);
        Assert.Contains("playing", player.AutomationName);

        await sidebar.MediaCommand.ExecuteAsync(new MediaRequest(player, MediaAction.Pause));
        await Wait.UntilAsync(() => extension.Commands.Any(c => c.Name == CommandNames.MediaControl), "the pause command");
        var pause = extension.Commands.Single(c => c.Name == CommandNames.MediaControl);
        Assert.Equal("pause", pause.Args["action"]!.GetValue<string>());
        Assert.DoesNotContain(extension.Commands, c => c.Name == CommandNames.TabsFocus); // The tab stays in the background.

        // The browser shows two tabs side by side: one row, two halves.
        extension.Tab(11)["splitWith"] = 12;
        extension.Tab(12)["splitWith"] = 11;
        await extension.SendSnapshotAsync();
        await Wait.UntilAsync(() => sidebar.OpenTabs.Count == 2, "the paired row");
        var pair = sidebar.OpenTabs.Single(t => t.IsSplit);
        Assert.Equal(("Docs", "Sheet"), (pair.Title, pair.PartnerTitle));
        Assert.Contains("Docs beside Sheet, split view", pair.AutomationName);

        await sidebar.UnsplitCommand.ExecuteAsync(pair);
        await Wait.UntilAsync(() => extension.Commands.Any(c => c.Name == CommandNames.SplitRemove), "the unsplit command");

        // With the features switched off in settings the rows go, paired or not.
        world.Session.SetModuleEnabled(Modules.Media, false);
        world.Session.SetModuleEnabled(Modules.SplitView, false);
        await Wait.UntilAsync(() => !sidebar.HasPlayers && sidebar.OpenTabs.Count == 3, "the rows to go");
        Assert.False(sidebar.OffersSplit);
    }

    [Fact]
    public async Task Pairing_status_lists_every_browser_with_what_stands_in_the_way()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        var pairing = new PairingViewModel(world.App.Services, world.Parts.Tokens);
        pairing.Attach(world.App.Pairing);

        var chrome = pairing.Browsers.Single(b => b.Id == BrowserId.Chrome);
        Assert.Equal("The extension is not connected", chrome.StateText);
        Assert.True(chrome.CanInstallExtension);
        Assert.Null(chrome.Note);
        Assert.Equal("Not installed", pairing.Browsers.Single(b => b.Id == BrowserId.Edge).StateText);
        var opera = pairing.Browsers.Single(b => b.Id == BrowserId.Opera);
        Assert.Contains("cannot pair", opera.Note);
        Assert.False(pairing.HasHostProblem);
        Assert.True(pairing.IsModuleOn);
        Assert.Contains("Either one keeps working without the other", pairing.Explanation);

        world.Platform.Processes.Started.Clear();
        await pairing.InstallExtensionCommand.ExecuteAsync(chrome);
        Assert.Contains("https://chromewebstore.google.com/detail/", world.LastCommandLine);

        // The host missing from the app's folder is said once, at the top.
        world.Platform.Files.DeleteFile(FakePlatform.HostPath);
        pairing.Refresh();
        Assert.Contains("lifeboat-host.exe is missing", pairing.HostProblem);
    }
}

/// <summary>Found by the UI walk-through on Windows.</summary>
public class SpaceEditorPreviewTests
{
    [Fact]
    public async Task The_preview_in_the_new_Space_editor_shows_the_first_letter_of_the_name_as_it_is_typed()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.App.PromptNewSpace();
        var editor = world.Windows.Showing<SpaceEditorViewModel>()!;
        var raised = new List<string?>();
        editor.PropertyChanged += (_, e) => raised.Add(e.PropertyName);

        editor.Name = "Work";

        Assert.Contains(nameof(SpaceEditorViewModel.IconPreview), raised);
        Assert.Equal("W", editor.IconPreview);
        raised.Clear();
        editor.Icon = "🚀";
        Assert.Contains(nameof(SpaceEditorViewModel.IconPreview), raised);
        Assert.Equal("🚀", editor.IconPreview);
    }
}
