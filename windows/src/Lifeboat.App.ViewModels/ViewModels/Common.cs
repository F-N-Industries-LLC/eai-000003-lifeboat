using System.Collections.ObjectModel;
using Lifeboat.App.Platform;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;
using Lifeboat.Pairing;

namespace Lifeboat.App.ViewModels;

/// <summary>Everything a view model may reach: the session, the commands, and the platform through its interfaces.</summary>
public sealed class AppServices
{
    public required LifeboatSession Session { get; init; }
    public required CommandRegistry Commands { get; init; }
    public required CommandBarEngine CommandBar { get; init; }
    public required IUiDispatcher Ui { get; init; }
    public required NoticeCenter Notices { get; init; }
    public required IClipboard Clipboard { get; init; }
    public required IShellOpener Opener { get; init; }
    public required IFileDialogs Dialogs { get; init; }
    public required IWindowManager Windows { get; init; }
    public required ISystemAppearance Appearance { get; init; }
    public required ShellPreferences Preferences { get; init; }
    public required DefaultBrowserRegistration DefaultBrowser { get; init; }
    public required StartAtLogin StartAtLogin { get; init; }
    public required ExtensionIds ExtensionIds { get; init; }
    /// <summary>Null when the app runs without a pairing host (a test, or a build without lifeboat-host.exe).</summary>
    public NativeHostSetup? NativeHost { get; init; }
    public HotkeyManager? Hotkeys { get; init; }
    public NativeMiniWindows? MiniWindows { get; init; }
    public PairingServer? Pairing { get; set; }
    /// <summary>True when the platform can say where the pointer is: "show the sidebar at the screen edge" is offered only then.</summary>
    public bool CanRevealAtEdge { get; init; }
    /// <summary>The diagnostics log (X9 item 8). Null in a test that has none.</summary>
    public Lifeboat.Core.Diagnostics.DiagnosticsLog? Diagnostics { get; init; }
    /// <summary>Checks whether Arc is running. Tests replace it.</summary>
    public Func<bool> IsArcRunning { get; init; } = () => Lifeboat.Core.ArcImport.ArcRunningCheck.IsArcRunning();
    /// <summary>Finds Arc's sidebar files on this PC. Tests replace it.</summary>
    public Func<IReadOnlyList<Lifeboat.Core.ArcImport.ArcSidebarLocator.Found>> FindArcSidebars { get; init; } =
        () => new Lifeboat.Core.ArcImport.ArcSidebarLocator().Find();

    /// <summary>What a failed command reports to. Every command of every view model uses it.</summary>
    public void Report(Exception e) => Ui.Post(() => Notices.Report(e));
}

/// <summary>Turns a failure into one sentence and, where there is one, the action that fixes it (F1 requirement 5).</summary>
public static class Errors
{
    public static (string Message, FixAction? Fix) Describe(Exception e) => e switch
    {
        LifeboatException l => (l.Message, l.Fix),
        EditException edit => (Describe(edit), null),
        DriverException driver => (Describe(driver), null),
        UnauthorizedAccessException or IOException => ($"The file could not be read or written. {e.Message}", null),
        OperationCanceledException => ("That was cancelled.", null),
        _ => (e.Message, null),
    };

    public static string Describe(EditException e) => e.Error switch
    {
        EditError.FavoritesFull => $"Favorites holds {SidebarRules.MaxFavorites} at most. Remove one to add another.",
        EditError.TooDeep => $"Folders can be nested {SidebarRules.MaxFolderDepth} levels deep at most.",
        EditError.NameRequired => "A name is needed.",
        EditError.NameTaken => "Another Space already has this name.",
        EditError.InvalidAddress => "That is not a web address. It must start with http:// or https://.",
        EditError.InvalidColor => "That is not a colour.",
        EditError.EmptyRule => "A rule needs an address part or a source app.",
        EditError.SafariProfile => "A Safari profile cannot be a destination.",
        EditError.InvalidDestination => "Choose where the rule sends links.",
        EditError.NotFound => "That is no longer there.",
        EditError.InvalidMove => e.Message == nameof(EditError.InvalidMove) ? "That cannot be moved there." : e.Message,
        _ => e.Message,
    };

    public static string Describe(DriverException e) => e.Kind switch
    {
        DriverErrorKind.NotInstalled => e.Detail is { Length: > 0 } name ? $"{name} is not installed on this PC." : "That browser is not installed on this PC.",
        DriverErrorKind.NotRunning => "That browser is not running.",
        DriverErrorKind.AccessDenied or DriverErrorKind.AccessNotDetermined =>
            "Lifeboat cannot see or change that browser's tabs until the Lifeboat extension is paired there.",
        DriverErrorKind.TimedOut => "The browser did not answer in time. Try again.",
        DriverErrorKind.TabNotFound => "That tab is no longer open.",
        DriverErrorKind.WindowNotFound => "That window is no longer open.",
        DriverErrorKind.Unsupported => "This browser cannot do that.",
        _ => e.Detail ?? "The browser could not do that.",
    };
}

/// <summary>
/// The strip at the foot of the sidebar: one message with at most one fixing action, and Undo for
/// the last destructive action while it can still be undone (constitution principle 8).
/// </summary>
public sealed class NoticeCenter : ObservableObject
{
    private readonly LifeboatSession _session;
    private readonly IUiDispatcher _ui;
    private string? _message;
    private FixAction? _fix;
    private string? _undoLabel;
    private string? _undoId;

    public NoticeCenter(LifeboatSession session, IUiDispatcher ui)
    {
        _session = session;
        _ui = ui;
        DismissCommand = new RelayCommand(Dismiss);
        UndoCommand = new AsyncCommand(UndoAsync, () => CanUndo, Report);
        RunFixCommand = new AsyncCommand(() => FixRequested is { } run && Fix is { } fix ? run(fix) : Task.CompletedTask, () => HasFix, Report);
        session.Undo.Changed += () => ui.Post(RefreshUndo);
        RefreshUndo();
    }

    public string? Message { get => _message; private set { if (Set(ref _message, value)) Raise(nameof(HasMessage)); } }
    public bool HasMessage => !string.IsNullOrEmpty(_message);
    public FixAction? Fix
    {
        get => _fix;
        private set
        {
            if (!Set(ref _fix, value)) return;
            Raise(nameof(HasFix));
            Raise(nameof(FixLabel));
            // A button bound to the command asks again only when told to.
            RunFixCommand.RaiseCanExecuteChanged();
        }
    }

    public bool HasFix => _fix is not null;
    public string? FixLabel => _fix?.Label;
    public string? UndoLabel { get => _undoLabel; private set { if (Set(ref _undoLabel, value)) Raise(nameof(CanUndo)); } }
    public bool CanUndo => _undoLabel is not null;

    public RelayCommand DismissCommand { get; }
    public AsyncCommand UndoCommand { get; }
    public AsyncCommand RunFixCommand { get; }

    /// <summary>Carries out a fixing action. The app controller sets it.</summary>
    public Func<FixAction, Task>? FixRequested { get; set; }

    /// <summary>Everything shown, oldest first. Tests and the screen reader's live region read it.</summary>
    public ObservableCollection<string> History { get; } = [];

    public void Show(string message, FixAction? fix = null)
    {
        Message = message;
        Fix = fix;
        History.Add(message);
        if (History.Count > 50) History.RemoveAt(0);
    }

    public void Report(Exception e)
    {
        var (message, fix) = Errors.Describe(e);
        Show(message, fix);
    }

    public void Dismiss()
    {
        Message = null;
        Fix = null;
    }

    /// <summary>Look at the Undo stack again. Called when it changes and when the latest entry's time runs out.</summary>
    public void RefreshUndo()
    {
        var latest = _session.Undo.Latest;
        _undoId = latest?.Id;
        UndoLabel = latest is null ? null : $"Undo: {latest.Label}";
        UndoCommand.RaiseCanExecuteChanged();
        NextExpiry = latest?.ExpiresAt;
    }

    /// <summary>When the Undo offer on show stops being valid, or null. The app controller sets a timer for it.</summary>
    public DateTimeOffset? NextExpiry { get; private set; }

    private async Task UndoAsync()
    {
        await _session.Undo.UndoAsync(_undoId).ConfigureAwait(true);
        _ui.Post(RefreshUndo);
    }
}

/// <summary>What to draw for a Space's or an item's icon: the emoji itself, or a letter when there is none.</summary>
public static class IconText
{
    private static readonly Dictionary<string, string> Symbols = new(StringComparer.OrdinalIgnoreCase)
    {
        ["star"] = "★", ["heart"] = "♥", ["house"] = "🏠", ["home"] = "🏠", ["briefcase"] = "💼", ["book"] = "📖", ["bookmark"] = "🔖",
        ["planet"] = "🪐", ["leaf"] = "🍃", ["flame"] = "🔥", ["bolt"] = "⚡", ["moon"] = "🌙", ["sun"] = "☀", ["cloud"] = "☁", ["music"] = "🎵",
        ["gamecontroller"] = "🎮", ["cart"] = "🛒", ["person"] = "👤", ["people"] = "👥", ["flag"] = "⚑", ["code"] = "⌨", ["terminal"] = "⌨",
        ["graduationcap"] = "🎓", ["airplane"] = "✈", ["camera"] = "📷", ["chart"] = "📈", ["mail"] = "✉", ["calendar"] = "📅", ["folder"] = "📁",
    };

    /// <param name="icon">One emoji, or "symbol:&lt;name&gt;", or null.</param>
    /// <param name="name">What the icon stands for; its first letter is used when there is no icon to draw.</param>
    public static string For(string? icon, string name)
    {
        if (!string.IsNullOrWhiteSpace(icon))
        {
            if (!icon.StartsWith("symbol:", StringComparison.Ordinal)) return icon;
            if (Symbols.TryGetValue(icon[7..], out var glyph)) return glyph;
        }
        var trimmed = name.Trim();
        return trimmed.Length == 0 ? "•" : char.ToUpperInvariant(trimmed[0]).ToString();
    }

    /// <summary>The letter drawn for a site without a picture: the first letter of its host name.</summary>
    public static string ForSite(string? url, string title)
    {
        var host = Address.Site(url);
        var from = string.IsNullOrEmpty(host) ? title.Trim() : host;
        return from.Length == 0 ? "•" : char.ToUpperInvariant(from[0]).ToString();
    }
}

/// <summary>A small dialog that asks for one line of text: a folder's name, a new name.</summary>
public sealed class TextPromptViewModel : ScreenViewModel
{
    private readonly Func<string, string?> _accept;
    private string _text;
    private string? _error;

    /// <param name="accept">Carries the answer out. Returns null when done, or a sentence saying why the text will not do.</param>
    public TextPromptViewModel(string title, string label, string initial, string acceptLabel, Func<string, string?> accept)
    {
        Title = title;
        Label = label;
        AcceptLabel = acceptLabel;
        _text = initial;
        _accept = accept;
        AcceptCommand = new RelayCommand(Accept);
        CancelCommand = new RelayCommand(RequestClose);
    }

    public override string Title { get; }
    public string Label { get; }
    public string AcceptLabel { get; }
    public string Text { get => _text; set => Set(ref _text, value); }
    public string? Error { get => _error; private set { if (Set(ref _error, value)) Raise(nameof(HasError)); } }
    public bool HasError => _error is not null;
    public RelayCommand AcceptCommand { get; }
    public RelayCommand CancelCommand { get; }

    private void Accept()
    {
        try
        {
            Error = _accept(Text);
        }
        catch (EditException e)
        {
            Error = Errors.Describe(e);
        }
        if (Error is null) RequestClose();
    }
}

/// <summary>One choice in a picker.</summary>
public sealed record Choice(string Id, string Label, string? Detail = null)
{
    /// <summary>What a screen reader says for the row: the label, then the detail when there is one.</summary>
    public string AutomationName => string.IsNullOrEmpty(Detail) ? Label : $"{Label}, {Detail}";

    public override string ToString() => Label;
}

/// <summary>Asks the user to pick a Space: where a mini window's page goes, where a tab moves to.</summary>
public sealed class SpacePickerViewModel : ScreenViewModel
{
    private readonly Func<string, Task> _picked;
    private SpaceChoice? _selected;

    public SpacePickerViewModel(AppServices services, string title, string prompt, Func<string, Task> picked)
    {
        Title = title;
        Prompt = prompt;
        _picked = picked;
        var active = services.Session.ActiveSpaceId;
        var number = 0;
        foreach (var space in services.Session.Document.SpacesInOrder())
            Spaces.Add(new SpaceChoice(space.Id, space.Name, space.Color, IconText.For(space.Icon, space.Name), ++number, space.Id == active));
        _selected = Spaces.FirstOrDefault(s => s.IsActive) ?? Spaces.FirstOrDefault();
        PickCommand = new AsyncCommand(p => PickAsync(p as SpaceChoice ?? Selected), _ => Spaces.Count > 0, services.Report);
        CancelCommand = new RelayCommand(RequestClose);
    }

    public override string Title { get; }
    public string Prompt { get; }
    public ObservableCollection<SpaceChoice> Spaces { get; } = [];
    public bool HasSpaces => Spaces.Count > 0;
    public string EmptyText => "There are no Spaces yet. Create one from the sidebar first.";
    public SpaceChoice? Selected { get => _selected; set => Set(ref _selected, value); }
    public AsyncCommand PickCommand { get; }
    public RelayCommand CancelCommand { get; }

    private async Task PickAsync(SpaceChoice? choice)
    {
        if (choice is null) return;
        RequestClose();
        await _picked(choice.Id).ConfigureAwait(true);
    }
}

public sealed record SpaceChoice(string Id, string Name, string Color, string Icon, int Number, bool IsActive)
{
    public string AutomationName => IsActive ? $"Space {Name}, current" : $"Space {Name}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

/// <summary>An open tab as a picker lists it.</summary>
public sealed record TabChoice(TabRef Tab, string Title, string Url, string Icon)
{
    /// <summary>Where the tab is, when the list mixes browsers and Spaces: "Work · Google Chrome".</summary>
    public string? Place { get; init; }
    public bool HasPlace => !string.IsNullOrEmpty(Place);
    public string AutomationName => HasPlace ? $"{Title}, {Address.Site(Url)}, {Place}" : $"{Title}, {Address.Site(Url)}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

/// <summary>Asks the user to pick an open tab: the one to show beside the current tab (E3, "Split with").</summary>
public sealed class TabPickerViewModel : ScreenViewModel
{
    private readonly Func<TabRef, Task> _picked;
    private TabChoice? _selected;

    public TabPickerViewModel(AppServices services, string title, string prompt, IEnumerable<LiveTab> tabs, Func<TabRef, Task> picked)
    {
        Title = title;
        Prompt = prompt;
        _picked = picked;
        foreach (var tab in tabs)
            Tabs.Add(new TabChoice(tab.Ref, string.IsNullOrWhiteSpace(tab.Title) ? tab.Url : tab.Title, tab.Url, IconText.ForSite(tab.Url, tab.Title)));
        _selected = Tabs.FirstOrDefault();
        PickCommand = new AsyncCommand(p => PickAsync(p as TabChoice ?? Selected), _ => Tabs.Count > 0, services.Report);
        CancelCommand = new RelayCommand(RequestClose);
    }

    public override string Title { get; }
    public string Prompt { get; }
    public ObservableCollection<TabChoice> Tabs { get; } = [];
    public bool HasTabs => Tabs.Count > 0;
    public string EmptyText => "There is no other tab open in this browser to put beside it.";
    public TabChoice? Selected { get => _selected; set => Set(ref _selected, value); }
    public AsyncCommand PickCommand { get; }
    public RelayCommand CancelCommand { get; }

    private async Task PickAsync(TabChoice? choice)
    {
        if (choice is null) return;
        RequestClose();
        await _picked(choice.Tab).ConfigureAwait(true);
    }
}

/// <summary>A yes-or-no question before something that cannot be taken back lightly (F8 requirement 9).</summary>
public sealed class ConfirmViewModel : ScreenViewModel
{
    public ConfirmViewModel(string title, string question, string confirmLabel, Action confirmed)
    {
        Title = title;
        Question = question;
        ConfirmLabel = confirmLabel;
        ConfirmCommand = new RelayCommand(() =>
        {
            RequestClose();
            confirmed();
        });
        CancelCommand = new RelayCommand(RequestClose);
    }

    public override string Title { get; }
    public string Question { get; }
    public string ConfirmLabel { get; }
    public RelayCommand ConfirmCommand { get; }
    public RelayCommand CancelCommand { get; }
}

/// <summary>A browser as a picker shows it.</summary>
public sealed record BrowserChoice(string Id, string Name, bool IsInstalled)
{
    public string Label => IsInstalled ? Name : $"{Name} (not installed)";
    public override string ToString() => Label;
}

/// <summary>A browser profile as a picker shows it. An empty directory means "no particular profile".</summary>
public sealed record ProfileChoice(string Directory, string Name)
{
    public static ProfileChoice None { get; } = new("", "No particular profile");
    public bool IsNone => Directory.Length == 0;
    public override string ToString() => Name;
}
