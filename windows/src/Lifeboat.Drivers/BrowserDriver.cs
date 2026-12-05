using System.Text.Json;
using System.Text.Json.Serialization;

namespace Lifeboat.Drivers;

// The one interface through which Lifeboat reaches a browser (constitution principle 2).
// It mirrors apple/Packages/BrowserDrivers/Sources/BrowserDriverKit/BrowserDriver.swift member for
// member. Nothing here assumes Apple Events or Windows: a driver may be backed by a paired extension,
// by launch options alone, or by nothing at all (the fake driver).

/// <summary>Stable lowercase id of a browser, the same string the backup file stores.</summary>
[JsonConverter(typeof(BrowserIdJsonConverter))]
public readonly record struct BrowserId(string Value)
{
    public static readonly BrowserId Chrome = new("chrome");
    public static readonly BrowserId ChromeBeta = new("chrome-beta");
    public static readonly BrowserId ChromeDev = new("chrome-dev");
    public static readonly BrowserId ChromeCanary = new("chrome-canary");
    public static readonly BrowserId Chromium = new("chromium");
    public static readonly BrowserId Brave = new("brave");
    public static readonly BrowserId Edge = new("edge");
    public static readonly BrowserId Vivaldi = new("vivaldi");
    public static readonly BrowserId Opera = new("opera");
    public static readonly BrowserId Safari = new("safari");
    public static readonly BrowserId SafariTechnologyPreview = new("safari-technology-preview");

    /// <summary>Every id the shared schema names, in its order.</summary>
    public static IReadOnlyList<BrowserId> Known { get; } =
    [
        Chrome, ChromeBeta, ChromeDev, ChromeCanary, Chromium, Brave, Edge, Vivaldi, Opera, Safari,
        SafariTechnologyPreview,
    ];

    /// <summary>True for the two Safari ids. No product offers a Safari profile.</summary>
    public bool IsSafari => Value is "safari" or "safari-technology-preview";

    public static implicit operator BrowserId(string value) => new(value);
    public override string ToString() => Value ?? "";
}

public sealed class BrowserIdJsonConverter : JsonConverter<BrowserId>
{
    public override BrowserId Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        new(reader.GetString() ?? "");

    public override void Write(Utf8JsonWriter writer, BrowserId value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value.Value);
}

public enum BrowserFamily
{
    Chromium,
    Safari,
}

/// <summary>
/// What a browser can do through this driver. Features are hidden or labelled from these flags
/// (constitution principle 5); no caller tests a browser's name.
/// </summary>
/// <param name="Profiles">A link can be opened in a named profile.</param>
/// <param name="ChromelessMiniWindow">The mini window has no tab strip or address bar.</param>
/// <param name="LiveEvents">The driver pushes changes as they happen instead of being polled.</param>
/// <param name="MoveTabs">A tab can be moved to another position or window.</param>
public sealed record BrowserCapabilities(
    bool Profiles,
    bool ChromelessMiniWindow,
    bool LiveEvents = false,
    bool MoveTabs = false);

/// <param name="Id">The browser's stable id.</param>
/// <param name="DisplayName">The name the user sees, for example "Google Chrome".</param>
/// <param name="Family">Chromium or Safari.</param>
/// <param name="ApplicationId">
/// How the operating system names the app: the bundle identifier on macOS, the executable name
/// ("chrome.exe") on Windows. Empty for a fake.
/// </param>
/// <param name="DownloadUrl">Where a missing browser can be downloaded, for the one fixing action in setup.</param>
/// <param name="Capabilities">What this driver can do.</param>
public sealed record BrowserDescriptor(
    BrowserId Id,
    string DisplayName,
    BrowserFamily Family,
    string ApplicationId,
    Uri? DownloadUrl,
    BrowserCapabilities Capabilities);

/// <summary>A profile of a Chromium-family browser, read from the browser's own local profile list (read only).</summary>
/// <param name="Directory">Directory name, for example "Default" or "Profile 2". This is what <c>--profile-directory</c> takes.</param>
/// <param name="Name">The name the browser shows.</param>
public sealed record BrowserProfile(string Directory, string Name);

/// <param name="Browser">The browser the window belongs to.</param>
/// <param name="Id">Driver-defined, stable for the life of the window.</param>
public readonly record struct WindowRef(BrowserId Browser, string Id);

/// <param name="Browser">The browser the tab belongs to.</param>
/// <param name="WindowId">The id of the window holding the tab.</param>
/// <param name="Id">Driver-defined, stable for the life of the tab where the browser allows.</param>
public readonly record struct TabRef(BrowserId Browser, string WindowId, string Id)
{
    public WindowRef Window => new(Browser, WindowId);
}

/// <summary>Screen rectangle, origin at the top left of the main display, y growing downwards.</summary>
public readonly record struct WindowFrame(double X, double Y, double Width, double Height);

/// <summary>
/// What only a paired extension knows about a tab. Null on a driver that cannot know it. This is the
/// one addition to the Swift contract, made the way that contract allows: optional, with a default.
/// </summary>
public sealed record TabHints
{
    /// <summary>The Space the extension has the tab in, or null.</summary>
    public string? SpaceId { get; init; }
    /// <summary>The favorite or pinned item the extension linked the tab to, or null.</summary>
    public string? ItemId { get; init; }
    public DateTimeOffset? LastViewed { get; init; }
    public bool Pinned { get; init; }
    public bool Audible { get; init; }
    public bool Muted { get; init; }
    /// <summary>The browser's tab group, or -1.</summary>
    public int GroupId { get; init; } = -1;
    /// <summary>The tab this one shares a split view with, or null.</summary>
    public string? SplitWith { get; init; }
    /// <summary>A Boost is active on the tab's site.</summary>
    public bool Boosted { get; init; }
}

public sealed record TabSnapshot(
    TabRef Ref,
    int Index,
    string Title,
    string Url,
    bool IsActive,
    bool IsLoading = false,
    TabHints? Hints = null);

public enum WindowKind
{
    /// <summary>An ordinary browser window with a tab strip.</summary>
    Normal,
    /// <summary>A chromeless app-mode window (the Chromium mini window) or other popup.</summary>
    App,
}

public sealed record WindowSnapshot(
    WindowRef Ref,
    WindowKind Kind,
    IReadOnlyList<TabSnapshot> Tabs,
    WindowFrame? Frame = null,
    bool IsFrontmost = false,
    bool IsMinimized = false)
{
    public TabSnapshot? ActiveTab => Tabs.FirstOrDefault(t => t.IsActive);

    public bool Equals(WindowSnapshot? other) =>
        other is not null && Ref == other.Ref && Kind == other.Kind && Frame == other.Frame &&
        IsFrontmost == other.IsFrontmost && IsMinimized == other.IsMinimized && Tabs.SequenceEqual(other.Tabs);

    public override int GetHashCode() => HashCode.Combine(Ref, Kind, Tabs.Count, IsFrontmost);
}

/// <summary>
/// Everything a driver can see of one browser at one moment. Private and Incognito windows are never
/// included: a driver drops them before returning.
/// </summary>
public sealed record BrowserSnapshot(BrowserId Browser, bool IsRunning, IReadOnlyList<WindowSnapshot> Windows)
{
    public static BrowserSnapshot NotRunning(BrowserId browser) => new(browser, false, []);

    public IEnumerable<TabSnapshot> AllTabs => Windows.SelectMany(w => w.Tabs);
    public TabSnapshot? Tab(TabRef tab) => AllTabs.FirstOrDefault(t => t.Ref == tab);
    public WindowSnapshot? Window(WindowRef window) => Windows.FirstOrDefault(w => w.Ref == window);

    public bool Equals(BrowserSnapshot? other) =>
        other is not null && Browser == other.Browser && IsRunning == other.IsRunning &&
        Windows.SequenceEqual(other.Windows);

    public override int GetHashCode() => HashCode.Combine(Browser, IsRunning, Windows.Count);
}

public enum AccessStatus
{
    /// <summary>Lifeboat may see and control this browser's tabs.</summary>
    Granted,
    /// <summary>The user refused. Only the user can change it.</summary>
    Denied,
    /// <summary>Not asked yet, or the means of access (a paired extension) is not there yet.</summary>
    NotDetermined,
    /// <summary>The answer cannot be known until the browser runs.</summary>
    BrowserNotRunning,
    NotInstalled,
}

public enum DriverErrorKind
{
    NotInstalled,
    NotRunning,
    AccessDenied,
    AccessNotDetermined,
    TimedOut,
    TabNotFound,
    WindowNotFound,
    /// <summary>The browser cannot do this at all through this driver. The detail names the capability.</summary>
    Unsupported,
    Failed,
}

public sealed class DriverException(DriverErrorKind kind, string? detail = null)
    : Exception(detail is null ? kind.ToString() : $"{kind}: {detail}")
{
    public DriverErrorKind Kind { get; } = kind;
    public string? Detail { get; } = detail;
}

public abstract record OpenPlacement
{
    private OpenPlacement() { }

    /// <summary>
    /// A new tab in the given window, or in the browser's frontmost ordinary window when null.
    /// If the browser has no ordinary window, one is created.
    /// </summary>
    public sealed record Tab(WindowRef? In = null) : OpenPlacement;

    /// <summary>A new ordinary window.</summary>
    public sealed record NewWindow : OpenPlacement;

    /// <summary>The mini window: chromeless where the browser allows, otherwise a small ordinary window.</summary>
    public sealed record MiniWindow(WindowFrame? Frame = null) : OpenPlacement;
}

/// <param name="Url">The address to open.</param>
/// <param name="Profile">Profile directory. Ignored, never an error, where the browser has no profiles.</param>
/// <param name="Placement">Where the page goes. Null means a new tab in the frontmost ordinary window.</param>
/// <param name="Activate">Bring the browser and the new tab to the front.</param>
public sealed record OpenRequest(Uri Url, string? Profile = null, OpenPlacement? Placement = null, bool Activate = true)
{
    public OpenPlacement EffectivePlacement => Placement ?? new OpenPlacement.Tab();
}

/// <param name="Tab">The new tab, when the driver could identify it. Null when it could not (the browser was still starting, or nothing reports tabs).</param>
/// <param name="Window">The window the tab is in, when known.</param>
public sealed record OpenResult(TabRef? Tab, WindowRef? Window);

public abstract record BrowserEvent
{
    private BrowserEvent() { }

    /// <summary>The browser's windows or tabs changed. Carries the full new state.</summary>
    public sealed record SnapshotChanged(BrowserSnapshot Snapshot) : BrowserEvent;
    public sealed record Launched(BrowserId Browser) : BrowserEvent;
    public sealed record Quit(BrowserId Browser) : BrowserEvent;
    public sealed record AccessChanged(BrowserId Browser, AccessStatus Status) : BrowserEvent;
}

public interface IBrowserDriver
{
    BrowserDescriptor Descriptor { get; }

    /// <summary>Whether the browser is on this device. Cheap; may touch the disk, never the browser.</summary>
    Task<bool> IsInstalledAsync(CancellationToken cancellationToken = default);
    Task<bool> IsRunningAsync(CancellationToken cancellationToken = default);

    /// <summary>Current access without showing any prompt.</summary>
    Task<AccessStatus> GetAccessStatusAsync(CancellationToken cancellationToken = default);

    /// <summary>
    /// Ask for access. May show a consent prompt once. The caller has already shown its one-sentence
    /// explanation (constitution principle 7).
    /// </summary>
    Task<AccessStatus> RequestAccessAsync(CancellationToken cancellationToken = default);

    /// <summary>The browser's profiles, by the names the browser shows. Empty where there are none to offer.</summary>
    Task<IReadOnlyList<BrowserProfile>> GetProfilesAsync(CancellationToken cancellationToken = default);

    /// <summary>All ordinary windows and their tabs. Returns a not-running snapshot rather than starting the browser.</summary>
    Task<BrowserSnapshot> SnapshotAsync(CancellationToken cancellationToken = default);

    /// <summary>Start the browser if it is not running.</summary>
    Task LaunchAsync(CancellationToken cancellationToken = default);

    /// <summary>Open an address. Starts the browser if needed.</summary>
    Task<OpenResult> OpenAsync(OpenRequest request, CancellationToken cancellationToken = default);

    Task FocusAsync(TabRef tab, CancellationToken cancellationToken = default);
    Task FocusAsync(WindowRef window, CancellationToken cancellationToken = default);
    Task CloseAsync(TabRef tab, CancellationToken cancellationToken = default);
    Task CloseAsync(WindowRef window, CancellationToken cancellationToken = default);

    /// <summary>Load another address in an existing tab (the "return to pinned address" control).</summary>
    Task NavigateAsync(TabRef tab, Uri url, CancellationToken cancellationToken = default);
    Task SetFrameAsync(WindowFrame frame, WindowRef window, CancellationToken cancellationToken = default);

    /// <summary>
    /// Change events. The handler is called on whatever thread the change was noticed on, and must not
    /// block. Dispose the returned value to stop. Each call is an independent subscription.
    /// </summary>
    IDisposable Subscribe(Action<BrowserEvent> handler);
}

public static class BrowserDriverExtensions
{
    public static BrowserId Id(this IBrowserDriver driver) => driver.Descriptor.Id;
    public static BrowserCapabilities Capabilities(this IBrowserDriver driver) => driver.Descriptor.Capabilities;
}

/// <summary>
/// The part of a browser that works with no access to its tabs: is it installed, which profiles has
/// it, start it, open an address in it. On Windows this is done with launch options
/// (Lifeboat.Launch); a paired extension adds everything else.
/// </summary>
public interface IBrowserLauncher
{
    BrowserDescriptor Descriptor { get; }
    Task<bool> IsInstalledAsync(CancellationToken cancellationToken = default);
    Task<bool> IsRunningAsync(CancellationToken cancellationToken = default);
    Task<IReadOnlyList<BrowserProfile>> GetProfilesAsync(CancellationToken cancellationToken = default);
    Task LaunchAsync(CancellationToken cancellationToken = default);

    /// <summary>Open an address through launch options. A window reference in the placement is ignored.</summary>
    Task OpenAsync(OpenRequest request, CancellationToken cancellationToken = default);
}
