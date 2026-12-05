using System.Collections.ObjectModel;
using Lifeboat.App.Platform;
using Lifeboat.Core.Commands;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;
using MatchKind = Lifeboat.Core.Model.MatchType;
using TargetKind = Lifeboat.Core.Model.DestinationKind;

namespace Lifeboat.App.ViewModels;

/// <summary>Puts rules and destinations into words, the same everywhere they are shown.</summary>
public static class RoutingWords
{
    public static IReadOnlyList<Choice> MatchTypes { get; } =
    [
        new(nameof(MatchKind.Contains), "Address contains"), new(nameof(MatchKind.StartsWith), "Address starts with"),
        new(nameof(MatchKind.HostIs), "Host is"), new(nameof(MatchKind.HostEndsWith), "Host ends with"),
        new(nameof(MatchKind.Regex), "Regular expression"),
    ];

    public static IReadOnlyList<Choice> DestinationKinds { get; } =
    [
        new(nameof(TargetKind.Space), "A Space"), new(nameof(TargetKind.Browser), "A browser"),
        new(nameof(TargetKind.Profile), "A browser profile"), new(nameof(TargetKind.MiniWindow), "The mini window"),
    ];

    public static string Match(Rule rule)
    {
        var type = MatchTypes.First(m => m.Id == rule.MatchType.ToString()).Label;
        var address = rule.MatchValue.Length == 0 ? "Any address" : $"{type} “{rule.MatchValue}”";
        return string.IsNullOrEmpty(rule.SourceApp) ? address : $"{address}, from {rule.SourceApp}";
    }

    public static string Destination(Rule rule, LifeboatSession session)
    {
        string Browser(string id) => session.Driver(id)?.Descriptor.DisplayName ?? session.Guide.DisplayName(id);
        switch (rule.DestinationKind)
        {
            case TargetKind.Space:
                return session.Document.Space(rule.DestinationValue) is { } space ? $"Space {space.Name}" : "a Space that no longer exists";
            case TargetKind.Browser:
                return rule.DestinationValue is { } browser ? Browser(browser) : "a browser";
            case TargetKind.Profile:
                var target = new RouteDecision(rule.Id, RouteKind.Profile, rule.DestinationValue).ProfileTarget;
                return target is { } t ? $"{Browser(t.Browser)}, profile {t.Profile}" : "a browser profile";
            default:
                return "the mini window";
        }
    }

    public static string? Problem(RuleProblem? problem) => problem switch
    {
        RuleProblem.InvalidPattern => "The regular expression is not valid, so this rule never matches.",
        RuleProblem.SpaceMissing => "Its Space no longer exists, so this rule is skipped.",
        RuleProblem.Empty => "It has neither an address part nor a source app, so it never matches.",
        RuleProblem.SafariProfile => "A Safari profile cannot be targeted.",
        RuleProblem.BrowserNotInstalled => "Its browser is not installed on this PC. Links it matches open in the nearest place that can take them.",
        RuleProblem.UnportablePattern => UnportablePattern,
        _ => null,
    };

    /// <summary>The warning beside a regex rule that uses \w, \d or \b (routing rule 5), worded the same in all three products.</summary>
    public const string UnportablePattern =
        @"\w, \d and \b match only ASCII letters and digits in the browser extension but letters and digits of every language on Mac and Windows. Use [A-Za-z0-9_] or [0-9] for a rule that works the same everywhere.";

    /// <summary>
    /// Everything to say beside a rule in the list: its most serious problem, and the portability
    /// warning as well when the pattern uses \w, \d or \b and is otherwise readable.
    /// </summary>
    public static string? Problems(Rule rule, RuleProblem? problem)
    {
        var text = Problem(problem);
        if (problem is RuleProblem.UnportablePattern or RuleProblem.InvalidPattern || rule.MatchType != MatchKind.Regex ||
            !Router.UsesUnicodeSensitiveClass(rule.MatchValue)) return text;
        return text is null ? UnportablePattern : $"{text} {UnportablePattern}";
    }
}

/// <summary>A routing rule as a row of the list.</summary>
public sealed class RuleRowViewModel(Rule rule, int number, string match, string destination, string? problem, Action<RuleRowViewModel, bool> setEnabled) : ObservableObject
{
    private bool _isMatched;

    public Rule Rule { get; } = rule;
    public string Id => Rule.Id;
    public int Number { get; } = number;
    public string Match { get; } = match;
    public string Destination { get; } = destination;
    public string Summary => $"{Match} → {Destination}";
    public string? Problem { get; } = problem;
    public bool HasProblem => Problem is not null;

    public bool IsEnabled
    {
        get => Rule.Enabled;
        set { if (value != Rule.Enabled) setEnabled(this, value); }
    }

    /// <summary>True when the address in the test field triggers this rule.</summary>
    public bool IsMatched { get => _isMatched; internal set => Set(ref _isMatched, value); }
    public string AutomationName => $"Rule {Number}: {Match}, opens in {Destination}{(Rule.Enabled ? "" : ", switched off")}{(HasProblem ? ". " + Problem : "")}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

/// <summary>The form a rule is made or changed in (F6 requirements 1 to 3).</summary>
public sealed class RuleEditorViewModel : ObservableObject
{
    private readonly LifeboatSession _session;
    private Choice _matchType;
    private string _matchValue = "";
    private string _sourceApp = "";
    private Choice _destinationKind;
    private Choice? _destination;
    private string? _error;

    internal RuleEditorViewModel(LifeboatSession session, Rule? rule, IReadOnlyList<Choice> browsers, IReadOnlyList<Choice> profiles)
    {
        _session = session;
        RuleId = rule?.Id;
        _browsers = browsers;
        _profiles = profiles;
        _matchType = RoutingWords.MatchTypes.First(m => m.Id == (rule?.MatchType ?? MatchKind.HostIs).ToString());
        _matchValue = rule?.MatchValue ?? "";
        _sourceApp = rule?.SourceApp ?? "";
        _destinationKind = RoutingWords.DestinationKinds.First(d => d.Id == (rule?.DestinationKind ?? TargetKind.Space).ToString());
        FillDestinations();
        _destination = Destinations.FirstOrDefault(d => d.Id == rule?.DestinationValue) ?? Destinations.FirstOrDefault();
    }

    private readonly IReadOnlyList<Choice> _browsers;
    private readonly IReadOnlyList<Choice> _profiles;

    public string? RuleId { get; }
    public bool IsNew => RuleId is null;
    public string Heading => IsNew ? "New rule" : "Edit rule";
    public IReadOnlyList<Choice> MatchTypes => RoutingWords.MatchTypes;
    public Choice MatchType { get => _matchType; set { if (value is not null && Set(ref _matchType, value)) Raise(nameof(PatternWarning)); } }
    public string MatchValue { get => _matchValue; set { if (Set(ref _matchValue, value ?? "")) Raise(nameof(PatternWarning)); } }
    /// <summary>The executable or display name of the app links must come from ("slack.exe" or "Slack"), or empty for any app.</summary>
    public string SourceApp { get => _sourceApp; set => Set(ref _sourceApp, value ?? ""); }
    public IReadOnlyList<Choice> DestinationKinds => RoutingWords.DestinationKinds;

    public Choice DestinationKind
    {
        get => _destinationKind;
        set
        {
            if (value is null || !Set(ref _destinationKind, value)) return;
            FillDestinations();
            Destination = Destinations.FirstOrDefault();
            Raise(nameof(NeedsDestination));
            Raise(nameof(DestinationHint));
        }
    }

    /// <summary>The Spaces, browsers or profiles to choose from. A Safari profile is never among them (F6 requirement 8).</summary>
    public ObservableCollection<Choice> Destinations { get; } = [];
    public Choice? Destination { get => _destination; set => Set(ref _destination, value); }
    public bool NeedsDestination => Kind != TargetKind.MiniWindow;

    public string? DestinationHint => Kind switch
    {
        TargetKind.Space when Destinations.Count == 0 => "There are no Spaces yet.",
        TargetKind.Browser when Destinations.Count == 0 => "No browser is installed on this PC.",
        TargetKind.Profile when Destinations.Count == 0 => "No browser on this PC has profiles that can be targeted.",
        _ => null,
    };

    /// <summary>What the form says under a regular expression: that it is not valid, or that it is not portable (a warning; it is saved all the same).</summary>
    public string? PatternWarning =>
        Type != MatchKind.Regex || _matchValue.Length == 0 ? null
        : !Router.IsValidPattern(_matchValue) ? "This regular expression is not valid. A rule with it never matches."
        : Router.UsesUnicodeSensitiveClass(_matchValue) ? RoutingWords.UnportablePattern
        : null;

    public string? Error { get => _error; internal set { if (Set(ref _error, value)) Raise(nameof(HasError)); } }
    public bool HasError => _error is not null;

    internal MatchKind Type => Enum.Parse<MatchKind>(_matchType.Id);
    internal TargetKind Kind => Enum.Parse<TargetKind>(_destinationKind.Id);
    internal string? SourceOrNull => string.IsNullOrWhiteSpace(_sourceApp) ? null : _sourceApp.Trim();
    internal string? DestinationValue => Kind == TargetKind.MiniWindow ? null : _destination?.Id;

    private void FillDestinations()
    {
        Destinations.Clear();
        IEnumerable<Choice> choices = Kind switch
        {
            TargetKind.Space => _session.Document.SpacesInOrder().Select(s => new Choice(s.Id, s.Name)),
            TargetKind.Browser => _browsers,
            TargetKind.Profile => _profiles,
            _ => [],
        };
        foreach (var choice in choices) Destinations.Add(choice);
    }
}

/// <summary>
/// Link routing (F6): the ordered rules, the fallback, and the test field. The first rule that
/// matches wins, so order is part of the data and can be changed by dragging or with the keyboard.
/// </summary>
public sealed class RoutingViewModel : ObservableObject, IDisposable
{
    private readonly AppServices _services;
    private readonly LifeboatSession _session;
    private readonly RefreshGate _gate;
    private IReadOnlyList<Choice> _browsers = [];
    private IReadOnlyList<Choice> _profiles = [];
    private RuleEditorViewModel? _editor;
    private string _testAddress = "";
    private string _testSourceApp = "";
    private string _testResult = "";

    public RoutingViewModel(AppServices services)
    {
        _services = services;
        _session = services.Session;
        _gate = new RefreshGate(services.Ui, Refresh);
        AddCommand = new RelayCommand(() => Editor = new RuleEditorViewModel(_session, null, _browsers, _profiles));
        EditCommand = new RelayCommand(p => { if (p is RuleRowViewModel row) Editor = new RuleEditorViewModel(_session, row.Rule, _browsers, _profiles); });
        SaveCommand = new RelayCommand(Save, () => Editor is not null);
        CancelEditCommand = new RelayCommand(() => Editor = null);
        DeleteCommand = new RelayCommand(p => { if (p is RuleRowViewModel row) Delete(row); });
        MoveUpCommand = new RelayCommand(p => { if (p is RuleRowViewModel row) Move(row, row.Number - 2); });
        MoveDownCommand = new RelayCommand(p => { if (p is RuleRowViewModel row) Move(row, row.Number); });
        _session.Changed += _gate.Request;
        Refresh();
    }

    public ObservableCollection<RuleRowViewModel> Rules { get; } = [];
    public bool HasRules => Rules.Count > 0;
    public string EmptyText => "No rules yet. Every link goes where the fallback says.";
    public bool IsModuleOn => _session.IsModuleEnabled(Modules.Routing);

    public IReadOnlyList<Choice> Fallbacks { get; } =
    [
        new(nameof(FallbackKind.MiniWindow), "The mini window"), new(nameof(FallbackKind.ActiveSpace), "The active Space"),
    ];

    /// <summary>Where everything else goes (F6 requirement 5).</summary>
    public Choice Fallback
    {
        get => Fallbacks.First(f => f.Id == _session.Document.RoutingFallback.Kind.ToString());
        set
        {
            if (value is null || value.Id == _session.Document.RoutingFallback.Kind.ToString()) return;
            _session.Edit(e => RuleEditing.SetFallback(e, Enum.Parse<FallbackKind>(value.Id)));
        }
    }

    /// <summary>The form on show, or null while only the list is.</summary>
    public RuleEditorViewModel? Editor
    {
        get => _editor;
        private set
        {
            if (!Set(ref _editor, value)) return;
            Raise(nameof(IsEditing));
            SaveCommand.RaiseCanExecuteChanged();
        }
    }

    public bool IsEditing => _editor is not null;

    public string TestAddress { get => _testAddress; set { if (Set(ref _testAddress, value ?? "")) RunTest(); } }
    /// <summary>Optional: the app the link is imagined to come from.</summary>
    public string TestSourceApp { get => _testSourceApp; set { if (Set(ref _testSourceApp, value ?? "")) RunTest(); } }
    /// <summary>Which rule the pasted address would trigger, in words; the fallback when none (F6 requirement 6).</summary>
    public string TestResult { get => _testResult; private set { if (Set(ref _testResult, value)) Raise(nameof(HasTestResult)); } }
    public bool HasTestResult => _testResult.Length > 0;

    public string SourceAppNote =>
        "Windows does not say which app a link came from. Lifeboat takes the app that is in front at the moment the link arrives, which is right when you click a link yourself. " +
        "A link opened by an app in the background is attributed to whatever is in front.";

    public RelayCommand AddCommand { get; }
    public RelayCommand EditCommand { get; }
    public RelayCommand SaveCommand { get; }
    public RelayCommand CancelEditCommand { get; }
    public RelayCommand DeleteCommand { get; }
    public RelayCommand MoveUpCommand { get; }
    public RelayCommand MoveDownCommand { get; }

    /// <summary>Read the browsers and profiles a rule can send links to. Call once before showing, and again after a browser is installed.</summary>
    public async Task LoadAsync()
    {
        var browsers = new List<Choice>();
        var profiles = new List<Choice>();
        foreach (var driver in _session.Drivers)
        {
            if (!await driver.IsInstalledAsync().ConfigureAwait(true)) continue;
            var descriptor = driver.Descriptor;
            browsers.Add(new Choice(descriptor.Id.Value, descriptor.DisplayName));
            // Only browsers whose profiles can be targeted; never a Safari.
            if (!descriptor.Capabilities.Profiles || descriptor.Id.IsSafari) continue;
            foreach (var profile in await driver.GetProfilesAsync().ConfigureAwait(true))
                profiles.Add(new Choice($"{descriptor.Id.Value}:{profile.Directory}", $"{descriptor.DisplayName}: {profile.Name}"));
        }
        _browsers = browsers;
        _profiles = profiles;
    }

    public void Refresh()
    {
        var document = _session.Document;
        var spaces = document.Spaces.Select(s => s.Id).ToHashSet();
        var installed = _browsers.Select(b => b.Id).ToHashSet();
        var matched = MatchedRuleId();
        Rules.Clear();
        var number = 0;
        foreach (var rule in document.RulesInOrder())
        {
            var problem = Router.Diagnose(rule, spaces, _browsers.Count == 0 ? null : installed.Contains);
            Rules.Add(new RuleRowViewModel(rule, ++number, RoutingWords.Match(rule), RoutingWords.Destination(rule, _session), RoutingWords.Problems(rule, problem),
                (row, enabled) => _session.Edit(e => RuleEditing.SetEnabled(e, row.Id, enabled))) { IsMatched = rule.Id == matched });
        }
        Raise(nameof(HasRules));
        Raise(nameof(Fallback));
        Raise(nameof(IsModuleOn));
        RunTest();
    }

    private string? MatchedRuleId() => _testAddress.Trim().Length == 0 ? null : _session.TestRoute(_testAddress.Trim(), SourceApp.FromSingle(_testSourceApp.Trim())).Rule?.Id;

    private void RunTest()
    {
        var address = _testAddress.Trim();
        if (address.Length == 0)
        {
            TestResult = "";
            foreach (var row in Rules) row.IsMatched = false;
            return;
        }
        var test = _session.TestRoute(address, SourceApp.FromSingle(_testSourceApp.Trim()));
        TestResult = test.Description;
        foreach (var row in Rules) row.IsMatched = row.Id == test.Rule?.Id;
    }

    private void Save()
    {
        if (Editor is not { } editor) return;
        try
        {
            if (editor.NeedsDestination && editor.DestinationValue is null) throw new EditException(EditError.InvalidDestination);
            if (editor.RuleId is { } id)
                _session.Edit(e => RuleEditing.Update(e, id, editor.Type, editor.MatchValue.Trim(), editor.SourceOrNull, editor.Kind, editor.DestinationValue));
            else
                _session.Edit(e => RuleEditing.Add(e, editor.Type, editor.MatchValue.Trim(), editor.SourceOrNull, editor.Kind, editor.DestinationValue));
            Editor = null;
        }
        catch (EditException e)
        {
            editor.Error = Errors.Describe(e);
        }
    }

    private void Delete(RuleRowViewModel row)
    {
        var removed = _session.Edit(e => RuleEditing.Delete(e, row.Id));
        _session.Undo.Push($"Rule {row.Number} deleted", () =>
        {
            _session.Edit(e => Restoring.Restore(e, removed));
            return Task.CompletedTask;
        });
    }

    /// <summary>Move a rule to a position from 0 (drag to reorder, F6 requirement 4).</summary>
    public void Move(RuleRowViewModel row, int index)
    {
        if (index < 0 || index >= Rules.Count || index == row.Number - 1) return;
        _session.Edit(e => RuleEditing.Move(e, row.Id, index));
    }

    public void Dispose() => _session.Changed -= _gate.Request;
}

/// <summary>What the mini-window controls do that needs both the session and the windows on screen.</summary>
public static class MiniWindowActions
{
    /// <summary>
    /// "Open in Space" (F5 requirement 4): the page becomes a tab of the Space and the mini window
    /// closes. With a paired extension the session closes it; without one the window is closed as a
    /// window, which is all Lifeboat can do there.
    /// </summary>
    public static async Task SendToSpaceAsync(AppServices services, string miniWindowId, string spaceId)
    {
        var mini = services.Session.MiniWindows.FirstOrDefault(m => m.Id == miniWindowId);
        await services.Session.SendMiniWindowToSpaceAsync(miniWindowId, spaceId).ConfigureAwait(true);
        if (mini is { Tab: null } && services.MiniWindows is { } native && native.Find(mini.Browser, mini.Url) is { } tracked)
            native.Close(tracked.Handle);
    }
}

/// <summary>An open mini window as a row.</summary>
public sealed class MiniWindowRowViewModel(MiniWindow mini, string browserName, TimeZoneInfo zone)
{
    public MiniWindow Mini { get; } = mini;
    public string Id => Mini.Id;
    public string Title => string.IsNullOrEmpty(Mini.Title) ? Mini.CurrentUrl ?? Mini.Url : Mini.Title;
    public string Url => Mini.CurrentUrl ?? Mini.Url;
    public string Detail => $"{browserName} · opened {TimeZoneInfo.ConvertTime(Mini.OpenedAt, zone):HH:mm}";
    public string AutomationName => $"Mini window {Title}, {browserName}";

    /// <summary>What UI Automation names the row's item container: without this a screen reader would read the type name.</summary>
    public override string ToString() => AutomationName;
}

/// <summary>
/// The mini window (F5): what is open now, sending one to a Space, and the settings that go with it,
/// including whether Lifeboat is the default browser and the button that makes it so.
/// </summary>
public sealed class MiniWindowsViewModel : ObservableObject, IDisposable
{
    private readonly AppServices _services;
    private readonly LifeboatSession _session;
    private readonly RefreshGate _gate;
    private MiniWindowInfo _info = new(null, false, null, false, null);

    public MiniWindowsViewModel(AppServices services)
    {
        _services = services;
        _session = services.Session;
        _gate = new RefreshGate(services.Ui, Refresh);
        OpenInSpaceCommand = new RelayCommand(p => { if (p is MiniWindowRowViewModel row) PromptSpace(row.Id); });
        NewCommand = new AsyncCommand(() => services.Commands.RunAsync(CommandIds.MiniWindowNew), null, services.Report);
        MakeDefaultCommand = new RelayCommand(MakeDefault);
        RecheckDefaultCommand = new RelayCommand(() => { Raise(nameof(IsDefaultBrowser)); Raise(nameof(DefaultBrowserText)); });
        _session.Changed += _gate.Request;
        Refresh();
    }

    public ObservableCollection<MiniWindowRowViewModel> Windows { get; } = [];
    public bool HasWindows => Windows.Count > 0;
    public ObservableCollection<Choice> Browsers { get; } = [];

    /// <summary>Switch mini windows off and outside links open in the active Space (F5 requirement 7).</summary>
    public bool IsEnabled
    {
        get => _session.Document.Settings.MiniWindowEnabled;
        set { if (value != IsEnabled) _session.UpdateSettings(s => s.MiniWindowEnabled = value); }
    }

    /// <summary>The browser mini windows open in (F5 requirement 2). The empty choice is "the first connected browser".</summary>
    public Choice? Browser
    {
        get => Browsers.FirstOrDefault(b => b.Id == (_session.Document.Settings.MiniWindowBrowser ?? "")) ?? Browsers.FirstOrDefault();
        set
        {
            if (value is null || value.Id == (_session.Document.Settings.MiniWindowBrowser ?? "")) return;
            _session.UpdateSettings(s =>
            {
                if (value.Id.Length == 0) s.Reset("miniWindowBrowser");
                else s.MiniWindowBrowser = value.Id;
            });
            _ = LoadAsync();
        }
    }

    public IReadOnlyList<Choice> IdleChoices { get; } =
    [
        new("1", "After 1 hour"), new("3", "After 3 hours"), new("6", "After 6 hours"), new("12", "After 12 hours"), new("24", "After 24 hours"),
        new("72", "After 3 days"), new("0", "Never"),
    ];

    /// <summary>How long an unused mini window stays before it is archived and closed (F5 requirement 6).</summary>
    public Choice IdlePeriod
    {
        get
        {
            var hours = _session.Document.Settings.MiniWindowIdleHours;
            return IdleChoices.FirstOrDefault(c => double.Parse(c.Id, System.Globalization.CultureInfo.InvariantCulture) == hours)
                   ?? new Choice(hours.ToString(System.Globalization.CultureInfo.InvariantCulture), $"After {hours:0.##} hours");
        }
        set
        {
            if (value is null) return;
            var hours = double.Parse(value.Id, System.Globalization.CultureInfo.InvariantCulture);
            if (hours != _session.Document.Settings.MiniWindowIdleHours) _session.UpdateSettings(s => s.MiniWindowIdleHours = hours);
        }
    }

    /// <summary>What the chosen browser's mini window is like, where it differs from the ideal (F5 requirement 3).</summary>
    public string? BrowserNote => _info.Note;
    /// <summary>Set when Lifeboat cannot close an idle mini window by itself in that browser, saying what it does instead.</summary>
    public string? IdleNote => _info.CanCloseByItself || _info.Browser is null
        ? null
        : _services.MiniWindows is not null
            ? $"Until the Lifeboat extension is paired in {_info.Browser.DisplayName}, Lifeboat cannot read the page a mini window shows: an idle one is archived under the address it was opened with."
            : _info.IdleNote;
    public bool HasBrowserNote => BrowserNote is not null;
    public bool HasIdleNote => IdleNote is not null;
    public string? NoBrowserNote => _info.Browser is null ? "No browser that Lifeboat can use is installed on this PC, so mini windows cannot open." : null;
    public bool HasNoBrowserNote => _info.Browser is null;

    public bool IsDefaultBrowser => _services.DefaultBrowser.IsDefault;
    public bool IsNotDefaultBrowser => !IsDefaultBrowser;

    /// <summary>F5 requirement 9: when Lifeboat is not the default browser, say that outside links cannot be caught.</summary>
    public string DefaultBrowserText => IsDefaultBrowser
        ? "Lifeboat is your default browser. Links you click in other apps come to Lifeboat first."
        : "Lifeboat is not your default browser, so it cannot catch links you click in other apps. " +
          "Windows does not let an app make itself the default: press the button, then choose Lifeboat for web links in the Settings page that opens.";

    public string MakeDefaultLabel => "Make Lifeboat the default browser…";

    public RelayCommand OpenInSpaceCommand { get; }
    public AsyncCommand NewCommand { get; }
    public RelayCommand MakeDefaultCommand { get; }
    public RelayCommand RecheckDefaultCommand { get; }

    public async Task LoadAsync()
    {
        var browsers = new List<Choice> { new("", "The first connected browser") };
        foreach (var driver in _session.Drivers)
            if (await driver.IsInstalledAsync().ConfigureAwait(true)) browsers.Add(new Choice(driver.Descriptor.Id.Value, driver.Descriptor.DisplayName));
        Browsers.Clear();
        foreach (var browser in browsers) Browsers.Add(browser);
        _info = await _session.GetMiniWindowInfoAsync().ConfigureAwait(true);
        Refresh();
    }

    public void Refresh()
    {
        var zone = _session.Clock.LocalTimeZone;
        Windows.Clear();
        foreach (var mini in _session.MiniWindows.OrderByDescending(m => m.LastUsed))
            Windows.Add(new MiniWindowRowViewModel(mini, _session.Driver(mini.Browser)?.Descriptor.DisplayName ?? mini.Browser.Value, zone));
        RaiseAll();
    }

    /// <summary>Ask which Space a mini window's page goes to, then send it there.</summary>
    public void PromptSpace(string miniWindowId) =>
        _services.Windows.Show(new SpacePickerViewModel(_services, "Open in Space", "Open the mini window's page in:",
            spaceId => MiniWindowActions.SendToSpaceAsync(_services, miniWindowId, spaceId)));

    private void MakeDefault() => DefaultBrowserActions.MakeDefault(_services);

    public void Dispose() => _session.Changed -= _gate.Request;
}

/// <summary>"Make Default" (F5 requirement 9), from settings and from the command of the same name.</summary>
public static class DefaultBrowserActions
{
    public const string ManualSteps = "Open Windows Settings > Apps > Default apps, and choose Lifeboat for web links.";

    /// <summary>
    /// Lifeboat registers itself as a browser now, when the user asks (constitution principle 7), and
    /// opens the Settings page where the choice is made. Windows lets no app make itself the default.
    /// </summary>
    public static void MakeDefault(AppServices services)
    {
        try
        {
            services.DefaultBrowser.Register();
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            services.Notices.Show($"Lifeboat could not register itself as a browser. {e.Message}");
            return;
        }
        if (!services.Opener.Open(DefaultBrowserRegistration.SettingsPage)) services.Notices.Show(ManualSteps);
    }
}
