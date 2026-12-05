namespace Lifeboat.Drivers;

/// <summary>What the extension in one browser reported about itself when it said hello.</summary>
public sealed record ExtensionCapabilities(
    bool SidePanel = false,
    bool TabGroups = false,
    bool SplitView = false,
    bool UserScripts = false,
    bool TabsMove = false);

public enum MediaAction { Play, Pause, Toggle, Mute, Unmute, Next, Previous, PictureInPicture }

/// <summary>Something playing in a tab (E5).</summary>
public sealed record MediaPlayer(
    TabRef Tab,
    string Title,
    string? Artist,
    bool Playing,
    bool Muted,
    bool HasNext,
    bool HasPrevious,
    bool CanPictureInPicture,
    bool InPictureInPicture);

/// <summary>A bookmark or a visited page of the browser, as a paired extension reports it (X9 item 2).</summary>
/// <param name="LastVisited">When it was last visited, for a history entry.</param>
public sealed record BrowserPage(string Title, string Url, DateTimeOffset? LastVisited = null);

/// <summary>
/// The browser's own bookmarks and history, searched through a paired extension (X9 item 2).
/// Nothing is copied: each call asks the browser. Both throw <see cref="DriverException"/> with
/// <see cref="DriverErrorKind.Unsupported"/> until the user has turned the source on in the
/// extension (which is when the browser is asked for that access), and with
/// <see cref="DriverErrorKind.AccessNotDetermined"/> when no extension is connected.
/// </summary>
public interface IExtensionSources
{
    Task<IReadOnlyList<BrowserPage>> SearchBookmarksAsync(string query, int limit = 20, CancellationToken cancellationToken = default);
    Task<IReadOnlyList<BrowserPage>> SearchHistoryAsync(string query, int limit = 20, CancellationToken cancellationToken = default);
}

/// <summary>A tab group of the browser, as the extension reports it.</summary>
public sealed record TabGroup(string Id, WindowRef Window, string Title, string Color, bool Collapsed, string? SpaceId);

/// <summary>
/// What only a paired extension can see or do (E6 requirement 4): tab groups, playing tabs, Peek,
/// Split View and Boost switches. A driver that has a paired extension behind it also implements
/// this; the core asks <c>driver as IExtensionFeatures</c> and hides the controls otherwise
/// (constitution principle 5). Every method throws <see cref="DriverException"/> with
/// <see cref="DriverErrorKind.Unsupported"/> when the browser cannot do it, and with
/// <see cref="DriverErrorKind.AccessNotDetermined"/> when no extension is connected.
/// </summary>
public interface IExtensionFeatures
{
    /// <summary>True while a paired extension is connected.</summary>
    bool IsExtensionConnected { get; }
    ExtensionCapabilities ExtensionCapabilities { get; }
    IReadOnlyList<MediaPlayer> Players { get; }
    IReadOnlyList<TabGroup> Groups { get; }

    /// <summary>Raised when the players, the groups or the connection change. May be raised on any thread.</summary>
    event Action? FeaturesChanged;

    /// <summary>Show a Space the way the extension shows one: its tab groups expanded, the others collapsed.</summary>
    Task ActivateSpaceAsync(string spaceId, CancellationToken cancellationToken = default);
    /// <summary>Move a tab. A null window keeps it in its window; index -1 is the end.</summary>
    Task MoveTabAsync(TabRef tab, WindowRef? window, int index, string? spaceId, CancellationToken cancellationToken = default);
    Task ControlMediaAsync(TabRef tab, MediaAction action, CancellationToken cancellationToken = default);
    Task OpenPeekAsync(TabRef tab, Uri url, CancellationToken cancellationToken = default);
    Task CreateSplitAsync(TabRef tab, TabRef with, CancellationToken cancellationToken = default);
    Task RemoveSplitAsync(TabRef tab, CancellationToken cancellationToken = default);
    Task SwapSplitAsync(TabRef tab, CancellationToken cancellationToken = default);
    Task SetBoostEnabledAsync(string boostId, bool enabled, CancellationToken cancellationToken = default);
    Task SetAllBoostsEnabledAsync(bool enabled, CancellationToken cancellationToken = default);

    /// <summary>
    /// Open an address and tell the extension which Space and item the new tab belongs to, so both
    /// products agree from the first moment.
    /// </summary>
    Task<OpenResult> OpenAsync(OpenRequest request, string? spaceId, string? itemId, CancellationToken cancellationToken = default);
}
