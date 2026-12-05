using Lifeboat.App.Platform;
using Lifeboat.App.ViewModels;
using Lifeboat.Core.Archive;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Diagnostics;
using Lifeboat.Core.Links;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Core.Store;
using Lifeboat.Drivers;
using Lifeboat.Launch;
using Lifeboat.Pairing;

namespace Lifeboat.App;

/// <summary>Windows itself, as the app sees it. Lifeboat.App fills this with Win32; tests fill it with the fakes.</summary>
public sealed class AppPlatform
{
    public required IUiDispatcher Ui { get; init; }
    public required IClipboard Clipboard { get; init; }
    public required IShellOpener Opener { get; init; }
    public required IFileDialogs Dialogs { get; init; }
    public required IWindowManager Windows { get; init; }
    public required ISystemAppearance Appearance { get; init; }
    public required IHotkeyRegistrar Hotkeys { get; init; }
    public required IKeyboardHook KeyboardHook { get; init; }
    public required INativeWindows NativeWindows { get; init; }
    public required IWindowEvents WindowEvents { get; init; }
    public required IForegroundProbe Foreground { get; init; }
    public required IRegistry Registry { get; init; }
    public required IFileSystem Files { get; init; }
    /// <summary>Where the pointer is. Null when the platform cannot say: the sidebar is then never shown at the screen edge.</summary>
    public IPointerProbe? Pointer { get; init; }
    /// <summary>The full path of Lifeboat.exe: what the registry entries point at.</summary>
    public required string ExecutablePath { get; init; }
    public TimeProvider Clock { get; init; } = TimeProvider.System;
}

/// <summary>What composition made for the controller to run: the session and the pieces around it.</summary>
public sealed class AppParts
{
    public required LifeboatSession Session { get; init; }
    public required ShellPreferences Preferences { get; init; }
    public required ExtensionIds ExtensionIds { get; init; }
    /// <summary>The full path of a browser's executable, where it is installed.</summary>
    public Func<BrowserId, string?> ExecutablePathOf { get; init; } = _ => null;
    public NativeMiniWindows? MiniWindows { get; init; }
    public NativeHostSetup? NativeHost { get; init; }
    public IPairingTokenStore? Tokens { get; init; }
    /// <summary>Makes the pairing server once the controller can ask the pairing question. Null means no pairing.</summary>
    public Func<IPairingConfirmation, PairingServer?>? CreatePairing { get; init; }
    /// <summary>Says whether Arc is running. Null asks the system.</summary>
    public Func<bool>? IsArcRunning { get; init; }
    /// <summary>Finds Arc's sidebar files. Null looks on this PC.</summary>
    public Func<IReadOnlyList<Lifeboat.Core.ArcImport.ArcSidebarLocator.Found>>? FindArcSidebars { get; init; }
}

/// <summary>Builds the app as it runs on a PC: the stores, one driver per browser in the catalogue, and pairing.</summary>
public static class AppComposition
{
    /// <param name="dataDirectory">Where lifeboat.json lives. Null means %LOCALAPPDATA%\Lifeboat.</param>
    /// <param name="miniWindows">The mini-window tracker. Null means one over the platform's windows.</param>
    /// <param name="listener">Where the pairing host connects. Null means the named pipe of the pairing protocol.</param>
    public static AppParts Create(
        AppPlatform platform, IEnvironment environment, IProcessRunner processes, string? dataDirectory = null, NativeMiniWindows? miniWindows = null,
        Func<IPairingListener>? listener = null)
    {
        var store = new DocumentStore(dataDirectory, platform.Clock);
        var archive = new ArchiveStore(Path.Combine(store.Directory, ArchiveStore.FileName));
        var preferences = ShellPreferences.In(store.Directory);
        var ids = ExtensionIds.Load(preferences.ExtensionIds, environment.GetVariable(ExtensionIds.EnvironmentVariable));

        var locator = new BrowserLocator(platform.Registry, platform.Files, environment);
        var launchers = WindowsBrowsers.CreateLaunchers(platform.Registry, platform.Files, environment, processes);
        var paths = launchers.ToDictionary(l => l.Descriptor.Id);
        string? PathOf(BrowserId browser) => paths.GetValueOrDefault(browser)?.ExecutablePath;

        var minis = miniWindows ?? new NativeMiniWindows(platform.NativeWindows, platform.Clock);
        var pairable = launchers.Select(l => new ExtensionBrowserDriver(l)).ToList();
        BrowserResolver? resolver = null;
        var drivers = pairable
            .Select(d => (IBrowserDriver)new MiniWindowAwareDriver(d, minis, window => resolver!.IsWindowOf(window, d.Descriptor.Id)))
            .ToList();
        var session = new LifeboatSession(store, archive, drivers, platform.Clock, new WindowsConnectionGuide(ids.Listing));
        resolver = new BrowserResolver(session, PathOf);

        // Beside the app's own executable. Cut by hand so that a Windows path means the same on every system the code is built and tested on.
        var slash = platform.ExecutablePath.LastIndexOfAny(['\\', '/']);
        var hostPath = (slash < 0 ? "" : platform.ExecutablePath[..(slash + 1)]) + NativeHostInstaller.HostExecutableName;
        var host = new NativeHostSetup(platform.Registry, platform.Files, locator, ids, hostPath);
        var tokens = FilePairingTokenStore.In(store.Directory);
        return new AppParts
        {
            Session = session, Preferences = preferences, ExtensionIds = ids, ExecutablePathOf = PathOf, MiniWindows = minis, NativeHost = host, Tokens = tokens,
            CreatePairing = confirmation => new PairingServer(session, listener?.Invoke() ?? new NamedPipePairingListener(), confirmation, tokens, pairable,
                new PairingOptions { AllowedOrigins = host.AllowedOrigins }),
        };
    }
}

/// <summary>
/// The app without its windows: it owns the session, answers the commands' requests to show
/// something (<see cref="ILifeboatShell"/>), takes the links other apps hand over, and keeps the
/// hotkeys, the keyboard hook, the docked sidebar and the timers in step with the settings.
/// </summary>
public sealed class AppController : ILifeboatShell, IAsyncDisposable
{
    public static readonly TimeSpan MaintenanceInterval = TimeSpan.FromMinutes(1);
    private static readonly TimeSpan FirstMaintenance = TimeSpan.FromSeconds(5);

    private readonly AppPlatform _platform;
    private readonly AppParts _parts;
    private readonly LifeboatSession _session;
    private readonly IUiDispatcher _ui;
    private readonly RefreshGate _settingsGate;
    private readonly ShortcutDispatcher _dispatcher;
    private readonly PairingConfirmer _confirmer;
    private ITimer? _maintenanceTimer;
    private ITimer? _undoTimer;
    private ITimer? _edgeTimer;
    private ITimer? _handoffTimer;
    private DateTimeOffset? _handoffAt;
    private FileImportViewModel? _fileImport;
    private SettingsViewModel? _settings;
    private ArchiveViewModel? _archive;
    private SetupViewModel? _setup;
    private ArcImportViewModel? _arcImport;
    private BackupViewModel? _backup;
    private int _maintaining;
    private bool _started;
    private bool _disposed;

    public AppController(AppPlatform platform, AppParts parts)
    {
        _platform = platform;
        _parts = parts;
        _session = parts.Session;
        _ui = platform.Ui;

        Commands = new CommandRegistry(_session, this);
        Diagnostics = new DiagnosticsLog(_session.Store.Directory, platform.Clock, CommandRegistry.Catalog.Select(c => c.Id))
        {
            IsEnabled = _session.IsModuleEnabled(Modules.Diagnostics),
        };
        Commands.Ran += (id, ok) => Diagnostics.Write(DiagnosticEvent.CommandRan, new DiagnosticFacts(Command: id, Ok: ok));
        _dispatcher = new ShortcutDispatcher(_session, Commands);
        Hotkeys = new HotkeyManager(platform.Hotkeys, Commands, _dispatcher, e => _ui.Post(() => Notices!.Report(e)));
        Notices = new NoticeCenter(_session, _ui) { FixRequested = RunFixAsync };
        Resolver = new BrowserResolver(_session, parts.ExecutablePathOf);
        Services = new AppServices
        {
            Session = _session, Commands = Commands, CommandBar = new CommandBarEngine(_session, Commands), Ui = _ui, Notices = Notices,
            Clipboard = platform.Clipboard, Opener = platform.Opener, Dialogs = platform.Dialogs, Windows = platform.Windows,
            Appearance = platform.Appearance, Preferences = parts.Preferences,
            DefaultBrowser = new DefaultBrowserRegistration(platform.Registry, platform.ExecutablePath),
            StartAtLogin = new StartAtLogin(platform.Registry, platform.ExecutablePath),
            ExtensionIds = parts.ExtensionIds, NativeHost = parts.NativeHost, Hotkeys = Hotkeys, MiniWindows = parts.MiniWindows,
            CanRevealAtEdge = platform.Pointer is not null, Diagnostics = Diagnostics,
            IsArcRunning = parts.IsArcRunning ?? (() => Lifeboat.Core.ArcImport.ArcRunningCheck.IsArcRunning()),
            FindArcSidebars = parts.FindArcSidebars ?? (() => new Lifeboat.Core.ArcImport.ArcSidebarLocator().Find()),
        };
        RecentTabs = new RecentTabSwitcher(Services, platform.KeyboardHook, platform.Clock);
        RecentTabs.Shown += count => Diagnostics.Write(DiagnosticEvent.RecentTabsShown, new DiagnosticFacts(Count: count));
        Edge = new EdgeReveal(platform.Pointer, platform.NativeWindows, platform.Clock, () => _session.Document.Settings.SidebarMode, () =>
        {
            if (_session.IsSetupCompleted && !Sidebar!.IsVisible) Sidebar.IsVisible = true;
        });
        _confirmer = new PairingConfirmer(_ui, platform.Windows);
        Sidebar = new SidebarViewModel(Services);
        CommandBar = new CommandBarViewModel(Services);
        Foreground = new ForegroundTracker(_session, platform.WindowEvents, platform.Foreground, Resolver);
        Takeover = new NewTabTakeover(_dispatcher, platform.KeyboardHook, () => Foreground.ForegroundExecutable);
        Dock = new DockFollower(_session, platform.NativeWindows, platform.WindowEvents, Resolver, () => SidebarWidth,
            handle => IsOwnWindow?.Invoke(handle) == true || (parts.MiniWindows?.IsMiniWindow(handle) ?? false));

        _settingsGate = new RefreshGate(_ui, SyncWithSettings);
        _session.Changed += _settingsGate.Request;
        _session.BackgroundError += OnBackgroundError;
        _session.Undo.Changed += ScheduleUndoRefresh;
        platform.WindowEvents.Changed += OnWindowChanged;
        parts.Preferences.Changed += OnPreferencesChanged;
        Sidebar.PropertyChanged += OnSidebarChanged;
    }

    /// <summary>What is said when the sidebar is asked for while it is docked and there is no browser window to dock to.</summary>
    public const string DockedWithNoBrowserWindow =
        "The sidebar is docked to the browser window, and no window of a connected browser is open. It appears as soon as one is. To see it now, run “Float the sidebar” from the command bar.";

    private void OnSidebarChanged(object? sender, System.ComponentModel.PropertyChangedEventArgs e)
    {
        // Asked for, and nothing to show it against: say so, instead of a key that seems to do nothing (constitution: degrade in plain sight).
        if (e.PropertyName != nameof(SidebarViewModel.IsVisible) || !Sidebar.IsVisible || _disposed || !_session.IsSetupCompleted) return;
        Dock.Recompute();
        if (Dock.Side is not null && Dock.Frame is null) Notices.Show(DockedWithNoBrowserWindow);
    }

    public AppServices Services { get; }
    public CommandRegistry Commands { get; }
    public NoticeCenter Notices { get; }
    public SidebarViewModel Sidebar { get; }
    public CommandBarViewModel CommandBar { get; }
    public HotkeyManager Hotkeys { get; }
    public NewTabTakeover Takeover { get; }
    public DockFollower Dock { get; }
    public ForegroundTracker Foreground { get; }
    public BrowserResolver Resolver { get; }
    /// <summary>The local diagnostics log (X9 item 8): no address and no title ever goes into it.</summary>
    public DiagnosticsLog Diagnostics { get; }
    /// <summary>The recent-tab picker's keyboard handling (X9 item 1).</summary>
    public RecentTabSwitcher RecentTabs { get; }
    /// <summary>Showing the sidebar at the screen edge (X5 item 8).</summary>
    public EdgeReveal Edge { get; }
    public PairingServer? Pairing => Services.Pairing;
    public LifeboatSession Session => _session;
    /// <summary>The sidebar's width in device-independent pixels: the user's own, or the fixed narrow one while it shows icons only (X5 item 1).</summary>
    public double SidebarWidth => _session.Document.Settings.CompactSidebar ? SidebarViewModel.CompactWidth : _parts.Preferences.SidebarWidth;
    public ShellPreferences Preferences => _parts.Preferences;

    /// <summary>Set by the shell: true for a window that is Lifeboat's own, which the docked sidebar never attaches to.</summary>
    public Func<nint, bool>? IsOwnWindow { get; set; }

    /// <summary>Raised when the user chose Quit.</summary>
    public event Action? QuitRequested;

    /// <summary>Raised on the UI thread when taskbar presence or the floating sidebar's "stay on top" changed.</summary>
    public event Action? ShellPreferencesChanged;

    // ---- Starting and stopping ----

    /// <summary>
    /// Start everything. Called once, by the instance that stays running, with what it was launched
    /// with: links to open, or <c>--background</c> at sign-in.
    /// </summary>
    public async Task StartAsync(LaunchRequest request, SourceApp? source = null)
    {
        if (_started) return;
        _started = true;
        await _session.StartAsync().ConfigureAwait(true);

        // Entries written earlier point at the app's path as it was then. Follow a move or an update; write nothing new.
        Guarded(() =>
        {
            Services.DefaultBrowser.Repair();
            Services.StartAtLogin.Repair();
        });
        Diagnostics.Write(DiagnosticEvent.AppStarted, new DiagnosticFacts(Count: _session.ConnectedBrowsers.Count));
        if (_session.Store.LoadResult.SetAsidePaths.Count > 0)
            Diagnostics.Write(DiagnosticEvent.DataFileRecovered, new DiagnosticFacts(Code: _session.Store.LoadResult.Outcome));
        if (_session.IsSetupCompleted) RegisterAfterSetup();

        Hotkeys.Apply();
        Takeover.Sync();
        Dock.Recompute();

        if (_parts.CreatePairing is { } create && create(_confirmer) is { } pairing)
        {
            Services.Pairing = pairing;
            pairing.Error += OnBackgroundError;
            pairing.Start();
        }

        _maintenanceTimer = _platform.Clock.CreateTimer(_ => RunMaintenance(), null, FirstMaintenance, MaintenanceInterval);
        SyncTimers();

        if (_session.Store.LoadResult.SetAsidePaths.Count > 0)
            Notices.Show(_session.Store.LoadResult.Outcome == StoreLoadOutcome.RecoveredFromLastGoodCopy
                ? "Lifeboat's data file was damaged. The last good copy was loaded and the damaged file was kept beside it."
                : "Lifeboat's data file was damaged and there was no good copy, so Lifeboat started empty. The damaged file was kept beside it; a daily backup can be imported from settings.");
        if (!_session.IsSetupCompleted) ShowSetup();
        // Started by hand: come forward. Started at sign-in or for a clicked link: the sidebar stays as it was left.
        else if (!request.Background && request.Links.Count == 0) Sidebar.IsVisible = true;
        await OpenLinksAsync(request.Links, source).ConfigureAwait(true);
    }

    /// <summary>What a second launch handed over: links to route, or simply "come forward".</summary>
    public void Receive(HandoffMessage message) => _ui.Post(() =>
    {
        if (message.Quit)
        {
            // The installer is about to replace or remove the app. Everything is already on disk.
            Quit();
            return;
        }
        if (message.Links.Count > 0) _ = OpenLinksAsync(message.Links, message.Source);
        else if (!message.Background)
        {
            if (!_session.IsSetupCompleted) ShowSetup();
            else Sidebar.IsVisible = true;
        }
    });

    /// <summary>
    /// Send links through the router (F5, F6). Only absolute http and https addresses are taken; a
    /// link that cannot be opened is reported with what would fix it, never dropped in silence.
    /// </summary>
    public async Task OpenLinksAsync(IReadOnlyList<string> links, SourceApp? source)
    {
        foreach (var link in links)
        {
            if (LifeboatLinks.IsLifeboatLink(link))
            {
                await OpenLifeboatLinkAsync(link).ConfigureAwait(true);
                continue;
            }
            if (!LaunchRequest.IsLink(link))
            {
                Notices.Show("Lifeboat was handed something that is not a web address and did not open it.");
                continue;
            }
            try
            {
                var outcome = await _session.OpenLinkAsync(link, source).ConfigureAwait(true);
                Diagnostics.Write(DiagnosticEvent.LinkOpened, new DiagnosticFacts(Browser: outcome.Browser, Code: outcome.Place));
                if (outcome.Note is { } note) _ui.Post(() => Notices.Show(note));
            }
            catch (Exception e) when (e is LifeboatException or DriverException or EditException or IOException or InvalidOperationException)
            {
                Diagnostics.WriteFailure(e);
                var (message, fix) = Errors.Describe(e);
                _ui.Post(() => Notices.Show($"{link} could not be opened. {message}", fix));
            }
        }
    }

    /// <summary>
    /// A <c>lifeboat://</c> link (X4). It is checked against the allow-list of shared/schema/README.md
    /// first: one that is not on it, names an address that is not http or https, or names a Space that
    /// does not exist is refused with one sentence and nothing else happens. An allowed link goes
    /// straight to where it says; routing rules are not asked.
    /// </summary>
    /// <returns>True when the link was allowed and carried out.</returns>
    public async Task<bool> OpenLifeboatLinkAsync(string link)
    {
        if (!_session.IsSetupCompleted)
        {
            Diagnostics.Write(DiagnosticEvent.LinkRefused, new DiagnosticFacts(Code: LinkRefusal.NotALifeboatLink));
            ShowSetup();
            return false;
        }
        var parsed = link.Length <= LaunchRequest.MaxLifeboatLinkLength
            ? await ParseLifeboatLinkAsync(link).ConfigureAwait(true)
            : new LifeboatLinkResult(null, LinkRefusal.NotALifeboatLink);
        if (parsed.Link is not { } allowed)
        {
            var refusal = parsed.Refusal ?? LinkRefusal.NotALifeboatLink;
            Diagnostics.Write(DiagnosticEvent.LinkRefused, new DiagnosticFacts(Code: refusal));
            _ui.Post(() => Notices.Show(LifeboatLinks.Describe(refusal)));
            return false;
        }
        try
        {
            var done = await LifeboatLinks.RunAsync(allowed, _session, Commands).ConfigureAwait(true);
            Diagnostics.Write(DiagnosticEvent.LinkOpened, new DiagnosticFacts(Code: allowed.Kind, Ok: done));
            return done;
        }
        catch (Exception e) when (e is LifeboatException or DriverException or EditException or IOException or InvalidOperationException)
        {
            Diagnostics.WriteFailure(e);
            var (message, fix) = Errors.Describe(e);
            _ui.Post(() => Notices.Show($"The Lifeboat link could not be carried out. {message}", fix));
            return false;
        }
    }

    /// <summary>
    /// Check a lifeboat:// link against the allow-list, the browsers Lifeboat knows and, when the link
    /// names a profile, the profiles that browser lists: a Chromium browser handed a profile directory
    /// it does not have creates one. A profile list that cannot be read counts as not listing it.
    /// </summary>
    private async Task<LifeboatLinkResult> ParseLifeboatLinkAsync(string link)
    {
        bool KnownBrowser(string browser) => _session.Driver(new BrowserId(browser)) is not null;
        var first = LifeboatLinks.Parse(link, _session.Document, KnownBrowser);
        if (first.Link is not { Browser: { } browser, Profile: not null }) return first;
        IReadOnlyList<BrowserProfile> profiles = [];
        try
        {
            if (_session.Driver(new BrowserId(browser)) is { } driver) profiles = await driver.GetProfilesAsync().ConfigureAwait(true);
        }
        catch (Exception e) when (e is DriverException or IOException or InvalidOperationException or UnauthorizedAccessException)
        {
            Diagnostics.WriteFailure(e);
        }
        return LifeboatLinks.Parse(link, _session.Document, KnownBrowser,
            (named, profile) => named == browser && LifeboatLinks.IsListedProfile(profiles, profile));
    }

    /// <summary>
    /// What Lifeboat writes into Windows once setup is finished (before it, nothing): the pairing host,
    /// and Lifeboat's own lifeboat:// scheme (X4), so that such links work whether or not Lifeboat is
    /// the default browser. Being the default browser stays the user's choice.
    /// </summary>
    private void RegisterAfterSetup()
    {
        Guarded(() => Services.DefaultBrowser.EnsureScheme());
        InstallNativeHost();
    }

    private void InstallNativeHost()
    {
        if (_parts.NativeHost is not { } host || !_session.IsModuleEnabled(Modules.Pairing)) return;
        Guarded(() => host.EnsureInstalled());
    }

    private void Guarded(Action action)
    {
        try
        {
            action();
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            Notices.Show($"Lifeboat could not write its Windows registration. {e.Message}");
        }
    }

    private void SyncWithSettings()
    {
        if (_disposed) return;
        Hotkeys.Apply();
        Takeover.Sync();
        Dock.Recompute();
        Diagnostics.IsEnabled = _session.IsModuleEnabled(Modules.Diagnostics);
        SyncTimers();
    }

    /// <summary>The timers that exist only while an option needs them: the pointer at the screen edge, and a hand-off tab's minute.</summary>
    private void SyncTimers()
    {
        if (_disposed || !_started) return;
        var settings = _session.Document.Settings;
        var edge = settings.SidebarEdgeReveal && Edge.IsAvailable && settings.IsModuleEnabled(Modules.Sidebar);
        if (edge && _edgeTimer is null)
            _edgeTimer = _platform.Clock.CreateTimer(_ => _ui.Post(() => { if (!_disposed) Edge.Check(); }), null, EdgeReveal.PollInterval, EdgeReveal.PollInterval);
        else if (!edge && _edgeTimer is not null)
        {
            _edgeTimer.Dispose();
            _edgeTimer = null;
        }

        // A hand-off tab is closed a minute after it opens, not at the next round minute of maintenance.
        var due = _session.NextHandoffDue;
        if (due == _handoffAt) return;
        _handoffAt = due;
        _handoffTimer?.Dispose();
        _handoffTimer = null;
        if (due is not { } at) return;
        var wait = at - _platform.Clock.GetUtcNow() + TimeSpan.FromMilliseconds(50);
        _handoffTimer = _platform.Clock.CreateTimer(_ => _ = RunHandoffAsync(), null, wait < TimeSpan.Zero ? TimeSpan.Zero : wait, Timeout.InfiniteTimeSpan);
    }

    private async Task RunHandoffAsync()
    {
        if (_disposed) return;
        try
        {
            await _session.RunHandoffCheckAsync().ConfigureAwait(false);
        }
        catch (Exception e) when (e is LifeboatException or DriverException or IOException or InvalidOperationException)
        {
            OnBackgroundError(e);
        }
        _ui.Post(() =>
        {
            _handoffAt = null;
            SyncTimers();
        });
    }

    private void OnBackgroundError(Exception e)
    {
        Diagnostics.WriteFailure(e);
        _ui.Post(() => Notices.Report(e));
    }

    private void OnPreferencesChanged() => _ui.Post(() =>
    {
        if (_disposed) return;
        Dock.Recompute();
        ShellPreferencesChanged?.Invoke();
    });

    private void OnWindowChanged(NativeWindowChange change, nint handle)
    {
        if (_parts.MiniWindows is not { } minis) return;
        if (change == NativeWindowChange.Foreground) minis.NoteForeground(handle);
        else if (change == NativeWindowChange.Destroyed && minis.IsMiniWindow(handle)) minis.Prune();
    }

    private void RunMaintenance()
    {
        if (_disposed || Interlocked.Exchange(ref _maintaining, 1) != 0) return;
        _ = MaintainAsync();
    }

    /// <summary>What runs about once a minute: auto-archive, idle mini windows, archive retention, the daily backup.</summary>
    public async Task MaintainAsync()
    {
        try
        {
            // Before the session's own check: that one forgets the mini windows it cannot see, and these are the ones closed here.
            if (_session.IsModuleEnabled(Modules.MiniWindow)) _parts.MiniWindows?.CloseIdle(_session);
            await _session.RunMaintenanceAsync().ConfigureAwait(false);
        }
        catch (Exception e) when (e is LifeboatException or DriverException or IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            OnBackgroundError(e);
        }
        finally
        {
            Volatile.Write(ref _maintaining, 0);
        }
    }

    /// <summary>Undo is offered for a few seconds. When the last offer runs out the strip has to notice by itself.</summary>
    private void ScheduleUndoRefresh() => _ui.Post(() =>
    {
        if (_disposed) return;
        Notices.RefreshUndo();
        _undoTimer?.Dispose();
        _undoTimer = null;
        if (Notices.NextExpiry is not { } expiry) return;
        var wait = expiry - _platform.Clock.GetUtcNow() + TimeSpan.FromMilliseconds(50);
        if (wait < TimeSpan.Zero) wait = TimeSpan.Zero;
        _undoTimer = _platform.Clock.CreateTimer(_ => ScheduleUndoRefresh(), null, wait, Timeout.InfiniteTimeSpan);
    });

    // ---- Fixes ----

    /// <summary>
    /// Carry out the one action that fixes a problem (F1 requirement 5). The session does what it
    /// can itself; what needs a window or the system is done here.
    /// </summary>
    public async Task RunFixAsync(FixAction fix)
    {
        if (await _session.RunFixAsync(fix).ConfigureAwait(true))
        {
            if (fix.Kind == FixKind.ConnectBrowser) InstallNativeHost();
            // How a browser stands may have changed without any tab changing.
            _ui.Post(Sidebar.Refresh);
            return;
        }
        switch (fix.Kind)
        {
            case FixKind.PickAnotherBrowser when fix.SpaceId is { } spaceId && _session.Document.Space(spaceId) is not null:
                await ShowSpaceEditorAsync(spaceId).ConfigureAwait(true);
                break;
            case FixKind.InstallExtension:
                Notices.Show("The Lifeboat extension's store page is not known to this build. Install the extension from where you got Lifeboat, then come back: it pairs by itself.");
                break;
            case FixKind.DownloadBrowser when fix.Url is { } url:
                if (!_platform.Opener.Open(url.ToString())) Notices.Show($"Open {url} on any device to download it.");
                break;
            case FixKind.OpenSystemSettings:
                _platform.Opener.Open(DefaultBrowserRegistration.SettingsPage);
                break;
            case FixKind.None:
                break;
            default:
                ShowSettings();
                break;
        }
    }

    // ---- What the tray icon offers ----

    public void ShowSidebar() => _ui.Post(() =>
    {
        if (!_session.IsSetupCompleted) ShowSetup();
        else Sidebar.IsVisible = true;
    });

    public void Quit() => QuitRequested?.Invoke();

    public void ShowSetup() => _ui.Post(() =>
    {
        if (_setup is null)
        {
            var setup = new SetupViewModel(Services);
            // Out of the way while setup is on screen (the floating sidebar stays above other windows, and
            // on a small screen it covered setup's Done button); it comes when setup is put away.
            Sidebar.IsVisible = false;
            setup.Completed += RegisterAfterSetup;
            setup.Closed += () =>
            {
                _setup = null;
                if (_session.IsSetupCompleted) Sidebar.IsVisible = true;
            };
            _setup = setup;
            _ = LoadAsync(setup.LoadAsync);
        }
        _platform.Windows.Show(_setup);
    });

    private async Task LoadAsync(Func<Task> load)
    {
        try
        {
            await load().ConfigureAwait(true);
        }
        catch (Exception e) when (e is LifeboatException or DriverException or IOException or UnauthorizedAccessException)
        {
            Notices.Report(e);
        }
    }

    private async Task ShowSpaceEditorAsync(string? spaceId)
    {
        var editor = new SpaceEditorViewModel(Services, spaceId);
        await LoadAsync(editor.LoadAsync).ConfigureAwait(true);
        _platform.Windows.Show(editor);
    }

    // ---- ILifeboatShell: commands ask for something to be shown ----

    public void ShowCommandBar() => _ui.Post(() =>
    {
        _session.NoteGuideStep(GuideStep.OpenCommandBar);
        CommandBar.Open(CommandBarMode.Everything);
        _platform.Windows.Show(CommandBar);
    });

    public void ShowMiniWindowSearch() => _ui.Post(() =>
    {
        CommandBar.Open(CommandBarMode.MiniWindow);
        _platform.Windows.Show(CommandBar);
    });

    public void ToggleSidebar() => _ui.Post(() =>
    {
        if (!_session.IsSetupCompleted) ShowSetup();
        else Sidebar.Toggle();
    });

    public void ShowArchive() => _ui.Post(() =>
    {
        if (_archive is null)
        {
            _archive = new ArchiveViewModel(Services);
            _archive.Closed += () => _archive = null;
        }
        _platform.Windows.Show(_archive);
    });

    public void ShowSettings() => ShowSettingsAt(null);

    public void ShowSettingsSection(SettingsSection section) => ShowSettingsAt(SettingsPages.Of(section));

    private void ShowSettingsAt(int? page) => _ui.Post(() =>
    {
        if (_settings is null)
        {
            var routing = new RoutingViewModel(Services);
            var minis = new MiniWindowsViewModel(Services);
            var pairing = new PairingViewModel(Services, _parts.Tokens);
            var settings = new SettingsViewModel(Services, routing, minis, pairing);
            settings.Closed += () =>
            {
                settings.Dispose();
                routing.Dispose();
                minis.Dispose();
                pairing.Dispose();
                _settings = null;
            };
            _settings = settings;
            _ = LoadAsync(settings.LoadAsync);
        }
        if (page is { } at) _settings.SelectedPage = at;
        _platform.Windows.Show(_settings);
    });

    public void PromptNewSpace() => _ui.Post(() => _ = ShowSpaceEditorAsync(null));

    public void PromptEditSpace(string spaceId) => _ui.Post(() =>
    {
        if (_session.Document.Space(spaceId) is not null) _ = ShowSpaceEditorAsync(spaceId);
    });

    public void PromptSpaceForTab(TabRef tab) => _ui.Post(() =>
    {
        if (_session.Tab(tab) is not { } live) return;
        _platform.Windows.Show(new SpacePickerViewModel(Services, "Move tab to Space", $"Move “{live.Title}” to:",
            spaceId => _session.MoveTabToSpaceAsync(tab, spaceId)));
    });

    /// <summary>"Split with a chosen tab" (E3): the other tabs of the same browser and Space are offered; the browser's own Split View shows the pair.</summary>
    public void PromptTabForSplit(TabRef tab) => _ui.Post(() =>
    {
        if (_session.Tab(tab) is not { } live || _session.Driver(tab.Browser) is not IExtensionFeatures { IsExtensionConnected: true } features) return;
        var others = _session.Tabs
            .Where(t => t.Ref != tab && t.Ref.Browser == tab.Browser && t.SpaceId == live.SpaceId && !t.IsMiniWindow)
            .OrderByDescending(t => t.LastViewed);
        _platform.Windows.Show(new TabPickerViewModel(Services, "Split with", $"Show beside “{live.Title}”:", others,
            other => features.CreateSplitAsync(tab, other)));
    });

    public void PromptClearArchive() => _ui.Post(() => ArchiveActions.AskToClear(Services));

    public void MakeDefaultBrowser() => _ui.Post(() => DefaultBrowserActions.MakeDefault(Services));

    public void PromptNewFolder(string spaceId) => _ui.Post(() =>
        _platform.Windows.Show(new TextPromptViewModel("New folder", "Folder name", "", "Create folder", name =>
        {
            if (string.IsNullOrWhiteSpace(name)) return "A name is needed.";
            try
            {
                _session.Edit(e => ItemEditing.CreateFolder(e, spaceId, name));
                return null;
            }
            catch (EditException e)
            {
                return Errors.Describe(e);
            }
        })));

    public void PromptSpaceForMiniWindow(string miniWindowId) => _ui.Post(() =>
        _platform.Windows.Show(new SpacePickerViewModel(Services, "Open in Space", "Open the mini window's page in:",
            spaceId => MiniWindowActions.SendToSpaceAsync(Services, miniWindowId, spaceId))));

    public void StartArcImport() => _ui.Post(() =>
    {
        if (_arcImport is null)
        {
            var import = new ArcImportViewModel(Services);
            import.Closed += () => _arcImport = null;
            _arcImport = import;
            _ = LoadAsync(import.LoadAsync);
        }
        _platform.Windows.Show(_arcImport);
    });

    public void PromptExportBackup() => ShowBackup();
    public void PromptImportBackup() => ShowBackup();

    private void ShowBackup() => _ui.Post(() =>
    {
        if (_backup is null)
        {
            _backup = new BackupViewModel(Services);
            _backup.Closed += () => _backup = null;
        }
        _platform.Windows.Show(_backup);
    });

    // ---- Section X ----

    /// <summary>"Select every open tab in the Space": the sidebar comes forward with all of them selected.</summary>
    public void SelectAllOpenTabs() => _ui.Post(() =>
    {
        Sidebar.IsVisible = true;
        Sidebar.SelectAllOpenTabs();
    });

    /// <summary>The recent-tab shortcut was pressed: open the picker, or move on in it when it is open (X9 item 1).</summary>
    public void ShowRecentTabs() => _ui.Post(RecentTabs.Trigger);

    public void PromptOpenWith(string url, string title) => _ui.Post(() => OpenWithActions.Ask(Services, url, title));

    public void StartBookmarksImport() => _ui.Post(() =>
    {
        if (_fileImport is null)
        {
            var import = new FileImportViewModel(Services);
            import.Imported += count => Diagnostics.Write(DiagnosticEvent.ImportApplied, new DiagnosticFacts(Count: count));
            import.Closed += () => _fileImport = null;
            _fileImport = import;
        }
        _platform.Windows.Show(_fileImport);
    });

    /// <summary>The guide lives in the sidebar: bring the sidebar forward with the checklist showing.</summary>
    public void ShowGuide() => _ui.Post(() =>
    {
        if (!_session.IsSetupCompleted)
        {
            ShowSetup();
            return;
        }
        Sidebar.IsVisible = true;
        Sidebar.Refresh();
    });

    /// <summary>Open the diagnostics log in whatever Windows uses for text files; failing that, the folder it is in.</summary>
    public void RevealDiagnosticsLog() => _ui.Post(() =>
    {
        if (!File.Exists(Diagnostics.Path)) Diagnostics.Write(DiagnosticEvent.CommandRan, new DiagnosticFacts(Command: CommandIds.HelpRevealLog, Ok: true));
        if (_platform.Opener.Open(Diagnostics.Path) || _platform.Opener.Open(Diagnostics.Directory)) return;
        Notices.Show($"The diagnostics log is at {Diagnostics.Path}.");
    });

    /// <summary>Clear would close more than a handful of tabs: say how many first (X9 item 4). Its Undo reopens every one of them.</summary>
    public void PromptClear(string spaceId, int count) => _ui.Post(() =>
    {
        if (_session.Document.Space(spaceId) is not { } space) return;
        _platform.Windows.Show(new ConfirmViewModel("Clear", LifeboatSession.ClearQuestion(count, space.Name), count == 1 ? "Clear 1 tab" : $"Clear {count} tabs",
            () => _ = ClearAsync(spaceId)));
    });

    private async Task ClearAsync(string spaceId)
    {
        try
        {
            await _session.ClearAsync(spaceId).ConfigureAwait(true);
        }
        catch (Exception e) when (e is LifeboatException or DriverException or IOException)
        {
            OnBackgroundError(e);
        }
    }

    public void SetClipboardText(string text) => _ui.Post(() => _platform.Clipboard.SetText(text));

    public void Notify(string message, FixAction? fix = null) => _ui.Post(() => Notices.Show(message, fix));

    // ---- Stopping ----

    /// <summary>Stop everything and write what is unsaved. The browsers and their tabs are left exactly as they are.</summary>
    public async ValueTask DisposeAsync()
    {
        if (_disposed) return;
        _disposed = true;
        _maintenanceTimer?.Dispose();
        _undoTimer?.Dispose();
        _edgeTimer?.Dispose();
        _handoffTimer?.Dispose();
        RecentTabs.Dispose();
        Diagnostics.Write(DiagnosticEvent.AppStopped);
        _session.Changed -= _settingsGate.Request;
        _session.BackgroundError -= OnBackgroundError;
        _session.Undo.Changed -= ScheduleUndoRefresh;
        _platform.WindowEvents.Changed -= OnWindowChanged;
        _parts.Preferences.Changed -= OnPreferencesChanged;
        Sidebar.PropertyChanged -= OnSidebarChanged;
        Takeover.Dispose();
        Hotkeys.Dispose();
        Dock.Dispose();
        Foreground.Dispose();
        Sidebar.Dispose();
        if (Services.Pairing is { } pairing)
        {
            pairing.Error -= OnBackgroundError;
            await pairing.DisposeAsync().ConfigureAwait(false);
        }
        _session.Flush();
        _session.Dispose();
        _session.Archive.Dispose();
    }
}
