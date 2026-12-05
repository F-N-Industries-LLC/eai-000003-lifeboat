using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;

namespace Lifeboat.Tests;

/// <summary>The session and live-tab layer: what joins tabs to Spaces and items, and what survives what.</summary>
public class SessionTests
{
    [Fact]
    public async Task The_session_says_when_something_the_interface_shows_has_changed()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var space = world.AddSpace("Work", "chrome");
        var changes = 0;
        world.Session.Changed += () => Interlocked.Increment(ref changes);

        var window = chrome.SimOpenWindow([("A", "https://a.example.com/")]);
        Assert.True(changes > 0);
        changes = 0;
        chrome.SimNavigate(window.Tabs[0].Ref, "A2");
        Assert.True(changes > 0);
        changes = 0;
        world.AddPin(space, "Pin", "https://pin.example.com/");
        Assert.True(changes > 0);
        changes = 0;
        world.Session.ApplySnapshot(await chrome.SnapshotAsync()); // Nothing new: nothing to redraw.
        Assert.Equal(0, changes);
    }

    [Fact]
    public async Task A_window_belongs_to_one_Space_and_the_session_can_say_which_and_where_it_is()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        var chromeWindow = chrome.SimOpenWindow([("A", "https://a.example.com/")], frame: new WindowFrame(10, 20, 900, 600));
        var edgeWindow = edge.SimOpenWindow([("B", "https://b.example.com/")]);

        Assert.Equal(work.Id, world.Session.SpaceOfWindow(chromeWindow.Ref));
        Assert.Equal(home.Id, world.Session.SpaceOfWindow(edgeWindow.Ref));
        Assert.Equal(chromeWindow.Ref, world.Session.WindowOfSpace(work.Id));
        Assert.Equal(edgeWindow.Ref, world.Session.WindowOfSpace(home.Id));
        Assert.Null(world.Session.WindowOfSpace("no-such-space"));
        Assert.Equal(new WindowState(new WindowFrame(10, 20, 900, 600), true, false, WindowKind.Normal), world.Session.StateOfWindow(chromeWindow.Ref));
        Assert.Null(world.Session.StateOfWindow(new WindowRef(BrowserId.Chrome, "w99")));

        // A second Chrome window opened by hand while Work is active joins Work too: no tab is ever left without a Space.
        var extra = chrome.SimOpenWindow([("C", "https://c.example.com/")]);
        Assert.Equal(work.Id, world.Session.SpaceOfWindow(extra.Ref));
        Assert.Equal(2, world.Session.TabsOfSpace(work.Id).Count);
    }

    [Fact]
    public async Task A_new_tab_opened_by_hand_in_a_Spaces_window_belongs_to_that_Space_not_to_the_active_one()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        var chromeWindow = chrome.SimOpenWindow([("A", "https://a.example.com/")]);
        edge.SimOpenWindow([("B", "https://b.example.com/")]);
        await world.Session.ActivateSpaceAsync(home.Id);

        chrome.SimOpenTab(chromeWindow.Ref, "New", "https://new.example.com/");

        Assert.Contains(world.Session.TabsOfSpace(work.Id), t => t.Url == "https://new.example.com/");
        Assert.DoesNotContain(world.Session.TabsOfSpace(home.Id), t => t.Url == "https://new.example.com/");
    }

    [Fact]
    public async Task What_the_extension_says_about_a_tabs_Space_and_item_is_believed()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var side = world.AddSpace("Side", "chrome");
        var pin = world.AddPin(side, "Mail", "https://mail.example.com/");
        var window = chrome.SimOpenWindow([("A", "https://a.example.com/")]);

        var hinted = chrome.SimOpenTab(window.Ref, "Mail", "https://mail.example.com/", hints: new TabHints { SpaceId = side.Id, ItemId = pin.Id })!.Value;
        var unknown = chrome.SimOpenTab(window.Ref, "X", "https://x.example.com/", hints: new TabHints { SpaceId = "gone", ItemId = "gone" })!.Value;

        Assert.Equal((side.Id, pin.Id), (world.Session.Tab(hinted)!.SpaceId, world.Session.Tab(hinted)!.ItemId));
        Assert.Equal(hinted, world.Session.TabOfItem(pin.Id)!.Ref);
        Assert.Equal((work.Id, (string?)null), (world.Session.Tab(unknown)!.SpaceId, world.Session.Tab(unknown)!.ItemId)); // A hint that points nowhere is ignored.
    }

    [Fact]
    public async Task The_pinned_address_can_be_changed_to_the_page_the_tab_shows_now()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var pin = world.AddPin(work, "Tracker", "https://tracker.example.com/board");
        var tab = (await world.Session.OpenItemAsync(pin.Id))!.Value;
        chrome.SimNavigate(tab, "Sprint 12", "https://tracker.example.com/sprint/12");
        Assert.True(world.Session.HasMovedAway(pin.Id));

        world.Session.PinCurrentAddress(pin.Id);

        var item = world.Session.Document.Item(pin.Id)!;
        Assert.Equal(("https://tracker.example.com/sprint/12", "Sprint 12"), (item.Url, item.Title));
        Assert.False(world.Session.HasMovedAway(pin.Id));

        chrome.SimCloseTab(tab);
        Assert.Throws<LifeboatException>(() => world.Session.PinCurrentAddress(pin.Id));
    }

    [Fact]
    public async Task Closing_a_pinned_items_tab_at_its_own_address_leaves_no_archive_entry_but_one_that_moved_away_does()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var a = world.AddPin(work, "A", "https://a.example.com/");
        var b = world.AddPin(work, "B", "https://b.example.com/");
        chrome.SimOpenWindow([("Keep", "https://keep.example.com/")]);
        var tabA = (await world.Session.OpenItemAsync(a.Id))!.Value;
        var tabB = (await world.Session.OpenItemAsync(b.Id))!.Value;
        chrome.SimNavigate(tabB, "Elsewhere", "https://elsewhere.example.org/");

        chrome.SimCloseTab(tabA);
        chrome.SimCloseTab(tabB);

        Assert.Equal(["https://elsewhere.example.org/"], world.Archive.All().Select(e => e.Url));
        Assert.DoesNotContain(world.Session.BuildSidebar().Pinned, p => p.IsOpen);
    }

    [Fact]
    public async Task A_tab_dragged_to_another_window_is_the_same_tab_and_keeps_its_item()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var pin = world.AddPin(work, "Mail", "https://mail.example.com/");
        var window = chrome.SimOpenWindow([("Keep", "https://keep.example.com/")]);
        var tab = (await world.Session.OpenItemAsync(pin.Id))!.Value;
        var before = await chrome.SnapshotAsync();

        // The browser reports the same tab id under a new window.
        var moved = new TabRef(BrowserId.Chrome, "w77", tab.Id);
        var dragged = before.Windows.Single().Tabs.Single(t => t.Ref == tab) with { Ref = moved, Index = 0, IsActive = true };
        world.Session.ApplySnapshot(new BrowserSnapshot(BrowserId.Chrome, true,
        [
            before.Windows.Single() with { Tabs = before.Windows.Single().Tabs.Where(t => t.Ref != tab).ToArray() },
            new WindowSnapshot(new WindowRef(BrowserId.Chrome, "w77"), WindowKind.Normal, [dragged], IsFrontmost: true),
        ]));

        Assert.Null(world.Session.Tab(tab));
        Assert.Equal(moved, world.Session.TabOfItem(pin.Id)!.Ref);
        Assert.Empty(world.Archive.All());
        Assert.Equal(2, world.Session.Tabs.Count);
        Assert.NotNull(window);
    }

    [Fact]
    public async Task When_access_is_taken_away_the_tabs_are_set_aside_not_archived_and_come_back_with_it()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var pin = world.AddPin(work, "Mail", "https://mail.example.com/");
        chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/")]);
        await world.Session.OpenItemAsync(pin.Id);

        chrome.SimSetAccess(AccessStatus.Denied);

        Assert.Empty(world.Session.Tabs);
        Assert.Equal(3, world.Session.DormantTabs.Count);
        Assert.Empty(world.Archive.All());
        Assert.Equal(ConnectionStatus.AccessRefused, (await world.Session.RefreshConnectionsAsync()).Single(c => c.Browser == BrowserId.Chrome).Status);

        chrome.SimSetAccess(AccessStatus.Granted);
        await world.Session.RefreshAsync();

        Assert.Equal(3, world.Session.TabsOfSpace(work.Id).Count);
        Assert.NotNull(world.Session.TabOfItem(pin.Id));
        Assert.Empty(world.Session.DormantTabs);
        Assert.Empty(world.Archive.All());
    }

    [Fact]
    public async Task Tabs_closed_while_Lifeboat_was_not_running_are_found_in_the_archive_afterwards()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var window = chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/")]);
        world.Session.Dispose();

        chrome.SimCloseTab(window.Tabs[0].Ref);
        await world.RestartAsync();

        Assert.Equal(["https://b.example.com/"], world.Session.Tabs.Select(t => t.Url));
        Assert.Equal(["https://a.example.com/"], world.Archive.All().Select(e => e.Url));
    }

    [Fact]
    public async Task The_mini_window_command_asks_which_Space_and_the_newest_mini_window_is_the_current_one()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        Assert.False(await world.Commands.RunAsync(CommandIds.MiniWindowOpenInSpace)); // No mini window to move.

        var first = await world.Session.OpenMiniWindowAsync("https://one.example.com/");
        world.Clock.Advance(TimeSpan.FromMinutes(1));
        var second = await world.Session.OpenMiniWindowAsync("https://two.example.com/", new WindowFrame(50, 60, 500, 700));

        Assert.NotEqual(first.Id, second.Id);
        Assert.Equal(second.Id, world.Session.CurrentMiniWindow!.Id);
        Assert.True(await world.Commands.RunAsync(CommandIds.MiniWindowOpenInSpace));
        Assert.Contains("PromptSpaceForMiniWindow:" + second.Id, world.Shell.Calls);
        Assert.True(second.CanBeClosed);
        var outcome = await world.Session.OpenAddressAsync("https://three.example.com/", inMiniWindow: true);
        Assert.Equal(LinkPlace.MiniWindow, outcome.Place);
        Assert.Equal(3, world.Session.MiniWindows.Count);
    }

    [Fact]
    public async Task A_fix_the_session_cannot_carry_out_itself_is_left_to_the_shell()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        Assert.False(await world.Session.RunFixAsync(new FixAction(FixKind.PickAnotherBrowser, "Pick another browser", SpaceId: "s")));
        Assert.False(await world.Session.RunFixAsync(new FixAction(FixKind.OpenSystemSettings, "Open settings")));
        Assert.False(await world.Session.RunFixAsync(new FixAction(FixKind.InstallExtension, "Install", BrowserId.Chrome))); // No listing address known.

        // Downloading a missing browser opens its page in one the user has.
        Assert.True(await world.Session.RunFixAsync(new FixAction(FixKind.DownloadBrowser, "Download Vivaldi", new BrowserId("vivaldi"), new Uri("https://vivaldi.com/download/"))));
        Assert.Contains(chrome.State.Windows.SelectMany(w => w.Tabs), t => t.Url == "https://vivaldi.com/download/");
    }

    [Fact]
    public async Task With_no_browser_at_all_opening_anything_says_so_with_the_way_out()
    {
        using var world = new World(FakeBrowserDriver.Chrome(installed: false, running: false));
        await world.Session.CompleteSetupAsync([]);
        var error = await Assert.ThrowsAsync<LifeboatException>(() => world.Session.OpenLinkAsync("https://example.com/"));
        Assert.Equal(LifeboatError.NoBrowser, error.Error);
        Assert.False(string.IsNullOrWhiteSpace(error.Message));
    }

    [Fact]
    public async Task Settings_made_on_this_device_are_kept_across_restarts_and_unknown_ones_are_left_alone()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        world.Session.UpdateSettings(s =>
        {
            s.Appearance = "dark";
            s.SidebarMode = "dockedRight";
            s.CompactSidebar = true;
            s.MiniWindowIdleHours = 2.5;
            s.Raw["fromTheFuture"] = new System.Text.Json.Nodes.JsonObject { ["x"] = 1 };
        });
        world.Session.SetModuleEnabled(Modules.Media, false);

        await world.RestartAsync();
        var reopened = new Lifeboat.Core.Store.DocumentStore(world.Directory.Path, world.Clock).Document.Settings;

        foreach (var settings in new[] { world.Session.Settings, reopened })
        {
            Assert.Equal(("dark", "dockedRight", true, 2.5), (settings.Appearance, settings.SidebarMode, settings.CompactSidebar, settings.MiniWindowIdleHours));
            Assert.False(settings.IsModuleEnabled(Modules.Media));
            Assert.True(settings.IsModuleEnabled(Modules.Peek));
            Assert.Equal(1, settings.Raw["fromTheFuture"]!["x"]!.GetValue<int>());
        }
    }

    [Fact]
    public async Task Every_feature_can_be_switched_off_and_on_again_without_losing_anything()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddPin(work, "Mail", "https://mail.example.com/");
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "zoom.us", null, DestinationKind.Space, work.Id));
        chrome.SimOpenWindow([("A", "https://a.example.com/")]);
        var before = Lifeboat.Core.Model.LifeboatJson.Serialize(world.Session.Document.Spaces) + Lifeboat.Core.Model.LifeboatJson.Serialize(world.Session.Document.Items) +
                     Lifeboat.Core.Model.LifeboatJson.Serialize(world.Session.Document.Rules);

        foreach (var module in Modules.All) world.Session.SetModuleEnabled(module, false);
        Assert.All(Modules.All, m => Assert.False(world.Session.IsModuleEnabled(m)));
        Assert.DoesNotContain(world.Commands.Actions(), a => a.Command.Module is not null);
        Assert.DoesNotContain(world.Commands.Shortcuts.GlobalHotkeys(), h => CommandRegistry.Find(h.CommandId)!.Module is not null);
        await world.Session.RunMaintenanceAsync();
        foreach (var module in Modules.All) world.Session.SetModuleEnabled(module, true);

        var after = Lifeboat.Core.Model.LifeboatJson.Serialize(world.Session.Document.Spaces) + Lifeboat.Core.Model.LifeboatJson.Serialize(world.Session.Document.Items) +
                    Lifeboat.Core.Model.LifeboatJson.Serialize(world.Session.Document.Rules);
        Assert.Equal(before, after);
        Assert.Single(world.Session.Tabs);
        Assert.All(Modules.All, m => Assert.True(world.Session.IsModuleEnabled(m)));
    }

    [Fact]
    public async Task A_browser_failure_in_the_middle_of_an_action_reaches_the_caller_and_leaves_the_session_usable()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var pin = world.AddPin(work, "Mail", "https://mail.example.com/");
        chrome.SimFail(FakeBrowserDriver.Operation.Open, new DriverException(DriverErrorKind.TimedOut));

        await Assert.ThrowsAsync<DriverException>(() => world.Session.OpenItemAsync(pin.Id));
        Assert.Null(world.Session.TabOfItem(pin.Id));

        chrome.SimFail(FakeBrowserDriver.Operation.Open, null);
        Assert.NotNull(await world.Session.OpenItemAsync(pin.Id));
        Assert.Equal(1, chrome.State.Windows.Sum(w => w.Tabs.Count));
    }
}
