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
        }
    }
}

public enum Appearance: String, Codable, Sendable, CaseIterable {
    case system, light, dark
}

public enum SidebarMode: String, Codable, Sendable, CaseIterable {
    case floating, dockedLeft, dockedRight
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
