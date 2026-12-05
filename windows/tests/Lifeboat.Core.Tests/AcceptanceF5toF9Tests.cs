using System.Diagnostics;
using System.Text.Json.Nodes;
using Lifeboat.Core.Backup;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;

namespace Lifeboat.Tests;

/// <summary>F5. Mini window for links from other apps.</summary>
public class F5_Mini_window
{
    private static readonly SourceApp Slack = new("slack.exe", "Slack");

    [Fact]
    public async Task Given_Lifeboat_is_the_default_browser_and_no_rule_matches_when_the_user_clicks_a_link_in_Slack_then_a_mini_window_shows_the_page_within_1_second_and_no_Space_gains_a_tab()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);

        var clock = Stopwatch.StartNew();
        var outcome = await world.Session.OpenLinkAsync("https://news.example.com/article", Slack);
        clock.Stop();

        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(1), clock.Elapsed.ToString());
        Assert.Equal(LinkPlace.MiniWindow, outcome.Place);
        Assert.True(outcome.Decision.IsFallback);
        Assert.Null(outcome.SpaceId);
        var open = Assert.IsType<FakeBrowserDriver.Call.Open>(chrome.Calls.Last(c => c is FakeBrowserDriver.Call.Open));
        Assert.IsType<OpenPlacement.MiniWindow>(open.Request.Placement);
        var miniWindow = chrome.State.Windows.Single(w => w.Kind == WindowKind.App);
        Assert.Equal("https://news.example.com/article", miniWindow.Tabs.Single().Url);
        var mini = Assert.Single(world.Session.MiniWindows);
        Assert.Equal("https://news.example.com/article", mini.CurrentUrl);
        // No Space gained a tab, and the mini window is not in the sidebar.
        Assert.Equal(["https://docs.example.com/"], world.Session.TabsOfSpace(work.Id).Select(t => t.Url));
        Assert.Equal(["https://docs.example.com/"], world.Session.BuildSidebar().Open.Select(t => t.Url));
        Assert.Equal([1], world.Session.BuildSidebar().Spaces.Select(s => s.OpenTabCount));
    }

    [Fact]
    public async Task Given_a_mini_window_showing_an_article_when_the_user_chooses_Open_in_Space_and_picks_Work_then_the_page_appears_as_an_open_tab_in_Work_and_the_mini_window_closes()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var home = world.AddSpace("Home", "chrome");
        var work = world.AddSpace("Work", "chrome", profile: "Profile 1", profileName: "Company");
        await world.Session.OpenLinkAsync("https://news.example.com/article", Slack);
        var mini = world.Session.MiniWindows.Single();
        // The reader followed a link inside the mini window: the page it shows now is what moves.
        chrome.SimNavigate(mini.Tab!.Value, "Part two", "https://news.example.com/article/2");

        var tab = await world.Session.SendMiniWindowToSpaceAsync(mini.Id, work.Id);

        Assert.NotNull(tab);
        Assert.Equal(["https://news.example.com/article/2"], world.Session.TabsOfSpace(work.Id).Select(t => t.Url));
        Assert.Empty(world.Session.TabsOfSpace(home.Id));
        Assert.Empty(world.Session.MiniWindows);
        Assert.DoesNotContain(chrome.State.Windows, w => w.Kind == WindowKind.App);
        Assert.Equal("Profile 1", chrome.ProfileOf(new WindowRef(BrowserId.Chrome, tab.Value.WindowId)));
        Assert.Empty(world.Archive.All()); // Moved, not closed: nothing to archive.
    }

    [Fact]
    public async Task Given_a_mini_window_left_untouched_for_6_hours_when_the_period_ends_then_it_closes_and_its_page_is_in_the_archive()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        await world.Session.OpenLinkAsync("https://news.example.com/article", Slack);
        world.Clock.Advance(TimeSpan.FromHours(3));
        await world.Session.OpenLinkAsync("https://blog.example.org/post", Slack);
        Assert.Equal(2, world.Session.MiniWindows.Count);

        world.Clock.Advance(TimeSpan.FromHours(3) - TimeSpan.FromSeconds(1));
        Assert.Equal(0, await world.Session.RunMiniWindowCheckAsync());
        Assert.Equal(2, chrome.State.Windows.Count(w => w.Kind == WindowKind.App));

        world.Clock.Advance(TimeSpan.FromSeconds(1));
        Assert.Equal(1, (await world.Session.RunMaintenanceAsync()).MiniWindowsArchived);

        Assert.Equal(["https://blog.example.org/post"], world.Session.MiniWindows.Select(m => m.CurrentUrl));
        Assert.Equal(["https://blog.example.org/post"], chrome.State.Windows.Where(w => w.Kind == WindowKind.App).SelectMany(w => w.Tabs).Select(t => t.Url));
        var entry = Assert.Single(world.Archive.All());
        Assert.Equal(("https://news.example.com/article", ArchiveReason.MiniWindow, (string?)null, world.Clock.GetUtcNow()),
            (entry.Url, entry.Reason, entry.SpaceId, entry.ClosedAt));
    }

    // ---- Requirements of F5 beyond the scenarios ----

    [Fact]
    public async Task Using_a_mini_window_restarts_its_idle_period_and_closing_one_by_hand_archives_its_page()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        await world.Session.OpenLinkAsync("https://news.example.com/article", Slack);
        var mini = world.Session.MiniWindows.Single();

        world.Clock.Advance(TimeSpan.FromHours(5));
        chrome.SimNavigate(mini.Tab!.Value, "Next", "https://news.example.com/next");
        world.Clock.Advance(TimeSpan.FromHours(5));
        Assert.Equal(0, await world.Session.RunMiniWindowCheckAsync());

        chrome.SimCloseTab(mini.Tab!.Value);
        Assert.Empty(world.Session.MiniWindows);
        Assert.Equal(["https://news.example.com/next"], world.Archive.All().Select(e => e.Url));
    }

    [Fact]
    public async Task The_idle_period_is_a_setting()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        world.Session.UpdateSettings(s => s.MiniWindowIdleHours = 1);
        await world.Session.OpenLinkAsync("https://news.example.com/article", Slack);
        world.Clock.Advance(TimeSpan.FromHours(1));
        Assert.Equal(1, await world.Session.RunMiniWindowCheckAsync());
    }

    [Fact]
    public async Task A_link_starts_the_browser_when_it_is_not_running()
    {
        var chrome = FakeBrowserDriver.Chrome();
        using var world = new World(chrome);
        await world.SetUpAsync();
        chrome.SimQuit();

        var outcome = await world.Session.OpenLinkAsync("https://news.example.com/article", Slack);

        Assert.Equal(LinkPlace.MiniWindow, outcome.Place);
        Assert.True(chrome.State.IsRunning);
        Assert.Single(world.Session.MiniWindows);
    }

    [Fact]
    public async Task With_mini_windows_switched_off_a_link_opens_in_the_active_Space_and_is_never_dropped()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        world.Session.UpdateSettings(s => s.MiniWindowEnabled = false);

        var outcome = await world.Session.OpenLinkAsync("https://news.example.com/article", Slack);

        Assert.Equal((LinkPlace.Space, work.Id), (outcome.Place, outcome.SpaceId));
        Assert.Empty(world.Session.MiniWindows);
        Assert.Equal(["https://news.example.com/article"], world.Session.TabsOfSpace(work.Id).Select(t => t.Url));

        world.Session.UpdateSettings(s => s.MiniWindowEnabled = true);
        world.Session.SetModuleEnabled(Modules.MiniWindow, false);
        Assert.Equal(LinkPlace.Space, (await world.Session.OpenLinkAsync("https://news.example.com/other", Slack)).Place);
        Assert.DoesNotContain(chrome.State.Windows, w => w.Kind == WindowKind.App);
    }

    [Fact]
    public async Task The_mini_window_uses_the_browser_chosen_in_settings_and_says_what_that_browser_can_do()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        Assert.Equal(BrowserId.Chrome, (await world.Session.GetMiniWindowDriverAsync())!.Descriptor.Id);
        world.Session.UpdateSettings(s => s.MiniWindowBrowser = "edge");

        var outcome = await world.Session.OpenLinkAsync("https://news.example.com/article", Slack);

        Assert.Equal(BrowserId.Edge, outcome.Browser);
        Assert.Single(edge.State.Windows, w => w.Kind == WindowKind.App);
        Assert.Empty(chrome.State.Windows);
        var info = await world.Session.GetMiniWindowInfoAsync();
        Assert.True(info.IsChromeless);
        Assert.Null(info.Note);
        Assert.True(info.CanCloseByItself);

        // Without a paired extension Lifeboat cannot see or close the window, and says so.
        edge.SimSetAccess(AccessStatus.NotDetermined);
        var blind = await world.Session.GetMiniWindowInfoAsync();
        Assert.False(blind.CanCloseByItself);
        Assert.Contains("Microsoft Edge", blind.IdleNote);
    }

    [Fact]
    public async Task An_address_that_is_not_a_web_address_is_refused_and_opens_nothing()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        foreach (var bad in new[] { "file:///C:/Windows/system.ini", "javascript:alert(1)", "not an address", "" })
        {
            var error = await Assert.ThrowsAsync<LifeboatException>(() => world.Session.OpenLinkAsync(bad, Slack));
            Assert.Equal(LifeboatError.InvalidAddress, error.Error);
        }
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Open);
    }
}

/// <summary>F6. Link routing.</summary>
public class F6_Link_routing
{
    [Fact]
    public async Task Given_the_rule_host_is_zoom_us_open_in_Work_when_a_Zoom_link_is_clicked_in_Calendar_then_it_opens_as_a_tab_in_Works_window_and_no_mini_window_appears()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Home", "edge");
        var work = world.AddSpace("Work", "chrome");
        var workWindow = (await OpenIn(world, work, "https://docs.example.com/")).WindowId;
        var rule = world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "zoom.us", null, DestinationKind.Space, work.Id));

        var outcome = await world.Session.OpenLinkAsync("https://zoom.us/j/123456789", new SourceApp("outlook.exe", "Calendar"));

        Assert.Equal((rule.Id, LinkPlace.Space, work.Id), (outcome.Decision.RuleId, outcome.Place, outcome.SpaceId));
        Assert.Equal(workWindow, outcome.Tab!.Value.WindowId);
        Assert.Equal(["https://docs.example.com/", "https://zoom.us/j/123456789"], world.Session.TabsOfSpace(work.Id).Select(t => t.Url).Order());
        Assert.Empty(world.Session.MiniWindows);
        Assert.DoesNotContain(chrome.State.Windows, w => w.Kind == WindowKind.App);
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Open o && o.Request.Placement is OpenPlacement.MiniWindow);
    }

    private static async Task<TabRef> OpenIn(World world, Space space, string url)
    {
        var active = world.Session.ActiveSpaceId;
        await world.Session.ActivateSpaceAsync(space.Id);
        var outcome = await world.Session.OpenAddressAsync(url);
        if (active is not null) await world.Session.ActivateSpaceAsync(active);
        return outcome.Tab!.Value;
    }

    [Fact]
    public async Task Given_rule_A_contains_github_com_acme_open_in_Work_above_rule_B_host_is_github_com_open_in_Home_when_a_link_to_github_com_acme_app_arrives_then_it_opens_in_Work()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var home = world.AddSpace("Home", "edge");
        var work = world.AddSpace("Work", "chrome");
        var a = world.Session.Edit(e => RuleEditing.Add(e, MatchType.Contains, "github.com/acme", null, DestinationKind.Space, work.Id));
        var b = world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "github.com", null, DestinationKind.Space, home.Id));

        var toWork = await world.Session.OpenLinkAsync("https://github.com/acme/app");
        var toHome = await world.Session.OpenLinkAsync("https://github.com/someone/else");

        Assert.Equal((a.Id, work.Id), (toWork.Decision.RuleId, toWork.SpaceId));
        Assert.Equal((b.Id, home.Id), (toHome.Decision.RuleId, toHome.SpaceId));
        Assert.Equal(["https://github.com/acme/app"], world.Session.TabsOfSpace(work.Id).Select(t => t.Url));
        Assert.Equal(["https://github.com/someone/else"], world.Session.TabsOfSpace(home.Id).Select(t => t.Url));

        // The order is the user's: with B dragged above A the same link goes Home.
        world.Session.Edit(e => RuleEditing.Move(e, b.Id, 0));
        Assert.Equal(home.Id, (await world.Session.OpenLinkAsync("https://github.com/acme/app2")).SpaceId);
    }

    [Fact]
    public async Task Given_the_rule_links_from_Slack_open_in_Chrome_profile_Company_when_a_link_is_clicked_in_Slack_while_an_Edge_window_is_frontmost_then_it_opens_in_a_Chrome_window_signed_in_to_Company()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var home = world.AddSpace("Home", "edge");
        edge.SimOpenWindow([("Food", "https://food.example.com/")]);
        world.Session.NoteFrontmostBrowser(BrowserId.Edge);
        var rule = world.Session.Edit(e => RuleEditing.Add(e, MatchType.Contains, "", "Slack", DestinationKind.Profile, "chrome:Profile 1"));

        var outcome = await world.Session.OpenLinkAsync("https://intranet.example.com/page", new SourceApp("slack.exe", "Slack"));

        Assert.Equal((rule.Id, LinkPlace.Profile, BrowserId.Chrome), (outcome.Decision.RuleId, outcome.Place, outcome.Browser));
        var open = Assert.IsType<FakeBrowserDriver.Call.Open>(chrome.Calls.Single(c => c is FakeBrowserDriver.Call.Open));
        Assert.Equal("Profile 1", open.Request.Profile);
        var window = chrome.State.Windows.Single();
        Assert.Equal("Profile 1", chrome.ProfileOf(window.Ref));
        Assert.Equal("https://intranet.example.com/page", window.Tabs.Single().Url);
        Assert.Equal(1, edge.State.Windows.Sum(w => w.Tabs.Count));
        Assert.Empty(world.Session.MiniWindows);
        Assert.Equal(["https://food.example.com/"], world.Session.TabsOfSpace(home.Id).Where(t => t.Browser == BrowserId.Edge).Select(t => t.Url));

        // The same link from another app is not caught by the rule.
        Assert.Equal(LinkPlace.MiniWindow, (await world.Session.OpenLinkAsync("https://intranet.example.com/page", new SourceApp("teams.exe", "Microsoft Teams"))).Place);
    }

    [Fact]
    public async Task Given_the_test_field_when_the_user_pastes_an_address_that_no_rule_matches_then_it_shows_the_fallback_destination()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "zoom.us", null, DestinationKind.Space, work.Id));
        chrome.ResetCalls();

        var unmatched = world.Session.TestRoute("https://nothing-matches.example.org/");

        Assert.Null(unmatched.Rule);
        Assert.True(unmatched.Decision.IsFallback);
        Assert.Equal(RouteKind.MiniWindow, unmatched.Decision.Kind);
        Assert.Equal("No rule matches: opens in the mini window", unmatched.Description);

        world.Session.Edit(e => RuleEditing.SetFallback(e, FallbackKind.ActiveSpace));
        var toActive = world.Session.TestRoute("https://nothing-matches.example.org/");
        Assert.Equal(RouteKind.ActiveSpace, toActive.Decision.Kind);
        Assert.Equal("No rule matches: opens in the active Space", toActive.Description);

        var matched = world.Session.TestRoute("https://zoom.us/j/1");
        Assert.NotNull(matched.Rule);
        Assert.Equal("Rule 1: opens in Work", matched.Description);
        Assert.Empty(chrome.Calls); // Testing opens nothing.
    }

    // ---- Requirements of F6 beyond the scenarios ----

    [Fact]
    public async Task A_rule_can_send_a_link_to_a_named_browser_and_a_disabled_rule_is_skipped()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var rule = world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostEndsWith, "example.org", null, DestinationKind.Browser, "edge"));

        var outcome = await world.Session.OpenLinkAsync("https://papers.example.org/a");
        Assert.Equal((LinkPlace.Browser, BrowserId.Edge), (outcome.Place, outcome.Browser));
        Assert.Equal(["https://papers.example.org/a"], edge.State.Windows.SelectMany(w => w.Tabs).Select(t => t.Url));

        world.Session.Edit(e => RuleEditing.SetEnabled(e, rule.Id, false));
        Assert.Equal(LinkPlace.MiniWindow, (await world.Session.OpenLinkAsync("https://papers.example.org/b")).Place);
    }

    [Fact]
    public async Task A_rule_whose_Space_was_deleted_or_whose_browser_is_missing_never_loses_the_link()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var gone = world.AddSpace("Gone", "chrome");
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "a.example.com", null, DestinationKind.Space, gone.Id));
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "b.example.com", null, DestinationKind.Browser, "safari"));
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "c.example.com", null, DestinationKind.Profile, "vivaldi:Default"));
        await world.Session.DeleteSpaceAsync(gone.Id);

        // The rule for the deleted Space is skipped, as the routing fixture requires; the fallback takes the link.
        Assert.Equal(LinkPlace.MiniWindow, (await world.Session.OpenLinkAsync("https://a.example.com/")).Place);
        var b = await world.Session.OpenLinkAsync("https://b.example.com/");
        var c = await world.Session.OpenLinkAsync("https://c.example.com/");

        Assert.Equal((LinkPlace.Space, work.Id), (b.Place, b.SpaceId));
        Assert.Contains("Safari", b.Note);
        Assert.Equal((LinkPlace.Space, work.Id), (c.Place, c.SpaceId));
        Assert.Contains("Vivaldi", c.Note);
        Assert.Equal(["https://b.example.com/", "https://c.example.com/"], world.Session.TabsOfSpace(work.Id).Select(t => t.Url).Order());
    }

    [Fact]
    public async Task With_routing_switched_off_every_link_takes_the_fallback()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "zoom.us", null, DestinationKind.Space, work.Id));
        world.Session.SetModuleEnabled(Modules.Routing, false);

        var outcome = await world.Session.OpenLinkAsync("https://zoom.us/j/1");

        Assert.Equal(LinkPlace.MiniWindow, outcome.Place);
        Assert.True(outcome.Decision.IsFallback);
    }

    [Fact]
    public void Rules_are_edited_reordered_and_deleted_with_a_tombstone()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        var a = world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "a.example.com", null, DestinationKind.MiniWindow, null));
        var b = world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "b.example.com", null, DestinationKind.MiniWindow, null));
        var c = world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "c.example.com", null, DestinationKind.MiniWindow, null, index: 0));
        Assert.Equal([c.Id, a.Id, b.Id], world.Session.Document.RulesInOrder().Select(r => r.Id));

        world.Session.Edit(e => RuleEditing.Update(e, a.Id, MatchType.Regex, @"^https://a\d+\.example\.com/", "Slack", DestinationKind.Browser, "edge"));
        var updated = world.Session.Document.Rule(a.Id)!;
        Assert.Equal((MatchType.Regex, "Slack", DestinationKind.Browser, "edge"), (updated.MatchType, updated.SourceApp, updated.DestinationKind, updated.DestinationValue));

        world.Session.Edit(e => RuleEditing.Delete(e, b.Id));
        Assert.Equal([c.Id, a.Id], world.Session.Document.RulesInOrder().Select(r => r.Id));
        Assert.Contains(world.Session.Document.Tombstones!, t => t.Id == b.Id);
    }
}

/// <summary>F7. Command bar and quick keys.</summary>
public class F7_Command_bar_and_quick_keys
{
    [Fact]
    public async Task Given_a_tab_titled_Q3_budget_open_in_another_Space_when_the_user_opens_the_command_bar_types_q3_bud_and_presses_Return_then_that_Space_becomes_active_and_the_tab_is_focused()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var finance = world.AddSpace("Finance", "edge");
        chrome.SimOpenWindow([("Tracker", "https://tracker.example.com/"), ("Budget ideas", "https://notes.example.com/ideas")]);
        var financeWindow = edge.SimOpenWindow([("Bank", "https://bank.example.com/"), ("Q3 budget", "https://sheets.example.com/q3"), ("Invoices", "https://invoices.example.com/")]);
        var target = financeWindow.Tabs[1].Ref;
        await world.Session.ActivateSpaceAsync(work.Id);
        Assert.Equal(work.Id, world.Session.ActiveSpaceId);

        Assert.True(await world.Commands.RunAsync(CommandIds.CommandBarOpen));
        Assert.Contains("ShowCommandBar", world.Shell.Calls);
        var results = world.CommandBar.Query("q3 bud");
        var first = results[0];
        Assert.Equal((CommandBarResultKind.Tab, CommandBarSection.OpenTabs, "Q3 budget", target), (first.Kind, first.Section, first.Title, first.Tab!.Value));
        Assert.Equal("Finance", first.SpaceName);
        Assert.True(await world.CommandBar.ExecuteAsync(first));

        Assert.Equal(finance.Id, world.Session.ActiveSpaceId);
        Assert.True(edge.State.Windows.Single().Tabs.Single(t => t.Ref == target).IsActive);
        Assert.True(edge.State.Windows.Single().IsFrontmost);
        Assert.Equal(target, world.Session.CurrentTab!.Ref);
    }

    [Fact]
    public async Task Given_the_Ctrl_T_option_is_on_and_Chrome_is_frontmost_when_the_user_presses_Ctrl_T_then_the_command_bar_opens_and_Chrome_opens_no_new_tab()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        var dispatcher = new ShortcutDispatcher(world.Session, world.Commands);
        var ctrlT = Shortcut.Parse("Ctrl+T")!.Value;

        // Off by default: the key belongs to the browser.
        Assert.False(dispatcher.WantsNewTabTakeover);
        Assert.Equal(KeyDisposition.PassThrough, dispatcher.OnKeyDown(ctrlT, "chrome.exe"));
        Assert.DoesNotContain("ShowCommandBar", world.Shell.Calls);

        world.Session.UpdateSettings(s => s.CommandBarReplacesNewTab = true);
        chrome.ResetCalls();

        Assert.True(dispatcher.WantsNewTabTakeover);
        Assert.Equal(KeyDisposition.Swallow, dispatcher.OnKeyDown(ctrlT, "chrome.exe"));

        Assert.Equal(["ShowCommandBar"], world.Shell.Calls);
        Assert.Empty(chrome.Calls);
        Assert.Equal(1, chrome.State.Windows.Sum(w => w.Tabs.Count));

        // Only in a connected browser, only that key, and only while the command bar is switched on.
        Assert.Equal(KeyDisposition.Swallow, dispatcher.OnKeyDown(ctrlT, @"C:\Program Files\Google\Chrome\Application\CHROME.EXE"));
        Assert.Equal(KeyDisposition.PassThrough, dispatcher.OnKeyDown(ctrlT, "notepad.exe"));
        Assert.Equal(KeyDisposition.PassThrough, dispatcher.OnKeyDown(ctrlT, null));
        Assert.Equal(KeyDisposition.PassThrough, dispatcher.OnKeyDown(Shortcut.Parse("Ctrl+Shift+T")!.Value, "chrome.exe"));
        Assert.Equal(KeyDisposition.PassThrough, dispatcher.OnKeyDown(Shortcut.Parse("Ctrl+W")!.Value, "chrome.exe"));
        world.Session.SetModuleEnabled(Modules.CommandBar, false);
        Assert.Equal(KeyDisposition.PassThrough, dispatcher.OnKeyDown(ctrlT, "chrome.exe"));
    }

    [Fact]
    public async Task Given_Edge_is_frontmost_on_any_page_when_the_user_presses_the_copy_address_key_then_the_clipboard_holds_that_pages_address()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        world.AddSpace("Home", "edge");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        edge.SimOpenWindow([("Other", "https://other.example.com/"), ("Article [draft]", "https://news.example.com/story?id=7#part-2")], active: 1);
        chrome.SimActivateTab(chrome.State.Windows.Single().Tabs[0].Ref); // Chrome was used last...
        world.Session.NoteFrontmostBrowser(BrowserId.Edge); // ...but Edge is the app in front.
        var dispatcher = new ShortcutDispatcher(world.Session, world.Commands);

        Assert.True(await dispatcher.HandleAsync(world.Commands.Shortcuts.For(CommandIds.TabCopyUrl)!.Value));

        Assert.Equal("https://news.example.com/story?id=7#part-2", world.Shell.Clipboard);

        Assert.True(await dispatcher.HandleAsync(world.Commands.Shortcuts.For(CommandIds.TabCopyMarkdownLink)!.Value));
        Assert.Equal(@"[Article \[draft\]](https://news.example.com/story?id=7#part-2)", world.Shell.Clipboard);
    }
}

/// <summary>F8. Auto-archive.</summary>
public class F8_Auto_archive
{
    [Fact]
    public async Task Given_a_Space_set_to_12_hours_and_a_tab_last_viewed_12_hours_ago_when_the_archive_check_runs_then_the_tab_is_closed_and_appears_at_the_top_of_the_archive()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        world.Archive.Add(new ArchiveEntry { Id = LifeboatJson.NewId(), Title = "Earlier", Url = "https://earlier.example.com/", ClosedAt = world.Clock.GetUtcNow(), Reason = ArchiveReason.Manual });
        var window = chrome.SimOpenWindow([("Old article", "https://news.example.com/old"), ("Reading now", "https://docs.example.com/")], active: 1);
        var old = window.Tabs[0].Ref;

        world.Clock.Advance(TimeSpan.FromHours(12) - TimeSpan.FromSeconds(1));
        Assert.Equal(0, await world.Session.RunArchiveCheckAsync());
        world.Clock.Advance(TimeSpan.FromSeconds(1));
        Assert.Equal(1, await world.Session.RunArchiveCheckAsync());

        Assert.Null(world.Session.Tab(old));
        Assert.DoesNotContain(chrome.State.Windows.SelectMany(w => w.Tabs), t => t.Ref == old);
        var top = world.Archive.Search(limit: 1).Single();
        Assert.Equal(("Old article", "https://news.example.com/old", work.Id, "Work", "chrome", ArchiveReason.Auto, world.Clock.GetUtcNow()),
            (top.Title, top.Url, top.SpaceId, top.SpaceName, top.Browser, top.Reason, top.ClosedAt));
        Assert.Equal(2, world.Archive.Count()); // Listed once: the close Lifeboat made is not also a manual close.
    }

    [Fact]
    public async Task Given_the_same_Space_when_the_check_runs_then_pinned_items_and_the_active_tab_remain_open()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        var pin = world.AddPin(work, "Mail", "https://mail.example.com/");
        var favorite = world.AddFavorite("Calendar", "https://calendar.example.com/");
        var window = chrome.SimOpenWindow([("Old article", "https://news.example.com/old"), ("Showing", "https://docs.example.com/")], active: 1);
        await world.Session.OpenItemAsync(pin.Id);
        await world.Session.OpenItemAsync(favorite.Id);
        chrome.SimActivateTab(window.Tabs[1].Ref);

        world.Clock.Advance(TimeSpan.FromHours(13));
        var archived = await world.Session.RunArchiveCheckAsync();

        Assert.Equal(1, archived);
        Assert.Equal(["https://news.example.com/old"], world.Archive.All().Select(e => e.Url));
        Assert.NotNull(world.Session.TabOfItem(pin.Id));
        Assert.NotNull(world.Session.TabOfItem(favorite.Id));
        Assert.NotNull(world.Session.Tab(window.Tabs[1].Ref));
        Assert.Equal(3, chrome.State.Windows.Sum(w => w.Tabs.Count));
        // And again later: still the same three.
        world.Clock.Advance(TimeSpan.FromDays(40));
        Assert.Equal(0, await world.Session.RunArchiveCheckAsync());
        Assert.Equal(3, chrome.State.Windows.Sum(w => w.Tabs.Count));
    }

    [Fact]
    public async Task Given_an_archived_page_when_the_user_restores_it_then_it_opens_as_an_open_tab_in_its_original_Space()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        var home = world.AddSpace("Home", "edge");
        var window = chrome.SimOpenWindow([("Old article", "https://news.example.com/old"), ("Showing", "https://docs.example.com/")], active: 1);
        world.Clock.Advance(TimeSpan.FromHours(12));
        await world.Session.RunArchiveCheckAsync();
        var entry = world.Archive.All().Single();
        await world.Session.ActivateSpaceAsync(home.Id); // The user is somewhere else when they restore it.

        var outcome = await world.Session.RestoreFromArchiveAsync(entry.Id);

        Assert.Equal((LinkPlace.Space, work.Id, BrowserId.Chrome), (outcome.Place, outcome.SpaceId, outcome.Browser));
        Assert.Contains(world.Session.TabsOfSpace(work.Id), t => t.Url == "https://news.example.com/old" && t.ItemId is null);
        Assert.Equal(window.Ref.Id, outcome.Tab!.Value.WindowId);
        Assert.Empty(world.Session.TabsOfSpace(home.Id));
        Assert.Empty(edge.State.Windows);
        Assert.Empty(world.Archive.All()); // It is open again, so it is no longer in the archive.
    }

    // ---- Requirements of F8 beyond the scenarios ----

    [Theory]
    [InlineData(ArchivePeriod.Hours12, 12)]
    [InlineData(ArchivePeriod.Hours24, 24)]
    [InlineData(ArchivePeriod.Days7, 7 * 24)]
    [InlineData(ArchivePeriod.Days30, 30 * 24)]
    public async Task Each_Space_has_its_own_period(ArchivePeriod period, int hours)
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome", period: period);
        chrome.SimOpenWindow([("Old", "https://news.example.com/old"), ("Showing", "https://docs.example.com/")], active: 1);

        world.Clock.Advance(TimeSpan.FromHours(hours) - TimeSpan.FromMinutes(1));
        Assert.Equal(0, await world.Session.RunArchiveCheckAsync());
        world.Clock.Advance(TimeSpan.FromMinutes(1));
        Assert.Equal(1, await world.Session.RunArchiveCheckAsync());
    }

    [Fact]
    public async Task A_Space_set_to_never_archives_nothing_and_a_new_Space_archives_after_12_hours()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var keep = world.AddSpace("Keep", "edge", period: ArchivePeriod.Never);
        Assert.Equal(ArchivePeriod.Hours12, work.ArchivePeriod);
        chrome.SimOpenWindow([("Old", "https://news.example.com/old"), ("Showing", "https://docs.example.com/")], active: 1);
        edge.SimOpenWindow([("Old", "https://food.example.com/old"), ("Showing", "https://food.example.com/")], active: 1);

        world.Clock.Advance(TimeSpan.FromDays(365));
        Assert.Equal(1, await world.Session.RunArchiveCheckAsync());

        Assert.Equal(2, world.Session.TabsOfSpace(keep.Id).Count);
        Assert.Single(world.Session.TabsOfSpace(work.Id));
    }

    [Fact]
    public async Task Viewing_a_tab_restarts_its_period()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        var window = chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/")], active: 1);

        world.Clock.Advance(TimeSpan.FromHours(8));
        chrome.SimActivateTab(window.Tabs[0].Ref);
        chrome.SimActivateTab(window.Tabs[1].Ref); // A was viewed until now.
        world.Clock.Advance(TimeSpan.FromHours(8));
        Assert.Equal(0, await world.Session.RunArchiveCheckAsync());
        world.Clock.Advance(TimeSpan.FromHours(4));
        Assert.Equal(1, await world.Session.RunArchiveCheckAsync());
        Assert.Equal(["https://a.example.com/"], world.Archive.All().Select(e => e.Url));
    }

    [Fact]
    public async Task The_period_counts_time_while_Lifeboat_was_not_running()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        chrome.SimOpenWindow([("Old", "https://news.example.com/old"), ("Showing", "https://docs.example.com/")], active: 1);
        world.Session.Dispose();

        world.Clock.Advance(TimeSpan.FromHours(13));
        await world.RestartAsync();

        Assert.Equal(1, (await world.Session.RunMaintenanceAsync()).TabsArchived);
        Assert.Equal(["https://news.example.com/old"], world.Archive.All().Select(e => e.Url));
    }

    [Fact]
    public async Task The_archive_is_searched_and_filtered_by_Space_and_kept_for_the_retention_period()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        var workWindow = chrome.SimOpenWindow([("Budget plan", "https://sheets.example.com/budget"), ("Showing", "https://docs.example.com/")], active: 1);
        var homeWindow = edge.SimOpenWindow([("Holiday budget", "https://travel.example.com/budget"), ("Showing", "https://food.example.com/")], active: 1);
        await world.Session.CloseTabAsync(workWindow.Tabs[0].Ref);
        world.Clock.Advance(TimeSpan.FromDays(10));
        await world.Session.CloseTabAsync(homeWindow.Tabs[0].Ref);

        Assert.Equal(["Holiday budget", "Budget plan"], world.Archive.Search("budget").Select(e => e.Title));
        Assert.Equal(["Budget plan"], world.Archive.Search("budget", work.Id).Select(e => e.Title));
        Assert.Equal(["Holiday budget"], world.Archive.Search(null, home.Id).Select(e => e.Title));

        world.Clock.Advance(TimeSpan.FromDays(20));
        Assert.Equal(0, (await world.Session.RunMaintenanceAsync()).ArchiveEntriesExpired); // Exactly 30 days old: still kept.
        world.Clock.Advance(TimeSpan.FromMinutes(1));
        Assert.Equal(1, (await world.Session.RunMaintenanceAsync()).ArchiveEntriesExpired);
        Assert.Equal(["Holiday budget"], world.Archive.All().Select(e => e.Title));

        world.Session.UpdateSettings(s => s.ArchiveRetentionDays = null); // Forever.
        world.Clock.Advance(TimeSpan.FromDays(3650));
        Assert.Equal(0, (await world.Session.RunMaintenanceAsync()).ArchiveEntriesExpired);
        Assert.Single(world.Archive.All());
    }

    [Fact]
    public async Task Clearing_the_archive_is_undone_in_one_step()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var window = chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/"), ("C", "https://c.example.com/")], active: 2);
        await world.Session.CloseTabAsync(window.Tabs[0].Ref);
        await world.Session.CloseTabAsync(window.Tabs[1].Ref);

        var undo = world.Session.ClearArchive();
        Assert.NotNull(undo);
        Assert.Empty(world.Archive.All());
        Assert.Null(world.Session.ClearArchive()); // Nothing to clear, nothing to undo.

        Assert.True(await world.Session.Undo.UndoAsync(undo.Id));
        Assert.Equal(["https://a.example.com/", "https://b.example.com/"], world.Archive.All().Select(e => e.Url).Order());
    }

    [Fact]
    public async Task With_auto_archive_switched_off_nothing_is_closed()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        chrome.SimOpenWindow([("Old", "https://news.example.com/old"), ("Showing", "https://docs.example.com/")], active: 1);
        world.Session.SetModuleEnabled(Modules.AutoArchive, false);
        world.Clock.Advance(TimeSpan.FromDays(2));
        Assert.Equal(0, await world.Session.RunArchiveCheckAsync());
        Assert.Equal(2, chrome.State.Windows.Sum(w => w.Tabs.Count));
    }

    [Fact]
    public async Task A_tab_whose_close_fails_stays_open_and_is_not_left_in_the_archive()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        chrome.SimOpenWindow([("Old", "https://news.example.com/old"), ("Showing", "https://docs.example.com/")], active: 1);
        world.Clock.Advance(TimeSpan.FromHours(13));
        chrome.SimFail(FakeBrowserDriver.Operation.CloseTab, new DriverException(DriverErrorKind.TimedOut));

        Assert.Equal(0, await world.Session.RunArchiveCheckAsync());

        Assert.Empty(world.Archive.All());
        Assert.Equal(2, world.Session.Tabs.Count);
        chrome.SimFail(FakeBrowserDriver.Operation.CloseTab, null);
        Assert.Equal(1, await world.Session.RunArchiveCheckAsync());
    }
}

/// <summary>F9. Backup and transfer file.</summary>
public class F9_Backup_and_transfer_file
{
    private static async Task<World> DeviceWithFourSpacesAsync()
    {
        var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome", "Profile 1", "Company", ArchivePeriod.Hours24);
        var home = world.AddSpace("Home", "edge");
        var study = world.AddSpace("Study", "chrome", period: ArchivePeriod.Never);
        world.AddSpace("Travel", "edge");
        world.AddFavorite("Calendar", "https://calendar.example.com/");
        var folder = world.AddFolder(work, "Projects");
        world.AddPin(work, "Spec", "https://docs.example.com/spec", folder.Id);
        world.AddPin(work, "Tracker", "https://tracker.example.com/board");
        world.AddPin(home, "Recipes", "https://food.example.com/");
        var papers = world.AddPin(study, "papers.example.org", "https://papers.example.org/");
        world.Session.Edit(e => ItemEditing.Rename(e, papers.Id, "Papers"));
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "zoom.us", null, DestinationKind.Space, work.Id));
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.Contains, "", "Slack", DestinationKind.Profile, "chrome:Profile 1"));
        world.Session.Edit(e => RuleEditing.SetFallback(e, FallbackKind.ActiveSpace));
        world.Session.UpdateSettings(s => s.ArchiveRetentionDays = 90);
        chrome.SimOpenWindow([("Open tab", "https://open.example.com/")]);
        return world;
    }

    private static JsonNode Shape(LifeboatDocument d) => new JsonObject
    {
        ["spaces"] = new JsonArray(d.SpacesInOrder().Select(s => (JsonNode)new JsonObject
        {
            ["id"] = s.Id, ["name"] = s.Name, ["color"] = s.Color, ["icon"] = s.Icon, ["homeBrowser"] = s.HomeBrowser, ["profile"] = s.Profile,
            ["profileName"] = s.ProfileName, ["archivePeriod"] = s.ArchivePeriod.ToString(),
        }).ToArray()),
        ["items"] = new JsonArray(BackupMerger.InTreeOrder(d).Select(i => (JsonNode)new JsonObject
        {
            ["id"] = i.Id, ["space"] = i.SpaceId, ["parent"] = i.ParentId, ["kind"] = i.Kind.ToString(), ["title"] = i.Title, ["customTitle"] = i.CustomTitle, ["url"] = i.Url,
        }).ToArray()),
        ["rules"] = new JsonArray(d.RulesInOrder().Select(r => (JsonNode)new JsonObject
        {
            ["id"] = r.Id, ["matchType"] = r.MatchType.ToString(), ["matchValue"] = r.MatchValue, ["sourceApp"] = r.SourceApp,
            ["destinationKind"] = r.DestinationKind.ToString(), ["destinationValue"] = r.DestinationValue, ["enabled"] = r.Enabled,
        }).ToArray()),
        ["fallback"] = d.RoutingFallback.Kind.ToString(),
    };

    [Fact]
    public async Task Given_a_PC_with_4_Spaces_when_the_user_exports_and_then_imports_with_Replace_on_a_second_PC_then_the_second_PC_shows_the_same_4_Spaces_items_and_rules()
    {
        using var first = await DeviceWithFourSpacesAsync();
        using var file = new TempDirectory();
        var path = file.File("transfer.lifeboat.json");
        first.Session.ExportBackup(path);

        using var second = World.WithChromeAndEdge(out var chrome, out _);
        await second.SetUpAsync();
        var old = second.AddSpace("Old", "chrome");
        second.AddPin(old, "Old pin", "https://old.example.com/");
        chrome.SimOpenWindow([("Old tab", "https://old.example.com/tab")]);
        var connectedBefore = second.Session.ConnectedBrowsers;

        var preview = second.Session.PreviewImport(File.ReadAllBytes(path), merge: false);
        Assert.True(preview.IsOk);
        Assert.Equal(4, preview.Read.Counts!.Spaces);
        Assert.Equal((4, 2), (preview.Plan!.Summary.SpacesAdded, preview.Plan.Summary.Removed)); // The old Space and its pin go.
        Assert.NotNull(second.Session.Document.Space(old.Id)); // The preview changes nothing.
        var undo = await second.Session.ApplyImportAsync(preview.Plan);

        JsonAssert.Same(Shape(first.Session.Document), Shape(second.Session.Document));
        Assert.Equal(["Work", "Home", "Study", "Travel"], second.Session.BuildSidebar().Spaces.Select(s => s.Name));
        Assert.Equal(["Projects", "Tracker"], second.Session.BuildSidebar(second.Session.Document.Spaces.Single(s => s.Name == "Work").Id).Pinned.Select(p => p.Title));
        Assert.Equal(["Calendar"], second.Session.BuildSidebar().Favorites.Select(f => f.Title));
        Assert.Equal(2, second.Session.Document.Rules.Count);
        Assert.Equal(90, second.Session.Document.Settings.ArchiveRetentionDays);
        // What belongs to the device stays the device's, and the tab of the Space that went is in the archive.
        Assert.Equal(connectedBefore, second.Session.ConnectedBrowsers);
        Assert.Equal(["https://old.example.com/tab"], second.Archive.All().Select(e => e.Url));

        // One Undo brings the second PC back to what it had.
        Assert.True(await second.Session.Undo.UndoAsync(undo.Id));
        Assert.Equal(["Old"], second.Session.Document.Spaces.Select(s => s.Name));
        Assert.Equal(["Old pin"], second.Session.Document.Items.Select(i => i.Title));
        // The tab the import closed is open again in the Space it came back to, and no longer in the archive.
        Assert.Equal(["https://old.example.com/tab"], second.Session.TabsOfSpace(old.Id).Select(t => t.Url));
        Assert.DoesNotContain(second.Archive.All(), e => e.Reason == ArchiveReason.SpaceDeleted);
    }

    [Fact]
    public async Task Given_an_import_with_Merge_when_an_item_exists_on_both_sides_then_it_appears_once()
    {
        using var first = await DeviceWithFourSpacesAsync();
        var file = first.Session.ExportBackupBytes();

        // The second PC already has Work with the same Tracker pin (made there by hand, so under other ids) and one pin of its own.
        using var second = World.WithChromeAndEdge(out _, out _);
        await second.SetUpAsync();
        var work = second.AddSpace("Work", "chrome");
        var tracker = second.AddPin(work, "Tracker", "https://www.tracker.example.com/board/#top");
        var own = second.AddPin(work, "Only here", "https://only-here.example.com/");
        second.AddFavorite("Calendar", "https://calendar.example.com");

        var preview = second.Session.PreviewImport(file, merge: true);
        Assert.True(preview.IsOk);
        await second.Session.ApplyImportAsync(preview.Plan!);

        var document = second.Session.Document;
        Assert.Equal(["Work", "Home", "Study", "Travel"], document.SpacesInOrder().Select(s => s.Name));
        Assert.Equal(1, document.Items.Count(i => i.Kind == ItemKind.Pin && Address.Same(i.Url, "https://tracker.example.com/board")));
        Assert.Equal(1, document.Items.Count(i => i.Kind == ItemKind.Favorite));
        Assert.NotNull(document.Item(tracker.Id)); // The device's own record is the one that stays.
        Assert.NotNull(document.Item(own.Id));
        Assert.Equal(work.Id, document.Spaces.Single(s => s.Name == "Work").Id);
        Assert.Equal(7, document.Items.Count); // Calendar, Projects, Spec, Tracker, Only here, Recipes, Papers.

        // Merging the same file again changes nothing.
        var again = second.Session.PreviewImport(file, merge: true);
        Assert.True(again.Plan!.Summary.ChangesNothing);
    }

    [Fact]
    public async Task Given_the_file_is_opened_in_the_Chrome_extension_when_import_completes_then_the_extensions_sidebar_shows_the_same_Spaces_and_pinned_items()
    {
        // The extension reads exactly the shared schema. What this app writes is valid against that
        // schema, holds every Space and pinned item, and survives being read and written by another
        // product: here a file stamped by the extension comes back in with nothing changed.
        using var first = await DeviceWithFourSpacesAsync();
        var bytes = first.Session.ExportBackupBytes(includeArchive: true);
        using var parsed = System.Text.Json.JsonDocument.Parse(bytes);
        Assert.Null(JsonSchemaLite.Backup.Validate(parsed.RootElement));
        var read = BackupReader.Default.Read(bytes);
        Assert.True(read.IsOk, read.Detail);
        Assert.Equal((4, 1, 4, 1, 2), (read.Counts!.Spaces, read.Counts.Favorites, read.Counts.Pins, read.Counts.Folders, read.Counts.Rules));

        var asExtension = JsonNode.Parse(bytes)!.AsObject();
        asExtension["app"] = new JsonObject { ["product"] = "extension", ["version"] = "1.0.0" };
        asExtension["somethingNewer"] = new JsonObject { ["kept"] = true };
        using var second = World.WithChromeAndEdge(out _, out _);
        await second.SetUpAsync();
        var preview = second.Session.PreviewImport(System.Text.Encoding.UTF8.GetBytes(asExtension.ToJsonString()), merge: false);
        Assert.True(preview.IsOk, preview.Message);
        await second.Session.ApplyImportAsync(preview.Plan!);

        JsonAssert.Same(Shape(first.Session.Document), Shape(second.Session.Document));
        Assert.Equal(first.Session.BuildSidebar().Spaces.Select(s => s.Name), second.Session.BuildSidebar().Spaces.Select(s => s.Name));
    }

    // ---- Requirements of F9 beyond the scenarios ----

    [Fact]
    public async Task Import_previews_what_will_change_before_anything_changes()
    {
        using var first = await DeviceWithFourSpacesAsync();
        var file = first.Session.ExportBackupBytes();
        using var second = World.WithChromeAndEdge(out _, out _);
        await second.SetUpAsync();
        second.AddSpace("Work", "chrome");
        var before = LifeboatJson.Serialize(second.Session.Document);

        var merge = second.Session.PreviewImport(file, merge: true);
        var replace = second.Session.PreviewImport(file, merge: false);

        Assert.Equal((3, 0, 6, 2), (merge.Plan!.Summary.SpacesAdded, merge.Plan.Summary.Removed, merge.Plan.Summary.ItemsAdded, merge.Plan.Summary.RulesAdded));
        Assert.Equal((4, 1), (replace.Plan!.Summary.SpacesAdded, replace.Plan.Summary.Removed));
        Assert.Equal(before, LifeboatJson.Serialize(second.Session.Document));
    }

    [Fact]
    public async Task An_imported_Boost_with_JavaScript_arrives_with_its_script_off_and_the_preview_says_so()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var file = Fixtures.Bytes("backup", "valid-v1.lifeboat.json");

        var preview = world.Session.PreviewImport(file, merge: false);

        Assert.Equal(["video.example.net"], preview.Read.JavascriptTurnedOff);
        Assert.Equal(preview.Read.JavascriptTurnedOff, preview.Plan!.Summary.JavascriptTurnedOff);
        await world.Session.ApplyImportAsync(preview.Plan);
        Assert.All(world.Session.Document.Boosts!, b => Assert.NotEqual(true, b.JavascriptEnabled));
        Assert.Contains(world.Session.Document.Boosts!, b => !string.IsNullOrEmpty(b.Javascript)); // The text is kept; only running it is off.
    }

    [Fact]
    public async Task Backup_commands_ask_the_shell_for_a_file_and_are_gone_when_the_feature_is_off()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        Assert.True(await world.Commands.RunAsync(CommandIds.BackupExport));
        Assert.True(await world.Commands.RunAsync(CommandIds.BackupImport));
        Assert.Equal(["PromptExportBackup", "PromptImportBackup"], world.Shell.Calls);
        world.Session.SetModuleEnabled(Modules.Backup, false);
        Assert.False(await world.Commands.RunAsync(CommandIds.BackupExport));
        Assert.DoesNotContain(world.Commands.Actions(), a => a.Id is CommandIds.BackupExport or CommandIds.BackupImport);
    }
}
