using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Drivers;

namespace Lifeboat.App.Platform;

/// <summary>
/// Tells which browser a native window or an executable belongs to. The Chrome channels and
/// Chromium are all "chrome.exe", so the full path decides where it is known.
/// </summary>
public sealed class BrowserResolver(LifeboatSession session, Func<BrowserId, string?> executablePathOf)
{
    /// <summary>The class name every Chromium-family browser gives its top-level windows.</summary>
    public const string ChromiumWindowClassPrefix = "Chrome_WidgetWin_";

    /// <summary>The connected browser this executable is, or null.</summary>
    public BrowserId? ConnectedBrowserOf(string? executablePath)
    {
        if (string.IsNullOrEmpty(executablePath)) return null;
        foreach (var browser in session.ConnectedBrowsers)
            if (executablePathOf(browser) is { } path && string.Equals(path, executablePath, StringComparison.OrdinalIgnoreCase))
                return browser;
        // No full path to compare (a process Lifeboat may not look into): the name has to do.
        return executablePath.IndexOfAny(['\\', '/']) < 0 || session.ConnectedBrowsers.All(b => executablePathOf(b) is null)
            ? session.ConnectedBrowserByApplication(executablePath)
            : null;
    }

    /// <summary>True when a window is a browser window of this browser: its executable, a Chromium window class, visible and with a title.</summary>
    public bool IsWindowOf(NativeWindow window, BrowserId browser)
    {
        if (!window.ClassName.StartsWith(ChromiumWindowClassPrefix, StringComparison.Ordinal)) return false;
        if (executablePathOf(browser) is { } path) return string.Equals(path, window.ExecutablePath, StringComparison.OrdinalIgnoreCase);
        return session.Driver(browser) is { } driver &&
               string.Equals(driver.Descriptor.ApplicationId, window.ExecutableName, StringComparison.OrdinalIgnoreCase);
    }
}

/// <summary>Tells the session which browser is in front, so that "the current tab" is the one the user is looking at.</summary>
public sealed class ForegroundTracker : IDisposable
{
    private readonly LifeboatSession _session;
    private readonly IWindowEvents _events;
    private readonly IForegroundProbe _probe;
    private readonly BrowserResolver _resolver;

    public ForegroundTracker(LifeboatSession session, IWindowEvents events, IForegroundProbe probe, BrowserResolver resolver)
    {
        _session = session;
        _events = events;
        _probe = probe;
        _resolver = resolver;
        _events.Changed += OnChanged;
        Update();
    }

    /// <summary>The executable of the app in front at the last change, for the keyboard hook.</summary>
    public string? ForegroundExecutable { get; private set; }

    private void OnChanged(NativeWindowChange change, nint handle)
    {
        if (change == NativeWindowChange.Foreground) Update();
    }

    public void Update()
    {
        var app = _probe.Current();
        ForegroundExecutable = app?.ExecutablePath;
        _session.NoteFrontmostBrowser(_resolver.ConnectedBrowserOf(app?.ExecutablePath));
    }

    public void Dispose() => _events.Changed -= OnChanged;
}

/// <summary>
/// Keeps the docked sidebar on the edge of the browser window (F4 requirement 10). It follows the
/// browser's real top-level window through window events, so it works whether or not the extension
/// is paired. Frames are physical pixels.
/// </summary>
public sealed class DockFollower : IDisposable
{
    /// <summary>A browser window smaller than this is a popup or a mini window, not something to dock to.</summary>
    public const double MinTargetWidth = 400;
    public const double MinTargetHeight = 300;

    private readonly LifeboatSession _session;
    private readonly INativeWindows _windows;
    private readonly IWindowEvents _events;
    private readonly BrowserResolver _resolver;
    private readonly Func<double> _widthInDips;
    private readonly Func<nint, bool> _isExcluded;
    private WindowFrame? _frame;

    /// <param name="widthInDips">The sidebar's width in device-independent pixels; it is scaled for the monitor the browser is on.</param>
    /// <param name="isExcluded">Windows never docked to: Lifeboat's own, and mini windows.</param>
    public DockFollower(
        LifeboatSession session, INativeWindows windows, IWindowEvents events, BrowserResolver resolver, Func<double> widthInDips,
        Func<nint, bool>? isExcluded = null)
    {
        _session = session;
        _windows = windows;
        _events = events;
        _resolver = resolver;
        _widthInDips = widthInDips;
        _isExcluded = isExcluded ?? (_ => false);
        _events.Changed += OnWindowChanged;
    }

    /// <summary>The side from settings, or null while the sidebar floats.</summary>
    public DockSide? Side => SidebarDocking.SideOf(_session.Document.Settings.SidebarMode);

    /// <summary>The browser window the sidebar is docked to, or zero.</summary>
    public nint Target { get; private set; }

    /// <summary>Where the sidebar belongs. Null while it floats, and while there is no browser window to dock to (the sidebar then hides).</summary>
    public WindowFrame? Frame => _frame;

    /// <summary>Raised with the new frame whenever it changes.</summary>
    public event Action<WindowFrame?>? FrameChanged;

    private void OnWindowChanged(NativeWindowChange change, nint handle)
    {
        if (Side is null) return;
        // Only the target's own moves matter; anything else may change which window is the target.
        if (change == NativeWindowChange.Moved && handle != Target) return;
        Recompute();
    }

    /// <summary>Work out the target and the frame again: after a window event, a Space switch, a change of settings or of width.</summary>
    public void Recompute()
    {
        WindowFrame? next = null;
        nint target = 0;
        if (Side is { } side && ChooseTarget() is { } window)
        {
            target = window.Handle;
            var width = Math.Round(_widthInDips() * _windows.ScaleOf(window.Frame));
            next = SidebarDocking.Compute(window.Frame, side, width, _windows.WorkAreaOf(window.Frame));
        }
        Target = target;
        if (next == _frame) return;
        _frame = next;
        FrameChanged?.Invoke(next);
    }

    private NativeWindow? ChooseTarget()
    {
        var connected = _session.ConnectedBrowsers;
        if (connected.Count == 0) return null;
        var candidates = _windows.TopLevelWindows()
            .Where(w => w.IsVisible && !w.IsMinimized && w.Title.Length > 0 && w.Frame.Width >= MinTargetWidth && w.Frame.Height >= MinTargetHeight &&
                        !_isExcluded(w.Handle) && connected.Any(b => _resolver.IsWindowOf(w, b)))
            .ToList();
        if (candidates.Count == 0) return null;
        var foreground = _windows.ForegroundWindow;
        if (candidates.FirstOrDefault(w => w.Handle == foreground) is { } front) return front;
        if (candidates.FirstOrDefault(w => w.Handle == Target) is { } current) return current;
        if (_session.ActiveSpace is { } space && candidates.FirstOrDefault(w => _resolver.IsWindowOf(w, space.HomeBrowser)) is { } home) return home;
        return candidates[0];
    }

    public void Dispose() => _events.Changed -= OnWindowChanged;
}

/// <summary>Where a mini window goes when nobody said (F5).</summary>
public static class MiniWindowPlacement
{
    public const double DefaultWidth = 520;
    public const double DefaultHeight = 720;

    /// <summary>Centred on the work area, at the default size scaled for the monitor, never larger than the work area.</summary>
    public static WindowFrame Default(WindowFrame workArea, double scale)
    {
        var width = Math.Min(Math.Round(DefaultWidth * scale), workArea.Width);
        var height = Math.Min(Math.Round(DefaultHeight * scale), workArea.Height);
        return new WindowFrame(
            Math.Round(workArea.X + (workArea.Width - width) / 2), Math.Round(workArea.Y + (workArea.Height - height) / 2), width, height);
    }
}

/// <summary>A mini window found on screen.</summary>
public sealed record TrackedMiniWindow(nint Handle, BrowserId Browser, string Url, DateTimeOffset OpenedAt, DateTimeOffset LastUsed);

/// <summary>
/// The mini windows Lifeboat opened, as windows on screen (F5). A running browser ignores the size
/// on its command line, so each new one is found and sized here. A browser without the paired
/// extension reports nothing about its windows, so idle mini windows are closed from here too: the
/// archive entry is written first, and removed again if the window would not close.
/// </summary>
public sealed class NativeMiniWindows
{
    private readonly INativeWindows _windows;
    private readonly TimeProvider _clock;
    private readonly Lock _lock = new();
    private readonly List<TrackedMiniWindow> _tracked = [];
    private nint _foreground;

    public NativeMiniWindows(INativeWindows windows, TimeProvider? clock = null)
    {
        _windows = windows;
        _clock = clock ?? TimeProvider.System;
    }

    /// <summary>How long to keep looking for a mini window that was just asked for.</summary>
    public TimeSpan FindTimeout { get; init; } = TimeSpan.FromSeconds(6);
    public TimeSpan PollInterval { get; init; } = TimeSpan.FromMilliseconds(100);
    /// <summary>Waits between looks. Tests replace it.</summary>
    public Func<TimeSpan, CancellationToken, Task> Delay { get; init; } = Task.Delay;

    public IReadOnlyList<TrackedMiniWindow> Tracked
    {
        get { lock (_lock) return _tracked.ToArray(); }
    }

    public bool IsMiniWindow(nint handle)
    {
        lock (_lock) return _tracked.Any(t => t.Handle == handle);
    }

    /// <summary>The frame a new mini window gets when the request names none: centred on the monitor the pointer is on.</summary>
    public WindowFrame DefaultFrame()
    {
        var area = _windows.WorkAreaAtPointer();
        return MiniWindowPlacement.Default(area, _windows.ScaleOf(area));
    }

    /// <summary>The handles of a browser's windows now. Taken before a mini window is asked for, so the new one can be told apart.</summary>
    public IReadOnlySet<nint> Before(Func<NativeWindow, bool> isBrowserWindow) =>
        _windows.TopLevelWindows().Where(isBrowserWindow).Select(w => w.Handle).ToHashSet();

    /// <summary>
    /// Find the window that appeared since <paramref name="before"/>, give it its frame and keep
    /// track of it. Null when none appeared in time; the page is open all the same, at the size the
    /// browser chose.
    /// </summary>
    public async Task<TrackedMiniWindow?> AdoptNewAsync(
        BrowserId browser, string url, IReadOnlySet<nint> before, Func<NativeWindow, bool> isBrowserWindow, WindowFrame frame,
        CancellationToken cancellationToken = default)
    {
        var waited = TimeSpan.Zero;
        while (true)
        {
            var found = _windows.TopLevelWindows().FirstOrDefault(w =>
                isBrowserWindow(w) && w.IsVisible && !before.Contains(w.Handle) && w.Frame.Width > 0 && w.Frame.Height > 0 && !IsMiniWindow(w.Handle));
            if (found is not null)
            {
                _windows.SetFrame(found.Handle, frame);
                var now = _clock.GetUtcNow();
                var tracked = new TrackedMiniWindow(found.Handle, browser, url, now, now);
                lock (_lock) _tracked.Add(tracked);
                return tracked;
            }
            if (waited >= FindTimeout) return null;
            await Delay(PollInterval, cancellationToken).ConfigureAwait(false);
            waited += PollInterval;
        }
    }

    /// <summary>The foreground window changed. A mini window that was or is in front has just been used.</summary>
    public void NoteForeground(nint handle)
    {
        var now = _clock.GetUtcNow();
        lock (_lock)
        {
            for (var i = 0; i < _tracked.Count; i++)
                if (_tracked[i].Handle == handle || _tracked[i].Handle == _foreground)
                    _tracked[i] = _tracked[i] with { LastUsed = now };
            _foreground = handle;
        }
    }

    /// <summary>Forget windows the user has closed.</summary>
    public void Prune()
    {
        lock (_lock) _tracked.RemoveAll(t => _windows.Get(t.Handle) is null);
    }

    /// <summary>The newest tracked mini window of a browser that was opened with this address.</summary>
    public TrackedMiniWindow? Find(BrowserId browser, string url)
    {
        lock (_lock)
            return _tracked.Where(t => t.Browser == browser && Address.Same(t.Url, url)).OrderByDescending(t => t.OpenedAt).FirstOrDefault();
    }

    /// <summary>Close a tracked mini window and stop tracking it. False when it would not close.</summary>
    public bool Close(nint handle)
    {
        var closed = _windows.Get(handle) is null || _windows.Close(handle);
        if (closed)
            lock (_lock) _tracked.RemoveAll(t => t.Handle == handle);
        return closed;
    }

    /// <summary>
    /// Archive and close the mini windows not used for the idle period (F5 requirement 6) that the
    /// session cannot close itself, because their browser has no paired extension. Without the
    /// extension Lifeboat cannot read the page a mini window shows now, so the entry holds the
    /// address it was opened with.
    /// </summary>
    /// <returns>How many were closed.</returns>
    public int CloseIdle(LifeboatSession session)
    {
        Prune();
        var idle = TimeSpan.FromHours(session.Document.Settings.MiniWindowIdleHours);
        if (idle <= TimeSpan.Zero) return 0;
        var now = _clock.GetUtcNow();
        var seenBySession = session.MiniWindows.Where(m => m.Tab is not null).ToList();
        var closed = 0;
        foreach (var mini in Tracked)
        {
            if (now - mini.LastUsed < idle) continue;
            // The session sees this one through the extension and archives it with its real address.
            if (seenBySession.Any(m => m.Browser == mini.Browser && (Address.Same(m.Url, mini.Url) || Address.Same(m.CurrentUrl, mini.Url)))) continue;
            var title = _windows.Get(mini.Handle)?.Title;
            var entry = new ArchiveEntry
            {
                Id = LifeboatJson.NewId(), Title = string.IsNullOrWhiteSpace(title) ? mini.Url : title, Url = mini.Url, SpaceId = null,
                Browser = mini.Browser.Value, ClosedAt = LifeboatJson.Stamp(now), Reason = ArchiveReason.MiniWindow,
            };
            // Never lose a tab: the entry first, the close second, and the entry goes again if the close fails.
            session.Archive.Add(entry);
            if (Close(mini.Handle)) closed++;
            else session.Archive.Remove(entry.Id);
        }
        return closed;
    }
}

/// <summary>
/// A browser driver that also finds and sizes the mini windows it opens. Everything else passes
/// straight through to the driver underneath, including what a paired extension adds.
/// </summary>
public sealed class MiniWindowAwareDriver(IBrowserDriver inner, NativeMiniWindows minis, Func<NativeWindow, bool> isBrowserWindow)
    : IBrowserDriver, IExtensionFeatures
{
    private readonly IExtensionFeatures? _features = inner as IExtensionFeatures;

    public IBrowserDriver Inner => inner;
    public BrowserDescriptor Descriptor => inner.Descriptor;

    public Task<bool> IsInstalledAsync(CancellationToken cancellationToken = default) => inner.IsInstalledAsync(cancellationToken);
    public Task<bool> IsRunningAsync(CancellationToken cancellationToken = default) => inner.IsRunningAsync(cancellationToken);
    public Task<AccessStatus> GetAccessStatusAsync(CancellationToken cancellationToken = default) => inner.GetAccessStatusAsync(cancellationToken);
    public Task<AccessStatus> RequestAccessAsync(CancellationToken cancellationToken = default) => inner.RequestAccessAsync(cancellationToken);
    public Task<IReadOnlyList<BrowserProfile>> GetProfilesAsync(CancellationToken cancellationToken = default) => inner.GetProfilesAsync(cancellationToken);
    public Task<BrowserSnapshot> SnapshotAsync(CancellationToken cancellationToken = default) => inner.SnapshotAsync(cancellationToken);
    public Task LaunchAsync(CancellationToken cancellationToken = default) => inner.LaunchAsync(cancellationToken);

    public async Task<OpenResult> OpenAsync(OpenRequest request, CancellationToken cancellationToken = default)
    {
        if (request.EffectivePlacement is not OpenPlacement.MiniWindow mini) return await inner.OpenAsync(request, cancellationToken).ConfigureAwait(false);
        var frame = mini.Frame ?? minis.DefaultFrame();
        var before = minis.Before(isBrowserWindow);
        // The frame goes on the command line too: a browser that was not running honours it.
        var result = await inner.OpenAsync(request with { Placement = new OpenPlacement.MiniWindow(frame) }, cancellationToken).ConfigureAwait(false);
        await minis.AdoptNewAsync(Descriptor.Id, request.Url.ToString(), before, isBrowserWindow, frame, cancellationToken).ConfigureAwait(false);
        return result;
    }

    public Task FocusAsync(TabRef tab, CancellationToken cancellationToken = default) => inner.FocusAsync(tab, cancellationToken);
    public Task FocusAsync(WindowRef window, CancellationToken cancellationToken = default) => inner.FocusAsync(window, cancellationToken);
    public Task CloseAsync(TabRef tab, CancellationToken cancellationToken = default) => inner.CloseAsync(tab, cancellationToken);
    public Task CloseAsync(WindowRef window, CancellationToken cancellationToken = default) => inner.CloseAsync(window, cancellationToken);
    public Task NavigateAsync(TabRef tab, Uri url, CancellationToken cancellationToken = default) => inner.NavigateAsync(tab, url, cancellationToken);
    public Task SetFrameAsync(WindowFrame frame, WindowRef window, CancellationToken cancellationToken = default) => inner.SetFrameAsync(frame, window, cancellationToken);
    public IDisposable Subscribe(Action<BrowserEvent> handler) => inner.Subscribe(handler);

    // ---- What a paired extension adds, when the driver underneath has one ----

    private IExtensionFeatures Features =>
        _features ?? throw new DriverException(DriverErrorKind.AccessNotDetermined, "No extension is connected.");

    public bool IsExtensionConnected => _features?.IsExtensionConnected ?? false;
    public ExtensionCapabilities ExtensionCapabilities => _features?.ExtensionCapabilities ?? new ExtensionCapabilities();
    public IReadOnlyList<MediaPlayer> Players => _features?.Players ?? [];
    public IReadOnlyList<TabGroup> Groups => _features?.Groups ?? [];

    public event Action? FeaturesChanged
    {
        add { if (_features is not null) _features.FeaturesChanged += value; }
        remove { if (_features is not null) _features.FeaturesChanged -= value; }
    }

    public Task ActivateSpaceAsync(string spaceId, CancellationToken cancellationToken = default) => Features.ActivateSpaceAsync(spaceId, cancellationToken);
    public Task MoveTabAsync(TabRef tab, WindowRef? window, int index, string? spaceId, CancellationToken cancellationToken = default) =>
        Features.MoveTabAsync(tab, window, index, spaceId, cancellationToken);
    public Task ControlMediaAsync(TabRef tab, MediaAction action, CancellationToken cancellationToken = default) => Features.ControlMediaAsync(tab, action, cancellationToken);
    public Task OpenPeekAsync(TabRef tab, Uri url, CancellationToken cancellationToken = default) => Features.OpenPeekAsync(tab, url, cancellationToken);
    public Task CreateSplitAsync(TabRef tab, TabRef with, CancellationToken cancellationToken = default) => Features.CreateSplitAsync(tab, with, cancellationToken);
    public Task RemoveSplitAsync(TabRef tab, CancellationToken cancellationToken = default) => Features.RemoveSplitAsync(tab, cancellationToken);
    public Task SwapSplitAsync(TabRef tab, CancellationToken cancellationToken = default) => Features.SwapSplitAsync(tab, cancellationToken);
    public Task SetBoostEnabledAsync(string boostId, bool enabled, CancellationToken cancellationToken = default) => Features.SetBoostEnabledAsync(boostId, enabled, cancellationToken);
    public Task SetAllBoostsEnabledAsync(bool enabled, CancellationToken cancellationToken = default) => Features.SetAllBoostsEnabledAsync(enabled, cancellationToken);

    public Task<OpenResult> OpenAsync(OpenRequest request, string? spaceId, string? itemId, CancellationToken cancellationToken = default) =>
        request.EffectivePlacement is OpenPlacement.MiniWindow
            ? OpenAsync(request, cancellationToken)
            : Features.OpenAsync(request, spaceId, itemId, cancellationToken);
}

/// <summary>The colours a window is drawn with, as "#RRGGBB". Derived from the active Space's colour (F3).</summary>
/// <param name="UseSystemColors">True in a high-contrast theme: the views then use Windows' own colours and none of these.</param>
public sealed record ThemePalette(
    bool IsDark, bool UseSystemColors, string Accent, string OnAccent, string Surface, string SurfaceRaised, string Tint, string Text, string SubtleText,
    string Divider, string Hover, string Selected)
{
    public const string DefaultAccent = "#3B82F6";

    /// <summary>
    /// The palette for a Space colour. The tint is the Space colour laid thinly over the surface, so
    /// each Space is recognisable at a glance while text keeps its contrast (at least 4.5:1 against
    /// every background here, which the tests check for every palette colour).
    /// </summary>
    public static ThemePalette Create(string? spaceColor, bool isDark, bool isHighContrast)
    {
        var accent = Rgb.TryParse(spaceColor, out var parsed) ? parsed : Rgb.Parse(DefaultAccent);
        var surface = isDark ? new Rgb(0x1C, 0x1C, 0x1E) : new Rgb(0xF6, 0xF6, 0xF7);
        var raised = isDark ? new Rgb(0x2A, 0x2A, 0x2D) : new Rgb(0xFF, 0xFF, 0xFF);
        var text = isDark ? new Rgb(0xF2, 0xF2, 0xF3) : new Rgb(0x1B, 0x1B, 0x1F);
        var tint = Rgb.Mix(surface, accent, isDark ? 0.16 : 0.10);
        var subtle = Rgb.Mix(text, tint, 0.32);
        // Subtle text must still be readable on the tint; pull it towards the text colour until it is.
        for (var step = 0; step < 8 && Rgb.Contrast(subtle, tint) < 4.5; step++) subtle = Rgb.Mix(subtle, text, 0.25);
        var onAccent = Rgb.Contrast(new Rgb(0xFF, 0xFF, 0xFF), accent) >= Rgb.Contrast(new Rgb(0x10, 0x10, 0x12), accent)
            ? new Rgb(0xFF, 0xFF, 0xFF)
            : new Rgb(0x10, 0x10, 0x12);
        return new ThemePalette(
            isDark, isHighContrast, accent.ToString(), onAccent.ToString(), surface.ToString(), raised.ToString(), tint.ToString(), text.ToString(),
            subtle.ToString(), Rgb.Mix(tint, text, 0.14).ToString(), Rgb.Mix(tint, text, 0.07).ToString(), Rgb.Mix(tint, accent, isDark ? 0.30 : 0.22).ToString());
    }
}

/// <summary>An sRGB colour and the little arithmetic theming needs.</summary>
public readonly record struct Rgb(byte R, byte G, byte B)
{
    public static bool TryParse(string? text, out Rgb color)
    {
        color = default;
        if (text is not { Length: 7 } || text[0] != '#') return false;
        if (!byte.TryParse(text.AsSpan(1, 2), System.Globalization.NumberStyles.HexNumber, null, out var r) ||
            !byte.TryParse(text.AsSpan(3, 2), System.Globalization.NumberStyles.HexNumber, null, out var g) ||
            !byte.TryParse(text.AsSpan(5, 2), System.Globalization.NumberStyles.HexNumber, null, out var b)) return false;
        color = new Rgb(r, g, b);
        return true;
    }

    public static Rgb Parse(string text) => TryParse(text, out var color) ? color : throw new FormatException($"“{text}” is not #RRGGBB.");

    /// <summary>A mix of two colours: 0 is all <paramref name="a"/>, 1 is all <paramref name="b"/>.</summary>
    public static Rgb Mix(Rgb a, Rgb b, double amount)
    {
        amount = Math.Clamp(amount, 0, 1);
        return new Rgb(Channel(a.R, b.R), Channel(a.G, b.G), Channel(a.B, b.B));
        byte Channel(byte x, byte y) => (byte)Math.Round(x + (y - x) * amount);
    }

    /// <summary>Relative luminance, as WCAG 2 defines it.</summary>
    public double Luminance
    {
        get
        {
            return 0.2126 * Linear(R) + 0.7152 * Linear(G) + 0.0722 * Linear(B);
            static double Linear(byte channel)
            {
                var c = channel / 255.0;
                return c <= 0.03928 ? c / 12.92 : Math.Pow((c + 0.055) / 1.055, 2.4);
            }
        }
    }

    /// <summary>The WCAG contrast ratio of two colours, from 1 to 21.</summary>
    public static double Contrast(Rgb a, Rgb b)
    {
        var (light, dark) = a.Luminance >= b.Luminance ? (a.Luminance, b.Luminance) : (b.Luminance, a.Luminance);
        return (light + 0.05) / (dark + 0.05);
    }

    public override string ToString() => $"#{R:X2}{G:X2}{B:X2}";
}
