namespace Lifeboat.Drivers;

/// <summary>
/// An in-memory browser for tests, previews and demo mode. It behaves like a real browser as seen
/// through <see cref="IBrowserDriver"/>: windows hold tabs, exactly one tab per window is active,
/// opening an address starts the browser, and every change is pushed to subscribers at once.
/// Tests reach in through the <c>Sim…</c> methods to play the part of the user acting inside the browser.
/// </summary>
public sealed class FakeBrowserDriver : IBrowserDriver
{
    public enum Operation { Snapshot, Open, FocusTab, FocusWindow, CloseTab, CloseWindow, Navigate, SetFrame, Launch }

    /// <summary>One call made through the driver interface, in order, for assertions.</summary>
    public abstract record Call
    {
        private Call() { }
        public sealed record RequestAccess : Call;
        public sealed record Launch : Call;
        public sealed record Open(OpenRequest Request) : Call;
        public sealed record FocusTab(TabRef Tab) : Call;
        public sealed record FocusWindow(WindowRef Window) : Call;
        public sealed record CloseTab(TabRef Tab) : Call;
        public sealed record CloseWindow(WindowRef Window) : Call;
        public sealed record Navigate(TabRef Tab, Uri Url) : Call;
        public sealed record SetFrame(WindowFrame Frame, WindowRef Window) : Call;
    }

    private sealed class Win
    {
        public required WindowRef Ref;
        public WindowKind Kind;
        public List<TabSnapshot> Tabs = [];
        public WindowFrame? Frame;
        public bool IsFrontmost;
        public bool IsMinimized;
        public bool IsPrivate;
        public string? Profile;

        public WindowSnapshot Snapshot() => new(Ref, Kind, Tabs.ToArray(), Frame, IsFrontmost, IsMinimized);
    }

    private readonly Lock _lock = new();
    private bool _installed;
    private bool _running;
    private AccessStatus _access;
    private AccessStatus _accessAnswer;
    private List<BrowserProfile> _profiles;
    private readonly List<Win> _windows = [];
    private int _nextWindowNumber = 1;
    private int _nextTabNumber = 1;
    private readonly Dictionary<Guid, Action<BrowserEvent>> _subscribers = [];
    private readonly Dictionary<Operation, DriverException> _failures = [];
    private readonly List<Call> _log = [];

    public BrowserDescriptor Descriptor { get; }

    public FakeBrowserDriver(
        BrowserDescriptor descriptor,
        bool installed = true,
        bool running = true,
        AccessStatus access = AccessStatus.Granted,
        AccessStatus accessAnswer = AccessStatus.Granted,
        IEnumerable<BrowserProfile>? profiles = null)
    {
        Descriptor = descriptor;
        _installed = installed;
        _running = running;
        _access = access;
        _accessAnswer = accessAnswer;
        _profiles = profiles?.ToList() ?? [];
    }

    /// <summary>A fake Chromium-family browser: profiles and a chromeless mini window.</summary>
    public static FakeBrowserDriver Chromium(
        BrowserId id, string displayName, string applicationId, string downloadUrl,
        bool installed = true, bool running = true, AccessStatus access = AccessStatus.Granted) =>
        new(new BrowserDescriptor(id, displayName, BrowserFamily.Chromium, applicationId, new Uri(downloadUrl),
                new BrowserCapabilities(Profiles: true, ChromelessMiniWindow: true, LiveEvents: true)),
            installed, running, access,
            profiles: [new BrowserProfile("Default", "Personal"), new BrowserProfile("Profile 1", "Company")]);

    /// <summary>A fake Chrome.</summary>
    public static FakeBrowserDriver Chrome(bool installed = true, bool running = true, AccessStatus access = AccessStatus.Granted) =>
        Chromium(BrowserId.Chrome, "Google Chrome", "chrome.exe", "https://www.google.com/chrome/", installed, running, access);

    /// <summary>A fake Microsoft Edge, the second browser of the Windows app.</summary>
    public static FakeBrowserDriver Edge(bool installed = true, bool running = true, AccessStatus access = AccessStatus.Granted) =>
        Chromium(BrowserId.Edge, "Microsoft Edge", "msedge.exe", "https://www.microsoft.com/edge/download", installed, running, access);

    /// <summary>A fake Safari: no profile targeting, and a mini window that keeps its toolbar.</summary>
    public static FakeBrowserDriver Safari(bool installed = true, bool running = true, AccessStatus access = AccessStatus.Granted) =>
        new(new BrowserDescriptor(BrowserId.Safari, "Safari", BrowserFamily.Safari, "com.apple.Safari", null,
                new BrowserCapabilities(Profiles: false, ChromelessMiniWindow: false)),
            installed, running, access);

    // ---- IBrowserDriver ----

    public Task<bool> IsInstalledAsync(CancellationToken cancellationToken = default)
    {
        lock (_lock) return Task.FromResult(_installed);
    }

    public Task<bool> IsRunningAsync(CancellationToken cancellationToken = default)
    {
        lock (_lock) return Task.FromResult(_installed && _running);
    }

    public Task<AccessStatus> GetAccessStatusAsync(CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            if (!_installed) return Task.FromResult(AccessStatus.NotInstalled);
            if (_access == AccessStatus.NotDetermined && !_running) return Task.FromResult(AccessStatus.BrowserNotRunning);
            return Task.FromResult(_access);
        }
    }

    public Task<AccessStatus> RequestAccessAsync(CancellationToken cancellationToken = default)
    {
        AccessStatus status;
        var changed = false;
        lock (_lock)
        {
            _log.Add(new Call.RequestAccess());
            if (!_installed) status = AccessStatus.NotInstalled;
            else if (!_running) status = _access == AccessStatus.NotDetermined ? AccessStatus.BrowserNotRunning : _access;
            else if (_access == AccessStatus.NotDetermined)
            {
                _access = _accessAnswer;
                status = _access;
                changed = true;
            }
            else status = _access;
        }
        if (changed) Emit(new BrowserEvent.AccessChanged(Descriptor.Id, status));
        return Task.FromResult(status);
    }

    public Task<IReadOnlyList<BrowserProfile>> GetProfilesAsync(CancellationToken cancellationToken = default)
    {
        lock (_lock)
            return Task.FromResult<IReadOnlyList<BrowserProfile>>(Descriptor.Capabilities.Profiles ? _profiles.ToArray() : []);
    }

    public Task<BrowserSnapshot> SnapshotAsync(CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            Check(Operation.Snapshot, needsRunning: false);
            return Task.FromResult(SnapshotLocked());
        }
    }

    public Task LaunchAsync(CancellationToken cancellationToken = default)
    {
        bool started;
        lock (_lock)
        {
            _log.Add(new Call.Launch());
            if (_failures.TryGetValue(Operation.Launch, out var error)) throw error;
            if (!_installed) throw new DriverException(DriverErrorKind.NotInstalled);
            started = !_running;
            _running = true;
        }
        if (started)
        {
            Emit(new BrowserEvent.Launched(Descriptor.Id));
            EmitSnapshot();
        }
        return Task.CompletedTask;
    }

    public Task<OpenResult> OpenAsync(OpenRequest request, CancellationToken cancellationToken = default)
    {
        var didLaunch = false;
        OpenResult result;
        lock (_lock)
        {
            _log.Add(new Call.Open(request));
            if (_failures.TryGetValue(Operation.Open, out var error)) throw error;
            if (!_installed) throw new DriverException(DriverErrorKind.NotInstalled);
            if (!_running)
            {
                _running = true;
                didLaunch = true;
            }
            CheckAccess();

            var profile = Descriptor.Capabilities.Profiles ? request.Profile : null;
            Win window;
            switch (request.EffectivePlacement)
            {
                case OpenPlacement.NewWindow:
                    window = AddWindow(WindowKind.Normal, null, profile);
                    break;
                case OpenPlacement.MiniWindow mini:
                    window = AddWindow(
                        Descriptor.Capabilities.ChromelessMiniWindow ? WindowKind.App : WindowKind.Normal,
                        mini.Frame ?? new WindowFrame(200, 120, 520, 720), profile);
                    break;
                case OpenPlacement.Tab tab:
                    bool Fits(Win w) => w.Kind == WindowKind.Normal && !w.IsPrivate && (profile is null || w.Profile == profile);
                    window = (tab.In is { } target ? _windows.FirstOrDefault(w => w.Ref == target) : null)
                             ?? _windows.FirstOrDefault(w => Fits(w) && w.IsFrontmost)
                             ?? _windows.FirstOrDefault(Fits)
                             ?? AddWindow(WindowKind.Normal, null, profile);
                    break;
                default:
                    throw new DriverException(DriverErrorKind.Unsupported, "placement");
            }

            var tabRef = new TabRef(Descriptor.Id, window.Ref.Id, $"t{_nextTabNumber++}");
            var makeActive = request.Activate || window.Tabs.Count == 0;
            if (makeActive) Deactivate(window);
            window.Tabs.Add(new TabSnapshot(tabRef, window.Tabs.Count, TitleFor(request.Url), request.Url.AbsoluteUri, makeActive));
            if (request.Activate) BringToFront(window);
            result = new OpenResult(tabRef, window.Ref);
        }
        if (didLaunch) Emit(new BrowserEvent.Launched(Descriptor.Id));
        EmitSnapshot();
        return Task.FromResult(result);
    }

    public Task FocusAsync(TabRef tab, CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            _log.Add(new Call.FocusTab(tab));
            Check(Operation.FocusTab);
            var (window, index) = Locate(tab) ?? throw new DriverException(DriverErrorKind.TabNotFound);
            Deactivate(window);
            window.Tabs[index] = window.Tabs[index] with { IsActive = true };
            window.IsMinimized = false;
            BringToFront(window);
        }
        EmitSnapshot();
        return Task.CompletedTask;
    }

    public Task FocusAsync(WindowRef window, CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            _log.Add(new Call.FocusWindow(window));
            Check(Operation.FocusWindow);
            var w = _windows.FirstOrDefault(x => x.Ref == window) ?? throw new DriverException(DriverErrorKind.WindowNotFound);
            w.IsMinimized = false;
            BringToFront(w);
        }
        EmitSnapshot();
        return Task.CompletedTask;
    }

    public Task CloseAsync(TabRef tab, CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            _log.Add(new Call.CloseTab(tab));
            Check(Operation.CloseTab);
            var (window, index) = Locate(tab) ?? throw new DriverException(DriverErrorKind.TabNotFound);
            RemoveTab(window, index);
        }
        EmitSnapshot();
        return Task.CompletedTask;
    }

    public Task CloseAsync(WindowRef window, CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            _log.Add(new Call.CloseWindow(window));
            Check(Operation.CloseWindow);
            var w = _windows.FirstOrDefault(x => x.Ref == window) ?? throw new DriverException(DriverErrorKind.WindowNotFound);
            RemoveWindow(w);
        }
        EmitSnapshot();
        return Task.CompletedTask;
    }

    public Task NavigateAsync(TabRef tab, Uri url, CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            _log.Add(new Call.Navigate(tab, url));
            Check(Operation.Navigate);
            var (window, index) = Locate(tab) ?? throw new DriverException(DriverErrorKind.TabNotFound);
            window.Tabs[index] = window.Tabs[index] with { Url = url.AbsoluteUri, Title = TitleFor(url) };
        }
        EmitSnapshot();
        return Task.CompletedTask;
    }

    public Task SetFrameAsync(WindowFrame frame, WindowRef window, CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            _log.Add(new Call.SetFrame(frame, window));
            Check(Operation.SetFrame);
            var w = _windows.FirstOrDefault(x => x.Ref == window) ?? throw new DriverException(DriverErrorKind.WindowNotFound);
            w.Frame = frame;
        }
        EmitSnapshot();
        return Task.CompletedTask;
    }

    public IDisposable Subscribe(Action<BrowserEvent> handler)
    {
        var id = Guid.NewGuid();
        lock (_lock) _subscribers[id] = handler;
        return new Subscription(() =>
        {
            lock (_lock) _subscribers.Remove(id);
        });
    }

    // ---- Simulation: the user acting inside the browser ----

    /// <summary>Open a window with tabs, as if the user had. A private window is never reported.</summary>
    public WindowSnapshot SimOpenWindow(
        IEnumerable<(string Title, string Url)> tabs, int active = 0, WindowKind kind = WindowKind.Normal,
        WindowFrame? frame = null, string? profile = null, bool isPrivate = false)
    {
        WindowSnapshot snapshot;
        lock (_lock)
        {
            _running = true;
            var window = AddWindow(kind, frame, profile);
            window.IsPrivate = isPrivate;
            var i = 0;
            foreach (var (title, url) in tabs)
            {
                window.Tabs.Add(new TabSnapshot(new TabRef(Descriptor.Id, window.Ref.Id, $"t{_nextTabNumber++}"), i, title, url, i == active));
                i++;
            }
            if (!isPrivate) BringToFront(window);
            snapshot = window.Snapshot();
        }
        EmitSnapshot();
        return snapshot;
    }

    /// <summary>Open one tab in an existing window, as if the user pressed Ctrl+T and went somewhere.</summary>
    public TabRef? SimOpenTab(WindowRef window, string title, string url, bool activate = true, TabHints? hints = null)
    {
        TabRef? tabRef = null;
        lock (_lock)
        {
            var w = _windows.FirstOrDefault(x => x.Ref == window);
            if (w is not null)
            {
                var created = new TabRef(Descriptor.Id, window.Id, $"t{_nextTabNumber++}");
                var makeActive = activate || w.Tabs.Count == 0;
                if (makeActive) Deactivate(w);
                w.Tabs.Add(new TabSnapshot(created, w.Tabs.Count, title, url, makeActive, Hints: hints));
                tabRef = created;
            }
        }
        if (tabRef is not null) EmitSnapshot();
        return tabRef;
    }

    /// <summary>The user closes a tab by hand.</summary>
    public void SimCloseTab(TabRef tab)
    {
        var found = false;
        lock (_lock)
        {
            if (Locate(tab) is var (window, index))
            {
                RemoveTab(window, index);
                found = true;
            }
        }
        if (found) EmitSnapshot();
    }

    /// <summary>The user clicks another tab.</summary>
    public void SimActivateTab(TabRef tab)
    {
        var found = false;
        lock (_lock)
        {
            if (Locate(tab) is var (window, index))
            {
                Deactivate(window);
                window.Tabs[index] = window.Tabs[index] with { IsActive = true };
                BringToFront(window);
                found = true;
            }
        }
        if (found) EmitSnapshot();
    }

    /// <summary>The page in a tab goes somewhere else, or its title changes.</summary>
    public void SimNavigate(TabRef tab, string? title = null, string? url = null)
    {
        var found = false;
        lock (_lock)
        {
            if (Locate(tab) is var (window, index))
            {
                var current = window.Tabs[index];
                window.Tabs[index] = current with { Url = url ?? current.Url, Title = title ?? current.Title };
                found = true;
            }
        }
        if (found) EmitSnapshot();
    }

    /// <summary>The user moves or resizes a window.</summary>
    public void SimSetFrame(WindowFrame frame, WindowRef window)
    {
        lock (_lock)
        {
            if (_windows.FirstOrDefault(x => x.Ref == window) is { } w) w.Frame = frame;
        }
        EmitSnapshot();
    }

    /// <summary>The browser quits. Its windows are gone.</summary>
    public void SimQuit()
    {
        lock (_lock)
        {
            _running = false;
            _windows.Clear();
        }
        Emit(new BrowserEvent.Quit(Descriptor.Id));
        EmitSnapshot();
    }

    /// <summary>The browser starts again with no windows (use <see cref="SimOpenWindow"/> to restore some).</summary>
    public void SimLaunch()
    {
        lock (_lock) _running = true;
        Emit(new BrowserEvent.Launched(Descriptor.Id));
        EmitSnapshot();
    }

    public void SimSetInstalled(bool value)
    {
        lock (_lock)
        {
            _installed = value;
            if (!value)
            {
                _running = false;
                _windows.Clear();
            }
        }
    }

    /// <summary>Change access as the user would from outside Lifeboat.</summary>
    public void SimSetAccess(AccessStatus status, AccessStatus? answerWhenAsked = null)
    {
        lock (_lock)
        {
            _access = status;
            if (answerWhenAsked is { } answer) _accessAnswer = answer;
        }
        Emit(new BrowserEvent.AccessChanged(Descriptor.Id, status));
    }

    public void SimSetProfiles(IEnumerable<BrowserProfile> profiles)
    {
        lock (_lock) _profiles = profiles.ToList();
    }

    /// <summary>Make an operation fail until cleared with null.</summary>
    public void SimFail(Operation operation, DriverException? error)
    {
        lock (_lock)
        {
            if (error is null) _failures.Remove(operation);
            else _failures[operation] = error;
        }
    }

    /// <summary>Every call made through the driver interface so far.</summary>
    public IReadOnlyList<Call> Calls
    {
        get { lock (_lock) return _log.ToArray(); }
    }

    public void ResetCalls()
    {
        lock (_lock) _log.Clear();
    }

    /// <summary>The profile a window was opened with, if any.</summary>
    public string? ProfileOf(WindowRef window)
    {
        lock (_lock) return _windows.FirstOrDefault(w => w.Ref == window)?.Profile;
    }

    /// <summary>Current state without going through the access check, for assertions.</summary>
    public BrowserSnapshot State
    {
        get { lock (_lock) return SnapshotLocked(); }
    }

    // ---- Internals ----

    private BrowserSnapshot SnapshotLocked() =>
        !_installed || !_running
            ? BrowserSnapshot.NotRunning(Descriptor.Id)
            : new BrowserSnapshot(Descriptor.Id, true, _windows.Where(w => !w.IsPrivate).Select(w => w.Snapshot()).ToArray());

    private void CheckAccess()
    {
        switch (_access)
        {
            case AccessStatus.Granted: return;
            case AccessStatus.Denied: throw new DriverException(DriverErrorKind.AccessDenied);
            case AccessStatus.NotInstalled: throw new DriverException(DriverErrorKind.NotInstalled);
            default: throw new DriverException(DriverErrorKind.AccessNotDetermined);
        }
    }

    private void Check(Operation operation, bool needsRunning = true)
    {
        if (_failures.TryGetValue(operation, out var error)) throw error;
        if (!_installed) throw new DriverException(DriverErrorKind.NotInstalled);
        if (!_running)
        {
            if (needsRunning) throw new DriverException(DriverErrorKind.NotRunning);
            return;
        }
        CheckAccess();
    }

    private Win AddWindow(WindowKind kind, WindowFrame? frame, string? profile)
    {
        var window = new Win
        {
            Ref = new WindowRef(Descriptor.Id, $"w{_nextWindowNumber++}"),
            Kind = kind,
            Frame = frame ?? new WindowFrame(80, 60, 1280, 800),
            Profile = profile,
        };
        _windows.Add(window);
        return window;
    }

    private void BringToFront(Win window)
    {
        foreach (var w in _windows) w.IsFrontmost = ReferenceEquals(w, window);
    }

    private static void Deactivate(Win window)
    {
        for (var i = 0; i < window.Tabs.Count; i++)
            if (window.Tabs[i].IsActive) window.Tabs[i] = window.Tabs[i] with { IsActive = false };
    }

    private (Win Window, int Index)? Locate(TabRef tab)
    {
        if (tab.Browser != Descriptor.Id) return null;
        var window = _windows.FirstOrDefault(w => w.Ref.Id == tab.WindowId);
        if (window is null) return null;
        var index = window.Tabs.FindIndex(t => t.Ref == tab);
        return index < 0 ? null : (window, index);
    }

    private void RemoveTab(Win window, int index)
    {
        var wasActive = window.Tabs[index].IsActive;
        window.Tabs.RemoveAt(index);
        if (window.Tabs.Count == 0)
        {
            RemoveWindow(window);
            return;
        }
        for (var i = 0; i < window.Tabs.Count; i++)
            if (window.Tabs[i].Index != i) window.Tabs[i] = window.Tabs[i] with { Index = i };
        if (wasActive)
        {
            var next = Math.Min(index, window.Tabs.Count - 1);
            window.Tabs[next] = window.Tabs[next] with { IsActive = true };
        }
    }

    private void RemoveWindow(Win window)
    {
        var wasFront = window.IsFrontmost;
        _windows.Remove(window);
        if (wasFront && _windows.LastOrDefault(w => !w.IsPrivate) is { } last) last.IsFrontmost = true;
    }

    private void EmitSnapshot()
    {
        BrowserSnapshot snapshot;
        lock (_lock) snapshot = SnapshotLocked();
        Emit(new BrowserEvent.SnapshotChanged(snapshot));
    }

    private void Emit(BrowserEvent e)
    {
        Action<BrowserEvent>[] targets;
        lock (_lock) targets = _subscribers.Values.ToArray();
        foreach (var target in targets) target(e);
    }

    private static string TitleFor(Uri url) => string.IsNullOrEmpty(url.Host) ? url.AbsoluteUri : url.Host;

    private sealed class Subscription(Action dispose) : IDisposable
    {
        private Action? _dispose = dispose;
        public void Dispose() => Interlocked.Exchange(ref _dispose, null)?.Invoke();
    }
}
