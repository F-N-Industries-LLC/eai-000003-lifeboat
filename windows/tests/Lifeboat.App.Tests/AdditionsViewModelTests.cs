using System.Security.Cryptography;
using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;
using Lifeboat.Core.Archive;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Diagnostics;
using Lifeboat.Core.Links;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;
using Lifeboat.Launch;

namespace Lifeboat.App.Tests;

// Build document section X at the level of the app: the view models and the controller, over fake
// browsers and a fake Windows. The libraries' side of each item is in Lifeboat.Core.Tests/AdditionsTests.cs.

internal static class X
{
    public static SettingsViewModel Settings(AppWorld world)
    {
        world.App.ShowSettings();
        return world.Windows.Showing<SettingsViewModel>()!;
    }

    public static KeyChord Chord(string shortcut) => VirtualKeys.ToChord(Shortcut.Parse(shortcut)!.Value)!.Value;

    /// <summary>The same services with the Arc-running check replaced.</summary>
    public static AppServices WithArcRunning(AppServices s, Func<bool> isArcRunning) => new()
    {
        Session = s.Session, Commands = s.Commands, CommandBar = s.CommandBar, Ui = s.Ui, Notices = s.Notices, Clipboard = s.Clipboard, Opener = s.Opener,
        Dialogs = s.Dialogs, Windows = s.Windows, Appearance = s.Appearance, Preferences = s.Preferences, DefaultBrowser = s.DefaultBrowser,
        StartAtLogin = s.StartAtLogin, ExtensionIds = s.ExtensionIds, NativeHost = s.NativeHost, Hotkeys = s.Hotkeys, MiniWindows = s.MiniWindows,
        IsArcRunning = isArcRunning, FindArcSidebars = () => [],
    };
}

public class X1ArcImportAnywayTests
{
    [Fact]
    public async Task Given_Arc_is_running_when_the_user_chooses_Import_anyway_then_the_preview_is_shown_with_a_note_that_the_copy_may_be_seconds_old_and_Arcs_file_is_unchanged()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var import = new ArcImportViewModel(X.WithArcRunning(world.Services, () => true));
        var file = Repository.Fixture("arc", "simple.json");
        var before = SHA256.HashData(File.ReadAllBytes(file));

        import.Read(file, null);
        Assert.True(import.ArcIsRunning);
        Assert.False(import.IsPreviewing);
        Assert.Empty(import.Spaces);
        Assert.Contains("a few seconds old", import.ImportAnywayNote);

        import.ImportAnywayCommand.Execute(null);

        Assert.True(import.IsPreviewing);
        Assert.NotEmpty(import.Spaces);
        Assert.Equal(before, SHA256.HashData(File.ReadAllBytes(file)));
    }
}

public class X2OtherImportsTests
{
    private static async Task<(AppWorld World, Space Work)> StartAsync()
    {
        var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        return (world, work);
    }

    [Fact]
    public async Task A_bookmarks_file_is_previewed_into_the_active_Space_imported_on_confirm_and_one_Undo_takes_it_back()
    {
        var (world, work) = await StartAsync();
        await using var _w = world;
        Assert.True(await world.Services.Commands.RunAsync(CommandIds.ImportBookmarks));
        var import = world.Windows.Showing<FileImportViewModel>()!;
        world.Platform.Dialogs.OpenAnswer = Repository.Fixture("bookmarks-html", "chrome.html");

        import.ChooseFileCommand.Execute(null);

        Assert.True(import.IsBookmarks);
        Assert.Equal(work.Id, import.TargetSpace!.Id);
        Assert.Contains(import.Summary, line => line.Contains("12 pinned tabs", StringComparison.Ordinal) && line.Contains("into Work", StringComparison.Ordinal));
        Assert.Equal(15, import.Preview.Count);
        Assert.Empty(world.Session.Document.Items); // Nothing changes before Import.

        import.ImportCommand.Execute(null);

        Assert.Equal(15, world.Session.Document.Items.Count(i => i.SpaceId == work.Id));
        Assert.True(await world.Services.Commands.RunAsync(CommandIds.EditUndo));
        Assert.Empty(world.Session.Document.Items);
    }

    [Fact]
    public async Task A_second_import_of_the_same_file_adds_nothing_and_says_so()
    {
        var (world, _) = await StartAsync();
        await using var _w = world;
        var first = new FileImportViewModel(world.Services);
        first.Read(Repository.Fixture("bookmarks-html", "chrome.html"));
        first.ImportCommand.Execute(null);
        var count = world.Session.Document.Items.Count;

        var second = new FileImportViewModel(world.Services);
        second.Read(Repository.Fixture("bookmarks-html", "chrome.html"));

        Assert.False(second.CanImport);
        Assert.Contains(second.Summary, l => l.Contains("already here", StringComparison.Ordinal));
        Assert.Equal(count, world.Session.Document.Items.Count);
    }

    [Fact]
    public async Task A_Spaces_export_lists_its_Spaces_with_ticks_and_imports_only_the_ticked_ones()
    {
        var (world, _) = await StartAsync();
        await using var _w = world;
        var import = new FileImportViewModel(world.Services);

        import.Read(Repository.Fixture("search-spaces", "colours-and-icons.json"));
        Assert.True(import.IsSpaces);
        Assert.Equal(13, import.Spaces.Count);
        foreach (var row in import.Spaces.Skip(1)) row.IsTicked = false;
        import.ImportCommand.Execute(null);

        Assert.Equal(2, world.Session.Document.Spaces.Count); // Work, and the one ticked.
        Assert.Contains(world.Session.Document.Spaces, s => s.Name == import.Spaces[0].Name);
    }

    [Theory]
    [InlineData("bookmarks-html", "damaged-chrome-json.html", "format")]
    [InlineData("bookmarks-html", "damaged-empty.html", "format")]
    [InlineData("search-spaces", "damaged-newer-version.json", "version")]
    [InlineData("search-spaces", "damaged-no-spaces.json", "Space")]
    public async Task A_refused_file_names_the_part_that_failed_and_changes_nothing(string folder, string file, string names)
    {
        var (world, _) = await StartAsync();
        await using var _w = world;
        var before = File.ReadAllText(world.Store.DocumentPath);
        var import = new FileImportViewModel(world.Services);

        import.Read(Repository.Fixture(folder, file));

        Assert.True(import.HasProblem);
        Assert.Contains(names, import.Problem!, StringComparison.OrdinalIgnoreCase);
        Assert.False(import.CanImport);
        Assert.Equal(before, File.ReadAllText(world.Store.DocumentPath));
    }

    [Fact]
    public async Task Without_a_Space_a_bookmarks_file_has_nowhere_to_go_and_says_so()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var import = new FileImportViewModel(world.Services);
        import.Read(Repository.Fixture("bookmarks-html", "firefox.html"));
        Assert.False(import.HasTargetSpaces);
        Assert.False(import.CanImport);
        Assert.Contains(import.NoSpacesText, import.Summary);
    }
}

public class X3OpenWithTests
{
    [Fact]
    public async Task From_an_items_menu_the_user_picks_Edge_and_the_page_opens_there()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out var edge).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddPin(work, "Docs", "https://docs.example.com/");
        var row = world.Sidebar.Pinned.Single();

        world.Sidebar.OpenWithCommand.Execute(row);
        var picker = world.Windows.Showing<ChoicePickerViewModel>()!;
        Assert.Equal(["Open in a mini window", "Open in Google Chrome", "Open in Microsoft Edge"], picker.Choices.Select(c => c.Label).Where(l => !l.Contains("profile")));
        await picker.PickCommand.ExecuteAsync(picker.Choices.Single(c => c.Label == "Open in Microsoft Edge"));

        Assert.Equal("https://docs.example.com/", edge.State.Windows.SelectMany(w => w.Tabs).Single().Url);
        Assert.Null(world.Windows.Showing<ChoicePickerViewModel>());
    }

    [Fact]
    public async Task An_archive_entry_can_be_opened_elsewhere_and_a_page_with_nowhere_else_to_go_says_why()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out var edge).StartAsync();
        world.AddSpace("Work", "chrome");
        world.Archive.Add(new ArchiveEntry { Id = LifeboatJson.NewId(), Title = "Old", Url = "https://example.net/old", ClosedAt = world.Clock.GetUtcNow(), Reason = ArchiveReason.Manual });
        world.App.ShowArchive();
        var archive = world.Windows.Showing<ArchiveViewModel>()!;

        archive.OpenWithCommand.Execute(archive.Entries.Single());
        var picker = world.Windows.Showing<ChoicePickerViewModel>()!;
        await picker.PickCommand.ExecuteAsync(picker.Choices.Single(c => c.Label == "Open in Microsoft Edge"));
        Assert.Single(edge.State.Windows.SelectMany(w => w.Tabs));
        Assert.Equal(1, world.Archive.Count());

        world.Session.SetModuleEnabled(Modules.OpenInBrowser, false);
        Assert.Null(OpenWithActions.Ask(world.Services, "https://example.net/old", "Old"));
        Assert.Equal(OpenWithActions.NothingToOffer, world.App.Notices.Message);
    }
}

public class X4LifeboatSchemeTests
{
    [Fact]
    public async Task The_scheme_is_registered_under_the_current_user_at_start_pointing_at_this_app_and_nothing_goes_under_the_machine()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var registry = world.Platform.Registry;
        const string key = @"Software\Classes\lifeboat";

        Assert.Equal("", registry.GetString(RegistryHive.CurrentUser, key, "URL Protocol"));
        Assert.Equal("URL:Lifeboat link", registry.GetString(RegistryHive.CurrentUser, key));
        Assert.Equal($"\"{FakePlatform.ExePath}\" --link -- \"%1\"", registry.GetString(RegistryHive.CurrentUser, key + @"\shell\open\command"));
        Assert.Null(registry.GetString(RegistryHive.LocalMachine, key, "URL Protocol"));
        Assert.True(world.Services.DefaultBrowser.IsSchemeRegistered);
        Assert.False(world.Services.DefaultBrowser.IsDefault); // Registering the scheme never makes Lifeboat the default browser.

        world.Services.DefaultBrowser.Unregister();
        Assert.Null(registry.GetString(RegistryHive.CurrentUser, key, "URL Protocol"));
    }

    [Fact]
    public void A_link_after_the_double_dash_is_carried_to_the_app_and_never_read_as_a_switch()
    {
        var request = LaunchRequest.Parse(["--link", "--", "lifeboat://command/archive.open"]);
        Assert.Equal(["lifeboat://command/archive.open"], request.Links);
        var sneaky = LaunchRequest.Parse(["--link", "--", "--quit"]);
        Assert.False(sneaky.Quit);
        Assert.Empty(sneaky.Links);
    }

    [Fact]
    public async Task An_allowed_link_runs_and_a_refused_one_says_so_and_changes_nothing()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/"), ("C", "https://c.example.com/")]);

        await world.App.OpenLinksAsync(["lifeboat://command/archive.open"], null);
        Assert.NotNull(world.Windows.Showing<ArchiveViewModel>());

        Assert.True(await world.App.OpenLifeboatLinkAsync("lifeboat://space/Home"));
        Assert.Equal(home.Id, world.Session.ActiveSpaceId);

        var before = File.ReadAllText(world.Store.DocumentPath);
        var tabs = chrome.State.Windows.Sum(w => w.Tabs.Count);
        foreach (var refused in new[] { "lifeboat://command/sidebar.clear", "lifeboat://command/space.delete", "lifeboat://command/backup.export",
                     "lifeboat://open?url=javascript%3Aalert(1)", "lifeboat://space/Nowhere" })
        {
            Assert.False(await world.App.OpenLifeboatLinkAsync(refused));
            Assert.StartsWith("A Lifeboat link was refused", world.App.Notices.Message!);
        }
        Assert.Equal(before, File.ReadAllText(world.Store.DocumentPath));
        Assert.Equal(tabs, chrome.State.Windows.Sum(w => w.Tabs.Count));
        Assert.Null(world.Windows.Showing<ConfirmViewModel>());
    }

    /// <summary>A browser handed a profile directory it does not have creates it. A link never gets to do that.</summary>
    [Fact]
    public async Task A_link_naming_a_profile_the_browser_does_not_have_is_refused_and_opens_nothing()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        chrome.SimSetProfiles([new BrowserProfile("Default", "Sam"), new BrowserProfile("Profile 1", "Work")]);
        world.AddSpace("Work", "chrome");
        var calls = chrome.Calls.Count;

        Assert.False(await world.App.OpenLifeboatLinkAsync("lifeboat://open?url=https%3A%2F%2Fexample.com%2F&browser=chrome&profile=Profile%2099"));

        Assert.Equal(LifeboatLinks.Describe(LinkRefusal.UnknownProfile), world.App.Notices.Message);
        Assert.DoesNotContain(chrome.Calls.Skip(calls), c => c is FakeBrowserDriver.Call.Open or FakeBrowserDriver.Call.Launch);

        Assert.True(await world.App.OpenLifeboatLinkAsync("lifeboat://open?url=https%3A%2F%2Fexample.com%2F&browser=chrome&profile=Profile%201"));
        Assert.Contains(chrome.Calls.Skip(calls), c => c is FakeBrowserDriver.Call.Open { Request.Profile: "Profile 1" });
    }
}

public class X5SidebarComfortsTests
{
    [Fact]
    public async Task Compact_mode_shows_icons_only_on_its_shortcut_and_the_sidebar_narrows()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        Assert.True(world.Sidebar.IsFull);

        Assert.True(world.Platform.Hotkeys.Press(X.Chord("Ctrl+Alt+I")));
        await Wait.UntilAsync(() => world.Sidebar.IsCompact, "compact mode");

        Assert.False(world.Sidebar.IsFull);
        Assert.Equal(SidebarViewModel.CompactWidth, world.App.SidebarWidth);
        Assert.Equal("Show titles", world.Sidebar.CompactToggleLabel);
    }

    [Theory]
    [InlineData("small", 11.7)]
    [InlineData("medium", 13)]
    [InlineData("larger", 16.9)]
    public async Task The_text_size_setting_scales_the_sidebars_text(string size, double rowFont)
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var settings = X.Settings(world);
        settings.SidebarTextSize = settings.TextSizes.Single(t => t.Id == size);
        Assert.Equal(rowFont, world.Sidebar.RowFontSize);
    }

    [Fact]
    public async Task Resting_on_a_collapsed_folder_previews_its_pages_and_a_click_opens_one()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        var folder = world.AddFolder(work, "Reading");
        world.AddPin(work, "One", "https://one.example.com/", folder.Id);
        var inner = world.AddFolder(work, "Inner", folder.Id);
        world.AddPin(work, "Two", "https://two.example.com/", inner.Id);
        var row = world.Sidebar.Pinned.Single(r => r.Id == folder.Id);

        world.Sidebar.ShowFolderPreview(row); // Open folders have no preview.
        Assert.False(world.Sidebar.HasFolderPreview);

        world.Sidebar.ToggleFolderCommand.Execute(row);
        world.Sidebar.ShowFolderPreview(world.Sidebar.Pinned.Single(r => r.Id == folder.Id));
        Assert.Equal(["One", "Two"], world.Sidebar.FolderPreview.Select(p => p.Title));
        Assert.Equal("Reading", world.Sidebar.FolderPreviewTitle);

        await world.Sidebar.ActivateRowCommand.ExecuteAsync(world.Sidebar.FolderPreview[1]);
        Assert.Contains(chrome.State.Windows.SelectMany(w => w.Tabs), t => t.Url == "https://two.example.com/");

        world.Sidebar.HideFolderPreview();
        Assert.False(world.Sidebar.HasFolderPreview);
        world.Session.UpdateSettings(s => s.FolderHoverPreview = false);
        world.Sidebar.ShowFolderPreview(world.Sidebar.Pinned.Single(r => r.Id == folder.Id));
        Assert.False(world.Sidebar.HasFolderPreview);
    }

    [Fact]
    public async Task The_dock_and_float_buttons_on_the_sidebar_move_it()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.Sidebar.DockLeftCommand.Execute(null);
        Assert.True(world.Sidebar.IsDockedLeft);
        world.Sidebar.DockRightCommand.Execute(null);
        Assert.True(world.Sidebar.IsDockedRight);
        world.Sidebar.FloatCommand.Execute(null);
        Assert.True(world.Sidebar.IsFloating);
        Assert.Equal("floating", world.Session.Document.Settings.SidebarMode);
    }

    [Fact]
    public async Task The_Space_drawer_switches_reorders_and_adds()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        world.AddSpace("Play", "chrome");

        world.Sidebar.ToggleSpaceDrawerCommand.Execute(null);
        Assert.True(world.Sidebar.IsSpaceDrawerOpen);
        await world.Sidebar.PickSpaceInDrawerCommand.ExecuteAsync(world.Sidebar.Spaces.Single(s => s.Id == home.Id));
        Assert.Equal(home.Id, world.Session.ActiveSpaceId);
        Assert.False(world.Sidebar.IsSpaceDrawerOpen);

        world.Sidebar.MoveSpaceUpCommand.Execute(world.Sidebar.Spaces.Single(s => s.Id == home.Id));
        Assert.Equal(["Home", "Work", "Play"], world.Session.Document.SpacesInOrder().Select(s => s.Name));
        world.Sidebar.DropSpace(home.Id, world.Session.Document.SpacesInOrder().Last().Id, DropPosition.After);
        Assert.Equal(["Work", "Play", "Home"], world.Session.Document.SpacesInOrder().Select(s => s.Name));

        await world.Sidebar.NewSpaceCommand.ExecuteAsync(null);
        Assert.NotNull(world.Windows.Showing<SpaceEditorViewModel>());
    }

    [Fact]
    public void Resting_the_pointer_on_the_screen_edge_shows_the_sidebar_after_a_moment_and_only_once_per_visit()
    {
        var pointer = new FakePointerProbe();
        var windows = new FakeNativeWindows { WorkArea = new WindowFrame(0, 0, 1920, 1040) };
        var clock = new ManualClock();
        var mode = "floating";
        var revealed = 0;
        var edge = new EdgeReveal(pointer, windows, clock, () => mode, () => revealed++);
        Assert.True(edge.IsAvailable);

        pointer.Position = (0, 500);
        Assert.False(edge.Check());
        clock.Advance(EdgeReveal.Dwell - TimeSpan.FromMilliseconds(1));
        Assert.False(edge.Check()); // Passing over the edge on the way somewhere does nothing.
        clock.Advance(TimeSpan.FromMilliseconds(1));
        Assert.True(edge.Check());
        clock.Advance(TimeSpan.FromSeconds(2));
        Assert.False(edge.Check()); // Staying there does not keep revealing.
        Assert.Equal(1, revealed);

        pointer.Position = (900, 500);
        edge.Check();
        mode = "dockedRight";
        pointer.Position = (0, 500);
        clock.Advance(TimeSpan.FromSeconds(1));
        Assert.False(edge.Check()); // Docked right, the left edge is not the one.
        pointer.Position = (1919, 500);
        edge.Check();
        clock.Advance(EdgeReveal.Dwell);
        Assert.True(edge.Check());
        Assert.Equal(2, revealed);

        Assert.False(new EdgeReveal(null, windows, clock, () => mode, () => revealed++).IsAvailable);
    }

    [Fact]
    public async Task The_edge_option_watches_the_pointer_only_while_it_is_on()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var timers = world.Clock.TimerCount;
        Assert.False(world.Services.CanRevealAtEdge); // The fake platform of this world has no pointer probe.
        world.Session.UpdateSettings(s => s.SidebarEdgeReveal = true);
        Assert.Equal(timers, world.Clock.TimerCount); // Nothing to watch with: no timer.
        Assert.Contains("cannot", X.Settings(world).EdgeRevealNote, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Delete_folder_keeps_its_contents_and_Delete_folder_and_its_items_removes_all_with_one_Undo()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        var folder = world.AddFolder(work, "Reading");
        world.AddPin(work, "One", "https://one.example.com/", folder.Id);

        world.Sidebar.DeleteItemCommand.Execute(world.Sidebar.Pinned.Single(r => r.Id == folder.Id));
        Assert.Equal(["One"], world.Sidebar.Pinned.Select(r => r.Title));
        await world.Services.Commands.RunAsync(CommandIds.EditUndo);
        world.Sidebar.DeleteFolderAndItemsCommand.Execute(world.Sidebar.Pinned.Single(r => r.Id == folder.Id));
        Assert.Empty(world.Sidebar.Pinned);
        await world.Services.Commands.RunAsync(CommandIds.EditUndo);
        Assert.Equal(["Reading", "One"], world.Sidebar.Pinned.Select(r => r.Title));
    }
}

public class X9RecentTabPickerTests
{
    private static async Task<(AppWorld World, WindowSnapshot Chrome, WindowSnapshot Edge)> WorldAsync()
    {
        var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        world.AddSpace("Work", "chrome");
        world.AddSpace("Home", "edge");
        var c = chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/")]);
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome);
        chrome.SimActivateTab(c.Tabs[1].Ref);
        var e = edge.SimOpenWindow([("E", "https://e.example.com/")]);
        world.Session.NoteFrontmostBrowser(BrowserId.Edge);
        return (world, c, e);
    }

    [Fact]
    public async Task Holding_the_modifier_and_pressing_the_key_again_walks_back_and_letting_go_switches()
    {
        var (world, c, _) = await WorldAsync();
        await using var _w = world;
        world.Platform.Hook.HeldModifiers = HotkeyModifiers.Control | HotkeyModifiers.Alt;

        Assert.True(world.Platform.Hotkeys.Press(X.Chord("Ctrl+Alt+R")));
        var picker = world.Windows.Showing<RecentTabsViewModel>()!;
        Assert.Equal(["E", "B", "A"], picker.Tabs.Select(t => t.Title));
        Assert.Equal("B", picker.Selected!.Title); // A tap goes straight back.
        Assert.Equal("Work · Google Chrome", picker.Tabs[1].Place);

        world.Platform.Hotkeys.Press(X.Chord("Ctrl+Alt+R"));
        Assert.Equal("A", picker.Selected!.Title);
        world.Platform.Hook.HeldModifiers = HotkeyModifiers.Control | HotkeyModifiers.Alt | HotkeyModifiers.Shift;
        world.Platform.Hotkeys.Press(X.Chord("Ctrl+Alt+Shift+R")); // Unbound: nothing.
        world.App.ShowRecentTabs(); // Shift held: back one.
        Assert.Equal("B", picker.Selected!.Title);
        world.App.ShowRecentTabs();
        Assert.Equal("E", picker.Selected!.Title);
        world.App.ShowRecentTabs();
        Assert.Equal("A", picker.Selected!.Title); // Round from the top to the bottom.

        world.Platform.Hook.HeldModifiers = HotkeyModifiers.Control | HotkeyModifiers.Alt; // Shift alone let go: no switch.
        world.Clock.Advance(RecentTabSwitcher.PollInterval);
        Assert.NotNull(world.Windows.Showing<RecentTabsViewModel>());

        world.Platform.Hook.HeldModifiers = HotkeyModifiers.None;
        world.Clock.Advance(RecentTabSwitcher.PollInterval);
        await Wait.UntilAsync(() => world.Windows.Showing<RecentTabsViewModel>() is null, "the picker to close");
        var chrome = (FakeBrowserDriver)world.Drivers[0];
        await Wait.UntilAsync(() => chrome.Calls.OfType<FakeBrowserDriver.Call.FocusTab>().Any(f => f.Tab == c.Tabs[0].Ref), "tab A to be focused");
    }

    [Fact]
    public async Task Run_from_the_command_bar_with_no_modifier_held_the_picker_waits_for_a_choice_and_Escape_changes_nothing()
    {
        var (world, _, _) = await WorldAsync();
        await using var _w = world;
        world.Platform.Hook.HeldModifiers = HotkeyModifiers.None;

        Assert.True(await world.Services.Commands.RunAsync(CommandIds.TabShowRecent));
        var picker = world.Windows.Showing<RecentTabsViewModel>()!;
        world.Clock.Advance(TimeSpan.FromSeconds(1));
        Assert.NotNull(world.Windows.Showing<RecentTabsViewModel>());
        var chrome = (FakeBrowserDriver)world.Drivers[0];
        chrome.ResetCalls();
        picker.CancelCommand.Execute(null);
        Assert.Null(world.Windows.Showing<RecentTabsViewModel>());
        Assert.Empty(chrome.Calls.OfType<FakeBrowserDriver.Call.FocusTab>());
    }
}

public class X9SeveralTabsTests
{
    private static async Task<(AppWorld World, Space Work, Space Home, WindowSnapshot Window)> WorldAsync(int tabs = 4)
    {
        var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        await world.Session.ActivateSpaceAsync(work.Id);
        var window = chrome.SimOpenWindow(Enumerable.Range(1, tabs).Select(i => ($"Page {i}", $"https://p{i}.example.com/")), active: tabs - 1);
        return (world, work, home, window);
    }

    [Fact]
    public async Task Ctrl_click_selects_tabs_that_are_not_next_to_each_other_and_Pin_acts_on_all_with_one_Undo()
    {
        var (world, work, _, _) = await WorldAsync();
        await using var _w = world;
        var rows = world.Sidebar.OpenTabs.ToList();

        await world.Sidebar.ClickTabAsync(rows[0], control: true, shift: false);
        await world.Sidebar.ClickTabAsync(rows[2], control: true, shift: false);
        Assert.Equal("2 tabs selected", world.Sidebar.SelectionText);
        Assert.Contains("selected", rows[0].AutomationName);

        world.Sidebar.PinSelectedCommand.Execute(null);
        Assert.Equal([rows[0].Title, rows[2].Title], world.Session.BuildSidebar(work.Id).Pinned.Select(p => p.Title));
        Assert.False(world.Sidebar.HasSelection);
        Assert.True(await world.Services.Commands.RunAsync(CommandIds.EditUndo));
        Assert.Empty(world.Session.BuildSidebar(work.Id).Pinned);
    }

    [Fact]
    public async Task Shift_click_selects_a_run_and_Close_archives_them_all_and_one_Undo_reopens_every_one()
    {
        var (world, work, _, _) = await WorldAsync(tabs: 5);
        await using var _w = world;
        var rows = world.Sidebar.OpenTabs.ToList();

        await world.Sidebar.ClickTabAsync(rows[1], control: true, shift: false);
        await world.Sidebar.ClickTabAsync(rows[3], control: false, shift: true);
        Assert.Equal(3, world.Sidebar.SelectionCount);
        Assert.Equal(3, world.Sidebar.DragOf(rows[2]).Tabs!.Count); // Dragging one drags the selection.

        await world.Sidebar.CloseSelectedCommand.ExecuteAsync(null);
        Assert.Equal(2, world.Session.TabsOfSpace(work.Id).Count);
        Assert.Equal(3, world.Archive.Count());
        Assert.True(await world.Services.Commands.RunAsync(CommandIds.EditUndo));
        Assert.Equal(5, world.Session.TabsOfSpace(work.Id).Count);
        Assert.Equal(0, world.Archive.Count());
    }

    [Fact]
    public async Task Select_all_then_move_to_a_Space_moves_every_tab_and_one_Undo_brings_them_back()
    {
        var (world, work, home, _) = await WorldAsync(tabs: 3);
        await using var _w = world;

        Assert.True(await world.Services.Commands.RunAsync(CommandIds.SidebarSelectAll));
        Assert.Equal(3, world.Sidebar.SelectionCount);
        world.Sidebar.MoveSelectedToSpaceCommand.Execute(null);
        var picker = world.Windows.Showing<SpacePickerViewModel>()!;
        await picker.PickCommand.ExecuteAsync(picker.Spaces.Single(s => s.Id == home.Id));

        Assert.Equal(3, world.Session.TabsOfSpace(home.Id).Count);
        Assert.True(await world.Services.Commands.RunAsync(CommandIds.EditUndo));
        Assert.Equal(3, world.Session.TabsOfSpace(work.Id).Count);
    }

    [Fact]
    public async Task With_the_feature_off_a_Ctrl_click_is_an_ordinary_click()
    {
        var (world, _, _, _) = await WorldAsync();
        await using var _w = world;
        world.Session.SetModuleEnabled(Modules.MultiSelect, false);
        await world.Sidebar.ClickTabAsync(world.Sidebar.OpenTabs[0], control: true, shift: false);
        Assert.False(world.Sidebar.HasSelection);
        Assert.False(world.Services.Commands.IsAvailable(CommandIds.SidebarSelectAll));
    }

    [Fact]
    public async Task Clear_says_how_many_tabs_it_will_archive_before_it_acts_and_its_Undo_reopens_them()
    {
        var (world, work, _, _) = await WorldAsync(tabs: 8);
        await using var _w = world;

        await world.Sidebar.ClearCommand.ExecuteAsync(null);
        var confirm = world.Windows.Showing<ConfirmViewModel>()!;
        Assert.StartsWith("Clear will archive and close 7 tabs in Work.", confirm.Question);
        Assert.Equal("Clear 7 tabs", confirm.ConfirmLabel);
        Assert.Equal(8, world.Session.TabsOfSpace(work.Id).Count);

        confirm.ConfirmCommand.Execute(null);
        await Wait.UntilAsync(() => world.Session.TabsOfSpace(work.Id).Count == 1, "Clear to finish");
        Assert.True(await world.Services.Commands.RunAsync(CommandIds.EditUndo));
        Assert.Equal(8, world.Session.TabsOfSpace(work.Id).Count);
    }
}

public class X9GuideLogAndSettingsTests
{
    [Fact]
    public async Task The_sidebar_shows_the_guide_which_ticks_itself_off_and_can_be_dismissed_and_reopened_from_settings()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        Assert.True(world.Sidebar.IsGuideVisible);
        Assert.Equal(4, world.Sidebar.GuideLines.Count);
        Assert.All(world.Sidebar.GuideLines, l => Assert.False(l.IsDone));

        world.AddSpace("Work", "chrome");
        world.App.ShowCommandBar();
        world.Sidebar.Refresh();
        Assert.Equal([true, false, true, false], world.Sidebar.GuideLines.Select(l => l.IsDone));
        Assert.Equal("2 of 4 done", world.Sidebar.GuideSummary);
        Assert.Contains("not done yet", world.Sidebar.GuideLines[1].AutomationName);

        world.Sidebar.DismissGuideCommand.Execute(null);
        world.Sidebar.Refresh();
        Assert.False(world.Sidebar.IsGuideVisible);
        var settings = X.Settings(world);
        Assert.True(settings.IsGuideDismissed);
        await settings.ShowGuideCommand.ExecuteAsync();
        world.Sidebar.Refresh();
        Assert.True(world.Sidebar.IsGuideVisible);
        Assert.True(world.Sidebar.IsVisible);
    }

    [Fact]
    public async Task A_line_of_the_guide_does_what_it_says()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        await world.Sidebar.RunGuideStepCommand.ExecuteAsync(world.Sidebar.GuideLines.Single(l => l.Step == GuideStep.OpenCommandBar));
        Assert.NotNull(world.Windows.Showing<CommandBarViewModel>());
        await world.Sidebar.RunGuideStepCommand.ExecuteAsync(world.Sidebar.GuideLines.Single(l => l.Step == GuideStep.ImportFromArc));
        Assert.NotNull(world.Windows.Showing<ArcImportViewModel>());
    }

    [Fact]
    public async Task After_a_session_of_real_use_the_diagnostics_log_holds_no_address_and_no_title()
    {
        const string secretHost = "payroll.example.com";
        const string secretTitle = "Salaries 2027 confidential";
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddPin(work, secretTitle, $"https://{secretHost}/sheet?id=42");
        chrome.SimOpenWindow([(secretTitle, $"https://{secretHost}/2027"), ("Other", "https://other.example.com/")]);
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome);

        await world.App.OpenLinksAsync([$"https://{secretHost}/from-another-app"], new Lifeboat.Core.Routing.SourceApp("Slack.exe", "Slack"));
        await world.App.OpenLifeboatLinkAsync($"lifeboat://open?url=https%3A%2F%2F{secretHost}%2Fx&space=Nowhere");
        await world.App.OpenLifeboatLinkAsync("lifeboat://command/sidebar.clear");
        foreach (var id in new[] { CommandIds.TabCopyUrl, CommandIds.TabCopyMarkdownLink, CommandIds.TabTogglePin, CommandIds.ArchiveOpen, CommandIds.TabNextInSpace })
            await world.Services.Commands.RunAsync(id);
        chrome.SimFail(FakeBrowserDriver.Operation.FocusTab, new DriverException(DriverErrorKind.Failed, $"{secretTitle} at https://{secretHost}/2027 failed"));
        await world.Sidebar.ActivateRowCommand.ExecuteAsync(world.Sidebar.OpenTabs.First());
        await world.App.MaintainAsync();

        var log = world.App.Diagnostics;
        Assert.NotEmpty(log.Files);
        var text = string.Concat(log.Files.Select(File.ReadAllText));
        Assert.Contains("CommandRan command=tab.copyUrl ok=true", text);
        Assert.Contains("LinkRefused code=UnknownSpace", text);
        Assert.Contains("LinkRefused code=CommandNotAllowed", text);
        Assert.DoesNotContain(secretHost, text);
        Assert.DoesNotContain("payroll", text);
        Assert.DoesNotContain("Salaries", text);
        Assert.DoesNotContain("confidential", text);
        Assert.DoesNotContain("://", text);
        Assert.Equal(Path.Combine(world.Store.Directory, DiagnosticsLog.FileName), log.Path);
    }

    [Fact]
    public async Task Show_the_diagnostics_log_opens_the_file_on_this_PC_and_switching_the_log_off_stops_it()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        Assert.True(await world.Services.Commands.RunAsync(CommandIds.HelpRevealLog));
        Assert.Equal(world.App.Diagnostics.Path, world.Platform.Opener.Opened.Last());

        world.Session.SetModuleEnabled(Modules.Diagnostics, false);
        var length = new FileInfo(world.App.Diagnostics.Path).Length;
        await world.Services.Commands.RunAsync(CommandIds.ArchiveOpen);
        Assert.Equal(length, new FileInfo(world.App.Diagnostics.Path).Length);
        Assert.False(world.Services.Commands.IsAvailable(CommandIds.HelpRevealLog));
    }

    [Fact]
    public async Task A_hand_off_pattern_is_saved_clean_and_one_that_is_too_broad_is_refused_with_a_reason()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var settings = X.Settings(world);
        Assert.False(settings.CloseHandoffTabs);
        Assert.Contains("Zoom join links", settings.HandoffNote);

        settings.NewHandoffPattern = "https://www.Meet.example.com/join/*";
        settings.AddHandoffPatternCommand.Execute(null);
        settings.NewHandoffPattern = "*";
        settings.AddHandoffPatternCommand.Execute(null);

        Assert.Equal(["meet.example.com/join/*"], world.Session.Document.Settings.HandoffPatterns);
        Assert.True(settings.HasHandoffPatternError);
        settings.RemoveHandoffPatternCommand.Execute("meet.example.com/join/*");
        Assert.Empty(world.Session.Document.Settings.HandoffPatterns);
    }

    [Fact]
    public async Task Bookmarks_and_history_sources_are_off_until_turned_on_in_settings()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var settings = X.Settings(world);
        Assert.False(settings.BookmarksInCommandBar);
        Assert.False(settings.HistoryInCommandBar);
        Assert.Contains("Nothing is copied into Lifeboat", settings.BrowserSourcesNote);
        settings.BookmarksInCommandBar = true;
        Assert.True(world.Session.Document.Settings.BookmarksInCommandBar);
        Assert.False(world.Services.CommandBar.HasBrowserSources); // No extension is paired in this world.
    }
}
