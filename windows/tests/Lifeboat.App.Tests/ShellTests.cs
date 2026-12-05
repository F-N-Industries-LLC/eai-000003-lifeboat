using System.Text.Json.Nodes;
using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Drivers;
using Lifeboat.Launch;
using Lifeboat.Pairing;

namespace Lifeboat.App.Tests;

public class SystemRegistrationTests
{
    private static (SystemRegistration Registration, FakeRegistry Registry, FakeFileSystem Files) Make(params string[] installed)
    {
        var registry = new FakeRegistry();
        var files = new FakeFileSystem().AddFile(FakePlatform.HostPath);
        foreach (var path in installed) files.AddFile(path);
        return (new SystemRegistration(registry, files, FakeEnvironment.Typical(), FakePlatform.ExePath), registry, files);
    }

    [Fact]
    public void Register_lists_Lifeboat_as_a_browser_and_installs_the_pairing_host_all_under_the_current_user()
    {
        var (registration, registry, files) = Make(FakePlatform.ChromePath, FakePlatform.EdgePath);

        var hostKeys = registration.Register(ExtensionIds.Load());

        Assert.Equal(2, hostKeys.Count);
        Assert.Equal(DefaultBrowserRegistration.CapabilitiesKey,
            registry.GetString(RegistryHive.CurrentUser, DefaultBrowserRegistration.RegisteredApplicationsKey, DefaultBrowserRegistration.AppName));
        Assert.Equal($"\"{FakePlatform.ExePath}\" --link -- \"%1\"",
            registry.GetString(RegistryHive.CurrentUser, DefaultBrowserRegistration.ProgIdKey + @"\shell\open\command"));
        var manifestPath = registry.GetString(RegistryHive.CurrentUser, @"Software\Google\Chrome\NativeMessagingHosts\com.lifeboat.host");
        Assert.Equal(@"C:\Users\sam\AppData\Local\Programs\Lifeboat\com.lifeboat.host.json", manifestPath);
        Assert.Equal(FakePlatform.HostPath, JsonNode.Parse(files.ReadAllText(manifestPath!)!)!["path"]!.GetValue<string>());
        // Nothing needs an administrator, and installing never switches start at login on by itself.
        Assert.All(registry.Values.Keys, k => Assert.StartsWith("HKCU\\", k));
        Assert.Null(registry.GetString(RegistryHive.CurrentUser, StartAtLogin.RunKey, StartAtLogin.ValueName));
    }

    [Fact]
    public void Unregister_removes_everything_Lifeboat_wrote_including_start_at_login_and_nothing_else()
    {
        var (registration, registry, files) = Make(FakePlatform.ChromePath);
        registry.SetString(RegistryHive.CurrentUser, @"Software\Other\App", "Setting", "kept");
        registration.Register(ExtensionIds.Load());
        new StartAtLogin(registry, FakePlatform.ExePath).SetEnabled(true);

        registration.Unregister(ExtensionIds.Load());

        Assert.Equal(["HKCU\\software\\other\\app@setting"], registry.Values.Keys);
        Assert.False(files.FileExists(@"C:\Users\sam\AppData\Local\Programs\Lifeboat\com.lifeboat.host.json"));
        Assert.True(files.FileExists(FakePlatform.HostPath)); // The uninstaller removes the program files, not this.
    }

    [Fact]
    public void Registering_twice_writes_the_same_thing_and_unregistering_what_was_never_registered_does_no_harm()
    {
        var (registration, registry, _) = Make(FakePlatform.ChromePath);
        registration.Unregister(ExtensionIds.Load());
        Assert.Empty(registry.Values);

        registration.Register(ExtensionIds.Load());
        var first = registry.Values.OrderBy(p => p.Key).ToList();
        registration.Register(ExtensionIds.Load());
        Assert.Equal(first, registry.Values.OrderBy(p => p.Key).ToList());
    }
}

public class DirectLinkOpenerTests
{
    private static (IReadOnlyList<WindowsBrowserLauncher> Launchers, FakeProcessRunner Processes) Make(params string[] installed)
    {
        var files = new FakeFileSystem();
        foreach (var path in installed) files.AddFile(path);
        var processes = new FakeProcessRunner();
        return (WindowsBrowsers.CreateLaunchers(new FakeRegistry(), files, FakeEnvironment.Typical(), processes), processes);
    }

    [Fact]
    public async Task When_the_running_Lifeboat_does_not_answer_links_still_open_in_the_first_installed_browser()
    {
        var (launchers, processes) = Make(FakePlatform.EdgePath);

        var opened = await DirectLinkOpener.OpenAsync(["https://example.com/a", "https://example.org/b?x=1&y=2"], launchers);

        Assert.Equal(2, opened);
        Assert.Equal([FakePlatform.EdgePath, FakePlatform.EdgePath], processes.Started.Select(s => s.FileName));
        Assert.Equal(["https://example.com/a"], processes.Started[0].Arguments);
        Assert.Equal(["https://example.org/b?x=1&y=2"], processes.Started[1].Arguments);
    }

    [Fact]
    public async Task Only_web_addresses_are_ever_put_on_a_command_line()
    {
        var (launchers, processes) = Make(FakePlatform.ChromePath);

        var opened = await DirectLinkOpener.OpenAsync(["--remote-debugging-port=9222", "file:///C:/secret.txt", "javascript:alert(1)", "https://example.com/"], launchers);

        Assert.Equal(1, opened);
        Assert.Equal(["https://example.com/"], Assert.Single(processes.Started).Arguments);
    }

    [Fact]
    public async Task With_no_browser_installed_nothing_is_started()
    {
        var (launchers, processes) = Make();
        Assert.Equal(0, await DirectLinkOpener.OpenAsync(["https://example.com/"], launchers));
        Assert.Empty(processes.Started);
    }
}

public class DockLayerTests
{
    [Fact]
    public void The_docked_sidebar_is_on_top_while_its_browser_or_Lifeboat_itself_is_in_front_and_goes_behind_with_the_browser_otherwise()
    {
        nint browser = 0x10, sidebar = 0x20, other = 0x30;
        bool Own(nint handle) => handle == sidebar;

        Assert.Equal(DockLayer.Topmost, DockZOrder.Decide(browser, browser, Own));
        Assert.Equal(DockLayer.Topmost, DockZOrder.Decide(sidebar, browser, Own));
        Assert.Equal(DockLayer.JustAboveTarget, DockZOrder.Decide(other, browser, Own));
        Assert.Equal(DockLayer.JustAboveTarget, DockZOrder.Decide(0, browser, Own)); // Nothing in front: the lock screen, the desktop.
    }
}

public class SwipeTests
{
    [Fact]
    public void One_swipe_switches_one_Space_however_many_movements_it_is_made_of()
    {
        var clock = new ManualClock();
        var swipe = new SwipeAccumulator(clock);
        var switches = new List<int>();

        // A touchpad swipe: forty small movements, 8 ms apart.
        for (var i = 0; i < 40; i++)
        {
            var result = swipe.Add(30);
            if (result != 0) switches.Add(result);
            clock.Advance(TimeSpan.FromMilliseconds(8));
        }
        Assert.Equal([1], switches);

        // After the fingers have rested, a swipe the other way goes back.
        clock.Advance(TimeSpan.FromSeconds(1));
        switches.Clear();
        for (var i = 0; i < 12; i++)
        {
            var result = swipe.Add(-30);
            if (result != 0) switches.Add(result);
            clock.Advance(TimeSpan.FromMilliseconds(8));
        }
        Assert.Equal([-1], switches);
    }

    [Fact]
    public void A_stray_movement_does_nothing_and_is_forgotten()
    {
        var clock = new ManualClock();
        var swipe = new SwipeAccumulator(clock);

        Assert.Equal(0, swipe.Add(120));
        clock.Advance(TimeSpan.FromSeconds(2));
        Assert.Equal(0, swipe.Add(120)); // The first is forgotten: two stray notches seconds apart are not a swipe.
        Assert.Equal(1, swipe.Add(120)); // Straight after it, it is one.
    }

    [Fact]
    public void Changing_direction_starts_again()
    {
        var swipe = new SwipeAccumulator(new ManualClock());
        Assert.Equal(0, swipe.Add(200));
        Assert.Equal(0, swipe.Add(-200));
        Assert.Equal(-1, swipe.Add(-60));
    }
}

/// <summary>The commands of shared/schema/commands.json that ask the shell for a window, carried out by the app controller.</summary>
public class LaunchTests
{
    [Theory]
    [InlineData(new string[0], true)] // Started by hand: the sidebar comes forward.
    [InlineData(new[] { "--background" }, false)] // Started at sign-in: it stays as it was left.
    [InlineData(new[] { "--link", "--", "https://example.com/" }, false)] // Started for a clicked link: likewise.
    public async Task Only_a_start_by_hand_brings_a_hidden_sidebar_back(string[] arguments, bool shown)
    {
        await using var world = new PcWorld(FakePlatform.ChromePath);
        await world.Session.CompleteSetupAsync([BrowserId.Chrome]);
        world.App.Sidebar.IsVisible = false;

        await world.App.StartAsync(LaunchRequest.Parse(arguments));

        Assert.Equal(shown, world.App.Sidebar.IsVisible);
        Assert.Equal(shown, world.Parts.Preferences.SidebarVisible);
    }
}

public class ShellCommandTests
{
    [Fact]
    public async Task The_open_commands_show_settings_at_their_page()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();

        foreach (var (command, page) in new[]
                 {
                     (CommandIds.RoutingOpen, SettingsPages.Routing), (CommandIds.ShortcutsOpen, SettingsPages.Shortcuts),
                     (CommandIds.BrowsersOpen, SettingsPages.Browsers), (CommandIds.PairingOpen, SettingsPages.Pairing),
                 })
        {
            Assert.True(await world.App.Commands.RunAsync(command));
            Assert.Equal(page, world.Windows.Showing<SettingsViewModel>()!.SelectedPage);
        }
        Assert.Single(world.Windows.Open.OfType<SettingsViewModel>()); // One settings window, brought to its page each time.

        // Plain "Open settings" leaves the page where the user had it.
        Assert.True(await world.App.Commands.RunAsync(CommandIds.SettingsOpen));
        Assert.Equal(SettingsPages.Pairing, world.Windows.Showing<SettingsViewModel>()!.SelectedPage);
    }

    [Fact]
    public async Task Edit_the_current_Space_opens_its_editor_and_delete_can_be_undone()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);

        Assert.True(await world.App.Commands.RunAsync(CommandIds.SpaceEdit));
        await Wait.UntilAsync(() => world.Windows.Showing<SpaceEditorViewModel>() is not null, "the Space editor");
        Assert.Equal(work.Id, world.Windows.Showing<SpaceEditorViewModel>()!.SpaceId);

        Assert.True(await world.App.Commands.RunAsync(CommandIds.SpaceDelete));
        Assert.Null(world.Session.Document.Space(work.Id));
        Assert.Contains(world.Session.Archive.All(), e => e.Url == "https://docs.example.com/"); // Its open tab was archived first.
        Assert.True(world.App.Notices.CanUndo);
        await world.App.Notices.UndoCommand.ExecuteAsync();
        Assert.NotNull(world.Session.Document.Space(work.Id));
    }

    [Fact]
    public async Task Move_the_current_tab_asks_which_Space_and_moves_it_there()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        var work = world.AddSpace("Work", "chrome");
        var home = world.AddSpace("Home", "chrome");
        await world.Session.ActivateSpaceAsync(work.Id);
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome);

        Assert.True(await world.App.Commands.RunAsync(CommandIds.TabMoveToSpace));
        var picker = world.Windows.Showing<SpacePickerViewModel>()!;
        Assert.Equal(["Work", "Home"], picker.Spaces.Select(s => s.Name));
        await picker.PickCommand.ExecuteAsync(picker.Spaces.Single(s => s.Name == "Home"));

        Assert.Equal(home.Id, world.Session.Tabs.Single(t => t.Url == "https://docs.example.com/").SpaceId);
        Assert.Null(world.Windows.Showing<SpacePickerViewModel>());
    }

    [Fact]
    public async Task Clear_the_archive_asks_first_and_can_be_undone()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        Assert.False(await world.App.Commands.RunAsync(CommandIds.ArchiveClear)); // Nothing to clear: nothing is asked.

        var window = chrome.SimOpenWindow([("Docs", "https://docs.example.com/"), ("News", "https://news.example.com/")]);
        chrome.SimCloseTab(window.Tabs[0].Ref);
        await Wait.UntilAsync(() => world.Session.Archive.Count() == 1, "the closed tab to reach the archive");

        Assert.True(await world.App.Commands.RunAsync(CommandIds.ArchiveClear));
        Assert.Equal(1, world.Session.Archive.Count()); // Not yet: the question is on screen.
        var confirm = world.Windows.Showing<ConfirmViewModel>()!;
        Assert.Contains("1 page", confirm.Question);
        confirm.ConfirmCommand.Execute(null);
        Assert.Equal(0, world.Session.Archive.Count());

        await world.App.Notices.UndoCommand.ExecuteAsync();
        Assert.Equal(1, world.Session.Archive.Count());
    }

    [Fact]
    public async Task Make_default_registers_Lifeboat_as_a_browser_and_opens_the_page_where_Windows_lets_the_user_choose()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        Assert.False(world.Services.DefaultBrowser.IsRegistered); // Nothing is written until the user asks.

        Assert.True(await world.App.Commands.RunAsync(CommandIds.BrowserMakeDefault));

        Assert.True(world.Services.DefaultBrowser.IsRegistered);
        Assert.Equal(["ms-settings:defaultapps"], world.Platform.Opener.Opened);
        Assert.False(world.Services.DefaultBrowser.IsDefault); // Only the user can make it so.

        // Where the Settings page cannot be opened, the steps are said instead.
        world.Platform.Opener.Succeeds = false;
        await world.App.Commands.RunAsync(CommandIds.BrowserMakeDefault);
        Assert.Equal(DefaultBrowserActions.ManualSteps, world.App.Notices.Message);
    }

    [Fact]
    public async Task The_dock_and_float_commands_change_where_the_sidebar_sits()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        var browser = world.Platform.Native.Add(FakePlatform.ChromePath, "Docs - Google Chrome", new WindowFrame(400, 100, 1200, 800), foreground: true);

        Assert.True(await world.App.Commands.RunAsync(CommandIds.SidebarDockRight));
        Assert.Equal("dockedRight", world.Sidebar.Mode);
        Assert.Equal(browser, world.App.Dock.Target);
        Assert.Equal(new WindowFrame(1600, 100, 280, 800), world.App.Dock.Frame);

        Assert.True(await world.App.Commands.RunAsync(CommandIds.SidebarDockLeft));
        Assert.Equal(new WindowFrame(120, 100, 280, 800), world.App.Dock.Frame);

        Assert.True(await world.App.Commands.RunAsync(CommandIds.SidebarFloat));
        Assert.False(world.Sidebar.IsDocked);
        Assert.Null(world.App.Dock.Frame);
    }

    [Fact]
    public async Task Asking_for_a_docked_sidebar_with_no_browser_window_open_says_why_nothing_appears()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        Assert.True(await world.App.Commands.RunAsync(CommandIds.SidebarDockRight));
        world.Sidebar.IsVisible = false;
        Assert.Null(world.App.Dock.Frame);

        world.App.ToggleSidebar();
        Assert.True(world.Sidebar.IsVisible);
        Assert.Equal(AppController.DockedWithNoBrowserWindow, world.App.Notices.Message);

        // With a browser window to sit against there is nothing to explain.
        world.App.Notices.DismissCommand.Execute(null);
        world.Sidebar.IsVisible = false;
        var browser = world.Platform.Native.Add(FakePlatform.ChromePath, "Docs - Google Chrome", new WindowFrame(400, 100, 1200, 800), foreground: true);
        world.App.ToggleSidebar();
        Assert.NotNull(world.App.Dock.Frame);
        Assert.Null(world.App.Notices.Message);

        // Nor when it floats.
        world.Platform.Native.Remove(browser);
        Assert.True(await world.App.Commands.RunAsync(CommandIds.SidebarFloat));
        world.Sidebar.IsVisible = false;
        world.App.ToggleSidebar();
        Assert.Null(world.App.Notices.Message);
    }

    [Fact]
    public async Task Close_the_current_tab_archives_it_first()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/"), ("News", "https://news.example.com/")]);
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome);
        var current = world.Session.CurrentTab!;

        Assert.True(await world.App.Commands.RunAsync(CommandIds.TabClose));

        Assert.Null(world.Session.Tab(current.Ref));
        Assert.Contains(world.Session.Archive.All(), e => e.Url == current.Url);
    }

    [Fact]
    public async Task Without_a_paired_extension_the_split_and_media_commands_do_not_exist()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        world.Session.CreateSpace("Work", "chrome");

        foreach (var id in new[]
                 {
                     CommandIds.SplitWith, CommandIds.SplitRemove, CommandIds.SplitSwap, CommandIds.MediaPlayPause, CommandIds.MediaNext,
                     CommandIds.MediaPrevious, CommandIds.MediaMute, CommandIds.MediaJump, CommandIds.MediaPictureInPicture,
                 })
        {
            Assert.False(world.App.Commands.IsAvailable(id), id);
            Assert.False(await world.App.Commands.RunAsync(id), id);
            Assert.DoesNotContain(world.App.Commands.Actions(), a => a.Id == id);
        }
    }

    [Fact]
    public async Task Paired_the_split_and_media_commands_drive_the_browser_through_the_extension()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        world.Session.CreateSpace("Work", "chrome");
        await using var extension = world.Extension();
        extension.AddWindow(1, (11, "Docs", "https://docs.example.com/"), (12, "Sheet", "https://sheets.example.com/"), (13, "Radio", "https://radio.example.com/"));
        var hello = extension.HelloAsync();
        await Wait.UntilAsync(() => world.Platform.Windows.Showing<PairingConfirmationViewModel>() is not null, "the pairing question");
        world.Platform.Windows.Showing<PairingConfirmationViewModel>()!.PairCommand.Execute(null);
        await hello;
        await Wait.UntilAsync(() => world.App.Sidebar.OpenTabs.Count == 3, "the tab list");
        world.Session.NoteFrontmostBrowser(BrowserId.Chrome);
        var commands = world.App.Commands;
        Assert.True(commands.IsAvailable(CommandIds.SplitWith));
        Assert.Contains(commands.Actions(), a => a.Id == CommandIds.MediaPlayPause);

        // Nothing is playing yet: the media keys have nothing to act on.
        Assert.False(await commands.RunAsync(CommandIds.MediaPlayPause));
        await extension.SendAsync(MessageTypes.MediaState, new JsonObject
        {
            ["players"] = new JsonArray(new JsonObject
            {
                ["tabId"] = 13, ["title"] = "Morning show", ["artist"] = null, ["playing"] = true, ["muted"] = false, ["hasNext"] = true,
                ["hasPrevious"] = false, ["canPictureInPicture"] = false, ["inPictureInPicture"] = false,
            }),
        });
        await Wait.UntilAsync(() => world.App.Sidebar.Players.Count == 1, "the player");

        Assert.True(await commands.RunAsync(CommandIds.MediaPlayPause));
        Assert.True(await commands.RunAsync(CommandIds.MediaMute));
        Assert.True(await commands.RunAsync(CommandIds.MediaNext));
        Assert.False(await commands.RunAsync(CommandIds.MediaPrevious)); // The page offers no previous track.
        Assert.False(await commands.RunAsync(CommandIds.MediaPictureInPicture)); // And no video to float.
        await Wait.UntilAsync(() => extension.Commands.Count(c => c.Name == CommandNames.MediaControl) == 3, "the media commands");
        Assert.Equal(["toggle", "mute", "next"],
            extension.Commands.Where(c => c.Name == CommandNames.MediaControl).Select(c => c.Args["action"]!.GetValue<string>()));
        Assert.All(extension.Commands.Where(c => c.Name == CommandNames.MediaControl), c => Assert.Equal(13, c.Args["tabId"]!.GetValue<int>()));

        Assert.True(await commands.RunAsync(CommandIds.MediaJump));
        await Wait.UntilAsync(() => extension.Commands.Any(c => c.Name == CommandNames.TabsFocus && c.Args["tabId"]!.GetValue<int>() == 13), "the jump to the playing tab");

        // "Split with": the other tabs of the same browser are offered, and the browser's own Split View shows the pair.
        var current = world.Session.CurrentTab!;
        Assert.True(await commands.RunAsync(CommandIds.SplitWith));
        var picker = world.Platform.Windows.Showing<TabPickerViewModel>()!;
        Assert.Equal(2, picker.Tabs.Count);
        Assert.DoesNotContain(picker.Tabs, t => t.Tab == current.Ref);
        var other = picker.Tabs.First();
        await picker.PickCommand.ExecuteAsync(other);
        await Wait.UntilAsync(() => extension.Commands.Any(c => c.Name == CommandNames.SplitCreate), "the split command");
        var split = extension.Commands.Single(c => c.Name == CommandNames.SplitCreate);
        Assert.Equal(current.Ref.Id, split.Args["tabId"]!.ToString());
        Assert.Equal(other.Tab.Id, split.Args["withTabId"]!.ToString());

        // Unsplit and swap act on the current tab once it is in a split, and not before.
        Assert.False(await commands.RunAsync(CommandIds.SplitSwap));
        var currentId = int.Parse(current.Ref.Id);
        var otherId = int.Parse(other.Tab.Id);
        extension.Tab(currentId)["splitWith"] = otherId;
        extension.Tab(otherId)["splitWith"] = currentId;
        await extension.SendSnapshotAsync();
        await Wait.UntilAsync(() => world.Session.CurrentTab?.Hints?.SplitWith is not null, "the split to be reported");
        Assert.True(await commands.RunAsync(CommandIds.SplitSwap));
        Assert.True(await commands.RunAsync(CommandIds.SplitRemove));
        await Wait.UntilAsync(() => extension.Commands.Any(c => c.Name == CommandNames.SplitRemove), "the unsplit command");
        Assert.Contains(extension.Commands, c => c.Name == CommandNames.SplitSwap);
    }

    [Fact]
    public async Task All_Boosts_can_be_switched_off_and_on_again_and_a_script_that_arrived_off_stays_off()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        var file = File.ReadAllBytes(Repository.Fixture("backup", "valid-v1.lifeboat.json"));
        var preview = world.Session.PreviewImport(file, merge: false);
        Assert.True(preview.IsOk, preview.Message);
        await world.Session.ApplyImportAsync(preview.Plan!);
        var boosts = world.Session.Document.Boosts!;
        Assert.NotEmpty(boosts);
        var scriptsOn = boosts.Where(b => b.JavascriptEnabled == true).Select(b => b.Id).ToList();

        Assert.True(await world.App.Commands.RunAsync(CommandIds.BoostsDisableAll));
        Assert.All(world.Session.Document.Boosts!, b => Assert.False(b.Enabled));

        Assert.True(await world.App.Commands.RunAsync(CommandIds.BoostsEnableAll));
        Assert.All(world.Session.Document.Boosts!, b => Assert.True(b.Enabled));
        // The switch for a Boost is not the switch for its script.
        Assert.Equal(scriptsOn, world.Session.Document.Boosts!.Where(b => b.JavascriptEnabled == true).Select(b => b.Id).ToList());
    }

    [Fact]
    public async Task Archive_idle_tabs_now_runs_the_check_at_once()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out _).StartAsync();
        world.AddSpace("Work", "chrome", period: ArchivePeriod.Hours12);
        chrome.SimOpenWindow([("Old", "https://old.example.com/"), ("Current", "https://current.example.com/")], active: 1);
        world.Clock.Advance(TimeSpan.FromHours(13));

        Assert.True(await world.App.Commands.RunAsync(CommandIds.ArchiveRunCheck));

        Assert.Equal(["https://current.example.com/"], world.Session.Tabs.Select(t => t.Url));
        Assert.Contains(world.Session.Archive.All(), e => e.Url == "https://old.example.com/" && e.Reason == ArchiveReason.Auto);
    }
}
