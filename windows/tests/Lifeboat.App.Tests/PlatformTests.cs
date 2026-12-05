using System.Text.Json.Nodes;
using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Session;
using Lifeboat.Drivers;
using Lifeboat.Launch;

namespace Lifeboat.App.Tests;

public class VirtualKeyTests
{
    [Theory]
    [InlineData("A", 0x41)]
    [InlineData("Z", 0x5A)]
    [InlineData("0", 0x30)]
    [InlineData("9", 0x39)]
    [InlineData("F1", 0x70)]
    [InlineData("F12", 0x7B)]
    [InlineData("Space", 0x20)]
    [InlineData("Return", 0x0D)]
    [InlineData("[", 0xDB)]
    [InlineData("]", 0xDD)]
    [InlineData("Left", 0x25)]
    public void A_key_name_maps_to_its_virtual_key_and_back(string key, int code)
    {
        Assert.Equal(code, VirtualKeys.CodeOf(key));
        Assert.Equal(key, VirtualKeys.KeyOf(code));
    }

    [Fact]
    public void A_shortcut_becomes_a_chord_with_the_same_modifiers_and_back()
    {
        var shortcut = Shortcut.Parse("Ctrl+Alt+Shift+D")!.Value;
        var chord = VirtualKeys.ToChord(shortcut);
        Assert.Equal(new KeyChord(HotkeyModifiers.Control | HotkeyModifiers.Alt | HotkeyModifiers.Shift, 'D'), chord);
        Assert.Equal(shortcut.ForWindows(), VirtualKeys.ToShortcut(chord!.Value));
    }

    [Fact]
    public void Every_default_shortcut_of_every_command_can_be_registered_as_a_hotkey()
    {
        foreach (var command in CommandRegistry.Catalog.Where(c => c.DefaultShortcut is not null))
        {
            Assert.NotNull(Shortcut.Parse(command.DefaultShortcut!));
            var shortcut = Shortcut.Parse(command.DefaultShortcut!)!.Value;
            Assert.True(VirtualKeys.ToChord(shortcut) is not null, $"{command.Id}: {command.DefaultShortcut}");
            Assert.True(shortcut.IsUsableGlobally, command.Id);
            Assert.False(shortcut.IsReservedByWindows, command.Id);
        }
    }

    [Fact]
    public void A_number_pad_digit_reads_as_the_digit_and_a_press_with_the_Windows_key_is_not_a_shortcut()
    {
        Assert.Equal("7", VirtualKeys.KeyOf(0x67));
        Assert.Null(VirtualKeys.ToShortcut(new KeyChord(HotkeyModifiers.Win | HotkeyModifiers.Control, 'K')));
        Assert.Null(VirtualKeys.ToShortcut(new KeyChord(HotkeyModifiers.Control, 0x11))); // Ctrl on its own
        Assert.Null(VirtualKeys.CodeOf("NoSuchKey"));
    }
}

public class HotkeyTests
{
    private static KeyChord Chord(string shortcut) => VirtualKeys.ToChord(Shortcut.Parse(shortcut)!.Value)!.Value;

    [Fact]
    public async Task At_start_every_system_wide_shortcut_is_registered_and_pressing_one_runs_its_command()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();

        var expected = world.App.Commands.Shortcuts.GlobalHotkeys().Count;
        Assert.True(expected >= 15);
        Assert.Equal(expected, world.Platform.Hotkeys.Registered.Count);
        Assert.Empty(world.App.Hotkeys.Failures);

        Assert.True(world.Platform.Hotkeys.Press(Chord("Ctrl+Alt+Space")));
        Assert.Same(world.App.CommandBar, world.Windows.Showing<CommandBarViewModel>());
        Assert.False(world.Platform.Hotkeys.Press(Chord("Ctrl+Alt+F9")));
    }

    [Fact]
    public async Task A_shortcut_another_app_holds_is_reported_for_its_command_and_the_rest_still_work()
    {
        await using var world = AppWorld.WithChromeAndEdge(out _, out _);
        world.Platform.Hotkeys.Taken.Add(Chord("Ctrl+Alt+S"));
        await world.StartAsync();

        var failure = Assert.Single(world.App.Hotkeys.Failures);
        Assert.Equal(CommandIds.SidebarToggle, failure.CommandId);
        Assert.Contains("already taken", failure.Message);
        Assert.DoesNotContain(world.Platform.Hotkeys.Registered.Values, c => c == Chord("Ctrl+Alt+S"));
        Assert.Contains(world.Platform.Hotkeys.Registered.Values, c => c == Chord("Ctrl+Alt+Space"));
    }

    [Fact]
    public async Task Rebinding_a_command_releases_the_old_key_and_takes_the_new_one()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();

        world.App.Commands.SetShortcut(CommandIds.SidebarToggle, Shortcut.Parse("Ctrl+Alt+B"));

        Assert.DoesNotContain(world.Platform.Hotkeys.Registered.Values, c => c == Chord("Ctrl+Alt+S"));
        Assert.Contains(world.Platform.Hotkeys.Registered.Values, c => c == Chord("Ctrl+Alt+B"));
        world.Sidebar.IsVisible = false;
        world.Platform.Hotkeys.Press(Chord("Ctrl+Alt+B"));
        Assert.True(world.Sidebar.IsVisible);
    }

    [Fact]
    public async Task Switching_a_feature_off_releases_its_keys_and_switching_it_on_takes_them_again()
    {
        await using var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        Assert.Contains(world.Platform.Hotkeys.Registered.Values, c => c == Chord("Ctrl+Alt+C"));

        world.Session.SetModuleEnabled(Modules.QuickKeys, false);
        Assert.DoesNotContain(world.Platform.Hotkeys.Registered.Values, c => c == Chord("Ctrl+Alt+C"));
        Assert.Contains(world.Platform.Hotkeys.Registered.Values, c => c == Chord("Ctrl+Alt+Space"));

        world.Session.SetModuleEnabled(Modules.QuickKeys, true);
        Assert.Contains(world.Platform.Hotkeys.Registered.Values, c => c == Chord("Ctrl+Alt+C"));
    }

    [Fact]
    public async Task Stopping_the_app_releases_every_key_and_the_keyboard_hook()
    {
        var world = await AppWorld.WithChromeAndEdge(out _, out _).StartAsync();
        world.Session.UpdateSettings(s => s.CommandBarReplacesNewTab = true);
        Assert.True(world.Platform.Hook.IsInstalled);

        await world.DisposeAsync();

        Assert.Empty(world.Platform.Hotkeys.Registered);
        Assert.False(world.Platform.Hook.IsInstalled);
    }
}

public class DefaultBrowserRegistrationTests
{
    private const string Exe = FakePlatform.ExePath;

    [Fact]
    public void Registering_writes_a_browser_entry_a_ProgID_and_capabilities_for_http_and_https_under_the_current_user()
    {
        var registry = new FakeRegistry();
        var registration = new DefaultBrowserRegistration(registry, Exe);
        Assert.False(registration.IsRegistered);

        registration.Register();

        string? Value(string key, string? name = null) => registry.GetString(RegistryHive.CurrentUser, key, name);
        Assert.Equal("Lifeboat", Value(@"Software\Clients\StartMenuInternet\Lifeboat"));
        Assert.Equal($"\"{Exe}\"", Value(@"Software\Clients\StartMenuInternet\Lifeboat\shell\open\command"));
        Assert.Equal("Lifeboat", Value(@"Software\Clients\StartMenuInternet\Lifeboat\Capabilities", "ApplicationName"));
        Assert.Equal("LifeboatURL", Value(@"Software\Clients\StartMenuInternet\Lifeboat\Capabilities\URLAssociations", "http"));
        Assert.Equal("LifeboatURL", Value(@"Software\Clients\StartMenuInternet\Lifeboat\Capabilities\URLAssociations", "https"));
        Assert.Equal("Lifeboat", Value(@"Software\Clients\StartMenuInternet\Lifeboat\Capabilities\StartMenu", "StartMenuInternet"));
        Assert.Equal("", Value(@"Software\Classes\LifeboatURL", "URL Protocol"));
        Assert.Equal($"\"{Exe}\" --link -- \"%1\"", Value(@"Software\Classes\LifeboatURL\shell\open\command"));
        Assert.Equal(@"Software\Clients\StartMenuInternet\Lifeboat\Capabilities", Value(@"Software\RegisteredApplications", "Lifeboat"));
        Assert.True(registration.IsRegistered);
        // Per user only: nothing needs an administrator.
        Assert.All(registry.Values.Keys, k => Assert.StartsWith("hkcu\\", k, StringComparison.OrdinalIgnoreCase));
    }

    [Fact]
    public void The_link_command_puts_the_address_after_a_double_dash_so_that_an_address_can_never_be_read_as_a_switch()
    {
        var command = new DefaultBrowserRegistration(new FakeRegistry(), Exe).OpenCommand;
        Assert.EndsWith("--link -- \"%1\"", command);
        Assert.True(command.IndexOf(" -- ", StringComparison.Ordinal) < command.IndexOf("%1", StringComparison.Ordinal));
    }

    [Fact]
    public void Unregistering_removes_everything_it_wrote_and_nothing_else()
    {
        var registry = new FakeRegistry();
        registry.SetString(RegistryHive.CurrentUser, @"Software\RegisteredApplications", "Other Browser", @"Software\Clients\StartMenuInternet\Other\Capabilities");
        registry.SetString(RegistryHive.CurrentUser, @"Software\Classes\OtherURL", null, "Other link");
        var before = registry.Values.ToDictionary(p => p.Key, p => p.Value);
        var registration = new DefaultBrowserRegistration(registry, Exe);
        registration.Register();

        registration.Unregister();

        Assert.False(registration.IsRegistered);
        Assert.Equal(before, registry.Values.ToDictionary(p => p.Key, p => p.Value));
    }

    [Fact]
    public void Lifeboat_is_the_default_only_when_Windows_says_so_for_both_http_and_https()
    {
        var registry = new FakeRegistry();
        var registration = new DefaultBrowserRegistration(registry, Exe);
        registration.Register();
        Assert.False(registration.IsDefault); // Registering does not make it the default: only the user can, in Settings.

        const string choice = @"Software\Microsoft\Windows\Shell\Associations\UrlAssociations\{0}\UserChoice";
        registry.SetString(RegistryHive.CurrentUser, string.Format(choice, "http"), "ProgId", "LifeboatURL");
        Assert.False(registration.IsDefault);
        registry.SetString(RegistryHive.CurrentUser, string.Format(choice, "https"), "ProgId", "LifeboatURL");
        Assert.True(registration.IsDefault);
        registry.SetString(RegistryHive.CurrentUser, string.Format(choice, "https"), "ProgId", "ChromeHTML");
        Assert.False(registration.IsDefault);
    }

    [Fact]
    public void After_the_app_moved_registering_again_points_every_entry_at_the_new_place()
    {
        var registry = new FakeRegistry();
        new DefaultBrowserRegistration(registry, @"C:\Old\Lifeboat.exe").Register();
        var moved = new DefaultBrowserRegistration(registry, Exe);
        Assert.False(moved.IsRegistered);

        moved.Register();

        Assert.True(moved.IsRegistered);
        Assert.DoesNotContain(registry.Values.Values, v => v.Contains(@"C:\Old", StringComparison.Ordinal));
    }
}

public class StartAtLoginTests
{
    [Fact]
    public void Turning_it_on_writes_one_Run_value_that_starts_Lifeboat_in_the_background_and_turning_it_off_removes_it()
    {
        var registry = new FakeRegistry();
        var start = new StartAtLogin(registry, FakePlatform.ExePath);
        Assert.False(start.IsEnabled);

        start.SetEnabled(true);
        Assert.True(start.IsEnabled);
        Assert.Equal($"\"{FakePlatform.ExePath}\" --background",
            registry.GetString(RegistryHive.CurrentUser, @"Software\Microsoft\Windows\CurrentVersion\Run", "Lifeboat"));

        start.SetEnabled(false);
        Assert.False(start.IsEnabled);
        Assert.Empty(registry.Values);
    }

    [Fact]
    public void Repair_follows_a_moved_app_and_never_turns_it_on_by_itself()
    {
        var registry = new FakeRegistry();
        new StartAtLogin(registry, FakePlatform.ExePath).Repair();
        Assert.Empty(registry.Values);

        new StartAtLogin(registry, @"C:\Old\Lifeboat.exe").SetEnabled(true);
        var start = new StartAtLogin(registry, FakePlatform.ExePath);
        start.Repair();
        Assert.Equal(start.Command, registry.GetString(RegistryHive.CurrentUser, StartAtLogin.RunKey, StartAtLogin.ValueName));
    }
}

public class NativeHostSetupTests
{
    private static (NativeHostSetup Setup, FakeRegistry Registry, FakeFileSystem Files) Make(params string[] installed)
    {
        var registry = new FakeRegistry();
        var files = new FakeFileSystem().AddFile(FakePlatform.HostPath);
        foreach (var path in installed) files.AddFile(path);
        var locator = new BrowserLocator(registry, files, FakeEnvironment.Typical());
        return (new NativeHostSetup(registry, files, locator, ExtensionIds.Load(), FakePlatform.HostPath), registry, files);
    }

    [Fact]
    public void The_manifest_is_written_beside_the_host_and_allows_exactly_the_extension_in_the_shared_id_file()
    {
        var (setup, _, files) = Make(FakePlatform.ChromePath);

        setup.EnsureInstalled();

        var manifest = JsonNode.Parse(files.ReadAllText(setup.ManifestPath)!)!;
        Assert.Equal(@"C:\Users\sam\AppData\Local\Programs\Lifeboat\com.lifeboat.host.json", setup.ManifestPath);
        Assert.Equal("com.lifeboat.host", manifest["name"]!.GetValue<string>());
        Assert.Equal(FakePlatform.HostPath, manifest["path"]!.GetValue<string>());
        Assert.Equal("stdio", manifest["type"]!.GetValue<string>());
        var id = JsonNode.Parse(File.ReadAllText(Path.Combine(Repository.Root, "shared", "schema", "extension-id.json")))!["chrome"]!.GetValue<string>();
        Assert.Equal([$"chrome-extension://{id}/"], manifest["allowed_origins"]!.AsArray().Select(n => n!.GetValue<string>()));
        Assert.Equal([$"chrome-extension://{id}/"], setup.AllowedOrigins);
    }

    [Fact]
    public void A_key_is_written_for_every_installed_browser_that_can_pair_and_for_no_other()
    {
        var (setup, registry, _) = Make(FakePlatform.ChromePath, FakePlatform.EdgePath);

        var written = setup.EnsureInstalled();

        Assert.Equal(2, written.Count);
        Assert.Equal(setup.ManifestPath, registry.GetString(RegistryHive.CurrentUser, @"Software\Google\Chrome\NativeMessagingHosts\com.lifeboat.host"));
        Assert.Equal(setup.ManifestPath, registry.GetString(RegistryHive.CurrentUser, @"Software\Microsoft\Edge\NativeMessagingHosts\com.lifeboat.host"));
        Assert.Null(registry.GetString(RegistryHive.CurrentUser, @"Software\BraveSoftware\Brave-Browser\NativeMessagingHosts\com.lifeboat.host"));
        Assert.All(registry.Values.Keys, k => Assert.StartsWith("hkcu\\", k, StringComparison.OrdinalIgnoreCase));

        var status = setup.Status();
        Assert.True(status.Single(s => s.Browser == BrowserId.Chrome) is { IsInstalled: true, CanPair: true, IsRegistered: true, Note: null });
        Assert.True(status.Single(s => s.Browser == BrowserId.Brave) is { IsInstalled: false, IsRegistered: false });
        var opera = status.Single(s => s.Browser == BrowserId.Opera);
        Assert.False(opera.CanPair);
        Assert.Contains("cannot pair", opera.Note);
    }

    [Fact]
    public void Running_it_again_after_a_browser_was_installed_covers_that_browser_too()
    {
        var (setup, registry, files) = Make(FakePlatform.ChromePath);
        setup.EnsureInstalled();
        Assert.Null(registry.GetString(RegistryHive.CurrentUser, @"Software\Microsoft\Edge\NativeMessagingHosts\com.lifeboat.host"));

        files.AddFile(FakePlatform.EdgePath);
        setup.EnsureInstalled();

        Assert.NotNull(registry.GetString(RegistryHive.CurrentUser, @"Software\Microsoft\Edge\NativeMessagingHosts\com.lifeboat.host"));
    }

    [Fact]
    public void With_no_browser_installed_or_no_host_beside_the_app_nothing_is_written_and_the_reason_is_given()
    {
        var (none, registry, files) = Make();
        Assert.Empty(none.EnsureInstalled());
        Assert.Empty(registry.Values);
        Assert.Null(none.Problem);

        files.DeleteFile(FakePlatform.HostPath);
        files.AddFile(FakePlatform.ChromePath);
        Assert.Empty(none.EnsureInstalled());
        Assert.Empty(registry.Values);
        Assert.Contains("lifeboat-host.exe is missing", none.Problem);
    }

    [Fact]
    public void Removing_takes_away_the_keys_and_the_manifest()
    {
        var (setup, registry, files) = Make(FakePlatform.ChromePath, FakePlatform.EdgePath);
        setup.EnsureInstalled();

        setup.Remove();

        Assert.Empty(registry.Values);
        Assert.False(files.FileExists(setup.ManifestPath));
        Assert.True(files.FileExists(FakePlatform.HostPath));
    }
}

public class ExtensionIdTests
{
    [Fact]
    public void The_ids_built_into_the_app_are_the_ones_in_the_shared_schema_file()
    {
        var shared = JsonNode.Parse(File.ReadAllText(Path.Combine(Repository.Root, "shared", "schema", "extension-id.json")))!.AsObject();
        var ids = ExtensionIds.Load();

        Assert.Equal(shared.Select(p => p.Value!.GetValue<string>()).Distinct(), ids.All);
        Assert.Equal(shared["chrome"]!.GetValue<string>(), ids.For("chrome"));
        Assert.All(ids.All, id => Assert.True(ExtensionIds.IsValid(id)));
    }

    [Fact]
    public void More_ids_can_be_added_for_a_development_build_and_anything_that_is_not_an_id_is_ignored()
    {
        const string dev = "abcdefghijklmnopabcdefghijklmnop";
        var ids = ExtensionIds.Parse("""{"chrome":"efcphpecpdebelncgmhnidioodogjocl"}""", ["not-an-id", dev], $" {dev} , ponmlkjihgfedcbaponmlkjihgfedcba, ../../evil ");

        Assert.Equal(["efcphpecpdebelncgmhnidioodogjocl", dev, "ponmlkjihgfedcbaponmlkjihgfedcba"], ids.All);
        Assert.False(ExtensionIds.IsValid("EFCPHPECPDEBELNCGMHNIDIOODOGJOCL"));
        Assert.False(ExtensionIds.IsValid("efcphpecpdebelncgmhnidioodogjoc"));
        Assert.Empty(ExtensionIds.Parse("not json").All);
    }

    [Fact]
    public void The_store_page_is_the_Chrome_Web_Store_unless_a_browser_has_a_listing_of_its_own()
    {
        var ids = ExtensionIds.Parse("""{"chrome":"efcphpecpdebelncgmhnidioodogjocl"}""");
        Assert.Equal("https://chromewebstore.google.com/detail/efcphpecpdebelncgmhnidioodogjocl", ids.Listing(BrowserId.Chrome)!.ToString());
        Assert.Equal(ids.Listing(BrowserId.Chrome), ids.Listing(BrowserId.Edge));
        Assert.Null(ids.Listing(BrowserId.Safari));

        var withEdge = ExtensionIds.Parse("""{"chrome":"efcphpecpdebelncgmhnidioodogjocl","edge":"abcdefghijklmnopabcdefghijklmnop"}""");
        Assert.Equal("https://microsoftedge.microsoft.com/addons/detail/abcdefghijklmnopabcdefghijklmnop", withEdge.Listing(BrowserId.Edge)!.ToString());
        Assert.Null(ExtensionIds.Parse("{}").Listing(BrowserId.Chrome));
    }
}

public class LinkHandoffTests
{
    [Fact]
    public void A_link_from_Windows_arrives_after_the_link_switch_and_a_double_dash()
    {
        var request = LaunchRequest.Parse(["--link", "--", "https://example.com/a?b=c#d"]);
        Assert.Equal(["https://example.com/a?b=c#d"], request.Links);
        Assert.False(request.Background);
        Assert.Empty(request.Ignored);
    }

    [Fact]
    public void Several_links_plain_links_and_the_background_switch_are_understood()
    {
        var request = LaunchRequest.Parse(["https://a.example/", "--background", "http://b.example/x", "  "]);
        Assert.Equal(["https://a.example/", "http://b.example/x"], request.Links);
        Assert.True(request.Background);
    }

    [Theory]
    [InlineData("--unregister")]
    [InlineData("--register")]
    [InlineData("--background")]
    [InlineData("--quit")]
    public void After_the_double_dash_nothing_is_a_switch_so_a_crafted_address_cannot_make_Lifeboat_do_anything(string crafted)
    {
        var request = LaunchRequest.Parse(["--link", "--", crafted]);
        Assert.False(request.Unregister);
        Assert.False(request.Register);
        Assert.False(request.Background);
        Assert.False(request.Quit);
        Assert.Empty(request.Links);
        Assert.Equal([crafted], request.Ignored);
    }

    [Theory]
    [InlineData("file:///C:/Windows/System32/calc.exe")]
    [InlineData("javascript:alert(1)")]
    [InlineData("C:\\Users\\sam\\page.html")]
    [InlineData("ms-settings:defaultapps")]
    [InlineData("https://")]
    [InlineData("example.com")]
    [InlineData("--profile-directory=Default")]
    public void Only_absolute_http_and_https_addresses_are_links(string text)
    {
        Assert.False(LaunchRequest.IsLink(text));
        Assert.Empty(LaunchRequest.Parse(["--link", "--", text]).Links);
    }

    [Fact]
    public void A_message_survives_the_trip_and_one_from_another_version_or_with_other_content_is_refused_or_cleaned()
    {
        var message = new HandoffMessage(["https://zoom.us/j/1", "http://example.com/"], false, new SourceApp("slack.exe", "Slack"));
        var read = HandoffMessage.FromJson(message.ToJson())!;
        Assert.Equal(message.Links, read.Links);
        Assert.False(read.Background);
        Assert.Equal(message.Source, read.Source);

        Assert.Null(HandoffMessage.FromJson("""{"v":2,"links":["https://example.com/"]}"""));
        Assert.Null(HandoffMessage.FromJson("[]"));
        Assert.Null(HandoffMessage.FromJson("not json"));
        var cleaned = HandoffMessage.FromJson("""{"v":1,"links":["file:///etc/passwd",7,"https://ok.example/"],"background":true,"source":{"id":""}}""")!;
        Assert.Equal(["https://ok.example/"], cleaned.Links);
        Assert.True(cleaned.Background);
        Assert.Null(cleaned.Source);
    }

    [Fact]
    public async Task A_second_launch_hands_its_link_to_the_running_instance_over_the_pipe()
    {
        var name = "lifeboat-test-" + Guid.NewGuid().ToString("N")[..12];
        await using var server = new HandoffServer(name);
        var received = new TaskCompletionSource<HandoffMessage>(TaskCreationOptions.RunContinuationsAsynchronously);
        server.Received += received.SetResult;
        server.Start();

        var sent = new HandoffMessage(["https://github.com/acme/app"], false, new SourceApp("slack.exe", "Slack"));
        Assert.True(await HandoffClient.SendAsync(sent, name, TimeSpan.FromSeconds(5)));

        var got = await received.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(sent.Links, got.Links);
        Assert.Equal(sent.Source, got.Source);
    }

    [Fact]
    public async Task The_running_instance_takes_one_hand_off_after_another()
    {
        var name = "lifeboat-test-" + Guid.NewGuid().ToString("N")[..12];
        await using var server = new HandoffServer(name);
        var links = new List<string>();
        var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        server.Received += m =>
        {
            lock (links)
            {
                links.AddRange(m.Links);
                if (links.Count == 5) done.SetResult();
            }
        };
        server.Start();

        for (var i = 0; i < 5; i++)
            Assert.True(await HandoffClient.SendAsync(new HandoffMessage([$"https://example.com/{i}"], false, null), name, TimeSpan.FromSeconds(5)));

        await done.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(Enumerable.Range(0, 5).Select(i => $"https://example.com/{i}"), links.Order());
    }

    [Fact]
    public async Task With_no_instance_listening_the_hand_off_fails_quickly_instead_of_hanging()
    {
        var sent = await HandoffClient.SendAsync(new HandoffMessage(["https://example.com/"], false, null),
            "lifeboat-test-nobody-" + Guid.NewGuid().ToString("N")[..8], TimeSpan.FromMilliseconds(300));
        Assert.False(sent);
    }

    [Fact]
    public async Task The_first_instance_runs_and_a_later_one_hands_over_and_leaves()
    {
        var request = LaunchRequest.Parse(["--link", "--", "https://example.com/"]);
        Assert.Equal(StartupAction.RunAsPrimary, await Startup.DecideAsync(request, null, new FakeInstanceLock(free: true), _ => Task.FromResult(false)));

        HandoffMessage? sent = null;
        var action = await Startup.DecideAsync(request, new SourceApp("outlook.exe", "Outlook"), new FakeInstanceLock(free: false), m =>
        {
            sent = m;
            return Task.FromResult(true);
        });
        Assert.Equal(StartupAction.HandedOff, action);
        Assert.Equal(["https://example.com/"], sent!.Links);
        Assert.Equal("Outlook", sent.Source!.DisplayName);
    }

    [Fact]
    public async Task When_the_running_instance_never_answers_a_link_is_opened_directly_rather_than_dropped()
    {
        var attempts = 0;
        Task<bool> Fail(HandoffMessage _)
        {
            attempts++;
            return Task.FromResult(false);
        }
        var busy = new FakeInstanceLock(free: false);

        var withLink = await Startup.DecideAsync(LaunchRequest.Parse(["https://example.com/"]), null, busy, Fail, delay: _ => Task.CompletedTask);
        Assert.Equal(StartupAction.OpenDirectly, withLink);
        Assert.Equal(3, attempts);

        var plain = await Startup.DecideAsync(LaunchRequest.Empty, null, busy, Fail, delay: _ => Task.CompletedTask);
        Assert.Equal(StartupAction.HandedOff, plain);
    }

    [Fact]
    public async Task The_lock_freed_while_waiting_makes_this_instance_the_one_that_runs()
    {
        var instance = new FakeInstanceLock(free: false);
        var action = await Startup.DecideAsync(LaunchRequest.Empty, null, instance, _ => Task.FromResult(false), delay: _ =>
        {
            instance.Free = true;
            return Task.CompletedTask;
        });
        Assert.Equal(StartupAction.RunAsPrimary, action);
    }

    [Fact]
    public async Task Register_and_unregister_are_done_by_the_process_asked_and_need_no_running_instance()
    {
        var busy = new FakeInstanceLock(free: false);
        Assert.Equal(StartupAction.Unregister, await Startup.DecideAsync(LaunchRequest.Parse(["--unregister"]), null, busy, _ => Task.FromResult(true)));
        Assert.Equal(StartupAction.Register, await Startup.DecideAsync(LaunchRequest.Parse(["--register"]), null, busy, _ => Task.FromResult(true)));
        Assert.False(busy.Held);
    }

    [Fact]
    public async Task Quit_asks_the_running_instance_to_stop_and_waits_until_it_has()
    {
        // What the installer runs before it replaces or removes the app's files: Lifeboat.exe --quit.
        var request = LaunchRequest.Parse(["--quit"]);
        Assert.True(request.Quit);
        var running = new FakeInstanceLock(free: false);
        Assert.Equal(StartupAction.Quit, await Startup.DecideAsync(request, null, running, _ => Task.FromResult(true)));
        Assert.False(running.Held);

        var sent = new List<HandoffMessage>();
        var waits = 0;
        var stopped = await Startup.QuitRunningAsync(running, message =>
        {
            sent.Add(message);
            return Task.FromResult(true);
        }, delay: _ =>
        {
            // The running instance lets go of the lock a moment after it was asked.
            if (++waits == 3) running.Free = true;
            return Task.CompletedTask;
        });

        Assert.True(stopped);
        Assert.True(Assert.Single(sent).Quit); // Asked once it was heard, not again and again.
        Assert.Equal(3, waits);

        // The message survives the pipe, and an ordinary message never means "quit".
        Assert.True(HandoffMessage.FromJson(sent[0].ToJson())!.Quit);
        Assert.False(HandoffMessage.FromJson(new HandoffMessage(["https://example.com/"], false, null).ToJson())!.Quit);
        Assert.DoesNotContain("quit", new HandoffMessage([], true, null).ToJson());
    }

    [Fact]
    public async Task Quit_with_nothing_running_is_done_at_once_and_a_Lifeboat_that_will_not_stop_is_reported()
    {
        var sends = 0;
        Task<bool> Send(HandoffMessage _)
        {
            sends++;
            return Task.FromResult(false);
        }

        Assert.True(await Startup.QuitRunningAsync(new FakeInstanceLock(free: true), Send));
        Assert.Equal(0, sends);

        var clock = new ManualClock(DateTimeOffset.Parse("2026-03-01T10:00:00Z"));
        var stuck = new FakeInstanceLock(free: false);
        var stopped = await Startup.QuitRunningAsync(stuck, Send, TimeSpan.FromSeconds(2), span =>
        {
            clock.Advance(span);
            return Task.CompletedTask;
        }, clock);
        Assert.False(stopped);
        Assert.Equal(10, sends); // Every 200 ms for 2 seconds: it never answered, so it was asked each time.
    }

    [Fact]
    public async Task The_running_app_stops_when_it_is_asked_to_quit()
    {
        await using var world = await new PcWorld(FakePlatform.ChromePath).StartAsync(BrowserId.Chrome);
        var quits = 0;
        world.App.QuitRequested += () => quits++;

        world.App.Receive(new HandoffMessage([], false, null));
        Assert.Equal(0, quits);
        world.App.Receive(new HandoffMessage([], true, null) { Quit = true });
        Assert.Equal(1, quits);
    }

    [Fact]
    public void The_source_app_is_the_app_in_front_when_the_link_arrives_and_never_Lifeboat_itself()
    {
        var slack = new ForegroundApp(@"C:\Users\sam\AppData\Local\slack\app-4.0\slack.exe", "Slack", 77);
        Assert.Equal(new SourceApp("slack.exe", "Slack"), SourceAppResolver.FromForeground(slack, FakePlatform.ExePath));

        var unnamed = new ForegroundApp(@"C:\Tools\notes.exe", null, 78);
        Assert.Equal(new SourceApp("notes.exe", "notes"), SourceAppResolver.FromForeground(unnamed, FakePlatform.ExePath));

        Assert.Null(SourceAppResolver.FromForeground(new ForegroundApp(FakePlatform.ExePath, "Lifeboat", 79), FakePlatform.ExePath));
        Assert.Null(SourceAppResolver.FromForeground(null, FakePlatform.ExePath));
        Assert.Null(SourceAppResolver.FromForeground(new ForegroundApp("", null, 80), FakePlatform.ExePath));
    }

    [Fact]
    public void The_pipe_is_named_for_the_user_with_nothing_in_the_name_that_a_path_could_abuse()
    {
        Assert.Equal("lifeboat-app-sam", HandoffEndpoint.PipeName("Sam"));
        Assert.Equal("lifeboat-app-corp_sam.lee", HandoffEndpoint.PipeName(@"CORP\sam.lee"));
        Assert.Equal("lifeboat-app-user", HandoffEndpoint.PipeName(""));
        Assert.Equal("lifeboat-app-sam-instance", HandoffEndpoint.LockName("sam"));
    }

    [Fact]
    public void Only_one_process_holds_the_instance_lock_at_a_time()
    {
        var name = "lifeboat-test-lock-" + Guid.NewGuid().ToString("N")[..12];
        using var first = new MutexInstanceLock(name);
        Assert.True(first.TryAcquire());
        Assert.True(first.TryAcquire());

        var second = false;
        var thread = new Thread(() =>
        {
            using var other = new MutexInstanceLock(name);
            second = other.TryAcquire();
        });
        thread.Start();
        thread.Join();
        Assert.False(second);
    }

    [Fact]
    public void The_instance_lock_outlives_the_thread_that_took_it_and_is_free_once_disposed()
    {
        // A mutex is passed on when the thread that took it ends. The app takes the lock on whatever
        // thread start-up happens to be on, so the lock must not depend on that thread staying alive.
        var name = "lifeboat-test-lock-" + Guid.NewGuid().ToString("N")[..12];
        var first = new MutexInstanceLock(name);
        var taken = false;
        var taker = new Thread(() => taken = first.TryAcquire());
        taker.Start();
        taker.Join();
        Assert.True(taken);

        bool TryFromAnotherThread()
        {
            var got = false;
            var thread = new Thread(() =>
            {
                using var other = new MutexInstanceLock(name);
                got = other.TryAcquire();
            });
            thread.Start();
            thread.Join();
            return got;
        }

        Assert.False(TryFromAnotherThread());
        first.Dispose();
        first.Dispose();
        Assert.True(TryFromAnotherThread());
    }
}

public class ThemeAndPreferenceTests
{
    [Theory]
    [InlineData("#E5484D", false)]
    [InlineData("#E5484D", true)]
    [InlineData("#FFD60A", false)]
    [InlineData("#FFD60A", true)]
    [InlineData("#0A84FF", false)]
    [InlineData("#111111", true)]
    [InlineData("#FFFFFF", false)]
    [InlineData(null, false)]
    public void Whatever_the_Space_colour_the_text_stays_readable_on_the_tinted_sidebar(string? color, bool dark)
    {
        var palette = ThemePalette.Create(color, dark, isHighContrast: false);

        Assert.True(Rgb.Contrast(Rgb.Parse(palette.Text), Rgb.Parse(palette.Tint)) >= 7, "text on tint");
        Assert.True(Rgb.Contrast(Rgb.Parse(palette.SubtleText), Rgb.Parse(palette.Tint)) >= 4.5, "subtle text on tint");
        Assert.True(Rgb.Contrast(Rgb.Parse(palette.OnAccent), Rgb.Parse(palette.Accent)) >= 4.5, "text on the accent");
        Assert.True(Rgb.Contrast(Rgb.Parse(palette.Text), Rgb.Parse(palette.Selected)) >= 4.5, "text on the selected row");
        Assert.Equal(dark, palette.IsDark);
        Assert.Equal(color ?? ThemePalette.DefaultAccent, palette.Accent);
    }

    [Fact]
    public void In_high_contrast_the_system_colours_are_used_and_a_bad_colour_falls_back_to_the_default()
    {
        Assert.True(ThemePalette.Create("#E5484D", isDark: false, isHighContrast: true).UseSystemColors);
        Assert.False(ThemePalette.Create("#E5484D", isDark: false, isHighContrast: false).UseSystemColors);
        Assert.Equal(ThemePalette.DefaultAccent, ThemePalette.Create("tomato", false, false).Accent);
        Assert.Equal(21, Rgb.Contrast(Rgb.Parse("#000000"), Rgb.Parse("#FFFFFF")), 3);
        Assert.False(Rgb.TryParse("#12345", out _));
        Assert.False(Rgb.TryParse("#GGGGGG", out _));
    }

    [Fact]
    public void Window_preferences_are_remembered_in_their_own_file_and_survive_a_restart()
    {
        using var directory = new TempDirectory();
        var preferences = ShellPreferences.In(directory.Path);
        Assert.True(preferences.ShowInTaskbar);
        Assert.True(preferences.SidebarVisible);
        Assert.Equal(280, preferences.SidebarWidth);
        Assert.Null(preferences.FloatingFrame);
        var changes = 0;
        preferences.Changed += () => changes++;

        preferences.ShowInTaskbar = false;
        preferences.SidebarWidth = 9999;
        preferences.FloatingFrame = new WindowFrame(40, 60, 300, 800);
        preferences.ShowInTaskbar = false; // No change: nothing written, nobody told.

        Assert.Equal(3, changes);
        var again = ShellPreferences.In(directory.Path);
        Assert.False(again.ShowInTaskbar);
        Assert.Equal(ShellPreferences.MaxSidebarWidth, again.SidebarWidth);
        Assert.Equal(new WindowFrame(40, 60, 300, 800), again.FloatingFrame);
        // It is not part of the data file that travels to other devices.
        Assert.False(File.Exists(Path.Combine(directory.Path, "lifeboat.json")));
    }

    [Fact]
    public void An_unreadable_preferences_file_means_defaults_and_is_never_fatal()
    {
        using var directory = new TempDirectory();
        File.WriteAllText(directory.File(ShellPreferences.FileName), "{ not json");
        var preferences = ShellPreferences.In(directory.Path);
        Assert.True(preferences.SidebarVisible);
        Assert.Empty(preferences.ExtensionIds);

        File.WriteAllText(directory.File(ShellPreferences.FileName), """{"extensionIds":["abcdefghijklmnopabcdefghijklmnop",5],"sidebarWidth":"wide"}""");
        var read = ShellPreferences.In(directory.Path);
        Assert.Equal(["abcdefghijklmnopabcdefghijklmnop"], read.ExtensionIds);
        Assert.Equal(280, read.SidebarWidth);
    }
}
