using System.Collections.ObjectModel;
using Lifeboat.Core.ArcImport;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;

namespace Lifeboat.App.ViewModels;

/// <summary>One browser in the setup list (F1 requirement 1).</summary>
public sealed class SetupBrowserViewModel : ObservableObject
{
    private bool _isSelected;
    private string? _message;
    private FixAction? _fix;
    private ConnectionStatus? _result;

    public SetupBrowserViewModel(SetupCandidate candidate)
    {
        Id = candidate.Descriptor.Id;
        Name = candidate.Descriptor.DisplayName;
        IsInstalled = candidate.IsInstalled;
        IsRunning = candidate.IsRunning;
        AccessReason = candidate.AccessReason;
        ProfileNames = candidate.Profiles.Select(p => p.Name).ToArray();
        _message = candidate.Message;
        _fix = candidate.Fix;
        _isSelected = candidate.IsInstalled;
    }

    public BrowserId Id { get; }
    public string Name { get; }
    public bool IsInstalled { get; }
    public bool IsRunning { get; }
    /// <summary>The one sentence that says what connecting is for (F1 requirement 2).</summary>
    public string AccessReason { get; }
    /// <summary>The browser's profiles by the names it shows (F1 requirement 3).</summary>
    public IReadOnlyList<string> ProfileNames { get; }
    public bool HasProfiles => ProfileNames.Count > 0;
    public string ProfilesText => ProfileNames.Count == 0 ? "" : "Profiles: " + string.Join(", ", ProfileNames);

    public string StatusText => !IsInstalled ? "Not installed" : _result switch
    {
        ConnectionStatus.Connected => "Connected",
        ConnectionStatus.AccessNeeded => "Connected for opening links. The extension is not paired yet.",
        ConnectionStatus.AccessRefused => "Pairing was declined",
        ConnectionStatus.NotRunning => "Connected. Not running.",
        _ => IsRunning ? "Installed, running" : "Installed, not running",
    };

    /// <summary>Whether the user wants this browser connected. Always false for one that is not installed.</summary>
    public bool IsSelected
    {
        get => _isSelected;
        set
        {
            if (Set(ref _isSelected, value && IsInstalled)) Raise(nameof(AutomationName));
        }
    }

    public string? Message { get => _message; private set { if (Set(ref _message, value)) Raise(nameof(HasMessage)); } }
    public bool HasMessage => !string.IsNullOrEmpty(_message);
    public FixAction? Fix { get => _fix; private set { if (Set(ref _fix, value)) { Raise(nameof(HasFix)); Raise(nameof(FixLabel)); } } }
    public bool HasFix => _fix is not null;
    public string? FixLabel => _fix?.Label;
    public string AutomationName => $"{Name}, {StatusText}{(IsInstalled ? IsSelected ? ", will be connected" : ", will not be connected" : "")}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;

    internal void Apply(BrowserConnection connection)
    {
        _result = connection.Status;
        Message = connection.HasProblem ? connection.Message : null;
        Fix = connection.HasProblem ? connection.Fix : null;
        Raise(nameof(StatusText));
        Raise(nameof(AutomationName));
    }
}

public enum SetupStep
{
    /// <summary>The list of browsers found, with a tick for each to connect.</summary>
    Browsers,
    /// <summary>Starting at login is offered, once.</summary>
    StartAtLogin,
    Done,
}

/// <summary>
/// First launch (F1): the browsers found, which to connect, what each connection is for, the one
/// fixing action for each problem, and starting at login offered once. Setup finishes with any
/// number of browsers, including none.
/// </summary>
public sealed class SetupViewModel : ScreenViewModel
{
    private readonly AppServices _services;
    private SetupStep _step = SetupStep.Browsers;
    private bool _isBusy;
    private bool _startAtLoginChosen;

    public SetupViewModel(AppServices services)
    {
        _services = services;
        RefreshCommand = new AsyncCommand(LoadAsync, null, services.Report);
        ContinueCommand = new AsyncCommand(ConnectAsync, () => Step == SetupStep.Browsers, services.Report);
        RunFixCommand = new AsyncCommand(p => RunFixAsync(p as SetupBrowserViewModel), null, services.Report);
        StartAtLoginCommand = new RelayCommand(() => AnswerStartAtLogin(true));
        NotNowCommand = new RelayCommand(() => AnswerStartAtLogin(false));
        ImportFromArcCommand = new AsyncCommand(async () =>
        {
            Finish();
            await services.Commands.RunAsync(CommandIds.ArcImportStart).ConfigureAwait(true);
        }, null, services.Report);
        FinishCommand = new RelayCommand(Finish);
    }

    public override string Title => "Set up Lifeboat";
    public ObservableCollection<SetupBrowserViewModel> Browsers { get; } = [];
    public SetupStep Step
    {
        get => _step;
        private set
        {
            if (!Set(ref _step, value)) return;
            Raise(nameof(IsChoosingBrowsers));
            Raise(nameof(IsOfferingStartAtLogin));
            Raise(nameof(IsDone));
            Raise(nameof(Heading));
            ContinueCommand.RaiseCanExecuteChanged();
        }
    }

    public bool IsChoosingBrowsers => _step == SetupStep.Browsers;
    public bool IsOfferingStartAtLogin => _step == SetupStep.StartAtLogin;
    public bool IsDone => _step == SetupStep.Done;
    public bool IsBusy { get => _isBusy; private set => Set(ref _isBusy, value); }
    public bool StartAtLoginChosen => _startAtLoginChosen;

    public string Heading => _step switch
    {
        SetupStep.Browsers => "Which browsers should Lifeboat work with?",
        SetupStep.StartAtLogin => "Start Lifeboat when you sign in?",
        _ => "Lifeboat is ready",
    };

    public string Introduction =>
        "Lifeboat sits beside the browser you already use. It opens links in a browser by itself, and it shows a browser's tabs once the Lifeboat extension is paired there.";

    public string StartAtLoginExplanation =>
        "Lifeboat can only catch links and answer its shortcuts while it is running. You can change this later in settings.";

    public int SelectedCount => Browsers.Count(b => b.IsSelected);
    public bool NoBrowserInstalled => Browsers.Count > 0 && Browsers.All(b => !b.IsInstalled);

    public string ContinueLabel => SelectedCount switch
    {
        0 => "Continue without a browser",
        1 => $"Connect {Browsers.First(b => b.IsSelected).Name}",
        var n => $"Connect {n} browsers",
    };

    public string DoneSummary
    {
        get
        {
            var connected = _services.Session.ConnectedBrowsers.Select(b => _services.Session.Driver(b)?.Descriptor.DisplayName ?? b.Value).ToList();
            return connected.Count == 0
                ? "No browser is connected yet. You can connect one at any time in settings."
                : $"Connected: {string.Join(", ", connected)}. Open the sidebar from the tray icon or with its shortcut.";
        }
    }

    public AsyncCommand RefreshCommand { get; }
    public AsyncCommand ContinueCommand { get; }
    public AsyncCommand RunFixCommand { get; }
    public RelayCommand StartAtLoginCommand { get; }
    public RelayCommand NotNowCommand { get; }
    public AsyncCommand ImportFromArcCommand { get; }
    public RelayCommand FinishCommand { get; }

    /// <summary>Raised once, when setup has been completed.</summary>
    public event Action? Completed;

    /// <summary>Look for browsers. Ticks the user has changed are kept.</summary>
    public async Task LoadAsync()
    {
        var candidates = await _services.Session.GetSetupCandidatesAsync().ConfigureAwait(true);
        var unticked = Browsers.Where(b => b.IsInstalled && !b.IsSelected).Select(b => b.Id).ToHashSet();
        foreach (var old in Browsers) old.PropertyChanged -= OnBrowserChanged;
        Browsers.Clear();
        // Installed browsers first: they are the ones the user can do something with.
        foreach (var candidate in candidates.OrderByDescending(c => c.IsInstalled))
        {
            var row = new SetupBrowserViewModel(candidate);
            if (unticked.Contains(row.Id)) row.IsSelected = false;
            row.PropertyChanged += OnBrowserChanged;
            Browsers.Add(row);
        }
        RaiseSelection();
    }

    private void OnBrowserChanged(object? sender, System.ComponentModel.PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(SetupBrowserViewModel.IsSelected)) RaiseSelection();
    }

    private void RaiseSelection()
    {
        Raise(nameof(SelectedCount));
        Raise(nameof(ContinueLabel));
        Raise(nameof(NoBrowserInstalled));
    }

    private async Task ConnectAsync()
    {
        IsBusy = true;
        try
        {
            var chosen = Browsers.Where(b => b.IsSelected).Select(b => b.Id).ToList();
            var connections = await _services.Session.CompleteSetupAsync(chosen).ConfigureAwait(true);
            // The pairing host has to be registered before an extension can find Lifeboat.
            _services.NativeHost?.EnsureInstalled();
            foreach (var connection in connections)
                Browsers.FirstOrDefault(b => b.Id == connection.Browser)?.Apply(connection);
            Completed?.Invoke();
            Raise(nameof(DoneSummary));
            Step = _services.Session.ShouldOfferStartAtLogin ? SetupStep.StartAtLogin : SetupStep.Done;
        }
        finally
        {
            IsBusy = false;
        }
    }

    private void AnswerStartAtLogin(bool yes)
    {
        // Offered once: whatever the answer, it is not asked again (F1 requirement 4).
        _services.Session.MarkStartAtLoginOffered();
        if (yes) _services.StartAtLogin.SetEnabled(true);
        _startAtLoginChosen = yes;
        Raise(nameof(StartAtLoginChosen));
        Step = SetupStep.Done;
    }

    private async Task RunFixAsync(SetupBrowserViewModel? browser)
    {
        if (browser?.Fix is not { } fix || _services.Notices.FixRequested is not { } run) return;
        await run(fix).ConfigureAwait(true);
    }

    private void Finish() => RequestClose();
}

/// <summary>An archive period as the Space editor lists it (F8 requirement 2).</summary>
public sealed record ArchivePeriodChoice(ArchivePeriod Period, string Label)
{
    public static IReadOnlyList<ArchivePeriodChoice> All { get; } =
    [
        new(ArchivePeriod.Hours12, "After 12 hours"), new(ArchivePeriod.Hours24, "After 24 hours"), new(ArchivePeriod.Days7, "After 7 days"),
        new(ArchivePeriod.Days30, "After 30 days"), new(ArchivePeriod.Never, "Never"),
    ];

    public override string ToString() => Label;
}

/// <summary>
/// Create a Space or change one (F3): name, colour, icon, home browser, profile where the browser
/// has profiles that can be targeted, and the archive period. Also where a Space is deleted.
/// </summary>
public sealed class SpaceEditorViewModel : ScreenViewModel
{
    private readonly AppServices _services;
    private readonly LifeboatSession _session;
    private string _name = "";
    private string _color;
    private string _icon = "";
    private BrowserChoice? _browser;
    private ProfileChoice? _profile;
    private ArchivePeriodChoice _period = ArchivePeriodChoice.All[0];
    private bool _offersProfileChoice;
    private string? _profileNote;
    private string? _problem;
    private string? _error;

    /// <param name="spaceId">The Space to edit, or null to create one.</param>
    public SpaceEditorViewModel(AppServices services, string? spaceId = null)
    {
        _services = services;
        _session = services.Session;
        SpaceId = spaceId;
        var existing = _session.Document.Space(spaceId);
        _color = existing?.Color ?? ArcImporter.FallbackPalette[_session.Document.Spaces.Count % ArcImporter.FallbackPalette.Count];
        if (existing is not null)
        {
            _name = existing.Name;
            _icon = existing.Icon is { } icon && !icon.StartsWith("symbol:", StringComparison.Ordinal) ? icon : "";
            _period = ArchivePeriodChoice.All.First(p => p.Period == existing.ArchivePeriod);
        }
        SaveCommand = new AsyncCommand(SaveAsync, null, e => Error = Errors.Describe(e).Message);
        CancelCommand = new RelayCommand(RequestClose);
        DeleteCommand = new AsyncCommand(DeleteAsync, () => !IsNew, services.Report);
        MoveEarlierCommand = new RelayCommand(() => Move(-1), () => !IsNew);
        MoveLaterCommand = new RelayCommand(() => Move(+1), () => !IsNew);
        PickColorCommand = new RelayCommand(p => { if (p is string color) Color = color; });
    }

    public string? SpaceId { get; private set; }
    public bool IsNew => SpaceId is null;
    public override string Title => IsNew ? "New Space" : $"Edit Space: {_session.Document.Space(SpaceId)?.Name ?? _name}";
    public string SaveLabel => IsNew ? "Create Space" : "Save";

    public string Name
    {
        get => _name;
        set
        {
            if (!Set(ref _name, value)) return;
            Error = null;
            // The preview shows the first letter while no icon is chosen.
            Raise(nameof(IconPreview));
        }
    }
    public IReadOnlyList<string> Palette => ArcImporter.FallbackPalette;
    /// <summary>"#RRGGBB".</summary>
    public string Color { get => _color; set { if (Set(ref _color, value)) Error = null; } }
    /// <summary>One emoji, or empty for the Space's first letter.</summary>
    public string Icon { get => _icon; set { if (Set(ref _icon, value)) Raise(nameof(IconPreview)); } }
    public string IconPreview => IconText.For(_icon, _name);

    public ObservableCollection<BrowserChoice> Browsers { get; } = [];
    public BrowserChoice? Browser
    {
        get => _browser;
        set
        {
            if (!Set(ref _browser, value) || value is null) return;
            _ = LoadProfilesAsync(value.Id, keep: null);
        }
    }

    public ObservableCollection<ProfileChoice> Profiles { get; } = [];
    public ProfileChoice? Profile { get => _profile; set => Set(ref _profile, value); }
    /// <summary>False for a browser whose profiles cannot be targeted; <see cref="ProfileNote"/> then says so (F3, fourth scenario).</summary>
    public bool OffersProfileChoice { get => _offersProfileChoice; private set => Set(ref _offersProfileChoice, value); }
    public string? ProfileNote { get => _profileNote; private set { if (Set(ref _profileNote, value)) Raise(nameof(HasProfileNote)); } }
    public bool HasProfileNote => _profileNote is not null;
    /// <summary>Set when the Space's home browser is not on this PC: "Safari is not installed on this PC."</summary>
    public string? Problem { get => _problem; private set { if (Set(ref _problem, value)) Raise(nameof(HasProblem)); } }
    public bool HasProblem => _problem is not null;

    public IReadOnlyList<ArchivePeriodChoice> Periods => ArchivePeriodChoice.All;
    public ArchivePeriodChoice Period { get => _period; set => Set(ref _period, value); }
    public string? Error { get => _error; private set { if (Set(ref _error, value)) Raise(nameof(HasError)); } }
    public bool HasError => _error is not null;

    public AsyncCommand SaveCommand { get; }
    public RelayCommand CancelCommand { get; }
    public AsyncCommand DeleteCommand { get; }
    public RelayCommand MoveEarlierCommand { get; }
    public RelayCommand MoveLaterCommand { get; }
    public RelayCommand PickColorCommand { get; }

    /// <summary>Read the browsers and profiles on offer. Call once before showing.</summary>
    public async Task LoadAsync()
    {
        var space = _session.Document.Space(SpaceId);
        var home = space?.HomeBrowser ?? _session.DefaultHomeBrowser();
        Browsers.Clear();
        foreach (var driver in _session.Drivers)
        {
            var installed = await driver.IsInstalledAsync().ConfigureAwait(true);
            if (installed || driver.Descriptor.Id.Value == home) Browsers.Add(new BrowserChoice(driver.Descriptor.Id.Value, driver.Descriptor.DisplayName, installed));
        }
        // A home this PC has no driver for (Safari, from a Mac's file) is listed so that the user sees what the Space is set to.
        if (Browsers.All(b => b.Id != home) && space is not null) Browsers.Insert(0, new BrowserChoice(home, _session.Guide.DisplayName(home), false));
        _browser = Browsers.FirstOrDefault(b => b.Id == home) ?? Browsers.FirstOrDefault(b => b.IsInstalled) ?? Browsers.FirstOrDefault();
        Raise(nameof(Browser));
        if (_browser is not null) await LoadProfilesAsync(_browser.Id, space?.Profile).ConfigureAwait(true);
    }

    private async Task LoadProfilesAsync(string browserId, string? keep)
    {
        var driver = _session.Driver(browserId);
        var name = driver?.Descriptor.DisplayName ?? _session.Guide.DisplayName(browserId);
        var installed = driver is not null && await driver.IsInstalledAsync().ConfigureAwait(true);
        var targetable = driver?.Descriptor.Capabilities.Profiles ?? false;
        IReadOnlyList<BrowserProfile> profiles = installed && targetable ? await driver!.GetProfilesAsync().ConfigureAwait(true) : [];
        if (_browser?.Id != browserId) return; // The user has picked another browser meanwhile.

        Profiles.Clear();
        Profiles.Add(ProfileChoice.None);
        foreach (var profile in profiles) Profiles.Add(new ProfileChoice(profile.Directory, profile.Name));
        // A profile the Space names but the browser no longer lists stays selectable, so saving does not silently drop it.
        if (!string.IsNullOrEmpty(keep) && targetable && Profiles.All(p => p.Directory != keep))
            Profiles.Add(new ProfileChoice(keep, _session.Document.Space(SpaceId)?.ProfileName ?? keep));
        Profile = Profiles.FirstOrDefault(p => p.Directory == (keep ?? "")) ?? ProfileChoice.None;
        OffersProfileChoice = installed && targetable;
        ProfileNote = targetable ? null : $"{name} profiles cannot be targeted.";
        Problem = installed ? null : $"{name} is not installed on this PC. Pick another browser for this Space.";
    }

    private async Task SaveAsync()
    {
        Error = null;
        var name = Name.Trim();
        if (name.Length == 0)
        {
            Error = "A name is needed.";
            return;
        }
        if (Browser is not { } browser)
        {
            Error = "Choose a home browser.";
            return;
        }
        var profile = OffersProfileChoice && Profile is { IsNone: false } chosen ? chosen : null;
        var icon = string.IsNullOrWhiteSpace(Icon) ? null : Icon.Trim();
        if (IsNew)
        {
            var created = _session.CreateSpace(name, browser.Id, Color, icon, profile?.Directory, profile?.Name);
            if (Period.Period != created.ArchivePeriod) _session.Edit(e => SpaceEditing.SetArchivePeriod(e, created.Id, Period.Period));
            SpaceId = created.Id;
            RequestClose();
            await _session.ActivateSpaceAsync(created.Id, bringForward: false).ConfigureAwait(true);
            return;
        }

        var id = SpaceId!;
        var space = _session.Document.Space(id) ?? throw new LifeboatException(LifeboatError.NotFound, "That Space no longer exists.");
        var keepsSymbol = icon is null && space.Icon is { } current && current.StartsWith("symbol:", StringComparison.Ordinal);
        _session.Edit(editor =>
        {
            if (space.Name != name) SpaceEditing.Rename(editor, id, name);
            if (!string.Equals(space.Color, Color, StringComparison.OrdinalIgnoreCase)) SpaceEditing.Recolor(editor, id, Color);
            if (!keepsSymbol && space.Icon != icon) SpaceEditing.SetIcon(editor, id, icon);
            if (space.ArchivePeriod != Period.Period) SpaceEditing.SetArchivePeriod(editor, id, Period.Period);
        });
        if (space.HomeBrowser != browser.Id || (space.Profile ?? "") != (profile?.Directory ?? ""))
            _session.SetSpaceHome(id, browser.Id, profile?.Directory, profile?.Name);
        RequestClose();
    }

    private async Task DeleteAsync()
    {
        if (SpaceId is not { } id) return;
        RequestClose();
        // Its open tabs are archived first, and the whole thing can be undone for ten seconds (F3 requirements 1 and 8).
        await _session.DeleteSpaceAsync(id).ConfigureAwait(true);
    }

    private void Move(int by)
    {
        if (SpaceId is not { } id) return;
        var order = _session.Document.SpacesInOrder().Select(s => s.Id).ToList();
        var index = order.IndexOf(id);
        var target = index + by;
        if (index < 0 || target < 0 || target >= order.Count) return;
        _session.Edit(e => SpaceEditing.Move(e, id, target));
    }
}
