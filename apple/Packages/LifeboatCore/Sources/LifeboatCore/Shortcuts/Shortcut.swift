import Foundation

/// A keyboard shortcut: modifiers and one key. Its string form is the one the data file stores:
/// modifiers in the order Ctrl, Alt, Shift, Cmd and then the key, joined by `+` ("Ctrl+Cmd+K").
public struct Shortcut: Hashable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    public var modifiers: Modifiers
    /// One upper-case character ("K", "1", "]") or a key name ("Space", "Return", "Left", "F5").
    public var key: String

    public init?(modifiers: Modifiers, key: String) {
        guard let canonical = Shortcut.canonicalKey(key) else { return nil }
        self.modifiers = modifiers
        self.key = canonical
    }

    /// Parses the stored form. Modifier names are case-insensitive and may come in any order;
    /// `Control`, `Option`, `Opt`, `Command` and `Meta` are accepted as well. Nil for an empty
    /// string (which means "unbound") and for anything that is not modifiers plus exactly one key.
    public init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        var keyPart: String
        if text == "+" {
            keyPart = "+"
            text = ""
        } else if text.hasSuffix("++") {
            // The plus key itself: "Cmd++".
            keyPart = "+"
            text.removeLast(2)
        } else if let lastPlus = text.lastIndex(of: "+") {
            keyPart = String(text[text.index(after: lastPlus)...])
            text = String(text[..<lastPlus])
        } else {
            keyPart = text
            text = ""
        }
        var modifiers: Modifiers = []
        for part in text.split(separator: "+", omittingEmptySubsequences: false) where !text.isEmpty {
            let modifier: Modifiers
            switch part.trimmingCharacters(in: .whitespaces).lowercased() {
            case "ctrl", "control": modifier = .control
            case "alt", "option", "opt": modifier = .option
            case "shift": modifier = .shift
            case "cmd", "command", "meta": modifier = .command
            default: return nil
            }
            guard !modifiers.contains(modifier) else { return nil }
            modifiers.insert(modifier)
        }
        self.init(modifiers: modifiers, key: keyPart.trimmingCharacters(in: .whitespaces))
    }

    /// The stored form, always in canonical order.
    public var description: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("Ctrl") }
        if modifiers.contains(.option) { parts.append("Alt") }
        if modifiers.contains(.shift) { parts.append("Shift") }
        if modifiers.contains(.command) { parts.append("Cmd") }
        parts.append(key)
        return parts.joined(separator: "+")
    }

    /// The form a Mac menu shows: "⌃⌘K".
    public var displayString: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + (Shortcut.glyphs[key] ?? key)
    }

    /// The form VoiceOver should speak: "Control Command K".
    public var spokenString: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("Control") }
        if modifiers.contains(.option) { parts.append("Option") }
        if modifiers.contains(.shift) { parts.append("Shift") }
        if modifiers.contains(.command) { parts.append("Command") }
        parts.append(key)
        return parts.joined(separator: " ")
    }

    private static let namedKeys: [String: String] = {
        var names: [String: String] = [
            "space": "Space", "return": "Return", "enter": "Return", "tab": "Tab", "escape": "Escape",
            "esc": "Escape", "delete": "Delete", "backspace": "Delete", "forwarddelete": "ForwardDelete",
            "left": "Left", "right": "Right", "up": "Up", "down": "Down", "home": "Home", "end": "End",
            "pageup": "PageUp", "pagedown": "PageDown", "plus": "+",
        ]
        for number in 1...20 { names["f\(number)"] = "F\(number)" }
        return names
    }()

    private static let glyphs: [String: String] = [
        "Space": "Space", "Return": "↩", "Tab": "⇥", "Escape": "⎋", "Delete": "⌫", "ForwardDelete": "⌦",
        "Left": "←", "Right": "→", "Up": "↑", "Down": "↓", "Home": "↖", "End": "↘", "PageUp": "⇞", "PageDown": "⇟",
    ]

    private static func canonicalKey(_ key: String) -> String? {
        if key.count == 1 {
            guard let character = key.first, !character.isWhitespace else { return nil }
            return key.uppercased()
        }
        return namedKeys[key.lowercased()]
    }
}

/// One command the user can run and bind a shortcut to (constitution principle 10).
public struct CommandDescriptor: Identifiable, Hashable, Sendable {
    /// The id stored under `settings.shortcuts`, for example `commandBar.open`.
    public var id: String
    public var title: String
    public var category: String
    public var defaultShortcut: Shortcut?
    /// The feature this command belongs to. It is inert while that feature is switched off.
    public var module: FeatureModule?
    /// Other names the command answers to in the command bar. The whole typed phrase must equal the
    /// title or one of these, ignoring case, for Return to run the command (build document X6).
    public var aliases: [String]

    public init(id: String, title: String, category: String, defaultShortcut: String? = nil,
                module: FeatureModule? = nil, aliases: [String] = []) {
        self.id = id
        self.title = title
        self.category = category
        self.defaultShortcut = defaultShortcut.flatMap { Shortcut($0) }
        self.module = module
        self.aliases = aliases
    }

    /// True when `phrase` is the command's title or one of its aliases, ignoring case and outer spaces.
    public func isNamed(by phrase: String) -> Bool {
        let typed = phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !typed.isEmpty else { return false }
        return title.lowercased() == typed || aliases.contains { $0.lowercased() == typed }
    }
}

/// The list of commands. `standard` holds the ones this package knows; features built later add
/// theirs with `register`.
public struct CommandCatalog: Sendable, Equatable {
    public private(set) var commands: [CommandDescriptor]

    public init(commands: [CommandDescriptor]) {
        self.commands = []
        for command in commands { register(command) }
    }

    /// Adds a command, or replaces the one with the same id.
    public mutating func register(_ command: CommandDescriptor) {
        if let index = commands.firstIndex(where: { $0.id == command.id }) {
            commands[index] = command
        } else {
            commands.append(command)
        }
    }

    public func command(_ id: String) -> CommandDescriptor? { commands.first { $0.id == id } }

    public enum ID {
        public static let commandBarOpen = "commandBar.open"
        public static let sidebarToggle = "sidebar.toggle"
        public static let sidebarClear = "sidebar.clear"
        public static let spaceNext = "space.next"
        public static let spacePrevious = "space.previous"
        public static let spaceNew = "space.new"
        public static func spaceSwitch(_ number: Int) -> String { "space.switch\(number)" }
        public static let tabPin = "tab.pin"
        public static let tabUnpin = "tab.unpin"
        public static let tabCopyURL = "tab.copyUrl"
        public static let tabCopyMarkdownLink = "tab.copyMarkdownLink"
        public static let tabSwitchToPrevious = "tab.switchToPrevious"
        public static let miniWindowNew = "miniWindow.new"
        public static let miniWindowOpenInSpace = "miniWindow.openInSpace"
        public static let archiveOpen = "archive.open"
        public static let settingsOpen = "settings.open"
        public static let editUndo = "edit.undo"
        public static let backupExport = "backup.export"
        public static let arcImportStart = "arcImport.start"
        public static let boostsDisableAll = "boosts.disableAll"
        public static let boostsEnableAll = "boosts.enableAll"
        public static let tabClose = "tab.close"
        public static let tabAddToFavorites = "tab.addToFavorites"
        public static let tabReturnToPinnedAddress = "tab.returnToPinnedAddress"
        public static let tabMoveToSpace = "tab.moveToSpace"
        public static let spaceEdit = "space.edit"
        public static let spaceDelete = "space.delete"
        public static let sidebarDockLeft = "sidebar.dockLeft"
        public static let sidebarDockRight = "sidebar.dockRight"
        public static let sidebarFloat = "sidebar.float"
        public static let sidebarNewFolder = "sidebar.newFolder"
        public static let archiveRunCheck = "archive.runCheck"
        public static let archiveClear = "archive.clear"
        public static let backupImport = "backup.import"
        public static let routingOpen = "routing.open"
        public static let shortcutsOpen = "shortcuts.open"
        public static let browsersOpen = "browsers.open"
        public static let browserMakeDefault = "browser.makeDefault"
        public static let pairingOpen = "pairing.open"
        public static let mediaPlayPause = "media.playPause"
        public static let mediaNext = "media.next"
        public static let mediaPrevious = "media.previous"
        public static let mediaMute = "media.mute"
        public static let splitRemove = "split.remove"
        public static let splitSwap = "split.swap"
        public static let splitWith = "split.with"
        public static let mediaJump = "media.jump"
        public static let mediaPictureInPicture = "media.pictureInPicture"
        // Build document section X.
        public static let sidebarToggleCompact = "sidebar.toggleCompact"
        public static let sidebarSelectAll = "sidebar.selectAll"
        public static let tabTogglePin = "tab.togglePin"
        public static let tabNextInSpace = "tab.nextInSpace"
        public static let tabPreviousInSpace = "tab.previousInSpace"
        public static let tabShowRecent = "tab.showRecent"
        public static let tabOpenInBrowser = "tab.openInBrowser"
        public static let importBookmarks = "import.bookmarks"
        public static let helpGuide = "help.guide"
        public static let helpRevealLog = "help.revealLog"
    }

    public static let standard: CommandCatalog = {
        var commands: [CommandDescriptor] = [
            CommandDescriptor(id: ID.commandBarOpen, title: "Open the command bar", category: "Command bar",
                              defaultShortcut: "Ctrl+Alt+Space", module: .commandBar),
            CommandDescriptor(id: ID.sidebarToggle, title: "Show or hide the sidebar", category: "Sidebar",
                              defaultShortcut: "Ctrl+Cmd+S", module: .sidebar),
            CommandDescriptor(id: ID.sidebarClear, title: "Clear open tabs", category: "Sidebar",
                              defaultShortcut: "Ctrl+Cmd+Delete", module: .sidebar),
            CommandDescriptor(id: ID.spaceNext, title: "Next Space", category: "Spaces",
                              defaultShortcut: "Ctrl+Cmd+]", module: .spaces),
            CommandDescriptor(id: ID.spacePrevious, title: "Previous Space", category: "Spaces",
                              defaultShortcut: "Ctrl+Cmd+[", module: .spaces),
            CommandDescriptor(id: ID.spaceNew, title: "New Space", category: "Spaces", module: .spaces),
        ]
        for number in 1...9 {
            commands.append(CommandDescriptor(id: ID.spaceSwitch(number), title: "Switch to Space \(number)",
                                              category: "Spaces", defaultShortcut: "Ctrl+\(number)",
                                              module: .spaces))
        }
        commands += [
            CommandDescriptor(id: ID.tabPin, title: "Pin the current tab", category: "Sidebar",
                              defaultShortcut: "Ctrl+Cmd+D", module: .sidebar),
            CommandDescriptor(id: ID.tabUnpin, title: "Unpin the current tab", category: "Sidebar",
                              defaultShortcut: "Ctrl+Shift+Cmd+D", module: .sidebar),
            CommandDescriptor(id: ID.tabCopyURL, title: "Copy the current tab's address", category: "Quick keys",
                              defaultShortcut: "Shift+Cmd+C", module: .quickKeys),
            CommandDescriptor(id: ID.tabCopyMarkdownLink, title: "Copy the current tab as a Markdown link",
                              category: "Quick keys", defaultShortcut: "Alt+Shift+Cmd+C", module: .quickKeys),
            CommandDescriptor(id: ID.tabSwitchToPrevious, title: "Switch to the previously used tab",
                              category: "Quick keys", defaultShortcut: "Ctrl+Alt+Tab", module: .quickKeys),
            CommandDescriptor(id: ID.miniWindowNew, title: "New mini window", category: "Mini window",
                              defaultShortcut: "Alt+Cmd+N", module: .miniWindow),
            CommandDescriptor(id: ID.miniWindowOpenInSpace, title: "Open the mini window's page in a Space",
                              category: "Mini window", defaultShortcut: "Ctrl+Cmd+O", module: .miniWindow),
            // The archive is filled by Clear, closing by hand and deleting a Space whatever is
            // switched off, so opening and clearing it belong to no feature (constitution 13).
            CommandDescriptor(id: ID.archiveOpen, title: "Open the archive", category: "Archive",
                              defaultShortcut: "Ctrl+Cmd+Y"),
            CommandDescriptor(id: ID.settingsOpen, title: "Open settings", category: "Lifeboat"),
            CommandDescriptor(id: ID.editUndo, title: "Undo", category: "Lifeboat", defaultShortcut: "Ctrl+Cmd+Z"),
            CommandDescriptor(id: ID.backupExport, title: "Export a backup file", category: "Backup",
                              module: .backup),
            CommandDescriptor(id: ID.arcImportStart, title: "Import from Arc", category: "Arc import",
                              module: .arcImport),
            CommandDescriptor(id: ID.boostsDisableAll, title: "Switch all Boosts off", category: "Boosts",
                              module: .boosts),
            // The rest have no default shortcut: they are reached from the command bar and the
            // menus, and can be given a shortcut in settings like any other command.
            CommandDescriptor(id: ID.boostsEnableAll, title: "Switch all Boosts on", category: "Boosts", module: .boosts),
            CommandDescriptor(id: ID.tabClose, title: "Close the current tab", category: "Sidebar", module: .sidebar),
            CommandDescriptor(id: ID.tabAddToFavorites, title: "Add the current tab to Favorites", category: "Sidebar",
                              module: .sidebar),
            CommandDescriptor(id: ID.tabReturnToPinnedAddress, title: "Return the current tab to its pinned address",
                              category: "Sidebar", module: .sidebar),
            CommandDescriptor(id: ID.tabMoveToSpace, title: "Move the current tab to another Space", category: "Spaces",
                              module: .spaces),
            CommandDescriptor(id: ID.spaceEdit, title: "Edit the current Space", category: "Spaces", module: .spaces),
            CommandDescriptor(id: ID.spaceDelete, title: "Delete the current Space", category: "Spaces", module: .spaces),
            CommandDescriptor(id: ID.sidebarDockLeft, title: "Dock the sidebar on the left", category: "Sidebar",
                              module: .sidebar),
            CommandDescriptor(id: ID.sidebarDockRight, title: "Dock the sidebar on the right", category: "Sidebar",
                              module: .sidebar),
            CommandDescriptor(id: ID.sidebarFloat, title: "Let the sidebar float", category: "Sidebar", module: .sidebar),
            CommandDescriptor(id: ID.sidebarNewFolder, title: "New folder", category: "Sidebar", module: .sidebar),
            CommandDescriptor(id: ID.archiveRunCheck, title: "Archive unused tabs now", category: "Archive",
                              module: .autoArchive),
            CommandDescriptor(id: ID.archiveClear, title: "Clear the archive", category: "Archive"),
            CommandDescriptor(id: ID.backupImport, title: "Import a backup file", category: "Backup", module: .backup),
            CommandDescriptor(id: ID.routingOpen, title: "Edit link rules", category: "Link routing", module: .routing),
            CommandDescriptor(id: ID.shortcutsOpen, title: "Edit keyboard shortcuts", category: "Lifeboat"),
            CommandDescriptor(id: ID.browsersOpen, title: "Connect browsers", category: "Lifeboat"),
            CommandDescriptor(id: ID.browserMakeDefault, title: "Make Lifeboat the default browser", category: "Lifeboat"),
            CommandDescriptor(id: ID.pairingOpen, title: "Pair with the browser extension", category: "Pairing",
                              module: .pairing),
            CommandDescriptor(id: ID.mediaPlayPause, title: "Play or pause", category: "Media", module: .media),
            CommandDescriptor(id: ID.mediaNext, title: "Next track", category: "Media", module: .media),
            CommandDescriptor(id: ID.mediaPrevious, title: "Previous track", category: "Media", module: .media),
            CommandDescriptor(id: ID.mediaMute, title: "Mute or unmute the playing tab", category: "Media", module: .media),
            CommandDescriptor(id: ID.mediaJump, title: "Jump to the playing tab", category: "Media", module: .media),
            CommandDescriptor(id: ID.mediaPictureInPicture, title: "Picture in picture", category: "Media", module: .media),
            CommandDescriptor(id: ID.splitWith, title: "Split with a chosen tab", category: "Split View",
                              module: .splitView),
            CommandDescriptor(id: ID.splitRemove, title: "Unsplit the current tab", category: "Split View",
                              module: .splitView),
            CommandDescriptor(id: ID.splitSwap, title: "Swap the sides of the split", category: "Split View",
                              module: .splitView),
            // Build document section X.
            CommandDescriptor(id: ID.sidebarToggleCompact, title: "Switch the sidebar between full and icons only",
                              category: "Sidebar", defaultShortcut: "Ctrl+Cmd+B", module: .sidebar,
                              aliases: ["Compact sidebar", "Compact mode", "Icons only"]),
            CommandDescriptor(id: ID.sidebarSelectAll, title: "Select every open tab in the Space", category: "Sidebar",
                              defaultShortcut: "Ctrl+Cmd+A", module: .multiSelect, aliases: ["Select all", "Select all tabs"]),
            CommandDescriptor(id: ID.tabTogglePin, title: "Pin or unpin the current tab", category: "Sidebar",
                              defaultShortcut: "Ctrl+Alt+D", module: .sidebar, aliases: ["Pin or unpin", "Toggle pin"]),
            CommandDescriptor(id: ID.tabNextInSpace, title: "Next tab in this Space", category: "Quick keys",
                              defaultShortcut: "Alt+Cmd+Down", module: .quickKeys, aliases: ["Next tab"]),
            CommandDescriptor(id: ID.tabPreviousInSpace, title: "Previous tab in this Space", category: "Quick keys",
                              defaultShortcut: "Alt+Cmd+Up", module: .quickKeys, aliases: ["Previous tab"]),
            CommandDescriptor(id: ID.tabShowRecent, title: "Choose from recently used tabs", category: "Quick keys",
                              defaultShortcut: "Alt+Tab", module: .recentTabs, aliases: ["Recent tabs", "Recently used tabs"]),
            CommandDescriptor(id: ID.tabOpenInBrowser, title: "Open the current tab in another browser", category: "Browsers",
                              module: .openInBrowser, aliases: ["Open in another browser", "Open with"]),
            CommandDescriptor(id: ID.importBookmarks, title: "Import a bookmarks file", category: "Import",
                              module: .otherImports, aliases: ["Import bookmarks"]),
            CommandDescriptor(id: ID.helpGuide, title: "Show the getting-started guide", category: "Lifeboat",
                              module: .guide, aliases: ["Getting started", "Guide", "Show the guide"]),
            CommandDescriptor(id: ID.helpRevealLog, title: "Show the diagnostics log", category: "Lifeboat",
                              module: .diagnostics, aliases: ["Diagnostics log", "Reveal the log", "Show the log"]),
        ]
        return CommandCatalog(commands: commands)
    }()
}

/// A command with the shortcut that is in force for it.
public struct ShortcutBinding: Identifiable, Hashable, Sendable {
    public var command: CommandDescriptor
    /// Nil when the command is unbound.
    public var shortcut: Shortcut?
    /// True when the binding is the command's default and was never changed on this device.
    public var isDefault: Bool
    /// True when the stored string could not be read as a shortcut. The command is then unbound.
    public var isUnreadable: Bool
    /// False while the command's feature is switched off.
    public var isActive: Bool
    public var id: String { command.id }
}

/// Two or more active commands that share one shortcut.
public struct ShortcutConflict: Hashable, Sendable {
    public var shortcut: Shortcut
    public var commandIDs: [String]
}

/// Every command with its binding, and the conflicts among them.
public struct ShortcutTable: Equatable, Sendable {
    public var bindings: [ShortcutBinding]
    public var conflicts: [ShortcutConflict]

    public init(catalog: CommandCatalog, settings: Settings) {
        bindings = catalog.commands.map { command in
            let active = command.module.map(settings.isEnabled) ?? true
            guard let stored = settings.storedShortcut(for: command.id) else {
                return ShortcutBinding(command: command, shortcut: command.defaultShortcut, isDefault: true,
                                       isUnreadable: false, isActive: active)
            }
            let parsed = Shortcut(stored)
            let isBlank = stored.trimmingCharacters(in: .whitespaces).isEmpty
            return ShortcutBinding(command: command, shortcut: parsed, isDefault: false,
                                   isUnreadable: parsed == nil && !isBlank, isActive: active)
        }
        var users: [Shortcut: [String]] = [:]
        var order: [Shortcut] = []
        for binding in bindings where binding.isActive {
            guard let shortcut = binding.shortcut else { continue }
            if users[shortcut] == nil { order.append(shortcut) }
            users[shortcut, default: []].append(binding.command.id)
        }
        conflicts = order.compactMap { shortcut in
            guard let ids = users[shortcut], ids.count > 1 else { return nil }
            return ShortcutConflict(shortcut: shortcut, commandIDs: ids)
        }
    }

    public func binding(for commandID: String) -> ShortcutBinding? { bindings.first { $0.command.id == commandID } }

    /// The active commands, other than `commandID`, that already use `shortcut`.
    public func commands(using shortcut: Shortcut, except commandID: String) -> [CommandDescriptor] {
        bindings.filter { $0.isActive && $0.shortcut == shortcut && $0.command.id != commandID }.map(\.command)
    }

    /// The command a pressed shortcut runs, if exactly one active command is bound to it.
    public func command(for shortcut: Shortcut) -> CommandDescriptor? {
        let matches = bindings.filter { $0.isActive && $0.shortcut == shortcut }
        return matches.count == 1 ? matches[0].command : nil
    }
}
