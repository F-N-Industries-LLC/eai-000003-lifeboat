using System.Diagnostics;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;

namespace Lifeboat.Tests;

// The acceptance scenarios of the build document, one test each, named after the scenario. On Windows
// Microsoft Edge stands where the Mac scenarios name Safari, a declined pairing where they name refused
// access, and Ctrl where they name Cmd. Every test runs against FakeBrowserDriver.

/// <summary>F1. Setup and browser connection.</summary>
public class F1_Setup_and_browser_connection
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
        using var world = new World(chrome, edge);

        var clock = Stopwatch.StartNew();
        var connections = await world.Session.CompleteSetupAsync([BrowserId.Chrome, BrowserId.Edge]);
        var listed = world.Session.BuildSidebar().Unassigned;
        clock.Stop();

        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(2), clock.Elapsed.ToString());
        Assert.All(connections, c => Assert.Equal(ConnectionStatus.Connected, c.Status));
        Assert.Equal(9, listed.Count);
        Assert.Equal(5, listed.Count(t => t.Browser == BrowserId.Chrome));
        Assert.Equal(4, listed.Count(t => t.Browser == BrowserId.Edge));
        Assert.Contains(listed, t => t.Url == "https://news.example.com/4");
        Assert.True(world.Session.IsSetupCompleted);

        // With a first Space they are all in it: no tab is ever hidden.
        var space = world.AddSpace("Everything", "chrome");
        var tree = world.Session.BuildSidebar(space.Id);
        Assert.Equal(9, tree.Open.Count);
        Assert.Empty(tree.Unassigned);
    }

    [Fact]
    public async Task Given_the_user_refused_access_to_Chrome_when_they_open_the_sidebar_then_one_message_explains_the_problem_and_a_button_offers_the_one_fix()
    {
        var chrome = FakeBrowserDriver.Chrome(access: AccessStatus.NotDetermined);
        chrome.SimSetAccess(AccessStatus.NotDetermined, answerWhenAsked: AccessStatus.Denied);
        chrome.SimOpenWindow(Pages("docs", 2));
        using var world = new World(chrome);
        await world.SetUpAsync(BrowserId.Chrome);
        world.AddSpace("Work", "chrome");

        var tree = world.Session.BuildSidebar();

        Assert.NotNull(tree.Problem);
        Assert.Contains("Google Chrome", tree.Problem);
        Assert.Contains("declined", tree.Problem);
        Assert.NotNull(tree.Fix);
        Assert.Equal(FixKind.PairAgain, tree.Fix.Kind);
        Assert.Equal(BrowserId.Chrome, tree.Fix.Browser);
        Assert.Empty(tree.Open);
        var connection = Assert.Single(world.Session.Connections);
        Assert.Equal(ConnectionStatus.AccessRefused, connection.Status);
        Assert.Equal(tree.Problem, connection.Message);

        // The fix asks again; once the user agrees the tabs are there and the message is gone.
        chrome.SimSetAccess(AccessStatus.NotDetermined, answerWhenAsked: AccessStatus.Granted);
        Assert.True(await world.Session.RunFixAsync(tree.Fix));
        var after = world.Session.BuildSidebar();
        Assert.Null(after.Problem);
        Assert.Equal(2, after.Open.Count);
    }

    [Fact]
    public async Task Given_Lifeboat_is_running_when_Edge_quits_and_reopens_then_the_tab_list_is_correct_again_within_5_seconds_with_no_prompt()
    {
        var edge = FakeBrowserDriver.Edge();
        using var world = new World(edge);
        await world.SetUpAsync();
        var space = world.AddSpace("Home", "edge");
        edge.SimOpenWindow(Pages("news", 3));
        Assert.Equal(3, world.Session.BuildSidebar().Open.Count);
        edge.ResetCalls();

        var clock = Stopwatch.StartNew();
        edge.SimQuit();
        Assert.Empty(world.Session.Tabs);
        Assert.Equal(ConnectionStatus.NotRunning, (await world.Session.RefreshConnectionsAsync()).Single().Status);
        Assert.Null(world.Session.BuildSidebar().Problem); // A browser that is closed is not a problem to fix.
        edge.SimLaunch();
        edge.SimOpenWindow([("news 1", "https://news.example.com/1"), ("news 3", "https://news.example.com/3"), ("new", "https://example.org/new")]);
        var tree = world.Session.BuildSidebar();
        clock.Stop();

        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(5));
        Assert.Equal(["https://news.example.com/1", "https://news.example.com/3", "https://example.org/new"], tree.Open.Select(t => t.Url));
        Assert.All(world.Session.Tabs, t => Assert.Equal(space.Id, t.SpaceId));
        Assert.DoesNotContain(edge.Calls, c => c is FakeBrowserDriver.Call.RequestAccess);
        Assert.Equal(ConnectionStatus.Connected, (await world.Session.RefreshConnectionsAsync()).Single().Status);
        Assert.DoesNotContain(edge.Calls, c => c is FakeBrowserDriver.Call.RequestAccess);
    }

    [Fact]
    public async Task Given_only_Edge_is_installed_when_setup_runs_then_Chrome_is_shown_as_not_installed_and_setup_completes_with_Edge_alone()
    {
        var chrome = FakeBrowserDriver.Chrome(installed: false, running: false);
        var edge = FakeBrowserDriver.Edge();
        edge.SimOpenWindow(Pages("news", 2));
        using var world = new World(chrome, edge);

        var candidates = await world.Session.GetSetupCandidatesAsync();
        var chromeCandidate = candidates.Single(c => c.Descriptor.Id == BrowserId.Chrome);
        Assert.False(chromeCandidate.IsInstalled);
        Assert.Equal("Google Chrome is not installed on this PC.", chromeCandidate.Message);
        Assert.Equal(FixKind.DownloadBrowser, chromeCandidate.Fix!.Kind);
        Assert.Equal(new Uri("https://www.google.com/chrome/"), chromeCandidate.Fix.Url);
        Assert.True(candidates.Single(c => c.Descriptor.Id == BrowserId.Edge).IsInstalled);

        var connections = await world.Session.CompleteSetupAsync(candidates.Where(c => c.IsInstalled).Select(c => c.Descriptor.Id));

        Assert.True(world.Session.IsSetupCompleted);
        Assert.Equal([BrowserId.Edge], world.Session.ConnectedBrowsers);
        Assert.Equal(ConnectionStatus.NotInstalled, connections.Single(c => c.Browser == BrowserId.Chrome).Status);
        Assert.Equal(ConnectionStatus.Connected, connections.Single(c => c.Browser == BrowserId.Edge).Status);
        Assert.Equal(2, world.Session.Tabs.Count);
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Launch or FakeBrowserDriver.Call.RequestAccess);
    }

    // ---- Requirements of F1 beyond the scenarios ----

    [Fact]
    public async Task Setup_explains_in_one_sentence_why_access_is_needed_before_asking_and_starts_a_chosen_browser_that_is_not_running()
    {
        var chrome = FakeBrowserDriver.Chrome(running: false, access: AccessStatus.NotDetermined);
        using var world = new World(chrome);
        var candidate = (await world.Session.GetSetupCandidatesAsync()).Single();
        Assert.False(candidate.IsRunning);
        Assert.EndsWith(".", candidate.AccessReason);
        Assert.Equal(1, candidate.AccessReason.Count(c => c == '.'));
        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.RequestAccess);

        await world.Session.CompleteSetupAsync([BrowserId.Chrome]);

        Assert.Equal([new FakeBrowserDriver.Call.Launch(), new FakeBrowserDriver.Call.RequestAccess()],
            chrome.Calls.Where(c => c is FakeBrowserDriver.Call.Launch or FakeBrowserDriver.Call.RequestAccess));
        Assert.Equal(ConnectionStatus.Connected, world.Session.Connections.Single().Status);
    }

    [Fact]
    public async Task Setup_completes_with_no_browser_at_all_and_starting_at_login_is_offered_once()
    {
        using var world = new World(FakeBrowserDriver.Chrome(installed: false, running: false));
        Assert.False(world.Session.IsSetupCompleted);
        Assert.True(world.Session.ShouldOfferStartAtLogin);
        await world.Session.CompleteSetupAsync([]);
        Assert.True(world.Session.IsSetupCompleted);
        Assert.Empty(world.Session.ConnectedBrowsers);
        world.Session.MarkStartAtLoginOffered();
        Assert.False(world.Session.ShouldOfferStartAtLogin);

        await world.RestartAsync();
        Assert.True(world.Session.IsSetupCompleted);
        Assert.False(world.Session.ShouldOfferStartAtLogin);
    }

    [Fact]
    public async Task Lifeboat_never_starts_a_browser_only_to_read_its_tabs()
    {
        var chrome = FakeBrowserDriver.Chrome();
        using var world = new World(chrome);
        await world.SetUpAsync();
        chrome.SimQuit();
        chrome.ResetCalls();

        await world.Session.RefreshAsync();
        await world.Session.RefreshConnectionsAsync();
        await world.Session.RunMaintenanceAsync();
        await world.RestartAsync();

        Assert.DoesNotContain(chrome.Calls, c => c is FakeBrowserDriver.Call.Launch or FakeBrowserDriver.Call.Open);
    }

    [Fact]
    public async Task Disconnecting_a_browser_keeps_everything_saved_for_it_and_connecting_again_brings_it_back()
    {
        var chrome = FakeBrowserDriver.Chrome();
        using var world = new World(chrome);
        await world.SetUpAsync();
        var space = world.AddSpace("Work", "chrome");
        var pin = world.AddPin(space, "Mail", "https://mail.example.com/");
        chrome.SimOpenWindow(Pages("docs", 2));
        await world.Session.OpenItemAsync(pin.Id);
        var archivedBefore = world.Archive.Count();

        await world.Session.DisconnectAsync(BrowserId.Chrome);

        Assert.Empty(world.Session.Tabs);
        Assert.Empty(world.Session.ConnectedBrowsers);
        Assert.Equal(ConnectionStatus.NotConnected, world.Session.Connections.Single().Status);
        Assert.Equal(FixKind.ConnectBrowser, world.Session.Connections.Single().Fix!.Kind);
        Assert.NotNull(world.Session.Document.Item(pin.Id));
        Assert.Equal(archivedBefore, world.Archive.Count());
        Assert.Equal(3, chrome.State.Windows.Sum(w => w.Tabs.Count)); // Nothing was closed in the browser.

        Assert.True(await world.Session.RunFixAsync(world.Session.Connections.Single().Fix!));

        Assert.Equal(3, world.Session.TabsOfSpace(space.Id).Count);
        Assert.NotNull(world.Session.TabOfItem(pin.Id));
        Assert.Equal(archivedBefore, world.Archive.Count());
    }

    [Fact]
    public async Task Every_connection_problem_has_one_message_and_one_fixing_action()
    {
        var guide = new WindowsConnectionGuide(_ => new Uri("https://example.com/listing"));
        var chrome = FakeBrowserDriver.Chrome().Descriptor;
        var expected = new Dictionary<ConnectionStatus, FixKind?>
        {
            [ConnectionStatus.NotInstalled] = FixKind.DownloadBrowser,
            [ConnectionStatus.AccessNeeded] = FixKind.InstallExtension,
            [ConnectionStatus.AccessRefused] = FixKind.PairAgain,
            [ConnectionStatus.NotConnected] = FixKind.ConnectBrowser,
            [ConnectionStatus.NotRunning] = null,
        };
        foreach (var (status, fix) in expected)
        {
            var (message, action) = guide.Explain(chrome, status);
            Assert.Contains("Google Chrome", message);
            Assert.Equal(fix, action?.Kind);
            if (action is not null) Assert.False(string.IsNullOrWhiteSpace(action.Label));
        }
        Assert.Equal(new Uri("https://example.com/listing"), guide.Explain(chrome, ConnectionStatus.AccessNeeded).Fix!.Url);
        Assert.Equal(("", null), guide.Explain(chrome, ConnectionStatus.Connected));
        await Task.CompletedTask;
    }

    [Fact]
    public async Task A_private_window_is_never_read()
    {
        var chrome = FakeBrowserDriver.Chrome();
        using var world = new World(chrome);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow(Pages("docs", 1));
        chrome.SimOpenWindow([("Secret", "https://private.example.com/")], isPrivate: true);

        Assert.DoesNotContain(world.Session.Tabs, t => t.Url.Contains("private.example.com"));
        Assert.Single(world.Session.Tabs);
        Assert.Empty(world.Archive.All());
    }
}

/// <summary>F3. Spaces.</summary>
public class F3_Spaces
{
    [Fact]
    public async Task Given_Spaces_Work_in_Chrome_and_Home_in_Edge_with_open_tabs_when_the_user_switches_to_Home_then_Edges_Home_window_comes_forward_and_the_sidebar_lists_only_Homes_tabs()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        var homeWindow = edge.SimOpenWindow([("Recipes", "https://food.example.com/"), ("Holiday", "https://travel.example.com/")]);
        chrome.SimOpenWindow([("Tracker", "https://tracker.example.com/"), ("Docs", "https://docs.example.com/"), ("Mail", "https://mail.example.com/")]);
        Assert.Equal(work.Id, world.Session.ActiveSpaceId);
        Assert.Equal(3, world.Session.BuildSidebar().Open.Count);
        edge.ResetCalls();

        await world.Session.ActivateSpaceAsync(home.Id);

        Assert.Equal(home.Id, world.Session.ActiveSpaceId);
        Assert.Contains(edge.Calls, c => c is FakeBrowserDriver.Call.FocusWindow f && f.Window == homeWindow.Ref);
        Assert.True(edge.State.Windows.Single(w => w.Ref == homeWindow.Ref).IsFrontmost);
        var tree = world.Session.BuildSidebar();
        Assert.Equal(home.Id, tree.SpaceId);
        Assert.Equal(["https://food.example.com/", "https://travel.example.com/"], tree.Open.Select(t => t.Url));
        Assert.All(tree.Open, t => Assert.Equal(BrowserId.Edge, t.Browser));
        Assert.Equal([3, 2], tree.Spaces.Select(s => s.OpenTabCount));
        Assert.Equal([false, true], tree.Spaces.Select(s => s.IsActive));
    }

    [Fact]
    public async Task Given_Work_is_tied_to_the_Chrome_profile_Company_when_a_pinned_tab_in_Work_is_clicked_then_it_opens_in_a_Chrome_window_signed_in_to_Company()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome", profile: "Profile 1", profileName: "Company");
        var pin = world.AddPin(work, "Tracker", "https://tracker.example.com/board");
        // A window of another profile is already open: the pinned tab must not land in it.
        chrome.SimOpenWindow([("Personal", "https://personal.example.com/")], profile: "Default");

        var tab = await world.Session.OpenItemAsync(pin.Id);

        Assert.NotNull(tab);
        var window = new WindowRef(BrowserId.Chrome, tab.Value.WindowId);
        Assert.Equal("Profile 1", chrome.ProfileOf(window));
        var open = Assert.IsType<FakeBrowserDriver.Call.Open>(chrome.Calls.Last(c => c is FakeBrowserDriver.Call.Open));
        Assert.Equal("Profile 1", open.Request.Profile);
        Assert.Equal(work.Id, world.Session.Tab(tab.Value)!.SpaceId);
        Assert.Equal(pin.Id, world.Session.Tab(tab.Value)!.ItemId);

        // The next tab of the Space goes to that same Company window.
        var second = await world.Session.OpenAddressAsync("https://docs.example.com/");
        Assert.Equal(tab.Value.WindowId, second.Tab!.Value.WindowId);
    }

    [Fact]
    public async Task Given_a_Space_with_12_open_tabs_when_the_user_deletes_it_and_chooses_Undo_within_10_seconds_then_the_Space_and_its_12_tabs_are_back()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var keep = world.AddSpace("Keep", "chrome");
        var doomed = world.AddSpace("Project", "chrome");
        var pin = world.AddPin(doomed, "Board", "https://tracker.example.com/board");
        chrome.SimOpenWindow([("Kept", "https://kept.example.com/")]);
        await world.Session.ActivateSpaceAsync(doomed.Id);
        var urls = Enumerable.Range(1, 12).Select(i => $"https://project.example.com/page/{i}").ToList();
        foreach (var url in urls) await world.Session.OpenAddressAsync(url);
        Assert.Equal(12, world.Session.TabsOfSpace(doomed.Id).Count);

        var undo = await world.Session.DeleteSpaceAsync(doomed.Id);

        Assert.Null(world.Session.Document.Space(doomed.Id));
        Assert.Null(world.Session.Document.Item(pin.Id));
        Assert.Equal(["https://kept.example.com/"], world.Session.Tabs.Select(t => t.Url));
        // Its open tabs were closed and listed in the archive.
        var archived = world.Archive.All();
        Assert.Equal(12, archived.Count);
        Assert.All(archived, e => Assert.Equal(ArchiveReason.SpaceDeleted, e.Reason));
        Assert.Equal(keep.Id, world.Session.ActiveSpaceId);
        Assert.Contains("Project", undo.Label);

        world.Clock.Advance(TimeSpan.FromSeconds(9));
        Assert.True(await world.Session.Undo.UndoAsync(undo.Id));

        var restored = world.Session.Document.Space(doomed.Id);
        Assert.NotNull(restored);
        Assert.Equal("Project", restored.Name);
        Assert.NotNull(world.Session.Document.Item(pin.Id));
        Assert.Equal(urls.Order(), world.Session.TabsOfSpace(doomed.Id).Select(t => t.Url).Order());
        Assert.Empty(world.Archive.All());
        Assert.Equal(13, chrome.State.Windows.Sum(w => w.Tabs.Count));
    }

    [Fact]
    public async Task Undo_of_a_deleted_Space_is_offered_for_10_seconds_and_no_longer()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        world.AddSpace("Keep", "chrome");
        var doomed = world.AddSpace("Project", "chrome");
        var undo = await world.Session.DeleteSpaceAsync(doomed.Id);
        Assert.Equal(TimeSpan.FromSeconds(10), LifeboatSession.SpaceDeleteUndoLifetime);
        Assert.Equal(undo.Id, world.Session.Undo.Latest!.Id);

        world.Clock.Advance(TimeSpan.FromSeconds(10));

        Assert.False(await world.Session.Undo.UndoAsync(undo.Id));
        Assert.Null(world.Session.Document.Space(doomed.Id));
        Assert.Contains(world.Session.Document.Tombstones!, t => t.Id == doomed.Id);
    }

    [Fact]
    public async Task Given_a_Space_whose_home_browser_is_Safari_when_the_user_opens_its_settings_then_no_profile_choice_is_offered_and_a_note_says_Safari_profiles_cannot_be_targeted()
    {
        // On Windows there is no Safari. A Space that names it (from a Mac's backup file) is shown as
        // "browser not installed", with a control to pick another browser.
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var space = world.Session.Edit(e => SpaceEditing.Create(e, "Home", "safari"));

        var info = await world.Session.GetSpaceBrowserInfoAsync(space.Id);

        Assert.Equal("Safari", info.DisplayName);
        Assert.False(info.OffersProfileChoice);
        Assert.Empty(info.Profiles);
        Assert.Equal("Safari profiles cannot be targeted.", info.ProfileNote);
        Assert.False(info.IsAvailable);
        Assert.Equal("Safari is not installed on this PC.", info.Problem);
        Assert.Equal(FixKind.PickAnotherBrowser, info.Fix!.Kind);
        Assert.Equal(space.Id, info.Fix.SpaceId);
        Assert.Equal([BrowserId.Chrome, BrowserId.Edge], info.Alternatives.Select(a => a.Id));

        var tree = world.Session.BuildSidebar(space.Id);
        Assert.Equal("Safari is not installed on this PC.", tree.Problem);
        Assert.Equal(FixKind.PickAnotherBrowser, tree.Fix!.Kind);

        // Picking another browser fixes it, and a Chromium browser offers its profiles.
        world.Session.SetSpaceHome(space.Id, "edge", "Profile 1", "Company");
        var fixedInfo = await world.Session.GetSpaceBrowserInfoAsync(space.Id);
        Assert.True(fixedInfo.IsAvailable);
        Assert.True(fixedInfo.OffersProfileChoice);
        Assert.Equal(["Personal", "Company"], fixedInfo.Profiles.Select(p => p.Name));
        Assert.Null(fixedInfo.ProfileNote);
        Assert.Null(world.Session.BuildSidebar(space.Id).Problem);
    }

    [Fact]
    public async Task A_Space_that_names_Safari_with_a_driver_that_cannot_target_profiles_offers_no_profile_choice()
    {
        // The same contract as on the Mac, exercised with the fake Safari.
        var safari = FakeBrowserDriver.Safari();
        using var world = new World(safari);
        await world.SetUpAsync();
        var space = world.AddSpace("Home", "safari");
        var info = await world.Session.GetSpaceBrowserInfoAsync(space.Id);
        Assert.True(info.IsAvailable);
        Assert.False(info.OffersProfileChoice);
        Assert.Equal("Safari profiles cannot be targeted.", info.ProfileNote);
    }

    // ---- Requirements of F3 beyond the scenarios ----

    [Fact]
    public async Task A_Space_has_a_name_a_colour_an_icon_and_a_home_browser_and_names_are_unique()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var work = world.Session.CreateSpace("Work", "edge", "#3B82F6", "briefcase");
        Assert.Equal(("Work", "#3B82F6", "briefcase", "edge"), (work.Name, work.Color, work.Icon, work.HomeBrowser));
        // With no browser named, the first connected one.
        Assert.Equal("chrome", world.Session.CreateSpace("Home").HomeBrowser);
        Assert.Throws<EditException>(() => world.Session.CreateSpace(" work "));
        Assert.Throws<EditException>(() => world.Session.CreateSpace("   "));
        Assert.Throws<EditException>(() => world.Session.CreateSpace("Bad colour", color: "blue"));
    }

    [Fact]
    public async Task Next_previous_and_numbered_shortcuts_switch_Space_and_wrap_around()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var a = world.AddSpace("A", "chrome");
        var b = world.AddSpace("B", "chrome");
        var c = world.AddSpace("C", "edge");

        await world.Session.ActivateNextSpaceAsync();
        Assert.Equal(b.Id, world.Session.ActiveSpaceId);
        await world.Session.ActivateNextSpaceAsync();
        await world.Session.ActivateNextSpaceAsync();
        Assert.Equal(a.Id, world.Session.ActiveSpaceId);
        await world.Session.ActivatePreviousSpaceAsync();
        Assert.Equal(c.Id, world.Session.ActiveSpaceId);
        await world.Session.ActivateSpaceNumberAsync(2);
        Assert.Equal(b.Id, world.Session.ActiveSpaceId);
        await world.Session.ActivateSpaceNumberAsync(9); // No ninth Space: nothing happens.
        Assert.Equal(b.Id, world.Session.ActiveSpaceId);

        Assert.True(await world.Commands.RunAsync(CommandIds.SpaceSwitchNumber(3)));
        Assert.Equal(c.Id, world.Session.ActiveSpaceId);
        Assert.True(await world.Commands.RunAsync(CommandIds.SpaceSwitch, a.Id));
        Assert.Equal(a.Id, world.Session.ActiveSpaceId);
    }

    [Fact]
    public async Task Switching_to_a_Space_with_no_window_opens_none_until_a_tab_is_wanted()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        edge.ResetCalls();
        await world.Session.ActivateSpaceAsync(home.Id);
        Assert.DoesNotContain(edge.Calls, c => c is FakeBrowserDriver.Call.Open or FakeBrowserDriver.Call.Launch);
        Assert.Empty(world.Session.BuildSidebar().Open);
        Assert.Empty(chrome.State.Windows);
    }

    [Fact]
    public async Task Moving_an_open_tab_to_a_Space_in_another_browser_reopens_it_there_and_closes_the_original_without_an_archive_entry()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        var window = chrome.SimOpenWindow([("Article", "https://news.example.com/article"), ("Other", "https://example.com/")]);
        var tab = window.Tabs[0].Ref;

        await world.Session.MoveTabToSpaceAsync(tab, home.Id);

        Assert.Equal(["https://example.com/"], world.Session.TabsOfSpace(work.Id).Select(t => t.Url));
        Assert.Equal(["https://news.example.com/article"], world.Session.TabsOfSpace(home.Id).Select(t => t.Url));
        Assert.Equal(BrowserId.Edge, world.Session.TabsOfSpace(home.Id).Single().Browser);
        Assert.Single(edge.State.Windows);
        Assert.Empty(world.Archive.All());
    }

    [Fact]
    public async Task Moving_an_open_tab_between_Spaces_that_share_a_window_moves_no_page()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var side = world.AddSpace("Side", "chrome");
        var window = chrome.SimOpenWindow([("Article", "https://news.example.com/article"), ("Other", "https://example.com/")]);
        chrome.ResetCalls();

        await world.Session.MoveTabToSpaceAsync(window.Tabs[0].Ref, side.Id);

        Assert.Equal(["https://news.example.com/article"], world.Session.TabsOfSpace(side.Id).Select(t => t.Url));
        Assert.Equal(["https://example.com/"], world.Session.TabsOfSpace(work.Id).Select(t => t.Url));
        Assert.Equal(2, chrome.State.Windows.Sum(w => w.Tabs.Count));
    }

    [Fact]
    public async Task Spaces_and_their_tabs_survive_quitting_and_reopening_Lifeboat()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        var pin = world.AddPin(work, "Mail", "https://mail.example.com/");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        edge.SimOpenWindow([("Food", "https://food.example.com/")]);
        await world.Session.OpenItemAsync(pin.Id);
        await world.Session.ActivateSpaceAsync(home.Id);
        chrome.ResetCalls();
        edge.ResetCalls();

        await world.RestartAsync();

        Assert.Equal(home.Id, world.Session.ActiveSpaceId);
        Assert.Equal(["https://docs.example.com/", "https://mail.example.com/"], world.Session.TabsOfSpace(work.Id).Select(t => t.Url).Order());
        Assert.Equal(["https://food.example.com/"], world.Session.TabsOfSpace(home.Id).Select(t => t.Url));
        Assert.Equal("https://mail.example.com/", world.Session.TabOfItem(pin.Id)!.Url);
        Assert.DoesNotContain(chrome.Calls.Concat(edge.Calls), c => c is FakeBrowserDriver.Call.Open or FakeBrowserDriver.Call.Launch or FakeBrowserDriver.Call.RequestAccess);
        Assert.Empty(world.Archive.All());
    }

    [Fact]
    public async Task Tabs_that_were_open_when_their_browser_quit_are_reopened_only_when_the_user_enters_the_Space()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        edge.SimOpenWindow([("Food", "https://food.example.com/"), ("Travel", "https://travel.example.com/")]);
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);

        edge.SimQuit();

        Assert.Empty(world.Session.TabsOfSpace(home.Id));
        Assert.Equal(2, world.Session.DormantTabs.Count);
        Assert.Equal(2, world.Session.BuildSidebar().Spaces.Single(s => s.Id == home.Id).WaitingTabCount);
        Assert.Empty(world.Archive.All());
        edge.ResetCalls();
        await world.Session.ActivateSpaceAsync(work.Id);
        await world.Session.RunMaintenanceAsync();
        Assert.DoesNotContain(edge.Calls, c => c is FakeBrowserDriver.Call.Open or FakeBrowserDriver.Call.Launch);

        await world.Session.ActivateSpaceAsync(home.Id);

        Assert.Equal(["https://food.example.com/", "https://travel.example.com/"], world.Session.TabsOfSpace(home.Id).Select(t => t.Url).Order());
        Assert.Empty(world.Session.DormantTabs);
    }
}

/// <summary>F4. Sidebar: favorites, pinned tabs, folders, open tabs.</summary>
public class F4_Sidebar
{
    [Fact]
    public async Task Given_a_closed_pinned_item_Mail_when_it_is_clicked_then_one_tab_opens_at_its_address_in_the_Spaces_browser_and_when_it_is_clicked_again_from_another_tab_then_the_browser_switches_to_that_same_tab()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "edge");
        var mail = world.AddPin(work, "Mail", "https://mail.example.com/inbox");
        var window = edge.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        Assert.False(world.Session.BuildSidebar().Pinned.Single().IsOpen);

        var tab = await world.Session.OpenItemAsync(mail.Id);

        Assert.NotNull(tab);
        Assert.Equal(BrowserId.Edge, tab.Value.Browser);
        Assert.Equal(1, edge.State.Windows.SelectMany(w => w.Tabs).Count(t => t.Url == "https://mail.example.com/inbox"));
        Assert.Empty(chrome.State.Windows);
        var row = world.Session.BuildSidebar().Pinned.Single();
        Assert.True(row.IsOpen);
        Assert.True(row.IsActive);
        Assert.Equal(tab, row.Tab!.Ref);
        Assert.DoesNotContain(world.Session.BuildSidebar().Open, t => t.Url == "https://mail.example.com/inbox"); // Listed once, above the divider.

        edge.SimActivateTab(window.Tabs[0].Ref);
        Assert.False(world.Session.BuildSidebar().Pinned.Single().IsActive);
        var opensBefore = edge.Calls.Count(c => c is FakeBrowserDriver.Call.Open);

        var again = await world.Session.OpenItemAsync(mail.Id);

        Assert.Equal(tab, again);
        Assert.Equal(opensBefore, edge.Calls.Count(c => c is FakeBrowserDriver.Call.Open));
        Assert.Equal(1, edge.State.Windows.SelectMany(w => w.Tabs).Count(t => t.Url == "https://mail.example.com/inbox"));
        Assert.True(edge.State.Windows.SelectMany(w => w.Tabs).Single(t => t.Ref == tab).IsActive);
    }

    [Fact]
    public async Task Clicking_a_closed_item_twice_at_once_opens_one_tab_not_two()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var mail = world.AddPin(work, "Mail", "https://mail.example.com/inbox");

        var clicks = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => Task.Run(() => world.Session.OpenItemAsync(mail.Id))));

        Assert.Single(clicks.Distinct());
        Assert.Equal(1, chrome.State.Windows.Sum(w => w.Tabs.Count));
    }

    [Fact]
    public async Task Given_an_open_tab_when_it_is_dragged_above_the_divider_then_it_is_pinned_and_Clear_no_longer_removes_it()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var window = chrome.SimOpenWindow(
            [("Tracker", "https://tracker.example.com/"), ("Docs", "https://docs.example.com/"), ("News", "https://news.example.com/")], active: 2);
        var dragged = window.Tabs[0].Ref;
        Assert.True(world.Session.BuildSidebar().CanClear);

        var item = world.Session.PinTab(dragged);

        Assert.Equal((ItemKind.Pin, "Tracker", "https://tracker.example.com/", work.Id), (item.Kind, item.Title, item.Url, item.SpaceId));
        var tree = world.Session.BuildSidebar();
        Assert.Equal(item.Id, tree.Pinned.Single().Id);
        Assert.True(tree.Pinned.Single().IsOpen);
        Assert.Equal(["https://docs.example.com/", "https://news.example.com/"], tree.Open.Select(t => t.Url));

        var undo = await world.Session.ClearAsync();

        Assert.NotNull(undo);
        Assert.Equal(["https://tracker.example.com/", "https://news.example.com/"], chrome.State.Windows.Single().Tabs.Select(t => t.Url));
        Assert.NotNull(world.Session.TabOfItem(item.Id));
        var cleared = Assert.Single(world.Archive.All());
        Assert.Equal(("https://docs.example.com/", ArchiveReason.Clear, work.Id), (cleared.Url, cleared.Reason, cleared.SpaceId));
        Assert.False(world.Session.BuildSidebar().CanClear);

        // One step undoes the Clear.
        Assert.True(await world.Session.Undo.UndoAsync(undo.Id));
        Assert.Contains(world.Session.TabsOfSpace(work.Id), t => t.Url == "https://docs.example.com/");
        Assert.Empty(world.Archive.All());
    }

    [Fact]
    public async Task Given_the_docked_sidebar_when_the_browser_window_is_moved_or_resized_then_the_sidebar_stays_attached_to_the_same_edge()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var window = chrome.SimOpenWindow([("Docs", "https://docs.example.com/")], frame: new WindowFrame(400, 100, 1200, 800));
        world.Session.UpdateSettings(s => s.SidebarMode = "dockedLeft");
        using var dock = new SidebarDockController(world.Session, width: 280);
        var frames = new List<WindowFrame?>();
        dock.FrameChanged += frames.Add;

        Assert.Equal(DockSide.Left, dock.Side);
        Assert.Equal(window.Ref, dock.Target);
        Assert.Equal(new WindowFrame(120, 100, 280, 800), dock.Frame);

        chrome.SimSetFrame(new WindowFrame(700, 250, 1200, 800), window.Ref); // Moved.
        Assert.Equal(new WindowFrame(420, 250, 280, 800), dock.Frame);
        chrome.SimSetFrame(new WindowFrame(700, 250, 900, 500), window.Ref); // Resized.
        Assert.Equal(new WindowFrame(420, 250, 280, 500), dock.Frame);
        Assert.Equal([new WindowFrame(420, 250, 280, 800), new WindowFrame(420, 250, 280, 500)], frames);

        world.Session.UpdateSettings(s => s.SidebarMode = "dockedRight");
        Assert.Equal(DockSide.Right, dock.Side);
        Assert.Equal(new WindowFrame(1600, 250, 280, 500), dock.Frame);
        chrome.SimSetFrame(new WindowFrame(100, 50, 1000, 700), window.Ref);
        Assert.Equal(new WindowFrame(1100, 50, 280, 700), dock.Frame);

        world.Session.UpdateSettings(s => s.SidebarMode = "floating");
        Assert.Null(dock.Side);
        Assert.Null(dock.Frame);
    }

    [Fact]
    public void A_docked_sidebar_that_would_leave_the_screen_stays_on_it()
    {
        var screen = new WindowFrame(0, 0, 1920, 1080);
        // No room outside the edge: the sidebar sits just inside it instead.
        Assert.Equal(new WindowFrame(100, 40, 280, 900), SidebarDocking.Compute(new WindowFrame(100, 40, 1500, 900), DockSide.Left, 280, screen));
        Assert.Equal(new WindowFrame(1520, 40, 280, 900), SidebarDocking.Compute(new WindowFrame(300, 40, 1500, 900), DockSide.Right, 280, screen));
        // Room outside: it sits outside.
        Assert.Equal(new WindowFrame(20, 40, 280, 900), SidebarDocking.Compute(new WindowFrame(300, 40, 1000, 900), DockSide.Left, 280, screen));
        Assert.Equal(new WindowFrame(1300, 40, 280, 900), SidebarDocking.Compute(new WindowFrame(300, 40, 1000, 900), DockSide.Right, 280, screen));
        Assert.Equal(DockSide.Left, SidebarDocking.SideOf("dockedLeft"));
        Assert.Equal(DockSide.Right, SidebarDocking.SideOf("dockedRight"));
        Assert.Null(SidebarDocking.SideOf("floating"));
    }

    [Fact]
    public async Task Given_a_pinned_item_whose_tab_has_navigated_to_another_site_when_the_user_clicks_the_return_control_then_the_tab_loads_the_pinned_address()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var pin = world.AddPin(work, "Tracker", "https://tracker.example.com/board");
        var tab = (await world.Session.OpenItemAsync(pin.Id))!.Value;
        Assert.False(world.Session.HasMovedAway(pin.Id));
        Assert.False(world.Session.BuildSidebar().Pinned.Single().HasMovedAway);

        chrome.SimNavigate(tab, "Somewhere else", "https://elsewhere.example.org/page");

        Assert.True(world.Session.HasMovedAway(pin.Id));
        var row = world.Session.BuildSidebar().Pinned.Single();
        Assert.True(row.HasMovedAway);
        Assert.Equal("Tracker", row.Title); // The item keeps its own name while its tab is elsewhere.
        Assert.Equal("https://tracker.example.com/board", world.Session.Document.Item(pin.Id)!.Url); // The pinned address is unchanged.

        await world.Session.ReturnToPinnedAddressAsync(pin.Id);

        Assert.Contains(chrome.Calls, c => c is FakeBrowserDriver.Call.Navigate n && n.Tab == tab && n.Url == new Uri("https://tracker.example.com/board"));
        Assert.Equal("https://tracker.example.com/board", world.Session.Tab(tab)!.Url);
        Assert.False(world.Session.HasMovedAway(pin.Id));
        Assert.Equal(1, chrome.State.Windows.Sum(w => w.Tabs.Count));
    }

    // ---- Requirements of F4 beyond the scenarios ----

    [Fact]
    public async Task The_sidebar_has_three_zones_and_favorites_are_shared_by_every_Space()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        var favorite = world.AddFavorite("Calendar", "https://calendar.example.com/");
        var folder = world.AddFolder(work, "Projects");
        var inner = world.AddFolder(work, "Alpha", folder.Id);
        var deep = world.AddPin(work, "Spec", "https://docs.example.com/spec", inner.Id);
        world.AddPin(work, "Mail", "https://mail.example.com/");
        chrome.SimOpenWindow([("News", "https://news.example.com/")]);

        var workTree = world.Session.BuildSidebar(work.Id);
        var homeTree = world.Session.BuildSidebar(home.Id);

        Assert.Equal([favorite.Id], workTree.Favorites.Select(f => f.Id));
        Assert.Equal([favorite.Id], homeTree.Favorites.Select(f => f.Id));
        Assert.Equal(["Projects", "Mail"], workTree.Pinned.Select(p => p.Title));
        Assert.Empty(homeTree.Pinned);
        Assert.Equal(["Projects", "Alpha", "Spec", "Mail"], workTree.Pinned.SelectMany(p => p.VisibleRows()).Select(r => r.Title));
        Assert.Equal([0, 1, 2, 0], workTree.Pinned.SelectMany(p => p.VisibleRows()).Select(r => r.Depth));
        Assert.Equal(["https://news.example.com/"], workTree.Open.Select(t => t.Url));
        Assert.True(workTree.Pinned[0].IsFolder);

        world.Session.Edit(e => ItemEditing.SetCollapsed(e, folder.Id, true));
        Assert.Equal(["Projects", "Mail"], world.Session.BuildSidebar(work.Id).Pinned.SelectMany(p => p.VisibleRows()).Select(r => r.Title));
        Assert.NotNull(world.Session.Document.Item(deep.Id));
    }

    [Fact]
    public async Task Folders_nest_three_levels_deep_and_no_deeper_and_at_most_twelve_favorites_are_shown()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var one = world.AddFolder(work, "One");
        var two = world.AddFolder(work, "Two", one.Id);
        var three = world.AddFolder(work, "Three", two.Id);
        Assert.Throws<EditException>(() => world.AddFolder(work, "Four", three.Id));
        world.AddPin(work, "Leaf", "https://example.com/leaf", three.Id); // A tab can still go in the deepest folder.

        for (var i = 1; i <= 12; i++) world.AddFavorite($"Fav {i}", $"https://fav{i}.example.com/");
        Assert.Equal(EditError.FavoritesFull, Assert.Throws<EditException>(() => world.AddFavorite("Fav 13", "https://fav13.example.com/")).Error);
        var tree = world.Session.BuildSidebar();
        Assert.Equal(12, tree.Favorites.Count);
        Assert.Empty(tree.FavoritesOverflow);

        // A file from elsewhere may hold more: the first twelve are shown and the rest are kept, not dropped.
        world.Store.Update(e =>
        {
            for (var i = 13; i <= 14; i++)
                e.Document.Items.Add(new Item { Id = e.NewId(), Kind = ItemKind.Favorite, Title = $"Fav {i}", Url = $"https://fav{i}.example.com/", Order = i * 1000 });
        });
        tree = world.Session.BuildSidebar();
        Assert.Equal(12, tree.Favorites.Count);
        Assert.Equal(["Fav 13", "Fav 14"], tree.FavoritesOverflow.Select(f => f.Title));
    }

    [Fact]
    public async Task Items_can_be_reordered_filed_moved_between_zones_and_moved_to_another_Space()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        var a = world.AddPin(work, "A", "https://a.example.com/");
        var b = world.AddPin(work, "B", "https://b.example.com/");
        var c = world.AddPin(work, "C", "https://c.example.com/");
        var folder = world.AddFolder(work, "Folder");

        world.Session.MoveItem(c.Id, work.Id, null, 0);
        Assert.Equal(["C", "A", "B", "Folder"], world.Session.BuildSidebar(work.Id).Pinned.Select(p => p.Title));
        world.Session.MoveItem(a.Id, work.Id, folder.Id, 0);
        Assert.Equal(["C", "B", "Folder"], world.Session.BuildSidebar(work.Id).Pinned.Select(p => p.Title));
        Assert.Equal(["A"], world.Session.BuildSidebar(work.Id).Pinned.Last().Children.Select(p => p.Title));

        world.Session.MakeFavorite(b.Id);
        Assert.Equal(["B"], world.Session.BuildSidebar().Favorites.Select(f => f.Title));
        Assert.Equal(ItemKind.Favorite, world.Session.Document.Item(b.Id)!.Kind);
        world.Session.MakePinned(b.Id, home.Id);
        Assert.Equal(["B"], world.Session.BuildSidebar(home.Id).Pinned.Select(p => p.Title));

        world.Session.MoveItem(folder.Id, home.Id, null, 0);
        Assert.Equal(["Folder", "B"], world.Session.BuildSidebar(home.Id).Pinned.Select(p => p.Title));
        Assert.Equal(home.Id, world.Session.Document.Item(a.Id)!.SpaceId); // A folder takes its contents along.
        Assert.Throws<EditException>(() => world.Session.MoveItem(folder.Id, home.Id, folder.Id, 0)); // Never into itself.
    }

    [Fact]
    public async Task An_open_tab_can_be_filed_into_a_folder_or_made_a_favorite_and_the_tab_stays_open()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var folder = world.AddFolder(work, "Reading");
        var window = chrome.SimOpenWindow([("One", "https://one.example.com/"), ("Two", "https://two.example.com/"), ("Three", "https://three.example.com/")]);

        var filed = world.Session.FileTab(window.Tabs[0].Ref, folder.Id);
        var favorite = world.Session.FavoriteTab(window.Tabs[1].Ref);

        Assert.Equal(folder.Id, filed.ParentId);
        Assert.Equal(ItemKind.Favorite, favorite.Kind);
        var tree = world.Session.BuildSidebar();
        Assert.Equal(["https://three.example.com/"], tree.Open.Select(t => t.Url));
        Assert.True(tree.Favorites.Single().IsOpen);
        Assert.True(tree.Pinned.Single().Children.Single().IsOpen);
        Assert.Equal(3, chrome.State.Windows.Single().Tabs.Count);
        Assert.Equal(3, tree.OpenTabCount);
    }

    [Fact]
    public async Task An_item_keeps_the_pages_latest_title_unless_the_user_named_it()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var pin = world.AddPin(work, "Inbox", "https://mail.example.com/");
        var tab = (await world.Session.OpenItemAsync(pin.Id))!.Value;

        chrome.SimNavigate(tab, "Inbox (3)");
        Assert.Equal("Inbox (3)", world.Session.BuildSidebar().Pinned.Single().Title);
        chrome.SimCloseTab(tab);
        Assert.Equal("Inbox (3)", world.Session.Document.Item(pin.Id)!.Title); // Remembered after the tab closes.
        Assert.False(world.Session.BuildSidebar().Pinned.Single().IsOpen);

        world.Session.Edit(e => ItemEditing.Rename(e, pin.Id, "My mail"));
        tab = (await world.Session.OpenItemAsync(pin.Id))!.Value;
        chrome.SimNavigate(tab, "Inbox (7)");
        var row = world.Session.BuildSidebar().Pinned.Single();
        Assert.Equal("My mail", row.Title);
        Assert.True(row.HasCustomTitle);

        world.Session.Edit(e => ItemEditing.Rename(e, pin.Id, null)); // Clearing the name gives the page's title back.
        Assert.Equal("Inbox (7)", world.Session.BuildSidebar().Pinned.Single().Title);
    }

    [Fact]
    public async Task Unpinning_and_deleting_are_undone_in_one_step_and_neither_closes_the_tab()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var folder = world.AddFolder(work, "Folder");
        var pin = world.AddPin(work, "Mail", "https://mail.example.com/", folder.Id);
        var tab = (await world.Session.OpenItemAsync(pin.Id))!.Value;

        var unpin = world.Session.UnpinItem(pin.Id);
        Assert.Null(world.Session.Document.Item(pin.Id));
        Assert.Equal(["https://mail.example.com/"], world.Session.BuildSidebar().Open.Select(t => t.Url)); // Back below the divider.
        Assert.True(await world.Session.Undo.UndoAsync(unpin.Id));
        Assert.Equal(folder.Id, world.Session.Document.Item(pin.Id)!.ParentId);
        Assert.Equal(tab, world.Session.TabOfItem(pin.Id)!.Ref);

        var delete = world.Session.DeleteFolderAndItems(folder.Id);
        Assert.Null(world.Session.Document.Item(folder.Id));
        Assert.Null(world.Session.Document.Item(pin.Id));
        Assert.Equal(1, chrome.State.Windows.Sum(w => w.Tabs.Count));
        Assert.True(await world.Session.Undo.UndoAsync(delete.Id));
        Assert.Equal(["Folder"], world.Session.BuildSidebar().Pinned.Select(p => p.Title));
        var back = world.Session.BuildSidebar().Pinned.Single().Children.Single();
        Assert.Equal((pin.Id, true), (back.Id, back.IsOpen)); // The same item, joined to its tab again.
        Assert.Equal("Mail", world.Session.Document.Item(pin.Id)!.Title);
        Assert.Empty(world.Session.Document.Tombstones ?? []);
    }

    [Fact]
    public async Task Clicking_an_open_tab_focuses_it_and_closing_one_from_the_sidebar_lists_it_in_the_archive()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var window = chrome.SimOpenWindow([("One", "https://one.example.com/"), ("Two", "https://two.example.com/")]);

        await world.Session.FocusTabAsync(window.Tabs[1].Ref);
        Assert.True(world.Session.Tab(window.Tabs[1].Ref)!.IsActive);
        Assert.Equal(window.Tabs[1].Ref, world.Session.CurrentTab!.Ref);

        Assert.True(await world.Session.CloseTabAsync(window.Tabs[0].Ref));
        Assert.Equal(["https://two.example.com/"], world.Session.BuildSidebar().Open.Select(t => t.Url));
        Assert.Equal(["https://one.example.com/"], world.Archive.All().Select(e => e.Url));
        // Already gone: the caller is told so.
        Assert.Equal(LifeboatError.NotFound, (await Assert.ThrowsAsync<LifeboatException>(() => world.Session.CloseTabAsync(window.Tabs[0].Ref))).Error);
    }

    [Fact]
    public async Task A_tab_closed_by_hand_in_the_browser_is_listed_in_the_archive_once()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var window = chrome.SimOpenWindow([("One", "https://one.example.com/"), ("Two", "https://two.example.com/")]);

        chrome.SimCloseTab(window.Tabs[0].Ref);

        var entry = Assert.Single(world.Archive.All());
        Assert.Equal(("One", "https://one.example.com/", work.Id, "Work", "chrome", ArchiveReason.Manual, world.Clock.GetUtcNow()),
            (entry.Title, entry.Url, entry.SpaceId, entry.SpaceName, entry.Browser, entry.Reason, entry.ClosedAt));
    }
}
