using System.Diagnostics;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Lifeboat.Core.Archive;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Diagnostics;
using Lifeboat.Core.Links;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Search;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;
using Lifeboat.Pairing;

namespace Lifeboat.Tests;

// Build document section X, the additions of December 5, 2026, in the Windows libraries. X1 and X2
// are tested against every shared fixture in ArcFixtureTests and OtherImportFixtureTests; the
// view-model side of every item is in Lifeboat.App.Tests/AdditionsViewModelTests.cs.

/// <summary>X3. Open in another browser.</summary>
public class X3_Open_in_another_browser
{
    private static async Task<World> WorldWithProfilesAsync()
    {
        var chrome = FakeBrowserDriver.Chrome();
        var edge = FakeBrowserDriver.Edge();
        chrome.SimSetProfiles([new BrowserProfile("Default", "Sam"), new BrowserProfile("Profile 1", "Work")]);
        edge.SimSetProfiles([new BrowserProfile("Default", "Sam")]); // One profile: nothing to choose between.
        var world = new World(chrome, edge);
        await world.SetUpAsync();
        await world.Session.RefreshConnectionsAsync();
        return world;
    }

    [Fact]
    public async Task The_choices_are_the_mini_window_each_connected_browser_and_each_profile_of_a_browser_that_has_several()
    {
        using var world = await WorldWithProfilesAsync();

        var choices = world.Session.OpenWithChoices();

        Assert.Equal(
            [
                (OpenWithKind.MiniWindow, null, null),
                (OpenWithKind.Browser, "chrome", null),
                (OpenWithKind.Profile, "chrome", "Default"),
                (OpenWithKind.Profile, "chrome", "Profile 1"),
                (OpenWithKind.Browser, "edge", null),
            ],
            choices.Select(c => (c.Kind, c.Browser, c.Profile)));
        Assert.Contains(choices, c => c.Title == "Open in Google Chrome, profile Work");
    }

    [Fact]
    public async Task Given_a_pinned_item_of_a_Chrome_Space_when_opened_with_Edge_then_it_opens_in_Edge_without_asking_the_rules_and_the_item_stays()
    {
        using var world = await WorldWithProfilesAsync();
        var work = world.AddSpace("Work", "chrome");
        var pin = world.AddPin(work, "Docs", "https://docs.example.com/");
        // A rule that would send this address to the mini window: Open With does not ask it.
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "docs.example.com", null, DestinationKind.MiniWindow, null));
        var edge = (FakeBrowserDriver)world.Drivers[1];

        var outcome = await world.Session.OpenWithAsync(pin.Url!, world.Session.OpenWithChoices().Single(c => c.Browser == "edge"));

        Assert.Equal((LinkPlace.Browser, BrowserId.Edge), (outcome.Place, outcome.Browser));
        Assert.Equal("https://docs.example.com/", edge.State.Windows.SelectMany(w => w.Tabs).Single().Url);
        Assert.Equal(pin.Url, world.Session.Document.Item(pin.Id)!.Url);
        Assert.Equal(work.Id, world.Session.Document.Item(pin.Id)!.SpaceId);
    }

    [Fact]
    public async Task A_profile_choice_opens_with_that_profile_and_the_mini_window_choice_opens_a_mini_window()
    {
        using var world = await WorldWithProfilesAsync();
        world.AddSpace("Work", "chrome");
        var chrome = (FakeBrowserDriver)world.Drivers[0];
        var choices = world.Session.OpenWithChoices();

        var profiled = await world.Session.OpenWithAsync("https://example.com/report", choices.Single(c => c.Profile == "Profile 1"));
        Assert.Equal(LinkPlace.Profile, profiled.Place);
        Assert.Contains(chrome.Calls.OfType<FakeBrowserDriver.Call.Open>(), c => c.Request.Profile == "Profile 1" && c.Request.Url.Host == "example.com");

        var mini = await world.Session.OpenWithAsync("https://example.org/", choices.Single(c => c.Kind == OpenWithKind.MiniWindow));
        Assert.Equal(LinkPlace.MiniWindow, mini.Place);
        Assert.Single(world.Session.MiniWindows);
    }

    [Fact]
    public async Task An_archive_entry_opened_elsewhere_stays_in_the_archive()
    {
        using var world = await WorldWithProfilesAsync();
        world.AddSpace("Work", "chrome");
        var entry = new ArchiveEntry { Id = LifeboatJson.NewId(), Title = "Old", Url = "https://example.net/old", ClosedAt = world.Clock.GetUtcNow(), Reason = ArchiveReason.Manual };
        world.Archive.Add(entry);

        await world.Session.OpenArchiveEntryWithAsync(entry.Id, world.Session.OpenWithChoices().Single(c => c.Browser == "edge" && c.Kind == OpenWithKind.Browser));

        Assert.NotNull(world.Archive.Get(entry.Id));
        Assert.Single(((FakeBrowserDriver)world.Drivers[1]).State.Windows.SelectMany(w => w.Tabs));
    }

    [Fact]
    public async Task Only_a_web_page_can_be_sent_and_the_feature_can_be_switched_off()
    {
        using var world = await WorldWithProfilesAsync();
        var choice = world.Session.OpenWithChoices()[1];
        var refused = await Assert.ThrowsAsync<LifeboatException>(() => world.Session.OpenWithAsync("file:///C:/secret.txt", choice));
        Assert.Equal(LifeboatError.InvalidAddress, refused.Error);

        world.Session.SetModuleEnabled(Modules.OpenInBrowser, false);
        Assert.Empty(world.Session.OpenWithChoices());
        Assert.False(world.Commands.IsAvailable(CommandIds.TabOpenInBrowser));
    }

    [Fact]
    public async Task The_command_asks_the_shell_for_the_choices_for_the_current_tab_and_the_command_bar_offers_them_on_a_page_row()
    {
        using var world = await WorldWithProfilesAsync();
        world.AddSpace("Work", "chrome");
        ((FakeBrowserDriver)world.Drivers[0]).SimOpenWindow([("Report", "https://example.com/report")]);
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome);

        Assert.True(await world.Commands.RunAsync(CommandIds.TabOpenInBrowser));
        Assert.Equal("PromptOpenWith:https://example.com/report", world.Shell.Calls.Last());

        var rows = world.CommandBar.Query("report");
        Assert.NotEmpty(world.CommandBar.OpenWithChoices(rows.First(r => r.Kind == CommandBarResultKind.Tab)));
        Assert.Empty(world.CommandBar.OpenWithChoices(rows.First(r => r.Kind == CommandBarResultKind.Action || r.Kind == CommandBarResultKind.SearchWeb) with { Url = null }));
    }
}

/// <summary>X4. lifeboat:// links from other apps, exactly per shared/schema/README.md.</summary>
public class X4_Lifeboat_links
{
    private static async Task<(World World, Space Work, Space Home)> WorldAsync()
    {
        var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        return (world, work, home);
    }

    /// <summary>The allow-list is the one the shared contract names, word for word.</summary>
    [Fact]
    public void The_commands_a_link_may_run_are_exactly_the_ones_the_shared_contract_lists()
    {
        var readme = File.ReadAllText(Path.Combine(Fixtures.Root, "..", "schema", "README.md"));
        var start = readme.IndexOf("Only these commands may be run this way:", StringComparison.Ordinal);
        var end = readme.IndexOf(". Anything else", start, StringComparison.Ordinal);
        Assert.True(start > 0 && end > start, "The README's allow-list sentence was not found.");
        var sentence = readme[start..end];
        var named = new HashSet<string>(StringComparer.Ordinal);
        foreach (Match id in Regex.Matches(sentence, @"[a-zA-Z]+\.[a-zA-Z0-9]+")) named.Add(id.Value);
        // "space.switch1 to space.switch9"
        for (var n = 2; n <= 8; n++) named.Add($"space.switch{n}");

        Assert.Equal(named.Order(), LifeboatLinks.AllowedCommands.Order());
        Assert.All(LifeboatLinks.AllowedCommands, id => Assert.NotNull(CommandRegistry.Find(id)));
    }

    [Fact]
    public async Task An_open_link_names_its_address_Space_browser_profile_and_mini_window()
    {
        var (world, work, _) = await WorldAsync();
        using var _w = world;
        var parsed = LifeboatLinks.Parse("lifeboat://open?url=https%3A%2F%2Fexample.com%2Fa%3Fb%3D1&space=%20work%20&browser=chrome&profile=Profile%201&mini=1",
            world.Session.Document);

        Assert.True(parsed.IsAllowed);
        Assert.Equal(new LifeboatLink(LifeboatLinkKind.Open, "https://example.com/a?b=1", work.Id, "chrome", "Profile 1", true), parsed.Link);
        Assert.Equal(new LifeboatLink(LifeboatLinkKind.Space, SpaceId: work.Id), LifeboatLinks.Parse("lifeboat://space/" + work.Id, world.Session.Document).Link);
        Assert.Equal(new LifeboatLink(LifeboatLinkKind.Space, SpaceId: work.Id), LifeboatLinks.Parse("LIFEBOAT://space/Work", world.Session.Document).Link);
        Assert.Equal(new LifeboatLink(LifeboatLinkKind.Command, CommandId: "space.switch3"), LifeboatLinks.Parse("lifeboat://command/space.switch3", world.Session.Document).Link);
    }

    [Theory]
    [InlineData("lifeboat://open?url=javascript%3Aalert(1)", LinkRefusal.InvalidAddress)]
    [InlineData("lifeboat://open?url=file%3A%2F%2F%2FC%3A%2Fsecret.txt", LinkRefusal.InvalidAddress)]
    [InlineData("lifeboat://open?url=ftp%3A%2F%2Fexample.com%2F", LinkRefusal.InvalidAddress)]
    [InlineData("lifeboat://open?space=Work", LinkRefusal.InvalidAddress)]
    [InlineData("lifeboat://open?url=https%3A%2F%2Fexample.com%2F&space=Nowhere", LinkRefusal.UnknownSpace)]
    [InlineData("lifeboat://open?url=https%3A%2F%2Fexample.com%2F&browser=netscape", LinkRefusal.UnknownBrowser)]
    [InlineData("lifeboat://open?url=https%3A%2F%2Fexample.com%2F&browser=chrome&profile=..%2F..%2FWindows", LinkRefusal.NotALifeboatLink)]
    [InlineData("lifeboat://open?url=https%3A%2F%2Fexample.com%2F&browser=chrome&profile=--disable-web-security", LinkRefusal.NotALifeboatLink)]
    [InlineData("lifeboat://open?url=https%3A%2F%2Fexample.com%2F&profile=Default", LinkRefusal.NotALifeboatLink)]
    [InlineData("lifeboat://space/Nowhere", LinkRefusal.UnknownSpace)]
    [InlineData("lifeboat://command/sidebar.clear", LinkRefusal.CommandNotAllowed)]
    [InlineData("lifeboat://command/space.delete", LinkRefusal.CommandNotAllowed)]
    [InlineData("lifeboat://command/archive.clear", LinkRefusal.CommandNotAllowed)]
    [InlineData("lifeboat://command/backup.import", LinkRefusal.CommandNotAllowed)]
    [InlineData("lifeboat://command/backup.export", LinkRefusal.CommandNotAllowed)]
    [InlineData("lifeboat://command/arcImport.start", LinkRefusal.CommandNotAllowed)]
    [InlineData("lifeboat://command/import.bookmarks", LinkRefusal.CommandNotAllowed)]
    [InlineData("lifeboat://command/tab.close", LinkRefusal.CommandNotAllowed)]
    [InlineData("lifeboat://command/edit.undo", LinkRefusal.CommandNotAllowed)]
    [InlineData("lifeboat://command/no.such", LinkRefusal.CommandNotAllowed)]
    [InlineData("lifeboat://delete/everything", LinkRefusal.NotALifeboatLink)]
    [InlineData("https://example.com/", LinkRefusal.NotALifeboatLink)]
    [InlineData("lifeboat://command/commandBar.open?x=1", LinkRefusal.NotALifeboatLink)]
    public async Task Anything_not_on_the_allow_list_is_refused_and_has_no_side_effects(string link, LinkRefusal why)
    {
        var (world, _, _) = await WorldAsync();
        using var _w = world;
        var before = LifeboatJson.ToNode(world.Session.Document)!.ToJsonString();
        var calls = world.Drivers.Sum(d => ((FakeBrowserDriver)d).Calls.Count);

        var parsed = LifeboatLinks.Parse(link, world.Session.Document, b => world.Session.Driver(new BrowserId(b)) is not null);

        Assert.False(parsed.IsAllowed);
        Assert.Equal(why, parsed.Refusal);
        Assert.Equal(before, LifeboatJson.ToNode(world.Session.Document)!.ToJsonString());
        Assert.Equal(calls, world.Drivers.Sum(d => ((FakeBrowserDriver)d).Calls.Count));
        Assert.Empty(world.Shell.Calls);
        Assert.StartsWith("A Lifeboat link was refused", LifeboatLinks.Describe(why));
    }

    /// <summary>
    /// A browser given a profile directory it does not have makes one. A link from a web page must
    /// never be able to do that, so a profile the browser does not list is refused.
    /// </summary>
    [Fact]
    public async Task An_open_link_naming_a_profile_the_browser_does_not_have_is_refused_with_its_own_reason()
    {
        var (world, _, _) = await WorldAsync();
        using var _w = world;
        string[] listed = ["Default", "Profile 1"];
        bool Known(string browser, string profile) => browser == "chrome" && listed.Contains(profile, StringComparer.OrdinalIgnoreCase);

        var refused = LifeboatLinks.Parse("lifeboat://open?url=https%3A%2F%2Fexample.com%2F&browser=chrome&profile=Profile%2099",
            world.Session.Document, b => world.Session.Driver(new BrowserId(b)) is not null, Known);
        var allowed = LifeboatLinks.Parse("lifeboat://open?url=https%3A%2F%2Fexample.com%2F&browser=chrome&profile=profile%201",
            world.Session.Document, b => world.Session.Driver(new BrowserId(b)) is not null, Known);

        Assert.False(refused.IsAllowed);
        Assert.Equal(LinkRefusal.UnknownProfile, refused.Refusal);
        Assert.Equal("A Lifeboat link was refused: it names a profile that browser does not have.", LifeboatLinks.Describe(LinkRefusal.UnknownProfile));
        Assert.True(allowed.IsAllowed);
        Assert.Equal("profile 1", allowed.Link!.Profile);
    }

    /// <summary>Defence in depth: whoever calls it, opening directly never hands the browser a profile it does not list.</summary>
    [Fact]
    public async Task Opening_directly_in_a_profile_the_browser_does_not_list_opens_nothing()
    {
        var world = World.WithChromeAndEdge(out var chrome, out _);
        using var _w = world;
        chrome.SimSetProfiles([new BrowserProfile("Default", "Sam"), new BrowserProfile("Profile 1", "Work")]);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var calls = chrome.Calls.Count;

        var error = await Assert.ThrowsAsync<LifeboatException>(() =>
            world.Session.OpenDirectAsync("https://example.com/", null, "chrome", "Profile 99", mini: false));

        Assert.Equal(LifeboatError.NotFound, error.Error);
        Assert.DoesNotContain(chrome.Calls.Skip(calls), c => c is FakeBrowserDriver.Call.Open or FakeBrowserDriver.Call.Launch);
        var opened = await world.Session.OpenDirectAsync("https://example.com/", null, "chrome", "Profile 1", mini: false);
        Assert.Contains(chrome.Calls.Skip(calls), c => c is FakeBrowserDriver.Call.Open { Request.Profile: "Profile 1" });
        Assert.Equal(LinkPlace.Profile, opened.Place);
    }

    [Fact]
    public async Task An_open_link_goes_straight_to_the_named_Space_and_is_not_passed_through_the_routing_rules()
    {
        var (world, _, home) = await WorldAsync();
        using var _w = world;
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "example.com", null, DestinationKind.MiniWindow, null));
        var link = LifeboatLinks.Parse("lifeboat://open?url=https%3A%2F%2Fexample.com%2Fplan&space=Home", world.Session.Document).Link!;

        Assert.True(await LifeboatLinks.RunAsync(link, world.Session, world.Commands));

        Assert.Contains(world.Session.TabsOfSpace(home.Id), t => t.Url == "https://example.com/plan");
        Assert.Empty(world.Session.MiniWindows);
    }

    [Fact]
    public async Task A_space_link_switches_and_an_allowed_command_runs()
    {
        var (world, _, home) = await WorldAsync();
        using var _w = world;

        Assert.True(await LifeboatLinks.RunAsync(LifeboatLinks.Parse("lifeboat://space/home", world.Session.Document).Link!, world.Session, world.Commands));
        Assert.Equal(home.Id, world.Session.ActiveSpaceId);
        Assert.True(await LifeboatLinks.RunAsync(LifeboatLinks.Parse("lifeboat://command/commandBar.open", world.Session.Document).Link!, world.Session, world.Commands));
        Assert.Equal("ShowCommandBar", world.Shell.Calls.Single());
        // A link built by hand that names a forbidden command is still refused when run.
        Assert.False(await LifeboatLinks.RunAsync(new LifeboatLink(LifeboatLinkKind.Command, CommandId: CommandIds.SidebarClear), world.Session, world.Commands));
    }
}

/// <summary>X5. Sidebar comforts that are logic: folder deletion, a collapsed folder's active item, wrap-around, compact mode, text size, docking.</summary>
public class X5_Sidebar_comforts
{
    [Fact]
    public async Task Deleting_a_folder_moves_its_contents_up_and_one_Undo_puts_the_folder_back_around_them()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var before = world.AddPin(work, "Before", "https://a.example.com/");
        var folder = world.AddFolder(work, "Reading");
        var one = world.AddPin(work, "One", "https://b.example.com/", folder.Id);
        var two = world.AddPin(work, "Two", "https://c.example.com/", folder.Id);
        var after = world.AddPin(work, "After", "https://d.example.com/");

        var undo = world.Session.DeleteItem(folder.Id);

        Assert.Null(world.Session.Document.Item(folder.Id));
        Assert.Equal(["Before", "One", "Two", "After"], world.Session.BuildSidebar(work.Id).Pinned.Select(p => p.Title));
        Assert.True(await world.Session.Undo.UndoAsync(undo.Id));
        var tree = world.Session.BuildSidebar(work.Id).Pinned;
        Assert.Equal(["Before", "Reading", "After"], tree.Select(p => p.Title));
        Assert.Equal(["One", "Two"], tree[1].Children.Select(c => c.Title));
        Assert.Equal([before.Id, folder.Id, after.Id], tree.Select(p => p.Id));
        Assert.Equal([one.Id, two.Id], tree[1].Children.Select(c => c.Id));
    }

    [Fact]
    public async Task Delete_folder_and_its_items_is_one_action_that_one_Undo_restores_and_it_closes_no_tab()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var folder = world.AddFolder(work, "Reading");
        var inner = world.AddFolder(work, "Deeper", folder.Id);
        world.AddPin(work, "One", "https://b.example.com/", folder.Id);
        world.AddPin(work, "Two", "https://c.example.com/", inner.Id);
        var one = world.Session.Document.Items.Single(i => i.Title == "One");
        await world.Session.OpenItemAsync(one.Id);
        var tabs = chrome.State.Windows.Sum(w => w.Tabs.Count);

        var undo = world.Session.DeleteFolderAndItems(folder.Id);

        Assert.Equal("“Reading” and its 3 items deleted", undo.Label);
        Assert.DoesNotContain(world.Session.Document.Items, i => i.SpaceId == work.Id);
        Assert.Equal(tabs, chrome.State.Windows.Sum(w => w.Tabs.Count));
        Assert.True(await world.Session.Undo.UndoAsync(undo.Id));
        Assert.Equal(4, world.Session.Document.Items.Count(i => i.SpaceId == work.Id));
        Assert.Equal([inner.Id, one.Id], world.Session.BuildSidebar(work.Id).Pinned.Single().Children.Select(c => c.Id));
    }

    [Fact]
    public async Task A_collapsed_folder_still_shows_the_item_whose_tab_is_active()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var folder = world.AddFolder(work, "Reading");
        world.AddPin(work, "Quiet", "https://quiet.example.com/", folder.Id);
        var showing = world.AddPin(work, "Showing", "https://showing.example.com/", folder.Id);
        world.Session.Edit(e => ItemEditing.SetCollapsed(e, folder.Id, true));
        await world.Session.OpenItemAsync(showing.Id);

        var rows = world.Session.BuildSidebar(work.Id).Pinned.Single().VisibleRows().ToList();

        Assert.Equal([folder.Id, showing.Id], rows.Select(r => r.Id));
        Assert.True(rows[1].IsActive);
        Assert.Equal(1, rows[1].Depth);
    }

    [Theory]
    [InlineData(true, "Work")]
    [InlineData(false, "Play")]
    public async Task Going_past_the_last_Space_comes_round_to_the_first_only_when_the_option_is_on(bool wrap, string expected)
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var play = world.AddSpace("Play", "edge");
        world.Session.UpdateSettings(s => s.SpaceWrapAround = wrap);
        await world.Session.ActivateSpaceAsync(play.Id);

        await world.Commands.RunAsync(CommandIds.SpaceNext);

        Assert.Equal(expected, world.Session.ActiveSpace!.Name);
    }

    [Fact]
    public async Task Compact_mode_text_size_and_the_dock_buttons_are_settings_every_product_shares()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        Assert.True(world.Session.Document.Settings.SpaceWrapAround);
        Assert.False(world.Session.Document.Settings.SidebarEdgeReveal);
        Assert.True(world.Session.Document.Settings.FolderHoverPreview);

        Assert.True(await world.Commands.RunAsync(CommandIds.SidebarToggleCompact));
        Assert.True(world.Session.Document.Settings.CompactSidebar);
        Assert.True(await world.Commands.RunAsync(CommandIds.SidebarToggleCompact));
        Assert.False(world.Session.Document.Settings.CompactSidebar);

        world.Session.UpdateSettings(s => s.SidebarTextSize = "large");
        Assert.Equal(("large", 1.15), (world.Session.Document.Settings.SidebarTextSize, world.Session.Document.Settings.SidebarTextScale));
        world.Session.UpdateSettings(s => s.Raw["sidebarTextSize"] = "enormous"); // From a newer product: read as the default.
        Assert.Equal("medium", world.Session.Document.Settings.SidebarTextSize);

        foreach (var (command, mode) in new[] { (CommandIds.SidebarDockLeft, "dockedLeft"), (CommandIds.SidebarDockRight, "dockedRight"), (CommandIds.SidebarFloat, "floating") })
        {
            Assert.True(await world.Commands.RunAsync(command));
            Assert.Equal(mode, world.Session.Document.Settings.SidebarMode);
        }
    }
}

/// <summary>X6. Typing mistakes and whole-phrase commands in the command bar.</summary>
public class X6_Command_bar
{
    [Theory]
    [InlineData("calender", true)]  // one letter wrong
    [InlineData("calndar", false)]  // one letter missing: still a subsequence, so an ordinary match
    [InlineData("callendar", true)] // one letter too many
    [InlineData("claendar", true)]  // two neighbours swapped
    public void One_mistake_in_a_word_of_four_letters_or_more_still_matches_at_a_word_start(string typed, bool forgiven)
    {
        var (score, near) = Fuzzy.Match([typed], typed, "team calendar", "https://cal.example.com/");
        Assert.True(score > 0);
        Assert.Equal(forgiven, near);
    }

    [Theory]
    [InlineData("cxlx")]       // two mistakes
    [InlineData("czl")]        // three letters: no mistake is forgiven
    [InlineData("alendxr")]    // not at a word start
    public void More_than_one_mistake_a_short_word_or_a_mid_word_match_does_not_match(string typed) =>
        Assert.Equal(0, Fuzzy.Match([typed], typed, "team calendar", "https://cal.example.com/").Score);

    [Fact]
    public async Task A_misspelt_match_ranks_below_every_exact_match_and_can_be_switched_off()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Budget calendar", "https://budget.example.com/"), ("Candle shop", "https://shop.example.com/c")]);

        var rows = world.CommandBar.Query("calandar").Where(r => r.Kind == CommandBarResultKind.Tab).ToList();
        Assert.Equal(["Budget calendar"], rows.Select(r => r.Title)); // One letter off "calendar"; "candle" is further.
        Assert.True(rows[0].IsNearMatch);

        rows = world.CommandBar.Query("calend").Where(r => r.Kind == CommandBarResultKind.Tab).ToList();
        Assert.False(rows[0].IsNearMatch);

        chrome.SimOpenWindow([("Calendar", "https://cal.example.com/"), ("Calandar typo page", "https://typo.example.com/")]);
        rows = world.CommandBar.Query("calandar").Where(r => r.Kind == CommandBarResultKind.Tab).ToList();
        Assert.Equal("Calandar typo page", rows[0].Title); // The exact one first...
        Assert.All(rows.Skip(1), r => Assert.True(r.IsNearMatch)); // ...then every forgiven one.

        world.Session.UpdateSettings(s => s.CommandBarTypos = false);
        Assert.Equal(["Calandar typo page"], world.CommandBar.Query("calandar").Where(r => r.Kind == CommandBarResultKind.Tab).Select(r => r.Title));
    }

    [Theory]
    [InlineData("Open the archive", true)]
    [InlineData("  open THE archive ", true)]
    [InlineData("Recent tabs", true)]          // an alias
    [InlineData("open the arch", false)]       // partial
    [InlineData("open the archvie", false)]    // misspelt
    public async Task Return_runs_an_action_only_when_the_whole_phrase_is_its_name_or_alias(string typed, bool runs)
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/")]);

        var rows = world.CommandBar.Query(typed);
        var at = CommandBarEngine.DefaultSelection(rows);

        if (runs)
        {
            Assert.True(rows[at] is { Kind: CommandBarResultKind.Action, IsWholeMatch: true });
        }
        else
        {
            Assert.Contains(rows, r => r.Kind == CommandBarResultKind.Action); // It is offered...
            Assert.True(at < 0 || rows[at].Kind != CommandBarResultKind.Action); // ...but Return does not run it.
        }
    }

    [Fact]
    public async Task Forgiving_mistakes_stays_inside_50_ms_with_500_tabs_and_10000_archive_entries()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        for (var w = 0; w < 10; w++)
            chrome.SimOpenWindow(Enumerable.Range(0, 50).Select(i => ($"Quarterly planning document {w}-{i}", $"https://docs.example.com/{w}/{i}")));
        world.Archive.AddRange(Enumerable.Range(0, 10_000).Select(i => new ArchiveEntry
        {
            Id = LifeboatJson.NewId(), Title = $"Meeting notes number {i}", Url = $"https://notes.example.com/{i}", ClosedAt = world.Clock.GetUtcNow(), Reason = ArchiveReason.Auto,
        }));
        world.CommandBar.Query("warm up");

        var times = new List<double>();
        foreach (var query in new[] { "quartelry plnaning", "meetinf", "docuemnt zzzz", "nots numbr", "planing", "xylophone"})
        {
            var watch = Stopwatch.StartNew();
            world.CommandBar.Query(query);
            times.Add(watch.Elapsed.TotalMilliseconds);
        }
        times.Sort();
        Assert.True(times[times.Count / 2] < 50, $"Median {times[times.Count / 2]:F1} ms ({string.Join(", ", times.Select(t => t.ToString("F1")))})");
        Assert.Contains(world.CommandBar.Query("meetinf"), r => r.Kind == CommandBarResultKind.ArchiveEntry && r.IsNearMatch);
    }
}

/// <summary>X7. Auto-archive details: wall-clock idle time, audio, split pairs.</summary>
public class X7_Auto_archive_details
{
    [Fact]
    public async Task The_idle_clock_keeps_running_while_Lifeboat_and_the_browser_are_quit()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        chrome.SimOpenWindow([("Old article", "https://news.example.com/old"), ("Showing", "https://docs.example.com/")], active: 1);

        world.Clock.Advance(TimeSpan.FromHours(5));
        chrome.SimQuit();
        world.Session.Dispose();
        world.Clock.Advance(TimeSpan.FromHours(5)); // Both quit: the clock does not stop.
        await world.RestartAsync();
        chrome.SimLaunch();
        chrome.SimOpenWindow([("Old article", "https://news.example.com/old"), ("Showing", "https://docs.example.com/")], active: 1); // The browser restores its session.
        await world.Session.RefreshAsync();

        world.Clock.Advance(TimeSpan.FromHours(2) - TimeSpan.FromMinutes(1));
        Assert.Equal(0, await world.Session.RunArchiveCheckAsync());
        world.Clock.Advance(TimeSpan.FromMinutes(1));
        Assert.Equal(1, await world.Session.RunArchiveCheckAsync());
        Assert.Equal("https://news.example.com/old", world.Archive.All().Single().Url);
    }

    [Fact]
    public async Task A_tab_playing_audio_is_never_auto_archived_and_is_once_it_stops()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        var window = chrome.SimOpenWindow([("Showing", "https://docs.example.com/")]);
        var playing = chrome.SimOpenTab(window.Ref, "Radio", "https://radio.example.com/", activate: false, hints: new TabHints { Audible = true })!.Value;
        chrome.SimOpenTab(window.Ref, "Quiet", "https://quiet.example.com/", activate: false);

        world.Clock.Advance(TimeSpan.FromHours(13));
        Assert.Equal(1, await world.Session.RunArchiveCheckAsync());
        Assert.Equal("https://quiet.example.com/", world.Archive.All().Single().Url);
        Assert.NotNull(world.Session.Tab(playing));
    }

    [Fact]
    public async Task Audio_reported_by_a_paired_extension_keeps_its_tab_open()
    {
        await using var paired = new PairedWorld();
        var world = paired.World;
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        var extension = await paired.PairedExtensionAsync();
        var window = extension.AddWindow(1, (10, "Radio", "https://radio.example.com/"), (11, "Quiet", "https://quiet.example.com/"), (12, "Showing", "https://docs.example.com/"));
        window["tabs"]![0]!["audible"] = true;
        await extension.SendSnapshotAsync();
        await Wait.UntilAsync(() => world.Session.Tabs.Count == 3, "the three tabs");

        world.Clock.Advance(TimeSpan.FromHours(13));
        Assert.Equal(1, await world.Session.RunArchiveCheckAsync());
        Assert.Equal("https://quiet.example.com/", world.Archive.All().Single().Url);
    }

    [Fact]
    public async Task A_split_pair_is_archived_together_or_not_at_all()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        var window = chrome.SimOpenWindow([("Showing", "https://docs.example.com/")]);
        // The fake numbers tabs t1, t2, ... in order: the next two are t2 and t3.
        var left = chrome.SimOpenTab(window.Ref, "Left", "https://left.example.com/", activate: false, hints: new TabHints { SplitWith = "t3" })!.Value;
        var right = chrome.SimOpenTab(window.Ref, "Right", "https://right.example.com/", activate: false, hints: new TabHints { SplitWith = left.Id })!.Value;
        Assert.Equal("t3", right.Id);

        world.Clock.Advance(TimeSpan.FromHours(8));
        chrome.SimActivateTab(right); // The user looks at one half...
        chrome.SimActivateTab(window.Tabs[0].Ref);
        world.Clock.Advance(TimeSpan.FromHours(5));
        Assert.Equal(0, await world.Session.RunArchiveCheckAsync()); // ...so neither half goes.

        world.Clock.Advance(TimeSpan.FromHours(8));
        Assert.Equal(2, await world.Session.RunArchiveCheckAsync());
        var entries = world.Archive.All().Select(e => e.Url).ToList();
        Assert.Equal(2, entries.Count);
        Assert.Contains("https://left.example.com/", entries);
        Assert.Contains("https://right.example.com/", entries);
    }
}

/// <summary>X8. Routing details: the fallback is for outside links only, and hosts are normalised on save.</summary>
public class X8_Routing_details
{
    [Theory]
    [InlineData("https://www.Example.com/x", "example.com")]
    [InlineData("example.com", "example.com")]
    [InlineData("*.example.com", "example.com")]
    [InlineData("  EXAMPLE.com/  ", "example.com")]
    [InlineData("http://www.example.com", "example.com")]
    [InlineData("www.docs.Example.org/path?q=1", "docs.example.org")]
    public void A_host_typed_into_a_host_rule_is_stored_normalised(string typed, string stored)
    {
        Assert.Equal(stored, RuleEditing.NormalizeHost(typed));
        using var world = World.WithChromeAndEdge(out _, out _);
        var space = world.AddSpace("Work", "chrome");
        var isRule = world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, typed, null, DestinationKind.Space, space.Id));
        var endsRule = world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostEndsWith, typed, null, DestinationKind.Space, space.Id));
        Assert.Equal(stored, world.Session.Document.Rule(isRule.Id)!.MatchValue);
        Assert.Equal(stored, world.Session.Document.Rule(endsRule.Id)!.MatchValue);
    }

    [Fact]
    public void Other_match_types_keep_what_was_typed()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        var rule = world.Session.Edit(e => RuleEditing.Add(e, MatchType.Contains, "https://www.Example.com/x", null, DestinationKind.MiniWindow, null));
        Assert.Equal("https://www.Example.com/x", world.Session.Document.Rule(rule.Id)!.MatchValue);
    }

    [Fact]
    public async Task The_fallback_applies_to_links_from_other_apps_and_never_to_tabs_a_page_opens()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        world.Session.Edit(e => RuleEditing.Add(e, MatchType.HostIs, "tickets.example.com", null, DestinationKind.Space, home.Id));
        var calls = chrome.Calls.Count;

        // A page opens an address no rule matches: it stays where it opened, nothing else happens.
        Assert.Null(await world.Session.OpenLinkAsync("https://other.example.com/", null, LinkOrigin.Page));
        Assert.Equal(calls, chrome.Calls.Count);
        Assert.Empty(world.Session.MiniWindows);

        // A page opens one a rule matches: the rule moves it.
        var moved = await world.Session.OpenLinkAsync("https://tickets.example.com/1", null, LinkOrigin.Page);
        Assert.Equal((LinkPlace.Space, home.Id), (moved!.Place, moved.SpaceId));

        // The same unmatched address from another app takes the fallback: the mini window.
        var outside = await world.Session.OpenLinkAsync("https://other.example.com/", new SourceApp("Slack.exe", "Slack"), LinkOrigin.OtherApp);
        Assert.Equal(LinkPlace.MiniWindow, outside!.Place);
        Assert.NotEqual(work.Id, outside.SpaceId);
    }
}

/// <summary>X9. The additions drawn from PrismArc (ideas only).</summary>
public class X9_Recent_tabs_and_moving_within_a_Space
{
    [Fact]
    public async Task Recent_tabs_come_from_every_browser_and_Space_in_one_list_most_recent_first_without_mini_windows()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        world.AddSpace("Home", "edge");
        var c = chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/")]);
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome);
        chrome.SimActivateTab(c.Tabs[1].Ref);
        var e = edge.SimOpenWindow([("E", "https://e.example.com/")]);
        world.Session.NoteFrontmostBrowser(BrowserId.Edge);
        await world.Session.OpenMiniWindowAsync("https://mini.example.com/");

        var recent = world.Session.RecentTabs();

        Assert.Equal([e.Tabs[0].Ref, c.Tabs[1].Ref, c.Tabs[0].Ref], recent.Select(t => t.Ref));
        Assert.True(await world.Commands.RunAsync(CommandIds.TabShowRecent));
        Assert.Equal("ShowRecentTabs", world.Shell.Calls.Last());
    }

    [Fact]
    public async Task With_one_tab_or_the_feature_off_the_picker_is_not_shown()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("A", "https://a.example.com/")]);
        Assert.False(await world.Commands.RunAsync(CommandIds.TabShowRecent));
        chrome.SimOpenWindow([("B", "https://b.example.com/")]);
        world.Session.SetModuleEnabled(Modules.RecentTabs, false);
        Assert.False(await world.Commands.RunAsync(CommandIds.TabShowRecent));
        Assert.Empty(world.Shell.Calls);
    }

    [Fact]
    public async Task Next_and_previous_tab_walk_the_Space_in_sidebar_order_and_come_round()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var pin = world.AddPin(work, "Pinned", "https://pinned.example.com/");
        var window = chrome.SimOpenWindow([("First open", "https://one.example.com/"), ("Second open", "https://two.example.com/")]);
        await world.Session.OpenItemAsync(pin.Id);
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome);
        var pinTab = world.Session.TabOfItem(pin.Id)!.Ref;
        Assert.Equal(pinTab, world.Session.CurrentTab!.Ref);
        Assert.Equal([pinTab, window.Tabs[0].Ref, window.Tabs[1].Ref], world.Session.TabsInSidebarOrder(work.Id));

        Assert.True(await world.Commands.RunAsync(CommandIds.TabNextInSpace));
        Assert.Equal(window.Tabs[0].Ref, world.Session.CurrentTab!.Ref);
        Assert.True(await world.Commands.RunAsync(CommandIds.TabPreviousInSpace));
        Assert.True(await world.Commands.RunAsync(CommandIds.TabPreviousInSpace));
        Assert.Equal(window.Tabs[1].Ref, world.Session.CurrentTab!.Ref); // Round from the top to the bottom.
    }

    [Fact]
    public async Task One_toggle_pins_the_current_tab_and_unpins_it_and_leaves_a_favorite_alone()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Report", "https://report.example.com/")]);
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome);

        Assert.True(await world.Commands.RunAsync(CommandIds.TabTogglePin));
        var pin = world.Session.Document.Items.Single(i => i.Kind == ItemKind.Pin);
        Assert.Equal((work.Id, "https://report.example.com/"), (pin.SpaceId, pin.Url));
        Assert.True(await world.Commands.RunAsync(CommandIds.TabTogglePin));
        Assert.DoesNotContain(world.Session.Document.Items, i => i.Kind == ItemKind.Pin);
        Assert.NotNull(world.Session.CurrentTab); // Unpinning never closes the tab.

        world.Session.FavoriteTab(world.Session.CurrentTab!.Ref);
        Assert.False(await world.Commands.RunAsync(CommandIds.TabTogglePin));
        Assert.Single(world.Session.Document.Items, i => i.Kind == ItemKind.Favorite);
    }
}

public class X9_Several_tabs_and_Clear
{
    private static async Task<(World World, FakeBrowserDriver Chrome, Space Work, Space Home, WindowSnapshot Window)> WorldAsync(int tabs = 4)
    {
        var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        await world.Session.ActivateSpaceAsync(work.Id);
        var window = chrome.SimOpenWindow(Enumerable.Range(1, tabs).Select(i => ($"Page {i}", $"https://p{i}.example.com/")), active: tabs - 1);
        return (world, chrome, work, home, window);
    }

    [Fact]
    public async Task Pinning_several_tabs_keeps_their_order_and_one_Undo_unpins_the_lot()
    {
        var (world, _, work, _, window) = await WorldAsync();
        using var _w = world;
        var chosen = new[] { window.Tabs[2].Ref, window.Tabs[0].Ref }; // Not next to each other.

        var outcome = world.Session.PinTabs(chosen);

        Assert.Equal(2, outcome.Count);
        Assert.Equal(["Page 3", "Page 1"], world.Session.BuildSidebar(work.Id).Pinned.Select(p => p.Title));
        Assert.True(await world.Session.Undo.UndoAsync(outcome.Undo!.Id));
        Assert.Empty(world.Session.BuildSidebar(work.Id).Pinned);
        Assert.Equal(4, world.Session.TabsOfSpace(work.Id).Count);
    }

    [Fact]
    public async Task Moving_several_tabs_to_a_Space_and_one_Undo_moves_them_all_back()
    {
        var (world, _, work, home, window) = await WorldAsync();
        using var _w = world;

        var outcome = await world.Session.MoveTabsToSpaceAsync([window.Tabs[0].Ref, window.Tabs[1].Ref], home.Id);

        Assert.Equal(2, outcome.Count);
        Assert.Equal(["https://p1.example.com/", "https://p2.example.com/"], world.Session.TabsOfSpace(home.Id).Select(t => t.Url));
        Assert.Equal(2, world.Session.TabsOfSpace(work.Id).Count);
        Assert.True(await world.Session.Undo.UndoAsync(outcome.Undo!.Id));
        Assert.Empty(world.Session.TabsOfSpace(home.Id));
        Assert.Equal(4, world.Session.TabsOfSpace(work.Id).Count);
    }

    [Fact]
    public async Task Closing_several_tabs_archives_each_first_and_one_Undo_reopens_every_one()
    {
        var (world, chrome, work, _, window) = await WorldAsync();
        using var _w = world;

        var outcome = await world.Session.CloseTabsAsync([window.Tabs[0].Ref, window.Tabs[2].Ref]);

        Assert.Equal(2, outcome.Count);
        Assert.Equal(2, world.Archive.Count());
        Assert.Equal(["https://p2.example.com/", "https://p4.example.com/"], chrome.State.Windows.SelectMany(w => w.Tabs).Select(t => t.Url));
        Assert.True(await world.Session.Undo.UndoAsync(outcome.Undo!.Id));
        Assert.Equal(0, world.Archive.Count());
        Assert.Equal(["https://p1.example.com/", "https://p2.example.com/", "https://p3.example.com/", "https://p4.example.com/"],
            world.Session.TabsOfSpace(work.Id).Select(t => t.Url).Order());
    }

    [Fact]
    public async Task Clear_asks_first_naming_the_count_when_more_than_a_handful_would_close()
    {
        var (world, _, work, _, _) = await WorldAsync(tabs: 7);
        using var _w = world;

        Assert.Equal(6, world.Session.ClearCount());
        Assert.True(await world.Commands.RunAsync(CommandIds.SidebarClear));

        Assert.Equal($"PromptClear:{work.Id}:6", world.Shell.Calls.Single());
        Assert.Equal(7, world.Session.TabsOfSpace(work.Id).Count); // Nothing happened yet.
        Assert.StartsWith("Clear will archive and close 6 tabs in Work.", LifeboatSession.ClearQuestion(6, "Work"));
    }

    [Fact]
    public async Task Clear_of_a_handful_acts_at_once_and_its_Undo_reopens_every_tab_in_place()
    {
        var (world, _, work, _, _) = await WorldAsync(tabs: 5);
        using var _w = world;

        Assert.True(await world.Commands.RunAsync(CommandIds.SidebarClear));
        Assert.Empty(world.Shell.Calls);
        Assert.Single(world.Session.TabsOfSpace(work.Id));
        Assert.Equal(4, world.Archive.Count());

        Assert.True(await world.Commands.RunAsync(CommandIds.EditUndo));
        Assert.Equal(5, world.Session.TabsOfSpace(work.Id).Count);
        Assert.Equal(0, world.Archive.Count());
    }
}

public class X9_Handoff_tabs
{
    [Theory]
    [InlineData("https://zoom.us/j/123456789", true)]
    [InlineData("https://us02web.zoom.us/j/8812345678?pwd=abc", true)]
    [InlineData("https://zoom.us/j/123/", true)]
    [InlineData("https://zoom.us/j/abc", false)]
    [InlineData("https://zoom.us/meeting", false)]
    [InlineData("https://notzoom.us/j/123", false)]
    [InlineData("zoommtg://zoom.us/join?confno=1", false)]
    public void The_built_in_kind_is_a_Zoom_join_link(string address, bool handoff) =>
        Assert.Equal(handoff, Handoff.IsHandoffAddress(address));

    [Theory]
    [InlineData("https://www.Meet.example.com/join/*", "meet.example.com/join/*")]
    [InlineData("*.example.org", "example.org")]
    [InlineData("user:pw@launch.example.net/app", "launch.example.net/app")]
    [InlineData("*", null)]
    [InlineData("localhost", null)]
    [InlineData("", null)]
    public void A_pattern_the_user_adds_is_saved_clean_and_too_broad_ones_are_refused(string typed, string? saved) =>
        Assert.Equal(saved, Handoff.Clean(typed));

    [Fact]
    public void A_user_pattern_matches_its_host_and_subdomains_and_its_path()
    {
        Assert.True(Handoff.IsHandoffAddress("https://meet.example.com/join/42?x=1", ["meet.example.com/join/*"]));
        Assert.True(Handoff.IsHandoffAddress("https://eu.meet.example.com/join/42", ["meet.example.com/join/*"]));
        Assert.False(Handoff.IsHandoffAddress("https://meet.example.com/home", ["meet.example.com/join/*"]));
        Assert.True(Handoff.IsHandoffAddress("https://launch.example.net/anything", ["launch.example.net"]));
    }

    [Fact]
    public async Task When_on_a_hand_off_tab_is_archived_and_closed_60_seconds_after_it_opens_and_not_before()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var window = chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        chrome.SimOpenTab(window.Ref, "Launching", "https://zoom.us/j/123456789", activate: false);

        world.Clock.Advance(TimeSpan.FromMinutes(5));
        Assert.Equal(0, (await world.Session.RunMaintenanceAsync()).TabsArchived); // Off by default.

        world.Session.UpdateSettings(s => s.CloseHandoffTabs = true);
        await world.Session.RefreshAsync();
        world.Clock.Advance(TimeSpan.FromSeconds(59));
        Assert.Equal(0, await world.Session.RunHandoffCheckAsync());
        world.Clock.Advance(TimeSpan.FromSeconds(1));
        Assert.Equal(1, await world.Session.RunHandoffCheckAsync());

        var entry = world.Archive.All().Single();
        Assert.Equal(("https://zoom.us/j/123456789", ArchiveReason.Auto), (entry.Url, entry.Reason));
        Assert.Single(chrome.State.Windows.SelectMany(w => w.Tabs));
    }

    [Fact]
    public async Task A_pinned_hand_off_page_and_the_only_tab_of_a_window_are_left_alone()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        world.Session.UpdateSettings(s => { s.CloseHandoffTabs = true; s.HandoffPatterns = ["meet.example.com/join/*"]; });
        var pin = world.AddPin(work, "Standup", "https://zoom.us/j/555");
        await world.Session.OpenItemAsync(pin.Id);
        chrome.SimOpenWindow([("Alone", "https://meet.example.com/join/1")]);
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/"), ("Join", "https://meet.example.com/join/2")]);
        await world.Session.RefreshAsync();

        world.Clock.Advance(TimeSpan.FromMinutes(2));
        Assert.Equal(1, await world.Session.RunHandoffCheckAsync());
        Assert.Equal("https://meet.example.com/join/2", world.Archive.All().Single().Url);
        Assert.NotNull(world.Session.TabOfItem(pin.Id));
    }
}

public class X9_First_run_guide
{
    [Fact]
    public async Task The_guide_ticks_itself_off_can_be_dismissed_and_reopened_and_remembers_across_restarts()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var guide = world.Session.FirstRunGuide;
        Assert.Equal([GuideStep.MakeSpace, GuideStep.PinTab, GuideStep.OpenCommandBar, GuideStep.ImportFromArc], guide.Lines.Select(l => l.Step));
        Assert.Equal((0, true), (guide.Done, guide.IsVisible));

        var work = world.AddSpace("Work", "chrome");
        world.AddPin(work, "Docs", "https://docs.example.com/");
        world.Session.NoteGuideStep(GuideStep.OpenCommandBar);
        Assert.Equal("3 of 4 done", world.Session.FirstRunGuide.Summary);

        world.Session.DismissGuide();
        Assert.False(world.Session.FirstRunGuide.IsVisible);
        await world.RestartAsync();
        Assert.False(world.Session.FirstRunGuide.IsVisible);
        Assert.Equal(3, world.Session.FirstRunGuide.Done);

        Assert.True(await world.Commands.RunAsync(CommandIds.HelpGuide));
        Assert.True(world.Session.FirstRunGuide.IsVisible);
        Assert.Equal("ShowGuide", world.Shell.Calls.Last());

        // A step once done stays done, even when what ticked it is gone.
        world.Session.Edit(e => SpaceEditing.Delete(e, work.Id));
        world.Session.NoteGuideStep(GuideStep.MakeSpace);
        Assert.True(world.Session.FirstRunGuide.Lines[0].IsDone);
    }

    [Fact]
    public async Task Without_Arc_import_the_guide_has_three_steps_and_switched_off_it_is_hidden()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        world.Session.SetModuleEnabled(Modules.ArcImport, false);
        Assert.Equal(3, world.Session.FirstRunGuide.Lines.Count);
        world.Session.SetModuleEnabled(Modules.Guide, false);
        Assert.False(world.Session.FirstRunGuide.IsVisible);
        Assert.False(world.Commands.IsAvailable(CommandIds.HelpGuide));
    }
}

public class X9_Diagnostics_log
{
    private const string SecretAddress = "https://private.example.com/account?token=s3cr3t";
    private const string SecretTitle = "Quarterly salaries for the board";

    [Fact]
    public void The_log_holds_no_address_and_no_title_whatever_it_is_given()
    {
        using var directory = new TempDirectory();
        var clock = new ManualClock();
        var log = new DiagnosticsLog(directory.Path, clock, CommandRegistry.Catalog.Select(c => c.Id), maxBytes: 4096, keep: 3);

        for (var i = 0; i < 300; i++)
        {
            log.Write(DiagnosticEvent.CommandRan, new DiagnosticFacts(Command: CommandIds.TabCopyUrl, Ok: true, Milliseconds: i));
            log.Write(DiagnosticEvent.CommandRan, new DiagnosticFacts(Command: SecretAddress)); // Not a command id: written as "other".
            log.Write(DiagnosticEvent.LinkOpened, new DiagnosticFacts(Browser: new BrowserId(SecretTitle), Code: LinkPlace.MiniWindow));
            log.WriteFailure(new DriverException(DriverErrorKind.TabNotFound, $"{SecretTitle} at {SecretAddress} is gone"), withStack: true);
            log.WriteFailure(new InvalidOperationException(SecretAddress, new IOException(SecretTitle)));
            clock.Advance(TimeSpan.FromSeconds(1));
        }

        Assert.Equal(3, log.Files.Count);
        foreach (var file in log.Files)
        {
            var text = File.ReadAllText(file);
            Assert.True(new FileInfo(file).Length <= 4096);
            Assert.DoesNotContain("private.example.com", text);
            Assert.DoesNotContain("s3cr3t", text);
            Assert.DoesNotContain("Quarterly", text);
            Assert.DoesNotContain("://", text);
            // Every line is a time stamp, an event name and key=value facts drawn from closed lists, or a stack frame.
            foreach (var line in text.Split('\n', StringSplitOptions.RemoveEmptyEntries))
                Assert.Matches(@"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z [A-Za-z]+( [a-z]+=[A-Za-z0-9.>\-]+)*|    at [A-Za-z0-9_.<>`+|\-\[\],]+)$", line);
        }
        Assert.Contains("command=tab.copyUrl", File.ReadAllText(log.Path));
        Assert.Contains("command=other", File.ReadAllText(log.Path));
        Assert.Contains("browser=other", File.ReadAllText(log.Path));
        Assert.Contains("code=TabNotFound type=DriverException", File.ReadAllText(log.Path));
        Assert.Contains("type=InvalidOperationException>IOException", File.ReadAllText(log.Path));
    }

    [Fact]
    public void A_switched_off_log_writes_nothing_and_a_log_that_cannot_write_never_throws()
    {
        using var directory = new TempDirectory();
        var log = new DiagnosticsLog(directory.Path) { IsEnabled = false };
        log.Write(DiagnosticEvent.AppStarted);
        Assert.Empty(log.Files);

        File.WriteAllText(directory.File("blocker"), "a file where the folder should be");
        var broken = new DiagnosticsLog(Path.Combine(directory.File("blocker"), "inside"));
        broken.Write(DiagnosticEvent.AppStarted);
        broken.WriteFailure(new IOException("x"));
        Assert.Empty(broken.Files);
    }

    [Fact]
    public async Task Every_command_run_is_reported_by_id_for_the_log_to_record()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var ran = new List<(string, bool)>();
        world.Commands.Ran += (id, ok) => ran.Add((id, ok));
        await world.Commands.RunAsync(CommandIds.ArchiveOpen);
        await world.Commands.RunAsync(CommandIds.TabCopyUrl); // No current tab: did nothing.
        Assert.Equal([(CommandIds.ArchiveOpen, true), (CommandIds.TabCopyUrl, false)], ran);
    }
}

public class X9_Browser_sources_and_pairing_loose_ends
{
    [Fact]
    public async Task Bookmarks_and_history_are_off_until_turned_on_then_come_from_the_paired_extension_after_the_archive_and_are_never_stored()
    {
        await using var paired = new PairedWorld();
        var world = paired.World;
        world.AddSpace("Work", "chrome");
        var extension = await paired.PairedExtensionAsync();
        extension.Bookmarks = [("Team handbook", "https://handbook.example.com/"), ("Handbook open already", "https://open.example.com/")];
        extension.History = [("Handbook draft", "https://drafts.example.com/handbook"), ("Not a page", "chrome://settings")];
        extension.AddWindow(1, (10, "Open", "https://open.example.com/"));
        await extension.SendSnapshotAsync();
        await Wait.UntilAsync(() => world.Session.Tabs.Count == 1, "the open tab");
        world.Archive.Add(new ArchiveEntry { Id = LifeboatJson.NewId(), Title = "Handbook (old)", Url = "https://old.example.com/handbook", ClosedAt = world.Clock.GetUtcNow(), Reason = ArchiveReason.Manual });

        Assert.False(world.CommandBar.HasBrowserSources);
        Assert.Empty(await world.CommandBar.QueryBrowserSourcesAsync("handbook"));
        Assert.DoesNotContain(extension.Commands, c => c.Name is CommandNames.BookmarksSearch or CommandNames.HistorySearch);

        world.Session.UpdateSettings(s => { s.BookmarksInCommandBar = true; s.HistoryInCommandBar = true; });
        Assert.True(world.CommandBar.HasBrowserSources);
        var sources = await world.CommandBar.QueryBrowserSourcesAsync("handbook");

        Assert.Equal([(CommandBarSection.Bookmarks, "https://handbook.example.com/"), (CommandBarSection.History, "https://drafts.example.com/handbook")],
            sources.Select(r => (r.Section, r.Url!)));
        var rows = CommandBarEngine.WithSources(world.CommandBar.Query("handbook"), sources);
        var sections = rows.Select(r => r.Section).Distinct().ToList();
        Assert.True(sections.IndexOf(CommandBarSection.Archive) < sections.IndexOf(CommandBarSection.Bookmarks));
        Assert.True(sections.IndexOf(CommandBarSection.History) < sections.IndexOf(CommandBarSection.Open));
        var stored = File.ReadAllText(world.Store.DocumentPath);
        Assert.DoesNotContain("handbook.example.com", stored);
        Assert.DoesNotContain("drafts.example.com", stored);
    }

    [Fact]
    public async Task A_source_the_extension_has_not_been_given_access_to_contributes_nothing()
    {
        await using var paired = new PairedWorld();
        var world = paired.World;
        world.AddSpace("Work", "chrome");
        var extension = await paired.PairedExtensionAsync();
        extension.Bookmarks = [("Team handbook", "https://handbook.example.com/")];
        extension.History = null; // Answers "unsupported".
        world.Session.UpdateSettings(s => { s.BookmarksInCommandBar = true; s.HistoryInCommandBar = true; });

        var sources = await world.CommandBar.QueryBrowserSourcesAsync("handbook");

        Assert.Equal([CommandBarResultKind.Bookmark], sources.Select(s => s.Kind));
        Assert.Contains(extension.Commands, c => c.Name == CommandNames.HistorySearch && c.Args["limit"]!.GetValue<int>() == CommandBarEngine.DefaultSourceLimit);
    }

    [Fact]
    public async Task An_unknown_message_with_an_id_is_answered_unknown_after_pairing_and_without_an_id_it_is_ignored()
    {
        await using var paired = new PairedWorld();
        var extension = await paired.PairedExtensionAsync();

        await extension.SendAsync("no.such.type", new JsonObject(), id: "u1");
        await extension.SendAsync("no.such.either", new JsonObject());
        var result = await extension.WaitForAsync(MessageTypes.Result);

        Assert.Equal((false, PairingErrors.Unknown, "u1"), (result.Payload!["ok"]!.GetValue<bool>(), result.Payload["error"]!.GetValue<string>(), result.ReplyTo));
        await Task.Delay(100);
        Assert.Single(extension.Of(MessageTypes.Result));
        Assert.True(paired.Server.IsPaired(BrowserId.Chrome));
    }

    [Fact]
    public async Task A_hello_without_a_known_token_on_a_paired_connection_is_a_fresh_pairing_request_and_asks_the_user_again()
    {
        await using var paired = new PairedWorld();
        var extension = await paired.PairedExtensionAsync();
        Assert.Single(paired.Confirmation.Asked);

        extension.Token = null;
        await extension.HelloAsync();
        await extension.WaitForAsync(MessageTypes.PairConfirmed, count: 2);

        Assert.Equal(2, paired.Confirmation.Asked.Count);
        Assert.Equal([false, false], extension.Of(MessageTypes.Welcome).Select(w => w.Payload!["paired"]!.GetValue<bool>()));
    }

    [Theory]
    [InlineData(PairingErrors.NotFound, DriverErrorKind.TabNotFound)]
    [InlineData(PairingErrors.Denied, DriverErrorKind.AccessDenied)]
    [InlineData(PairingErrors.Unsupported, DriverErrorKind.Unsupported)]
    [InlineData(PairingErrors.Unknown, DriverErrorKind.Unsupported)]
    [InlineData(PairingErrors.Version, DriverErrorKind.Unsupported)]
    [InlineData(PairingErrors.Failed, DriverErrorKind.Failed)]
    [InlineData("something new", DriverErrorKind.Failed)]
    public void The_error_strings_a_receiver_may_rely_on_each_mean_one_thing(string error, DriverErrorKind kind) =>
        Assert.Equal(kind, PairingErrors.ToException(error).Kind);

    [Fact]
    public void Settings_merge_key_by_key_the_later_change_winning_by_settingsUpdatedAt_and_a_missing_key_counting_as_oldest()
    {
        var t1 = new DateTimeOffset(2026, 12, 1, 9, 0, 0, TimeSpan.Zero);
        var t2 = t1.AddHours(1);
        var mine = new Settings();
        mine.CompactSidebar = true; mine.StampUpdated("compactSidebar", t2);
        mine.SidebarTextSize = "large"; mine.StampUpdated("sidebarTextSize", t1);
        mine.SetShortcut(CommandIds.TabPin, "Ctrl+Alt+K"); mine.StampUpdated("shortcuts." + CommandIds.TabPin, t1);
        mine.SetModuleEnabled(Modules.Boosts, false); mine.StampUpdated("modules." + Modules.Boosts, t2);
        mine.SpaceWrapAround = false; // Changed here, never stamped: oldest.

        var theirs = new Settings();
        theirs.CompactSidebar = false; theirs.StampUpdated("compactSidebar", t1);
        theirs.SidebarTextSize = "small"; theirs.StampUpdated("sidebarTextSize", t2);
        theirs.SetShortcut(CommandIds.TabPin, "Ctrl+Alt+P"); theirs.StampUpdated("shortcuts." + CommandIds.TabPin, t2);
        theirs.SetModuleEnabled(Modules.Boosts, true); theirs.StampUpdated("modules." + Modules.Boosts, t1);
        theirs.SpaceWrapAround = true; theirs.StampUpdated("spaceWrapAround", t1);

        Assert.True(mine.MergeFrom(theirs));

        Assert.True(mine.CompactSidebar);                                      // mine later
        Assert.Equal("small", mine.SidebarTextSize);                           // theirs later
        Assert.Equal("Ctrl+Alt+P", mine.Shortcuts[CommandIds.TabPin]);         // per entry of shortcuts
        Assert.False(mine.IsModuleEnabled(Modules.Boosts));                    // per entry of modules
        Assert.True(mine.SpaceWrapAround);                                     // a stamped change beats an unstamped one
        Assert.Equal(t2, mine.SettingsUpdatedAt["sidebarTextSize"]);
    }
}
