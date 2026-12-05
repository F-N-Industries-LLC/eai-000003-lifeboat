using System.Text.Json.Serialization;
using Lifeboat.Core.Model;
using Lifeboat.Core.Routing;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Session;

/// <summary>A tab that is open in a browser right now, with what Lifeboat knows about it (data model: "Live tab").</summary>
public sealed record LiveTab
{
    public required TabRef Ref { get; init; }
    public BrowserId Browser => Ref.Browser;
    public WindowRef Window => Ref.Window;
    public required string Title { get; init; }
    public required string Url { get; init; }
    /// <summary>Position in its window, from 0.</summary>
    public int Index { get; init; }
    /// <summary>True for the tab showing in its window.</summary>
    public bool IsActive { get; init; }
    public bool IsLoading { get; init; }
    /// <summary>True when the tab's window is its browser's frontmost one.</summary>
    public bool InFrontmostWindow { get; init; }
    /// <summary>The Space the tab belongs to. Null while there are no Spaces, and for a mini window.</summary>
    public string? SpaceId { get; init; }
    /// <summary>The favorite or pinned item this tab is the tab of, or null for an ordinary open tab.</summary>
    public string? ItemId { get; init; }
    public required DateTimeOffset LastViewed { get; init; }
    public required DateTimeOffset FirstSeen { get; init; }
    /// <summary>True for the tab of a mini window. It belongs to no Space.</summary>
    public bool IsMiniWindow { get; init; }
    /// <summary>What a paired extension added, or null.</summary>
    public TabHints? Hints { get; init; }
    /// <summary>False for a tab Lifeboat has just opened that no snapshot has shown yet.</summary>
    internal bool Seen { get; init; } = true;
}

/// <summary>A tab that was open when its browser quit. It is reopened when the user enters its Space (F3 requirement 7).</summary>
public sealed class DormantTab
{
    [JsonPropertyName("browser")] public string Browser { get; set; } = "";
    [JsonPropertyName("windowId")] public string? WindowId { get; set; }
    [JsonPropertyName("tabId")] public string? TabId { get; set; }
    [JsonPropertyName("title")] public string Title { get; set; } = "";
    [JsonPropertyName("url")] public string Url { get; set; } = "";
    [JsonPropertyName("spaceId")] public string? SpaceId { get; set; }
    [JsonPropertyName("itemId")] public string? ItemId { get; set; }
    [JsonPropertyName("lastViewed")] public DateTimeOffset LastViewed { get; set; }
    [JsonPropertyName("mini")] public bool IsMiniWindow { get; set; }
    /// <summary>True for a tab that was open when Lifeboat itself last stopped, as opposed to when its browser quit.</summary>
    [JsonPropertyName("fromLastRun")] public bool FromLastRun { get; set; }
}

public sealed class WindowAssignment
{
    [JsonPropertyName("browser")] public string Browser { get; set; } = "";
    [JsonPropertyName("windowId")] public string WindowId { get; set; } = "";
    [JsonPropertyName("spaceId")] public string? SpaceId { get; set; }
    /// <summary>The profile Lifeboat opened the window with, when it opened it.</summary>
    [JsonPropertyName("profile")] public string? Profile { get; set; }
    [JsonPropertyName("openedByLifeboat")] public bool OpenedByLifeboat { get; set; }
}

/// <summary>
/// What this device remembers that is not part of the shared data file: which tab belongs where,
/// the active Space, and whether setup has run. Stored beside the document as device.json.
/// </summary>
public sealed class DeviceState
{
    public const string FileName = "device.json";

    [JsonPropertyName("setupCompleted")] public bool SetupCompleted { get; set; }
    [JsonPropertyName("startAtLoginOffered")] public bool StartAtLoginOffered { get; set; }
    [JsonPropertyName("activeSpaceId")] public string? ActiveSpaceId { get; set; }
    [JsonPropertyName("tabs")] public List<DormantTab> Tabs { get; set; } = [];
    [JsonPropertyName("dormant")] public List<DormantTab> Dormant { get; set; } = [];
    [JsonPropertyName("windows")] public List<WindowAssignment> Windows { get; set; } = [];
    /// <summary>The first-run guide: what is ticked, and whether it was dismissed (X9 item 7).</summary>
    [JsonPropertyName("guide")] public GuideState? Guide { get; set; }
}

/// <summary>A mini window Lifeboat opened (F5).</summary>
public sealed record MiniWindow
{
    public required string Id { get; init; }
    public required BrowserId Browser { get; init; }
    /// <summary>The address it was opened with.</summary>
    public required string Url { get; init; }
    /// <summary>Its tab, once the browser reported it. Null when nothing reports this browser's tabs.</summary>
    public TabRef? Tab { get; init; }
    public required DateTimeOffset OpenedAt { get; init; }
    /// <summary>When the user last had it in front.</summary>
    public required DateTimeOffset LastUsed { get; init; }
    /// <summary>The page it shows now, when known.</summary>
    public string? CurrentUrl { get; init; }
    public string? Title { get; init; }
    /// <summary>False when the browser cannot be asked to close it (no paired extension): it then stays until the user closes it.</summary>
    public bool CanBeClosed => Tab is not null;
}

// ---- Connections (F1) ----

public enum ConnectionStatus
{
    /// <summary>Lifeboat sees this browser's tabs.</summary>
    Connected,
    /// <summary>The user has not connected this browser, or disconnected it.</summary>
    NotConnected,
    NotInstalled,
    /// <summary>Connected, but the browser is not running. Lifeboat reconnects when the user opens it.</summary>
    NotRunning,
    /// <summary>Lifeboat has not been given access to the browser's tabs yet.</summary>
    AccessNeeded,
    /// <summary>The user refused access.</summary>
    AccessRefused,
}

public enum FixKind
{
    None,
    /// <summary>Open the browser's download page in a browser the user already has.</summary>
    DownloadBrowser,
    /// <summary>Connect the browser (settings or setup).</summary>
    ConnectBrowser,
    /// <summary>Install the Lifeboat extension in the browser.</summary>
    InstallExtension,
    /// <summary>Ask again for the pairing that was declined.</summary>
    PairAgain,
    /// <summary>Open the system's settings pane where access is granted.</summary>
    OpenSystemSettings,
    /// <summary>Choose another home browser for the Space.</summary>
    PickAnotherBrowser,
}

/// <summary>The one action that fixes a problem (F1 requirement 5). The shell carries it out through <c>LifeboatSession.RunFixAsync</c>.</summary>
/// <param name="Kind">What to do.</param>
/// <param name="Label">What the button says.</param>
/// <param name="Browser">The browser concerned, when there is one.</param>
/// <param name="Url">The page to open, for a download or an extension listing.</param>
/// <param name="SpaceId">The Space concerned, for <see cref="FixKind.PickAnotherBrowser"/>.</param>
public sealed record FixAction(FixKind Kind, string Label, BrowserId? Browser = null, Uri? Url = null, string? SpaceId = null);

/// <summary>How one browser stands with Lifeboat: at most one message and one fixing action.</summary>
public sealed record BrowserConnection(
    BrowserDescriptor Descriptor,
    bool IsChosen,
    ConnectionStatus Status,
    string? Message,
    FixAction? Fix,
    IReadOnlyList<BrowserProfile> Profiles)
{
    public BrowserId Browser => Descriptor.Id;
    public bool HasProblem => Message is not null && Status is not (ConnectionStatus.Connected or ConnectionStatus.NotRunning);
}

/// <summary>Turns a driver's access status into words and one fixing action. Each platform has its own.</summary>
public interface IConnectionGuide
{
    (string Message, FixAction? Fix) Explain(BrowserDescriptor browser, ConnectionStatus status);

    /// <summary>The one sentence shown before access is asked for (constitution principle 7).</summary>
    string AccessReason(BrowserDescriptor browser);

    /// <summary>What to call a browser this device has no driver for ("Safari").</summary>
    string DisplayName(string browserId);
}

/// <summary>
/// The Windows wording. There is no system consent prompt on Windows: Lifeboat sees a browser's
/// tabs through its paired extension, and opens links without it.
/// </summary>
/// <param name="extensionListing">Where the extension is installed from, per browser. Null when there is no listing yet.</param>
public sealed class WindowsConnectionGuide(Func<BrowserId, Uri?>? extensionListing = null) : IConnectionGuide
{
    public (string Message, FixAction? Fix) Explain(BrowserDescriptor browser, ConnectionStatus status)
    {
        var name = browser.DisplayName;
        return status switch
        {
            ConnectionStatus.NotInstalled => ($"{name} is not installed on this PC.",
                new FixAction(FixKind.DownloadBrowser, $"Download {name}", browser.Id, browser.DownloadUrl)),
            ConnectionStatus.NotRunning => ($"{name} is not running. Lifeboat reconnects by itself when you open it.", null),
            ConnectionStatus.AccessNeeded => (
                $"Lifeboat can open links in {name}, but it cannot see {name}'s tabs until the Lifeboat extension is installed there.",
                new FixAction(FixKind.InstallExtension, $"Install the extension in {name}", browser.Id, extensionListing?.Invoke(browser.Id))),
            ConnectionStatus.AccessRefused => (
                $"Pairing with the Lifeboat extension in {name} was declined, so Lifeboat cannot see {name}'s tabs.",
                new FixAction(FixKind.PairAgain, $"Pair with {name}", browser.Id)),
            ConnectionStatus.NotConnected => ($"{name} is not connected.",
                new FixAction(FixKind.ConnectBrowser, $"Connect {name}", browser.Id)),
            _ => ("", null),
        };
    }

    public string AccessReason(BrowserDescriptor browser) =>
        $"Lifeboat pairs with its extension in {browser.DisplayName} so that it can show and switch that browser's tabs.";

    public string DisplayName(string browserId) => BrowserNames.DisplayName(browserId);
}

public static class BrowserNames
{
    /// <summary>The usual name of a browser id, or the id itself when it is not one the schema names.</summary>
    public static string DisplayName(string browserId) => browserId switch
    {
        "chrome" => "Google Chrome",
        "chrome-beta" => "Google Chrome Beta",
        "chrome-dev" => "Google Chrome Dev",
        "chrome-canary" => "Google Chrome Canary",
        "chromium" => "Chromium",
        "brave" => "Brave",
        "edge" => "Microsoft Edge",
        "vivaldi" => "Vivaldi",
        "opera" => "Opera",
        "safari" => "Safari",
        "safari-technology-preview" => "Safari Technology Preview",
        _ => browserId,
    };
}

// ---- Outcomes ----

public enum LifeboatError
{
    /// <summary>No browser is connected or installed, so nothing can be opened.</summary>
    NoBrowser,
    /// <summary>The Space's home browser is not on this device. The user picks another.</summary>
    BrowserNotInstalled,
    NotFound,
    /// <summary>The feature is switched off in settings.</summary>
    ModuleOff,
    InvalidAddress,
}

public sealed class LifeboatException(LifeboatError error, string message, FixAction? fix = null) : Exception(message)
{
    public LifeboatError Error { get; } = error;
    /// <summary>The one action that fixes it, when there is one.</summary>
    public FixAction? Fix { get; } = fix;
}

public enum LinkPlace { Space, Browser, Profile, MiniWindow }

/// <summary>Where a link ended up.</summary>
/// <param name="Decision">What routing decided.</param>
/// <param name="Place">Where it was actually opened.</param>
/// <param name="SpaceId">The Space that gained a tab, or null.</param>
/// <param name="Browser">The browser it was opened in.</param>
/// <param name="Tab">The new tab, when the browser reported it.</param>
/// <param name="Note">Set when the decision could not be honoured as it stood, saying what was done instead.</param>
public sealed record LinkOutcome(RouteDecision Decision, LinkPlace Place, string? SpaceId, BrowserId Browser, TabRef? Tab, string? Note = null);

/// <summary>What the routing test field shows for a pasted address (F6 requirement 6).</summary>
/// <param name="Decision">The rule that would trigger, or the fallback.</param>
/// <param name="Rule">The rule, or null for the fallback.</param>
/// <param name="Description">In words: "Rule 2: opens in Work" or "No rule matches: opens in the mini window".</param>
public sealed record RouteTest(RouteDecision Decision, Rule? Rule, string Description);
