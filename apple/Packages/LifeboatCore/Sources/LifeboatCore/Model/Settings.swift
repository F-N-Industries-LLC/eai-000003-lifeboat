import BrowserDriverKit
import Foundation

/// A feature that can be switched off in settings (constitution principle 13). The raw value is
/// the feature id stored under `settings.modules`.
public enum FeatureModule: String, Codable, Sendable, CaseIterable, Identifiable {
    case spaces
    case sidebar
    case miniWindow
    case routing
    case commandBar
    case quickKeys
    case autoArchive
    case arcImport
    case backup
    case peek
    case splitView
    case boosts
    case media
    case pairing
    // Build document section X. The ids are the ones the extension stores under `settings.modules`.
    case recentTabs
    case multiSelect
    case otherImports
    case openInBrowser
    case guide
    case diagnostics

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .spaces: return "Spaces"
        case .sidebar: return "Sidebar"
        case .miniWindow: return "Mini window"
        case .routing: return "Link routing"
        case .commandBar: return "Command bar"
        case .quickKeys: return "Quick keys"
        case .autoArchive: return "Auto-archive"
        case .arcImport: return "Arc import"
        case .backup: return "Backup and transfer"
        case .peek: return "Peek"
        case .splitView: return "Split View"
        case .boosts: return "Boosts"
        case .media: return "Media controls"
        case .pairing: return "Pairing with the extension"
        case .recentTabs: return "Recent-tab picker"
        case .multiSelect: return "Selecting several tabs"
        case .otherImports: return "Bookmarks and other imports"
        case .openInBrowser: return "Open in another browser"
        case .guide: return "Getting-started guide"
        case .diagnostics: return "Diagnostics log"
        }
    }
}

public enum Appearance: String, Codable, Sendable, CaseIterable {
    case system, light, dark
}

public enum SidebarMode: String, Codable, Sendable, CaseIterable {
    case floating, dockedLeft, dockedRight
}

/// The text size of the sidebar. The raw values are shared with the extension.
public enum SidebarTextSize: String, Codable, Sendable, CaseIterable {
    case small, medium, large, larger

    /// What row text is multiplied by.
    public var scale: Double {
        switch self {
        case .small: return 0.9
        case .medium: return 1
        case .large: return 1.15
        case .larger: return 1.3
        }
    }

    public var title: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .larger: return "Larger"
        }
    }
}

/// How long archive entries are kept.
public enum ArchiveRetention: Equatable, Sendable {
    case days(Double)
    case forever
}

/// The `settings` object of the data file. Every key is optional and a missing key means the
/// documented default. A key that is present is one this device has changed, which is what a Merge
/// goes by ("settings in the file win only for keys the device has never changed"). Unknown keys
/// are kept as they are.
public struct Settings: JSONRecord {
    public var raw: JSONObject

    public init(raw: JSONObject = [:]) { self.raw = raw }
    public init?(json: JSONObject) { self.raw = json }
    public var json: JSONObject { raw }

    public enum Key: String, CaseIterable, Sendable {
        case appearance, sidebarMode, compactSidebar, connectedBrowsers, miniWindowEnabled, miniWindowBrowser
        case miniWindowIdleHours, archiveRetentionDays, commandBarReplacesNewTab, spacePerWindow, checkForUpdates
        case searchEngine, shortcuts, modules
        // Build document section X. The names are shared with the extension.
        case sidebarTextSize, folderHoverPreview, spaceWrapAround, commandBarTypos, bookmarksInCommandBar
        case historyInCommandBar, closeHandoffTabs, handoffPatterns, sidebarEdgeReveal
        // The docked sidebar makes room for itself by moving and resizing the browser window.
        case sidebarAttach
    }

    public static let defaultSearchEngine = "https://www.google.com/search?q=%s"

    /// True when this device has set the key, whatever the value.
    public func hasChanged(_ key: Key) -> Bool { raw[key.rawValue] != nil }

    /// Back to the default: the key is removed, so a later Merge may fill it from a file.
    public mutating func reset(_ key: Key) { raw[key.rawValue] = nil }

    // MARK: Typed accessors

    public var appearance: Appearance {
        get { raw.string("appearance").flatMap(Appearance.init(rawValue:)) ?? .system }
        set { raw["appearance"] = .string(newValue.rawValue) }
    }

    public var sidebarMode: SidebarMode {
        get { raw.string("sidebarMode").flatMap(SidebarMode.init(rawValue:)) ?? .floating }
        set { raw["sidebarMode"] = .string(newValue.rawValue) }
    }

    /// A docked sidebar moves and resizes the browser window to make room for itself, so the two
    /// sit side by side as one window. On unless turned off.
    public var sidebarAttach: Bool {
        get { raw.bool("sidebarAttach") ?? true }
        set { raw["sidebarAttach"] = .bool(newValue) }
    }

    public var compactSidebar: Bool {
        get { raw.bool("compactSidebar") ?? false }
        set { raw["compactSidebar"] = .bool(newValue) }
    }

    /// In connection order. The first is "the first connected browser".
    public var connectedBrowsers: [BrowserID] {
        get { (raw["connectedBrowsers"]?.arrayValue ?? []).compactMap { $0.stringValue.map { BrowserID($0) } } }
        set { raw["connectedBrowsers"] = .array(newValue.map { .string($0.rawValue) }) }
    }

    public var miniWindowEnabled: Bool {
        get { raw.bool("miniWindowEnabled") ?? true }
        set { raw["miniWindowEnabled"] = .bool(newValue) }
    }

    /// Nil means the first connected browser.
    public var miniWindowBrowser: BrowserID? {
        get { raw.string("miniWindowBrowser").map { BrowserID($0) } }
        set { raw["miniWindowBrowser"] = newValue.map { .string($0.rawValue) } ?? .null }
    }

    public var miniWindowIdleHours: Double {
        get { raw.number("miniWindowIdleHours") ?? 6 }
        set { raw["miniWindowIdleHours"] = .double(newValue) }
    }

    public var archiveRetention: ArchiveRetention {
        get {
            guard let value = raw["archiveRetentionDays"] else { return .days(30) }
            if value.isNull { return .forever }
            return .days(value.numberValue ?? 30)
        }
        set {
            switch newValue {
            case .days(let days): raw["archiveRetentionDays"] = .double(days)
            case .forever: raw["archiveRetentionDays"] = .null
            }
        }
    }

    public var commandBarReplacesNewTab: Bool {
        get { raw.bool("commandBarReplacesNewTab") ?? false }
        set { raw["commandBarReplacesNewTab"] = .bool(newValue) }
    }

    public var spacePerWindow: Bool {
        get { raw.bool("spacePerWindow") ?? false }
        set { raw["spacePerWindow"] = .bool(newValue) }
    }

    public var checkForUpdates: Bool {
        get { raw.bool("checkForUpdates") ?? true }
        set { raw["checkForUpdates"] = .bool(newValue) }
    }

    /// URL template with `%s` where the query goes.
    public var searchEngine: String {
        get { raw.string("searchEngine") ?? Self.defaultSearchEngine }
        set { raw["searchEngine"] = .string(newValue) }
    }

    /// The address that searches the web for `query` with the chosen search engine.
    public func searchURL(for query: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        return URL(string: searchEngine.replacingOccurrences(of: "%s", with: encoded))
    }

    // MARK: Section X settings

    /// The text size of the sidebar (X5 item 2). Default medium.
    public var sidebarTextSize: SidebarTextSize {
        get { raw.string("sidebarTextSize").flatMap(SidebarTextSize.init(rawValue:)) ?? .medium }
        set { raw["sidebarTextSize"] = .string(newValue.rawValue) }
    }

    /// Resting the pointer on a collapsed folder lists what is inside (X5 item 3). Default true.
    public var folderHoverPreview: Bool {
        get { raw.bool("folderHoverPreview") ?? true }
        set { raw["folderHoverPreview"] = .bool(newValue) }
    }

    /// Going past the last Space comes round to the first, and the other way (X5 item 6). Default true.
    public var spaceWrapAround: Bool {
        get { raw.bool("spaceWrapAround") ?? true }
        set { raw["spaceWrapAround"] = .bool(newValue) }
    }

    /// The command bar forgives one typing mistake in a word (X6). Default true.
    public var commandBarTypos: Bool {
        get { raw.bool("commandBarTypos") ?? true }
        set { raw["commandBarTypos"] = .bool(newValue) }
    }

    /// A paired browser's bookmarks are a source of the command bar (X9 item 2). Default false.
    public var bookmarksInCommandBar: Bool {
        get { raw.bool("bookmarksInCommandBar") ?? false }
        set { raw["bookmarksInCommandBar"] = .bool(newValue) }
    }

    /// A paired browser's history is a source of the command bar (X9 item 2). Default false.
    public var historyInCommandBar: Bool {
        get { raw.bool("historyInCommandBar") ?? false }
        set { raw["historyInCommandBar"] = .bool(newValue) }
    }

    /// Tabs that only launch another app are archived and closed a minute after they open (X9 item 5). Default false.
    public var closeHandoffTabs: Bool {
        get { raw.bool("closeHandoffTabs") ?? false }
        set { raw["closeHandoffTabs"] = .bool(newValue) }
    }

    /// The user's own hand-off patterns beside the built-in ones: `host/path` with `*` for anything.
    public var handoffPatterns: [String] {
        get { (raw["handoffPatterns"]?.arrayValue ?? []).compactMap(\.stringValue) }
        set { raw["handoffPatterns"] = .array(newValue.map(JSONValue.string)) }
    }

    /// Showing the sidebar by resting the pointer on the screen edge (X5 item 8). Mac and Windows
    /// apps only; needs Accessibility permission. Default false.
    public var sidebarEdgeReveal: Bool {
        get { raw.bool("sidebarEdgeReveal") ?? false }
        set { raw["sidebarEdgeReveal"] = .bool(newValue) }
    }

    /// When each setting last changed, for merging with a paired extension key by key (pairing
    /// protocol, "Loose ends, decided"). Keys are setting names; an entry of `shortcuts` or
    /// `modules` is `shortcuts.<id>` or `modules.<id>`. A key missing here counts as oldest.
    public var settingsUpdatedAt: [String: Date] {
        get {
            var result: [String: Date] = [:]
            for (key, value) in raw["settingsUpdatedAt"]?.objectValue ?? [:] {
                if let time = value.stringValue.flatMap(LifeboatTime.parse) { result[key] = time }
            }
            return result
        }
        set {
            if newValue.isEmpty {
                raw["settingsUpdatedAt"] = nil
            } else {
                raw["settingsUpdatedAt"] = .object(newValue.mapValues { .string(LifeboatTime.format($0)) })
            }
        }
    }

    /// The settings keys whose entries are stamped and merged one by one.
    static let entryMergedKeys: Set<String> = [Key.shortcuts.rawValue, Key.modules.rawValue]
    static let updatedAtKey = "settingsUpdatedAt"

    /// The key, in the form `settingsUpdatedAt` uses, of every setting that differs between two
    /// copies: a setting's name, or `shortcuts.<id>` and `modules.<id>` for one entry of those two.
    static func changedKeys(from old: Settings, to new: Settings) -> [String] {
        var changed: [String] = []
        for key in Set(old.raw.keys).union(new.raw.keys).sorted() where key != updatedAtKey {
            if entryMergedKeys.contains(key) {
                let before = old.raw[key]?.objectValue ?? [:]
                let after = new.raw[key]?.objectValue ?? [:]
                for entry in Set(before.keys).union(after.keys).sorted() where before[entry] != after[entry] {
                    changed.append("\(key).\(entry)")
                }
            } else if old.raw[key] != new.raw[key] {
                changed.append(key)
            }
        }
        return changed
    }

    /// Notes `time` against every setting that differs from `old`. The times `old` held stay.
    mutating func stampChanges(since old: Settings, at time: Date) {
        let changed = Settings.changedKeys(from: old, to: self)
        guard !changed.isEmpty else { return }
        var stamps = settingsUpdatedAt
        for (key, value) in old.settingsUpdatedAt where stamps[key] == nil { stamps[key] = value }
        for key in changed { stamps[key] = time }
        settingsUpdatedAt = stamps
    }

    /// Merges another copy's settings into this one key by key, the later change winning by each
    /// side's `settingsUpdatedAt` (pairing protocol, "Loose ends, decided"). A key missing from a
    /// map counts as oldest. On a tie this copy's value stays, except that a setting this copy
    /// has never held is taken from the other.
    func merging(_ other: Settings) -> Settings {
        var result = self
        let mine = settingsUpdatedAt
        let theirs = other.settingsUpdatedAt
        var stamps = mine
        func take(_ stampKey: String) -> Bool {
            (theirs[stampKey] ?? .distantPast) > (mine[stampKey] ?? .distantPast)
        }
        for key in Set(raw.keys).union(other.raw.keys).sorted() where key != Settings.updatedAtKey {
            if Settings.entryMergedKeys.contains(key) {
                var entries = raw[key]?.objectValue ?? [:]
                let incoming = other.raw[key]?.objectValue ?? [:]
                for entry in Set(entries.keys).union(incoming.keys).sorted() {
                    let stampKey = "\(key).\(entry)"
                    if take(stampKey) {
                        entries[entry] = incoming[entry]
                        stamps[stampKey] = theirs[stampKey]
                    } else if entries[entry] == nil, mine[stampKey] == nil, let value = incoming[entry] {
                        entries[entry] = value
                    }
                }
                if entries.isEmpty, raw[key] == nil, other.raw[key] == nil { continue }
                result.raw[key] = .object(entries)
            } else if take(key) {
                result.raw[key] = other.raw[key]
                stamps[key] = theirs[key]
            } else if raw[key] == nil, mine[key] == nil, let value = other.raw[key] {
                result.raw[key] = value
            }
        }
        result.settingsUpdatedAt = stamps
        return result
    }

    // MARK: Shortcuts

    /// Command id to the stored shortcut string. An empty string means unbound. Commands that are
    /// not listed use their default.
    public var shortcuts: [String: String] {
        get { (raw["shortcuts"]?.objectValue ?? [:]).compactMapValues(\.stringValue) }
        set { raw["shortcuts"] = .object(newValue.mapValues(JSONValue.string)) }
    }

    /// Nil when the command has never been rebound on this device.
    public func storedShortcut(for commandID: String) -> String? {
        raw["shortcuts"]?[commandID]?.stringValue
    }

    /// Stores a binding. Pass nil to go back to the command's default.
    public mutating func setStoredShortcut(_ value: String?, for commandID: String) {
        var object = raw["shortcuts"]?.objectValue ?? [:]
        object[commandID] = value.map(JSONValue.string)
        if object.isEmpty { raw["shortcuts"] = nil } else { raw["shortcuts"] = .object(object) }
    }

    // MARK: Modules

    /// Missing means on.
    public func isEnabled(_ module: FeatureModule) -> Bool {
        raw["modules"]?[module.rawValue]?.boolValue ?? true
    }

    public mutating func setModule(_ module: FeatureModule, enabled: Bool) {
        var object = raw["modules"]?.objectValue ?? [:]
        object[module.rawValue] = .bool(enabled)
        raw["modules"] = .object(object)
    }
}
