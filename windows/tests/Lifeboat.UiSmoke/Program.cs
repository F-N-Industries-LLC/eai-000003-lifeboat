using System.Diagnostics;
using System.Drawing;
using System.Text.RegularExpressions;
using FlaUI.Core.AutomationElements;
using FlaUI.Core.Definitions;
using FlaUI.Core.Input;
using FlaUI.Core.WindowsAPI;
using FlaUI.UIA3;
using Microsoft.Win32;

namespace Lifeboat.UiSmoke;

/// <summary>
/// Walks through the installed, running Lifeboat the way a person would: finish setup with Edge,
/// make and switch Spaces in the sidebar, use the command bar from its global shortcut, change
/// settings and see them kept, follow lifeboat:// links, and open a web link as Windows does once
/// Lifeboat is the default browser. Each step is screenshotted. A step that fails is reported with
/// what was on screen instead, and the walk goes on, so one run shows as much as it can.
///
/// Usage: Lifeboat.UiSmoke &lt;output folder&gt;. Exit code: the number of steps that failed.
/// </summary>
internal static class Program
{
    private static readonly string DataFolder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Lifeboat");
    private static readonly string LogPath = Path.Combine(DataFolder, "diagnostics.log");
    private static readonly string DocumentPath = Path.Combine(DataFolder, "lifeboat.json");
    private static readonly List<(string Step, bool Ok, string Notes)> Results = [];
    private static readonly List<string> Notes = [];
    private static Driver _ui = null!;

    private static int Main(string[] args)
    {
        var output = Path.GetFullPath(args.Length > 0 ? args[0] : "ui-smoke");
        Directory.CreateDirectory(output);
        using var driver = new Driver(new UIA3Automation(), output);
        _ui = driver;
        Console.WriteLine($"Lifeboat process {Driver.Lifeboat().Id}; screenshots in {output}");

        Step("setup", Setup);
        Step("sidebar", SidebarStep);
        Step("command-bar", CommandBar);
        Step("settings", Settings);
        Step("lifeboat-links", LifeboatLinks);
        Step("default-browser-link", DefaultBrowserLink);

        var summary = new System.Text.StringBuilder("## UI walk-through\n\n| Step | Result | What it showed |\n| --- | --- | --- |\n");
        foreach (var (step, ok, notes) in Results)
            summary.Append($"| {step} | {(ok ? "passed" : "**failed**")} | {notes.Replace("|", "\\|", StringComparison.Ordinal).Replace("\n", "<br>", StringComparison.Ordinal)} |\n");
        File.WriteAllText(Path.Combine(output, "summary.md"), summary.ToString());
        if (Environment.GetEnvironmentVariable("GITHUB_STEP_SUMMARY") is { Length: > 0 } stepSummary) File.AppendAllText(stepSummary, summary.ToString());
        var failed = Results.Count(r => !r.Ok);
        Console.WriteLine(failed == 0 ? "Every step passed." : $"{failed} step(s) failed: {string.Join(", ", Results.Where(r => !r.Ok).Select(r => r.Step))}");
        return failed;
    }

    private static void Step(string name, Action run)
    {
        Console.WriteLine($"::group::{name}");
        Notes.Clear();
        var clock = Stopwatch.StartNew();
        var logBefore = LogLines().Count;
        try
        {
            run();
            Results.Add((name, true, string.Join("\n", Notes)));
            Console.WriteLine($"PASSED {name} in {clock.Elapsed.TotalSeconds:N1} s");
        }
        catch (Exception e)
        {
            var message = e is StepFailed ? e.Message : e.ToString();
            Note($"FAILED: {message}");
            Results.Add((name, false, string.Join("\n", Notes)));
            Console.WriteLine($"::error title=UI walk-through: {name}::{OneLine(message)}");
            Safe(() => _ui.Screenshot($"{name}-failed"));
            Safe(() => _ui.DumpTree($"{name}-failed"));
        }
        foreach (var line in LogLines().Skip(logBefore)) Console.WriteLine($"    log: {line}");
        Console.WriteLine("::endgroup::");
    }

    private static void Note(string text)
    {
        Notes.Add(text);
        Console.WriteLine($"    {text}");
    }

    private static string OneLine(string text) => text.Replace("\r", " ", StringComparison.Ordinal).Replace("\n", " ", StringComparison.Ordinal);

    private static void Safe(Action action)
    {
        try
        {
            action();
        }
        catch (Exception e)
        {
            Console.WriteLine($"    (could not: {e.Message})");
        }
    }

    private static List<string> LogLines()
    {
        try
        {
            if (!File.Exists(LogPath)) return [];
            using var stream = new FileStream(LogPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream);
            return reader.ReadToEnd().Split('\n', StringSplitOptions.RemoveEmptyEntries).ToList();
        }
        catch (IOException)
        {
            return [];
        }
    }

    private static string ReadShared(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd();
    }

    /// <summary>Wait for a line in the diagnostics log, written after <paramref name="after"/> lines, that matches.</summary>
    private static string WaitForLog(int after, string pattern, string what)
    {
        var regex = new Regex(pattern);
        string? found = null;
        Driver.Until(() => (found = LogLines().Skip(after).FirstOrDefault(regex.IsMatch)) is not null);
        if (found is null) throw new StepFailed($"The diagnostics log has no line for {what} (/{pattern}/). New lines: {string.Join(" / ", LogLines().Skip(after))}");
        return found;
    }

    private static string TextsOf(AutomationElement root) =>
        string.Join(" | ", root.FindAllDescendants(cf => cf.ByControlType(ControlType.Text)).Select(t => Driver.Safe(() => t.Name)).Where(n => !string.IsNullOrWhiteSpace(n)));

    // ---- 1. Setup ----

    private static void Setup()
    {
        var setup = _ui.WaitWindow("Set up Lifeboat");
        _ui.Find(setup, "Which browsers should Lifeboat work with?", ControlType.Text);
        var boxes = Driver.Until(() => setup.FindAllDescendants(cf => cf.ByControlType(ControlType.CheckBox)) is { Length: > 0 } found ? found : null)
                    ?? throw new StepFailed("Setup lists no browsers. " + Driver.Names(setup));
        Note("Browsers offered: " + string.Join("; ", boxes.Select(b => b.Name)));
        var edge = boxes.FirstOrDefault(b => b.Name.StartsWith("Microsoft Edge", StringComparison.Ordinal))
                   ?? throw new StepFailed("Microsoft Edge is not offered in setup.");
        if (!edge.IsEnabled) throw new StepFailed($"Edge cannot be ticked: {edge.Name}");
        // Only Edge: whatever else is installed on the runner is left out.
        foreach (var box in boxes)
        {
            var wanted = ReferenceEquals(box, edge);
            if (box.IsEnabled && box.AsCheckBox().IsChecked != wanted) Note($"{(wanted ? "Ticked" : "Unticked")} {box.Name.Split(',')[0]} by {_ui.Press(box)}");
        }
        Driver.Until(() => edge.AsCheckBox().IsChecked == true);
        _ui.Screenshot("setup-edge-ticked");

        var connect = _ui.Find(setup, "Connect Microsoft Edge", ControlType.Button);
        Note($"Pressed \"Connect Microsoft Edge\" by {_ui.Press(connect)}");
        // Connecting starts Edge when it is not running. Then start at sign-in is offered once, then the summary.
        var notNow = _ui.TryFind(setup, "Not now", ControlType.Button, TimeSpan.FromSeconds(45));
        if (notNow is not null)
        {
            _ui.Screenshot("setup-start-at-sign-in");
            Note($"Start at sign-in offered; pressed \"Not now\" by {_ui.Press(notNow)}");
        }
        var done = _ui.Find(setup, "Done", ControlType.Button, TimeSpan.FromSeconds(30));
        _ui.Find(setup, "Lifeboat is ready", ControlType.Text);
        Note("Summary: " + TextsOf(setup));
        _ui.Screenshot("setup-done");
        Note($"Pressed \"Done\" by {_ui.Press(done)}");
        _ui.WaitGone("Set up Lifeboat");

        var sidebar = _ui.WaitWindow("Lifeboat sidebar");
        Note("Sidebar after setup: " + TextsOf(sidebar));
        foreach (var other in _ui.Windows().Where(w => w.Name is not ("Lifeboat sidebar" or "")))
            Note($"Also open after setup: \"{other.Name}\": {TextsOf(other)}");
        _ui.Screenshot("sidebar-after-setup");
    }

    // ---- 2. The sidebar ----

    private static Window SidebarWindow() => _ui.WaitWindow("Lifeboat sidebar");

    private static void EnsureSidebar()
    {
        if (_ui.FindWindow("Lifeboat sidebar") is not null) return;
        Note("The sidebar is hidden; starting Lifeboat again brings it forward");
        Reshow();
    }

    private static void CreateSpace(string name, int colourIndex)
    {
        var sidebar = SidebarWindow();
        var newSpace = _ui.Find(sidebar, "New Space", ControlType.Button);
        Note($"Pressed \"New Space\" by {_ui.Press(newSpace)}");
        var editor = _ui.WaitWindow("New Space");
        var nameBox = _ui.Find(editor, "Name", ControlType.Edit);
        _ui.Press(nameBox);
        nameBox.Focus();
        Driver.Keys(VirtualKeyShort.CONTROL, VirtualKeyShort.KEY_A);
        Driver.Type(name);
        if (nameBox.AsTextBox().Text != name)
        {
            Note($"Typing reached \"{nameBox.AsTextBox().Text}\"; set through UI Automation instead");
            nameBox.AsTextBox().Text = name;
        }
        var colours = editor.FindAllDescendants(cf => cf.ByControlType(ControlType.Button)).Where(b => b.Name.StartsWith("Colour #", StringComparison.Ordinal)).ToList();
        if (colours.Count <= colourIndex) throw new StepFailed($"The Space editor offers {colours.Count} colours. " + Driver.Names(editor));
        var colour = colours[colourIndex];
        Note($"Picked {colour.Name} by {_ui.Press(colour)}");
        var hex = _ui.Find(editor, "Colour as hex, for example #3B82F6", ControlType.Edit).AsTextBox().Text;
        if (!colour.Name.EndsWith(hex, StringComparison.OrdinalIgnoreCase)) throw new StepFailed($"Picked {colour.Name} but the hex field says {hex}.");
        _ui.Screenshot($"space-editor-{name.ToLowerInvariant()}");
        Note($"Pressed \"Create Space\" by {_ui.Press(_ui.Find(editor, "Create Space", ControlType.Button))}");
        _ui.WaitGone("New Space");
        _ui.Find(SidebarWindow(), n => n.StartsWith($"Space {name}", StringComparison.Ordinal), $"Space tile for {name}", ControlType.ListItem);
    }

    private static void SwitchTo(string name)
    {
        var sidebar = SidebarWindow();
        var tile = _ui.Find(sidebar, n => n.StartsWith($"Space {name},", StringComparison.Ordinal), $"Space tile for {name}", ControlType.ListItem);
        Note($"Clicked the Space tile {name} by {_ui.Press(tile)}");
        if (_ui.TryFind(SidebarWindow(), name, ControlType.Text) is null)
            throw new StepFailed($"The sidebar's heading did not change to {name}. " + Driver.Names(SidebarWindow()));
        _ui.Find(SidebarWindow(), n => n.StartsWith($"Space {name}, current", StringComparison.Ordinal), $"{name} marked current", ControlType.ListItem);
    }

    /// <summary>For two seconds: whether the sidebar's window is visible, and which window has the keyboard.</summary>
    private static void TraceSidebar(nint handle)
    {
        var seen = new List<string>();
        for (var i = 0; i < 10; i++)
        {
            seen.Add($"{i * 200}ms visible={Driver.IsVisible(handle)} front=\"{Driver.TitleOf(Driver.Foreground())}\"");
            Thread.Sleep(200);
        }
        Note("Sidebar afterwards: " + string.Join("; ", seen.Distinct()));
    }

    /// <summary>What a person does when the sidebar is gone: start Lifeboat again, which brings it forward.</summary>
    private static void Reshow()
    {
        using var again = Process.Start(Path.Combine(Path.GetDirectoryName(Driver.Lifeboat().MainModule!.FileName)!, "Lifeboat.exe"))!;
        again.WaitForExit(15_000);
        _ui.WaitWindow("Lifeboat sidebar");
    }

    private static void SidebarStep()
    {
        var sidebar = SidebarWindow();
        var handle = sidebar.Properties.NativeWindowHandle.Value;
        Note($"Sidebar at {Driver.BoundsOf(handle)}");

        CreateSpace("Work", 0);
        // The pairing explanation: Lifeboat opens links in Edge, but cannot see its tabs without the extension.
        var problem = Driver.Until(() => SidebarWindow().FindAllDescendants(cf => cf.ByControlType(ControlType.Text))
            .FirstOrDefault(t => t.Name.Contains("extension", StringComparison.OrdinalIgnoreCase)))
            ?? throw new StepFailed("The sidebar does not say that the Edge extension has to be paired. " + Driver.Names(SidebarWindow()));
        var fix = SidebarWindow().FindAllDescendants(cf => cf.ByControlType(ControlType.Button)).FirstOrDefault(b => b.Name.Contains("extension", StringComparison.OrdinalIgnoreCase));
        Note($"Pairing state: \"{problem.Name}\" with the button \"{fix?.Name ?? "(none)"}\"");
        _ui.Screenshot("sidebar-pair-the-extension");
        CreateSpace("Home", 3);
        var tiles = SidebarWindow().FindAllDescendants(cf => cf.ByControlType(ControlType.ListItem)).Select(e => e.Name).Where(n => n.StartsWith("Space ", StringComparison.Ordinal)).ToList();
        Note("Space tiles: " + string.Join("; ", tiles));

        SwitchTo("Work");
        _ui.Screenshot("space-work");
        SwitchTo("Home");
        _ui.Screenshot("space-home");

        // The Space drawer from the Space mark: switch back to Work there.
        Note($"Pressed the Space mark by {_ui.Press(_ui.Find(SidebarWindow(), "Spaces", ControlType.Button))}");
        var drawer = Driver.Until(() => _ui.Windows().Select(w => w.FindFirstDescendant(cf => cf.ByName("Spaces, in order"))).FirstOrDefault(e => e is not null))
                     ?? throw new StepFailed("The Space drawer did not open. Open: " + Driver.Describe(_ui.Windows()));
        _ui.Screenshot("space-drawer");
        var workRow = _ui.Find(drawer, n => n.StartsWith("Space Work", StringComparison.Ordinal), "Work in the drawer", ControlType.ListItem);
        Note($"Picked Work in the drawer by {_ui.Press(workRow)}");
        TraceSidebar(handle);
        if (_ui.FindWindow("Lifeboat sidebar") is null)
        {
            Note("BUG: the sidebar went away after picking a Space in the drawer; starting Lifeboat again to bring it back");
            Reshow();
            throw new StepFailed("Picking a Space in the Space drawer hid the sidebar.");
        }
        if (_ui.TryFind(SidebarWindow(), "Work", ControlType.Text) is null) throw new StepFailed("Picking Work in the drawer did not switch to it.");

        // Icons only, and back.
        var wide = Driver.BoundsOf(handle);
        Note($"Pressed \"Show icons only\" by {_ui.Press(_ui.Find(SidebarWindow(), "Show icons only", ControlType.Button))}");
        var showTitles = _ui.Find(SidebarWindow(), "Show titles", ControlType.Button);
        Driver.Until(() => Driver.BoundsOf(handle).Width < wide.Width);
        var narrow = Driver.BoundsOf(handle);
        if (narrow.Width >= wide.Width) throw new StepFailed($"Icons only did not make the sidebar narrower ({wide.Width} px, then {narrow.Width} px).");
        Note($"Icons only: {wide.Width} px wide, then {narrow.Width} px");
        _ui.Screenshot("sidebar-icons-only");
        Note($"Pressed \"Show titles\" by {_ui.Press(showTitles)}");
        Driver.Until(() => Driver.BoundsOf(handle).Width >= wide.Width - 2);
        var back = Driver.BoundsOf(handle);
        if (Math.Abs(back.Width - wide.Width) > 2) throw new StepFailed($"Back from icons only the sidebar is {back.Width} px wide, not {wide.Width} px.");
        _ui.Find(SidebarWindow(), "Show icons only", ControlType.Button);

        // Resize the floating sidebar by dragging its left edge 100 px further left.
        _ui.TryBringToFront(SidebarWindow());
        var before = Driver.BoundsOf(handle);
        var grip = new Point(before.Left + 3, before.Top + before.Height / 2);
        Mouse.Drag(grip, new Point(grip.X - 100, grip.Y));
        Thread.Sleep(600);
        var after = Driver.BoundsOf(handle);
        Note($"Dragged the left edge 100 px: {before.Width} px wide, then {after.Width} px");
        if (after.Width <= before.Width + 20)
            throw new StepFailed($"Dragging the sidebar's left edge did not widen it ({before} then {after}).");
        _ui.Screenshot("sidebar-resized");
        var shell = Path.Combine(DataFolder, "shell.json");
        if (Driver.Until(() => File.Exists(shell) && ReadShared(shell).Contains("idebarWidth", StringComparison.Ordinal)))
            Note("shell.json: " + OneLine(ReadShared(shell)));
        else Note("shell.json has no sidebar width after resizing");
    }

    // ---- 3. The command bar ----

    private static void CommandBar()
    {
        // The shortcut is global: it works whichever window is in front.
        Note("Pressed Ctrl+Alt+Space");
        Driver.Keys(VirtualKeyShort.CONTROL, VirtualKeyShort.ALT, VirtualKeyShort.SPACE);
        var bar = _ui.WaitWindow("Lifeboat command bar", TimeSpan.FromSeconds(10));
        var query = Driver.Until(() => bar.FindFirstDescendant(cf => cf.ByControlType(ControlType.Edit)))
                    ?? throw new StepFailed("The command bar has no search field. " + Driver.Names(bar));
        Note($"Opened; search field \"{query.Name}\", keyboard in it: {query.Properties.HasKeyboardFocus.ValueOrDefault}");
        _ui.Screenshot("command-bar-open");
        Driver.Type("settings");
        var results = Driver.Until(() => bar.FindFirstDescendant(cf => cf.ByName("Results")) is { } list
                                         && list.FindAllChildren() is { Length: > 0 } rows ? rows : null)
                      ?? throw new StepFailed("Typing \"settings\" showed no results. " + Driver.Names(bar));
        Note($"Typed \"settings\" into \"{query.AsTextBox().Text}\": {results.Length} result(s): {string.Join("; ", results.Take(8).Select(r => r.Name))}");
        if (!results.Any(r => r.Name.Contains("settings", StringComparison.OrdinalIgnoreCase)))
            throw new StepFailed("No result mentions settings.");
        _ui.Screenshot("command-bar-results");
        Driver.Keys(VirtualKeyShort.CONTROL, VirtualKeyShort.KEY_A);
        Driver.Type("space");
        Thread.Sleep(500);
        var spaceResults = bar.FindFirstDescendant(cf => cf.ByName("Results"))?.FindAllChildren() ?? [];
        Note($"Typed \"space\": {string.Join("; ", spaceResults.Take(8).Select(r => r.Name))}");
        _ui.Screenshot("command-bar-space");
        Driver.Keys(VirtualKeyShort.ESCAPE);
        _ui.WaitGone("Lifeboat command bar", TimeSpan.FromSeconds(5));
        Note("Escape closed it");
    }

    // ---- 4. Settings ----

    private static Window OpenSettings()
    {
        EnsureSidebar();
        Note($"Pressed \"Open settings\" by {_ui.Press(_ui.Find(SidebarWindow(), "Open settings", ControlType.Button))}");
        return _ui.WaitWindow("Lifeboat settings");
    }

    private static void Settings()
    {
        var settings = OpenSettings();
        var tabs = settings.FindAllDescendants(cf => cf.ByControlType(ControlType.TabItem));
        if (tabs.Length == 0) throw new StepFailed("Settings has no pages. " + Driver.Names(settings));
        Note("Pages: " + string.Join(", ", tabs.Select(t => t.Name)));
        string? wrapBefore = null, retentionBefore = null, retentionAfter = null;
        foreach (var tab in tabs)
        {
            var name = tab.Name;
            Note($"Opened {name} by {_ui.Press(tab)}");
            if (!Driver.Until(() => tab.Patterns.SelectionItem.Pattern.IsSelected.Value)) throw new StepFailed($"The page {name} did not open.");
            Thread.Sleep(300);
            _ui.Screenshot($"settings-{name.ToLowerInvariant().Replace(' ', '-')}");
            switch (name)
            {
                case "General":
                {
                    var wrap = _ui.Find(settings, "Going past the last Space comes round to the first", ControlType.CheckBox).AsCheckBox();
                    wrapBefore = wrap.IsChecked?.ToString();
                    Driver.ScrollIntoView(wrap);
                    Driver.Invoke(wrap);
                    if (!Driver.Until(() => wrap.IsChecked == false)) throw new StepFailed($"The wrap-around box did not untick (it is {wrap.IsChecked}).");
                    Note($"General: unticked \"Going past the last Space comes round to the first\" (was {wrapBefore})");
                    break;
                }
                case "Data":
                {
                    var keep = _ui.Find(settings, "Keep archived pages", ControlType.ComboBox).AsComboBox();
                    retentionBefore = keep.SelectedItem?.Text ?? keep.Value;
                    Driver.ScrollIntoView(keep);
                    keep.Expand();
                    Thread.Sleep(300);
                    var items = keep.Items;
                    Note("Data: \"Keep archived pages\" offers " + string.Join(", ", items.Select(i => i.Text)));
                    var target = items.FirstOrDefault(i => i.Text == "For 90 days") ?? throw new StepFailed("\"For 90 days\" is not offered.");
                    target.Select();
                    keep.Collapse();
                    Thread.Sleep(300);
                    retentionAfter = keep.SelectedItem?.Text ?? keep.Value;
                    Note($"Data: \"Keep archived pages\" from \"{retentionBefore}\" to \"{retentionAfter}\"");
                    _ui.Screenshot("settings-data-changed");
                    break;
                }
            }
        }
        Note($"Pressed \"Close\" by {_ui.Press(_ui.Find(settings, "Close", ControlType.Button))}");
        _ui.WaitGone("Lifeboat settings");

        // On disk.
        if (!Driver.Until(() => File.Exists(DocumentPath) && Regex.IsMatch(ReadShared(DocumentPath), "\"spaceWrapAround\"\\s*:\\s*false")))
            throw new StepFailed("lifeboat.json does not have spaceWrapAround false.");
        if (!Driver.Until(() => Regex.IsMatch(ReadShared(DocumentPath), "\"archiveRetentionDays\"\\s*:\\s*90")))
            throw new StepFailed("lifeboat.json does not have archiveRetentionDays 90.");
        var document = ReadShared(DocumentPath);
        Note($"lifeboat.json ({document.Length:N0} bytes): spaceWrapAround false, archiveRetentionDays 90; Spaces in it: "
             + string.Join(", ", Regex.Matches(document, "\"name\"\\s*:\\s*\"([^\"]*)\"").Select(m => m.Groups[1].Value).Distinct().Take(10)));

        // Reopened: the same.
        settings = OpenSettings();
        _ui.Press(settings.FindAllDescendants(cf => cf.ByControlType(ControlType.TabItem)).First(t => t.Name == "General"));
        var again = _ui.Find(settings, "Going past the last Space comes round to the first", ControlType.CheckBox).AsCheckBox();
        if (again.IsChecked != false) throw new StepFailed($"Reopened, the wrap-around box is {again.IsChecked}.");
        _ui.Press(settings.FindAllDescendants(cf => cf.ByControlType(ControlType.TabItem)).First(t => t.Name == "Data"));
        var keepAgain = _ui.Find(settings, "Keep archived pages", ControlType.ComboBox).AsComboBox();
        var shown = keepAgain.SelectedItem?.Text ?? keepAgain.Value;
        if (shown != "For 90 days") throw new StepFailed($"Reopened, \"Keep archived pages\" shows \"{shown}\".");
        Note("Reopened: both changes are still there");
        _ui.Screenshot("settings-reopened");
        _ui.Press(_ui.Find(settings, "Close", ControlType.Button));
        _ui.WaitGone("Lifeboat settings");
    }

    // ---- 5. lifeboat:// links ----

    /// <summary>What a click on a link does: the shell looks the scheme up and starts its handler.</summary>
    private static void ShellOpen(string link)
    {
        using var start = Process.Start(new ProcessStartInfo("cmd.exe") { ArgumentList = { "/c", "start", "", link }, UseShellExecute = false, CreateNoWindow = true })!;
        start.WaitForExit(10_000);
    }

    private static void LifeboatLinks()
    {
        var command = (string?)Registry.GetValue(@"HKEY_CURRENT_USER\Software\Classes\lifeboat\shell\open\command", "", null)
                      ?? throw new StepFailed(@"HKCU\Software\Classes\lifeboat has no open command.");
        Note($"lifeboat: scheme command: {command}");

        // Allowed: open the archive.
        var at = LogLines().Count;
        ShellOpen("lifeboat://command/archive.open");
        var archive = _ui.WaitWindow("Archive");
        Note("lifeboat://command/archive.open: " + WaitForLog(at, "LinkOpened code=Command ok=true", "the archive link"));
        _ui.Screenshot("link-archive");
        _ui.Press(archive);
        Driver.Keys(VirtualKeyShort.ESCAPE);
        if (_ui.FindWindow("Archive") is { } still) still.Close();
        _ui.WaitGone("Archive");

        // Allowed: switch to the Space Home.
        at = LogLines().Count;
        ShellOpen("lifeboat://space/Home");
        Note("lifeboat://space/Home: " + WaitForLog(at, "LinkOpened code=Space", "the Space link"));
        EnsureSidebar();
        _ui.Find(SidebarWindow(), n => n.StartsWith("Space Home, current", StringComparison.Ordinal), "Home marked current", ControlType.ListItem);
        _ui.Screenshot("link-space-home");

        // Allowed: open an address in Edge, through the link's own destination.
        at = LogLines().Count;
        ShellOpen("lifeboat://open?url=https%3A%2F%2Fexample.com%2F&browser=edge");
        Note("lifeboat://open?url=…&browser=edge: " + WaitForLog(at, "LinkOpened code=Open", "the open link"));

        // Refused: a command that is not on the allow-list, and an address that is not http.
        at = LogLines().Count;
        ShellOpen("lifeboat://command/sidebar.clear");
        Note("lifeboat://command/sidebar.clear: " + WaitForLog(at, "LinkRefused code=CommandNotAllowed", "the refused command"));
        at = LogLines().Count;
        ShellOpen("lifeboat://open?url=javascript%3Aalert(1)");
        Note("lifeboat://open?url=javascript:…: " + WaitForLog(at, "LinkRefused code=InvalidAddress", "the refused address"));
        var notice = Driver.Until(() => SidebarWindow().FindAllDescendants(cf => cf.ByControlType(ControlType.Text)).FirstOrDefault(t => t.Name.Contains("link", StringComparison.OrdinalIgnoreCase)));
        Note("Sidebar notice: " + (notice?.Name ?? "(none)"));
        _ui.Screenshot("link-refused");
    }

    // ---- 6. A web link through the default-browser registration ----

    private static void DefaultBrowserLink()
    {
        var command = (string?)Registry.GetValue(@"HKEY_CURRENT_USER\Software\Classes\LifeboatURL\shell\open\command", "", null)
                      ?? throw new StepFailed(@"HKCU\Software\Classes\LifeboatURL has no open command.");
        Note($"LifeboatURL command: {command}");
        // As Windows runs it: the command with %1 replaced by the address.
        var match = Regex.Match(command, "^\"([^\"]+)\"\\s+(.*)$");
        if (!match.Success) throw new StepFailed($"Cannot read the command {command}.");
        const string url = "https://example.org/";
        var arguments = match.Groups[2].Value.Replace("%1", url, StringComparison.Ordinal);
        var edgeBefore = Process.GetProcessesByName("msedge").SelectMany(p => Driver.VisibleWindowsOf((uint)p.Id)).ToHashSet();
        var at = LogLines().Count;
        var clock = Stopwatch.StartNew();
        using (var handler = Process.Start(new ProcessStartInfo(match.Groups[1].Value, arguments) { UseShellExecute = false })!)
        {
            if (!handler.WaitForExit(20_000)) throw new StepFailed("The handler started for the link did not exit within 20 s.");
            Note($"{Path.GetFileName(match.Groups[1].Value)} {arguments}: handed over and exited with {handler.ExitCode} after {clock.ElapsedMilliseconds:N0} ms");
            if (handler.ExitCode != 0) throw new StepFailed($"The handler exited with {handler.ExitCode}.");
        }
        var line = WaitForLog(at, "LinkOpened", "the web link");
        Note("Routed: " + line);
        // A mini window is a new Edge window; it may take a moment to draw.
        var fresh = Driver.Until(() => Process.GetProcessesByName("msedge").SelectMany(p => Driver.VisibleWindowsOf((uint)p.Id))
                                           .Where(h => !edgeBefore.Contains(h) && Driver.TitleOf(h).Length > 0).ToList() is { Count: > 0 } list ? list : null,
                                     TimeSpan.FromSeconds(20)) ?? [];
        foreach (var window in fresh) Note($"New Edge window \"{Driver.TitleOf(window)}\" at {Driver.BoundsOf(window)}");
        _ui.Screenshot("default-browser-link", fresh);
        if (line.Contains("code=MiniWindow", StringComparison.Ordinal) && fresh.Count == 0)
            throw new StepFailed("The link was routed to a mini window but no new Edge window appeared.");
    }
}
