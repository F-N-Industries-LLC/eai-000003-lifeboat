using System.Diagnostics;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;

namespace Lifeboat.Tests;

public class ShortcutModelTests
{
    [Theory]
    [InlineData("Ctrl+Alt+K", "Ctrl+Alt+K", "Ctrl + Alt + K")]
    [InlineData("alt+ctrl+k", "Ctrl+Alt+K", "Ctrl + Alt + K")]
    [InlineData("Shift+Control+Option+F5", "Ctrl+Alt+Shift+F5", "Ctrl + Alt + Shift + F5")]
    [InlineData("Cmd+Shift+C", "Shift+Cmd+C", "Ctrl + Shift + C")]
    [InlineData("Ctrl++", "Ctrl++", "Ctrl + +")]
    [InlineData("Ctrl+Alt+Space", "Ctrl+Alt+Space", "Ctrl + Alt + Space")]
    [InlineData("Ctrl+Alt+]", "Ctrl+Alt+]", "Ctrl + Alt + ]")]
    [InlineData("Ctrl+Escape", "Ctrl+Escape", "Ctrl + Esc")]
    public void A_shortcut_is_read_from_its_stored_form_and_shown_the_Windows_way(string stored, string canonical, string shown)
    {
        var shortcut = Shortcut.Parse(stored);
        Assert.NotNull(shortcut);
        Assert.Equal(canonical, shortcut.Value.ToString());
        Assert.Equal(shown, shortcut.Value.DisplayText);
        Assert.Equal(shortcut, Shortcut.Parse(canonical));
    }

    [Theory]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData(null)]
    [InlineData("Ctrl+Alt")]
    [InlineData("Ctrl+Hyper+K")]
    [InlineData("Ctrl+K+J")]
    public void Text_that_is_not_a_shortcut_is_not_read_as_one(string? stored) => Assert.Null(Shortcut.Parse(stored));

    [Fact]
    public void Cmd_in_a_file_from_a_Mac_is_read_as_Ctrl_on_Windows()
    {
        Assert.Equal(Shortcut.Parse("Ctrl+Shift+C"), Shortcut.Parse("Cmd+Shift+C")!.Value.ForWindows());
        Assert.Equal(Shortcut.Parse("Ctrl+T"), Shortcut.Parse("Cmd+Ctrl+T")!.Value.ForWindows());
    }

    [Fact]
    public void A_global_hotkey_needs_a_modifier_other_than_Shift_and_must_not_be_one_Windows_keeps()
    {
        Assert.True(Shortcut.Parse("Ctrl+Alt+K")!.Value.IsUsableGlobally);
        Assert.True(Shortcut.Parse("Alt+F1")!.Value.IsUsableGlobally);
        Assert.False(Shortcut.Parse("K")!.Value.IsUsableGlobally);
        Assert.False(Shortcut.Parse("Shift+K")!.Value.IsUsableGlobally);
        Assert.False(Shortcut.Parse("Ctrl+Alt+ForwardDelete")!.Value.IsUsableGlobally);
        Assert.False(Shortcut.Parse("Alt+Tab")!.Value.IsUsableGlobally);
        Assert.False(Shortcut.Parse("Alt+F4")!.Value.IsUsableGlobally);
        Assert.False(Shortcut.Parse("Ctrl+Shift+Escape")!.Value.IsUsableGlobally);
        Assert.True(Shortcut.Parse("Alt+Tab")!.Value.IsReservedByWindows);
    }

    [Fact]
    public void Every_command_with_a_default_shortcut_has_one_that_is_usable_and_no_two_defaults_collide()
    {
        using var world = new World();
        var table = world.Commands.Shortcuts;
        Assert.Empty(table.Conflicts);
        var bound = table.Bindings.Where(b => b.Shortcut is not null).ToList();
        Assert.True(bound.Count >= 20, bound.Count.ToString());
        Assert.All(bound, b => Assert.True(b.Shortcut!.Value.IsUsableGlobally, b.Command.Id));
        Assert.All(bound, b => Assert.True(b.IsDefault));
        Assert.Equal(bound.Count, bound.Select(b => b.Shortcut!.Value).Distinct().Count());
        Assert.Equal("Ctrl+Alt+Space", table.For(CommandIds.CommandBarOpen)!.Value.ToString());
        Assert.Equal("Ctrl+Alt+3", table.For(CommandIds.SpaceSwitchNumber(3))!.Value.ToString());
        Assert.Equal(CommandIds.CommandBarOpen, table.CommandFor(Shortcut.Parse("Ctrl+Alt+Space")!.Value));
    }

    [Fact]
    public void A_shortcut_can_be_changed_unbound_and_reset_and_the_change_is_stored_in_settings()
    {
        using var world = new World();
        var k = Shortcut.Parse("Ctrl+Alt+K")!.Value;

        Assert.Empty(world.Commands.SetShortcut(CommandIds.CommandBarOpen, k));
        Assert.Equal("Ctrl+Alt+K", world.Session.Document.Settings.Shortcuts[CommandIds.CommandBarOpen]);
        Assert.Equal(k, world.Commands.Shortcuts.For(CommandIds.CommandBarOpen));
        Assert.False(world.Commands.Shortcuts.Binding(CommandIds.CommandBarOpen)!.IsDefault);
        Assert.Null(world.Commands.Shortcuts.CommandFor(Shortcut.Parse("Ctrl+Alt+Space")!.Value));

        world.Commands.SetShortcut(CommandIds.CommandBarOpen, null, unbind: true);
        Assert.Equal("", world.Session.Document.Settings.Shortcuts[CommandIds.CommandBarOpen]);
        Assert.Null(world.Commands.Shortcuts.For(CommandIds.CommandBarOpen));

        world.Commands.SetShortcut(CommandIds.CommandBarOpen, null); // Back to the default.
        Assert.False(world.Session.Document.Settings.Shortcuts.ContainsKey(CommandIds.CommandBarOpen));
        Assert.Equal("Ctrl+Alt+Space", world.Commands.Shortcuts.For(CommandIds.CommandBarOpen)!.Value.ToString());
    }

    [Fact]
    public void Two_commands_on_one_shortcut_are_reported_as_a_conflict_and_the_key_is_registered_once()
    {
        using var world = new World();
        var taken = world.Commands.Shortcuts.For(CommandIds.SidebarToggle)!.Value;
        Assert.Equal([CommandIds.SidebarToggle], world.Commands.Shortcuts.WouldConflictWith(CommandIds.ArchiveOpen, taken));

        var conflicting = world.Commands.SetShortcut(CommandIds.ArchiveOpen, taken);

        Assert.Equal([CommandIds.SidebarToggle], conflicting);
        var conflict = Assert.Single(world.Commands.Shortcuts.Conflicts);
        Assert.Equal(taken, conflict.Shortcut);
        Assert.Equal(new[] { CommandIds.ArchiveOpen, CommandIds.SidebarToggle }.Order(), conflict.CommandIds.Order());
        // Until the user resolves it, the first in catalogue order keeps the key: it is registered once, never twice.
        Assert.Equal(CommandIds.SidebarToggle, world.Commands.Shortcuts.CommandFor(taken));
        Assert.Single(world.Commands.Shortcuts.GlobalHotkeys(), h => h.Shortcut == taken);

        world.Commands.SetShortcut(CommandIds.ArchiveOpen, null);
        Assert.Empty(world.Commands.Shortcuts.Conflicts);
    }

    [Fact]
    public void A_stored_shortcut_this_version_cannot_read_leaves_the_command_unbound_and_keeps_the_text()
    {
        using var world = new World();
        world.Session.UpdateSettings(s => s.SetShortcut(CommandIds.ArchiveOpen, "Hyper+Fn+Y"));
        var binding = world.Commands.Shortcuts.Binding(CommandIds.ArchiveOpen)!;
        Assert.True(binding.IsUnreadable);
        Assert.Null(binding.Shortcut);
        Assert.Equal("Hyper+Fn+Y", world.Session.Document.Settings.Shortcuts[CommandIds.ArchiveOpen]);
    }

    [Fact]
    public void The_hotkeys_to_register_leave_out_commands_whose_feature_is_switched_off()
    {
        using var world = new World();
        var before = world.Commands.Shortcuts.GlobalHotkeys().Select(h => h.CommandId).ToList();
        Assert.Contains(CommandIds.MiniWindowNew, before);
        Assert.Contains(CommandIds.TabCopyUrl, before);

        world.Session.SetModuleEnabled(Modules.MiniWindow, false);
        world.Session.SetModuleEnabled(Modules.QuickKeys, false);

        var after = world.Commands.Shortcuts.GlobalHotkeys().Select(h => h.CommandId).ToList();
        Assert.DoesNotContain(CommandIds.MiniWindowNew, after);
        Assert.DoesNotContain(CommandIds.MiniWindowOpenInSpace, after);
        Assert.DoesNotContain(CommandIds.TabCopyUrl, after);
        Assert.DoesNotContain(CommandIds.TabSwitchToPrevious, after);
        Assert.Contains(CommandIds.CommandBarOpen, after);
        Assert.False(world.Commands.Shortcuts.Binding(CommandIds.TabCopyUrl)!.IsActive);
    }
}

public class CommandRegistryTests
{
    [Fact]
    public void Every_command_has_a_unique_id_a_title_and_a_category_and_can_be_found()
    {
        Assert.Equal(CommandRegistry.Catalog.Count, CommandRegistry.Catalog.Select(c => c.Id).Distinct().Count());
        Assert.All(CommandRegistry.Catalog, c =>
        {
            Assert.Matches(@"^[a-z][A-Za-z]*\.[a-z][A-Za-z0-9]*$", c.Id);
            Assert.False(string.IsNullOrWhiteSpace(c.Title));
            Assert.False(string.IsNullOrWhiteSpace(c.Category));
            Assert.Same(c, CommandRegistry.Find(c.Id));
            if (c.Module is not null) Assert.Contains(c.Module, Modules.All);
        });
        Assert.Null(CommandRegistry.Find("nothing.here"));
        // The ids every product uses are fixed by shared/schema/commands.json; they are the keys of settings.shortcuts.
        using var shared = System.Text.Json.JsonDocument.Parse(File.ReadAllText(Path.Combine(Repository.Root, "shared", "schema", "commands.json")));
        var canonical = new HashSet<string>();
        var forWindows = new HashSet<string>();
        foreach (var command in shared.RootElement.GetProperty("commands").EnumerateArray())
        {
            var id = command.GetProperty("id").GetString()!;
            var here = command.GetProperty("products").EnumerateArray().Any(p => p.GetString() == "windows");
            // "space.switch1" stands for space.switch1 to space.switch9.
            foreach (var one in id == "space.switch1" ? Enumerable.Range(1, 9).Select(n => $"space.switch{n}") : [id])
            {
                canonical.Add(one);
                if (here) forWindows.Add(one);
            }
        }

        // Every command the list gives the Windows app is there, and nothing that can carry a shortcut has an id of its own making.
        var bindable = CommandRegistry.Catalog.Where(c => c.Bindable).Select(c => c.Id).ToHashSet();
        Assert.Empty(forWindows.Except(bindable));
        Assert.Empty(bindable.Except(canonical));
        // The one extra is a command bar row that takes a Space as its argument and can never be a key in the file.
        Assert.Equal([CommandIds.SpaceSwitch], CommandRegistry.Catalog.Where(c => !c.Bindable).Select(c => c.Id));
        using var world = World.WithChromeAndEdge(out _, out _);
        Assert.DoesNotContain(world.Commands.Shortcuts.Bindings, b => b.Command.Id == CommandIds.SpaceSwitch);
        Assert.Throws<ArgumentException>(() => world.Commands.SetShortcut(CommandIds.SpaceSwitch, Shortcut.Parse("Ctrl+Alt+K")));
        // Titles are the shared ones too, so the three products read the same.
        foreach (var command in shared.RootElement.GetProperty("commands").EnumerateArray())
        {
            var id = command.GetProperty("id").GetString()!;
            if (id == "space.switch1" || CommandRegistry.Find(id) is not { } mine) continue;
            Assert.Equal(command.GetProperty("title").GetString(), mine.Title);
        }
    }

    [Fact]
    public async Task Every_command_in_the_catalogue_runs_without_throwing_whatever_the_state()
    {
        // With nothing set up at all: no browser, no Space, no tab.
        using (var empty = new World())
            foreach (var command in CommandRegistry.Catalog)
                await empty.Commands.RunAsync(command.Id, command.PerSpace ? "no-such-space" : null);

        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddSpace("Home", "edge");
        chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/")]);
        foreach (var command in CommandRegistry.Catalog)
            await world.Commands.RunAsync(command.Id, command.PerSpace ? work.Id : null);
        Assert.False(await world.Commands.RunAsync("nothing.here"));
    }

    [Fact]
    public async Task Commands_that_only_show_something_ask_the_shell_for_it()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        foreach (var id in new[]
                 {
                     CommandIds.CommandBarOpen, CommandIds.SidebarToggle, CommandIds.ArchiveOpen, CommandIds.SettingsOpen, CommandIds.SpaceNew,
                     CommandIds.SidebarNewFolder, CommandIds.MiniWindowNew, CommandIds.ArcImportStart,
                 })
            Assert.True(await world.Commands.RunAsync(id), id);
        Assert.Equal(
            ["ShowCommandBar", "ToggleSidebar", "ShowArchive", "ShowSettings", "PromptNewSpace", "PromptNewFolder:" + work.Id, "ShowMiniWindowSearch", "StartArcImport"],
            world.Shell.Calls);
    }

    [Fact]
    public async Task Pin_unpin_favorite_clear_and_undo_act_on_the_current_tab()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/"), ("C", "https://c.example.com/")], active: 0);

        Assert.True(await world.Commands.RunAsync(CommandIds.TabPin));
        var pinned = world.Session.Document.Items.Single();
        Assert.Equal(("https://a.example.com/", ItemKind.Pin, work.Id), (pinned.Url, pinned.Kind, pinned.SpaceId));
        Assert.False(await world.Commands.RunAsync(CommandIds.TabPin)); // Already pinned.

        Assert.True(await world.Commands.RunAsync(CommandIds.SidebarClear));
        Assert.Equal(["https://a.example.com/"], chrome.State.Windows.Single().Tabs.Select(t => t.Url));
        Assert.True(await world.Commands.RunAsync(CommandIds.EditUndo));
        Assert.Equal(3, world.Session.Tabs.Count);

        Assert.True(await world.Commands.RunAsync(CommandIds.TabUnpin));
        Assert.Empty(world.Session.Document.Items);
        Assert.True(await world.Commands.RunAsync(CommandIds.EditUndo));
        Assert.Single(world.Session.Document.Items);

        chrome.SimActivateTab(world.Session.Tabs.Single(t => t.Url == "https://b.example.com/").Ref); // Reopened by the Undo, so a new tab.
        Assert.True(await world.Commands.RunAsync(CommandIds.TabAddToFavorites));
        Assert.Equal(["https://b.example.com/"], world.Session.Document.Favorites().Select(f => f.Url));
    }

    [Fact]
    public async Task Move_to_Space_is_offered_once_per_other_Space_and_moves_the_current_tab()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        var side = world.AddSpace("Side", "chrome");
        chrome.SimOpenWindow([("A", "https://a.example.com/")]);

        var actions = world.Commands.Actions();
        var move = Assert.Single(actions, a => a.Id == CommandIds.TabMoveToSpace);
        Assert.Equal((side.Id, "Move the current tab to Space: Side"), (move.Argument, move.Title));
        Assert.Equal(["Switch to Space: Side"], actions.Where(a => a.Id == CommandIds.SpaceSwitch).Select(a => a.Title));
        Assert.DoesNotContain(actions, a => a.Command.HiddenInCommandBar);

        Assert.True(await world.Commands.RunAsync(move.Id, move.Argument));
        Assert.Equal(["https://a.example.com/"], world.Session.TabsOfSpace(side.Id).Select(t => t.Url));
        Assert.Empty(world.Session.TabsOfSpace(work.Id));
    }

    [Theory]
    [InlineData(Modules.CommandBar, CommandIds.CommandBarOpen)]
    [InlineData(Modules.Sidebar, CommandIds.SidebarToggle)]
    [InlineData(Modules.Spaces, CommandIds.SpaceNext)]
    [InlineData(Modules.QuickKeys, CommandIds.TabCopyUrl)]
    [InlineData(Modules.QuickKeys, CommandIds.TabCopyMarkdownLink)]
    [InlineData(Modules.QuickKeys, CommandIds.TabSwitchToPrevious)]
    [InlineData(Modules.MiniWindow, CommandIds.MiniWindowNew)]
    [InlineData(Modules.AutoArchive, CommandIds.ArchiveOpen)]
    [InlineData(Modules.Backup, CommandIds.BackupExport)]
    [InlineData(Modules.ArcImport, CommandIds.ArcImportStart)]
    [InlineData(Modules.Boosts, CommandIds.BoostsDisableAll)]
    public async Task A_feature_that_is_switched_off_takes_its_commands_with_it(string module, string commandId)
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        Assert.True(world.Commands.IsAvailable(commandId));

        world.Session.SetModuleEnabled(module, false);

        Assert.False(world.Commands.IsAvailable(commandId));
        Assert.False(await world.Commands.RunAsync(commandId));
        Assert.DoesNotContain(world.Commands.Actions(), a => a.Id == commandId);
        Assert.Empty(world.Shell.Calls);
        // Switching it off loses nothing: back on, everything is as it was.
        world.Session.SetModuleEnabled(module, true);
        Assert.True(world.Commands.IsAvailable(commandId));
    }

    [Fact]
    public async Task Switch_to_previous_tab_goes_back_and_forth_between_the_two_most_recent_tabs_across_browsers()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "edge");
        var c = chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/")], active: 0);
        var e = edge.SimOpenWindow([("E", "https://e.example.com/")]);
        chrome.SimActivateTab(c.Tabs[1].Ref);
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome);
        world.Session.NoteFrontmostBrowser(BrowserId.Edge); // The user clicks over to Edge.
        Assert.Equal(e.Tabs[0].Ref, world.Session.CurrentTab!.Ref);
        Assert.Equal(c.Tabs[1].Ref, world.Session.PreviousTab!.Ref);

        Assert.True(await world.Commands.RunAsync(CommandIds.TabSwitchToPrevious));
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome); // The shell reports the app that came forward.
        Assert.Equal(c.Tabs[1].Ref, world.Session.CurrentTab!.Ref);
        Assert.True(await world.Commands.RunAsync(CommandIds.TabSwitchToPrevious));
        world.Session.NoteFrontmostBrowser(BrowserId.Edge);
        Assert.Equal(e.Tabs[0].Ref, world.Session.CurrentTab!.Ref);
        Assert.Equal(home.Id, world.Session.ActiveSpaceId);
    }

    [Theory]
    [InlineData("Plain title", "https://example.com/a", "[Plain title](https://example.com/a)")]
    [InlineData("With [brackets] and \\ slash", "https://example.com/a", @"[With \[brackets\] and \\ slash](https://example.com/a)")]
    [InlineData("", "https://example.com/a", "[https://example.com/a](https://example.com/a)")]
    [InlineData("Paren", "https://example.com/a_(b)", "[Paren](https://example.com/a_%28b%29)")]
    [InlineData("Line\nbreak", "https://example.com/", "[Line break](https://example.com/)")]
    public void A_Markdown_link_is_well_formed_whatever_the_title_and_address_hold(string title, string url, string expected) =>
        Assert.Equal(expected, QuickKeys.MarkdownLink(title, url));

    [Fact]
    public async Task Quick_keys_with_no_tab_in_front_do_nothing_and_say_so()
    {
        using var world = World.WithChromeAndEdge(out _, out _);
        await world.SetUpAsync();
        Assert.False(await world.Commands.RunAsync(CommandIds.TabCopyUrl));
        Assert.False(await world.Commands.RunAsync(CommandIds.TabSwitchToPrevious));
        Assert.Null(world.Shell.Clipboard);
    }
}

public class CommandBarTests
{
    private static async Task<World> BusyWorldAsync()
    {
        var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        var work = world.AddSpace("Work", "chrome");
        world.AddSpace("Home", "edge");
        world.AddPin(work, "Budget tracker", "https://tracker.example.com/budget");
        world.AddFavorite("Calendar", "https://calendar.example.com/");
        world.Archive.Add(new ArchiveEntry
        {
            Id = LifeboatJson.NewId(), Title = "Old budget notes", Url = "https://notes.example.com/budget-2025", SpaceId = work.Id, SpaceName = "Work",
            Browser = "chrome", ClosedAt = world.Clock.GetUtcNow(), Reason = ArchiveReason.Auto,
        });
        chrome.SimOpenWindow([("Q3 budget", "https://sheets.example.com/q3"), ("News", "https://news.example.com/")], active: 1);
        return world;
    }

    [Fact]
    public async Task Results_come_in_the_fixed_order_open_tabs_pinned_archive_actions_then_open_or_search()
    {
        using var world = await BusyWorldAsync();

        var results = world.CommandBar.Query("budget");

        Assert.Equal(
            [CommandBarSection.OpenTabs, CommandBarSection.Pinned, CommandBarSection.Archive, CommandBarSection.Open],
            results.Select(r => r.Section).Distinct());
        Assert.Equal(["Q3 budget", "Budget tracker", "Old budget notes"], results.Take(3).Select(r => r.Title));
        Assert.Equal(CommandBarResultKind.SearchWeb, results[^1].Kind);
        Assert.Equal("https://www.google.com/search?q=budget", results[^1].Url);
        Assert.Equal("Work", results[0].SpaceName);

        var sections = world.CommandBar.Query("space").Select(r => r.Section).ToList();
        Assert.Contains(CommandBarSection.Actions, sections);
        Assert.Equal(sections.Order(), sections); // Never out of section order.
    }

    [Fact]
    public async Task With_nothing_typed_the_bar_lists_open_tabs_most_recent_first_and_then_actions()
    {
        using var world = await BusyWorldAsync();
        var results = world.CommandBar.Query("  ");
        Assert.Equal(["News", "Q3 budget"], results.Where(r => r.Kind == CommandBarResultKind.Tab).Select(r => r.Title));
        Assert.Contains(results, r => r.Kind == CommandBarResultKind.Action);
        Assert.DoesNotContain(results, r => r.Section is CommandBarSection.Open or CommandBarSection.Archive);
    }

    [Theory]
    [InlineData("example.com", true, "https://example.com/")]
    [InlineData("example.com/path?q=1", true, "https://example.com/path?q=1")]
    [InlineData("https://Example.com/A", true, "https://example.com/A")]
    [InlineData("localhost:3000", true, "http://localhost:3000/")]
    [InlineData("192.168.1.10/admin", true, "http://192.168.1.10/admin")]
    [InlineData("q3 budget", false, "https://www.google.com/search?q=q3%20budget")]
    [InlineData("readme.md", true, "https://readme.md/")]
    [InlineData("what.is this", false, "https://www.google.com/search?q=what.is%20this")]
    [InlineData("version 1.2", false, "https://www.google.com/search?q=version%201.2")]
    [InlineData("3.14", false, "https://www.google.com/search?q=3.14")]
    [InlineData("file:///etc/passwd", false, "https://www.google.com/search?q=file%3A%2F%2F%2Fetc%2Fpasswd")]
    public void Typed_text_is_an_address_to_open_or_words_to_search_for(string text, bool isAddress, string url)
    {
        var resolved = CommandBarEngine.ResolveInput(text, Settings.DefaultSearchEngine);
        Assert.Equal((isAddress, url), resolved);
    }

    [Fact]
    public void The_search_engine_is_the_users_and_blank_text_resolves_to_nothing()
    {
        Assert.Equal((false, "https://search.example.com/find?text=two%20words"), CommandBarEngine.ResolveInput("two words", "https://search.example.com/find?text=%s"));
        Assert.Equal((false, "https://www.google.com/search?q=x%20y"), CommandBarEngine.ResolveInput("x y", "not a template"));
        Assert.Null(CommandBarEngine.ResolveInput("   ", Settings.DefaultSearchEngine));
    }

    [Fact]
    public async Task Return_on_an_address_opens_a_tab_in_the_current_Space_and_Alt_Return_opens_a_mini_window()
    {
        using var world = await BusyWorldAsync();
        var open = world.CommandBar.Query("fresh.example.org/page").Single(r => r.Kind == CommandBarResultKind.OpenAddress);

        Assert.True(await world.CommandBar.ExecuteAsync(open));
        Assert.Contains(world.Session.TabsOfSpace(world.Session.ActiveSpaceId!), t => t.Url == "https://fresh.example.org/page");
        Assert.Empty(world.Session.MiniWindows);

        Assert.True(await world.CommandBar.ExecuteAsync(open, alternate: true));
        Assert.Equal(["https://fresh.example.org/page"], world.Session.MiniWindows.Select(m => m.CurrentUrl));
    }

    [Fact]
    public async Task Return_on_a_pinned_item_opens_it_once_on_an_archive_entry_restores_it_and_on_an_action_runs_it()
    {
        using var world = await BusyWorldAsync();
        var results = world.CommandBar.Query("budget");

        var item = results.Single(r => r.Kind == CommandBarResultKind.Item);
        Assert.True(await world.CommandBar.ExecuteAsync(item));
        Assert.True(await world.CommandBar.ExecuteAsync(item));
        Assert.Equal(1, world.Session.Tabs.Count(t => t.Url == "https://tracker.example.com/budget"));

        var entry = results.Single(r => r.Kind == CommandBarResultKind.ArchiveEntry);
        Assert.True(await world.CommandBar.ExecuteAsync(entry));
        Assert.Contains(world.Session.Tabs, t => t.Url == "https://notes.example.com/budget-2025");
        Assert.Empty(world.Archive.All());
        Assert.False(await world.CommandBar.ExecuteAsync(entry)); // It is no longer in the archive.

        var action = world.CommandBar.Query("settings").First(r => r.Kind == CommandBarResultKind.Action);
        Assert.Equal(CommandIds.SettingsOpen, action.Action!.Id);
        Assert.True(await world.CommandBar.ExecuteAsync(action));
        Assert.Contains("ShowSettings", world.Shell.Calls);
    }

    [Fact]
    public async Task A_row_whose_tab_has_gone_does_nothing_and_says_so()
    {
        using var world = World.WithChromeAndEdge(out var chrome, out _);
        await world.SetUpAsync();
        world.AddSpace("Work", "chrome");
        var window = chrome.SimOpenWindow([("Q3 budget", "https://sheets.example.com/q3"), ("News", "https://news.example.com/")]);
        var row = world.CommandBar.Query("q3").First();
        chrome.SimCloseTab(window.Tabs[0].Ref);
        Assert.False(await world.CommandBar.ExecuteAsync(row));
    }

    [Fact]
    public async Task With_the_command_bar_switched_off_it_finds_nothing_and_with_the_archive_off_no_archive_rows()
    {
        using var world = await BusyWorldAsync();
        world.Session.SetModuleEnabled(Modules.AutoArchive, false);
        Assert.DoesNotContain(world.CommandBar.Query("budget"), r => r.Section == CommandBarSection.Archive);
        world.Session.SetModuleEnabled(Modules.CommandBar, false);
        Assert.Empty(world.CommandBar.Query("budget"));
    }

    [Fact]
    public async Task The_mini_window_is_not_offered_as_an_open_tab()
    {
        using var world = await BusyWorldAsync();
        await world.Session.OpenMiniWindowAsync("https://budget-article.example.com/");
        Assert.DoesNotContain(world.CommandBar.Query("budget"), r => r.Kind == CommandBarResultKind.Tab && r.Url == "https://budget-article.example.com/");
    }
}

/// <summary>Constitution: the interface stays responsive. These run in the default test run.</summary>
public class PerformanceTests
{
    private static readonly string[] Topics =
        ["budget", "roadmap", "invoice", "holiday", "recipe", "design review", "meeting notes", "release plan", "incident", "handbook"];

    private static async Task<World> LargeWorldAsync(int tabs, int archived)
    {
        var world = World.WithChromeAndEdge(out var chrome, out var edge);
        await world.SetUpAsync();
        var spaces = new[] { world.AddSpace("Work", "chrome"), world.AddSpace("Home", "edge"), world.AddSpace("Study", "chrome") };
        for (var i = 0; i < 60; i++)
            world.AddPin(spaces[i % 3], $"Pinned {Topics[i % Topics.Length]} {i}", $"https://pinned{i}.example.com/{Topics[i % Topics.Length].Replace(' ', '-')}");

        (string, string)[] Pages(int from, int count) => Enumerable.Range(from, count)
            .Select(i => ($"{Topics[i % Topics.Length]} {i} - Example site", $"https://site{i % 37}.example.com/{Topics[i % Topics.Length].Replace(' ', '-')}/{i}")).ToArray();
        var perWindow = tabs / 5;
        for (var w = 0; w < 5; w++) (w % 2 == 0 ? chrome : edge).SimOpenWindow(Pages(w * perWindow, perWindow));

        world.Archive.AddRange(Enumerable.Range(0, archived).Select(i => new ArchiveEntry
        {
            Id = LifeboatJson.NewId(), Title = $"Archived {Topics[i % Topics.Length]} {i}", Url = $"https://old{i % 211}.example.org/{Topics[(i * 7) % Topics.Length].Replace(' ', '-')}/{i}",
            SpaceId = spaces[i % 3].Id, SpaceName = spaces[i % 3].Name, Browser = "chrome",
            ClosedAt = world.Clock.GetUtcNow().AddMinutes(-i), Reason = ArchiveReason.Auto,
        }));
        return world;
    }

    private static TimeSpan Median(Func<object?> work, int runs = 15)
    {
        work(); // Warm: the first call compiles the code and fills the caches the product keeps.
        work();
        var times = new List<TimeSpan>();
        for (var i = 0; i < runs; i++)
        {
            var clock = Stopwatch.StartNew();
            GC.KeepAlive(work());
            clock.Stop();
            times.Add(clock.Elapsed);
        }
        times.Sort();
        return times[times.Count / 2];
    }

    [Fact]
    public async Task The_command_bar_answers_within_50_ms_with_500_open_tabs_and_10000_archive_entries()
    {
        using var world = await LargeWorldAsync(500, 10_000);
        Assert.Equal(500, world.Session.Tabs.Count);
        Assert.Equal(10_000, world.Archive.Count());

        foreach (var query in new[] { "b", "bud", "q3 bud", "design rev", "example", "site12 inv", "zzzz nothing", "holiday 4", "" })
        {
            IReadOnlyList<CommandBarResult>? results = null;
            var median = Median(() => results = world.CommandBar.Query(query));
            Assert.True(median < TimeSpan.FromMilliseconds(50), $"\"{query}\" took {median.TotalMilliseconds:0.0} ms (median of 15)");
            Assert.NotNull(results);
        }

        var found = world.CommandBar.Query("budget");
        Assert.Contains(found, r => r.Section == CommandBarSection.OpenTabs);
        Assert.Contains(found, r => r.Section == CommandBarSection.Archive);
        Assert.Equal(CommandBarEngine.DefaultTabLimit, found.Count(r => r.Section == CommandBarSection.OpenTabs));
        Assert.Equal(CommandBarEngine.DefaultArchiveLimit, found.Count(r => r.Section == CommandBarSection.Archive));
    }

    [Fact]
    public async Task The_first_keystroke_after_the_archive_changed_still_answers_within_50_ms()
    {
        using var world = await LargeWorldAsync(500, 10_000);
        world.CommandBar.Query("warm");
        var times = new List<TimeSpan>();
        for (var i = 0; i < 9; i++)
        {
            world.Archive.Add(new ArchiveEntry { Id = LifeboatJson.NewId(), Title = $"Fresh {i}", Url = $"https://fresh.example.com/{i}", ClosedAt = world.Clock.GetUtcNow(), Reason = ArchiveReason.Manual });
            var clock = Stopwatch.StartNew();
            world.CommandBar.Query("fresh bud");
            clock.Stop();
            times.Add(clock.Elapsed);
        }
        times.Sort();
        Assert.True(times[4] < TimeSpan.FromMilliseconds(50), $"{times[4].TotalMilliseconds:0.0} ms (median of 9)");
    }

    [Fact]
    public async Task The_sidebar_tree_is_built_within_16_ms_with_500_open_tabs()
    {
        using var world = await LargeWorldAsync(500, 0);
        SidebarTree? tree = null;
        var median = Median(() => tree = world.Session.BuildSidebar());
        Assert.True(median < TimeSpan.FromMilliseconds(16), $"{median.TotalMilliseconds:0.0} ms (median of 15)");
        Assert.Equal(500, tree!.Spaces.Sum(s => s.OpenTabCount));
    }

    [Fact]
    public async Task A_snapshot_of_500_tabs_is_taken_in_within_50_ms()
    {
        using var world = await LargeWorldAsync(500, 0);
        var chrome = (FakeBrowserDriver)world.Drivers[0];
        var snapshot = await chrome.SnapshotAsync();
        var median = Median(() =>
        {
            world.Session.ApplySnapshot(snapshot);
            return null;
        });
        Assert.True(median < TimeSpan.FromMilliseconds(50), $"{median.TotalMilliseconds:0.0} ms (median of 15)");
    }

    [Fact]
    public void Archive_search_over_10000_entries_answers_within_50_ms()
    {
        using var archive = new Lifeboat.Core.Archive.ArchiveStore();
        var t0 = new DateTimeOffset(2026, 11, 20, 9, 0, 0, TimeSpan.Zero);
        archive.AddRange(Enumerable.Range(0, 10_000).Select(i => new ArchiveEntry
        {
            Id = LifeboatJson.NewId(), Title = $"Archived {Topics[i % Topics.Length]} {i}", Url = $"https://old{i % 211}.example.org/{i}",
            SpaceId = "s" + (i % 3), ClosedAt = t0.AddMinutes(-i), Reason = ArchiveReason.Auto,
        }));
        foreach (var query in new[] { "budget", "design rev", "old12", "nothing-here", null })
        {
            var median = Median(() => archive.Search(query, "s1", limit: 50));
            Assert.True(median < TimeSpan.FromMilliseconds(50), $"\"{query}\" took {median.TotalMilliseconds:0.0} ms");
        }
        Assert.Equal(50, archive.Search("budget", limit: 50).Count);
    }
}
