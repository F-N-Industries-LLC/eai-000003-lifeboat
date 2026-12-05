using System.Diagnostics;
using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;
using Lifeboat.Launch;

namespace Lifeboat.App.Tests;

// The acceptance scenarios of F5 to F9 from docs/build-document.md, driven through the controller
// and the view models. Links arrive the way they do on Windows: as the hand-off of a second launch,
// with the app in front at that moment as the source.

public class F5MiniWindowAcceptanceTests
{
    private static readonly SourceApp Slack = new("slack.exe", "Slack");

    private static void MakeDefault(AppWorld world)
    {
        world.Services.DefaultBrowser.Register();
        foreach (var scheme in DefaultBrowserRegistration.Schemes)
            world.Platform.Registry.SetString(RegistryHive.CurrentUser,
                $@"Software\Microsoft\Windows\Shell\Associations\UrlAssociations\{scheme}\UserChoice", "ProgId", DefaultBrowserRegistration.ProgId);
    }

    [Fact]
    public async Task Given_Lifeboat_is_the_default_browser_and_no_rule_matches_when_the_user_clicks_a_link_in_Slack_then_a_mini_window_shows_the_page_within_1_second_and_no_Space_gains_a_tab()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        MakeDefault(world);
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        Assert.True(world.Services.DefaultBrowser.IsDefault);

        // Windows starts Lifeboat with the link; that launch hands it to the instance already running.
        var launch = LaunchRequest.Parse(["--link", "--", "https://news.example.com/article"]);
        var clock = Stopwatch.StartNew();
        world.App.Receive(new HandoffMessage(launch.Links, launch.Background, Slack));
        clock.Stop();

        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(1), clock.Elapsed.ToString());
        var open = Assert.IsType<FakeBrowserDriver.Call.Open>(chrome.Calls.Last(c => c is FakeBrowserDriver.Call.Open));
        Assert.IsType<OpenPlacement.MiniWindow>(open.Request.Placement);
        var mini = chrome.State.Windows.Single(w => w.Kind == WindowKind.App);
        Assert.Equal("https://news.example.com/article", mini.Tabs.Single().Url);
        // No Space gained a tab, and the mini window is not in the sidebar.
        Assert.Equal(["https://docs.example.com/"], world.Sidebar.OpenTabs.Select(t => t.Url));
        Assert.Equal([1], world.Sidebar.Spaces.Select(s => s.OpenTabCount));
        Assert.False(world.App.Notices.HasMessage);
    }

    [Fact]
    public async Task On_a_PC_the_link_starts_the_browser_with_an_app_window_which_Lifeboat_finds_and_puts_in_the_middle_of_the_screen()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        world.Session.CreateSpace("Work", "chrome");
        world.Platform.Native.WorkArea = new WindowFrame(0, 0, 1920, 1040);
        var existing = world.Platform.Native.Add(FakePlatform.ChromePath, "Docs - Google Chrome", new WindowFrame(100, 100, 1200, 800));
        nint appWindow = 0;
        world.WhileLookingForMiniWindow = () =>
        {
            // The browser takes a moment to show the window, at a size and place of its own choosing.
            if (appWindow == 0) appWindow = world.Platform.Native.Add(FakePlatform.ChromePath, "news.example.com", new WindowFrame(30, 30, 500, 400));
        };
        world.Platform.Processes.Started.Clear();

        await world.App.OpenLinksAsync(["https://news.example.com/article"], Slack);

        var (file, arguments) = world.Platform.Processes.Started.Single();
        Assert.Equal(FakePlatform.ChromePath, file);
        Assert.Equal(["--app=https://news.example.com/article", "--window-size=520,720", "--window-position=700,160"], arguments);
        Assert.Equal(new WindowFrame(700, 160, 520, 720), world.Platform.Native.Get(appWindow)!.Frame);
        Assert.Equal((appWindow, new WindowFrame(700, 160, 520, 720)), world.Platform.Native.FramesSet.Single());
        var tracked = world.MiniWindows.Tracked.Single();
        Assert.Equal((appWindow, BrowserId.Chrome, "https://news.example.com/article"), (tracked.Handle, tracked.Browser, tracked.Url));
        Assert.False(world.MiniWindows.IsMiniWindow(existing));
        Assert.Single(world.Session.MiniWindows);
        Assert.Empty(world.App.Sidebar.OpenTabs);
    }

    [Fact]
    public async Task Given_a_mini_window_showing_an_article_when_the_user_chooses_Open_in_Space_and_picks_Work_then_the_page_appears_as_an_open_tab_in_Work_and_the_mini_window_closes()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var home = world.AddSpace("Home", "chrome");
        var work = world.AddSpace("Work", "chrome");
        await world.Session.ActivateSpaceAsync(home.Id, bringForward: false);
        await world.App.OpenLinksAsync(["https://news.example.com/article"], Slack);
        var minis = new MiniWindowsViewModel(world.Services);
        var row = minis.Windows.Single();
        Assert.Equal("https://news.example.com/article", row.Url);

        minis.OpenInSpaceCommand.Execute(row);
        var picker = world.Windows.Showing<SpacePickerViewModel>()!;
        Assert.Equal(["Home", "Work"], picker.Spaces.Select(s => s.Name));
        await picker.PickCommand.ExecuteAsync(picker.Spaces.Single(s => s.Name == "Work"));

        Assert.Null(world.Windows.Showing<SpacePickerViewModel>());
        Assert.DoesNotContain(chrome.State.Windows, w => w.Kind == WindowKind.App);
        Assert.Empty(world.Session.MiniWindows);
        Assert.Empty(minis.Windows);
        Assert.Equal(work.Id, world.Sidebar.SpaceId);
        Assert.Equal(["https://news.example.com/article"], world.Sidebar.OpenTabs.Select(t => t.Url));
        Assert.Equal(0, world.Archive.Count()); // Moved, not closed: nothing goes to the archive.
    }

    [Fact]
    public async Task On_a_PC_Open_in_Space_opens_the_page_in_the_Space_and_closes_the_mini_window_as_a_window()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        var work = world.Session.CreateSpace("Work", "chrome");
        nint appWindow = 0;
        world.WhileLookingForMiniWindow = () =>
        {
            if (appWindow == 0) appWindow = world.Platform.Native.Add(FakePlatform.ChromePath, "news.example.com", new WindowFrame(30, 30, 500, 400));
        };
        await world.App.OpenLinksAsync(["https://news.example.com/article"], Slack);
        world.Platform.Processes.Started.Clear();

        world.App.PromptSpaceForMiniWindow(world.Session.MiniWindows.Single().Id);
        var picker = world.Platform.Windows.Showing<SpacePickerViewModel>()!;
        await picker.PickCommand.ExecuteAsync(picker.Spaces.Single());

        Assert.Null(world.Platform.Native.Get(appWindow));
        Assert.Empty(world.MiniWindows.Tracked);
        Assert.Empty(world.Session.MiniWindows);
        Assert.Equal(work.Id, world.Session.ActiveSpaceId);
        Assert.Contains("https://news.example.com/article", world.LastCommandLine);
        Assert.DoesNotContain("--app=", world.LastCommandLine);
    }

    [Fact]
    public async Task Given_a_mini_window_left_untouched_for_6_hours_when_the_period_ends_then_it_closes_and_its_page_is_in_the_archive()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        await world.App.OpenLinksAsync(["https://news.example.com/article"], Slack);
        world.Clock.Advance(TimeSpan.FromHours(3));
        await world.App.OpenLinksAsync(["https://blog.example.org/post"], Slack);
        Assert.Equal(2, chrome.State.Windows.Count(w => w.Kind == WindowKind.App));

        // The app's own timer runs the check; nobody has to open anything.
        world.Clock.Advance(TimeSpan.FromHours(3) - TimeSpan.FromMinutes(2));
        Assert.Equal(2, chrome.State.Windows.Count(w => w.Kind == WindowKind.App));
        world.Clock.Advance(TimeSpan.FromMinutes(2));

        Assert.Equal(["https://blog.example.org/post"], chrome.State.Windows.Where(w => w.Kind == WindowKind.App).SelectMany(w => w.Tabs).Select(t => t.Url));
        var entry = Assert.Single(world.Archive.All());
        Assert.Equal(("https://news.example.com/article", ArchiveReason.MiniWindow), (entry.Url, entry.Reason));
        var archive = new ArchiveViewModel(world.Services);
        Assert.Equal("Mini window", archive.Entries.Single().SpaceName);
    }

    [Fact]
    public async Task On_a_PC_without_the_extension_an_idle_mini_window_is_archived_under_the_address_it_was_opened_with_and_closed_as_a_window()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        world.Session.CreateSpace("Work", "chrome");
        var opened = new List<nint>();
        var pending = false;
        world.WhileLookingForMiniWindow = () =>
        {
            if (!pending) return;
            pending = false;
            opened.Add(world.Platform.Native.Add(FakePlatform.ChromePath, "A page", new WindowFrame(30, 30, 500, 400)));
        };
        pending = true;
        await world.App.OpenLinksAsync(["https://news.example.com/article"], Slack);
        world.Clock.Advance(TimeSpan.FromHours(3));
        pending = true;
        await world.App.OpenLinksAsync(["https://blog.example.org/post"], Slack);
        Assert.Equal(2, world.MiniWindows.Tracked.Count);

        // The user looks at the second one after five hours: its period starts again.
        world.Clock.Advance(TimeSpan.FromHours(2));
        world.Platform.Native.SetForeground(opened[1]);
        world.Clock.Advance(TimeSpan.FromHours(1));
        await world.App.MaintainAsync();

        Assert.Null(world.Platform.Native.Get(opened[0]));
        Assert.NotNull(world.Platform.Native.Get(opened[1]));
        var entry = Assert.Single(world.Session.Archive.All());
        Assert.Equal(("https://news.example.com/article", "A page", ArchiveReason.MiniWindow, "chrome"), (entry.Url, entry.Title, entry.Reason, entry.Browser));
        Assert.Equal(opened[1], world.MiniWindows.Tracked.Single().Handle);
    }

    [Fact]
    public async Task A_mini_window_that_will_not_close_is_not_left_in_the_archive_as_if_it_had()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        nint appWindow = 0;
        world.WhileLookingForMiniWindow = () =>
        {
            if (appWindow == 0) appWindow = world.Platform.Native.Add(FakePlatform.ChromePath, "A page", new WindowFrame(30, 30, 500, 400));
        };
        await world.App.OpenLinksAsync(["https://news.example.com/article"], Slack);
        world.Platform.Native.Stubborn.Add(appWindow);

        world.Clock.Advance(TimeSpan.FromHours(7));
        await world.App.MaintainAsync();

        Assert.NotNull(world.Platform.Native.Get(appWindow));
        Assert.Empty(world.Session.Archive.All());
        Assert.Single(world.MiniWindows.Tracked);
    }

    // ---- Requirements of F5 beyond the scenarios ----

    [Fact]
    public async Task When_Lifeboat_is_not_the_default_browser_the_settings_say_links_cannot_be_caught_and_Make_Default_registers_it_and_opens_Windows_settings()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var minis = new MiniWindowsViewModel(world.Services);
        await minis.LoadAsync();

        Assert.True(minis.IsNotDefaultBrowser);
        Assert.Contains("cannot catch links", minis.DefaultBrowserText);
        Assert.Contains("Windows does not let an app make itself the default", minis.DefaultBrowserText);
        Assert.False(world.Services.DefaultBrowser.IsRegistered); // Nothing was written before the user asked.

        minis.MakeDefaultCommand.Execute(null);

        Assert.True(world.Services.DefaultBrowser.IsRegistered);
        Assert.Equal(["ms-settings:defaultapps"], world.Platform.Opener.Opened);
        Assert.True(minis.IsNotDefaultBrowser); // Only the user can make the choice, in the page that opened.

        MakeDefault(world);
        minis.RecheckDefaultCommand.Execute(null);
        Assert.True(minis.IsDefaultBrowser);
        Assert.Contains("is your default browser", minis.DefaultBrowserText);
    }

    [Fact]
    public async Task With_mini_windows_switched_off_a_link_from_another_app_opens_in_the_active_Space()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        var minis = new MiniWindowsViewModel(world.Services);
        Assert.True(minis.IsEnabled);

        minis.IsEnabled = false;
        await world.App.OpenLinksAsync(["https://news.example.com/article"], Slack);

        Assert.DoesNotContain(chrome.State.Windows, w => w.Kind == WindowKind.App);
        Assert.Equal(["https://news.example.com/article"], world.Sidebar.OpenTabs.Select(t => t.Url));
    }

    [Fact]
    public async Task The_mini_window_browser_and_idle_period_are_chosen_in_settings_and_the_limits_of_the_browser_are_stated()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        var minis = new MiniWindowsViewModel(world.Services);
        await minis.LoadAsync();
        Assert.Equal(["The first connected browser", "Google Chrome", "Microsoft Edge"], minis.Browsers.Select(b => b.Label));
        Assert.Equal("After 6 hours", minis.IdlePeriod.Label);

        minis.Browser = minis.Browsers.Single(b => b.Id == "edge");
        minis.IdlePeriod = minis.IdleChoices.Single(c => c.Label == "Never");
        await world.App.OpenLinksAsync(["https://news.example.com/article"], Slack);

        Assert.Single(edge.State.Windows, w => w.Kind == WindowKind.App);
        Assert.Empty(chrome.State.Windows);
        Assert.Equal(0, world.Session.Document.Settings.MiniWindowIdleHours);
        world.Clock.Advance(TimeSpan.FromDays(30));
        Assert.Single(edge.State.Windows, w => w.Kind == WindowKind.App);
    }

    [Fact]
    public async Task On_a_PC_the_settings_say_what_an_unpaired_browser_cannot_do_for_mini_windows()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        var minis = new MiniWindowsViewModel(world.App.Services);
        await minis.LoadAsync();

        Assert.True(minis.HasIdleNote);
        Assert.Contains("archived under the address it was opened with", minis.IdleNote);
        Assert.False(minis.HasNoBrowserNote);

        await using var empty = await new PcWorld().StartAsync();
        var none = new MiniWindowsViewModel(empty.App.Services);
        await none.LoadAsync();
        Assert.Contains("No browser that Lifeboat can use is installed", none.NoBrowserNote);
    }

    [Fact]
    public async Task The_new_mini_window_command_shows_a_search_field_and_what_is_typed_opens_in_a_mini_window()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");

        await world.App.Commands.RunAsync(CommandIds.MiniWindowNew);
        var bar = world.Windows.Showing<CommandBarViewModel>()!;
        Assert.Equal(CommandBarMode.MiniWindow, bar.Mode);
        Assert.Equal("New mini window", bar.Title);
        bar.Query = "news.example.com/today";
        Assert.All(bar.Results, r => Assert.True(r.Result.Kind is CommandBarResultKind.OpenAddress or CommandBarResultKind.SearchWeb));
        await bar.ExecuteCommand.ExecuteAsync();

        Assert.Null(world.Windows.Showing<CommandBarViewModel>());
        Assert.StartsWith("https://news.example.com/today", chrome.State.Windows.Single(w => w.Kind == WindowKind.App).Tabs.Single().Url);
        Assert.Empty(world.Sidebar.OpenTabs);
    }
}

public class F6RoutingAcceptanceTests
{
    private static RoutingViewModel Routing(AppWorld world) => new(world.Services);

    private static async Task AddRuleAsync(RoutingViewModel routing, string matchType, string value, string? source, string kind, string destinationLabel)
    {
        await routing.LoadAsync();
        routing.AddCommand.Execute(null);
        var editor = routing.Editor!;
        editor.MatchType = editor.MatchTypes.Single(m => m.Label == matchType);
        editor.MatchValue = value;
        editor.SourceApp = source ?? "";
        editor.DestinationKind = editor.DestinationKinds.Single(d => d.Label == kind);
        if (editor.NeedsDestination) editor.Destination = editor.Destinations.Single(d => d.Label == destinationLabel);
        routing.SaveCommand.Execute(null);
        Assert.Null(routing.Editor);
    }

    [Fact]
    public async Task Given_the_rule_host_is_zoom_us_open_in_Work_when_a_Zoom_link_is_clicked_in_Calendar_then_it_opens_as_a_tab_in_Works_window_and_no_mini_window_appears()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        var window = chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        var routing = Routing(world);
        await AddRuleAsync(routing, "Host is", "zoom.us", null, "A Space", "Work");
        Assert.Equal("Host is “zoom.us” → Space Work", routing.Rules.Single().Summary);

        world.App.Receive(new HandoffMessage(["https://zoom.us/j/123456"], false, new SourceApp("outlookcal.exe", "Calendar")));

        Assert.Equal(["https://docs.example.com/", "https://zoom.us/j/123456"], chrome.State.Windows.Single(w => w.Ref == window.Ref).Tabs.Select(t => t.Url));
        Assert.DoesNotContain(chrome.State.Windows, w => w.Kind == WindowKind.App);
        Assert.Empty(world.Session.MiniWindows);
        Assert.Contains(world.Sidebar.OpenTabs, t => t.Url == "https://zoom.us/j/123456");
        Assert.Equal(work.Id, world.Sidebar.SpaceId);
    }

    [Fact]
    public async Task Given_rule_A_contains_github_com_acme_open_in_Work_above_rule_B_host_is_github_com_open_in_Home_when_a_link_to_github_com_acme_app_arrives_then_it_opens_in_Work()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddSpace("Home", "edge");
        var routing = Routing(world);
        await AddRuleAsync(routing, "Address contains", "github.com/acme", null, "A Space", "Work");
        await AddRuleAsync(routing, "Host is", "github.com", null, "A Space", "Home");
        Assert.Equal([1, 2], routing.Rules.Select(r => r.Number));

        await world.App.OpenLinksAsync(["https://github.com/acme/app"], null);

        Assert.Equal("https://github.com/acme/app", chrome.State.Windows.Single().Tabs.Single().Url);
        Assert.Empty(edge.State.Windows);
        Assert.Equal(work.Id, world.Session.Tabs.Single().SpaceId);

        // Order is the rule: with B moved above A the same link goes Home.
        routing.MoveUpCommand.Execute(routing.Rules[1]);
        Assert.Equal(["Host is “github.com” → Space Home", "Address contains “github.com/acme” → Space Work"], routing.Rules.Select(r => r.Summary));
        await world.App.OpenLinksAsync(["https://github.com/acme/other"], null);
        Assert.Equal("https://github.com/acme/other", edge.State.Windows.Single().Tabs.Single().Url);
    }

    [Fact]
    public async Task A_rule_dragged_onto_another_takes_its_place_and_the_others_keep_their_order()
    {
        // F6 requirement 4, "drag to reorder": the settings view calls Move with the place of the rule that was dropped on.
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        var routing = Routing(world);
        foreach (var host in new[] { "a.example", "b.example", "c.example" }) await AddRuleAsync(routing, "Host is", host, null, "A Space", "Work");
        string[] Order() => routing.Rules.Select(r => r.Summary[..18]).ToArray();
        Assert.Equal(["Host is “a.example", "Host is “b.example", "Host is “c.example"], Order());

        routing.Move(routing.Rules[0], routing.Rules[2].Number - 1); // The first, dropped on the last.
        Assert.Equal(["Host is “b.example", "Host is “c.example", "Host is “a.example"], Order());
        Assert.Equal([1, 2, 3], routing.Rules.Select(r => r.Number));

        routing.Move(routing.Rules[2], routing.Rules[0].Number - 1); // The last, dropped on the first.
        Assert.Equal(["Host is “a.example", "Host is “b.example", "Host is “c.example"], Order());

        // Dropped on itself, or nowhere: nothing changes and nothing is written.
        var revision = world.Session.Document.Rules.Select(r => r.Id).ToArray();
        routing.Move(routing.Rules[1], 1);
        routing.Move(routing.Rules[1], 7);
        routing.Move(routing.Rules[1], -1);
        Assert.Equal(revision, world.Session.Document.Rules.Select(r => r.Id));
    }

    [Fact]
    public async Task Given_the_rule_links_from_Slack_open_in_Chrome_profile_Company_when_a_link_is_clicked_in_Slack_while_an_Edge_window_is_frontmost_then_it_opens_in_a_Chrome_window_signed_in_to_Company()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        world.AddSpace("Home", "edge");
        edge.SimOpenWindow([("Food", "https://food.example.com/")]);
        world.Platform.Native.Add(FakePlatform.EdgePath, "Food - Microsoft Edge", new WindowFrame(0, 0, 1200, 800), foreground: true);
        var routing = Routing(world);
        await AddRuleAsync(routing, "Address contains", "", "Slack", "A browser profile", "Google Chrome: Company");
        Assert.Equal("Any address, from Slack → Google Chrome, profile Profile 1", routing.Rules.Single().Summary);

        // The second launch finds Slack in front, because that is where the click happened.
        var slackWindow = world.Platform.Native.Add(@"C:\Users\sam\AppData\Local\slack\slack.exe", "Slack", new WindowFrame(0, 0, 900, 700), "Chrome_WidgetWin_1", processId: 4242);
        world.Platform.Native.DisplayNames[4242] = "Slack";
        world.Platform.Native.SetForeground(slackWindow);
        var source = SourceAppResolver.FromForeground(world.Platform.Native.Current(), FakePlatform.ExePath);
        world.Platform.Native.SetForeground(world.Platform.Native.TopLevelWindows().Single(w => w.ExecutablePath == FakePlatform.EdgePath).Handle);
        world.App.Receive(new HandoffMessage(["https://intranet.example.com/page"], false, source));

        var window = chrome.State.Windows.Single();
        Assert.Equal("Profile 1", chrome.ProfileOf(window.Ref));
        Assert.Equal("https://intranet.example.com/page", window.Tabs.Single().Url);
        Assert.Equal(1, edge.State.Windows.Sum(w => w.Tabs.Count));
        Assert.Empty(world.Session.MiniWindows);

        // The same link from another app is not caught by the rule: it falls to the mini window.
        await world.App.OpenLinksAsync(["https://intranet.example.com/page"], new SourceApp("teams.exe", "Microsoft Teams"));
        Assert.Single(world.Session.MiniWindows);
    }

    [Fact]
    public async Task Given_the_test_field_when_the_user_pastes_an_address_that_no_rule_matches_then_it_shows_the_fallback_destination()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        var routing = Routing(world);
        await AddRuleAsync(routing, "Host is", "zoom.us", null, "A Space", "Work");
        chrome.ResetCalls();

        routing.TestAddress = "https://example.org/some/page";

        Assert.True(routing.HasTestResult);
        Assert.Equal("No rule matches: opens in the mini window", routing.TestResult);
        Assert.DoesNotContain(routing.Rules, r => r.IsMatched);

        routing.Fallback = routing.Fallbacks.Single(f => f.Label == "The active Space");
        Assert.Equal("No rule matches: opens in the active Space", routing.TestResult);

        routing.TestAddress = "https://zoom.us/j/9";
        Assert.Equal("Rule 1: opens in Work", routing.TestResult);
        Assert.True(routing.Rules.Single().IsMatched);

        routing.TestAddress = "";
        Assert.False(routing.HasTestResult);
        Assert.False(routing.Rules.Single().IsMatched);
        Assert.Empty(chrome.Calls); // Testing opens nothing.
    }

    // ---- Requirements of F6 beyond the scenarios ----

    [Fact]
    public async Task The_rule_form_offers_Spaces_browsers_and_profiles_and_never_a_Safari_profile()
    {
        var chrome = FakeBrowserDriver.Chrome();
        var safari = FakeBrowserDriver.Safari();
        var missing = FakeBrowserDriver.Edge(installed: false, running: false);
        await using var world = new AppWorld(chrome, safari, missing);
        await world.StartAsync(BrowserId.Chrome, BrowserId.Safari);
        world.AddSpace("Work", "chrome");
        var routing = Routing(world);
        await routing.LoadAsync();
        routing.AddCommand.Execute(null);
        var editor = routing.Editor!;

        Assert.Equal(["Address contains", "Address starts with", "Host is", "Host ends with", "Regular expression"], editor.MatchTypes.Select(m => m.Label));
        Assert.Equal(["Work"], editor.Destinations.Select(d => d.Label));
        editor.DestinationKind = editor.DestinationKinds.Single(d => d.Label == "A browser");
        Assert.Equal(["Google Chrome", "Safari"], editor.Destinations.Select(d => d.Label)); // Edge is not installed: not offered.
        editor.DestinationKind = editor.DestinationKinds.Single(d => d.Label == "A browser profile");
        Assert.Equal(["Google Chrome: Personal", "Google Chrome: Company"], editor.Destinations.Select(d => d.Label));
        Assert.DoesNotContain(editor.Destinations, d => d.Id.StartsWith("safari", StringComparison.Ordinal));
        editor.DestinationKind = editor.DestinationKinds.Single(d => d.Label == "The mini window");
        Assert.False(editor.NeedsDestination);
    }

    [Fact]
    public async Task A_rule_with_nothing_to_match_or_a_bad_expression_is_refused_or_flagged_in_the_form()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        var routing = Routing(world);
        await routing.LoadAsync();
        routing.AddCommand.Execute(null);
        var editor = routing.Editor!;

        routing.SaveCommand.Execute(null);
        Assert.Equal("A rule needs an address part or a source app.", editor.Error);
        Assert.NotNull(routing.Editor);
        Assert.Empty(routing.Rules);

        editor.MatchType = editor.MatchTypes.Single(m => m.Label == "Regular expression");
        editor.MatchValue = "([a-z";
        Assert.Contains("not valid", editor.PatternWarning);
        editor.MatchValue = @"^https://(www\.)?example\.com/";
        Assert.Null(editor.PatternWarning);
        routing.CancelEditCommand.Execute(null);
        Assert.Null(routing.Editor);
        Assert.Empty(routing.Rules);
    }

    /// <summary>Review finding 25 (routing rule 5, shared/fixtures/routing/regex-portability.json): a warning, never a refusal.</summary>
    [Fact]
    public async Task A_regex_rule_using_w_d_or_b_shows_the_portability_note_in_the_form_and_in_the_list_and_is_saved_all_the_same()
    {
        const string note = @"\w, \d and \b match only ASCII letters and digits in the browser extension but letters and digits of every language on Mac and Windows. Use [A-Za-z0-9_] or [0-9] for a rule that works the same everywhere.";
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        var routing = Routing(world);
        await routing.LoadAsync();
        routing.AddCommand.Execute(null);
        var editor = routing.Editor!;
        editor.MatchType = editor.MatchTypes.Single(m => m.Label == "Regular expression");

        editor.MatchValue = @"[\w-]+\.example";
        Assert.Equal(note, editor.PatternWarning);
        editor.MatchValue = @"\\w";
        Assert.Null(editor.PatternWarning);
        editor.MatchValue = @"([a-z";
        Assert.Contains("not valid", editor.PatternWarning);
        editor.MatchValue = @"\d+";
        Assert.Equal(note, editor.PatternWarning);
        editor.MatchType = editor.MatchTypes.Single(m => m.Label == "Address contains");
        Assert.Null(editor.PatternWarning);
        routing.CancelEditCommand.Execute(null);

        await AddRuleAsync(routing, "Regular expression", @"[\w-]+\.example", null, "A Space", "Work");
        await AddRuleAsync(routing, "Regular expression", @"[A-Za-z0-9_-]+\.example", null, "A Space", "Work");
        Assert.Equal(2, world.Session.Document.Rules.Count);
        Assert.True(routing.Rules[0].HasProblem);
        Assert.Equal(note, routing.Rules[0].Problem);
        Assert.Contains(note, routing.Rules[0].AutomationName);
        Assert.False(routing.Rules[1].HasProblem);
    }

    [Fact]
    public async Task Rules_can_be_edited_switched_off_deleted_with_undo_and_a_rule_for_a_deleted_Space_says_why_it_is_skipped()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddSpace("Home", "edge");
        var routing = Routing(world);
        await AddRuleAsync(routing, "Host is", "zoom.us", null, "A Space", "Work");
        await AddRuleAsync(routing, "Host ends with", "example.com", "Outlook", "The mini window", "");

        routing.EditCommand.Execute(routing.Rules[0]);
        Assert.Equal("Edit rule", routing.Editor!.Heading);
        Assert.Equal("zoom.us", routing.Editor.MatchValue);
        Assert.Equal("Work", routing.Editor.Destination!.Label);
        routing.Editor.Destination = routing.Editor.Destinations.Single(d => d.Label == "Home");
        routing.SaveCommand.Execute(null);
        Assert.Equal("Host is “zoom.us” → Space Home", routing.Rules[0].Summary);

        routing.Rules[1].IsEnabled = false;
        Assert.False(world.Session.Document.RulesInOrder().ElementAt(1).Enabled);
        Assert.Contains("switched off", routing.Rules[1].AutomationName);

        routing.DeleteCommand.Execute(routing.Rules[1]);
        Assert.Single(routing.Rules);
        await world.App.Notices.UndoCommand.ExecuteAsync();
        Assert.Equal(2, routing.Rules.Count);

        routing.EditCommand.Execute(routing.Rules[0]);
        routing.Editor!.Destination = routing.Editor.Destinations.Single(d => d.Label == "Work");
        routing.SaveCommand.Execute(null);
        await world.Session.DeleteSpaceAsync(work.Id);
        Assert.True(routing.Rules[0].HasProblem);
        Assert.Contains("no longer exists", routing.Rules[0].Problem);
        Assert.Contains("Windows does not say which app a link came from", routing.SourceAppNote);
    }

    [Fact]
    public async Task A_link_is_never_dropped_what_is_not_a_web_address_is_refused_and_a_failure_is_reported_with_the_link()
    {
        var chrome = FakeBrowserDriver.Chrome(installed: false, running: false);
        await using var world = new AppWorld(chrome);
        await world.StartAsync();

        await world.App.OpenLinksAsync(["file:///C:/Windows/win.ini"], null);
        Assert.Contains("not a web address", world.App.Notices.Message);
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Open);

        await world.App.OpenLinksAsync(["https://example.com/page"], null);
        Assert.Contains("https://example.com/page could not be opened", world.App.Notices.Message);
        Assert.Contains("https://example.com/page could not be opened", world.App.Notices.History[^1]);
    }
}

public class F7CommandBarAcceptanceTests
{
    private static KeyChord Chord(string shortcut) => VirtualKeys.ToChord(Shortcut.Parse(shortcut)!.Value)!.Value;

    [Fact]
    public async Task Given_a_tab_titled_Q3_budget_open_in_another_Space_when_the_user_opens_the_command_bar_types_q3_bud_and_presses_Return_then_that_Space_becomes_active_and_the_tab_is_focused()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        var window = chrome.SimOpenWindow([("Inbox", "https://mail.example.com/"), ("Q3 budget", "https://sheets.example.com/q3"), ("Roadmap", "https://docs.example.com/roadmap")]);
        var home = world.AddSpace("Home", "edge");
        await world.Session.ActivateSpaceAsync(home.Id, bringForward: false);
        edge.SimOpenWindow([("Food", "https://food.example.com/")]);
        Assert.Equal(home.Id, world.Sidebar.SpaceId);
        chrome.ResetCalls();

        world.Platform.Hotkeys.Press(Chord("Ctrl+Alt+Space"));
        var bar = world.Windows.Showing<CommandBarViewModel>()!;
        bar.Query = "q3 bud";
        Assert.Equal("Q3 budget", bar.Selected!.Title);
        Assert.Equal("Open tabs", bar.Selected.SectionTitle);
        Assert.True(bar.Selected.IsFirstInSection);
        Assert.Equal("Work", bar.Selected.SpaceName);
        await bar.ExecuteCommand.ExecuteAsync();

        Assert.Null(world.Windows.Showing<CommandBarViewModel>());
        Assert.Equal(work.Id, world.Session.ActiveSpaceId);
        Assert.Equal("Work", world.Sidebar.SpaceName);
        var budget = window.Tabs[1].Ref;
        Assert.Contains(chrome.Calls, c => c is FakeBrowserDriver.Call.FocusTab focus && focus.Tab == budget);
        Assert.True(world.Sidebar.OpenTabs.Single(t => t.Title == "Q3 budget").IsCurrent);
    }

    [Fact]
    public async Task Given_the_Ctrl_T_option_is_on_and_Chrome_is_frontmost_when_the_user_presses_Ctrl_T_then_the_command_bar_opens_and_Chrome_opens_no_new_tab()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        var chromeWindow = world.Platform.Native.Add(FakePlatform.ChromePath, "Docs - Google Chrome", new WindowFrame(0, 0, 1200, 800), foreground: true);
        var notepad = world.Platform.Native.Add(@"C:\Windows\System32\notepad.exe", "Untitled - Notepad", new WindowFrame(50, 50, 600, 400), "Notepad");
        var ctrlT = new KeyChord(HotkeyModifiers.Control, 'T');

        // Off by default: no hook exists and the key reaches the browser.
        Assert.False(world.Platform.Hook.IsInstalled);
        Assert.False(world.Platform.Hook.Press(ctrlT));

        world.App.ShowSettings();
        var settings = world.Windows.Showing<SettingsViewModel>()!;
        settings.ReplaceNewTab = true;
        Assert.True(world.Platform.Hook.IsInstalled);
        Assert.Contains("that one key only", settings.ReplaceNewTabNote);

        var swallowed = world.Platform.Hook.Press(ctrlT);

        Assert.True(swallowed); // The browser never sees the key, so it opens no tab.
        Assert.Single(chrome.State.Windows.Single().Tabs);
        Assert.NotNull(world.Windows.Showing<CommandBarViewModel>());
        world.App.CommandBar.CloseCommand.Execute(null);

        // In any other app, and for any other key, nothing is taken.
        world.Platform.Native.SetForeground(notepad);
        Assert.False(world.Platform.Hook.Press(ctrlT));
        world.Platform.Native.SetForeground(chromeWindow);
        Assert.False(world.Platform.Hook.Press(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Shift, 'T')));
        Assert.False(world.Platform.Hook.Press(new KeyChord(HotkeyModifiers.Control, 'W')));
        Assert.Null(world.Windows.Showing<CommandBarViewModel>());

        settings.ReplaceNewTab = false;
        Assert.False(world.Platform.Hook.IsInstalled);
        Assert.Equal(1, world.Platform.Hook.InstallCount);
    }

    [Fact]
    public async Task Given_Edge_is_frontmost_on_any_page_when_the_user_presses_the_copy_address_key_then_the_clipboard_holds_that_pages_address()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/guide")]);
        edge.SimOpenWindow([("Recipe", "https://food.example.com/recipes/42?servings=4#steps")]);
        world.Platform.Native.Add(FakePlatform.ChromePath, "Docs - Google Chrome", new WindowFrame(0, 0, 1200, 800), foreground: true);
        var edgeWindow = world.Platform.Native.Add(FakePlatform.EdgePath, "Recipe - Microsoft Edge", new WindowFrame(100, 0, 1200, 800));

        world.Platform.Native.SetForeground(edgeWindow);
        Assert.True(world.Platform.Hotkeys.Press(Chord("Ctrl+Alt+C")));

        Assert.Equal("https://food.example.com/recipes/42?servings=4#steps", world.Platform.Clipboard.Text);

        Assert.True(world.Platform.Hotkeys.Press(Chord("Ctrl+Alt+Shift+C")));
        Assert.Equal("[Recipe](https://food.example.com/recipes/42?servings=4#steps)", world.Platform.Clipboard.Text);
    }

    // ---- Requirements of F7 beyond the scenarios ----

    [Fact]
    public async Task Escape_closes_the_command_bar_and_nothing_else_happens()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        var document = world.Store.Document;
        chrome.ResetCalls();

        world.App.ShowCommandBar();
        var bar = world.Windows.Showing<CommandBarViewModel>()!;
        bar.Query = "docs";
        bar.SelectNextCommand.Execute(null);
        bar.CloseCommand.Execute(null);

        Assert.Null(world.Windows.Showing<CommandBarViewModel>());
        Assert.Empty(chrome.Calls);
        Assert.Same(document, world.Store.Document);
        Assert.Equal(work.Id, world.Session.ActiveSpaceId);
        Assert.Null(world.Platform.Clipboard.Text);

        // Opened again it starts empty.
        world.App.ShowCommandBar();
        Assert.Equal("", bar.Query);
    }

    [Fact]
    public async Task The_command_bar_groups_results_under_headings_and_the_arrow_keys_wrap_around()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddPin(work, "Budget tracker", "https://sheets.example.com/tracker");
        chrome.SimOpenWindow([("Budget review", "https://docs.example.com/budget")]);
        world.App.ShowCommandBar();
        var bar = world.App.CommandBar;

        bar.Query = "budget";

        Assert.True(bar.Results.Count >= 2);
        var sections = bar.Results.Select(r => r.SectionTitle).ToList();
        Assert.Equal(sections.Distinct().Count(), bar.Results.Count(r => r.IsFirstInSection));
        Assert.Contains("Open tabs", sections);
        Assert.Contains("Favorites and pinned", sections);
        Assert.Same(bar.Results[0], bar.Selected);
        bar.SelectPreviousCommand.Execute(null);
        Assert.Same(bar.Results[^1], bar.Selected);
        bar.SelectNextCommand.Execute(null);
        Assert.Same(bar.Results[0], bar.Selected);
        Assert.All(bar.Results, r => Assert.False(string.IsNullOrWhiteSpace(r.AutomationName)));

        bar.Query = "zzzz-nothing-like-this";
        Assert.All(bar.Results, r => Assert.True(r.Result.Kind is CommandBarResultKind.SearchWeb or CommandBarResultKind.OpenAddress));
    }

    [Fact]
    public async Task An_address_typed_into_the_command_bar_opens_in_the_active_Space_and_with_Alt_in_a_mini_window()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        world.App.ShowCommandBar();
        var bar = world.App.CommandBar;

        bar.Query = "example.com/docs";
        Assert.Equal(CommandBarResultKind.OpenAddress, bar.Selected!.Result.Kind);
        await bar.ExecuteCommand.ExecuteAsync();
        Assert.StartsWith("https://example.com/docs", world.Sidebar.OpenTabs.Single().Url);

        world.App.ShowCommandBar();
        bar.Query = "example.org/aside";
        // Since X3, Alt+Enter offers where to open the page; the mini window is the first choice.
        Assert.Contains("Alt+Enter", bar.Hint);
        await bar.ExecuteAlternateCommand.ExecuteAsync();
        var picker = world.Windows.Showing<ChoicePickerViewModel>()!;
        Assert.Equal("Open in a mini window", picker.Choices[0].Label);
        await picker.PickCommand.ExecuteAsync(picker.Choices[0]);
        Assert.StartsWith("https://example.org/aside", chrome.State.Windows.Single(w => w.Kind == WindowKind.App).Tabs.Single().Url);
        Assert.Single(world.Sidebar.OpenTabs);
    }

    [Fact]
    public async Task Actions_are_listed_in_the_command_bar_with_their_shortcuts_and_run_from_it()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        world.App.ShowCommandBar();
        var bar = world.App.CommandBar;

        bar.Query = "open the archive";

        var action = bar.Results.First(r => r.Result.Kind == CommandBarResultKind.Action);
        Assert.Equal("Open the archive", action.Title);
        Assert.Equal("Actions", action.SectionTitle);
        Assert.True(action.HasShortcut);
        Assert.Equal(world.App.Commands.Shortcuts.For(CommandIds.ArchiveOpen)!.Value.DisplayText, action.ShortcutText);
        await bar.ExecuteCommand.ExecuteAsync(action);
        Assert.NotNull(world.Windows.Showing<ArchiveViewModel>());
    }
}

public class F8ArchiveAcceptanceTests
{
    [Fact]
    public async Task Given_a_Space_set_to_12_hours_and_a_tab_last_viewed_12_hours_ago_when_the_archive_check_runs_then_the_tab_is_closed_and_appears_at_the_top_of_the_archive()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        chrome.SimOpenWindow([("Old news", "https://news.example.com/old"), ("Current", "https://docs.example.com/now")], active: 1);
        await world.Session.CloseTabAsync(world.Session.Tabs.Single(t => t.Url == "https://docs.example.com/now").Ref); // An earlier entry, to be below.
        chrome.SimOpenTab(chrome.State.Windows.Single().Ref, "Current", "https://docs.example.com/now");
        world.App.ShowArchive();
        var archive = world.Windows.Showing<ArchiveViewModel>()!;
        Assert.Single(archive.Entries);

        // Twelve hours pass with the app running; its timer runs the check.
        world.Clock.Advance(TimeSpan.FromHours(12));

        Assert.Equal(["https://docs.example.com/now"], chrome.State.Windows.Single().Tabs.Select(t => t.Url));
        Assert.Equal(["Current"], world.Sidebar.OpenTabs.Select(t => t.Title));
        Assert.Equal(2, archive.Entries.Count);
        var top = archive.Entries[0];
        Assert.Equal(("Old news", "https://news.example.com/old", "Work", "Google Chrome"), (top.Title, top.Url, top.SpaceName, top.BrowserName));
        Assert.Equal("Archived automatically", top.ReasonText);
        Assert.Contains("Work", top.Detail);
        Assert.Equal("2 pages", archive.CountText);
    }

    [Fact]
    public async Task Given_the_same_Space_when_the_check_runs_then_pinned_items_and_the_active_tab_remain_open()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        world.AddPin(work, "Mail", "https://mail.example.com/");
        world.AddFavorite("Calendar", "https://calendar.example.com/");
        await world.Sidebar.ActivateRowCommand.ExecuteAsync(world.Sidebar.Pinned.Single());
        await world.Sidebar.ActivateRowCommand.ExecuteAsync(world.Sidebar.Favorites.Single());
        var window = chrome.State.Windows.Single().Ref;
        chrome.SimOpenTab(window, "Stale", "https://news.example.com/stale");
        chrome.SimOpenTab(window, "In front", "https://docs.example.com/front");

        world.Clock.Advance(TimeSpan.FromHours(13));

        var left = chrome.State.Windows.Single().Tabs.Select(t => t.Url).ToList();
        Assert.Equal(["https://mail.example.com/", "https://calendar.example.com/", "https://docs.example.com/front"], left);
        Assert.True(world.Sidebar.Pinned.Single().IsOpen);
        Assert.True(world.Sidebar.Favorites.Single().IsOpen);
        Assert.Equal(["In front"], world.Sidebar.OpenTabs.Select(t => t.Title));
        Assert.Equal(["https://news.example.com/stale"], world.Archive.All().Select(e => e.Url));
    }

    [Fact]
    public async Task Given_an_archived_page_when_the_user_restores_it_then_it_opens_as_an_open_tab_in_its_original_Space()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Report", "https://docs.example.com/report"), ("Other", "https://docs.example.com/other")], active: 1);
        await world.Session.CloseTabAsync(world.Session.Tabs.Single(t => t.Title == "Report").Ref);
        var home = world.AddSpace("Home", "edge");
        await world.Session.ActivateSpaceAsync(home.Id, bringForward: false);
        world.App.ShowArchive();
        var archive = world.Windows.Showing<ArchiveViewModel>()!;
        var entry = archive.Entries.Single();
        Assert.Equal(("Report", "Work", "Closed by hand"), (entry.Title, entry.SpaceName, entry.ReasonText));

        await archive.RestoreCommand.ExecuteAsync(entry);

        Assert.Contains(chrome.State.Windows.SelectMany(w => w.Tabs), t => t.Url == "https://docs.example.com/report");
        Assert.Empty(edge.State.Windows);
        var restored = world.Session.Tabs.Single(t => t.Url == "https://docs.example.com/report");
        Assert.Equal(work.Id, restored.SpaceId);
        Assert.Null(restored.ItemId);
        Assert.Empty(archive.Entries);
        Assert.False(archive.HasEntries);
        Assert.Contains("empty", archive.CountText);
    }

    // ---- Requirements of F8 beyond the scenarios ----

    [Fact]
    public async Task The_archive_is_searched_as_you_type_and_filtered_by_Space()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Quarterly report", "https://docs.example.com/q"), ("Team lunch", "https://food.example.com/lunch"), ("Keep", "https://keep.example.com/")], active: 2);
        var home = world.AddSpace("Home", "edge");
        await world.Session.ActivateSpaceAsync(home.Id, bringForward: false);
        edge.SimOpenWindow([("Holiday report", "https://travel.example.com/report"), ("Keep", "https://keep.example.org/")], active: 1);
        foreach (var tab in world.Session.Tabs.Where(t => t.Title != "Keep").ToList())
        {
            world.Clock.Advance(TimeSpan.FromMinutes(1));
            await world.Session.CloseTabAsync(tab.Ref);
        }
        var archive = new ArchiveViewModel(world.Services);
        Assert.Equal(3, archive.Entries.Count);
        Assert.Equal(["All Spaces", "Work", "Home"], archive.SpaceChoices.Select(c => c.Label));
        // Newest first.
        Assert.True(archive.Entries[0].Entry.ClosedAt >= archive.Entries[1].Entry.ClosedAt);

        archive.Query = "report";
        Assert.Equal(["Holiday report", "Quarterly report"], archive.Entries.Select(e => e.Title).Order());

        archive.SpaceFilter = archive.SpaceChoices.Single(c => c.Label == "Work");
        Assert.Equal(["Quarterly report"], archive.Entries.Select(e => e.Title));
        Assert.Equal("1 page", archive.CountText);

        archive.Query = "nothing like it";
        Assert.Empty(archive.Entries);
        Assert.Equal("Nothing in the archive matches.", archive.CountText);

        archive.Query = "";
        Assert.Equal(["Quarterly report", "Team lunch"], archive.Entries.Select(e => e.Title).Order());
        archive.CopyAddressCommand.Execute(archive.Entries.Single(e => e.Title == "Team lunch"));
        Assert.Equal("https://food.example.com/lunch", world.Platform.Clipboard.Text);
    }

    [Fact]
    public async Task Clearing_the_archive_asks_first_does_nothing_when_cancelled_and_can_be_undone()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("One", "https://one.example.com/"), ("Two", "https://two.example.com/"), ("Keep", "https://keep.example.com/")], active: 2);
        await world.Sidebar.ClearCommand.ExecuteAsync();
        var archive = new ArchiveViewModel(world.Services);
        Assert.Equal(2, archive.Entries.Count);

        archive.ClearCommand.Execute(null);
        var confirm = world.Windows.Showing<ConfirmViewModel>()!;
        Assert.Contains("all 2 pages", confirm.Question);
        Assert.Equal(2, world.Archive.Count()); // Asking has cleared nothing.
        confirm.CancelCommand.Execute(null);
        Assert.Equal(2, archive.Entries.Count);

        archive.ClearCommand.Execute(null);
        world.Windows.Showing<ConfirmViewModel>()!.ConfirmCommand.Execute(null);
        Assert.Empty(archive.Entries);
        Assert.False(archive.ClearCommand.CanExecute(null));

        await world.App.Notices.UndoCommand.ExecuteAsync();
        Assert.Equal(2, archive.Entries.Count);
    }

    [Fact]
    public async Task How_long_the_archive_is_kept_is_set_in_settings_and_old_entries_go_when_the_time_is_up()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Never);
        chrome.SimOpenWindow([("One", "https://one.example.com/"), ("Keep", "https://keep.example.com/")], active: 1);
        await world.Sidebar.ClearCommand.ExecuteAsync();
        world.App.ShowSettings();
        var settings = world.Windows.Showing<SettingsViewModel>()!;
        var archive = new ArchiveViewModel(world.Services);

        settings.Retention = settings.RetentionChoices.Single(c => c.Label == "For 30 days");
        Assert.Contains("30 days", archive.RetentionText);
        world.Clock.Advance(TimeSpan.FromDays(29));
        Assert.Single(archive.Entries);
        world.Clock.Advance(TimeSpan.FromDays(2));
        Assert.Empty(archive.Entries);

        settings.Retention = settings.RetentionChoices.Single(c => c.Label == "Forever");
        Assert.Null(world.Session.Document.Settings.ArchiveRetentionDays);
        Assert.Contains("until you clear them", archive.RetentionText);
    }
}

public class F9BackupAcceptanceTests
{
    private static async Task<AppWorld> PcWithFourSpacesAsync()
    {
        var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome", "Profile 1", "Company");
        var home = world.AddSpace("Home", "edge");
        world.AddSpace("Research", "chrome");
        world.AddSpace("Side project", "edge");
        var folder = world.AddFolder(work, "Planning");
        world.AddPin(work, "Mail", "https://mail.example.com/");
        world.AddPin(work, "Roadmap", "https://docs.example.com/roadmap", folder.Id);
        world.AddPin(home, "Recipes", "https://food.example.com/");
        world.AddFavorite("Calendar", "https://calendar.example.com/");
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "zoom.us", null, DestinationKind.Space, work.Id));
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.Contains, "", "Slack", DestinationKind.Profile, "chrome:Profile 1"));
        return world;
    }

    private static string Export(AppWorld world, string path, bool includeArchive = false)
    {
        world.Platform.Dialogs.SaveAnswer = path;
        world.App.PromptExportBackup();
        var backup = world.Windows.Showing<BackupViewModel>()!;
        backup.IncludeArchive = includeArchive;
        backup.ExportCommand.Execute(null);
        Assert.Equal(path, backup.ExportedTo);
        backup.CloseCommand.Execute(null);
        return path;
    }

    private static BackupViewModel OpenImport(AppWorld world, string path, bool merge)
    {
        world.Platform.Dialogs.OpenAnswer = path;
        world.App.PromptImportBackup();
        var backup = world.Windows.Showing<BackupViewModel>()!;
        backup.Merge = merge;
        backup.ChooseImportFileCommand.Execute(null);
        return backup;
    }

    [Fact]
    public async Task Given_a_PC_with_4_Spaces_when_the_user_exports_and_then_imports_with_Replace_on_a_second_PC_then_the_second_PC_shows_the_same_4_Spaces_items_and_rules()
    {
        await using var first = await PcWithFourSpacesAsync();
        using var folder = new TempDirectory();
        var file = Export(first, folder.File("transfer.lifeboat.json"));
        Assert.Contains(first.Platform.Dialogs.Asked, a => a.StartsWith("save:Lifeboat-", StringComparison.Ordinal) && a.EndsWith(".lifeboat.json", StringComparison.Ordinal));

        await using var second = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var old = second.AddSpace("Old", "chrome");
        second.AddPin(old, "Leftover", "https://old.example.com/");
        chrome.ResetCalls();
        var before = second.Store.Document;

        var import = OpenImport(second, file, merge: false);

        Assert.True(import.IsPreviewing);
        Assert.Equal("Replace what is on this PC", import.ApplyLabel);
        Assert.Contains(import.PreviewLines, l => l.StartsWith("The file holds 4 Spaces, 1 favorite, 3 pinned items, 1 folder, 2 routing rules", StringComparison.Ordinal));
        Assert.Contains(import.PreviewLines, l => l.StartsWith("Removed from this PC", StringComparison.Ordinal));
        Assert.Contains(import.PreviewLines, l => l.StartsWith("Afterwards this PC has 4 Spaces", StringComparison.Ordinal));
        Assert.Same(before, second.Store.Document); // The preview changed nothing.

        await import.ApplyCommand.ExecuteAsync();

        Assert.True(import.IsDone);
        Assert.Equal(["Work", "Home", "Research", "Side project"], second.Sidebar.Spaces.Select(s => s.Name));
        var (a, b) = (first.Session.Document, second.Session.Document);
        Assert.Equal(a.SpacesInOrder().Select(s => (s.Id, s.Name, s.Color, s.HomeBrowser, s.Profile, s.ProfileName)), b.SpacesInOrder().Select(s => (s.Id, s.Name, s.Color, s.HomeBrowser, s.Profile, s.ProfileName)));
        Assert.Equal(a.Items.Select(i => (i.Id, i.Kind, i.SpaceId, i.ParentId, i.Title, i.Url)).Order(), b.Items.Select(i => (i.Id, i.Kind, i.SpaceId, i.ParentId, i.Title, i.Url)).Order());
        Assert.Equal(a.RulesInOrder().Select(r => (r.Id, r.MatchType, r.MatchValue, r.SourceApp, r.DestinationKind, r.DestinationValue)),
            b.RulesInOrder().Select(r => (r.Id, r.MatchType, r.MatchValue, r.SourceApp, r.DestinationKind, r.DestinationValue)));
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Open); // Importing opens no tabs.

        // And it can be undone.
        await second.App.Notices.UndoCommand.ExecuteAsync();
        Assert.Equal(["Old"], second.Sidebar.Spaces.Select(s => s.Name));
    }

    [Fact]
    public async Task Given_an_import_with_Merge_when_an_item_exists_on_both_sides_then_it_appears_once()
    {
        await using var first = await PcWithFourSpacesAsync();
        using var folder = new TempDirectory();
        var file = Export(first, folder.File("transfer.lifeboat.json"));

        // The second PC already has the same data (an earlier Replace), plus something of its own.
        await using var second = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        await OpenImport(second, file, merge: false).ApplyCommand.ExecuteAsync();
        second.Windows.Showing<BackupViewModel>()!.CloseCommand.Execute(null);
        var mine = second.AddSpace("Mine", "chrome");
        second.AddPin(mine, "Notes", "https://notes.example.com/");
        // Meanwhile the first PC gained one pin.
        first.AddPin(first.Session.Document.Spaces.Single(s => s.Name == "Home"), "Films", "https://films.example.com/");
        Export(first, file);

        var import = OpenImport(second, file, merge: true);
        Assert.Equal("Merge into this PC", import.ApplyLabel);
        Assert.Contains("Added: 1 item.", import.PreviewLines);
        Assert.DoesNotContain(import.PreviewLines, l => l.StartsWith("Removed", StringComparison.Ordinal));
        await import.ApplyCommand.ExecuteAsync();

        var document = second.Session.Document;
        Assert.Equal(["Work", "Home", "Research", "Side project", "Mine"], second.Sidebar.Spaces.Select(s => s.Name));
        Assert.Single(document.Items, i => i.Title == "Mail");
        Assert.Single(document.Items, i => i.Title == "Calendar");
        Assert.Single(document.Items, i => i.Title == "Films");
        Assert.Single(document.Items, i => i.Title == "Notes");
        Assert.Equal(document.Items.Count, document.Items.Select(i => i.Id).Distinct().Count());
        Assert.Equal(2, document.Rules.Count);

        // Merging the same file again changes nothing, and the preview says so.
        second.Windows.Showing<BackupViewModel>()!.CloseCommand.Execute(null);
        var again = OpenImport(second, file, merge: true);
        Assert.Contains(again.PreviewLines, l => l.Contains("Importing changes nothing"));
    }

    [Fact]
    public async Task Given_the_file_is_opened_in_the_Chrome_extension_when_import_completes_then_the_extensions_sidebar_shows_the_same_Spaces_and_pinned_items()
    {
        // The extension is another engineer's code. What this app owes it is a file the shared format accepts,
        // holding every Space and pinned item: that is checked here with the shared reader both sides are built on.
        await using var world = await PcWithFourSpacesAsync();
        using var folder = new TempDirectory();
        var file = Export(world, folder.File("for-the-extension.lifeboat.json"));

        var read = BackupReader.Default.Read(File.ReadAllBytes(file));

        Assert.True(read.IsOk, read.Message);
        var document = world.Session.Document;
        Assert.Equal(document.SpacesInOrder().Select(s => (s.Id, s.Name)), read.Document!.SpacesInOrder().Select(s => (s.Id, s.Name)));
        Assert.Equal(document.Items.Where(i => i.Kind == ItemKind.Pin).Select(i => (i.Id, i.SpaceId, i.ParentId, i.Url)).Order(),
            read.Document.Items.Where(i => i.Kind == ItemKind.Pin).Select(i => (i.Id, i.SpaceId, i.ParentId, i.Url)).Order());
        Assert.Equal("lifeboat-backup", System.Text.Json.Nodes.JsonNode.Parse(File.ReadAllText(file))!["format"]!.GetValue<string>());
        Assert.EndsWith(BackupExporter.Extension, BackupExporter.FileName(world.Clock.GetLocalNow()));
    }

    // ---- Requirements of F9 beyond the scenarios ----

    [Theory]
    [InlineData("newer-version.lifeboat.json", "newer version")]
    [InlineData("newer-version-other-shape.lifeboat.json", "newer version")]
    [InlineData("damaged-truncated.lifeboat.json", "Nothing was changed")]
    [InlineData("damaged-wrong-format.lifeboat.json", "Nothing was changed")]
    [InlineData("damaged-dangling-space.lifeboat.json", "Nothing was changed")]
    public async Task A_file_from_a_newer_Lifeboat_or_a_damaged_one_is_refused_with_the_reason_and_nothing_changes(string name, string expected)
    {
        await using var world = await PcWithFourSpacesAsync();
        var before = File.ReadAllBytes(world.Store.DocumentPath);

        var import = OpenImport(world, Repository.Fixture("backup", name), merge: false);

        Assert.True(import.HasError);
        Assert.Contains(expected, import.Error);
        Assert.EndsWith("Nothing was changed.", import.Error);
        Assert.True(import.IsChoosing);
        Assert.False(import.ApplyCommand.CanExecute(null));
        await import.ApplyCommand.ExecuteAsync();
        Assert.Equal(before, File.ReadAllBytes(world.Store.DocumentPath));
        Assert.Equal(4, world.Sidebar.Spaces.Count);
    }

    [Fact]
    public async Task The_archive_goes_into_the_file_only_when_the_user_asks_for_it()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("One", "https://one.example.com/"), ("Keep", "https://keep.example.com/")], active: 1);
        await world.Sidebar.ClearCommand.ExecuteAsync();
        using var folder = new TempDirectory();

        var without = BackupReader.Default.Read(File.ReadAllBytes(Export(world, folder.File("a.lifeboat.json"))));
        var with = BackupReader.Default.Read(File.ReadAllBytes(Export(world, folder.File("b.lifeboat.json"), includeArchive: true)));

        Assert.Equal(0, without.Counts!.Archive);
        Assert.Equal(1, with.Counts!.Archive);
    }

    [Fact]
    public async Task A_copy_is_written_every_day_while_the_app_runs_and_settings_names_the_newest()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        var backup = new BackupViewModel(world.Services);
        Assert.Empty(backup.DailyBackups);
        Assert.Contains("within a minute", backup.DailyBackupsText);

        world.Clock.Advance(TimeSpan.FromSeconds(10)); // The first run of the timer.
        Assert.Equal(["Lifeboat-2026-11-20.lifeboat.json"], backup.DailyBackups);

        for (var day = 0; day < 9; day++) world.Clock.Advance(TimeSpan.FromDays(1));
        Assert.Equal(7, backup.DailyBackups.Count); // The last seven are kept.
        Assert.Equal("Lifeboat-2026-11-29.lifeboat.json", backup.DailyBackups[0]);
        Assert.Contains("Lifeboat-2026-11-29.lifeboat.json", backup.DailyBackupsText);

        backup.OpenBackupFolderCommand.Execute(null);
        Assert.Equal([world.Session.DailyBackups.Directory], world.Platform.Opener.Opened);
    }

    [Fact]
    public async Task Cancelling_a_file_dialog_changes_nothing()
    {
        await using var world = await PcWithFourSpacesAsync();
        var before = world.Store.Document;
        world.Platform.Dialogs.SaveAnswer = null;
        world.Platform.Dialogs.OpenAnswer = null;
        var backup = new BackupViewModel(world.Services);

        backup.ExportCommand.Execute(null);
        backup.ChooseImportFileCommand.Execute(null);

        Assert.False(backup.HasExported);
        Assert.True(backup.IsChoosing);
        Assert.False(backup.HasError);
        Assert.Same(before, world.Store.Document);
    }
}
