using System.Diagnostics;
using System.Text.Json.Nodes;
using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Drivers;
using Lifeboat.Launch;

namespace Lifeboat.App.Tests;

// The acceptance scenarios of F1 to F4 from docs/build-document.md, driven through the view models
// and the controller exactly as the windows drive them. "Chrome" in a scenario is any browser of the
// Chromium family; where a scenario names Safari, which does not exist on Windows, Edge stands in
// as the second browser, as in Lifeboat.Core.Tests.

public class F1SetupAcceptanceTests
{
    private static (string, string)[] Pages(string host, int count) =>
        Enumerable.Range(1, count).Select(i => ($"{host} {i}", $"https://{host}.example.com/{i}")).ToArray();

    [Fact]
    public async Task Given_Chrome_and_Edge_are_both_running_with_open_windows_when_the_user_finishes_setup_and_allows_access_to_both_then_the_sidebar_lists_every_open_tab_from_both_browsers_within_2_seconds()
    {
        var chrome = FakeBrowserDriver.Chrome(access: AccessStatus.NotDetermined);
        var edge = FakeBrowserDriver.Edge(access: AccessStatus.NotDetermined);
        chrome.SimOpenWindow(Pages("docs", 3));
        chrome.SimOpenWindow(Pages("mail", 2));
        edge.SimOpenWindow(Pages("news", 4));
        await using var world = new AppWorld(chrome, edge);

        await world.App.StartAsync(LaunchRequest.Empty);
        var setup = world.Windows.Showing<SetupViewModel>();
        Assert.NotNull(setup);
        Assert.Equal(["Google Chrome", "Microsoft Edge"], setup.Browsers.Select(b => b.Name));
        Assert.All(setup.Browsers, b => Assert.True(b.IsSelected && b.IsInstalled));
        Assert.All(setup.Browsers, b => Assert.False(string.IsNullOrWhiteSpace(b.AccessReason)));
        Assert.Equal("Profiles: Personal, Company", setup.Browsers[0].ProfilesText);
        Assert.Equal("Connect 2 browsers", setup.ContinueLabel);

        var clock = Stopwatch.StartNew();
        await setup.ContinueCommand.ExecuteAsync();
        var listed = world.Sidebar.OpenTabs.ToList();
        clock.Stop();

        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(2), clock.Elapsed.ToString());
        Assert.Equal(9, listed.Count);
        Assert.Equal(5, listed.Count(t => t.Ref.Browser == BrowserId.Chrome));
        Assert.Equal(4, listed.Count(t => t.Ref.Browser == BrowserId.Edge));
        Assert.Contains(listed, t => t.Url == "https://news.example.com/4");
        Assert.All(setup.Browsers, b => Assert.Equal("Connected", b.StatusText));
        Assert.True(world.Session.IsSetupCompleted);
        // The sidebar shows once setup is put away.
        if (setup.IsOfferingStartAtLogin) setup.NotNowCommand.Execute(null);
        setup.FinishCommand.Execute(null);
        Assert.True(world.Sidebar.IsVisible);
        Assert.Equal("9 open tabs", world.Sidebar.OpenHeading);
    }

    [Fact]
    public async Task Given_the_user_refused_access_to_Chrome_when_they_open_the_sidebar_then_one_message_explains_the_problem_and_a_button_carries_out_the_one_fix()
    {
        var chrome = FakeBrowserDriver.Chrome(access: AccessStatus.NotDetermined);
        chrome.SimSetAccess(AccessStatus.NotDetermined, answerWhenAsked: AccessStatus.Denied);
        chrome.SimOpenWindow(Pages("docs", 2));
        await using var world = new AppWorld(chrome);
        await world.StartAsync(BrowserId.Chrome);
        world.AddSpace("Work", "chrome");

        world.App.ShowSidebar();

        Assert.True(world.Sidebar.IsVisible);
        Assert.True(world.Sidebar.HasProblem);
        Assert.Contains("Google Chrome", world.Sidebar.Problem);
        Assert.True(world.Sidebar.HasFix);
        Assert.False(string.IsNullOrWhiteSpace(world.Sidebar.FixLabel));
        Assert.Empty(world.Sidebar.OpenTabs);

        Assert.Equal(FixKind.PairAgain, world.Sidebar.Fix!.Kind);
        Assert.True(world.Sidebar.RunFixCommand.CanExecute(null));

        // The button does the fix it shows. Here it asks again; once the user agrees the tabs are listed and the message is gone.
        // (The fake browser can only be told "say yes next time" by resetting its answer, so the fix is taken before that.)
        var fix = world.Sidebar.Fix;
        chrome.SimSetAccess(AccessStatus.NotDetermined, answerWhenAsked: AccessStatus.Granted);
        await world.App.Notices.FixRequested!(fix);

        Assert.False(world.Sidebar.HasProblem);
        Assert.False(world.Sidebar.HasFix);
        Assert.Equal(2, world.Sidebar.OpenTabs.Count);
    }

    [Fact]
    public async Task On_a_PC_where_the_extension_is_not_paired_the_sidebar_says_so_once_and_its_button_opens_the_extensions_store_page_in_that_browser()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        world.Session.CreateSpace("Work", "chrome");

        var sidebar = world.App.Sidebar;
        Assert.True(sidebar.HasProblem);
        Assert.Contains("Google Chrome", sidebar.Problem);
        Assert.Contains("extension", sidebar.Problem);
        Assert.Equal(FixKind.InstallExtension, sidebar.Fix!.Kind);

        await sidebar.RunFixCommand.ExecuteAsync();

        Assert.All(world.Platform.Processes.Started, p => Assert.Equal(FakePlatform.ChromePath, p.FileName));
        Assert.Contains("https://chromewebstore.google.com/detail/" + world.Parts.ExtensionIds.For("chrome"), world.LastCommandLine);
    }

    [Fact]
    public async Task Given_Lifeboat_is_running_when_Edge_quits_and_reopens_then_the_tab_list_is_correct_again_within_5_seconds_with_no_prompt()
    {
        var edge = FakeBrowserDriver.Edge();
        await using var world = new AppWorld(edge);
        await world.StartAsync();
        world.AddSpace("Home", "edge");
        edge.SimOpenWindow(Pages("news", 3));
        Assert.Equal(3, world.Sidebar.OpenTabs.Count);
        var shownBefore = world.Windows.Log.Count;
        edge.ResetCalls();

        var clock = Stopwatch.StartNew();
        edge.SimQuit();
        Assert.Empty(world.Sidebar.OpenTabs);
        Assert.False(world.Sidebar.HasProblem); // A browser that is closed is not a problem to fix.
        edge.SimLaunch();
        edge.SimOpenWindow([("news 1", "https://news.example.com/1"), ("news 3", "https://news.example.com/3"), ("new", "https://example.org/new")]);
        var urls = world.Sidebar.OpenTabs.Select(t => t.Url).ToList();
        clock.Stop();

        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(5));
        Assert.Equal(["https://news.example.com/1", "https://news.example.com/3", "https://example.org/new"], urls);
        Assert.DoesNotContain(edge.Calls, c => c is FakeBrowserDriver.Call.RequestAccess);
        Assert.Equal(shownBefore, world.Windows.Log.Count); // No window, no question.
        Assert.False(world.App.Notices.HasMessage);
    }

    [Fact]
    public async Task Given_only_Edge_is_installed_when_setup_runs_then_Chrome_is_shown_as_not_installed_and_setup_completes_with_Edge_alone()
    {
        var chrome = FakeBrowserDriver.Chrome(installed: false, running: false);
        var edge = FakeBrowserDriver.Edge();
        await using var world = new AppWorld(chrome, edge);
        await world.App.StartAsync(LaunchRequest.Empty);
        var setup = world.Windows.Showing<SetupViewModel>()!;

        // Installed browsers come first; the one that is missing is shown, named, and cannot be ticked.
        Assert.Equal(["Microsoft Edge", "Google Chrome"], setup.Browsers.Select(b => b.Name));
        var missing = setup.Browsers.Single(b => b.Id == BrowserId.Chrome);
        Assert.Equal("Not installed", missing.StatusText);
        Assert.False(missing.IsSelected);
        missing.IsSelected = true;
        Assert.False(missing.IsSelected);
        Assert.Equal(FixKind.DownloadBrowser, missing.Fix!.Kind);
        Assert.Equal("Connect Microsoft Edge", setup.ContinueLabel);

        await setup.ContinueCommand.ExecuteAsync();

        Assert.True(world.Session.IsSetupCompleted);
        Assert.Equal([BrowserId.Edge], world.Session.ConnectedBrowsers);
        Assert.Contains("Connected: Microsoft Edge", setup.DoneSummary);
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Launch or FakeBrowserDriver.Call.Open);
    }

    // ---- Requirements of F1 beyond the scenarios ----

    [Fact]
    public async Task Starting_at_login_is_offered_once_and_writes_the_Run_entry_only_when_the_user_says_yes()
    {
        await using var world = AppWorld.WithChromeAndEdge(out _, out _);
        await world.App.StartAsync(LaunchRequest.Empty);
        var setup = world.Windows.Showing<SetupViewModel>()!;

        await setup.ContinueCommand.ExecuteAsync();
        Assert.True(setup.IsOfferingStartAtLogin);
        Assert.False(world.Services.StartAtLogin.IsEnabled);
        Assert.DoesNotContain(world.Platform.Registry.Values.Keys, k => k.Contains(@"\run@", StringComparison.OrdinalIgnoreCase));

        setup.StartAtLoginCommand.Execute(null);

        Assert.True(setup.IsDone);
        Assert.True(world.Services.StartAtLogin.IsEnabled);
        Assert.False(world.Session.ShouldOfferStartAtLogin);

        // Setup run again (from settings, say) goes straight to the end: the offer was made once.
        setup.FinishCommand.Execute(null);
        Assert.Null(world.Windows.Showing<SetupViewModel>());
        world.App.ShowSetup();
        var again = world.Windows.Showing<SetupViewModel>()!;
        Assert.NotSame(setup, again);
        await again.ContinueCommand.ExecuteAsync();
        Assert.True(again.IsDone);
    }

    [Fact]
    public async Task The_sidebar_appears_when_setup_is_put_away_and_not_over_its_last_page()
    {
        // Found on Windows: the floating sidebar, kept above other windows, covered setup's Done button.
        await using var world = AppWorld.WithChromeAndEdge(out _, out _);
        await world.App.StartAsync(LaunchRequest.Empty);
        var setup = world.Windows.Showing<SetupViewModel>()!;

        await setup.ContinueCommand.ExecuteAsync();
        setup.NotNowCommand.Execute(null);
        Assert.True(setup.IsDone);
        Assert.False(world.Sidebar.IsVisible);

        setup.FinishCommand.Execute(null);
        Assert.Null(world.Windows.Showing<SetupViewModel>());
        Assert.True(world.Sidebar.IsVisible);
    }

    [Fact]
    public async Task Declining_start_at_login_writes_nothing_and_is_not_asked_again()
    {
        await using var world = AppWorld.WithChromeAndEdge(out _, out _);
        await world.App.StartAsync(LaunchRequest.Empty);
        var setup = world.Windows.Showing<SetupViewModel>()!;
        await setup.ContinueCommand.ExecuteAsync();

        setup.NotNowCommand.Execute(null);

        Assert.True(setup.IsDone);
        Assert.False(world.Services.StartAtLogin.IsEnabled);
        Assert.False(world.Session.ShouldOfferStartAtLogin);
    }

    [Fact]
    public async Task Setup_can_finish_with_no_browser_at_all_and_says_what_to_do_next()
    {
        var chrome = FakeBrowserDriver.Chrome(installed: false, running: false);
        await using var world = new AppWorld(chrome);
        await world.App.StartAsync(LaunchRequest.Empty);
        var setup = world.Windows.Showing<SetupViewModel>()!;
        Assert.True(setup.NoBrowserInstalled);
        Assert.Equal("Continue without a browser", setup.ContinueLabel);

        await setup.ContinueCommand.ExecuteAsync();

        Assert.True(world.Session.IsSetupCompleted);
        Assert.Contains("No browser is connected yet", setup.DoneSummary);
    }

    [Fact]
    public async Task Before_setup_is_finished_nothing_is_written_to_the_registry_and_no_browser_is_touched()
    {
        var chrome = FakeBrowserDriver.Chrome();
        await using var world = new AppWorld(chrome);
        world.Platform.Files.AddFile(FakePlatform.HostPath).AddFile(FakePlatform.ChromePath);

        await world.App.StartAsync(LaunchRequest.Empty);

        Assert.Empty(world.Platform.Registry.Values);
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Launch or FakeBrowserDriver.Call.Open or FakeBrowserDriver.Call.RequestAccess);
        Assert.False(world.Platform.Hook.IsInstalled);

        // Finishing setup registers the pairing host for the browsers on this PC, and still nothing that makes Lifeboat a browser.
        await world.Windows.Showing<SetupViewModel>()!.ContinueCommand.ExecuteAsync();
        Assert.NotNull(world.Platform.Registry.GetString(RegistryHive.CurrentUser, @"Software\Google\Chrome\NativeMessagingHosts\com.lifeboat.host"));
        Assert.False(world.Services.DefaultBrowser.IsRegistered);
    }

    [Fact]
    public async Task Disconnecting_a_browser_in_settings_loses_no_data_and_connecting_it_again_brings_its_tabs_back()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddPin(work, "Mail", "https://mail.example.com/");
        chrome.SimOpenWindow(Pages("docs", 2));
        world.App.ShowSettings();
        var settings = world.Windows.Showing<SettingsViewModel>()!;
        await settings.LoadAsync();

        await settings.DisconnectCommand.ExecuteAsync(settings.Browsers.Single(b => b.Id == BrowserId.Chrome));

        Assert.False(settings.Browsers.Single(b => b.Id == BrowserId.Chrome).IsConnected);
        Assert.Empty(world.Sidebar.OpenTabs);
        Assert.Equal(["Mail"], world.Sidebar.Pinned.Select(p => p.Title));
        Assert.NotNull(world.Session.Document.Space(work.Id));

        await settings.ConnectCommand.ExecuteAsync(settings.Browsers.Single(b => b.Id == BrowserId.Chrome));
        Assert.True(settings.Browsers.Single(b => b.Id == BrowserId.Chrome).IsConnected);
        Assert.Equal(2, world.Sidebar.OpenTabs.Count);
    }
}

public class F2ArcImportAcceptanceTests
{
    private static string Sample(string name) => Repository.Fixture("arc", name);

    private static async Task<ArcImportViewModel> OpenImportAsync(AppWorld world, string file)
    {
        world.Platform.Dialogs.OpenAnswer = Sample(file);
        world.App.StartArcImport();
        var import = world.Windows.Showing<ArcImportViewModel>()!;
        await Task.CompletedTask;
        import.ChooseFileCommand.Execute(null);
        return import;
    }

    private static AppWorld NewWorld(out FakeBrowserDriver chrome)
    {
        chrome = FakeBrowserDriver.Chrome();
        return new AppWorld(chrome)
        {
        };
    }

    [Fact]
    public async Task Given_Arc_is_installed_with_3_Spaces_and_40_pinned_tabs_when_the_user_starts_import_then_the_preview_reads_3_Spaces_40_pinned_tabs_and_after_confirming_the_sidebar_shows_the_same_Spaces_folder_nesting_and_order()
    {
        await using var world = NewWorld(out var chrome);
        await world.StartAsync();
        chrome.ResetCalls();
        var before = world.Store.Document;

        var import = await OpenImportAsync(world, "acceptance-3-spaces-40-pins.json");

        Assert.True(import.IsPreviewing);
        Assert.StartsWith("3 Spaces, 40 pinned tabs", import.PreviewText);
        Assert.Equal(3, import.Spaces.Count);
        Assert.Same(before, world.Store.Document); // A preview changes nothing.

        import.ImportCommand.Execute(null);

        Assert.True(import.IsDone);
        var expected = JsonNode.Parse(File.ReadAllText(Sample("acceptance-3-spaces-40-pins.expected.json")))!;
        var spaces = expected["spaces"]!.AsArray().Select(s => s!["name"]!.GetValue<string>()).ToList();
        Assert.Equal(spaces, world.Sidebar.Spaces.Select(s => s.Name));
        Assert.Equal(40, world.Session.Document.Items.Count(i => i.Kind == ItemKind.Pin));

        // Every Space's rows, in order, at the depth the file's nesting gives them.
        foreach (var name in spaces)
        {
            var tile = world.Sidebar.Spaces.Single(s => s.Name == name);
            await world.Sidebar.ActivateSpaceCommand.ExecuteAsync(tile);
            foreach (var folder in world.Sidebar.Pinned.Where(p => p.IsFolder && p.IsCollapsed).ToList()) world.Sidebar.ToggleFolder(folder);
            while (world.Sidebar.Pinned.Any(p => p.IsFolder && p.IsCollapsed))
                world.Sidebar.ToggleFolder(world.Sidebar.Pinned.First(p => p.IsFolder && p.IsCollapsed));
            var wanted = expected["items"]!.AsArray()
                .Where(i => i!["space"]?.GetValue<string>() == name && i["kind"]!.GetValue<string>() != "favorite")
                .Select(i => (Title: (i!["customTitle"] ?? i["title"])!.GetValue<string>(), Depth: i["folderPath"]!.AsArray().Count, IsFolder: i["kind"]!.GetValue<string>() == "folder"))
                .ToList();
            Assert.Equal(wanted, world.Sidebar.Pinned.Select(p => (p.Title, p.Depth, p.IsFolder)));
        }

        // Importing opens no tabs: everything is there, closed.
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Open or FakeBrowserDriver.Call.Launch);
        Assert.All(world.Sidebar.Pinned.Where(p => !p.IsFolder), p => Assert.True(p.IsClosed));
    }

    [Fact]
    public async Task Given_an_earlier_import_when_the_user_imports_again_after_adding_2_pins_in_Arc_then_exactly_2_new_items_appear_and_nothing_is_duplicated()
    {
        await using var world = NewWorld(out _);
        await world.StartAsync();
        (await OpenImportAsync(world, "acceptance-3-spaces-40-pins.json")).ImportCommand.Execute(null);
        world.Windows.Showing<ArcImportViewModel>()!.CloseCommand.Execute(null);
        var before = world.Session.Document.Items.Select(i => i.Id).ToHashSet();
        var spacesBefore = world.Session.Document.Spaces.Count;

        var again = await OpenImportAsync(world, "acceptance-3-spaces-40-pins-plus-2.json");
        Assert.Contains("adds", again.AddedText);
        Assert.Contains("2 pinned tabs", again.AddedText);
        Assert.Contains("already in Lifeboat", again.AddedText);
        again.ImportCommand.Execute(null);

        var added = world.Session.Document.Items.Where(i => !before.Contains(i.Id)).ToList();
        Assert.Equal(2, added.Count);
        Assert.All(added, i => Assert.Equal(ItemKind.Pin, i.Kind));
        Assert.Equal(spacesBefore, world.Session.Document.Spaces.Count);
        Assert.Equal(42, world.Session.Document.Items.Count(i => i.Kind == ItemKind.Pin));
        var duplicates = world.Session.Document.Items.Where(i => i.Url is not null)
            .GroupBy(i => (i.SpaceId, i.ParentId, Address.Normalize(i.Url!))).Where(g => g.Count() > 1);
        Assert.Empty(duplicates);

        // A third time with the same file there is nothing to add, and the button says so by being off.
        world.Windows.Showing<ArcImportViewModel>()!.CloseCommand.Execute(null);
        var third = await OpenImportAsync(world, "acceptance-3-spaces-40-pins-plus-2.json");
        Assert.Contains("nothing to import", third.AddedText);
        Assert.False(third.ImportCommand.CanExecute(null));
    }

    [Theory]
    [InlineData("damaged-truncated.json", "damaged or cut off")]
    [InlineData("damaged-wrong-shape.json", "sidebar part is missing")]
    [InlineData("damaged-no-spaces.json", "list of Spaces")]
    public async Task Given_a_damaged_file_when_import_runs_then_existing_data_is_unchanged_and_the_message_names_the_part_that_failed(string file, string part)
    {
        await using var world = NewWorld(out _);
        await world.StartAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddPin(work, "Mail", "https://mail.example.com/");
        var before = File.ReadAllBytes(world.Store.DocumentPath);

        var import = await OpenImportAsync(world, file);

        Assert.True(import.IsFailed);
        Assert.Contains(part, import.Error);
        Assert.Contains("Nothing was changed", import.Error);
        Assert.False(import.ImportCommand.CanExecute(null));
        import.ImportCommand.Execute(null);
        Assert.Equal(before, File.ReadAllBytes(world.Store.DocumentPath));
        Assert.Equal(["Mail"], world.Sidebar.Pinned.Select(p => p.Title));
    }

    // ---- Requirements of F2 beyond the scenarios ----

    [Fact]
    public async Task While_Arc_is_running_the_file_is_not_read_and_the_user_is_asked_to_quit_Arc_first()
    {
        var chrome = FakeBrowserDriver.Chrome();
        var arcRunning = true;
        await using var world = new AppWorld(chrome);
        await world.StartAsync();
        var services = Rebuild(world.Services, isArcRunning: () => arcRunning);
        var import = new ArcImportViewModel(services);

        import.Read(Sample("simple.json"), null);

        Assert.True(import.ArcIsRunning);
        Assert.True(import.IsLocating);
        Assert.Contains("Arc", import.ArcRunningMessage);
        Assert.Empty(import.Spaces);

        arcRunning = false;
        import.RetryCommand.Execute(null);
        Assert.False(import.ArcIsRunning);
        Assert.True(import.IsPreviewing);
    }

    [Fact]
    public async Task A_sidebar_file_found_on_this_PC_is_read_without_asking_and_two_are_offered_as_a_choice()
    {
        await using var world = NewWorld(out _);
        await world.StartAsync();
        var one = new Lifeboat.Core.ArcImport.ArcSidebarLocator.Found(Sample("simple.json"), null);
        var two = new Lifeboat.Core.ArcImport.ArcSidebarLocator.Found(Sample("nested-folders.json"), null);

        var single = new ArcImportViewModel(Rebuild(world.Services, find: () => [one]));
        await single.LoadAsync();
        Assert.True(single.IsPreviewing);
        Assert.Empty(world.Platform.Dialogs.Asked);

        var both = new ArcImportViewModel(Rebuild(world.Services, find: () => [one, two]));
        await both.LoadAsync();
        Assert.True(both.IsLocating);
        Assert.Equal(2, both.Found.Count);
        both.UseFoundCommand.Execute(two);
        Assert.True(both.IsPreviewing);
        Assert.Equal(two.SidebarPath, both.FilePath);

        var none = new ArcImportViewModel(Rebuild(world.Services, find: () => []));
        await none.LoadAsync();
        Assert.False(none.HasFound);
        Assert.Contains("did not find", none.LocateText);
    }

    [Fact]
    public async Task Unticking_a_Space_leaves_it_out_and_each_Space_gets_the_home_browser_chosen_for_it()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var import = await OpenImportAsync(world, "acceptance-3-spaces-40-pins.json");
        var all = import.PreviewText;
        var dropped = import.Spaces[1];
        var kept = import.Spaces[0];

        dropped.IsTicked = false;
        kept.Home = kept.Browsers.Single(b => b.Id == "edge");

        Assert.StartsWith("2 Spaces", import.PreviewText);
        Assert.NotEqual(all, import.PreviewText);
        import.ImportCommand.Execute(null);

        Assert.Equal(2, world.Session.Document.Spaces.Count);
        Assert.DoesNotContain(world.Session.Document.Spaces, s => s.Name == dropped.Name);
        Assert.Equal("edge", world.Session.Document.Spaces.Single(s => s.Name == kept.Name).HomeBrowser);
        Assert.Equal("chrome", world.Session.Document.Spaces.Single(s => s.Name != kept.Name).HomeBrowser);
    }

    [Fact]
    public async Task The_summary_names_what_could_not_be_imported_and_the_whole_import_can_be_undone()
    {
        await using var world = NewWorld(out _);
        await world.StartAsync();
        var import = await OpenImportAsync(world, "skipped-kinds.json");

        import.ImportCommand.Execute(null);

        Assert.StartsWith("Imported ", import.Summary[0]);
        Assert.Contains(import.Summary, line => line.StartsWith("Not imported:", StringComparison.Ordinal) && line.Contains("unpinned tab"));
        Assert.Contains(import.Summary, line => line.Contains("Easel"));
        Assert.Contains(import.Summary, line => line.Contains("split view"));
        Assert.True(world.Session.Document.Spaces.Count > 0);

        Assert.True(world.App.Notices.CanUndo);
        await world.App.Notices.UndoCommand.ExecuteAsync();
        Assert.Empty(world.Session.Document.Spaces);
        Assert.Empty(world.Session.Document.Items);
    }

    /// <summary>The same services with the two Arc look-ups replaced.</summary>
    private static AppServices Rebuild(
        AppServices s, Func<bool>? isArcRunning = null, Func<IReadOnlyList<Lifeboat.Core.ArcImport.ArcSidebarLocator.Found>>? find = null) => new()
    {
        Session = s.Session, Commands = s.Commands, CommandBar = s.CommandBar, Ui = s.Ui, Notices = s.Notices, Clipboard = s.Clipboard, Opener = s.Opener,
        Dialogs = s.Dialogs, Windows = s.Windows, Appearance = s.Appearance, Preferences = s.Preferences, DefaultBrowser = s.DefaultBrowser,
        StartAtLogin = s.StartAtLogin, ExtensionIds = s.ExtensionIds, NativeHost = s.NativeHost, Hotkeys = s.Hotkeys, MiniWindows = s.MiniWindows,
        IsArcRunning = isArcRunning ?? (() => false), FindArcSidebars = find ?? (() => []),
    };
}

public class F3SpacesAcceptanceTests
{
    [Fact]
    public async Task Given_Spaces_Work_in_Chrome_and_Home_in_Edge_with_open_tabs_when_the_user_switches_to_Home_then_Edges_Home_window_comes_forward_and_the_sidebar_lists_only_Homes_tabs()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/"), ("Board", "https://board.example.com/")]);
        var home = world.AddSpace("Home", "edge");
        await world.Session.ActivateSpaceAsync(home.Id, bringForward: false);
        var homeWindow = edge.SimOpenWindow([("Food", "https://food.example.com/"), ("Films", "https://films.example.com/"), ("Maps", "https://maps.example.com/")]);
        await world.Session.ActivateSpaceAsync(work.Id, bringForward: false);
        Assert.Equal(["Docs", "Board"], world.Sidebar.OpenTabs.Select(t => t.Title));
        edge.ResetCalls();

        await world.Sidebar.ActivateSpaceCommand.ExecuteAsync(world.Sidebar.Spaces.Single(s => s.Name == "Home"));

        Assert.Contains(edge.Calls, c => c is FakeBrowserDriver.Call.FocusWindow focus && focus.Window == homeWindow.Ref);
        Assert.Equal(["Food", "Films", "Maps"], world.Sidebar.OpenTabs.Select(t => t.Title));
        Assert.Equal("Home", world.Sidebar.SpaceName);
        Assert.Equal("Microsoft Edge", world.Sidebar.SpaceSubtitle);
        Assert.True(world.Sidebar.Spaces.Single(s => s.Name == "Home").IsActive);
        Assert.False(world.Sidebar.Spaces.Single(s => s.Name == "Work").IsActive);
        Assert.Equal(2, world.Sidebar.Spaces.Single(s => s.Name == "Work").OpenTabCount);
    }

    [Fact]
    public async Task Given_Work_is_tied_to_the_Chrome_profile_Company_when_a_pinned_tab_in_Work_is_clicked_then_it_opens_in_a_Chrome_window_signed_in_to_Company()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        // The Space is made in the editor, choosing the profile by the name the browser shows.
        world.App.PromptNewSpace();
        var editor = world.Windows.Showing<SpaceEditorViewModel>()!;
        editor.Name = "Work";
        editor.Browser = editor.Browsers.Single(b => b.Id == "chrome");
        Assert.True(editor.OffersProfileChoice);
        Assert.Equal(["No particular profile", "Personal", "Company"], editor.Profiles.Select(p => p.Name));
        editor.Profile = editor.Profiles.Single(p => p.Name == "Company");
        await editor.SaveCommand.ExecuteAsync();
        var work = world.Session.Document.Spaces.Single();
        Assert.Equal(("Profile 1", "Company"), (work.Profile, work.ProfileName));
        world.AddPin(work, "Wiki", "https://wiki.example.com/");
        Assert.Equal("Google Chrome · Company", world.Sidebar.SpaceSubtitle);

        await world.Sidebar.ActivateRowCommand.ExecuteAsync(world.Sidebar.Pinned.Single());

        var window = chrome.State.Windows.Single();
        Assert.Equal("Profile 1", chrome.ProfileOf(window.Ref));
        Assert.Equal("https://wiki.example.com/", window.Tabs.Single().Url);
        Assert.True(world.Sidebar.Pinned.Single().IsOpen);
    }

    [Fact]
    public async Task Given_a_Space_with_12_open_tabs_when_the_user_deletes_it_and_chooses_Undo_within_10_seconds_then_the_Space_and_its_12_tabs_are_back()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow(Enumerable.Range(1, 12).Select(i => ($"Page {i}", $"https://pages.example.com/{i}")));
        Assert.Equal(12, world.Sidebar.OpenTabs.Count);
        await world.Sidebar.EditSpaceCommand.ExecuteAsync(world.Sidebar.Spaces.Single());
        var editor = world.Windows.Showing<SpaceEditorViewModel>()!;

        await editor.DeleteCommand.ExecuteAsync();

        Assert.Null(world.Windows.Showing<SpaceEditorViewModel>());
        Assert.Empty(world.Sidebar.Spaces);
        Assert.Equal(0, chrome.State.Windows.Sum(w => w.Tabs.Count));
        Assert.Equal(12, world.Archive.Count()); // Archived first: nothing is lost even without Undo.
        Assert.True(world.App.Notices.CanUndo);
        Assert.Contains("Work", world.App.Notices.UndoLabel);

        world.Clock.Advance(TimeSpan.FromSeconds(9));
        Assert.True(world.App.Notices.CanUndo);
        await world.App.Notices.UndoCommand.ExecuteAsync();

        Assert.Equal(["Work"], world.Sidebar.Spaces.Select(s => s.Name));
        Assert.Equal(work.Id, world.Sidebar.SpaceId);
        Assert.Equal(12, world.Sidebar.OpenTabs.Count);
        Assert.Equal(Enumerable.Range(1, 12).Select(i => $"https://pages.example.com/{i}").Order(), world.Sidebar.OpenTabs.Select(t => t.Url).Order());
        Assert.Equal(0, world.Archive.Count());
    }

    [Fact]
    public async Task After_10_seconds_the_offer_to_undo_a_deleted_Space_is_gone_without_anyone_touching_the_sidebar()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);

        await world.Session.DeleteSpaceAsync(work.Id);
        Assert.True(world.App.Notices.CanUndo);

        world.Clock.Advance(TimeSpan.FromSeconds(11));

        Assert.False(world.App.Notices.CanUndo);
        Assert.Equal(1, world.Archive.Count());
    }

    [Fact]
    public async Task Given_a_Space_whose_home_browser_is_Safari_when_the_user_opens_its_settings_then_no_profile_choice_is_offered_and_a_note_says_Safari_profiles_cannot_be_targeted()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        // On Windows such a Space arrives in a file from a Mac.
        var home = world.Session.CreateSpace("Home", "safari");

        await world.Sidebar.EditSpaceCommand.ExecuteAsync(world.Sidebar.Spaces.Single());
        var editor = world.Windows.Showing<SpaceEditorViewModel>()!;

        Assert.Equal("safari", editor.Browser!.Id);
        Assert.False(editor.OffersProfileChoice);
        Assert.Equal("Safari profiles cannot be targeted.", editor.ProfileNote);
        Assert.Contains("Safari is not installed on this PC", editor.Problem);
        Assert.Equal("Safari (not installed)", editor.Browser.Label);
        // The sidebar says the same in one sentence, and its one button leads here.
        Assert.Equal("Safari is not installed on this PC.", world.Sidebar.Problem);
        Assert.Equal(FixKind.PickAnotherBrowser, world.Sidebar.Fix!.Kind);

        // Picking a browser this PC has makes the profile choice appear and the problem go.
        editor.Browser = editor.Browsers.Single(b => b.Id == "edge");
        Assert.True(editor.OffersProfileChoice);
        Assert.Null(editor.ProfileNote);
        Assert.Null(editor.Problem);
        await editor.SaveCommand.ExecuteAsync();
        Assert.Equal("edge", world.Session.Document.Space(home.Id)!.HomeBrowser);
        Assert.False(world.Sidebar.HasProblem);
    }

    // ---- Requirements of F3 beyond the scenarios ----

    [Fact]
    public async Task The_sidebar_button_for_a_Space_with_a_missing_browser_opens_that_Spaces_editor()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.Session.CreateSpace("Home", "safari");

        await world.Sidebar.RunFixCommand.ExecuteAsync();

        var editor = world.Windows.Showing<SpaceEditorViewModel>();
        Assert.NotNull(editor);
        Assert.Equal("Edit Space: Home", editor.Title);
    }

    [Fact]
    public async Task A_new_Space_needs_a_name_that_no_other_Space_has_and_says_so_in_the_editor()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        world.App.PromptNewSpace();
        var editor = world.Windows.Showing<SpaceEditorViewModel>()!;
        Assert.True(editor.IsNew);
        Assert.False(editor.DeleteCommand.CanExecute(null));

        await editor.SaveCommand.ExecuteAsync();
        Assert.Equal("A name is needed.", editor.Error);

        editor.Name = "work";
        await editor.SaveCommand.ExecuteAsync();
        Assert.Equal("Another Space already has this name.", editor.Error);
        Assert.NotNull(world.Windows.Showing<SpaceEditorViewModel>());

        editor.Name = "Home";
        editor.Icon = "🏠";
        editor.PickColorCommand.Execute(editor.Palette[3]);
        editor.Period = editor.Periods.Single(p => p.Period == ArchivePeriod.Days7);
        await editor.SaveCommand.ExecuteAsync();

        Assert.Null(world.Windows.Showing<SpaceEditorViewModel>());
        var home = world.Session.Document.Spaces.Single(s => s.Name == "Home");
        Assert.Equal((editor.Palette[3], "🏠", ArchivePeriod.Days7), (home.Color, home.Icon, home.ArchivePeriod));
        Assert.Equal(home.Id, world.Sidebar.SpaceId); // A new Space becomes the active one.
        Assert.Equal(editor.Palette[3], world.Sidebar.Theme.Accent);
    }

    [Fact]
    public async Task Editing_a_Space_changes_its_name_colour_and_place_in_the_switcher()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        world.AddSpace("Home", "edge");
        world.AddSpace("Side", "chrome");
        await world.Sidebar.EditSpaceCommand.ExecuteAsync(world.Sidebar.Spaces[2]);
        var editor = world.Windows.Showing<SpaceEditorViewModel>()!;

        editor.MoveEarlierCommand.Execute(null);
        editor.MoveEarlierCommand.Execute(null);
        editor.MoveEarlierCommand.Execute(null); // Already first: nothing happens.
        Assert.Equal(["Side", "Work", "Home"], world.Sidebar.Spaces.Select(s => s.Name));
        Assert.Equal([1, 2, 3], world.Sidebar.Spaces.Select(s => s.Number));
        editor.MoveLaterCommand.Execute(null);
        Assert.Equal(["Work", "Side", "Home"], world.Sidebar.Spaces.Select(s => s.Name));

        editor.Name = "Projects";
        editor.Color = "#22AA66";
        await editor.SaveCommand.ExecuteAsync();
        Assert.Equal(["Work", "Projects", "Home"], world.Sidebar.Spaces.Select(s => s.Name));
        Assert.Equal("#22AA66", world.Sidebar.Spaces[1].Color);
    }

    [Fact]
    public async Task The_sidebar_takes_the_active_Spaces_colour_and_follows_light_dark_and_high_contrast()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var work = world.Session.CreateSpace("Work", "chrome", "#E5484D");
        var home = world.Session.CreateSpace("Home", "edge", "#0A84FF");
        await world.Session.ActivateSpaceAsync(work.Id, bringForward: false);
        Assert.Equal("#E5484D", world.Sidebar.Theme.Accent);
        Assert.False(world.Sidebar.Theme.IsDark);

        await world.Session.ActivateSpaceAsync(home.Id, bringForward: false);
        Assert.Equal("#0A84FF", world.Sidebar.Theme.Accent);

        world.Platform.Appearance.Set(dark: true);
        Assert.True(world.Sidebar.Theme.IsDark);
        world.Platform.Appearance.Set(highContrast: true, reduceMotion: true);
        Assert.True(world.Sidebar.Theme.UseSystemColors);
        Assert.True(world.Sidebar.ReduceMotion);
    }
}

public class F4SidebarAcceptanceTests
{
    [Fact]
    public async Task Given_a_closed_pinned_item_Mail_when_it_is_clicked_then_one_tab_opens_at_its_address_in_the_Spaces_browser_and_when_it_is_clicked_again_from_another_tab_then_the_browser_switches_to_that_same_tab()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddPin(work, "Mail", "https://mail.example.com/inbox");
        var mail = world.Sidebar.Pinned.Single();
        Assert.True(mail.IsClosed);
        Assert.Contains("closed", mail.AutomationName);

        await world.Sidebar.ActivateRowCommand.ExecuteAsync(mail);

        var tab = chrome.State.Windows.Single().Tabs.Single();
        Assert.Equal("https://mail.example.com/inbox", tab.Url);
        Assert.Empty(edge.State.Windows);
        Assert.True(world.Sidebar.Pinned.Single().IsOpen);
        Assert.True(world.Sidebar.Pinned.Single().IsCurrent);
        Assert.Empty(world.Sidebar.OpenTabs); // The pinned item's tab is shown on the item, not twice.

        var other = chrome.SimOpenTab(chrome.State.Windows.Single().Ref, "Docs", "https://docs.example.com/")!;
        Assert.False(world.Sidebar.Pinned.Single().IsCurrent);
        chrome.ResetCalls();

        await world.Sidebar.ActivateRowCommand.ExecuteAsync(world.Sidebar.Pinned.Single());

        Assert.Equal(2, chrome.State.Windows.Single().Tabs.Count);
        Assert.Contains(chrome.Calls, c => c is FakeBrowserDriver.Call.FocusTab focus && focus.Tab == tab.Ref);
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Open);
        Assert.True(world.Sidebar.Pinned.Single().IsCurrent);
        Assert.NotNull(other);
    }

    [Fact]
    public async Task Given_an_open_tab_when_it_is_dragged_above_the_divider_then_it_is_pinned_and_Clear_no_longer_removes_it()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/"), ("News", "https://news.example.com/"), ("Board", "https://board.example.com/")], active: 2);
        var docs = world.Sidebar.OpenTabs.Single(t => t.Title == "Docs");
        var payload = DragPayload.OfTab(docs.Ref);
        var target = new DropTarget(SidebarZone.Pinned);
        Assert.True(world.Sidebar.CanDrop(payload, target));
        Assert.False(world.Sidebar.CanDrop(payload, new DropTarget(SidebarZone.Open)));

        await world.Sidebar.DropAsync(payload, target);

        Assert.Equal(["Docs"], world.Sidebar.Pinned.Select(p => p.Title));
        Assert.True(world.Sidebar.Pinned.Single().IsOpen);
        Assert.Equal(["News", "Board"], world.Sidebar.OpenTabs.Select(t => t.Title));
        Assert.True(world.Sidebar.CanClear);

        await world.Sidebar.ClearCommand.ExecuteAsync();

        var left = chrome.State.Windows.Single().Tabs.Select(t => t.Url).ToList();
        Assert.Contains("https://docs.example.com/", left);     // pinned: stays
        Assert.Contains("https://board.example.com/", left);    // the tab in front: stays
        Assert.DoesNotContain("https://news.example.com/", left);
        Assert.True(world.Sidebar.Pinned.Single().IsOpen);
        Assert.Equal("https://news.example.com/", world.Archive.Search().Single().Url);
        Assert.False(world.Sidebar.CanClear);
        Assert.False(world.Sidebar.ClearCommand.CanExecute(null));
    }

    [Theory]
    [InlineData("dockedLeft")]
    [InlineData("dockedRight")]
    public async Task Given_the_docked_sidebar_when_the_browser_window_is_moved_or_resized_then_the_sidebar_stays_attached_to_the_same_edge(string mode)
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        world.Platform.Native.WorkArea = new WindowFrame(0, 0, 2560, 1400);
        var browser = world.Platform.Native.Add(FakePlatform.ChromePath, "Docs - Google Chrome", new WindowFrame(600, 100, 1200, 800), foreground: true);
        var frames = new List<WindowFrame?>();
        world.App.Dock.FrameChanged += frames.Add;

        world.Session.UpdateSettings(s => s.SidebarMode = mode);

        var left = mode == "dockedLeft";
        Assert.True(world.Sidebar.IsDocked);
        Assert.Equal(browser, world.App.Dock.Target);
        Assert.Equal(left ? new WindowFrame(320, 100, 280, 800) : new WindowFrame(1800, 100, 280, 800), world.App.Dock.Frame);

        world.Platform.Native.Move(browser, new WindowFrame(900, 240, 1200, 800));
        Assert.Equal(left ? new WindowFrame(620, 240, 280, 800) : new WindowFrame(2100, 240, 280, 800), world.App.Dock.Frame);

        world.Platform.Native.Move(browser, new WindowFrame(900, 240, 1000, 600));
        Assert.Equal(left ? new WindowFrame(620, 240, 280, 600) : new WindowFrame(1900, 240, 280, 600), world.App.Dock.Frame);

        Assert.Equal(3, frames.Count);
        Assert.All(frames, f => Assert.NotNull(f));
        // Always edge to edge with the browser, on the side chosen.
        var last = frames[^1]!.Value;
        Assert.Equal(left ? 900 : 1900, left ? last.X + last.Width : last.X);
    }

    [Fact]
    public async Task Given_a_pinned_item_whose_tab_has_navigated_to_another_site_when_the_user_clicks_the_return_control_then_the_tab_loads_the_pinned_address()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddPin(work, "Mail", "https://mail.example.com/inbox");
        await world.Sidebar.ActivateRowCommand.ExecuteAsync(world.Sidebar.Pinned.Single());
        var tab = chrome.State.Windows.Single().Tabs.Single().Ref;
        Assert.False(world.Sidebar.Pinned.Single().HasMovedAway);

        chrome.SimNavigate(tab, "Elsewhere", "https://elsewhere.example.org/page");

        var row = world.Sidebar.Pinned.Single();
        Assert.True(row.HasMovedAway);
        Assert.Equal("Mail", row.Title);
        Assert.Contains("showing another page", row.AutomationName);
        Assert.Contains("https://elsewhere.example.org/page", row.ToolTip);

        await world.Sidebar.ReturnToPinnedCommand.ExecuteAsync(row);

        Assert.Equal("https://mail.example.com/inbox", chrome.State.Windows.Single().Tabs.Single().Url);
        Assert.Single(chrome.State.Windows.Single().Tabs);
        Assert.False(world.Sidebar.Pinned.Single().HasMovedAway);
    }
}
