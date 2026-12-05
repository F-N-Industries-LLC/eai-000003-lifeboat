using System.Text.RegularExpressions;
using System.Xml.Linq;
using Lifeboat.App.Platform;
using Lifeboat.Launch;

namespace Lifeboat.App.Tests;

/// <summary>
/// The installer script, the publish profiles and the build workflow are text that nothing compiles
/// on a development machine. These tests hold them to what the app expects of them: a per-user
/// install without administrator rights, both executables side by side, and only switches the app
/// really understands.
/// </summary>
public sealed partial class PackagingTests
{
    private static readonly string Script = File.ReadAllText(Repository.Windows("installer", "Lifeboat.iss"));

    /// <summary>The lines of one section of the script, without comments and blank lines.</summary>
    private static IReadOnlyList<string> Section(string name)
    {
        var lines = Script.Split('\n').Select(l => l.Trim()).ToList();
        var start = lines.IndexOf($"[{name}]");
        Assert.True(start >= 0, $"The script has no [{name}] section.");
        return lines.Skip(start + 1).TakeWhile(l => !SectionHeader().IsMatch(l)).Where(l => l.Length > 0 && !l.StartsWith(';') && !l.StartsWith("//")).ToArray();
    }

    [GeneratedRegex(@"^\[\w+\]$")]
    private static partial Regex SectionHeader();

    private static string Setup(string key) =>
        Section("Setup").Single(l => l.StartsWith(key + "=", StringComparison.Ordinal))[(key.Length + 1)..];

    [Fact]
    public void The_installer_is_per_user_and_can_never_ask_for_administrator_rights()
    {
        Assert.Equal("lowest", Setup("PrivilegesRequired"));
        Assert.DoesNotContain("PrivilegesRequiredOverridesAllowed", Script);
        Assert.Equal(@"{localappdata}\Programs\Lifeboat", Setup("DefaultDirName"));
        // Nothing of the machine: no HKEY_LOCAL_MACHINE, no Program Files, no all-users folders.
        foreach (var machineWide in new[] { "HKLM", "HKEY_LOCAL_MACHINE", "{commonpf", "{autopf", "{pf}", "{pf32}", "{pf64}", "{commonprograms}", "{commondesktop}", "{commonappdata}", "{sys}", "{win}" })
            Assert.DoesNotContain(machineWide, Script, StringComparison.OrdinalIgnoreCase);
        // The app writes its own registrations; the script writes none, so the two can never disagree.
        Assert.DoesNotContain("[Registry]", Script);
        Assert.All(Section("Icons"), line => Assert.Matches(@"^Name: ""\{user(programs|desktop)\}\\Lifeboat""", line));
    }

    [Fact]
    public void The_installer_ships_the_app_and_the_pairing_host_side_by_side()
    {
        var files = Section("Files");
        Assert.Equal(5, files.Count);
        // WPF's C++/CLI assemblies and their loader are installed beside the app (see the app's project).
        foreach (var besideApp in new[] { "DirectWriteForwarder.dll", "System.Printing.dll", "ijwhost.dll" })
            Assert.Contains(files, f => f.Contains(@"{#SourceDir}\" + besideApp) && f.Contains(@"DestDir: ""{app}"""));
        Assert.Contains(files, f => f.Contains(@"{#SourceDir}\Lifeboat.exe") && f.Contains(@"DestDir: ""{app}"""));
        // The host must be beside the app: that is where the app looks for it and where the manifest points.
        Assert.Contains(files, f => f.Contains(@"{#SourceDir}\" + NativeHostInstaller.HostExecutableName) && f.Contains(@"DestDir: ""{app}"""));
        Assert.Contains(@"#define SourceDir ""..\publish\win-"" + Arch", Script);
        Assert.Contains(Section("UninstallDelete"), l => l.Contains(@"{app}\" + NativeHostInstaller.ManifestFileName));
    }

    [Fact]
    public void The_installer_only_uses_switches_the_app_understands_and_in_the_right_order()
    {
        static string Switch(string line) => Regex.Match(line, @"Parameters: ""([^""]*)""").Groups[1].Value;

        var run = Section("Run");
        Assert.Equal(LaunchRequest.RegisterSwitch, Switch(run[0]));
        Assert.Contains("waituntilterminated", run[0]);
        // Starting Lifeboat at the end is offered, never done in a silent install.
        Assert.Equal("", Switch(run[1]));
        Assert.Contains("postinstall", run[1]);
        Assert.Contains("skipifsilent", run[1]);

        // Uninstall: stop the app first (its file cannot be removed while it runs), then remove the registrations.
        var uninstall = Section("UninstallRun");
        Assert.Equal([LaunchRequest.QuitSwitch, LaunchRequest.UnregisterSwitch], uninstall.Select(Switch));
        Assert.All(uninstall, line => Assert.Contains("waituntilterminated", line));

        // An update asks the running app to stop before it replaces the file.
        Assert.Contains($"Exec(Exe, '{LaunchRequest.QuitSwitch}'", Script);

        foreach (var used in new[] { LaunchRequest.RegisterSwitch, LaunchRequest.UnregisterSwitch, LaunchRequest.QuitSwitch })
        {
            var request = LaunchRequest.Parse([used]);
            Assert.Empty(request.Ignored);
            Assert.True(request.Register || request.Unregister || request.Quit);
        }
    }

    [Fact]
    public void The_installer_says_that_only_the_user_can_make_Lifeboat_the_default_browser()
    {
        var finished = Section("Messages").Single(l => l.StartsWith("FinishedLabel=", StringComparison.Ordinal));
        Assert.Contains("default browser", finished);
        Assert.Contains("Windows does not let an app make that choice for you", finished);
    }

    [Fact]
    public void The_installer_and_the_build_agree_on_the_version_and_on_both_architectures()
    {
        var props = XDocument.Load(Repository.Windows("Directory.Build.props"));
        var version = props.Descendants("Version").Single().Value;
        Assert.Contains($"#define AppVersion \"{version}\"", Script);
        Assert.Contains("ArchitecturesAllowed=arm64", Script);
        Assert.Contains("ArchitecturesAllowed=x64compatible", Script);
        Assert.Equal("Lifeboat-{#AppVersion}-{#Arch}-setup", Setup("OutputBaseFilename"));
        Assert.Equal("Output", Setup("OutputDir"));
    }

    [Theory]
    [InlineData("win-x64")]
    [InlineData("win-arm64")]
    public void Each_publish_profile_makes_one_self_contained_file_for_its_architecture(string runtime)
    {
        var profile = XDocument.Load(Repository.Windows("src", "Lifeboat.App", "Properties", "PublishProfiles", runtime + ".pubxml"));
        string Value(string name) => profile.Descendants(name).Single().Value;
        Assert.Equal(runtime, Value("RuntimeIdentifier"));
        Assert.Equal("Release", Value("Configuration"));
        Assert.Equal("true", Value("SelfContained"));
        Assert.Equal("true", Value("PublishSingleFile"));
        Assert.Equal("true", Value("IncludeNativeLibrariesForSelfExtract"));
        Assert.EndsWith($"/publish/{runtime}/", Value("PublishDir"));

        // The app's project publishes the host into the same folder, for the same architecture.
        var project = File.ReadAllText(Repository.Windows("src", "Lifeboat.App", "Lifeboat.App.csproj"));
        // The C++/CLI assemblies cannot load from inside the bundle: they are published as files of their own.
        Assert.Contains("<FilesBesideApp>DirectWriteForwarder.dll;System.Printing.dll;Ijwhost.dll</FilesBesideApp>", project);
        Assert.Contains("<ExcludeFromSingleFile>true</ExcludeFromSingleFile>", project);
        // The host restores for both architectures, so a publish always finds its runtime in the assets file.
        Assert.Contains("<RuntimeIdentifiers>win-x64;win-arm64</RuntimeIdentifiers>",
            File.ReadAllText(Repository.Windows("src", "Lifeboat.Host", "Lifeboat.Host.csproj")));
        // Restored and published in two calls: a publish in the same call as its restore sees the assets from before it.
        Assert.Contains("Targets=\"Restore\"", project);
        Assert.Contains("Targets=\"Publish\"", project);
        Assert.DoesNotContain("Targets=\"Restore;Publish\"", project);
        Assert.Contains("MSBuildRestoreSessionId=", project);
        Assert.Contains("RuntimeIdentifier=$(RuntimeIdentifier)", project);
        Assert.Contains("PublishDir=$([System.IO.Path]::GetFullPath('$(PublishDir)'))", project);
    }

    [Fact]
    public void The_workflow_builds_tests_publishes_and_packages_on_Windows()
    {
        var workflow = File.ReadAllText(Path.Combine(Repository.Root, ".github", "workflows", "windows.yml"));
        Assert.Contains("runs-on: windows-latest", workflow);
        var steps = new[]
        {
            "dotnet build Lifeboat.sln", "dotnet test Lifeboat.sln", "-p:PublishProfile=win-x64", "-p:PublishProfile=win-arm64", @"installer\Lifeboat.iss",
            "/VERYSILENT", LaunchRequest.BackgroundSwitch, LaunchRequest.QuitSwitch, "unins000.exe", "actions/upload-artifact",
        };
        var at = 0;
        foreach (var step in steps)
        {
            var found = workflow.IndexOf(step, at, StringComparison.Ordinal);
            Assert.True(found >= 0, $"The workflow does not run “{step}” after the step before it.");
            at = found;
        }
        // Nothing in it sends anything anywhere, and it asks for no more than read access to the code.
        Assert.Contains("permissions:\n  contents: read", workflow.Replace("\r\n", "\n"));
        Assert.Contains("DOTNET_CLI_TELEMETRY_OPTOUT: \"1\"", workflow);
        // The registry paths it checks are the ones the app writes.
        Assert.Contains(DefaultBrowserRegistration.CapabilitiesKey, workflow);
        Assert.Contains(DefaultBrowserRegistration.ProgId, workflow);
        Assert.Contains(NativeHostInstaller.HostName, workflow);
    }
}
