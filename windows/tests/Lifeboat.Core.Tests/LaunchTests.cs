using System.Diagnostics;
using System.Text.Json.Nodes;
using Lifeboat.Drivers;
using Lifeboat.Launch;
using Lifeboat.Pairing;

namespace Lifeboat.Tests;

public class BrowserCatalogTests
{
    [Fact]
    public void The_catalogue_lists_the_Chromium_family_and_no_Safari()
    {
        Assert.Equal(
            ["chrome", "edge", "brave", "vivaldi", "opera", "chrome-beta", "chrome-dev", "chrome-canary", "chromium"],
            WindowsBrowserCatalog.All.Select(b => b.Id.Value));
        Assert.All(WindowsBrowserCatalog.All, b => Assert.Equal(BrowserFamily.Chromium, b.Descriptor.Family));
        Assert.All(WindowsBrowserCatalog.All, b => Assert.True(b.Descriptor.Capabilities.ChromelessMiniWindow));
        Assert.All(WindowsBrowserCatalog.All, b => Assert.Equal("https", b.Descriptor.DownloadUrl!.Scheme));
        Assert.False(WindowsBrowserCatalog.IsOffered("safari"));
        Assert.False(WindowsBrowserCatalog.IsOffered("safari-technology-preview"));
        Assert.False(WindowsBrowserCatalog.IsOffered("orion"));
        Assert.True(WindowsBrowserCatalog.IsOffered("edge"));
        Assert.Null(WindowsBrowserCatalog.Find(BrowserId.Safari));
        Assert.False(WindowsBrowserCatalog.Find(BrowserId.Opera)!.SupportsProfiles);
        Assert.Equal(["Google\\Chrome", "Microsoft\\Edge", "BraveSoftware\\Brave-Browser", "Vivaldi", "Chromium"], WindowsBrowserCatalog.NativeMessagingVendorKeys);
    }

    [Fact]
    public void A_browser_is_found_through_App_Paths_first_then_in_its_usual_folders()
    {
        var registry = new FakeRegistry();
        var files = new FakeFileSystem();
        var locator = new BrowserLocator(registry, files, FakeEnvironment.Typical());
        var chrome = WindowsBrowserCatalog.Find(BrowserId.Chrome)!;
        Assert.Null(locator.FindExecutable(chrome));

        files.AddFile(@"C:\Users\sam\AppData\Local\Google\Chrome\Application\chrome.exe");
        Assert.Equal(@"C:\Users\sam\AppData\Local\Google\Chrome\Application\chrome.exe", locator.FindExecutable(chrome));
        files.AddFile(@"C:\Program Files\Google\Chrome\Application\chrome.exe");
        Assert.Equal(@"C:\Program Files\Google\Chrome\Application\chrome.exe", locator.FindExecutable(chrome));

        // A registered path wins, the current user's before the machine's; one that points nowhere is passed over.
        registry.SetString(RegistryHive.LocalMachine, WindowsBrowserCatalog.AppPathsKey + @"\chrome.exe", null, "\"D:\\Apps\\Chrome\\chrome.exe\"");
        Assert.Equal(@"C:\Program Files\Google\Chrome\Application\chrome.exe", locator.FindExecutable(chrome));
        files.AddFile(@"D:\Apps\Chrome\chrome.exe");
        Assert.Equal(@"D:\Apps\Chrome\chrome.exe", locator.FindExecutable(chrome));
        files.AddFile(@"E:\Mine\chrome.exe");
        registry.SetString(RegistryHive.CurrentUser, WindowsBrowserCatalog.AppPathsKey + @"\chrome.exe", null, @"E:\Mine\chrome.exe");
        Assert.Equal(@"E:\Mine\chrome.exe", locator.FindExecutable(chrome));
    }

    [Fact]
    public void Channels_that_share_chrome_exe_are_told_apart_by_folder_and_never_by_App_Paths()
    {
        var registry = new FakeRegistry();
        var files = new FakeFileSystem().AddFile(@"C:\Program Files\Google\Chrome\Application\chrome.exe");
        registry.SetString(RegistryHive.LocalMachine, WindowsBrowserCatalog.AppPathsKey + @"\chrome.exe", null, @"C:\Program Files\Google\Chrome\Application\chrome.exe");
        var locator = new BrowserLocator(registry, files, FakeEnvironment.Typical());

        Assert.NotNull(locator.FindExecutable(WindowsBrowserCatalog.Find(BrowserId.Chrome)!));
        foreach (var id in new[] { BrowserId.ChromeBeta, BrowserId.ChromeDev, BrowserId.ChromeCanary, BrowserId.Chromium })
            Assert.Null(locator.FindExecutable(WindowsBrowserCatalog.Find(id)!));

        files.AddFile(@"C:\Users\sam\AppData\Local\Google\Chrome SxS\Application\chrome.exe");
        Assert.Equal(@"C:\Users\sam\AppData\Local\Google\Chrome SxS\Application\chrome.exe", locator.FindExecutable(WindowsBrowserCatalog.Find(BrowserId.ChromeCanary)!));
        Assert.Null(locator.FindExecutable(WindowsBrowserCatalog.Find(BrowserId.ChromeBeta)!));
    }

    [Fact]
    public void A_path_with_an_unset_variable_expands_to_nothing_rather_than_to_a_wrong_place()
    {
        var locator = new BrowserLocator(new FakeRegistry(), new FakeFileSystem(), new FakeEnvironment().Set("ProgramFiles", @"C:\Program Files\"));
        Assert.Equal(@"C:\Program Files\X\y.exe", locator.Expand(@"%ProgramFiles%\X\y.exe"));
        Assert.Null(locator.Expand(@"%LocalAppData%\X\y.exe"));
        Assert.Equal(@"C:\plain\path.exe", locator.Expand(@"C:\plain\path.exe"));
        Assert.Equal("100%", locator.Expand("100%"));
    }

    [Fact]
    public void Profiles_are_read_from_Local_State_with_the_names_the_user_sees()
    {
        const string localState = """
            {"profile":{"info_cache":{
              "Profile 2":{"name":"Side project","gaia_name":"Sam"},
              "Default":{"name":"Personal"},
              "Profile 1":{"name":"Company","user_name":"sam@example.com"},
              "Profile 10":{"name":""},
              "Guest Profile":{"name":"Guest"},
              "System Profile":{"name":"System"}
            },"last_used":"Profile 1"},"other":1}
            """;
        var profiles = ChromiumProfiles.Parse(localState);
        Assert.Equal(
            [new BrowserProfile("Default", "Personal"), new BrowserProfile("Profile 1", "Company"), new BrowserProfile("Profile 2", "Side project"), new BrowserProfile("Profile 10", "Profile 10")],
            profiles);

        Assert.Empty(ChromiumProfiles.Parse("{not json"));
        Assert.Empty(ChromiumProfiles.Parse("[]"));
        Assert.Empty(ChromiumProfiles.Parse("""{"profile":{"info_cache":[]}}"""));
        Assert.Empty(ChromiumProfiles.Parse("""{"profile":7}"""));

        var files = new FakeFileSystem().AddFile(@"C:\Users\sam\AppData\Local\Microsoft\Edge\User Data\Local State", localState);
        var locator = new BrowserLocator(new FakeRegistry(), files, FakeEnvironment.Typical());
        Assert.Equal(4, locator.Profiles(WindowsBrowserCatalog.Find(BrowserId.Edge)!).Count);
        Assert.Empty(locator.Profiles(WindowsBrowserCatalog.Find(BrowserId.Chrome)!)); // No Local State there.
        Assert.Empty(locator.Profiles(WindowsBrowserCatalog.Find(BrowserId.Opera)!)); // Opera has no targetable profiles.
    }
}

public class CommandLineTests
{
    private static readonly Uri Page = new("https://example.com/a path?q=1&r=two words#frag");

    [Fact]
    public void A_tab_a_new_window_and_a_launch_are_built_exactly()
    {
        Assert.Equal([], ChromiumCommandLine.Launch());
        Assert.Equal(["--profile-directory=Profile 1"], ChromiumCommandLine.Launch("Profile 1"));
        Assert.Equal(["https://example.com/a%20path?q=1&r=two%20words#frag"], ChromiumCommandLine.OpenTab(Page));
        Assert.Equal(["--profile-directory=Default", "https://example.com/a%20path?q=1&r=two%20words#frag"], ChromiumCommandLine.OpenTab(Page, "Default"));
        Assert.Equal(["--new-window", "https://example.com/"], ChromiumCommandLine.NewWindow(new Uri("https://example.com")));
        Assert.Equal(["--profile-directory=Profile 1", "--new-window", "https://example.com/"], ChromiumCommandLine.NewWindow(new Uri("https://example.com"), "Profile 1"));
    }

    [Fact]
    public void A_mini_window_is_an_app_window_of_the_standard_size_placed_only_when_asked()
    {
        var url = new Uri("https://news.example.com/article");
        Assert.Equal(["--app=https://news.example.com/article", "--window-size=520,720"], ChromiumCommandLine.MiniWindow(url));
        Assert.Equal(
            ["--profile-directory=Profile 1", "--app=https://news.example.com/article", "--window-size=600,801", "--window-position=-1200,41"],
            ChromiumCommandLine.MiniWindow(url, "Profile 1", new WindowFrame(-1200.4, 40.5, 600.2, 800.5)));
        Assert.Equal(["--app=https://news.example.com/article", "--window-size=200,150", "--window-position=0,0"],
            ChromiumCommandLine.MiniWindow(url, null, new WindowFrame(0, 0, 10, 10))); // Never too small to use.
        Assert.Equal((520, 720), (ChromiumCommandLine.MiniWindowWidth, ChromiumCommandLine.MiniWindowHeight));
    }

    [Fact]
    public void An_open_request_maps_to_the_right_command_line_and_a_browser_without_profiles_gets_no_profile_switch()
    {
        var url = new Uri("https://example.com/");
        Assert.Equal(["https://example.com/"], ChromiumCommandLine.For(new OpenRequest(url)));
        Assert.Equal(["https://example.com/"], ChromiumCommandLine.For(new OpenRequest(url, Placement: new OpenPlacement.Tab(new WindowRef(BrowserId.Chrome, "7")))));
        Assert.Equal(["--profile-directory=Profile 1", "--new-window", "https://example.com/"], ChromiumCommandLine.For(new OpenRequest(url, "Profile 1", new OpenPlacement.NewWindow())));
        Assert.Equal(["--app=https://example.com/", "--window-size=520,720"], ChromiumCommandLine.For(new OpenRequest(url, Placement: new OpenPlacement.MiniWindow())));
        Assert.Equal(["--new-window", "https://example.com/"], ChromiumCommandLine.For(new OpenRequest(url, "Profile 1", new OpenPlacement.NewWindow()), supportsProfiles: false));
    }

    [Theory]
    [InlineData("file:///C:/Windows/system.ini")]
    [InlineData("javascript:alert(1)")]
    [InlineData("chrome://settings")]
    [InlineData("ftp://example.com/file")]
    public void Only_web_addresses_are_ever_put_on_a_command_line(string address)
    {
        Assert.Throws<ArgumentException>(() => ChromiumCommandLine.OpenTab(new Uri(address)));
        Assert.Throws<ArgumentException>(() => ChromiumCommandLine.MiniWindow(new Uri(address)));
        Assert.Throws<ArgumentException>(() => ChromiumCommandLine.NewWindow(new Uri(address)));
    }

    [Fact]
    public void An_address_can_never_become_a_switch()
    {
        // Uri normalises: whatever the text, the argument starts with the scheme.
        var odd = ChromiumCommandLine.OpenTab(new Uri("https://example.com/ --remote-debugging-port=9222 \"x\""));
        var only = Assert.Single(odd);
        Assert.StartsWith("https://example.com/", only);
        Assert.DoesNotContain(' ', only);
        Assert.DoesNotContain('"', only);
    }

    [Theory]
    [InlineData("--remote-debugging-port=9222")]
    [InlineData("..")]
    [InlineData("Default\\..\\..")]
    [InlineData("a/b")]
    [InlineData("C:evil")]
    [InlineData("quo\"te")]
    [InlineData("")]
    [InlineData("  ")]
    [InlineData("new\nline")]
    public void A_profile_directory_that_is_not_a_plain_folder_name_is_refused(string profile)
    {
        Assert.Throws<ArgumentException>(() => ChromiumCommandLine.Launch(profile));
        Assert.Throws<ArgumentException>(() => ChromiumCommandLine.OpenTab(new Uri("https://example.com/"), profile));
    }

    [Theory]
    [InlineData("plain", "plain")]
    [InlineData("two words", "\"two words\"")]
    [InlineData("", "\"\"")]
    [InlineData("--profile-directory=Profile 1", "\"--profile-directory=Profile 1\"")]
    [InlineData("say \"hi\"", "\"say \\\"hi\\\"\"")]
    [InlineData(@"C:\Program Files\App\", "\"C:\\Program Files\\App\\\\\"")]
    [InlineData(@"C:\NoSpaces\App\", @"C:\NoSpaces\App\")]
    [InlineData("a\\\"b c", "\"a\\\\\\\"b c\"")]
    public void Arguments_are_quoted_by_the_Windows_rules(string argument, string quoted) =>
        Assert.Equal(quoted, ChromiumCommandLine.Quote([argument]));

    [Fact]
    public void The_whole_command_line_reads_as_it_would_be_typed()
    {
        Assert.Equal(
            "\"C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe\" \"--profile-directory=Profile 1\" --new-window https://example.com/",
            ChromiumCommandLine.CommandLine(@"C:\Program Files\Google\Chrome\Application\chrome.exe", ChromiumCommandLine.NewWindow(new Uri("https://example.com/"), "Profile 1")));
    }
}

public class WindowsBrowserLauncherTests
{
    private static (IReadOnlyList<WindowsBrowserLauncher> Launchers, FakeProcessRunner Processes, FakeFileSystem Files) Machine()
    {
        var files = new FakeFileSystem().AddFile(PairedWorld.ChromeExe).AddFile(@"C:\Users\sam\AppData\Local\Programs\Opera\opera.exe");
        var processes = new FakeProcessRunner();
        return (WindowsBrowsers.CreateLaunchers(new FakeRegistry(), files, FakeEnvironment.Typical(), processes), processes, files);
    }

    [Fact]
    public async Task There_is_one_launcher_per_catalogued_browser_and_it_knows_whether_the_browser_is_installed_and_running()
    {
        var (launchers, processes, _) = Machine();
        Assert.Equal(WindowsBrowserCatalog.All.Select(b => b.Id), launchers.Select(l => l.Browser.Id));
        var chrome = launchers.Single(l => l.Browser.Id == BrowserId.Chrome);
        var edge = launchers.Single(l => l.Browser.Id == BrowserId.Edge);

        Assert.True(await chrome.IsInstalledAsync());
        Assert.False(await edge.IsInstalledAsync());
        Assert.False(await chrome.IsRunningAsync());
        processes.SetRunning(PairedWorld.ChromeExe, true);
        Assert.True(await chrome.IsRunningAsync());
        Assert.False(await edge.IsRunningAsync());
        Assert.Equal(PairedWorld.ChromeExe, chrome.ExecutablePath);
        Assert.Null(edge.ExecutablePath);
    }

    [Fact]
    public async Task Launch_starts_the_browser_once_and_open_starts_it_with_the_exact_arguments()
    {
        var (launchers, processes, _) = Machine();
        var chrome = launchers.Single(l => l.Browser.Id == BrowserId.Chrome);

        await chrome.LaunchAsync();
        await chrome.LaunchAsync(); // Already running: nothing more is started.
        await chrome.OpenAsync(new OpenRequest(new Uri("https://example.com/"), "Profile 1", new OpenPlacement.NewWindow()));
        await chrome.OpenAsync(new OpenRequest(new Uri("https://news.example.com/a"), Placement: new OpenPlacement.MiniWindow()));

        Assert.Equal(
            [
                (PairedWorld.ChromeExe, ""),
                (PairedWorld.ChromeExe, "--profile-directory=Profile 1|--new-window|https://example.com/"),
                (PairedWorld.ChromeExe, "--app=https://news.example.com/a|--window-size=520,720"),
            ],
            processes.Started.Select(s => (s.FileName, string.Join('|', s.Arguments))));
        Assert.Equal(
            "\"C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe\" --app=https://news.example.com/a --window-size=520,720",
            chrome.DescribeOpen(new OpenRequest(new Uri("https://news.example.com/a"), Placement: new OpenPlacement.MiniWindow())));
    }

    [Fact]
    public async Task A_browser_that_is_not_installed_or_a_request_that_cannot_be_put_on_a_command_line_is_a_driver_error_and_starts_nothing()
    {
        var (launchers, processes, _) = Machine();
        var edge = launchers.Single(l => l.Browser.Id == BrowserId.Edge);
        var chrome = launchers.Single(l => l.Browser.Id == BrowserId.Chrome);
        var opera = launchers.Single(l => l.Browser.Id == BrowserId.Opera);

        Assert.Equal(DriverErrorKind.NotInstalled, (await Assert.ThrowsAsync<DriverException>(() => edge.LaunchAsync())).Kind);
        Assert.Equal(DriverErrorKind.NotInstalled, (await Assert.ThrowsAsync<DriverException>(() => edge.OpenAsync(new OpenRequest(new Uri("https://example.com/"))))).Kind);
        Assert.Null(edge.DescribeOpen(new OpenRequest(new Uri("https://example.com/"))));
        Assert.Equal(DriverErrorKind.Failed, (await Assert.ThrowsAsync<DriverException>(() => chrome.OpenAsync(new OpenRequest(new Uri("file:///C:/x.html"))))).Kind);
        Assert.Equal(DriverErrorKind.Failed, (await Assert.ThrowsAsync<DriverException>(() => chrome.OpenAsync(new OpenRequest(new Uri("https://example.com/"), "--bad")))).Kind);
        Assert.Empty(processes.Started);

        // Opera has no profile switch: the profile is left out rather than passed wrongly.
        await opera.OpenAsync(new OpenRequest(new Uri("https://example.com/"), "Profile 1"));
        Assert.Equal(["https://example.com/"], processes.Started.Single().Arguments);
    }

    [Fact]
    public async Task A_Space_on_a_browser_this_PC_does_not_have_is_shown_as_not_installed_with_a_control_to_pick_another()
    {
        // The whole Windows stack: launchers, extension-backed drivers, session.
        await using var paired = new PairedWorld();
        await paired.Session.CompleteSetupAsync([BrowserId.Chrome]);
        var onSafari = paired.World.Session.Edit(e => Lifeboat.Core.Sidebar.SpaceEditing.Create(e, "From my Mac", "safari"));
        var pin = paired.World.AddPin(onSafari, "Mail", "https://mail.example.com/");

        var info = await paired.Session.GetSpaceBrowserInfoAsync(onSafari.Id);
        Assert.Equal(("Safari is not installed on this PC.", Lifeboat.Core.Session.FixKind.PickAnotherBrowser), (info.Problem, info.Fix!.Kind));
        Assert.Equal([BrowserId.Chrome, BrowserId.Edge], info.Alternatives.Select(a => a.Id)); // The installed ones only.

        var error = await Assert.ThrowsAsync<Lifeboat.Core.Session.LifeboatException>(() => paired.Session.OpenItemAsync(pin.Id));
        Assert.Equal((Lifeboat.Core.Session.LifeboatError.BrowserNotInstalled, Lifeboat.Core.Session.FixKind.PickAnotherBrowser), (error.Error, error.Fix!.Kind));
        Assert.Empty(paired.Processes.Started);

        paired.Session.SetSpaceHome(onSafari.Id, "chrome");
        await paired.Session.OpenItemAsync(pin.Id);
        Assert.Equal((PairedWorld.ChromeExe, "https://mail.example.com/"), (paired.Processes.Started.Single().FileName, paired.Processes.Started.Single().Arguments[^1]));
    }
}

public class NativeHostInstallerTests
{
    private const string Id = "abcdefghijklmnopabcdefghijklmnop";
    private const string HostExe = @"C:\Program Files\Lifeboat\lifeboat-host.exe";

    [Fact]
    public void Installing_writes_the_manifest_beside_the_host_and_one_registry_key_per_browser_vendor()
    {
        var registry = new FakeRegistry();
        var files = new FakeFileSystem();
        var installer = new NativeHostInstaller(registry, files);

        var keys = installer.Install(HostExe, [Id]);

        Assert.Equal(
            [
                @"Software\Google\Chrome\NativeMessagingHosts\com.lifeboat.host",
                @"Software\Microsoft\Edge\NativeMessagingHosts\com.lifeboat.host",
                @"Software\BraveSoftware\Brave-Browser\NativeMessagingHosts\com.lifeboat.host",
                @"Software\Vivaldi\NativeMessagingHosts\com.lifeboat.host",
                @"Software\Chromium\NativeMessagingHosts\com.lifeboat.host",
            ], keys);
        const string manifestPath = @"C:\Program Files\Lifeboat\com.lifeboat.host.json";
        Assert.All(keys, key => Assert.Equal(manifestPath, registry.GetString(RegistryHive.CurrentUser, key)));
        Assert.All(keys, key => Assert.Null(registry.GetString(RegistryHive.LocalMachine, key))); // Per user: no administrator rights needed.

        var manifest = JsonNode.Parse(files.Files[manifestPath])!;
        Assert.Equal(("com.lifeboat.host", HostExe, "stdio"), (manifest["name"]!.GetValue<string>(), manifest["path"]!.GetValue<string>(), manifest["type"]!.GetValue<string>()));
        Assert.Equal([$"chrome-extension://{Id}/"], manifest["allowed_origins"]!.AsArray().Select(o => o!.GetValue<string>()));
        Assert.False(string.IsNullOrEmpty(manifest["description"]!.GetValue<string>()));

        Assert.True(installer.IsInstalled(WindowsBrowserCatalog.Find(BrowserId.Chrome)!));
        Assert.True(installer.IsInstalled(WindowsBrowserCatalog.Find(BrowserId.ChromeCanary)!)); // Shares Chrome's key.
        Assert.False(installer.IsInstalled(WindowsBrowserCatalog.Find(BrowserId.Opera)!)); // The protocol names no key for Opera.
    }

    [Fact]
    public void Uninstalling_removes_the_keys_and_the_manifest_and_installing_twice_is_harmless()
    {
        var registry = new FakeRegistry();
        var files = new FakeFileSystem();
        var installer = new NativeHostInstaller(registry, files);
        installer.Install(HostExe, [Id]);
        installer.Install(HostExe, [Id, "ponmlkjihgfedcbaponmlkjihgfedcba", Id]);
        Assert.Equal(5, registry.Values.Count);
        Assert.Equal(2, JsonNode.Parse(files.Files[NativeHostInstaller.ManifestPath(HostExe)])!["allowed_origins"]!.AsArray().Count);

        installer.Uninstall(HostExe);

        Assert.Empty(registry.Values);
        Assert.Empty(files.Files);
        Assert.False(installer.IsInstalled(WindowsBrowserCatalog.Find(BrowserId.Chrome)!));
    }

    [Fact]
    public void Only_real_extension_ids_are_allowed_origins()
    {
        Assert.Throws<ArgumentException>(() => NativeHostInstaller.ManifestJson(HostExe, []));
        Assert.Throws<ArgumentException>(() => NativeHostInstaller.ManifestJson(HostExe, ["short"]));
        Assert.Throws<ArgumentException>(() => NativeHostInstaller.ManifestJson(HostExe, ["ABCDEFGHIJKLMNOPABCDEFGHIJKLMNOP"]));
        Assert.Throws<ArgumentException>(() => NativeHostInstaller.ManifestJson(HostExe, ["abcdefghijklmnopabcdefghijklmno*"]));
        Assert.Equal([$"chrome-extension://{Id}/"], NativeHostInstaller.AllowedOrigins([Id]));
        Assert.Equal("lifeboat-host.exe", NativeHostInstaller.HostExecutableName);
        Assert.Equal(@"Software\Google\Chrome\NativeMessagingHosts\com.lifeboat.host", NativeHostInstaller.RegistryKeyPath(@"Google\Chrome"));
    }

    [Fact]
    public async Task The_real_host_process_relays_between_its_standard_streams_and_the_apps_pipe()
    {
        // lifeboat-host is started the way a browser starts it: the extension's origin as an argument,
        // framed messages on its standard input and output.
        var hostDll = HostDll();
        Assert.True(File.Exists(hostDll), hostDll);
        var pipeName = "lb-" + Guid.NewGuid().ToString("N")[..8];
        using var world = new World();
        var launchers = WindowsBrowsers.CreateLaunchers(new FakeRegistry(), new FakeFileSystem().AddFile(PairedWorld.ChromeExe), FakeEnvironment.Typical(), new FakeProcessRunner());
        var chrome = new ExtensionBrowserDriver(launchers.Single(l => l.Browser.Id == BrowserId.Chrome));
        world.Session.AddDriver(chrome);
        await using var listener = new NamedPipePairingListener(pipeName);
        await using var server = new PairingServer(world.Session, listener, new FakeConfirmation(true), new InMemoryPairingTokenStore(), [chrome]);
        server.Start();

        // On Windows the browser runs lifeboat-host.exe itself, so the test does too. Elsewhere the
        // dll is run by the dotnet host (on Windows the test process is testhost.exe, which is not one).
        var hostExe = Path.ChangeExtension(hostDll, ".exe");
        var runExe = OperatingSystem.IsWindows() && File.Exists(hostExe);
        var start = new ProcessStartInfo(runExe ? hostExe : DotnetHost())
        {
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false,
        };
        if (!runExe) start.ArgumentList.Add(hostDll);
        start.ArgumentList.Add($"chrome-extension://{Id}/");
        start.Environment["LIFEBOAT_PAIRING_PIPE"] = pipeName;
        using var host = Process.Start(start)!;
        try
        {
            var toHost = host.StandardInput.BaseStream;
            var fromHost = host.StandardOutput.BaseStream;
            await MessageFraming.WriteAsync(toHost, new PairingMessage(MessageTypes.Hello, new JsonObject
            {
                ["extensionVersion"] = "1.0.0", ["browser"] = "chrome", ["capabilities"] = new JsonObject(), ["token"] = null, ["profileHint"] = null,
            }, id: "h").ToUtf8());
            await toHost.FlushAsync();

            var seen = new List<string>();
            while (!seen.Contains(MessageTypes.PairConfirmed))
            {
                var frame = await MessageFraming.ReadAsync(fromHost, PairingProtocol.MaxBytesTowardsExtension).WaitAsync(TimeSpan.FromSeconds(20));
                if (frame is null) Assert.Fail("The host closed its output. It wrote: " + await host.StandardError.ReadToEndAsync().WaitAsync(TimeSpan.FromSeconds(5)));
                seen.Add(PairingMessage.TryParse(frame)!.Type);
            }
            Assert.Contains(MessageTypes.Welcome, seen);
            await Wait.UntilAsync(() => server.IsPaired(BrowserId.Chrome), "paired through the real host");
            Assert.Equal($"chrome-extension://{Id}/", server.Connections.Single().Origin);

            // The browser closes the port: the host exits by itself.
            host.StandardInput.Close();
            await host.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(20));
            Assert.Equal(0, host.ExitCode);
        }
        finally
        {
            if (!host.HasExited) host.Kill(entireProcessTree: true);
        }
    }

    private static string DotnetHost()
    {
        var self = Environment.ProcessPath!;
        if (Path.GetFileNameWithoutExtension(self).Equals("dotnet", StringComparison.OrdinalIgnoreCase)) return self;
        return Environment.GetEnvironmentVariable("DOTNET_HOST_PATH") is { Length: > 0 } host ? host : "dotnet";
    }

    private static string HostDll()
    {
        // tests/Lifeboat.Core.Tests/bin/<configuration>/<framework>/ -> src/Lifeboat.Host/bin/<configuration>/<framework>/
        var output = new DirectoryInfo(AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar));
        var framework = output.Name;
        var configuration = output.Parent!.Name;
        var windows = output.Parent.Parent!.Parent!.Parent!.Parent!.FullName;
        return Path.Combine(windows, "src", "Lifeboat.Host", "bin", configuration, framework, "lifeboat-host.dll");
    }
}

/// <summary>The fake the whole suite stands on must itself behave like a browser.</summary>
public class FakeBrowserDriverTests
{
    [Fact]
    public async Task It_reports_windows_tabs_and_the_front_window_and_never_a_private_window()
    {
        var chrome = FakeBrowserDriver.Chrome();
        var first = chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/")], active: 1);
        var second = chrome.SimOpenWindow([("C", "https://c.example.com/")]);
        chrome.SimOpenWindow([("Secret", "https://secret.example.com/")], isPrivate: true);

        var snapshot = await chrome.SnapshotAsync();

        Assert.Equal([first.Ref, second.Ref], snapshot.Windows.Select(w => w.Ref));
        Assert.Equal([false, true], snapshot.Windows.Select(w => w.IsFrontmost));
        Assert.Equal([false, true], snapshot.Windows[0].Tabs.Select(t => t.IsActive));
        Assert.Equal([0, 1], snapshot.Windows[0].Tabs.Select(t => t.Index));
        Assert.Equal(chrome.State, snapshot);
    }

    [Fact]
    public async Task Every_change_is_announced_to_subscribers_until_they_unsubscribe()
    {
        var chrome = FakeBrowserDriver.Chrome();
        var events = new List<BrowserEvent>();
        var subscription = chrome.Subscribe(events.Add);
        var window = chrome.SimOpenWindow([("A", "https://a.example.com/")]);
        var tab = chrome.SimOpenTab(window.Ref, "B", "https://b.example.com/")!.Value;
        chrome.SimNavigate(tab, "B2", "https://b.example.com/2");
        chrome.SimCloseTab(tab);
        chrome.SimQuit();
        chrome.SimLaunch();
        chrome.SimSetAccess(AccessStatus.Denied);

        Assert.Equal(4, events.TakeWhile(e => e is BrowserEvent.SnapshotChanged).Count());
        Assert.Contains(events, e => e is BrowserEvent.Quit);
        Assert.Contains(events, e => e is BrowserEvent.Launched);
        Assert.Equal(new BrowserEvent.AccessChanged(BrowserId.Chrome, AccessStatus.Denied), events[^1]);

        subscription.Dispose();
        var count = events.Count;
        chrome.SimOpenWindow([("C", "https://c.example.com/")]);
        Assert.Equal(count, events.Count);
        await Task.CompletedTask;
    }

    [Fact]
    public async Task Access_follows_the_users_answer_and_nothing_can_be_done_without_it()
    {
        var chrome = FakeBrowserDriver.Chrome(access: AccessStatus.NotDetermined);
        chrome.SimSetAccess(AccessStatus.NotDetermined, answerWhenAsked: AccessStatus.Denied);
        Assert.Equal(AccessStatus.NotDetermined, await chrome.GetAccessStatusAsync());
        Assert.Equal(AccessStatus.Denied, await chrome.RequestAccessAsync());
        Assert.Equal(AccessStatus.Denied, await chrome.RequestAccessAsync()); // A refusal is not asked about again.

        Assert.Equal(DriverErrorKind.AccessDenied, (await Assert.ThrowsAsync<DriverException>(() => chrome.SnapshotAsync())).Kind);
        Assert.Equal(DriverErrorKind.AccessDenied, (await Assert.ThrowsAsync<DriverException>(() => chrome.OpenAsync(new OpenRequest(new Uri("https://example.com/"))))).Kind);

        var missing = FakeBrowserDriver.Edge(installed: false, running: false);
        Assert.Equal(AccessStatus.NotInstalled, await missing.GetAccessStatusAsync());
        Assert.Equal(DriverErrorKind.NotInstalled, (await Assert.ThrowsAsync<DriverException>(() => missing.LaunchAsync())).Kind);
    }

    [Fact]
    public async Task Opening_honours_placement_profile_and_activation_and_starts_the_browser_when_needed()
    {
        var chrome = FakeBrowserDriver.Chrome(running: false);
        var url = new Uri("https://example.com/one");

        var first = await chrome.OpenAsync(new OpenRequest(url, "Profile 1"));
        Assert.True(chrome.State.IsRunning);
        Assert.Equal("Profile 1", chrome.ProfileOf(first.Window!.Value));
        var second = await chrome.OpenAsync(new OpenRequest(new Uri("https://example.com/two"), Placement: new OpenPlacement.Tab(first.Window), Activate: false));
        Assert.Equal(first.Window, second.Window);
        Assert.Equal([true, false], chrome.State.Windows.Single().Tabs.Select(t => t.IsActive));
        var third = await chrome.OpenAsync(new OpenRequest(new Uri("https://example.com/three"), Placement: new OpenPlacement.NewWindow()));
        Assert.NotEqual(first.Window, third.Window);
        var mini = await chrome.OpenAsync(new OpenRequest(new Uri("https://example.com/mini"), Placement: new OpenPlacement.MiniWindow()));
        var miniWindow = chrome.State.Windows.Single(w => w.Ref == mini.Window);
        Assert.Equal((WindowKind.App, new WindowFrame(200, 120, 520, 720)), (miniWindow.Kind, miniWindow.Frame));

        var missing = new TabRef(BrowserId.Chrome, "w9", "t99");
        Assert.Equal(DriverErrorKind.TabNotFound, (await Assert.ThrowsAsync<DriverException>(() => chrome.FocusAsync(missing))).Kind);
        Assert.Equal(DriverErrorKind.WindowNotFound, (await Assert.ThrowsAsync<DriverException>(() => chrome.CloseAsync(new WindowRef(BrowserId.Chrome, "w9")))).Kind);
    }

    [Fact]
    public async Task Closing_the_last_tab_closes_its_window_and_a_failure_can_be_staged_for_any_operation()
    {
        var chrome = FakeBrowserDriver.Chrome();
        var window = chrome.SimOpenWindow([("A", "https://a.example.com/"), ("B", "https://b.example.com/")], active: 0);
        await chrome.CloseAsync(window.Tabs[0].Ref);
        Assert.True(chrome.State.Windows.Single().Tabs.Single().IsActive); // The neighbour takes over.
        await chrome.CloseAsync(window.Tabs[1].Ref);
        Assert.Empty(chrome.State.Windows);

        chrome.SimFail(FakeBrowserDriver.Operation.Open, new DriverException(DriverErrorKind.TimedOut));
        Assert.Equal(DriverErrorKind.TimedOut, (await Assert.ThrowsAsync<DriverException>(() => chrome.OpenAsync(new OpenRequest(new Uri("https://example.com/"))))).Kind);
        chrome.SimFail(FakeBrowserDriver.Operation.Open, null);
        await chrome.OpenAsync(new OpenRequest(new Uri("https://example.com/")));
        Assert.Equal(4, chrome.Calls.Count);
    }
}
