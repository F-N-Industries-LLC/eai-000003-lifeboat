import BrowserDriverKit
import Foundation

// The records of shared/schema/backup.schema.json, version 1. Every record keeps the properties it
// does not know in `extra` and writes them back unchanged.

public typealias SpaceID = String
public typealias ItemID = String
public typealias RuleID = String
public typealias BoostID = String

/// A record that reads from and writes to a JSON object without losing unknown properties.
public protocol JSONRecord: Codable, Equatable, Sendable {
    /// Nil when a required property is missing or has the wrong type.
    init?(json: JSONObject)
    var json: JSONObject { get }
}

public extension JSONRecord {
    init(from decoder: Decoder) throws {
        let object = try decoder.singleValueContainer().decode(JSONObject.self)
        guard let value = Self(json: object) else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath, debugDescription: "Not a valid \(Self.self) record."))
        }
        self = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(json)
    }
}

extension JSONObject {
    func string(_ key: String) -> String? { self[key]?.stringValue }
    func number(_ key: String) -> Double? { self[key]?.numberValue }
    func bool(_ key: String) -> Bool? { self[key]?.boolValue }
    func time(_ key: String) -> Date? { self[key]?.stringValue.flatMap(LifeboatTime.parse) }
    func without(_ keys: Set<String>) -> JSONObject { filter { !keys.contains($0.key) } }

    mutating func set(_ key: String, _ value: String?, always: Bool = false) {
        if let value { self[key] = .string(value) } else if always { self[key] = .null }
    }
    mutating func set(_ key: String, _ value: Bool?) { if let value { self[key] = .bool(value) } }
    mutating func set(_ key: String, _ value: Double?) { if let value { self[key] = .double(value) } }
    mutating func set(_ key: String, time value: Date?) {
        if let value { self[key] = .string(LifeboatTime.format(value)) }
    }
}

// MARK: - Space

public enum ArchivePeriod: String, Codable, Sendable, CaseIterable {
    case hours12 = "12h"
    case hours24 = "24h"
    case days7 = "7d"
    case days30 = "30d"
    case never

    /// Seconds without being viewed after which an open tab is due. Nil means never.
    public var seconds: TimeInterval? {
        switch self {
        case .hours12: return 43_200
        case .hours24: return 86_400
        case .days7: return 604_800
        case .days30: return 2_592_000
        case .never: return nil
        }
    }
}

public struct Space: JSONRecord, Identifiable {
    public var id: SpaceID
    public var name: String
    /// `#RRGGBB`.
    public var color: String
    /// One emoji, `symbol:<name>`, or nil.
    public var icon: String?
    public var homeBrowser: BrowserID
    /// Chromium profile directory. Always nil when the home browser cannot target profiles.
    public var profile: String?
    public var profileName: String?
    public var archivePeriod: ArchivePeriod
    public var order: Double
    public var updatedAt: Date?
    public var extra: JSONObject

    public init(id: SpaceID = LifeboatID.make(), name: String, color: String, icon: String? = nil,
                homeBrowser: BrowserID, profile: String? = nil, profileName: String? = nil,
                archivePeriod: ArchivePeriod = .hours12, order: Double, updatedAt: Date? = nil,
                extra: JSONObject = [:]) {
        self.id = id
        self.name = name
        self.color = color
        self.icon = icon
        self.homeBrowser = homeBrowser
        self.profile = profile
        self.profileName = profileName
        self.archivePeriod = archivePeriod
        self.order = order
        self.updatedAt = updatedAt
        self.extra = extra
    }

    private static let known: Set<String> = [
        "id", "name", "color", "icon", "homeBrowser", "profile", "profileName", "archivePeriod", "order", "updatedAt",
    ]

    public init?(json: JSONObject) {
        guard let id = json.string("id"), let name = json.string("name"), let color = json.string("color"),
              let browser = json.string("homeBrowser"),
              let period = json.string("archivePeriod").flatMap(ArchivePeriod.init(rawValue:)),
              let order = json.number("order") else { return nil }
        self.init(id: id, name: name, color: color, icon: json.string("icon"), homeBrowser: BrowserID(browser),
                  profile: json.string("profile"), profileName: json.string("profileName"), archivePeriod: period,
                  order: order, updatedAt: json.time("updatedAt"), extra: json.without(Self.known))
    }

    public var json: JSONObject {
        var object = extra
        object["id"] = .string(id)
        object["name"] = .string(name)
        object["color"] = .string(color)
        object.set("icon", icon, always: true)
        object["homeBrowser"] = .string(homeBrowser.rawValue)
        object.set("profile", profile, always: true)
        object.set("profileName", profileName, always: true)
        object["archivePeriod"] = .string(archivePeriod.rawValue)
        object["order"] = .double(order)
        object.set("updatedAt", time: updatedAt)
        return object
    }
}

// MARK: - Item

public enum ItemKind: String, Codable, Sendable, CaseIterable {
    case favorite
    case pin
    case folder
    case splitPair

    /// Favorites, pins and split pairs hold an address; folders do not.
    public var hasAddress: Bool { self != .folder }
}

public struct Item: JSONRecord, Identifiable {
    public var id: ItemID
    /// Nil for a favorite, which is shared by all Spaces.
    public var spaceId: SpaceID?
    /// The folder this item is in, or nil at the top level of its zone.
    public var parentId: ItemID?
    public var kind: ItemKind
    /// The page title last seen, or the folder name.
    public var title: String
    /// A name the user typed. It wins over `title` and survives page title changes.
    public var customTitle: String?
    public var url: String?
    public var secondUrl: String?
    public var secondTitle: String?
    public var icon: String?
    public var collapsed: Bool?
    public var peekDisabled: Bool?
    public var order: Double
    public var updatedAt: Date?
    public var extra: JSONObject

    public init(id: ItemID = LifeboatID.make(), spaceId: SpaceID?, parentId: ItemID? = nil, kind: ItemKind,
                title: String, customTitle: String? = nil, url: String? = nil, secondUrl: String? = nil,
                secondTitle: String? = nil, icon: String? = nil, collapsed: Bool? = nil, peekDisabled: Bool? = nil,
                order: Double, updatedAt: Date? = nil, extra: JSONObject = [:]) {
        self.id = id
        self.spaceId = spaceId
        self.parentId = parentId
        self.kind = kind
        self.title = title
        self.customTitle = customTitle
        self.url = url
        self.secondUrl = secondUrl
        self.secondTitle = secondTitle
        self.icon = icon
        self.collapsed = collapsed
        self.peekDisabled = peekDisabled
        self.order = order
        self.updatedAt = updatedAt
        self.extra = extra
    }

    private static let known: Set<String> = [
        "id", "spaceId", "parentId", "kind", "title", "customTitle", "url", "secondUrl", "secondTitle", "icon",
        "collapsed", "peekDisabled", "order", "updatedAt",
    ]

    public init?(json: JSONObject) {
        guard let id = json.string("id"), let kind = json.string("kind").flatMap(ItemKind.init(rawValue:)),
              let title = json.string("title"), let order = json.number("order") else { return nil }
        self.init(id: id, spaceId: json.string("spaceId"), parentId: json.string("parentId"), kind: kind,
                  title: title, customTitle: json.string("customTitle"), url: json.string("url"),
                  secondUrl: json.string("secondUrl"), secondTitle: json.string("secondTitle"),
                  icon: json.string("icon"), collapsed: json.bool("collapsed"),
                  peekDisabled: json.bool("peekDisabled"), order: order, updatedAt: json.time("updatedAt"),
                  extra: json.without(Self.known))
    }

    public var json: JSONObject {
        var object = extra
        object["id"] = .string(id)
        object.set("spaceId", spaceId, always: true)
        object.set("parentId", parentId, always: true)
        object["kind"] = .string(kind.rawValue)
        object["title"] = .string(title)
        object.set("customTitle", customTitle, always: true)
        object.set("url", url, always: true)
        object.set("secondUrl", secondUrl)
        object.set("secondTitle", secondTitle)
        object.set("icon", icon)
        object.set("collapsed", collapsed)
        object.set("peekDisabled", peekDisabled)
        object["order"] = .double(order)
        object.set("updatedAt", time: updatedAt)
        return object
    }

    /// What the sidebar shows: the custom name if there is one, else the page title, else the address.
    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        if !title.isEmpty { return title }
        return url ?? ""
    }

    public var isCollapsed: Bool { collapsed ?? false }
    public var isFolder: Bool { kind == .folder }
}

// MARK: - Routing rule

public enum RuleMatchType: String, Codable, Sendable, CaseIterable {
    case contains
    case startsWith
    case hostIs
    case hostEndsWith
    case regex
}

public enum RuleDestinationKind: String, Codable, Sendable, CaseIterable {
    case space
    case browser
    case profile
    case miniWindow
}

/// Where a rule sends a link, in typed form.
public enum RuleDestination: Hashable, Sendable {
    case space(SpaceID)
    case browser(BrowserID)
    case profile(browser: BrowserID, directory: String)
    case miniWindow

    public var kind: RuleDestinationKind {
        switch self {
        case .space: return .space
        case .browser: return .browser
        case .profile: return .profile
        case .miniWindow: return .miniWindow
        }
    }

    /// The `destinationValue` string of the data file.
    public var value: String? {
        switch self {
        case .space(let id): return id
        case .browser(let id): return id.rawValue
        case .profile(let browser, let directory): return "\(browser.rawValue):\(directory)"
        case .miniWindow: return nil
        }
    }

    public init?(kind: RuleDestinationKind, value: String?) {
        switch kind {
        case .miniWindow:
            self = .miniWindow
        case .space:
            guard let value, !value.isEmpty else { return nil }
            self = .space(value)
        case .browser:
            guard let value, !value.isEmpty else { return nil }
            self = .browser(BrowserID(value))
        case .profile:
            guard let value, let colon = value.firstIndex(of: ":") else { return nil }
            let browser = String(value[..<colon])
            let directory = String(value[value.index(after: colon)...])
            guard !browser.isEmpty, !directory.isEmpty else { return nil }
            self = .profile(browser: BrowserID(browser), directory: directory)
        }
    }
}

public struct RoutingRule: JSONRecord, Identifiable {
    public var id: RuleID
    public var matchType: RuleMatchType
    /// May be empty only when `sourceApp` is set; the rule then matches every address from that app.
    public var matchValue: String
    /// Bundle identifier or display name of the app the link came from.
    public var sourceApp: String?
    public var destinationKind: RuleDestinationKind
    public var destinationValue: String?
    public var enabled: Bool
    public var order: Double
    public var updatedAt: Date?
    public var extra: JSONObject

    public init(id: RuleID = LifeboatID.make(), matchType: RuleMatchType, matchValue: String, sourceApp: String? = nil,
                destination: RuleDestination, enabled: Bool = true, order: Double, updatedAt: Date? = nil,
                extra: JSONObject = [:]) {
        self.init(id: id, matchType: matchType, matchValue: matchValue, sourceApp: sourceApp,
                  destinationKind: destination.kind, destinationValue: destination.value, enabled: enabled,
                  order: order, updatedAt: updatedAt, extra: extra)
    }

    public init(id: RuleID, matchType: RuleMatchType, matchValue: String, sourceApp: String?,
                destinationKind: RuleDestinationKind, destinationValue: String?, enabled: Bool, order: Double,
                updatedAt: Date?, extra: JSONObject) {
        self.id = id
        self.matchType = matchType
        self.matchValue = matchValue
        self.sourceApp = sourceApp
        self.destinationKind = destinationKind
        self.destinationValue = destinationValue
        self.enabled = enabled
        self.order = order
        self.updatedAt = updatedAt
        self.extra = extra
    }

    private static let known: Set<String> = [
        "id", "matchType", "matchValue", "sourceApp", "destinationKind", "destinationValue", "enabled", "order",
        "updatedAt",
    ]

    public init?(json: JSONObject) {
        guard let id = json.string("id"),
              let matchType = json.string("matchType").flatMap(RuleMatchType.init(rawValue:)),
              let matchValue = json.string("matchValue"),
              let kind = json.string("destinationKind").flatMap(RuleDestinationKind.init(rawValue:)),
              let enabled = json.bool("enabled"), let order = json.number("order") else { return nil }
        self.init(id: id, matchType: matchType, matchValue: matchValue, sourceApp: json.string("sourceApp"),
                  destinationKind: kind, destinationValue: json.string("destinationValue"), enabled: enabled,
                  order: order, updatedAt: json.time("updatedAt"), extra: json.without(Self.known))
    }

    public var json: JSONObject {
        var object = extra
        object["id"] = .string(id)
        object["matchType"] = .string(matchType.rawValue)
        object["matchValue"] = .string(matchValue)
        object.set("sourceApp", sourceApp, always: true)
        object["destinationKind"] = .string(destinationKind.rawValue)
        object.set("destinationValue", destinationValue, always: true)
        object["enabled"] = .bool(enabled)
        object["order"] = .double(order)
        object.set("updatedAt", time: updatedAt)
        return object
    }

    /// Nil when the stored kind and value do not fit together (a `space` rule with no id, for example).
    public var destination: RuleDestination? {
        get { RuleDestination(kind: destinationKind, value: destinationValue) }
        set {
            guard let newValue else { return }
            destinationKind = newValue.kind
            destinationValue = newValue.value
        }
    }
}

public enum RoutingFallbackKind: String, Codable, Sendable, CaseIterable {
    case miniWindow
    case activeSpace
}

public struct RoutingFallback: JSONRecord {
    public var kind: RoutingFallbackKind
    public var extra: JSONObject

    public init(kind: RoutingFallbackKind = .miniWindow, extra: JSONObject = [:]) {
        self.kind = kind
        self.extra = extra
    }

    public init?(json: JSONObject) {
        guard let kind = json.string("kind").flatMap(RoutingFallbackKind.init(rawValue:)) else { return nil }
        self.init(kind: kind, extra: json.without(["kind"]))
    }

    public var json: JSONObject {
        var object = extra
        object["kind"] = .string(kind.rawValue)
        return object
    }
}

// MARK: - Boost

public struct Boost: JSONRecord, Identifiable {
    public var id: BoostID
    /// Host name, lowercase, without `www.`.
    public var site: String
    public var enabled: Bool
    public var tint: String?
    /// `light`, `dark` or nil.
    public var colorScheme: String?
    public var font: String?
    /// Percent of the page's own size. 100 means unchanged.
    public var textSize: Double?
    public var hiddenElements: [String]?
    public var css: String?
    public var javascript: String?
    public var javascriptEnabled: Bool?
    public var updatedAt: Date?
    public var extra: JSONObject

    public init(id: BoostID = LifeboatID.make(), site: String, enabled: Bool = true, tint: String? = nil,
                colorScheme: String? = nil, font: String? = nil, textSize: Double? = nil,
                hiddenElements: [String]? = nil, css: String? = nil, javascript: String? = nil,
                javascriptEnabled: Bool? = nil, updatedAt: Date? = nil, extra: JSONObject = [:]) {
        self.id = id
        self.site = site
        self.enabled = enabled
        self.tint = tint
        self.colorScheme = colorScheme
        self.font = font
        self.textSize = textSize
        self.hiddenElements = hiddenElements
        self.css = css
        self.javascript = javascript
        self.javascriptEnabled = javascriptEnabled
        self.updatedAt = updatedAt
        self.extra = extra
    }

    private static let known: Set<String> = [
        "id", "site", "enabled", "tint", "colorScheme", "font", "textSize", "hiddenElements", "css", "javascript",
        "javascriptEnabled", "updatedAt",
    ]

    public init?(json: JSONObject) {
        guard let id = json.string("id"), let site = json.string("site"), let enabled = json.bool("enabled")
        else { return nil }
        self.init(id: id, site: site, enabled: enabled, tint: json.string("tint"),
                  colorScheme: json.string("colorScheme"), font: json.string("font"),
                  textSize: json.number("textSize"),
                  hiddenElements: json["hiddenElements"]?.arrayValue?.compactMap(\.stringValue),
                  css: json.string("css"), javascript: json.string("javascript"),
                  javascriptEnabled: json.bool("javascriptEnabled"), updatedAt: json.time("updatedAt"),
                  extra: json.without(Self.known))
    }

    public var json: JSONObject {
        var object = extra
        object["id"] = .string(id)
        object["site"] = .string(site)
        object["enabled"] = .bool(enabled)
        object.set("tint", tint)
        object.set("colorScheme", colorScheme)
        object.set("font", font)
        object.set("textSize", textSize)
        if let hiddenElements { object["hiddenElements"] = .array(hiddenElements.map(JSONValue.string)) }
        object.set("css", css)
        object.set("javascript", javascript)
        object.set("javascriptEnabled", javascriptEnabled)
        object.set("updatedAt", time: updatedAt)
        return object
    }

    public var isJavaScriptEnabled: Bool { javascriptEnabled ?? false }
}

// MARK: - Archive entry and tombstone

public enum ArchiveReason: String, Codable, Sendable, CaseIterable {
    case auto
    case manual
    case clear
    case spaceDeleted
    case miniWindow
}

public struct ArchiveEntry: JSONRecord, Identifiable {
    public var id: String
    public var title: String
    public var url: String
    public var spaceId: SpaceID?
    /// Kept so an entry stays readable after its Space is deleted.
    public var spaceName: String?
    public var browser: BrowserID?
    public var closedAt: Date
    public var reason: ArchiveReason
    public var extra: JSONObject

    public init(id: String = LifeboatID.make(), title: String, url: String, spaceId: SpaceID?, spaceName: String?,
                browser: BrowserID?, closedAt: Date, reason: ArchiveReason, extra: JSONObject = [:]) {
        self.id = id
        self.title = title
        self.url = url
        self.spaceId = spaceId
        self.spaceName = spaceName
        self.browser = browser
        self.closedAt = closedAt
        self.reason = reason
        self.extra = extra
    }

    private static let known: Set<String> = [
        "id", "title", "url", "spaceId", "spaceName", "browser", "closedAt", "reason",
    ]

    public init?(json: JSONObject) {
        guard let id = json.string("id"), let title = json.string("title"), let url = json.string("url"),
              let closedAt = json.time("closedAt"),
              let reason = json.string("reason").flatMap(ArchiveReason.init(rawValue:)) else { return nil }
        self.init(id: id, title: title, url: url, spaceId: json.string("spaceId"),
                  spaceName: json.string("spaceName"), browser: json.string("browser").map { BrowserID($0) },
                  closedAt: closedAt, reason: reason, extra: json.without(Self.known))
    }

    public var json: JSONObject {
        var object = extra
        object["id"] = .string(id)
        object["title"] = .string(title)
        object["url"] = .string(url)
        object.set("spaceId", spaceId, always: true)
        object.set("spaceName", spaceName, always: true)
        object.set("browser", browser?.rawValue, always: true)
        object["closedAt"] = .string(LifeboatTime.format(closedAt))
        object["reason"] = .string(reason.rawValue)
        return object
    }
}

/// An id deleted since it was last shared, so a Merge or a paired sync does not bring it back.
public struct Tombstone: JSONRecord, Identifiable {
    public var id: String
    public var deletedAt: Date
    public var extra: JSONObject

    public init(id: String, deletedAt: Date, extra: JSONObject = [:]) {
        self.id = id
        self.deletedAt = deletedAt
        self.extra = extra
    }

    public init?(json: JSONObject) {
        guard let id = json.string("id"), let deletedAt = json.time("deletedAt") else { return nil }
        self.init(id: id, deletedAt: deletedAt, extra: json.without(["id", "deletedAt"]))
    }

    public var json: JSONObject {
        var object = extra
        object["id"] = .string(id)
        object["deletedAt"] = .string(LifeboatTime.format(deletedAt))
        return object
    }
}
