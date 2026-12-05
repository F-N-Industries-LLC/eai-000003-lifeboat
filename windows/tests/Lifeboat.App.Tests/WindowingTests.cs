using Lifeboat.App.Platform;
using Lifeboat.Core.Session;
using Lifeboat.Drivers;

namespace Lifeboat.App.Tests;

public class DockingTests
{
    private const string Chrome = FakePlatform.ChromePath;
    private const string Edge = FakePlatform.EdgePath;

    private static async Task<AppWorld> DockedAsync(string mode = "dockedLeft")
    {
        var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.AddSpace("Work", "chrome");
        world.Platform.Native.WorkArea = new WindowFrame(0, 0, 2560, 1400);
        world.Session.UpdateSettings(s => s.SidebarMode = mode);
        return world;
    }

    [Fact]
    public async Task A_floating_sidebar_is_docked_to_nothing()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.Platform.Native.Add(Chrome, "Docs - Google Chrome", new WindowFrame(600, 100, 1200, 800), foreground: true);

        Assert.Equal("floating", world.Sidebar.Mode);
        Assert.False(world.Sidebar.IsDocked);
        Assert.Null(world.App.Dock.Frame);
        Assert.Equal(0, world.App.Dock.Target);
    }

    [Fact]
    public async Task With_no_browser_window_the_docked_sidebar_has_nowhere_to_be_and_hides_until_one_appears()
    {
        await using var world = await DockedAsync();
        var frames = new List<WindowFrame?>();
        world.App.Dock.FrameChanged += frames.Add;
        Assert.Null(world.App.Dock.Frame);

        var window = world.Platform.Native.Add(Chrome, "Docs - Google Chrome", new WindowFrame(600, 100, 1200, 800));
        Assert.Equal(new WindowFrame(320, 100, 280, 800), world.App.Dock.Frame);

        world.Platform.Native.Minimize(window);
        Assert.Null(world.App.Dock.Frame);
        world.Platform.Native.Minimize(window, minimized: false);
        Assert.Equal(new WindowFrame(320, 100, 280, 800), world.App.Dock.Frame);

        world.Platform.Native.Remove(window);
        Assert.Null(world.App.Dock.Frame);
        Assert.Equal([new WindowFrame(320, 100, 280, 800), null, new WindowFrame(320, 100, 280, 800), null], frames);
    }

    [Fact]
    public async Task At_the_edge_of_the_screen_the_sidebar_sits_inside_the_browser_window_rather_than_off_screen()
    {
        await using var left = await DockedAsync();
        left.Platform.Native.Add(Chrome, "Docs - Google Chrome", new WindowFrame(100, 0, 1200, 900), foreground: true);
        Assert.Equal(new WindowFrame(100, 0, 280, 900), left.App.Dock.Frame);

        await using var right = await DockedAsync("dockedRight");
        right.Platform.Native.Add(Chrome, "Docs - Google Chrome", new WindowFrame(1500, 0, 1060, 900), foreground: true);
        Assert.Equal(new WindowFrame(2280, 0, 280, 900), right.App.Dock.Frame);
    }

    [Fact]
    public async Task On_a_scaled_screen_the_width_is_scaled_and_the_remembered_width_is_used()
    {
        await using var world = await DockedAsync();
        world.Platform.Native.Scale = 1.5;
        world.Platform.Native.Add(Chrome, "Docs - Google Chrome", new WindowFrame(900, 100, 1200, 800), foreground: true);
        Assert.Equal(new WindowFrame(480, 100, 420, 800), world.App.Dock.Frame);

        world.Preferences.SidebarWidth = 320;
        Assert.Equal(new WindowFrame(420, 100, 480, 800), world.App.Dock.Frame);
    }

    [Fact]
    public async Task The_sidebar_goes_with_the_browser_window_in_front_and_stays_put_when_another_app_comes_forward()
    {
        await using var world = await DockedAsync();
        var chrome = world.Platform.Native.Add(Chrome, "Docs - Google Chrome", new WindowFrame(600, 100, 1200, 800), foreground: true);
        var edge = world.Platform.Native.Add(Edge, "Food - Microsoft Edge", new WindowFrame(700, 300, 1000, 700));
        var notepad = world.Platform.Native.Add(@"C:\Windows\System32\notepad.exe", "Untitled - Notepad", new WindowFrame(0, 0, 800, 600), "Notepad");
        Assert.Equal(chrome, world.App.Dock.Target);

        world.Platform.Native.SetForeground(edge);
        Assert.Equal(edge, world.App.Dock.Target);
        Assert.Equal(new WindowFrame(420, 300, 280, 700), world.App.Dock.Frame);

        world.Platform.Native.SetForeground(notepad);
        Assert.Equal(edge, world.App.Dock.Target);
        Assert.Equal(new WindowFrame(420, 300, 280, 700), world.App.Dock.Frame);

        // Another window moving is none of the sidebar's business.
        world.Platform.Native.Move(chrome, new WindowFrame(0, 0, 1200, 800));
        Assert.Equal(new WindowFrame(420, 300, 280, 700), world.App.Dock.Frame);

        // The window it was on closes: it goes to the next browser window there is.
        world.Platform.Native.Remove(edge);
        Assert.Equal(chrome, world.App.Dock.Target);
    }

    [Fact]
    public async Task Only_a_real_window_of_a_connected_browser_is_docked_to()
    {
        await using var world = await DockedAsync();
        var native = world.Platform.Native;
        native.Add(@"C:\Program Files\BraveSoftware\Brave-Browser\Application\brave.exe", "Brave", new WindowFrame(0, 0, 1200, 800), foreground: true); // not connected
        native.Add(Chrome, "", new WindowFrame(0, 0, 1200, 800));                          // no title: a helper window
        native.Add(Chrome, "Tooltip", new WindowFrame(0, 0, 300, 40));                     // too small to be a browser window
        native.Add(Chrome, "Legacy", new WindowFrame(0, 0, 1200, 800), "IME");             // not a browser window class
        native.Add(@"C:\Tools\chrome.exe", "Impostor", new WindowFrame(0, 0, 1200, 800));  // another program with the same name
        Assert.Null(world.App.Dock.Frame);

        // Lifeboat's own windows and mini windows are never docked to either.
        var own = native.Add(Chrome, "Looks like a browser", new WindowFrame(0, 0, 1200, 800));
        world.App.IsOwnWindow = handle => handle == own;
        world.App.Dock.Recompute();
        Assert.Null(world.App.Dock.Frame);

        var real = native.Add(Chrome, "Docs - Google Chrome", new WindowFrame(600, 100, 1200, 800));
        Assert.Equal(real, world.App.Dock.Target);
    }

    [Fact]
    public async Task Switching_between_floating_and_docked_in_settings_takes_effect_at_once()
    {
        await using var world = await DockedAsync();
        world.Platform.Native.Add(Chrome, "Docs - Google Chrome", new WindowFrame(600, 100, 1200, 800), foreground: true);
        Assert.NotNull(world.App.Dock.Frame);

        world.Session.UpdateSettings(s => s.SidebarMode = "floating");
        Assert.Null(world.App.Dock.Frame);
        Assert.False(world.Sidebar.IsDocked);

        world.Session.UpdateSettings(s => s.SidebarMode = "dockedRight");
        Assert.Equal(new WindowFrame(1800, 100, 280, 800), world.App.Dock.Frame);
    }

    [Fact]
    public async Task The_browser_in_front_is_told_to_the_session_so_that_the_current_tab_is_the_one_the_user_sees()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out var chrome, out var edge).StartAsync();
        world.AddSpace("Work", "chrome");
        chrome.SimOpenWindow([("Docs", "https://docs.example.com/")]);
        edge.SimOpenWindow([("Food", "https://food.example.com/")]);
        var chromeWindow = world.Platform.Native.Add(Chrome, "Docs - Google Chrome", new WindowFrame(0, 0, 1200, 800));
        var edgeWindow = world.Platform.Native.Add(Edge, "Food - Microsoft Edge", new WindowFrame(0, 0, 1200, 800));

        world.Platform.Native.SetForeground(chromeWindow);
        Assert.Equal("https://docs.example.com/", world.Session.CurrentTab!.Url);
        Assert.Equal(Chrome, world.App.Foreground.ForegroundExecutable);

        world.Platform.Native.SetForeground(edgeWindow);
        Assert.Equal("https://food.example.com/", world.Session.CurrentTab!.Url);
        Assert.Equal(BrowserId.Edge, world.App.Resolver.ConnectedBrowserOf(Edge));
        Assert.Null(world.App.Resolver.ConnectedBrowserOf(@"C:\Tools\chrome.exe"));
        Assert.Null(world.App.Resolver.ConnectedBrowserOf(null));
    }
}

public class NativeMiniWindowTests
{
    private const string Chrome = FakePlatform.ChromePath;
    private static bool IsChrome(NativeWindow window) => window.ExecutablePath == Chrome && window.ClassName.StartsWith("Chrome_WidgetWin_", StringComparison.Ordinal);

    [Theory]
    [InlineData(1.0, 0, 0, 1920, 1040, 700, 160, 520, 720)]
    [InlineData(1.5, 0, 0, 2560, 1400, 890, 160, 780, 1080)]
    [InlineData(1.0, 1920, 0, 1280, 700, 2300, 0, 520, 700)]
    [InlineData(2.0, 0, 0, 800, 600, 0, 0, 800, 600)]
    public void A_mini_window_is_placed_in_the_middle_of_the_screen_the_pointer_is_on_and_never_larger_than_it(
        double scale, double x, double y, double width, double height, double expectedX, double expectedY, double expectedWidth, double expectedHeight)
    {
        var frame = MiniWindowPlacement.Default(new WindowFrame(x, y, width, height), scale);
        Assert.Equal(new WindowFrame(expectedX, expectedY, expectedWidth, expectedHeight), frame);
    }

    [Fact]
    public async Task The_window_a_browser_shows_after_being_asked_is_adopted_and_sized_and_older_windows_are_left_alone()
    {
        var native = new FakeNativeWindows();
        var clock = new ManualClock();
        var existing = native.Add(Chrome, "Docs - Google Chrome", new WindowFrame(0, 0, 1200, 800));
        nint created = 0;
        var polls = 0;
        var minis = new NativeMiniWindows(native, clock)
        {
            Delay = (_, _) =>
            {
                if (++polls == 3) created = native.Add(Chrome, "news.example.com", new WindowFrame(10, 10, 400, 300));
                return Task.CompletedTask;
            },
        };
        var before = minis.Before(IsChrome);
        Assert.Equal([existing], before);

        var tracked = await minis.AdoptNewAsync(BrowserId.Chrome, "https://news.example.com/", before, IsChrome, new WindowFrame(700, 160, 520, 720));

        Assert.Equal(created, tracked!.Handle);
        Assert.Equal(3, polls);
        Assert.Equal([(created, new WindowFrame(700, 160, 520, 720))], native.FramesSet);
        Assert.True(minis.IsMiniWindow(created));
        Assert.False(minis.IsMiniWindow(existing));
        Assert.Equal(clock.GetUtcNow(), tracked.OpenedAt);
        Assert.Equal(tracked, minis.Find(BrowserId.Chrome, "https://news.example.com"));
        Assert.Null(minis.Find(BrowserId.Edge, "https://news.example.com/"));
    }

    [Fact]
    public async Task When_no_window_appears_the_search_gives_up_after_its_time_and_tracks_nothing()
    {
        var native = new FakeNativeWindows();
        var waited = TimeSpan.Zero;
        var minis = new NativeMiniWindows(native, new ManualClock())
        {
            FindTimeout = TimeSpan.FromSeconds(2), PollInterval = TimeSpan.FromMilliseconds(250),
            Delay = (span, _) =>
            {
                waited += span;
                return Task.CompletedTask;
            },
        };

        var tracked = await minis.AdoptNewAsync(BrowserId.Chrome, "https://news.example.com/", minis.Before(IsChrome), IsChrome, new WindowFrame(0, 0, 520, 720));

        Assert.Null(tracked);
        Assert.Equal(TimeSpan.FromSeconds(2), waited);
        Assert.Empty(minis.Tracked);
        Assert.Empty(native.FramesSet);
    }

    [Fact]
    public async Task A_second_mini_window_is_not_mistaken_for_the_first_and_one_the_user_closed_is_forgotten()
    {
        var native = new FakeNativeWindows();
        var clock = new ManualClock();
        var minis = new NativeMiniWindows(native, clock) { Delay = (_, _) => Task.CompletedTask };
        var first = native.Add(Chrome, "one", new WindowFrame(0, 0, 400, 300));
        var one = await minis.AdoptNewAsync(BrowserId.Chrome, "https://one.example.com/", new HashSet<nint>(), IsChrome, new WindowFrame(0, 0, 520, 720));
        var before = minis.Before(IsChrome);
        var second = native.Add(Chrome, "two", new WindowFrame(0, 0, 400, 300));
        var two = await minis.AdoptNewAsync(BrowserId.Chrome, "https://two.example.com/", before, IsChrome, new WindowFrame(40, 40, 520, 720));

        Assert.Equal((first, second), (one!.Handle, two!.Handle));
        Assert.Equal(2, minis.Tracked.Count);

        native.Remove(first);
        minis.Prune();
        Assert.Equal(second, minis.Tracked.Single().Handle);
        Assert.True(minis.Close(first)); // Already gone counts as closed.
        Assert.True(minis.Close(second));
        Assert.Empty(minis.Tracked);
        Assert.Null(native.Get(second));
    }

    [Fact]
    public async Task Looking_at_a_mini_window_and_leaving_it_both_count_as_using_it()
    {
        var native = new FakeNativeWindows();
        var clock = new ManualClock();
        var minis = new NativeMiniWindows(native, clock) { Delay = (_, _) => Task.CompletedTask };
        var window = native.Add(Chrome, "one", new WindowFrame(0, 0, 400, 300));
        await minis.AdoptNewAsync(BrowserId.Chrome, "https://one.example.com/", new HashSet<nint>(), IsChrome, new WindowFrame(0, 0, 520, 720));
        var opened = clock.GetUtcNow();

        clock.Advance(TimeSpan.FromHours(1));
        minis.NoteForeground(window);
        Assert.Equal(opened + TimeSpan.FromHours(1), minis.Tracked.Single().LastUsed);

        clock.Advance(TimeSpan.FromHours(2));
        minis.NoteForeground(0x9999); // The user moves on to another window after two hours of reading.
        Assert.Equal(opened + TimeSpan.FromHours(3), minis.Tracked.Single().LastUsed);

        clock.Advance(TimeSpan.FromHours(1));
        minis.NoteForeground(0x8888);
        Assert.Equal(opened + TimeSpan.FromHours(3), minis.Tracked.Single().LastUsed);
        Assert.Equal(opened, minis.Tracked.Single().OpenedAt);
    }

    [Fact]
    public async Task With_idle_closing_set_to_never_nothing_is_closed_or_archived()
    {
        await using var world = await new PcWorld(Chrome).StartAsync(BrowserId.Chrome);
        nint appWindow = 0;
        world.WhileLookingForMiniWindow = () =>
        {
            if (appWindow == 0) appWindow = world.Platform.Native.Add(Chrome, "A page", new WindowFrame(30, 30, 500, 400));
        };
        await world.App.OpenLinksAsync(["https://news.example.com/article"], null);
        world.Session.UpdateSettings(s => s.MiniWindowIdleHours = 0);

        world.Clock.Advance(TimeSpan.FromDays(40));
        await world.App.MaintainAsync();

        Assert.NotNull(world.Platform.Native.Get(appWindow));
        Assert.Empty(world.Session.Archive.All());
    }

    [Fact]
    public async Task A_mini_window_the_paired_extension_reports_is_left_to_the_session_which_knows_the_page_it_shows_now()
    {
        // The session alone, without the app's timer, so that each half of the upkeep can be looked at.
        var chrome = FakeBrowserDriver.Chrome();
        await using var world = new AppWorld(chrome);
        await world.Session.StartAsync();
        await world.Session.CompleteSetupAsync([BrowserId.Chrome]);
        await world.Session.OpenLinkAsync("https://news.example.com/article", null);
        var native = world.Platform.Native.Add(Chrome, "Article", new WindowFrame(0, 0, 520, 720));
        await world.MiniWindows.AdoptNewAsync(BrowserId.Chrome, "https://news.example.com/article", new HashSet<nint>(), IsChrome, new WindowFrame(0, 0, 520, 720));
        var tab = world.Session.MiniWindows.Single().Tab!.Value;
        chrome.SimNavigate(tab, "Follow-up", "https://news.example.com/follow-up");

        world.Clock.Advance(TimeSpan.FromHours(7));
        Assert.Equal(0, world.MiniWindows.CloseIdle(world.Session));
        Assert.NotNull(world.Platform.Native.Get(native));
        Assert.Equal(0, world.Archive.Count());

        await world.Session.RunMaintenanceAsync();
        Assert.Equal("https://news.example.com/follow-up", world.Archive.All().Single().Url);
    }

    [Fact]
    public async Task The_driver_wrapper_passes_everything_but_a_mini_window_straight_through()
    {
        var chrome = FakeBrowserDriver.Chrome();
        var native = new FakeNativeWindows();
        var minis = new NativeMiniWindows(native, new ManualClock()) { Delay = (_, _) => Task.CompletedTask, FindTimeout = TimeSpan.FromMilliseconds(300) };
        var driver = new MiniWindowAwareDriver(chrome, minis, IsChrome);

        Assert.Same(chrome, driver.Inner);
        Assert.Equal(chrome.Descriptor, driver.Descriptor);
        Assert.True(await driver.IsInstalledAsync());
        Assert.Equal(2, (await driver.GetProfilesAsync()).Count);
        var opened = await driver.OpenAsync(new OpenRequest(new Uri("https://docs.example.com/")));
        Assert.Empty(native.FramesSet);
        Assert.Empty(minis.Tracked);
        await driver.NavigateAsync(opened.Tab!.Value, new Uri("https://docs.example.com/next"));
        Assert.Equal("https://docs.example.com/next", (await driver.SnapshotAsync()).Windows.Single().Tabs.Single().Url);
        // A browser without the extension has nothing to add to the sidebar, and says so instead of failing.
        Assert.False(driver.IsExtensionConnected);
        Assert.Empty(driver.Players);
        Assert.False(driver.ExtensionCapabilities.SplitView);

        // A mini window gets a frame even when the caller named none, and the same frame goes to the browser.
        await driver.OpenAsync(new OpenRequest(new Uri("https://news.example.com/"), null, new OpenPlacement.MiniWindow(null)));
        var call = chrome.Calls.OfType<FakeBrowserDriver.Call.Open>().Last();
        Assert.Equal(minis.DefaultFrame(), Assert.IsType<OpenPlacement.MiniWindow>(call.Request.Placement).Frame);
    }
}
