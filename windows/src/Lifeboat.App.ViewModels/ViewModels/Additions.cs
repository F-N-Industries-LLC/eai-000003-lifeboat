using System.Collections.ObjectModel;
using Lifeboat.App.Platform;
using Lifeboat.Core.Diagnostics;
using Lifeboat.Core.Import;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;

namespace Lifeboat.App.ViewModels;

// The screens and helpers of build document section X: Open With (X3), the recent-tab picker
// (X9 item 1), the bookmarks and Spaces file import (X2), the guide's lines (X9 item 7) and showing
// the sidebar at the screen edge (X5 item 8).

/// <summary>Asks the user to pick one of a short list: where Open With sends a page.</summary>
public sealed class ChoicePickerViewModel : ScreenViewModel
{
    private readonly Func<Choice, Task> _picked;
    private Choice? _selected;

    public ChoicePickerViewModel(AppServices services, string title, string prompt, IEnumerable<Choice> choices, Func<Choice, Task> picked)
    {
        Title = title;
        Prompt = prompt;
        _picked = picked;
        foreach (var choice in choices) Choices.Add(choice);
        _selected = Choices.FirstOrDefault();
        PickCommand = new AsyncCommand(p => PickAsync(p as Choice ?? Selected), _ => Choices.Count > 0, services.Report);
        CancelCommand = new RelayCommand(RequestClose);
    }

    public override string Title { get; }
    public string Prompt { get; }
    public ObservableCollection<Choice> Choices { get; } = [];
    public Choice? Selected { get => _selected; set => Set(ref _selected, value); }
    public AsyncCommand PickCommand { get; }
    public RelayCommand CancelCommand { get; }

    private async Task PickAsync(Choice? choice)
    {
        if (choice is null) return;
        RequestClose();
        await _picked(choice).ConfigureAwait(true);
    }
}

/// <summary>Open With (X3): send a page to the mini window, another connected browser or one of its profiles.</summary>
public static class OpenWithActions
{
    public const string NothingToOffer =
        "There is nowhere else to open this yet. Connect another browser in settings, or turn the mini window on.";
    public const string NotAPage = "Only a web page can be opened somewhere else.";

    /// <summary>Show the choices for an address. Says why when there are none.</summary>
    /// <returns>The picker, or null when there was nothing to offer.</returns>
    public static ChoicePickerViewModel? Ask(AppServices services, string? url, string title)
    {
        if (url is null || !Address.IsWeb(url))
        {
            services.Notices.Show(NotAPage);
            return null;
        }
        var choices = services.Session.OpenWithChoices();
        if (choices.Count == 0)
        {
            services.Notices.Show(NothingToOffer);
            return null;
        }
        var name = string.IsNullOrWhiteSpace(title) ? Address.Site(url) : title;
        var picker = new ChoicePickerViewModel(services, "Open with", $"Open “{name}” in:",
            choices.Select((c, i) => new Choice(i.ToString(System.Globalization.CultureInfo.InvariantCulture), c.Title)),
            async picked =>
            {
                var choice = choices[int.Parse(picked.Id, System.Globalization.CultureInfo.InvariantCulture)];
                var outcome = await services.Session.OpenWithAsync(url, choice).ConfigureAwait(true);
                if (outcome.Note is { } note) services.Notices.Show(note);
            });
        services.Windows.Show(picker);
        return picker;
    }
}

/// <summary>
/// The recent-tab picker (X9 item 1): open tabs of every connected browser and Space in the order
/// they were last looked at. It opens with the previous tab selected, so that a tap of the shortcut
/// goes straight back to it.
/// </summary>
public sealed class RecentTabsViewModel : ScreenViewModel
{
    private readonly AppServices _services;
    private TabChoice? _selected;

    public RecentTabsViewModel(AppServices services, IReadOnlyList<LiveTab> tabs)
    {
        _services = services;
        var session = services.Session;
        foreach (var tab in tabs)
        {
            var title = string.IsNullOrWhiteSpace(tab.Title) ? tab.Url : tab.Title;
            var browser = session.Driver(tab.Browser)?.Descriptor.DisplayName ?? session.Guide.DisplayName(tab.Browser.Value);
            var space = session.Document.Space(tab.SpaceId)?.Name;
            Tabs.Add(new TabChoice(tab.Ref, title, tab.Url, IconText.ForSite(tab.Url, tab.Title)) { Place = space is null ? browser : $"{space} · {browser}" });
        }
        _selected = Tabs.Count > 1 ? Tabs[1] : Tabs.FirstOrDefault();
        PickCommand = new AsyncCommand(p => CommitAsync(p as TabChoice ?? Selected), _ => Tabs.Count > 0, services.Report);
        NextCommand = new RelayCommand(() => Step(+1));
        PreviousCommand = new RelayCommand(() => Step(-1));
        CancelCommand = new RelayCommand(RequestClose);
    }

    public override string Title => "Recently used tabs";
    public ObservableCollection<TabChoice> Tabs { get; } = [];
    public TabChoice? Selected { get => _selected; set => Set(ref _selected, value); }
    public string Hint => "Let go to switch · press the key again for the next tab · Shift goes back · Esc cancels";
    public AsyncCommand PickCommand { get; }
    public RelayCommand NextCommand { get; }
    public RelayCommand PreviousCommand { get; }
    public RelayCommand CancelCommand { get; }

    /// <summary>Move the selection, coming round at either end.</summary>
    public void Step(int by)
    {
        if (Tabs.Count == 0) return;
        var index = Selected is null ? 0 : Tabs.IndexOf(Selected);
        Selected = Tabs[((index + by) % Tabs.Count + Tabs.Count) % Tabs.Count];
    }

    /// <summary>Switch to the selected tab and close the picker. The picker closes first, so the browser it brings forward is not behind it.</summary>
    public async Task CommitAsync(TabChoice? choice = null)
    {
        choice ??= Selected;
        RequestClose();
        if (choice is null) return;
        await _services.Session.FocusTabAsync(choice.Tab).ConfigureAwait(true);
    }
}

/// <summary>
/// Drives the recent-tab picker from the keyboard (X9 item 1). The shortcut arrives as a hotkey:
/// the first press opens the picker, each further press while it is open moves on (with Shift,
/// back), and letting go of the shortcut's modifiers switches to the selected tab. Whether the
/// modifiers are still down is asked of the keyboard interface on a short timer, only while the
/// picker is open. Run without a modifier held (from the command bar), the picker simply waits for
/// Enter, a click or Escape.
/// </summary>
public sealed class RecentTabSwitcher : IDisposable
{
    public static readonly TimeSpan PollInterval = TimeSpan.FromMilliseconds(30);

    private readonly AppServices _services;
    private readonly IKeyboardHook _keyboard;
    private readonly TimeProvider _clock;
    private HotkeyModifiers _watched;
    private ITimer? _timer;

    public RecentTabSwitcher(AppServices services, IKeyboardHook keyboard, TimeProvider clock)
    {
        _services = services;
        _keyboard = keyboard;
        _clock = clock;
    }

    /// <summary>The picker while it is open.</summary>
    public RecentTabsViewModel? Picker { get; private set; }

    /// <summary>Raised when a picker opens, with how many tabs it lists.</summary>
    public event Action<int>? Shown;

    /// <summary>The shortcut was pressed, or the command was run.</summary>
    public void Trigger()
    {
        var held = _keyboard.HeldModifiers;
        if (Picker is { } open)
        {
            open.Step(held.HasFlag(HotkeyModifiers.Shift) ? -1 : +1);
            return;
        }
        var tabs = _services.Session.RecentTabs();
        if (tabs.Count < 2) return;
        var picker = new RecentTabsViewModel(_services, tabs);
        picker.CloseRequested += () => Forget(picker);
        picker.Closed += () => Forget(picker);
        Picker = picker;
        // Shift only chooses the direction: letting go of it does not switch.
        _watched = held & ~HotkeyModifiers.Shift;
        _services.Windows.Show(picker);
        Shown?.Invoke(tabs.Count);
        if (_watched != HotkeyModifiers.None)
            _timer = _clock.CreateTimer(_ => _services.Ui.Post(Poll), null, PollInterval, PollInterval);
    }

    /// <summary>Look at the keyboard once: when a modifier of the shortcut has been let go, switch. The timer calls it; so may a test.</summary>
    public void Poll()
    {
        if (Picker is not { } picker || _watched == HotkeyModifiers.None) return;
        if ((_keyboard.HeldModifiers & _watched) == _watched) return;
        Forget(picker);
        _ = CommitAsync(picker);
    }

    private async Task CommitAsync(RecentTabsViewModel picker)
    {
        try
        {
            await picker.CommitAsync().ConfigureAwait(true);
        }
        catch (Exception e) when (e is LifeboatException or Lifeboat.Drivers.DriverException)
        {
            _services.Report(e);
        }
    }

    private void Forget(RecentTabsViewModel picker)
    {
        if (!ReferenceEquals(Picker, picker)) return;
        Picker = null;
        _watched = HotkeyModifiers.None;
        _timer?.Dispose();
        _timer = null;
    }

    public void Dispose()
    {
        _timer?.Dispose();
        _timer = null;
    }
}

/// <summary>One line of an import preview: a folder or a page, indented by its depth.</summary>
public sealed record ImportPreviewLine(string Title, string? Detail, int Depth, bool IsFolder)
{
    public double Indent => Depth * 16.0;
    public string Glyph => IsFolder ? "▾" : "•";
    public bool HasDetail => !string.IsNullOrEmpty(Detail);
    public string AutomationName => IsFolder ? $"{Title}, folder, level {Depth + 1}" : $"{Title}, {Address.Site(Detail)}, level {Depth + 1}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

/// <summary>A Space of a Spaces export, with its tick.</summary>
public sealed class ImportSpaceRowViewModel(SearchSpaceInfo info, Action changed) : ObservableObject
{
    private bool _isTicked = true;
    public string Name => info.Name;
    public string Color => info.Color;
    public string Icon => IconText.For(info.Icon, info.Name);
    public string ProfileText => string.IsNullOrEmpty(info.SearchProfile) ? "" : $"Profile there: {info.SearchProfile}";
    public bool HasProfile => ProfileText.Length > 0;
    public bool IsTicked { get => _isTicked; set { if (Set(ref _isTicked, value)) changed(); } }
    public string AutomationName => $"Import Space {info.Name}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

public enum FileImportKind { None, Bookmarks, Spaces }

/// <summary>
/// "Import a bookmarks file" (X2): a bookmarks HTML file, the format every browser exports, goes
/// into a Space the user chooses as folders and pins; a <c>search-spaces</c> JSON export brings its
/// Spaces. Both follow the Arc import's rules: a preview first, nothing that is already here is
/// added twice, a file that cannot be read changes nothing, and one Undo takes it all back.
/// </summary>
public sealed class FileImportViewModel : ScreenViewModel
{
    public const int PreviewLimit = 400;

    private readonly AppServices _services;
    private readonly LifeboatSession _session;
    private BookmarksFile? _bookmarks;
    private SearchSpacesFile? _spaces;
    private SidebarImportPlan? _plan;
    private SpaceChoice? _targetSpace;
    private string? _filePath;
    private string? _problem;

    public FileImportViewModel(AppServices services)
    {
        _services = services;
        _session = services.Session;
        ChooseFileCommand = new RelayCommand(ChooseFile);
        ImportCommand = new RelayCommand(Import, () => CanImport);
        CancelCommand = new RelayCommand(RequestClose);
        RefreshTargets();
    }

    public override string Title => "Import a bookmarks file";
    public string Explanation =>
        "Choose a bookmarks file exported from any browser (HTML), or a Spaces export (search-spaces JSON). Nothing changes until you press Import, and Undo takes it back.";

    public FileImportKind Kind => _bookmarks is { IsOk: true } ? FileImportKind.Bookmarks : _spaces is { IsOk: true } ? FileImportKind.Spaces : FileImportKind.None;
    public bool IsBookmarks => Kind == FileImportKind.Bookmarks;
    public bool IsSpaces => Kind == FileImportKind.Spaces;
    public string? FilePath { get => _filePath; private set { if (Set(ref _filePath, value)) Raise(nameof(HasFile)); } }
    public bool HasFile => _filePath is not null;
    /// <summary>Why the file was refused, naming the part that is wrong. Null when it was read.</summary>
    public string? Problem { get => _problem; private set { if (Set(ref _problem, value)) Raise(nameof(HasProblem)); } }
    public bool HasProblem => _problem is not null;

    /// <summary>The Spaces a bookmarks file can go into.</summary>
    public ObservableCollection<SpaceChoice> TargetSpaces { get; } = [];
    public bool HasTargetSpaces => TargetSpaces.Count > 0;
    public string NoSpacesText => "A bookmarks file goes into a Space, and there is none yet. Create one from the sidebar first.";
    public SpaceChoice? TargetSpace
    {
        get => _targetSpace;
        set { if (Set(ref _targetSpace, value)) Replan(); }
    }

    /// <summary>The Spaces of a Spaces export, each with a tick.</summary>
    public ObservableCollection<ImportSpaceRowViewModel> Spaces { get; } = [];
    /// <summary>What the import would add, and what it leaves out, one sentence a line.</summary>
    public ObservableCollection<string> Summary { get; } = [];
    public ObservableCollection<ImportPreviewLine> Preview { get; } = [];
    public bool HasPreview => Preview.Count > 0;
    public string? PreviewNote { get; private set; }
    public bool HasPreviewNote => PreviewNote is not null;
    public SidebarImportPlan? Plan => _plan;
    public bool CanImport => _plan is { ChangesNothing: false };

    public RelayCommand ChooseFileCommand { get; }
    public RelayCommand ImportCommand { get; }
    public RelayCommand CancelCommand { get; }

    private void RefreshTargets()
    {
        TargetSpaces.Clear();
        var active = _session.ActiveSpaceId;
        var number = 0;
        foreach (var space in _session.Document.SpacesInOrder())
            TargetSpaces.Add(new SpaceChoice(space.Id, space.Name, space.Color, IconText.For(space.Icon, space.Name), ++number, space.Id == active));
        _targetSpace = TargetSpaces.FirstOrDefault(s => s.IsActive) ?? TargetSpaces.FirstOrDefault();
        Raise(nameof(TargetSpace));
        Raise(nameof(HasTargetSpaces));
    }

    private void ChooseFile()
    {
        var path = _services.Dialogs.PickFileToOpen("Choose a bookmarks file or a Spaces export", "Bookmarks (HTML) and Spaces exports (JSON)", "*.html;*.htm;*.json");
        if (path is not null) Read(path);
    }

    /// <summary>Read a file and show what importing it would do. The file is only read, never changed.</summary>
    public void Read(string path)
    {
        _bookmarks = null;
        _spaces = null;
        _plan = null;
        Spaces.Clear();
        FilePath = path;
        Problem = null;
        try
        {
            var bytes = ImportLimits.ReadFile(path);
            if (bytes is null) Problem = $"The file is larger than {ImportLimits.MaxBytes / (1024 * 1024)} MB and was not read.";
            else if (LooksLikeJson(bytes))
            {
                var file = SearchSpacesImporter.Parse(bytes);
                if (file.IsOk)
                {
                    _spaces = file;
                    foreach (var info in file.Spaces) Spaces.Add(new ImportSpaceRowViewModel(info, Replan));
                }
                else Problem = file.Message;
            }
            else
            {
                var file = BookmarksImporter.Parse(bytes);
                if (file.IsOk) _bookmarks = file;
                else Problem = file.Message;
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Problem = $"The file could not be read. {e.Message}";
        }
        RefreshTargets();
        Replan();
    }

    private static bool LooksLikeJson(ReadOnlySpan<byte> bytes)
    {
        if (bytes.StartsWith("﻿"u8)) bytes = bytes[3..];
        foreach (var b in bytes)
        {
            if (b is (byte)' ' or (byte)'\t' or (byte)'\r' or (byte)'\n') continue;
            return b is (byte)'{' or (byte)'[';
        }
        return false;
    }

    private void Replan()
    {
        Summary.Clear();
        Preview.Clear();
        PreviewNote = null;
        _plan = null;
        if (_bookmarks is { } bookmarks)
        {
            if (_targetSpace is { } target && _session.Document.Space(target.Id) is not null)
            {
                var plan = _session.PlanBookmarksImport(bookmarks, target.Id);
                _plan = plan;
                Summary.Add($"The file holds {bookmarks.Counts.ItemsText()}.");
                Describe(plan, $"into {target.Name}");
                if (plan.Skipped.Duplicates > 0) Summary.Add($"{Count(plan.Skipped.Duplicates, "repeat", "repeats")} inside the file left out.");
                if (plan.Skipped.NonWeb > 0) Summary.Add($"{Count(plan.Skipped.NonWeb, "entry that is not a web page", "entries that are not web pages")} left out.");
            }
            else Summary.Add(NoSpacesText);
        }
        else if (_spaces is { } spaces)
        {
            var unticked = Spaces.Where(s => !s.IsTicked).Select(s => s.Name).ToHashSet(StringComparer.Ordinal);
            var plan = _session.PlanSearchImport(spaces, unticked);
            _plan = plan;
            Summary.Add($"The file holds {plan.Preview.Counts.PreviewText()}.");
            Describe(plan, null);
            if (plan.Preview.Skipped.OpenTabs > 0) Summary.Add($"{Count(plan.Preview.Skipped.OpenTabs, "open tab", "open tabs")} left out: only pinned tabs and favorites are imported.");
            if (plan.Preview.Skipped.Duplicates > 0) Summary.Add($"{Count(plan.Preview.Skipped.Duplicates, "repeat", "repeats")} inside the file left out.");
            if (plan.Preview.Skipped.Other > 0) Summary.Add($"{Count(plan.Preview.Skipped.Other, "entry that cannot be imported", "entries that cannot be imported")} left out.");
            if (plan.FavoritesNotPlaced > 0) Summary.Add($"{Count(plan.FavoritesNotPlaced, "favorite", "favorites")} did not fit and had no Space to go to.");
        }
        if (_plan is { } made)
        {
            foreach (var row in made.AddedRows.Take(PreviewLimit))
                Preview.Add(new ImportPreviewLine(row.CustomTitle ?? row.Title, row.Kind == ItemKind.Folder ? null : row.Url, row.FolderPath.Count, row.Kind == ItemKind.Folder));
            if (made.AddedRows.Count > PreviewLimit) PreviewNote = $"And {made.AddedRows.Count - PreviewLimit} more.";
        }
        foreach (var name in (string[])[nameof(Kind), nameof(IsBookmarks), nameof(IsSpaces), nameof(HasPreview), nameof(PreviewNote), nameof(HasPreviewNote), nameof(Plan), nameof(CanImport)])
            Raise(name);
        ImportCommand.RaiseCanExecuteChanged();
    }

    private void Describe(SidebarImportPlan plan, string? where)
    {
        if (plan.ChangesNothing) Summary.Add("Everything in it is already here. Importing would change nothing.");
        else Summary.Add($"Importing adds {plan.Added.PreviewText()}{(where is null ? "" : " " + where)}.");
        if (plan.AlreadyHere > 0 && !plan.ChangesNothing) Summary.Add($"{Count(plan.AlreadyHere, "entry is", "entries are")} already here and will not be added again.");
    }

    private static string Count(int count, string one, string many) => count == 1 ? $"1 {one}" : $"{count} {many}";

    private void Import()
    {
        if (_plan is not { ChangesNothing: false } plan) return;
        try
        {
            var undo = plan switch
            {
                BookmarksImportPlan bookmarks => _session.ApplyBookmarksImport(bookmarks),
                SearchImportPlan spaces => _session.ApplySearchImport(spaces),
                _ => null,
            };
            Imported?.Invoke(plan.AddedIds.Count);
            _services.Notices.Show(undo is null ? "Nothing was imported." : $"Imported {plan.Added.PreviewText()}. Undo takes it back.");
            RequestClose();
        }
        catch (Exception e) when (e is LifeboatException or Lifeboat.Core.Sidebar.EditException or IOException)
        {
            // The data file is written whole or not at all: a failure here has changed nothing.
            Problem = $"Nothing was imported. {Errors.Describe(e).Message}";
        }
    }

    /// <summary>Raised after an import was applied, with how many records it added.</summary>
    public event Action<int>? Imported;
}

/// <summary>One line of the getting-started checklist (X9 item 7).</summary>
public sealed class GuideLineViewModel(GuideLine line) : ObservableObject
{
    public GuideLine Line { get; private set; } = line;
    public GuideStep Step => Line.Step;
    public string Title => Line.Title;
    public string Hint => Line.Hint;
    public bool IsDone => Line.IsDone;
    public string Mark => Line.IsDone ? "✓" : "○";
    public string AutomationName => $"{Line.Title}, {(Line.IsDone ? "done" : "not done yet")}. {Line.Hint}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;

    internal void Update(GuideLine line)
    {
        if (line == Line) return;
        Line = line;
        RaiseAll();
    }
}

/// <summary>
/// Shows the sidebar when the pointer rests on the screen edge (X5 item 8). On Windows asking where
/// the pointer is needs no permission. The edge is the left one, or the right one when the sidebar
/// is docked to the right. The pointer has to stay there for a moment, so that a pass across the
/// edge on the way to something else does nothing, and it has to leave before it can trigger again.
/// </summary>
public sealed class EdgeReveal(IPointerProbe? pointer, INativeWindows windows, TimeProvider clock, Func<string> sidebarMode, Action reveal)
{
    public static readonly TimeSpan Dwell = TimeSpan.FromMilliseconds(350);
    public static readonly TimeSpan PollInterval = TimeSpan.FromMilliseconds(100);
    public const int EdgePixels = 2;

    private DateTimeOffset? _since;
    private bool _fired;

    /// <summary>False when this build has no way to ask where the pointer is: the option is then shown as unavailable.</summary>
    public bool IsAvailable => pointer is not null;

    /// <summary>Look at the pointer once. True when this look revealed the sidebar.</summary>
    public bool Check()
    {
        if (pointer?.Position is not var (x, _))
        {
            _since = null;
            return false;
        }
        var area = windows.WorkAreaAtPointer();
        var atEdge = SidebarDocking.SideOf(sidebarMode()) == DockSide.Right
            ? x >= area.X + area.Width - 1 - EdgePixels
            : x <= area.X + EdgePixels;
        if (!atEdge)
        {
            _since = null;
            _fired = false;
            return false;
        }
        var now = clock.GetUtcNow();
        _since ??= now;
        if (_fired || now - _since < Dwell) return false;
        _fired = true;
        reveal();
        return true;
    }
}
