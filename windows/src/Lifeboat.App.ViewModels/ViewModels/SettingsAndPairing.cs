using System.Collections.ObjectModel;
using Lifeboat.App.Platform;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Drivers;
using Lifeboat.Pairing;

namespace Lifeboat.App.ViewModels;

/// <summary>The pages of the settings window, in the order its tabs stand.</summary>
public static class SettingsPages
{
    public const int General = 0;
    public const int Browsers = 1;
    public const int Features = 2;
    public const int Shortcuts = 3;
    public const int Routing = 4;
    public const int MiniWindow = 5;
    public const int Pairing = 6;
    public const int Data = 7;
    public const int Count = 8;

    public static int Of(SettingsSection section) => section switch
    {
        SettingsSection.Browsers => Browsers,
        SettingsSection.Shortcuts => Shortcuts,
        SettingsSection.Routing => Routing,
        SettingsSection.Pairing => Pairing,
        _ => General,
    };
}

/// <summary>One feature with its switch (constitution principle 13: every feature is a module that can be switched off).</summary>
public sealed class ModuleToggleViewModel(string id, string name, string description, string? limit, Func<bool> get, Action<bool> set) : ObservableObject
{
    public string Id { get; } = id;
    public string Name { get; } = name;
    public string Description { get; } = description;
    /// <summary>What this feature cannot do on Windows or without the extension, stated beside it (constitution principle 5).</summary>
    public string? Limit { get; } = limit;
    public bool HasLimit => Limit is not null;

    public bool IsEnabled
    {
        get => get();
        set
        {
            if (value == get()) return;
            set(value);
            Raise();
        }
    }

    public string AutomationName => $"{Name}. {Description}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
    internal void Refresh() => Raise(nameof(IsEnabled));
}

/// <summary>The features, in the order settings lists them, with what each cannot do here.</summary>
public static class ModuleCatalog
{
    public static IReadOnlyList<(string Id, string Name, string Description, string? Limit)> All { get; } =
    [
        (Modules.Spaces, "Spaces", "Named Spaces, each with its own pinned items, open tabs, colour and home browser.", null),
        (Modules.Sidebar, "Sidebar", "Favorites, pinned tabs, folders and open tabs in one list, floating or docked to the browser.",
            "Open tabs are listed only for browsers where the Lifeboat extension is paired. Windows gives Lifeboat no other way to see a browser's tabs."),
        (Modules.MiniWindow, "Mini window", "Links from other apps open in a small temporary window.",
            "Needs Lifeboat to be the default browser. Without the paired extension an idle mini window is archived under the address it was opened with."),
        (Modules.Routing, "Link routing", "Rules that send links to a Space, a browser, a profile or the mini window.",
            "The source app of a link is the app in front when the link arrives. Opera profiles cannot be targeted."),
        (Modules.CommandBar, "Command bar", "One shortcut to find any tab, pinned item or archived page and to run any action.",
            "Replacing Ctrl+T works only while a connected browser is in front, and needs a system-wide keyboard hook."),
        (Modules.QuickKeys, "Quick keys", "Copy the current tab's address, copy it as a Markdown link, switch to the previous tab.",
            "The current tab is known only for browsers where the extension is paired."),
        (Modules.AutoArchive, "Auto-archive", "Tabs you have stopped using close themselves and stay findable in the archive.",
            "Works for browsers where the extension is paired."),
        (Modules.ArcImport, "Arc import", "Rebuild your Arc sidebar: Spaces, folders, pinned tabs and favorites.", null),
        (Modules.Backup, "Backup and transfer", "All your Lifeboat data in one file, plus an automatic daily copy.", null),
        (Modules.Pairing, "Pairing with the extension", "The app and the Lifeboat extension act as one.",
            "Opera cannot pair: it has no registration Lifeboat knows of."),
        (Modules.Peek, "Peek", "Links that lead elsewhere open in a preview on top of the page.", "Needs the paired extension. It happens inside the page."),
        (Modules.SplitView, "Split View", "Two pages side by side, driven from the sidebar.", "Needs the paired extension in a browser that has its own Split View."),
        (Modules.Boosts, "Boosts", "Restyle and declutter the sites you visit every day.", "Needs the paired extension. Boosts are made in the extension; the app switches them."),
        (Modules.Media, "Media controls", "Control whatever is playing from the sidebar.", "Needs the paired extension."),
        (Modules.RecentTabs, "Recent-tab picker", "Tap the shortcut to go back to the previous tab; hold it and repeat the key to walk through recent tabs.",
            "Lists tabs only of browsers where the extension is paired."),
        (Modules.MultiSelect, "Selecting several tabs", "Ctrl-click and Shift-click open tabs, then pin, move or close them together. One Undo reverses the lot.", null),
        (Modules.OtherImports, "Bookmarks and Spaces imports", "Bring in a bookmarks file from any browser, or a Spaces export.", null),
        (Modules.OpenInBrowser, "Open in another browser", "Send any tab, pinned item or archived page to another connected browser, a profile or the mini window.",
            "Opera profiles cannot be targeted."),
        (Modules.Guide, "Getting-started guide", "A short checklist in the sidebar that ticks itself off.", null),
        (Modules.Diagnostics, "Diagnostics log", "A small log on this PC for working out what went wrong. It holds no addresses and no titles and is never sent anywhere.", null),
    ];
}

/// <summary>A command with its shortcut, as a row of the shortcuts list (constitution principle 10).</summary>
public sealed class ShortcutRowViewModel(ShortcutBinding binding, string? conflict, string? failure) : ObservableObject
{
    private bool _isRecording;
    private string? _message;

    public ShortcutBinding Binding { get; } = binding;
    public string CommandId => Binding.Command.Id;
    public string Title => Binding.Command.Title;
    public string Category => Binding.Command.Category;
    public string ShortcutText => Binding.IsUnreadable ? "Unreadable" : Binding.Shortcut?.DisplayText ?? "None";
    public bool IsDefault => Binding.IsDefault;
    public bool CanReset => !Binding.IsDefault;
    public bool HasShortcut => Binding.Shortcut is not null;
    /// <summary>Set when another command has the same shortcut: which one, and which of them the key works for.</summary>
    public string? Conflict { get; } = conflict;
    /// <summary>Set when Windows would not register the shortcut.</summary>
    public string? Failure { get; } = failure;
    public string? Problem => Message ?? Conflict ?? Failure;
    public bool HasProblem => Problem is not null;
    /// <summary>True while the row waits for the user to press the new shortcut.</summary>
    public bool IsRecording { get => _isRecording; internal set { if (Set(ref _isRecording, value)) Raise(nameof(RecordLabel)); } }
    public string RecordLabel => _isRecording ? "Press the new shortcut…" : "Change";
    /// <summary>Why the shortcut just pressed was not taken.</summary>
    public string? Message { get => _message; internal set { if (Set(ref _message, value)) { Raise(nameof(Problem)); Raise(nameof(HasProblem)); } } }
    public string AutomationName => $"{Title}, shortcut {ShortcutText}{(HasProblem ? ". " + Problem : "")}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

/// <summary>A browser in settings: how it stands, the one fixing action, its profiles and its limits.</summary>
public sealed class BrowserRowViewModel(BrowserConnection connection, IReadOnlyList<string> limits)
{
    public BrowserConnection Connection { get; } = connection;
    public BrowserId Id => Connection.Browser;
    public string Name => Connection.Descriptor.DisplayName;
    public bool IsConnected => Connection.IsChosen;
    public bool IsInstalled => Connection.Status != ConnectionStatus.NotInstalled;
    public bool CanConnect => IsInstalled && !Connection.IsChosen;
    public bool CanDisconnect => Connection.IsChosen;

    public string StatusText => Connection.Status switch
    {
        ConnectionStatus.Connected => "Connected. Lifeboat sees its tabs.",
        ConnectionStatus.NotConnected => "Not connected",
        ConnectionStatus.NotInstalled => "Not installed",
        ConnectionStatus.NotRunning => "Connected. Not running.",
        ConnectionStatus.AccessNeeded => "Connected for opening links. The extension is not paired.",
        _ => "Pairing was declined",
    };

    public string? Message => Connection.Message;
    public bool HasMessage => !string.IsNullOrEmpty(Connection.Message);
    public FixAction? Fix => Connection.Fix;
    public bool HasFix => Connection.Fix is not null;
    public string? FixLabel => Connection.Fix?.Label;
    public string ProfilesText => Connection.Profiles.Count == 0 ? "" : "Profiles: " + string.Join(", ", Connection.Profiles.Select(p => p.Name));
    public bool HasProfiles => Connection.Profiles.Count > 0;
    /// <summary>What Lifeboat cannot do with this browser, stated in plain sight.</summary>
    public IReadOnlyList<string> Limits { get; } = limits;
    public bool HasLimits => Limits.Count > 0;
    public string AutomationName => $"{Name}, {StatusText}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

/// <summary>How one browser stands with the extension (E6).</summary>
public sealed class PairingRowViewModel(NativeHostStatus? host, BrowserDescriptor browser, PairingConnection? connection, bool everPaired)
{
    public BrowserId Id => browser.Id;
    public string Name => browser.DisplayName;
    public PairingState? State => connection?.State;
    public bool IsPaired => connection?.State == PairingState.Paired;
    public bool CanUnpair => IsPaired || everPaired;
    public bool CanPairAgain => connection?.State == PairingState.Declined;
    public bool CanInstallExtension => host is { IsInstalled: true, CanPair: true } && connection is null;

    public string StateText => host switch
    {
        { IsInstalled: false } => "Not installed",
        { CanPair: false } => "Cannot pair",
        _ => connection?.State switch
        {
            PairingState.Paired => "Paired",
            PairingState.AwaitingConfirmation => "Waiting for you to confirm",
            PairingState.Declined => "Declined",
            PairingState.Refused => "Not paired: the extension is newer than this app, or pairing is switched off",
            PairingState.Connecting => "Connecting",
            _ => everPaired ? "Paired before. The extension is not connected now." : "The extension is not connected",
        },
    };

    public string? Note => host?.Note;
    public bool HasNote => host?.Note is not null;
    public string? ProfileHint => connection?.ProfileHint;

    /// <summary>What the sidebar gains from this browser's extension (E6 requirement 4), or what the browser lacks.</summary>
    public string CapabilitiesText
    {
        get
        {
            if (connection is not { State: PairingState.Paired }) return "";
            var c = connection.Capabilities;
            var has = new List<string> { "live tabs", "media controls", "Peek", "Boost switches" };
            if (c.TabGroups) has.Add("tab groups");
            if (c.SplitView) has.Add("Split View");
            var lacks = new List<string>();
            if (!c.SplitView) lacks.Add("Split View");
            if (!c.TabsMove) lacks.Add("moving tabs");
            if (!c.UserScripts) lacks.Add("Boost scripts (the browser's user-scripts setting is off)");
            return $"Adds: {string.Join(", ", has)}." + (lacks.Count > 0 ? $" Not available in this browser: {string.Join(", ", lacks)}." : "");
        }
    }

    public bool HasCapabilities => CapabilitiesText.Length > 0;
    public string AutomationName => $"{Name}, {StateText}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

/// <summary>The one pairing question (E6 requirement 1).</summary>
public sealed class PairingConfirmationViewModel : ScreenViewModel
{
    private readonly TaskCompletionSource<bool> _answer = new(TaskCreationOptions.RunContinuationsAsynchronously);

    public PairingConfirmationViewModel(BrowserDescriptor browser, string? profileHint)
    {
        Question = IPairingConfirmation.Question(browser);
        ProfileText = string.IsNullOrWhiteSpace(profileHint) ? null : $"Profile: {profileHint}";
        Explanation = $"The Lifeboat extension in {browser.DisplayName} is asking to connect. Once paired, Lifeboat shows that browser's tabs as they change and " +
                      "the sidebar gains media controls, Peek, Split View and Boost switches. Your data stays on this PC, and each keeps working if the other is removed.";
        PairCommand = new RelayCommand(() => Answer(true));
        DeclineCommand = new RelayCommand(() => Answer(false));
    }

    public override string Title => "Pair with the Lifeboat extension";
    public string Question { get; }
    public string? ProfileText { get; }
    public bool HasProfile => ProfileText is not null;
    public string Explanation { get; }
    public RelayCommand PairCommand { get; }
    public RelayCommand DeclineCommand { get; }
    public Task<bool> Answered => _answer.Task;

    private void Answer(bool yes)
    {
        _answer.TrySetResult(yes);
        RequestClose();
    }

    /// <summary>Closing the window without answering declines.</summary>
    public override void OnClosed() => _answer.TrySetResult(false);
}

/// <summary>Shows the pairing question in a window and waits for the answer.</summary>
public sealed class PairingConfirmer(IUiDispatcher ui, IWindowManager windows) : IPairingConfirmation
{
    public async Task<bool> ConfirmAsync(BrowserDescriptor browser, string? profileHint, CancellationToken cancellationToken = default)
    {
        var question = new PairingConfirmationViewModel(browser, profileHint);
        ui.Post(() => windows.Show(question));
        await using var registration = cancellationToken.Register(() => ui.Post(() => windows.Close(question))).ConfigureAwait(false);
        return await question.Answered.ConfigureAwait(false);
    }
}

/// <summary>Pairing status for every browser, and the controls that go with it (E6).</summary>
public sealed class PairingViewModel : ObservableObject, IDisposable
{
    private readonly AppServices _services;
    private readonly LifeboatSession _session;
    private readonly RefreshGate _gate;
    private readonly IPairingTokenStore? _tokens;
    private PairingServer? _server;

    public PairingViewModel(AppServices services, IPairingTokenStore? tokens = null)
    {
        _services = services;
        _session = services.Session;
        _tokens = tokens;
        _gate = new RefreshGate(services.Ui, Refresh);
        UnpairCommand = new AsyncCommand(p => p is PairingRowViewModel row ? UnpairAsync(row) : Task.CompletedTask, null, services.Report);
        PairAgainCommand = new AsyncCommand(p => p is PairingRowViewModel row
            ? _session.RunFixAsync(new FixAction(FixKind.PairAgain, "Pair again", row.Id))
            : Task.CompletedTask, null, services.Report);
        InstallExtensionCommand = new AsyncCommand(p => p is PairingRowViewModel row ? InstallExtensionAsync(row) : Task.CompletedTask, null, services.Report);
        RepairCommand = new RelayCommand(() =>
        {
            services.NativeHost?.EnsureInstalled();
            Refresh();
        });
        _session.Changed += _gate.Request;
        Attach(services.Pairing);
    }

    public ObservableCollection<PairingRowViewModel> Browsers { get; } = [];
    public bool IsModuleOn => _session.IsModuleEnabled(Modules.Pairing);
    /// <summary>Set when the pairing host cannot be installed at all.</summary>
    public string? HostProblem => _services.NativeHost is null ? "This build has no pairing host, so the extension cannot connect." : _services.NativeHost.Problem;
    public bool HasHostProblem => HostProblem is not null;

    public string Explanation =>
        "Windows gives an app no way to see a browser's tabs. The Lifeboat extension does: paired, it tells the app about tabs as they change " +
        "and adds media controls, Peek, Split View and Boost switches to the sidebar. Either one keeps working without the other.";

    public AsyncCommand UnpairCommand { get; }
    public AsyncCommand PairAgainCommand { get; }
    public AsyncCommand InstallExtensionCommand { get; }
    public RelayCommand RepairCommand { get; }

    /// <summary>Follow a pairing server's connections. Called once the server exists.</summary>
    public void Attach(PairingServer? server)
    {
        if (_server is not null) _server.ConnectionChanged -= OnConnectionChanged;
        _server = server;
        if (_server is not null) _server.ConnectionChanged += OnConnectionChanged;
        Refresh();
    }

    private void OnConnectionChanged(PairingConnection _) => _gate.Request();

    public void Refresh()
    {
        var statuses = _services.NativeHost?.Status() ?? [];
        var connections = _server?.Connections ?? [];
        Browsers.Clear();
        foreach (var driver in _session.Drivers)
        {
            var descriptor = driver.Descriptor;
            var host = statuses.FirstOrDefault(s => s.Browser == descriptor.Id);
            // The connection that says most about this browser: a paired one first, then one waiting for an answer.
            var connection = connections.Where(c => c.Browser == descriptor.Id)
                .OrderBy(c => c.State switch { PairingState.Paired => 0, PairingState.AwaitingConfirmation => 1, PairingState.Declined => 2, _ => 3 })
                .FirstOrDefault(c => c.State != PairingState.Closed);
            Browsers.Add(new PairingRowViewModel(host, descriptor, connection, _tokens?.HasAny(descriptor.Id) ?? false));
        }
        Raise(nameof(IsModuleOn));
        Raise(nameof(HostProblem));
        Raise(nameof(HasHostProblem));
    }

    private async Task UnpairAsync(PairingRowViewModel row)
    {
        if (_server is not null) await _server.UnpairAsync(row.Id).ConfigureAwait(true);
        else _tokens?.Forget(row.Id);
        Refresh();
    }

    private async Task InstallExtensionAsync(PairingRowViewModel row)
    {
        if (_services.ExtensionIds.Listing(row.Id) is not { } listing || _session.Driver(row.Id) is not { } driver)
        {
            _services.Notices.Show("The extension's store page is not known to this build of Lifeboat.");
            return;
        }
        await driver.OpenAsync(new OpenRequest(listing)).ConfigureAwait(true);
    }

    public void Dispose()
    {
        _session.Changed -= _gate.Request;
        if (_server is not null) _server.ConnectionChanged -= OnConnectionChanged;
    }
}

/// <summary>
/// Settings: every feature switchable, every shortcut rebindable with its conflicts shown, every
/// browser with its limits stated, and the optional things Lifeboat asks for only when turned on.
/// </summary>
public sealed class SettingsViewModel : ScreenViewModel, IDisposable
{
    private readonly AppServices _services;
    private readonly LifeboatSession _session;
    private readonly RefreshGate _gate;
    private ShortcutRowViewModel? _recording;
    private int _selectedPage;

    public SettingsViewModel(AppServices services, RoutingViewModel routing, MiniWindowsViewModel miniWindows, PairingViewModel pairing)
    {
        _services = services;
        _session = services.Session;
        Routing = routing;
        MiniWindows = miniWindows;
        Pairing = pairing;
        _gate = new RefreshGate(services.Ui, Refresh);

        foreach (var (id, name, description, limit) in ModuleCatalog.All)
            Features.Add(new ModuleToggleViewModel(id, name, description, limit, () => _session.IsModuleEnabled(id), on => _session.SetModuleEnabled(id, on)));

        ConnectCommand = new AsyncCommand(p => p is BrowserRowViewModel row ? ConnectAsync(row, true) : Task.CompletedTask, null, services.Report);
        DisconnectCommand = new AsyncCommand(p => p is BrowserRowViewModel row ? ConnectAsync(row, false) : Task.CompletedTask, null, services.Report);
        RunFixCommand = new AsyncCommand(p => p is BrowserRowViewModel { Fix: { } fix } && services.Notices.FixRequested is { } run ? run(fix) : Task.CompletedTask, null, services.Report);
        RecordShortcutCommand = new RelayCommand(p => { if (p is ShortcutRowViewModel row) BeginRecording(row); });
        ResetShortcutCommand = new RelayCommand(p => { if (p is ShortcutRowViewModel row) SetShortcut(row, null, unbind: false); });
        ClearShortcutCommand = new RelayCommand(p => { if (p is ShortcutRowViewModel row) SetShortcut(row, null, unbind: true); });
        ExportCommand = new AsyncCommand(() => services.Commands.RunAsync(CommandIds.BackupExport), null, services.Report);
        ImportCommand = new AsyncCommand(() => services.Commands.RunAsync(CommandIds.BackupImport), null, services.Report);
        ArcImportCommand = new AsyncCommand(() => services.Commands.RunAsync(CommandIds.ArcImportStart), null, services.Report);
        OpenDataFolderCommand = new RelayCommand(() => services.Opener.Open(_session.Store.Directory));
        RevealLogCommand = new AsyncCommand(() => services.Commands.RunAsync(CommandIds.HelpRevealLog), null, services.Report);
        ShowGuideCommand = new AsyncCommand(() => services.Commands.RunAsync(CommandIds.HelpGuide), null, services.Report);
        ImportBookmarksCommand = new AsyncCommand(() => services.Commands.RunAsync(CommandIds.ImportBookmarks), null, services.Report);
        AddHandoffPatternCommand = new RelayCommand(AddHandoffPattern);
        RemoveHandoffPatternCommand = new RelayCommand(p => { if (p is string pattern) RemoveHandoffPattern(pattern); });
        CloseCommand = new RelayCommand(RequestClose);

        _session.Changed += _gate.Request;
        if (services.Hotkeys is { } hotkeys) hotkeys.FailuresChanged += _gate.Request;
        Refresh();
    }

    public override string Title => "Lifeboat settings";
    public RoutingViewModel Routing { get; }
    public MiniWindowsViewModel MiniWindows { get; }
    public PairingViewModel Pairing { get; }
    /// <summary>One of <see cref="SettingsPages"/>.</summary>
    public int SelectedPage { get => _selectedPage; set => Set(ref _selectedPage, Math.Clamp(value, 0, SettingsPages.Count - 1)); }

    // ---- General ----

    public IReadOnlyList<Choice> Appearances { get; } = [new("system", "Follow Windows"), new("light", "Light"), new("dark", "Dark")];

    public Choice Appearance
    {
        get => Appearances.FirstOrDefault(a => a.Id == _session.Document.Settings.Appearance) ?? Appearances[0];
        set { if (value is not null && value.Id != _session.Document.Settings.Appearance) _session.UpdateSettings(s => s.Appearance = value.Id); }
    }

    public IReadOnlyList<Choice> SidebarModes { get; } =
    [
        new("floating", "Floating: its own window"), new("dockedLeft", "Docked to the left edge of the browser"),
        new("dockedRight", "Docked to the right edge of the browser"),
    ];

    public Choice SidebarMode
    {
        get => SidebarModes.FirstOrDefault(m => m.Id == _session.Document.Settings.SidebarMode) ?? SidebarModes[0];
        set { if (value is not null && value.Id != _session.Document.Settings.SidebarMode) _session.UpdateSettings(s => s.SidebarMode = value.Id); }
    }

    public string DockingNote => "Docked, the sidebar follows the browser window as it moves and hides while there is no browser window to attach to.";
    public bool CompactSidebar { get => _session.Document.Settings.CompactSidebar; set { if (value != CompactSidebar) _session.UpdateSettings(s => s.CompactSidebar = value); } }
    public bool FloatingSidebarOnTop { get => _services.Preferences.FloatingSidebarOnTop; set { _services.Preferences.FloatingSidebarOnTop = value; Raise(); } }

    // ---- Section X: sidebar comforts, command bar sources, hand-off tabs, the guide, the log ----

    public IReadOnlyList<Choice> TextSizes { get; } = [new("small", "Small"), new("medium", "Medium"), new("large", "Large"), new("larger", "Larger")];

    /// <summary>The size of the sidebar's text (X5 item 2).</summary>
    public Choice SidebarTextSize
    {
        get => TextSizes.FirstOrDefault(t => t.Id == _session.Document.Settings.SidebarTextSize) ?? TextSizes[1];
        set { if (value is not null && value.Id != _session.Document.Settings.SidebarTextSize) _session.UpdateSettings(s => s.SidebarTextSize = value.Id); }
    }

    public bool FolderHoverPreview { get => _session.Document.Settings.FolderHoverPreview; set { if (value != FolderHoverPreview) _session.UpdateSettings(s => s.FolderHoverPreview = value); } }
    public bool SpaceWrapAround { get => _session.Document.Settings.SpaceWrapAround; set { if (value != SpaceWrapAround) _session.UpdateSettings(s => s.SpaceWrapAround = value); } }
    public bool SidebarEdgeReveal { get => _session.Document.Settings.SidebarEdgeReveal; set { if (value != SidebarEdgeReveal) _session.UpdateSettings(s => s.SidebarEdgeReveal = value); } }
    /// <summary>False in a build that cannot ask Windows where the pointer is. The option is then greyed out and says so.</summary>
    public bool CanRevealAtEdge => _services.CanRevealAtEdge;
    public string EdgeRevealNote => CanRevealAtEdge
        ? "Rest the pointer on the left edge of the screen (the right edge when the sidebar is docked right) and the sidebar appears. Windows needs no permission for this."
        : "This build cannot ask Windows where the pointer is, so the sidebar cannot be shown at the screen edge.";
    public bool CommandBarTypos { get => _session.Document.Settings.CommandBarTypos; set { if (value != CommandBarTypos) _session.UpdateSettings(s => s.CommandBarTypos = value); } }
    public bool BookmarksInCommandBar { get => _session.Document.Settings.BookmarksInCommandBar; set { if (value != BookmarksInCommandBar) _session.UpdateSettings(s => s.BookmarksInCommandBar = value); } }
    public bool HistoryInCommandBar { get => _session.Document.Settings.HistoryInCommandBar; set { if (value != HistoryInCommandBar) _session.UpdateSettings(s => s.HistoryInCommandBar = value); } }
    public string BrowserSourcesNote =>
        "Off until you turn them on. They are asked of each browser whose Lifeboat extension is paired, at the moment you type; the extension asks the browser for the access when you turn the same option on there. Nothing is copied into Lifeboat.";

    public bool CloseHandoffTabs { get => _session.Document.Settings.CloseHandoffTabs; set { if (value != CloseHandoffTabs) _session.UpdateSettings(s => s.CloseHandoffTabs = value); } }
    public string HandoffNote =>
        $"A tab that only exists to launch another app is archived and closed {(int)LifeboatSession.HandoffDelay.TotalSeconds} seconds after it opens. Built in: {string.Join(", ", Handoff.BuiltIn.Select(b => $"{b.Name} ({b.Shown})"))}. Pinned tabs and the only tab of a window are left alone. Part of auto-archive.";
    public System.Collections.ObjectModel.ObservableCollection<string> HandoffPatterns { get; } = [];
    public bool HasHandoffPatterns => HandoffPatterns.Count > 0;
    public string NewHandoffPattern { get => _newHandoffPattern; set { if (Set(ref _newHandoffPattern, value ?? "")) HandoffPatternError = null; } }
    public string? HandoffPatternError { get => _handoffPatternError; private set { if (Set(ref _handoffPatternError, value)) Raise(nameof(HasHandoffPatternError)); } }
    public bool HasHandoffPatternError => _handoffPatternError is not null;
    private string _newHandoffPattern = "";
    private string? _handoffPatternError;

    /// <summary>Add the typed pattern, saved the way it is compared: no scheme, no "www.", the host in lowercase.</summary>
    public void AddHandoffPattern()
    {
        if (Handoff.Clean(NewHandoffPattern) is not { } clean)
        {
            HandoffPatternError = "Type a site and, if you like, a path: teams.microsoft.com/dl/launcher/*. A bare word or a lone * would close ordinary tabs and is not accepted.";
            return;
        }
        var patterns = _session.Document.Settings.HandoffPatterns.ToList();
        if (patterns.Count >= Handoff.MaxPatterns)
        {
            HandoffPatternError = $"{Handoff.MaxPatterns} patterns at most.";
            return;
        }
        if (!patterns.Contains(clean)) _session.UpdateSettings(s => s.HandoffPatterns = [.. patterns, clean]);
        NewHandoffPattern = "";
    }

    public void RemoveHandoffPattern(string pattern)
    {
        var patterns = _session.Document.Settings.HandoffPatterns.Where(p => p != pattern).ToList();
        _session.UpdateSettings(s => s.HandoffPatterns = patterns);
    }

    public bool IsGuideDismissed => _session.FirstRunGuide.IsDismissed;
    public string GuideNote => _session.FirstRunGuide is var guide && guide.IsDismissed
        ? $"The getting-started guide is hidden ({guide.Summary})."
        : $"The getting-started guide is in the sidebar ({_session.FirstRunGuide.Summary}).";
    public string DiagnosticsNote =>
        "The diagnostics log records what Lifeboat did and what failed, with times. It never holds an address or a title, it stays on this PC, and it is never sent anywhere. Old entries are dropped as it grows.";

    /// <summary>The Windows counterpart of hiding the Dock icon (F1 requirement 4): the tray icon is always there.</summary>
    public bool ShowInTaskbar { get => _services.Preferences.ShowInTaskbar; set { _services.Preferences.ShowInTaskbar = value; Raise(); } }

    public bool StartAtLogin
    {
        get => _services.StartAtLogin.IsEnabled;
        set
        {
            try
            {
                _services.StartAtLogin.SetEnabled(value);
            }
            catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
            {
                _services.Notices.Show($"Windows would not let Lifeboat change its start-up entry. {e.Message}");
            }
            _session.MarkStartAtLoginOffered();
            Raise();
        }
    }

    /// <summary>F7 requirement 2. Off by default; the keyboard hook exists only while this is on.</summary>
    public bool ReplaceNewTab
    {
        get => _session.Document.Settings.CommandBarReplacesNewTab;
        set { if (value != ReplaceNewTab) _session.UpdateSettings(s => s.CommandBarReplacesNewTab = value); }
    }

    public string ReplaceNewTabNote =>
        "While this is on, Lifeboat watches key presses system-wide so that it can catch Ctrl+T when a connected browser is in front. " +
        "It acts on that one key only; nothing else is read or kept. Turn it off and the watch is removed.";

    public string SearchEngine
    {
        get => _session.Document.Settings.SearchEngine;
        set
        {
            var text = (value ?? "").Trim();
            if (text == SearchEngine) return;
            if (text.Length > 0 && (!text.Contains("%s", StringComparison.Ordinal) || !Address.IsWeb(text)))
            {
                SearchEngineError = "A search address starts with https:// and has %s where the search words go.";
                return;
            }
            SearchEngineError = null;
            _session.UpdateSettings(s =>
            {
                if (text.Length == 0) s.Reset("searchEngine");
                else s.SearchEngine = text;
            });
        }
    }

    private string? _searchEngineError;
    public string? SearchEngineError { get => _searchEngineError; private set { if (Set(ref _searchEngineError, value)) Raise(nameof(HasSearchEngineError)); } }
    public bool HasSearchEngineError => _searchEngineError is not null;

    public IReadOnlyList<Choice> RetentionChoices { get; } =
    [
        new("30", "For 30 days"), new("90", "For 90 days"), new("365", "For a year"), new("", "Forever"),
    ];

    /// <summary>How long archive entries are kept (F8 requirement 7).</summary>
    public Choice Retention
    {
        get
        {
            var days = _session.Document.Settings.ArchiveRetentionDays;
            var id = days?.ToString(System.Globalization.CultureInfo.InvariantCulture) ?? "";
            return RetentionChoices.FirstOrDefault(c => c.Id == id) ?? new Choice(id, $"For {days:0.#} days");
        }
        set
        {
            if (value is null) return;
            double? days = value.Id.Length == 0 ? null : double.Parse(value.Id, System.Globalization.CultureInfo.InvariantCulture);
            if (days != _session.Document.Settings.ArchiveRetentionDays) _session.UpdateSettings(s => s.ArchiveRetentionDays = days);
        }
    }

    // ---- Browsers, features, shortcuts ----

    public ObservableCollection<BrowserRowViewModel> Browsers { get; } = [];
    public ObservableCollection<ModuleToggleViewModel> Features { get; } = [];
    public ObservableCollection<ShortcutRowViewModel> Shortcuts { get; } = [];
    public bool IsRecordingShortcut => _recording is not null;
    public string ShortcutsNote =>
        "Shortcuts work in every app. Lifeboat's defaults use Ctrl+Alt; on keyboards where AltGr types characters, choose other combinations for the keys you need.";

    public string AboutText =>
        $"Lifeboat {AppInfo.CurrentVersion} for Windows. Lifeboat is not a browser: every page you see is a window or tab of a browser you already use. " +
        "Your data stays on this PC. There is no account and no telemetry, and this build never contacts the network by itself.";
    public string DataFolder => _session.Store.Directory;

    public AsyncCommand ConnectCommand { get; }
    public AsyncCommand DisconnectCommand { get; }
    public AsyncCommand RunFixCommand { get; }
    public RelayCommand RecordShortcutCommand { get; }
    public RelayCommand ResetShortcutCommand { get; }
    public RelayCommand ClearShortcutCommand { get; }
    public AsyncCommand ExportCommand { get; }
    public AsyncCommand ImportCommand { get; }
    public AsyncCommand ArcImportCommand { get; }
    public RelayCommand OpenDataFolderCommand { get; }
    public AsyncCommand RevealLogCommand { get; }
    public AsyncCommand ShowGuideCommand { get; }
    public AsyncCommand ImportBookmarksCommand { get; }
    public RelayCommand AddHandoffPatternCommand { get; }
    public RelayCommand RemoveHandoffPatternCommand { get; }
    public RelayCommand CloseCommand { get; }

    /// <summary>Read what needs a browser to answer: connections, profiles, the mini window's browser.</summary>
    public async Task LoadAsync()
    {
        await _session.RefreshConnectionsAsync().ConfigureAwait(true);
        await Routing.LoadAsync().ConfigureAwait(true);
        await MiniWindows.LoadAsync().ConfigureAwait(true);
        Routing.Refresh();
        Pairing.Refresh();
        Refresh();
    }

    public void Refresh()
    {
        Browsers.Clear();
        foreach (var connection in _session.Connections) Browsers.Add(new BrowserRowViewModel(connection, LimitsOf(connection.Descriptor)));

        foreach (var feature in Features) feature.Refresh();

        var patterns = _session.Document.Settings.HandoffPatterns;
        if (!HandoffPatterns.SequenceEqual(patterns))
        {
            HandoffPatterns.Clear();
            foreach (var pattern in patterns) HandoffPatterns.Add(pattern);
        }
        foreach (var name in (string[])
                 [
                     nameof(SidebarTextSize), nameof(FolderHoverPreview), nameof(SpaceWrapAround), nameof(SidebarEdgeReveal), nameof(CommandBarTypos),
                     nameof(BookmarksInCommandBar), nameof(HistoryInCommandBar), nameof(CloseHandoffTabs), nameof(HasHandoffPatterns), nameof(IsGuideDismissed),
                     nameof(GuideNote),
                 ])
            Raise(name);

        var table = _services.Commands.Shortcuts;
        var failures = _services.Hotkeys?.Failures ?? [];
        var recording = _recording?.CommandId;
        var message = _recording?.Message;
        Shortcuts.Clear();
        _recording = null;
        foreach (var binding in table.Bindings)
        {
            string? conflict = null;
            if (binding.Shortcut is { } shortcut && table.Conflicts.FirstOrDefault(c => c.Shortcut == shortcut.ForWindows()) is { } clash)
            {
                var others = clash.CommandIds.Where(id => id != binding.Command.Id).Select(id => CommandRegistry.Find(id)?.Title ?? id).ToList();
                var winner = CommandRegistry.Find(table.CommandFor(shortcut) ?? "")?.Title;
                conflict = table.CommandFor(shortcut) == binding.Command.Id
                    ? $"Also set for: {string.Join(", ", others)}. The key works for this command."
                    : $"Also set for: {string.Join(", ", others)}. The key works for “{winner}” until one of them is changed.";
            }
            else if (binding.IsUnreadable) conflict = "The stored shortcut cannot be read. Choose a new one.";
            var failure = failures.FirstOrDefault(f => f.CommandId == binding.Command.Id)?.Message;
            var row = new ShortcutRowViewModel(binding, conflict, failure);
            if (binding.Command.Id == recording)
            {
                row.IsRecording = true;
                row.Message = message;
                _recording = row;
            }
            Shortcuts.Add(row);
        }
        RaiseAll();
    }

    private IReadOnlyList<string> LimitsOf(BrowserDescriptor browser)
    {
        var limits = new List<string> { "Its tabs are visible to Lifeboat only while the Lifeboat extension is paired in it." };
        if (!browser.Capabilities.Profiles) limits.Add("Its profiles cannot be targeted: a link opens in the profile used last.");
        if (!browser.Capabilities.ChromelessMiniWindow) limits.Add("Its mini window is a small standard window that keeps its toolbar.");
        if (_services.NativeHost?.Status().FirstOrDefault(s => s.Browser == browser.Id) is { CanPair: false })
            limits.Add("It cannot pair with the extension, so Lifeboat never sees its tabs: no open-tab list, no auto-archive and no quick keys for it.");
        return limits;
    }

    private async Task ConnectAsync(BrowserRowViewModel row, bool connect)
    {
        // Connecting or disconnecting never loses data (F1 requirement 8).
        if (connect)
        {
            await _session.ConnectAsync(row.Id).ConfigureAwait(true);
            _services.NativeHost?.EnsureInstalled();
        }
        else await _session.DisconnectAsync(row.Id).ConfigureAwait(true);
        await _session.RefreshConnectionsAsync().ConfigureAwait(true);
        Refresh();
    }

    // ---- Rebinding ----

    private void BeginRecording(ShortcutRowViewModel row)
    {
        // Pressing Change on the row that is already waiting stops it waiting.
        var stop = ReferenceEquals(_recording, row);
        if (_recording is not null) _recording.IsRecording = false;
        _recording = stop ? null : row;
        if (_recording is not null)
        {
            row.Message = null;
            row.IsRecording = true;
            // Lifeboat's own hotkeys would swallow the very key press being recorded.
            _services.Hotkeys?.Pause();
        }
        else
        {
            _services.Hotkeys?.Resume();
        }
        Raise(nameof(IsRecordingShortcut));
    }

    /// <summary>Stop waiting for a key press, changing nothing (Escape).</summary>
    public void CancelRecording()
    {
        if (_recording is null) return;
        _recording.IsRecording = false;
        _recording = null;
        _services.Hotkeys?.Resume();
        Raise(nameof(IsRecordingShortcut));
    }

    /// <summary>
    /// The key press made while a row is recording. Returns true when it was taken as the new
    /// shortcut. A combination Windows keeps for itself, or one without Ctrl or Alt, is refused with
    /// the reason; a combination another command has is taken and the conflict shown.
    /// </summary>
    public bool OfferKey(KeyChord chord)
    {
        if (_recording is not { } row) return false;
        if (VirtualKeys.ToShortcut(chord) is not { } shortcut) return false; // A modifier on its own: keep waiting.
        if (shortcut.IsReservedByWindows)
        {
            row.Message = $"Windows keeps {shortcut.DisplayText} for itself. Choose another.";
            return false;
        }
        if (!shortcut.IsUsableGlobally)
        {
            row.Message = $"{shortcut.DisplayText} cannot be a system-wide shortcut: it would take a key you type with. Add Ctrl or Alt.";
            return false;
        }
        SetShortcut(row, shortcut, unbind: false);
        return true;
    }

    private void SetShortcut(ShortcutRowViewModel row, Shortcut? shortcut, bool unbind)
    {
        _recording = null;
        _services.Commands.SetShortcut(row.CommandId, shortcut, unbind);
        _services.Hotkeys?.Resume();
        _services.Hotkeys?.Apply();
        Refresh();
    }

    public override void OnClosed() => CancelRecording();

    public void Dispose()
    {
        _session.Changed -= _gate.Request;
        if (_services.Hotkeys is { } hotkeys) hotkeys.FailuresChanged -= _gate.Request;
    }
}
