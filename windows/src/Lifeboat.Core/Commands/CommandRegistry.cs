using Lifeboat.Core.Model;
using Lifeboat.Core.Session;
using Lifeboat.Core.Sidebar;
using Lifeboat.Drivers;

namespace Lifeboat.Core.Commands;

/// <summary>Ids of the commands. They are also the keys under <c>settings.shortcuts</c>, shared with the other products.</summary>
public static class CommandIds
{
    // The ids are fixed by shared/schema/commands.json for all three products. One id here is not in
    // that list: SpaceSwitch, which exists only as a row of the command bar ("Switch to Space: Work"),
    // takes the Space as its argument, and can never be given a shortcut, so it is never a key in the file.
    public const string CommandBarOpen = "commandBar.open";
    public const string SidebarToggle = "sidebar.toggle";
    public const string SidebarClear = "sidebar.clear";
    public const string SidebarNewFolder = "sidebar.newFolder";
    public const string SidebarDockLeft = "sidebar.dockLeft";
    public const string SidebarDockRight = "sidebar.dockRight";
    public const string SidebarFloat = "sidebar.float";
    public const string SpaceNew = "space.new";
    public const string SpaceEdit = "space.edit";
    public const string SpaceDelete = "space.delete";
    public const string SpaceNext = "space.next";
    public const string SpacePrevious = "space.previous";
    /// <summary>Takes a Space id as its argument; listed in the command bar once per Space. Not rebindable and not in the shared list.</summary>
    public const string SpaceSwitch = "space.switch";
    public static string SpaceSwitchNumber(int number) => $"space.switch{number}";
    public const string TabPin = "tab.pin";
    public const string TabUnpin = "tab.unpin";
    public const string TabAddToFavorites = "tab.addToFavorites";
    public const string TabClose = "tab.close";
    /// <summary>With a Space id as its argument it moves the tab there; without one it asks which Space.</summary>
    public const string TabMoveToSpace = "tab.moveToSpace";
    public const string TabReturnToPinnedAddress = "tab.returnToPinnedAddress";
    public const string TabCopyUrl = "tab.copyUrl";
    public const string TabCopyMarkdownLink = "tab.copyMarkdownLink";
    public const string TabSwitchToPrevious = "tab.switchToPrevious";
    public const string MiniWindowNew = "miniWindow.new";
    public const string MiniWindowOpenInSpace = "miniWindow.openInSpace";
    public const string ArchiveOpen = "archive.open";
    public const string ArchiveRunCheck = "archive.runCheck";
    public const string ArchiveClear = "archive.clear";
    public const string RoutingOpen = "routing.open";
    public const string SettingsOpen = "settings.open";
    public const string ShortcutsOpen = "shortcuts.open";
    public const string BrowsersOpen = "browsers.open";
    public const string BrowserMakeDefault = "browser.makeDefault";
    public const string PairingOpen = "pairing.open";
    public const string EditUndo = "edit.undo";
    public const string BackupExport = "backup.export";
    public const string BackupImport = "backup.import";
    public const string ArcImportStart = "arcImport.start";
    public const string SplitWith = "split.with";
    public const string SplitRemove = "split.remove";
    public const string SplitSwap = "split.swap";
    public const string BoostsDisableAll = "boosts.disableAll";
    public const string BoostsEnableAll = "boosts.enableAll";
    public const string MediaPlayPause = "media.playPause";
    public const string MediaNext = "media.next";
    public const string MediaPrevious = "media.previous";
    public const string MediaMute = "media.mute";
    public const string MediaJump = "media.jump";
    public const string MediaPictureInPicture = "media.pictureInPicture";
    // Build document section X.
    public const string SidebarToggleCompact = "sidebar.toggleCompact";
    public const string SidebarSelectAll = "sidebar.selectAll";
    public const string TabTogglePin = "tab.togglePin";
    public const string TabNextInSpace = "tab.nextInSpace";
    public const string TabPreviousInSpace = "tab.previousInSpace";
    public const string TabShowRecent = "tab.showRecent";
    public const string TabOpenInBrowser = "tab.openInBrowser";
    public const string ImportBookmarks = "import.bookmarks";
    public const string HelpGuide = "help.guide";
    public const string HelpRevealLog = "help.revealLog";
}

/// <summary>What a command needs from a paired extension before it can run at all.</summary>
public enum ExtensionNeed
{
    None,
    /// <summary>A paired extension whose browser has its own Split View.</summary>
    SplitView,
    /// <summary>A paired extension, which is what sees what is playing.</summary>
    Media,
}

/// <summary>A page of settings a command can open directly.</summary>
public enum SettingsSection
{
    Browsers,
    Shortcuts,
    Routing,
    Pairing,
}

/// <summary>One command of the app (F7 requirement 5, constitution principle 10: every action is a command with a rebindable shortcut).</summary>
/// <param name="Id">Stable id, also the key under <c>settings.shortcuts</c>.</param>
/// <param name="Title">What the command bar and settings show.</param>
/// <param name="Category">The heading it is listed under in settings.</param>
/// <param name="DefaultShortcut">The Windows default in stored form, or null for none.</param>
/// <param name="Module">The feature it belongs to; switching the feature off hides it. Null: always there.</param>
/// <param name="Keywords">Extra words the command bar matches on.</param>
/// <param name="HiddenInCommandBar">True for commands that only make sense as a key press.</param>
/// <param name="PerSpace">True when the command bar lists it once per Space, with the Space as its argument.</param>
/// <param name="Bindable">False for a command that only exists with an argument, so no key can run it. It is in no shortcut table and never stored.</param>
/// <param name="Needs">What a paired extension must offer for the command to exist (constitution principle 5: hidden where it cannot work).</param>
/// <param name="Aliases">Other whole names the command answers to. Typing one exactly, like the title, runs it on Return (X6).</param>
public sealed record CommandDescriptor(
    string Id, string Title, string Category, string? DefaultShortcut = null, string? Module = null, string Keywords = "",
    bool HiddenInCommandBar = false, bool PerSpace = false, bool Bindable = true, ExtensionNeed Needs = ExtensionNeed.None,
    IReadOnlyList<string>? Aliases = null)
{
    /// <summary>True when the text is this command's whole name: its title or one of its aliases, ignoring case and outer spaces.</summary>
    public bool IsNamedExactly(string text)
    {
        var typed = text.Trim();
        if (typed.Length == 0) return false;
        if (string.Equals(typed, Title, StringComparison.OrdinalIgnoreCase)) return true;
        return Aliases is not null && Aliases.Any(a => string.Equals(typed, a, StringComparison.OrdinalIgnoreCase));
    }
}

/// <summary>A command as the command bar offers it right now: a per-Space command appears once per Space, with the Space as its argument.</summary>
public sealed record CommandAction(CommandDescriptor Command, string Title, string? Argument, Shortcut? Shortcut)
{
    public string Id => Command.Id;
}

/// <summary>
/// What the commands need from the shell: the windows and prompts only the UI can show, and the
/// clipboard. The WPF shell implements it; tests use a recording one. Methods are called on whatever
/// thread ran the command, so the shell marshals to its UI thread.
/// </summary>
public interface ILifeboatShell
{
    /// <summary>Show the centred search panel over whatever app is in front.</summary>
    void ShowCommandBar();
    void ToggleSidebar();
    void ShowArchive();
    void ShowSettings();
    /// <summary>Show settings at one page: link routing, shortcuts, browser connections or pairing.</summary>
    void ShowSettingsSection(SettingsSection section);
    /// <summary>Ask for a name (and a home browser), then call <c>LifeboatSession.CreateSpace</c>.</summary>
    void PromptNewSpace();
    /// <summary>Show the editor of a Space: name, colour, icon, home browser, profile, archive period.</summary>
    void PromptEditSpace(string spaceId);
    /// <summary>Let the user pick the Space a tab moves to, then call <c>MoveTabToSpaceAsync</c>.</summary>
    void PromptSpaceForTab(TabRef tab);
    /// <summary>Let the user pick the tab to show beside this one, then call <c>IExtensionFeatures.CreateSplitAsync</c>.</summary>
    void PromptTabForSplit(TabRef tab);
    /// <summary>Ask before clearing the archive (F8 requirement 9), then call <c>ClearArchive</c>.</summary>
    void PromptClearArchive();
    /// <summary>Register Lifeboat as a browser and take the user to where the system lets them choose it as the default.</summary>
    void MakeDefaultBrowser();
    /// <summary>Ask for a name, then <c>ItemEditing.CreateFolder</c> in that Space.</summary>
    void PromptNewFolder(string spaceId);
    /// <summary>Show the empty mini window: Lifeboat's own small panel with a search field (F5 requirement 5).</summary>
    void ShowMiniWindowSearch();
    /// <summary>Let the user pick the Space a mini window's page goes to, then call <c>SendMiniWindowToSpaceAsync</c>.</summary>
    void PromptSpaceForMiniWindow(string miniWindowId);
    void StartArcImport();
    void PromptExportBackup();
    void PromptImportBackup();
    void SetClipboardText(string text);
    /// <summary>Select every open tab of the Space the sidebar shows (X9 item 3).</summary>
    void SelectAllOpenTabs();
    /// <summary>Show the recent-tab picker, or step it on when it is showing (X9 item 1).</summary>
    void ShowRecentTabs();
    /// <summary>Let the user pick where to open an address: the mini window, a browser, a profile (X3).</summary>
    void PromptOpenWith(string url, string title);
    /// <summary>Ask for a bookmarks file and a Space, then show the import preview (X2).</summary>
    void StartBookmarksImport();
    /// <summary>Show the getting-started guide in the sidebar (X9 item 7).</summary>
    void ShowGuide();
    /// <summary>Show the diagnostics log file in the file manager (X9 item 8).</summary>
    void RevealDiagnosticsLog();
    /// <summary>Say how many tabs Clear will archive and ask before acting, then call <c>ClearAsync</c> (X9 item 4).</summary>
    void PromptClear(string spaceId, int count);
    /// <summary>Say one thing to the user, with the one action that fixes it when there is one.</summary>
    void Notify(string message, FixAction? fix = null);
}

/// <summary>
/// Every command of the app in one place. The command bar lists it under "Actions", settings lists
/// it with its shortcut, and the shell's hotkeys run it.
/// </summary>
public sealed class CommandRegistry
{
    private readonly LifeboatSession _session;
    private readonly ILifeboatShell _shell;

    public CommandRegistry(LifeboatSession session, ILifeboatShell shell)
    {
        _session = session;
        _shell = shell;
    }

    /// <summary>The catalogue, in the order settings shows it.</summary>
    public static IReadOnlyList<CommandDescriptor> Catalog { get; } = BuildCatalog();

    private static IReadOnlyList<CommandDescriptor> BuildCatalog()
    {
        var commands = new List<CommandDescriptor>
        {
            new(CommandIds.CommandBarOpen, "Open the command bar", "Command bar", "Ctrl+Alt+Space", Modules.CommandBar, "search find", HiddenInCommandBar: true),
            new(CommandIds.SidebarToggle, "Show or hide the sidebar", "Sidebar", "Ctrl+Alt+S", Modules.Sidebar, "side panel"),
            new(CommandIds.SidebarClear, "Clear open tabs", "Sidebar", "Ctrl+Alt+X", Modules.Sidebar, "archive close tidy"),
            new(CommandIds.SidebarNewFolder, "New folder", "Sidebar", null, Modules.Sidebar, "create add"),
            new(CommandIds.SidebarDockLeft, "Dock the sidebar to the left", "Sidebar", null, Modules.Sidebar, "attach edge browser"),
            new(CommandIds.SidebarDockRight, "Dock the sidebar to the right", "Sidebar", null, Modules.Sidebar, "attach edge browser"),
            new(CommandIds.SidebarFloat, "Float the sidebar", "Sidebar", null, Modules.Sidebar, "detach undock window"),
            new(CommandIds.SpaceNew, "New Space", "Spaces", null, Modules.Spaces, "create add"),
            new(CommandIds.SpaceEdit, "Edit the current Space", "Spaces", null, Modules.Spaces, "rename colour color icon browser profile"),
            new(CommandIds.SpaceDelete, "Delete the current Space", "Spaces", null, Modules.Spaces, "remove"),
            new(CommandIds.SpaceNext, "Next Space", "Spaces", "Ctrl+Alt+]", Modules.Spaces, "switch"),
            new(CommandIds.SpacePrevious, "Previous Space", "Spaces", "Ctrl+Alt+[", Modules.Spaces, "switch"),
            new(CommandIds.SpaceSwitch, "Switch to Space", "Spaces", null, Modules.Spaces, "go", PerSpace: true, Bindable: false),
        };
        for (var number = 1; number <= 9; number++)
            commands.Add(new CommandDescriptor(CommandIds.SpaceSwitchNumber(number), $"Switch to Space {number}", "Spaces", $"Ctrl+Alt+{number}",
                Modules.Spaces, HiddenInCommandBar: true));
        commands.AddRange(
        [
            new(CommandIds.TabPin, "Pin the current tab", "Sidebar", "Ctrl+Alt+D", Modules.Sidebar, "keep save"),
            new(CommandIds.TabUnpin, "Unpin the current tab", "Sidebar", "Ctrl+Alt+Shift+D", Modules.Sidebar, "remove"),
            new(CommandIds.TabAddToFavorites, "Add the current tab to Favorites", "Sidebar", null, Modules.Sidebar, "star favourite"),
            new(CommandIds.TabClose, "Close the current tab", "Sidebar", null, Modules.Sidebar, "archive"),
            new(CommandIds.TabMoveToSpace, "Move the current tab to another Space", "Spaces", null, Modules.Spaces, "send", PerSpace: true),
            new(CommandIds.TabReturnToPinnedAddress, "Return the current tab to its pinned address", "Sidebar", null, Modules.Sidebar, "reset back home"),
            new(CommandIds.TabCopyUrl, "Copy the current tab's address", "Quick keys", "Ctrl+Alt+C", Modules.QuickKeys, "copy url link"),
            new(CommandIds.TabCopyMarkdownLink, "Copy the current tab as a Markdown link", "Quick keys", "Ctrl+Alt+Shift+C", Modules.QuickKeys, "copy url md"),
            new(CommandIds.TabSwitchToPrevious, "Switch to the previously used tab", "Quick keys", "Ctrl+Alt+P", Modules.QuickKeys, "recent last back"),
            new(CommandIds.MiniWindowNew, "New mini window", "Mini window", "Ctrl+Alt+N", Modules.MiniWindow, "little small popup"),
            new(CommandIds.MiniWindowOpenInSpace, "Open the mini window's page in a Space", "Mini window", "Ctrl+Alt+O", Modules.MiniWindow, "keep move"),
            new(CommandIds.ArchiveOpen, "Open the archive", "Archive", "Ctrl+Alt+Y", Modules.AutoArchive, "closed tabs history restore"),
            new(CommandIds.ArchiveRunCheck, "Archive idle tabs now", "Archive", null, Modules.AutoArchive, "auto tidy close check"),
            new(CommandIds.ArchiveClear, "Clear the archive", "Archive", null, Modules.AutoArchive, "empty delete"),
            new(CommandIds.RoutingOpen, "Open link routing", "Link routing", null, Modules.Routing, "rules air traffic"),
            new(CommandIds.SettingsOpen, "Open settings", "Lifeboat", null, null, "preferences options"),
            new(CommandIds.ShortcutsOpen, "Open shortcut settings", "Lifeboat", null, null, "keys keyboard hotkeys rebind"),
            new(CommandIds.BrowsersOpen, "Open browser connections", "Lifeboat", null, null, "connect chrome edge"),
            new(CommandIds.BrowserMakeDefault, "Make Lifeboat the default browser", "Lifeboat", null, null, "links catch"),
            new(CommandIds.PairingOpen, "Open pairing", "Pairing", null, Modules.Pairing, "extension connect"),
            new(CommandIds.EditUndo, "Undo", "Lifeboat", "Ctrl+Alt+Z", null, "revert"),
            new(CommandIds.BackupExport, "Export a backup file", "Backup", null, Modules.Backup, "save file transfer"),
            new(CommandIds.BackupImport, "Import a backup file", "Backup", null, Modules.Backup, "restore file transfer merge replace"),
            new(CommandIds.ArcImportStart, "Import from Arc", "Arc import", null, Modules.ArcImport, "storablesidebar migrate"),
            new(CommandIds.SplitWith, "Split with a chosen tab", "Split View", null, Modules.SplitView, "side by side", Needs: ExtensionNeed.SplitView),
            new(CommandIds.SplitRemove, "Unsplit", "Split View", null, Modules.SplitView, "separate", Needs: ExtensionNeed.SplitView),
            new(CommandIds.SplitSwap, "Swap sides", "Split View", null, Modules.SplitView, "flip", Needs: ExtensionNeed.SplitView),
            new(CommandIds.BoostsDisableAll, "Switch all Boosts off", "Boosts", null, Modules.Boosts, "disable"),
            new(CommandIds.BoostsEnableAll, "Switch all Boosts on", "Boosts", null, Modules.Boosts, "enable"),
            new(CommandIds.MediaPlayPause, "Play or pause", "Media", null, Modules.Media, "music video stop", Needs: ExtensionNeed.Media),
            new(CommandIds.MediaNext, "Next track", "Media", null, Modules.Media, "skip song", Needs: ExtensionNeed.Media),
            new(CommandIds.MediaPrevious, "Previous track", "Media", null, Modules.Media, "back song", Needs: ExtensionNeed.Media),
            new(CommandIds.MediaMute, "Mute or unmute", "Media", null, Modules.Media, "silence sound", Needs: ExtensionNeed.Media),
            new(CommandIds.MediaJump, "Jump to the playing tab", "Media", null, Modules.Media, "go music video", Needs: ExtensionNeed.Media),
            new(CommandIds.MediaPictureInPicture, "Picture in picture", "Media", null, Modules.Media, "pip video float", Needs: ExtensionNeed.Media),
            // Build document section X. Titles are the shared ones of shared/schema/commands.json.
            new(CommandIds.SidebarToggleCompact, "Switch the sidebar between full and icons only", "Sidebar", "Ctrl+Alt+I", Modules.Sidebar,
                "compact narrow small", Aliases: ["Compact sidebar", "Compact mode"]),
            new(CommandIds.SidebarSelectAll, "Select every open tab in the Space", "Sidebar", null, Modules.MultiSelect, "all multiple several",
                Aliases: ["Select all tabs"]),
            new(CommandIds.TabTogglePin, "Pin or unpin the current tab", "Sidebar", "Ctrl+Alt+T", Modules.Sidebar, "toggle keep"),
            new(CommandIds.TabNextInSpace, "Next tab in this Space", "Sidebar", "Ctrl+Alt+.", Modules.Sidebar, "forward down", Aliases: ["Next tab"]),
            new(CommandIds.TabPreviousInSpace, "Previous tab in this Space", "Sidebar", "Ctrl+Alt+,", Modules.Sidebar, "back up", Aliases: ["Previous tab"]),
            new(CommandIds.TabShowRecent, "Choose from recently used tabs (hold the modifier, repeat the key, release to switch)", "Quick keys", "Ctrl+Alt+R",
                Modules.RecentTabs, "recent switcher picker last", Aliases: ["Recent tabs"]),
            new(CommandIds.TabOpenInBrowser, "Open the current tab in another browser", "Lifeboat", null, Modules.OpenInBrowser, "open with profile send",
                Aliases: ["Open with"]),
            new(CommandIds.ImportBookmarks, "Import a bookmarks file", "Import", null, Modules.OtherImports, "html netscape chrome firefox safari edge",
                Aliases: ["Import bookmarks"]),
            new(CommandIds.HelpGuide, "Show the getting-started guide", "Lifeboat", null, Modules.Guide, "help first run checklist tour", Aliases: ["Guide"]),
            new(CommandIds.HelpRevealLog, "Show the diagnostics log", "Lifeboat", null, Modules.Diagnostics, "log file troubleshoot support",
                Aliases: ["Diagnostics log"]),
        ]);
        return commands;
    }

    public IReadOnlyList<CommandDescriptor> Commands => Catalog;

    public static CommandDescriptor? Find(string id) => Catalog.FirstOrDefault(c => c.Id == id);

    /// <summary>True when the command's feature is switched on. A command that is not available does nothing and is shown nowhere.</summary>
    public bool IsAvailable(string id)
    {
        var command = Find(id);
        if (command is null) return false;
        var settings = _session.Document.Settings;
        if (command.Module is not null && !settings.IsModuleEnabled(command.Module)) return false;
        if (command.Module == Modules.MiniWindow && !settings.MiniWindowEnabled) return false;
        return command.Needs switch
        {
            ExtensionNeed.SplitView => PairedExtensions().Any(f => f.ExtensionCapabilities.SplitView),
            ExtensionNeed.Media => PairedExtensions().Any(),
            _ => true,
        };
    }

    private IEnumerable<IExtensionFeatures> PairedExtensions() =>
        _session.Drivers.OfType<IExtensionFeatures>().Where(f => f.IsExtensionConnected);

    private IExtensionFeatures? PairedExtensionOf(BrowserId browser) =>
        _session.Driver(browser) is IExtensionFeatures { IsExtensionConnected: true } features ? features : null;

    /// <summary>The player the media commands act on: the first one playing, else the first one there is.</summary>
    private (IExtensionFeatures Features, MediaPlayer Player)? PrimaryPlayer()
    {
        (IExtensionFeatures, MediaPlayer)? first = null;
        foreach (var features in PairedExtensions())
        {
            foreach (var player in features.Players)
            {
                if (player.Playing) return (features, player);
                first ??= (features, player);
            }
        }
        return first;
    }

    /// <summary>Every command that can carry a shortcut, with the one in force, and the conflicts. Rebuilt on each call from current settings.</summary>
    public ShortcutTable Shortcuts => new(Catalog.Where(c => c.Bindable), _session.Document.Settings);

    /// <summary>
    /// Rebind a command. Null restores the default; an empty shortcut text unbinds. Returns the ids
    /// of other commands that now share the shortcut (the binding is stored all the same, and the
    /// settings view shows the conflict).
    /// </summary>
    public IReadOnlyList<string> SetShortcut(string commandId, Shortcut? shortcut, bool unbind = false)
    {
        if (Find(commandId) is not { Bindable: true }) throw new ArgumentException($"No command {commandId} that takes a shortcut.", nameof(commandId));
        var conflicts = shortcut is { } wanted ? Shortcuts.WouldConflictWith(commandId, wanted) : [];
        _session.UpdateSettings(settings =>
            settings.SetShortcut(commandId, unbind ? "" : shortcut?.ForWindows().ToString()));
        return conflicts;
    }

    /// <summary>What the command bar lists under "Actions" now: available commands, per-Space ones once per Space.</summary>
    public IReadOnlyList<CommandAction> Actions()
    {
        var table = Shortcuts;
        var document = _session.Document;
        var active = _session.ActiveSpaceId;
        var current = _session.CurrentTab;
        var actions = new List<CommandAction>();
        foreach (var command in Catalog)
        {
            if (command.HiddenInCommandBar || !IsAvailable(command.Id)) continue;
            if (!command.PerSpace)
            {
                actions.Add(new CommandAction(command, command.Title, null, table.For(command.Id)));
                continue;
            }
            var number = 0;
            foreach (var space in document.SpacesInOrder())
            {
                number++;
                if (command.Id == CommandIds.SpaceSwitch)
                {
                    if (space.Id == active) continue;
                    actions.Add(new CommandAction(command, $"Switch to Space: {space.Name}", space.Id,
                        number <= 9 ? table.For(CommandIds.SpaceSwitchNumber(number)) : null));
                }
                else if (command.Id == CommandIds.TabMoveToSpace)
                {
                    if (current is null || current.SpaceId == space.Id || current.IsMiniWindow) continue;
                    actions.Add(new CommandAction(command, $"Move the current tab to Space: {space.Name}", space.Id, null));
                }
            }
        }
        return actions;
    }

    /// <summary>
    /// Run a command. Returns false when it is unknown, switched off, or had nothing to act on (no
    /// current tab, no Space). Failures of the browser surface as <see cref="DriverException"/> or
    /// <see cref="LifeboatException"/>.
    /// </summary>
    /// <param name="argument">The Space id, for a per-Space command.</param>
    public async Task<bool> RunAsync(string id, string? argument = null, CancellationToken cancellationToken = default)
    {
        var ok = false;
        try
        {
            ok = await RunCoreAsync(id, argument, cancellationToken).ConfigureAwait(false);
            return ok;
        }
        finally
        {
            Ran?.Invoke(id, ok);
        }
    }

    /// <summary>Raised after every run with the command's id and whether it did something. The diagnostics log listens.</summary>
    public event Action<string, bool>? Ran;

    private async Task<bool> RunCoreAsync(string id, string? argument, CancellationToken cancellationToken)
    {
        if (!IsAvailable(id)) return false;
        var session = _session;
        switch (id)
        {
            case CommandIds.CommandBarOpen:
                _shell.ShowCommandBar();
                return true;
            case CommandIds.SidebarToggle:
                _shell.ToggleSidebar();
                return true;
            case CommandIds.SidebarClear:
                // More than a handful: say how many first (X9 item 4).
                if (session.ActiveSpaceId is { } clearing && session.ClearCount(clearing) is var clearCount && clearCount > LifeboatSession.ClearConfirmationThreshold)
                {
                    _shell.PromptClear(clearing, clearCount);
                    return true;
                }
                return await session.ClearAsync(null, cancellationToken).ConfigureAwait(false) is not null;
            case CommandIds.SidebarToggleCompact:
                session.UpdateSettings(settings => settings.CompactSidebar = !settings.CompactSidebar);
                return true;
            case CommandIds.SidebarSelectAll:
                if (session.BuildSidebar().Open.Count == 0) return false;
                _shell.SelectAllOpenTabs();
                return true;
            case CommandIds.TabTogglePin:
                if (session.CurrentTab is not { IsMiniWindow: false } toggling) return false;
                if (toggling.ItemId is null)
                {
                    session.PinTab(toggling.Ref);
                    return true;
                }
                // A favorite is not a pinned tab: the toggle leaves it alone.
                if (session.Document.Item(toggling.ItemId) is not { Kind: ItemKind.Pin }) return false;
                session.UnpinItem(toggling.ItemId);
                return true;
            case CommandIds.TabNextInSpace:
                return await session.FocusNeighbourTabAsync(+1, cancellationToken).ConfigureAwait(false);
            case CommandIds.TabPreviousInSpace:
                return await session.FocusNeighbourTabAsync(-1, cancellationToken).ConfigureAwait(false);
            case CommandIds.TabShowRecent:
                if (session.RecentTabs(2).Count < 2) return false;
                _shell.ShowRecentTabs();
                return true;
            case CommandIds.TabOpenInBrowser:
                if (session.CurrentTab is not { } elsewhere || !Address.IsWeb(elsewhere.Url) || session.OpenWithChoices().Count == 0) return false;
                _shell.PromptOpenWith(elsewhere.Url, elsewhere.Title);
                return true;
            case CommandIds.ImportBookmarks:
                _shell.StartBookmarksImport();
                return true;
            case CommandIds.HelpGuide:
                session.ReopenGuide();
                _shell.ShowGuide();
                return true;
            case CommandIds.HelpRevealLog:
                _shell.RevealDiagnosticsLog();
                return true;
            case CommandIds.SpaceNext:
                await session.ActivateNextSpaceAsync(cancellationToken).ConfigureAwait(false);
                return session.Document.Spaces.Count > 0;
            case CommandIds.SpacePrevious:
                await session.ActivatePreviousSpaceAsync(cancellationToken).ConfigureAwait(false);
                return session.Document.Spaces.Count > 0;
            case CommandIds.SpaceNew:
                _shell.PromptNewSpace();
                return true;
            case CommandIds.SpaceSwitch:
                if (session.Document.Space(argument) is null) return false;
                await session.ActivateSpaceAsync(argument!, true, cancellationToken).ConfigureAwait(false);
                return true;
            case CommandIds.TabMoveToSpace:
                if (session.CurrentTab is not { IsMiniWindow: false } moving) return false;
                if (argument is null)
                {
                    // Pressed as a key: there is no Space named, so ask.
                    if (session.Document.Spaces.Count < 2) return false;
                    _shell.PromptSpaceForTab(moving.Ref);
                    return true;
                }
                if (session.Document.Space(argument) is null) return false;
                await session.MoveTabToSpaceAsync(moving.Ref, argument, cancellationToken).ConfigureAwait(false);
                return true;
            case CommandIds.SpaceEdit:
                if (session.ActiveSpaceId is not { } editing) return false;
                _shell.PromptEditSpace(editing);
                return true;
            case CommandIds.SpaceDelete:
                if (session.ActiveSpaceId is not { } deleting) return false;
                // Its open tabs are archived first, and the whole thing can be undone for ten seconds (F3 requirements 1 and 8).
                await session.DeleteSpaceAsync(deleting, cancellationToken).ConfigureAwait(false);
                return true;
            case CommandIds.SidebarDockLeft:
                session.UpdateSettings(settings => settings.SidebarMode = "dockedLeft");
                return true;
            case CommandIds.SidebarDockRight:
                session.UpdateSettings(settings => settings.SidebarMode = "dockedRight");
                return true;
            case CommandIds.SidebarFloat:
                session.UpdateSettings(settings => settings.SidebarMode = "floating");
                return true;
            case CommandIds.TabClose:
                if (session.CurrentTab is not { } closing) return false;
                await session.CloseTabAsync(closing.Ref, cancellationToken).ConfigureAwait(false);
                return true;
            case CommandIds.ArchiveRunCheck:
                await session.RunArchiveCheckAsync(cancellationToken).ConfigureAwait(false);
                return true;
            case CommandIds.ArchiveClear:
                if (session.Archive.Count() == 0) return false;
                _shell.PromptClearArchive();
                return true;
            case CommandIds.RoutingOpen:
                _shell.ShowSettingsSection(SettingsSection.Routing);
                return true;
            case CommandIds.ShortcutsOpen:
                _shell.ShowSettingsSection(SettingsSection.Shortcuts);
                return true;
            case CommandIds.BrowsersOpen:
                _shell.ShowSettingsSection(SettingsSection.Browsers);
                return true;
            case CommandIds.PairingOpen:
                _shell.ShowSettingsSection(SettingsSection.Pairing);
                return true;
            case CommandIds.BrowserMakeDefault:
                _shell.MakeDefaultBrowser();
                return true;
            case CommandIds.SplitWith:
                if (session.CurrentTab is not { IsMiniWindow: false } splitting ||
                    PairedExtensionOf(splitting.Ref.Browser) is not { ExtensionCapabilities.SplitView: true }) return false;
                _shell.PromptTabForSplit(splitting.Ref);
                return true;
            case CommandIds.SplitRemove:
            case CommandIds.SplitSwap:
                if (session.CurrentTab is not { Hints.SplitWith: not null } split ||
                    PairedExtensionOf(split.Ref.Browser) is not { ExtensionCapabilities.SplitView: true } splitter) return false;
                if (id == CommandIds.SplitRemove) await splitter.RemoveSplitAsync(split.Ref, cancellationToken).ConfigureAwait(false);
                else await splitter.SwapSplitAsync(split.Ref, cancellationToken).ConfigureAwait(false);
                return true;
            case CommandIds.MediaPlayPause:
            case CommandIds.MediaNext:
            case CommandIds.MediaPrevious:
            case CommandIds.MediaMute:
            case CommandIds.MediaPictureInPicture:
            case CommandIds.MediaJump:
                if (PrimaryPlayer() is not var (playerFeatures, player)) return false;
                if (id == CommandIds.MediaJump)
                {
                    await session.FocusTabAsync(player.Tab, cancellationToken).ConfigureAwait(false);
                    return true;
                }
                // The page decides whether it has a next or previous track, or a video to float; a key that asks for what is not there does nothing.
                if ((id == CommandIds.MediaNext && !player.HasNext) || (id == CommandIds.MediaPrevious && !player.HasPrevious) ||
                    (id == CommandIds.MediaPictureInPicture && !player.CanPictureInPicture)) return false;
                await playerFeatures.ControlMediaAsync(player.Tab, id switch
                {
                    CommandIds.MediaNext => MediaAction.Next,
                    CommandIds.MediaPrevious => MediaAction.Previous,
                    CommandIds.MediaMute => player.Muted ? MediaAction.Unmute : MediaAction.Mute,
                    CommandIds.MediaPictureInPicture => MediaAction.PictureInPicture,
                    _ => MediaAction.Toggle,
                }, cancellationToken).ConfigureAwait(false);
                return true;
            case CommandIds.TabPin:
                if (session.CurrentTab is not { ItemId: null, IsMiniWindow: false } toPin) return false;
                session.PinTab(toPin.Ref);
                return true;
            case CommandIds.TabUnpin:
                if (session.CurrentTab is not { ItemId: { } pinnedItem }) return false;
                session.UnpinItem(pinnedItem);
                return true;
            case CommandIds.TabAddToFavorites:
                if (session.CurrentTab is not { IsMiniWindow: false } toFavorite) return false;
                try
                {
                    session.FavoriteTab(toFavorite.Ref);
                }
                catch (EditException e) when (e.Error == EditError.FavoritesFull)
                {
                    _shell.Notify($"Favorites holds {SidebarRules.MaxFavorites} at most. Remove one to add another.");
                    return false;
                }
                return true;
            case CommandIds.TabReturnToPinnedAddress:
                if (session.CurrentTab is not { ItemId: { } linked } || !session.HasMovedAway(linked)) return false;
                await session.ReturnToPinnedAddressAsync(linked, cancellationToken).ConfigureAwait(false);
                return true;
            case CommandIds.SidebarNewFolder:
                if (session.ActiveSpaceId is not { } spaceForFolder) return false;
                _shell.PromptNewFolder(spaceForFolder);
                return true;
            case CommandIds.TabCopyUrl:
                return QuickKeys.CopyAddress(session, _shell);
            case CommandIds.TabCopyMarkdownLink:
                return QuickKeys.CopyMarkdownLink(session, _shell);
            case CommandIds.TabSwitchToPrevious:
                return await QuickKeys.SwitchToPreviousTabAsync(session, cancellationToken).ConfigureAwait(false);
            case CommandIds.MiniWindowNew:
                _shell.ShowMiniWindowSearch();
                return true;
            case CommandIds.MiniWindowOpenInSpace:
                if (session.CurrentMiniWindow is not { } mini) return false;
                _shell.PromptSpaceForMiniWindow(mini.Id);
                return true;
            case CommandIds.ArchiveOpen:
                _shell.ShowArchive();
                return true;
            case CommandIds.SettingsOpen:
                _shell.ShowSettings();
                return true;
            case CommandIds.EditUndo:
                return await session.Undo.UndoAsync().ConfigureAwait(false);
            case CommandIds.BackupExport:
                _shell.PromptExportBackup();
                return true;
            case CommandIds.BackupImport:
                _shell.PromptImportBackup();
                return true;
            case CommandIds.ArcImportStart:
                _shell.StartArcImport();
                return true;
            case CommandIds.BoostsDisableAll:
            case CommandIds.BoostsEnableAll:
                var boostsOn = id == CommandIds.BoostsEnableAll;
                session.Edit(editor => BoostEditing.SetAllEnabled(editor, boostsOn));
                foreach (var driver in session.Drivers)
                {
                    if (driver is not IExtensionFeatures { IsExtensionConnected: true } extension) continue;
                    try
                    {
                        await extension.SetAllBoostsEnabledAsync(boostsOn, cancellationToken).ConfigureAwait(false);
                    }
                    catch (DriverException)
                    {
                        // The extension takes the switches from the data it is sent as well.
                    }
                }
                return true;
        }

        for (var number = 1; number <= 9; number++)
        {
            if (id != CommandIds.SpaceSwitchNumber(number)) continue;
            var spaces = session.Document.SpacesInOrder().ToList();
            if (number > spaces.Count) return false;
            await session.ActivateSpaceNumberAsync(number, cancellationToken).ConfigureAwait(false);
            return true;
        }
        return false;
    }
}

/// <summary>The three quick keys (F7 requirement 8). Each is also a command, so each can be rebound.</summary>
public static class QuickKeys
{
    /// <summary>Copy the address of the tab the user is looking at. False when there is none.</summary>
    public static bool CopyAddress(LifeboatSession session, ILifeboatShell shell)
    {
        if (session.CurrentTab is not { } tab) return false;
        shell.SetClipboardText(tab.Url);
        return true;
    }

    /// <summary>Copy the current tab as a Markdown link, "[title](address)".</summary>
    public static bool CopyMarkdownLink(LifeboatSession session, ILifeboatShell shell)
    {
        if (session.CurrentTab is not { } tab) return false;
        shell.SetClipboardText(MarkdownLink(tab.Title, tab.Url));
        return true;
    }

    /// <summary>Jump to the tab used before the current one.</summary>
    public static async Task<bool> SwitchToPreviousTabAsync(LifeboatSession session, CancellationToken cancellationToken = default)
    {
        if (session.PreviousTab is not { } previous) return false;
        await session.FocusTabAsync(previous.Ref, cancellationToken).ConfigureAwait(false);
        return true;
    }

    /// <summary>
    /// "[title](address)", with the characters that would break the link escaped: brackets and
    /// backslashes in the title, parentheses and spaces in the address.
    /// </summary>
    public static string MarkdownLink(string title, string url)
    {
        var text = string.IsNullOrWhiteSpace(title) ? url : title.Trim();
        text = text.Replace("\\", "\\\\").Replace("[", "\\[").Replace("]", "\\]").ReplaceLineEndings(" ");
        var address = url.Replace(" ", "%20").Replace("(", "%28").Replace(")", "%29");
        return $"[{text}]({address})";
    }
}

/// <summary>What a key press that reached the shell's keyboard hook should do.</summary>
public enum KeyDisposition
{
    /// <summary>Not Lifeboat's: let the app in front have it.</summary>
    PassThrough,
    /// <summary>Lifeboat handled it: the app in front must not see it.</summary>
    Swallow,
}

/// <summary>
/// Turns key presses into commands. System-wide shortcuts are the ones in
/// <see cref="ShortcutTable.GlobalHotkeys"/>; the shell registers them and calls
/// <see cref="HandleAsync"/> when one fires. The new-tab takeover (F7 requirement 2) is separate,
/// because it applies only while a connected browser is in front: the shell asks
/// <see cref="OnKeyDown"/> from a keyboard hook it installs only while the option is on.
/// </summary>
public sealed class ShortcutDispatcher(LifeboatSession session, CommandRegistry registry)
{
    /// <summary>The browsers' own new-tab key.</summary>
    public static readonly Shortcut NewTab = new(ShortcutModifiers.Ctrl, "T");

    /// <summary>True when the shell needs its keyboard hook: the takeover option is on and the command bar is not switched off.</summary>
    public bool WantsNewTabTakeover =>
        session.Document.Settings.CommandBarReplacesNewTab && session.Document.Settings.IsModuleEnabled(Modules.CommandBar);

    /// <summary>Run the command bound to a shortcut. False when none is.</summary>
    public async Task<bool> HandleAsync(Shortcut pressed, CancellationToken cancellationToken = default)
    {
        var command = registry.Shortcuts.CommandFor(pressed);
        return command is not null && await registry.RunAsync(command, null, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>
    /// Decide a key press seen by the keyboard hook. Ctrl+T is swallowed and the command bar opened
    /// when the option is on and the app in front is a connected browser; the browser then opens no
    /// tab. Everything else passes through untouched.
    /// </summary>
    /// <param name="foregroundExecutable">The executable name of the foreground app, for example "chrome.exe".</param>
    public KeyDisposition OnKeyDown(Shortcut pressed, string? foregroundExecutable)
    {
        if (pressed.ForWindows() != NewTab || !WantsNewTabTakeover) return KeyDisposition.PassThrough;
        if (session.ConnectedBrowserByApplication(foregroundExecutable) is not { } browser) return KeyDisposition.PassThrough;
        session.NoteFrontmostBrowser(browser);
        _ = registry.RunAsync(CommandIds.CommandBarOpen);
        return KeyDisposition.Swallow;
    }
}
