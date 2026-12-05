using System.Collections.ObjectModel;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;

namespace Lifeboat.App.ViewModels;

/// <summary>One row of the command bar.</summary>
public sealed class CommandBarRowViewModel(CommandBarResult result, bool firstInSection)
{
    public CommandBarResult Result { get; } = result;
    public string Title => Result.Title;
    public string Subtitle => Result.Subtitle;
    public bool HasSubtitle => Result.Subtitle.Length > 0;
    /// <summary>True for the first row of its section: the view draws the section's heading above it.</summary>
    public bool IsFirstInSection { get; } = firstInSection;

    public string SectionTitle => Result.Section switch
    {
        CommandBarSection.OpenTabs => "Open tabs",
        CommandBarSection.Pinned => "Favorites and pinned",
        CommandBarSection.Archive => "Archive",
        CommandBarSection.Bookmarks => "Bookmarks",
        CommandBarSection.History => "History",
        CommandBarSection.Actions => "Actions",
        _ => "Open",
    };

    public string Glyph => Result.Kind switch
    {
        CommandBarResultKind.Tab => "▭",
        CommandBarResultKind.Item => "★",
        CommandBarResultKind.ArchiveEntry => "↺",
        CommandBarResultKind.Bookmark => "☆",
        CommandBarResultKind.HistoryEntry => "◷",
        // Not the Mac's command key: Windows has none.
        CommandBarResultKind.Action => "›",
        CommandBarResultKind.OpenAddress => "↗",
        _ => "⌕",
    };

    public string ShortcutText => Result.Action?.Shortcut?.DisplayText ?? "";
    public bool HasShortcut => Result.Action?.Shortcut is not null;
    public string? SpaceName => Result.SpaceName;
    public bool HasSpace => !string.IsNullOrEmpty(Result.SpaceName);

    public string AutomationName
    {
        get
        {
            var kind = Result.Kind switch
            {
                CommandBarResultKind.Tab => "open tab",
                CommandBarResultKind.Item => "pinned",
                CommandBarResultKind.ArchiveEntry => "archived page",
                CommandBarResultKind.Bookmark => "bookmark",
                CommandBarResultKind.HistoryEntry => "visited page",
                CommandBarResultKind.Action => "action",
                CommandBarResultKind.OpenAddress => "open address",
                _ => "search the web",
            };
            var parts = new List<string> { Result.Title, kind };
            if (HasSpace) parts.Add($"in {Result.SpaceName}");
            if (HasShortcut) parts.Add(ShortcutText);
            return string.Join(", ", parts);
        }
    }

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

public enum CommandBarMode
{
    /// <summary>Find a tab, a pinned item or an archived page, or run an action (F7).</summary>
    Everything,
    /// <summary>The empty mini window with a search field (F5 requirement 5): what is typed opens in a mini window.</summary>
    MiniWindow,
}

/// <summary>
/// The command bar (F7): a centred search panel. Typing queries the engine; Up and Down move the
/// selection; Return carries out the selected row, Alt+Return shows where else the row's page can
/// be opened (Open With, X3), and Escape closes the panel having done nothing. Return runs an
/// action by itself only when its whole name was typed; otherwise the action is offered in the
/// list and has to be chosen (X6).
/// </summary>
public sealed partial class CommandBarViewModel : ScreenViewModel
{
    private readonly AppServices _services;
    private string _query = "";
    private CommandBarRowViewModel? _selected;
    private CommandBarMode _mode;
    private IReadOnlyList<CommandBarResult> _own = [];
    private IReadOnlyList<CommandBarResult> _fromBrowsers = [];
    private bool _moved;
    private int _generation;

    public CommandBarViewModel(AppServices services)
    {
        _services = services;
        ExecuteCommand = new AsyncCommand(p => ExecuteAsync(p as CommandBarRowViewModel ?? Selected, alternate: false), null, services.Report);
        ExecuteAlternateCommand = new AsyncCommand(p => ExecuteAsync(p as CommandBarRowViewModel ?? Selected, alternate: true), null, services.Report);
        OpenWithCommand = new RelayCommand(p => OpenWith(p as CommandBarRowViewModel ?? Selected));
        SelectNextCommand = new RelayCommand(() => MoveSelection(+1));
        SelectPreviousCommand = new RelayCommand(() => MoveSelection(-1));
        CloseCommand = new RelayCommand(RequestClose);
    }

    public override string Title => _mode == CommandBarMode.MiniWindow ? "New mini window" : "Lifeboat command bar";
    public CommandBarMode Mode => _mode;
    public ObservableCollection<CommandBarRowViewModel> Results { get; } = [];
    public bool HasResults => Results.Count > 0;

    public string Query
    {
        get => _query;
        set
        {
            if (Set(ref _query, value ?? "")) Requery();
        }
    }

    public CommandBarRowViewModel? Selected { get => _selected; set => Set(ref _selected, value); }

    public string Placeholder => _mode == CommandBarMode.MiniWindow
        ? "Type an address or a search to open in a mini window"
        : "Search tabs, pinned items and the archive, or run an action";

    public string Hint => _mode == CommandBarMode.MiniWindow
        ? "Enter opens a mini window · Esc closes"
        : _services.Session.OpenWithChoices().Count > 0
            ? "Enter opens · Alt+Enter chooses where to open · Esc closes"
            : "Enter opens · Esc closes";

    public string EmptyText => _query.Trim().Length == 0 ? "Nothing is open yet." : "Nothing matches.";

    public AsyncCommand ExecuteCommand { get; }
    public AsyncCommand ExecuteAlternateCommand { get; }
    /// <summary>Show the Open With choices for a row's page (X3).</summary>
    public RelayCommand OpenWithCommand { get; }
    public RelayCommand SelectNextCommand { get; }
    public RelayCommand SelectPreviousCommand { get; }
    public RelayCommand CloseCommand { get; }

    /// <summary>Start afresh: called each time the panel is shown.</summary>
    public void Open(CommandBarMode mode = CommandBarMode.Everything)
    {
        _mode = mode;
        _query = "";
        Raise(nameof(Query));
        Raise(nameof(Mode));
        Raise(nameof(Title));
        Raise(nameof(Placeholder));
        Raise(nameof(Hint));
        Requery();
    }

    private void Requery()
    {
        _own = _mode == CommandBarMode.MiniWindow
            ? _services.CommandBar.Query(_query).Where(r => r.Kind is CommandBarResultKind.OpenAddress or CommandBarResultKind.SearchWeb).ToArray()
            : _services.CommandBar.Query(_query);
        _fromBrowsers = [];
        _moved = false;
        var generation = ++_generation;
        Show();
        // The browser's own bookmarks and history (X9 item 2) arrive a moment later and are put in after the archive.
        if (_mode == CommandBarMode.Everything && _query.Trim().Length > 0 && _services.CommandBar.HasBrowserSources)
            _ = AddBrowserSourcesAsync(_query, generation);
    }

    private async Task AddBrowserSourcesAsync(string query, int generation)
    {
        IReadOnlyList<CommandBarResult> found;
        try
        {
            found = await _services.CommandBar.QueryBrowserSourcesAsync(query).ConfigureAwait(true);
        }
        catch (Exception e) when (e is Lifeboat.Drivers.DriverException or OperationCanceledException or IOException)
        {
            return;
        }
        if (found.Count == 0) return;
        _services.Ui.Post(() =>
        {
            // The user has typed on since: these answer an older question.
            if (generation != _generation) return;
            _fromBrowsers = found;
            Show();
        });
    }

    private void Show()
    {
        var results = CommandBarEngine.WithSources(_own, _fromBrowsers);
        var keep = _moved ? Selected?.Result : null;
        Results.Clear();
        CommandBarSection? section = null;
        foreach (var result in results)
        {
            Results.Add(new CommandBarRowViewModel(result, result.Section != section));
            section = result.Section;
        }
        // What Return acts on before the selection is moved: never an action whose name was only partly typed (X6).
        var at = _mode == CommandBarMode.MiniWindow ? (Results.Count > 0 ? 0 : -1) : CommandBarEngine.DefaultSelection(results);
        Selected = keep is not null && Results.FirstOrDefault(r => r.Result == keep) is { } same ? same : at < 0 ? null : Results[at];
        Raise(nameof(HasResults));
        Raise(nameof(EmptyText));
    }

    /// <summary>Move the selection by rows, wrapping at both ends.</summary>
    public void MoveSelection(int by)
    {
        if (Results.Count == 0) return;
        _moved = true;
        var index = Selected is null ? (by > 0 ? -1 : 0) : Results.IndexOf(Selected);
        index = ((index + by) % Results.Count + Results.Count) % Results.Count;
        Selected = Results[index];
    }

    /// <summary>Carry out a row and close the panel. The panel closes first, so that the browser it brings forward is not behind it.</summary>
    public async Task ExecuteAsync(CommandBarRowViewModel? row, bool alternate)
    {
        if (row is null) return;
        // Alt+Return on a page: the choices of where to open it. With none to offer it keeps its old meaning, a mini window.
        if (alternate && _mode == CommandBarMode.Everything && _services.CommandBar.OpenWithChoices(row.Result).Count > 0)
        {
            OpenWith(row);
            return;
        }
        RequestClose();
        var inMiniWindow = alternate || _mode == CommandBarMode.MiniWindow;
        if (!await _services.CommandBar.ExecuteAsync(row.Result, inMiniWindow).ConfigureAwait(true))
            _services.Notices.Show(row.Result.Kind == CommandBarResultKind.Action ? "There was nothing for that action to act on." : "That is no longer there.");
    }
}

public sealed partial class CommandBarViewModel
{
    /// <summary>Close the bar and ask where the row's page should open (X3). The row itself is left as it is.</summary>
    public void OpenWith(CommandBarRowViewModel? row)
    {
        if (row is null || !row.Result.HasPage) return;
        RequestClose();
        OpenWithActions.Ask(_services, row.Result.Url, row.Result.Title);
    }
}

/// <summary>An archive entry as a row (F8 requirement 6: title, address, Space, browser, time closed).</summary>
public sealed class ArchiveRowViewModel(ArchiveEntry entry, string browserName, TimeZoneInfo zone)
{
    public ArchiveEntry Entry { get; } = entry;
    public string Id => Entry.Id;
    public string Title => Entry.Title;
    public string Url => Entry.Url;
    public string SpaceName => Entry.SpaceName ?? (Entry.Reason == ArchiveReason.MiniWindow ? "Mini window" : "No Space");
    public string BrowserName { get; } = browserName;
    public string ClosedText => TimeZoneInfo.ConvertTime(Entry.ClosedAt, zone).ToString("d MMM yyyy, HH:mm", System.Globalization.CultureInfo.CurrentCulture);

    public string ReasonText => Entry.Reason switch
    {
        ArchiveReason.Auto => "Archived automatically",
        ArchiveReason.Manual => "Closed by hand",
        ArchiveReason.Clear => "Cleared",
        ArchiveReason.SpaceDeleted => "Its Space was deleted",
        _ => "Mini window",
    };

    public string Detail => $"{SpaceName} · {BrowserName} · {ClosedText} · {ReasonText}";
    public string AutomationName => $"{Title}, {SpaceName}, {BrowserName}, closed {ClosedText}, {ReasonText}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

/// <summary>
/// The archive (F8): every closed tab, newest first, searchable and filtered by Space. Restoring an
/// entry reopens it in its Space, subject to the routing rules; clearing asks first.
/// </summary>
public sealed class ArchiveViewModel : ScreenViewModel, IDisposable
{
    public const int PageSize = 200;

    private readonly AppServices _services;
    private readonly LifeboatSession _session;
    private readonly RefreshGate _gate;
    private string _query = "";
    private Choice _space;
    private int _shown = PageSize;
    private int _total;

    public ArchiveViewModel(AppServices services)
    {
        _services = services;
        _session = services.Session;
        _space = AllSpaces;
        _gate = new RefreshGate(services.Ui, Refresh);
        RestoreCommand = new AsyncCommand(p => p is ArchiveRowViewModel row ? RestoreAsync(row) : Task.CompletedTask, null, services.Report);
        OpenWithCommand = new RelayCommand(p => { if (p is ArchiveRowViewModel row) OpenWithActions.Ask(services, row.Url, row.Title); });
        CopyAddressCommand = new RelayCommand(p => { if (p is ArchiveRowViewModel row) services.Clipboard.SetText(row.Url); });
        ShowMoreCommand = new RelayCommand(() =>
        {
            _shown += PageSize;
            Refresh();
        }, () => HasMore);
        ClearCommand = new RelayCommand(AskToClear, () => _session.Archive.Count() > 0);
        CloseCommand = new RelayCommand(RequestClose);
        _session.Archive.Changed += _gate.Request;
        _session.Changed += _gate.Request;
        Refresh();
    }

    public static Choice AllSpaces { get; } = new("", "All Spaces");
    public override string Title => "Archive";
    public ObservableCollection<ArchiveRowViewModel> Entries { get; } = [];
    public ObservableCollection<Choice> SpaceChoices { get; } = [];

    public string Query
    {
        get => _query;
        set
        {
            if (!Set(ref _query, value ?? "")) return;
            _shown = PageSize;
            Refresh();
        }
    }

    public Choice SpaceFilter
    {
        get => _space;
        set
        {
            if (value is null || !Set(ref _space, value)) return;
            _shown = PageSize;
            Refresh();
        }
    }

    public bool HasEntries => Entries.Count > 0;
    public bool HasMore => Entries.Count < _total;
    public string CountText => _total == 0 ? EmptyText : Entries.Count < _total ? $"Showing {Entries.Count} of {_total}" : _total == 1 ? "1 page" : $"{_total} pages";
    public string EmptyText => _query.Trim().Length > 0 || _space.Id.Length > 0 ? "Nothing in the archive matches." : "The archive is empty. Tabs that are closed appear here.";

    public string RetentionText => _session.Document.Settings.ArchiveRetentionDays is { } days
        ? $"Archived pages are kept for {days:0.#} days. You can change this in settings."
        : "Archived pages are kept until you clear them.";

    public AsyncCommand RestoreCommand { get; }
    /// <summary>Open an entry's page in another browser, a profile or the mini window (X3). The entry stays in the archive.</summary>
    public RelayCommand OpenWithCommand { get; }
    public RelayCommand CopyAddressCommand { get; }
    public RelayCommand ShowMoreCommand { get; }
    public RelayCommand ClearCommand { get; }
    public RelayCommand CloseCommand { get; }

    public void Refresh()
    {
        var document = _session.Document;
        var choices = new List<Choice> { AllSpaces };
        choices.AddRange(document.SpacesInOrder().Select(s => new Choice(s.Id, s.Name)));
        if (!choices.Select(c => c.Id).SequenceEqual(SpaceChoices.Select(c => c.Id)) || !choices.Select(c => c.Label).SequenceEqual(SpaceChoices.Select(c => c.Label)))
        {
            var keep = _space.Id;
            SpaceChoices.Clear();
            foreach (var choice in choices) SpaceChoices.Add(choice);
            _space = SpaceChoices.FirstOrDefault(c => c.Id == keep) ?? AllSpaces;
            Raise(nameof(SpaceFilter));
        }

        var spaceId = _space.Id.Length == 0 ? null : _space.Id;
        var query = _query.Trim().Length == 0 ? null : _query;
        var entries = _session.Archive.Search(query, spaceId, _shown);
        _total = query is null ? _session.Archive.Count(spaceId) : entries.Count < _shown ? entries.Count : Math.Max(entries.Count + 1, _session.Archive.Search(query, spaceId, int.MaxValue).Count);
        var zone = _session.Clock.LocalTimeZone;
        Entries.Clear();
        foreach (var entry in entries)
            Entries.Add(new ArchiveRowViewModel(entry, entry.Browser is { } browser ? _session.Driver(browser)?.Descriptor.DisplayName ?? _session.Guide.DisplayName(browser) : "Unknown browser", zone));
        Raise(nameof(HasEntries));
        Raise(nameof(HasMore));
        Raise(nameof(CountText));
        Raise(nameof(EmptyText));
        Raise(nameof(RetentionText));
        ShowMoreCommand.RaiseCanExecuteChanged();
        ClearCommand.RaiseCanExecuteChanged();
    }

    /// <summary>Reopen an entry in its Space, subject to the routing rules (F8 requirement 8). The entry leaves the archive.</summary>
    public async Task RestoreAsync(ArchiveRowViewModel row)
    {
        var outcome = await _session.RestoreFromArchiveAsync(row.Id).ConfigureAwait(true);
        if (outcome.Note is { } note) _services.Notices.Show(note);
    }

    private void AskToClear() => ArchiveActions.AskToClear(_services);

    public override void OnClosed() => Dispose();

    public void Dispose()
    {
        _session.Archive.Changed -= _gate.Request;
        _session.Changed -= _gate.Request;
    }
}

/// <summary>What the archive window and the "Clear the archive" command share.</summary>
public static class ArchiveActions
{
    /// <summary>Clearing the archive asks for confirmation (F8 requirement 9), and can be undone.</summary>
    public static void AskToClear(AppServices services)
    {
        var session = services.Session;
        var count = session.Archive.Count();
        services.Windows.Show(new ConfirmViewModel("Clear the archive",
            count == 1 ? "Remove the 1 page in the archive? You can undo this straight afterwards." : $"Remove all {count} pages in the archive? You can undo this straight afterwards.",
            "Clear the archive", () => session.ClearArchive()));
    }
}
