import BrowserDriverKit
import Foundation

/// The one data document: Spaces, items, rules, the fallback, Boosts and settings. The file on
/// disk, the backup file and the pairing payload are all this shape (shared/schema/backup.schema.json).
public struct LifeboatDocument: JSONRecord {
    public static let format = "lifeboat-backup"
    /// The schema version this build reads and writes.
    public static let currentVersion = 1

    public var version: Int
    public var exportedAt: Date
    /// `{ "product": "mac", "version": "1.0.0" }` plus anything else the writer added.
    public var app: JSONObject?
    public var spaces: [Space]
    public var items: [Item]
    public var rules: [RoutingRule]
    public var routingFallback: RoutingFallback
    public var boosts: [Boost]
    public var settings: Settings
    /// Present only in a file exported with "include the archive".
    public var archive: [ArchiveEntry]?
    public var tombstones: [Tombstone]
    public var extra: JSONObject

    public init(version: Int = LifeboatDocument.currentVersion, exportedAt: Date = Date(timeIntervalSince1970: 0),
                app: JSONObject? = nil, spaces: [Space] = [], items: [Item] = [], rules: [RoutingRule] = [],
                routingFallback: RoutingFallback = RoutingFallback(), boosts: [Boost] = [],
                settings: Settings = Settings(), archive: [ArchiveEntry]? = nil, tombstones: [Tombstone] = [],
                extra: JSONObject = [:]) {
        self.version = version
        self.exportedAt = exportedAt
        self.app = app
        self.spaces = spaces
        self.items = items
        self.rules = rules
        self.routingFallback = routingFallback
        self.boosts = boosts
        self.settings = settings
        self.archive = archive
        self.tombstones = tombstones
        self.extra = extra
    }

    private static let known: Set<String> = [
        "format", "version", "exportedAt", "app", "spaces", "items", "rules", "routingFallback", "boosts",
        "settings", "archive", "tombstones",
    ]

    /// Reads a document that has already passed `BackupValidator`. Nil if a record does not fit.
    public init?(json: JSONObject) {
        guard json.string("format") == Self.format, let version = json["version"]?.integerValue,
              let exportedAt = json.time("exportedAt"),
              let fallback = json["routingFallback"]?.objectValue.flatMap(RoutingFallback.init(json:)),
              let settings = json["settings"]?.objectValue,
              let spaces = Self.records(json["spaces"], as: Space.self),
              let items = Self.records(json["items"], as: Item.self),
              let rules = Self.records(json["rules"], as: RoutingRule.self) else { return nil }
        var boosts: [Boost] = []
        if let value = json["boosts"] {
            guard let parsed = Self.records(value, as: Boost.self) else { return nil }
            boosts = parsed
        }
        var archive: [ArchiveEntry]?
        if let value = json["archive"] {
            guard let parsed = Self.records(value, as: ArchiveEntry.self) else { return nil }
            archive = parsed
        }
        var tombstones: [Tombstone] = []
        if let value = json["tombstones"] {
            guard let parsed = Self.records(value, as: Tombstone.self) else { return nil }
            tombstones = parsed
        }
        self.init(version: Int(version), exportedAt: exportedAt, app: json["app"]?.objectValue, spaces: spaces,
                  items: items, rules: rules, routingFallback: fallback, boosts: boosts,
                  settings: Settings(raw: settings), archive: archive, tombstones: tombstones,
                  extra: json.without(Self.known))
    }

    private static func records<R: JSONRecord>(_ value: JSONValue?, as type: R.Type) -> [R]? {
        guard let array = value?.arrayValue else { return nil }
        var result: [R] = []
        result.reserveCapacity(array.count)
        for element in array {
            guard let object = element.objectValue, let record = R(json: object) else { return nil }
            result.append(record)
        }
        return result
    }

    public var json: JSONObject {
        var object = extra
        object["format"] = .string(Self.format)
        object["version"] = .int(Int64(version))
        object["exportedAt"] = .string(LifeboatTime.format(exportedAt))
        if let app { object["app"] = .object(app) }
        object["spaces"] = .array(spaces.map { .object($0.json) })
        object["items"] = .array(items.map { .object($0.json) })
        object["rules"] = .array(rules.map { .object($0.json) })
        object["routingFallback"] = .object(routingFallback.json)
        if !boosts.isEmpty { object["boosts"] = .array(boosts.map { .object($0.json) }) }
        object["settings"] = .object(settings.json)
        if let archive { object["archive"] = .array(archive.map { .object($0.json) }) }
        if !tombstones.isEmpty { object["tombstones"] = .array(tombstones.map { .object($0.json) }) }
        return object
    }

    public func serialized() -> Data { JSONValue.object(json).serialized() }
}

// MARK: - Queries

public extension LifeboatDocument {
    /// The deepest a folder may sit: a folder inside a folder inside a folder.
    static let maximumFolderDepth = 3
    /// The Favorites grid holds this many.
    static let maximumFavorites = 12

    var sortedSpaces: [Space] { spaces.sorted(by: Self.byOrder) }
    var sortedRules: [RoutingRule] { rules.sorted(by: Self.byOrder) }

    func space(_ id: SpaceID?) -> Space? {
        guard let id else { return nil }
        return spaces.first { $0.id == id }
    }

    func item(_ id: ItemID?) -> Item? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    func rule(_ id: RuleID) -> RoutingRule? { rules.first { $0.id == id } }

    /// Every favorite, in order. The grid shows the first twelve.
    var favorites: [Item] {
        items.filter { $0.kind == .favorite }.sorted(by: Self.byOrder)
    }

    /// The items directly inside `parent` (nil for the top level) of a Space's Pinned zone, in order.
    func children(of parent: ItemID?, in space: SpaceID) -> [Item] {
        items.filter { $0.spaceId == space && $0.kind != .favorite && $0.parentId == parent }
            .sorted(by: Self.byOrder)
    }

    /// 1 for a top-level folder, 2 for a folder inside it, and so on. 0 for nil.
    func depth(ofFolder id: ItemID?) -> Int {
        var depth = 0
        var current = id
        var seen: Set<ItemID> = []
        while let folderID = current, seen.insert(folderID).inserted, let folder = item(folderID) {
            depth += 1
            current = folder.parentId
        }
        return depth
    }

    /// How many folder levels there are below and including this folder. 1 for a folder with no folders inside.
    func height(ofFolder id: ItemID) -> Int {
        let inner = items.filter { $0.parentId == id && $0.kind == .folder }
        return 1 + (inner.map { height(ofFolder: $0.id) }.max() ?? 0)
    }

    /// The item and everything inside it.
    func subtree(of id: ItemID) -> [Item] {
        guard let root = item(id) else { return [] }
        var result = [root]
        var queue = [id]
        var seen: Set<ItemID> = [id]
        while let next = queue.popLast() {
            for child in items where child.parentId == next && seen.insert(child.id).inserted {
                result.append(child)
                queue.append(child.id)
            }
        }
        return result
    }

    /// The titles of the folders an item is inside, outermost first.
    func folderPath(of item: Item) -> [String] {
        var path: [String] = []
        var current = item.parentId
        var seen: Set<ItemID> = []
        while let folderID = current, seen.insert(folderID).inserted, let folder = self.item(folderID) {
            path.insert(folder.title, at: 0)
            current = folder.parentId
        }
        return path
    }

    /// An order value that sorts after every existing Space.
    var nextSpaceOrder: Double { (spaces.map(\.order).max() ?? 0) + 1 }
    var nextRuleOrder: Double { (rules.map(\.order).max() ?? 0) + 1 }

    /// An order value that sorts after every sibling in the same zone.
    func nextItemOrder(space: SpaceID?, parent: ItemID?, favorite: Bool) -> Double {
        let siblings = items.filter {
            favorite ? $0.kind == .favorite : ($0.kind != .favorite && $0.spaceId == space && $0.parentId == parent)
        }
        return (siblings.map(\.order).max() ?? 0) + 1
    }

    internal static func byOrder(_ a: Space, _ b: Space) -> Bool { a.order != b.order ? a.order < b.order : a.id < b.id }
    internal static func byOrder(_ a: Item, _ b: Item) -> Bool { a.order != b.order ? a.order < b.order : a.id < b.id }
    internal static func byOrder(_ a: RoutingRule, _ b: RoutingRule) -> Bool {
        a.order != b.order ? a.order < b.order : a.id < b.id
    }
}

// MARK: - Address normalisation

/// Address normalisation of shared/schema/README.md. Used for matching only, never for storage.
public enum AddressNormalizer {
    /// Lowercases the scheme and host, drops a leading `www.`, the fragment and one trailing `/`
    /// of the path, and keeps the query. `http` and `https` stay different addresses.
    public static func normalize(_ address: String) -> String {
        var rest = Substring(address.trimmingCharacters(in: .whitespacesAndNewlines))
        if let hash = rest.firstIndex(of: "#") { rest = rest[..<hash] }

        guard let schemeEnd = rest.range(of: "://") else {
            // No authority part ("mailto:someone@example.com"): only the scheme can be lowercased.
            if let colon = rest.firstIndex(of: ":"), rest[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }) {
                return rest[..<colon].lowercased() + rest[colon...]
            }
            return String(rest)
        }
        let scheme = rest[..<schemeEnd.lowerBound].lowercased()
        rest = rest[schemeEnd.upperBound...]

        var query: Substring?
        if let mark = rest.firstIndex(of: "?") {
            query = rest[rest.index(after: mark)...]
            rest = rest[..<mark]
        }
        var authority = rest
        var path = Substring()
        if let slash = rest.firstIndex(of: "/") {
            authority = rest[..<slash]
            path = rest[slash...]
        }
        if path.hasSuffix("/") { path = path.dropLast() }

        var userInfo = ""
        var host = authority.lowercased()
        if let at = authority.lastIndex(of: "@") {
            userInfo = String(authority[...at])
            host = authority[authority.index(after: at)...].lowercased()
        }
        if host.hasPrefix("www.") { host.removeFirst(4) }

        var result = scheme + "://" + userInfo + host + path
        if let query { result += "?" + query }
        return result
    }

    /// The host of an address, lowercased, or nil when there is none to parse.
    public static func host(of address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeEnd = trimmed.range(of: "://") else { return nil }
        var rest = trimmed[schemeEnd.upperBound...]
        if let end = rest.firstIndex(where: { "/?#".contains($0) }) { rest = rest[..<end] }
        if let at = rest.lastIndex(of: "@") { rest = rest[rest.index(after: at)...] }
        if rest.hasPrefix("[") {
            // IPv6 literal: keep the brackets, drop the port after them.
            guard let close = rest.firstIndex(of: "]") else { return nil }
            let literal = rest[...close]
            let inner = literal.dropFirst().dropLast()
            guard !inner.isEmpty, inner.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) else { return nil }
            return literal.lowercased()
        }
        if let colon = rest.lastIndex(of: ":") { rest = rest[..<colon] }
        let forbidden = "()[]<>\\\"{}|^` "
        guard !rest.isEmpty, !rest.contains(where: { $0.isWhitespace || forbidden.contains($0) }) else { return nil }
        return rest.lowercased()
    }

    /// The host in the ASCII form the URL standard gives it (Punycode for labels beyond ASCII,
    /// an IPv6 literal in brackets): what host routing rules compare.
    public static func asciiHost(of address: String) -> String? {
        guard let host = host(of: address) else { return nil }
        return HostASCII.ascii(host) ?? host
    }

    /// The host without a leading `www.`.
    public static func site(of address: String) -> String? {
        guard var host = host(of: address) else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// True for an address that holds nothing to lose: no address at all, or a browser's blank or
    /// new-tab page (about:blank, chrome://newtab/, edge://newtab/, Safari's Favorites page...).
    public static func isBlankPage(_ address: String) -> Bool {
        let lower = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        var bare = lower
        if let hash = bare.firstIndex(of: "#") { bare = String(bare[..<hash]) }
        while bare.hasSuffix("/") { bare.removeLast() }
        if ["about:blank", "about:newtab", "about:home", "about:srcdoc", "favorites:", "favorites://", "topsites:", "topsites://",
            "chrome-search://local-ntp/local-ntp.html", "chrome://startpageshared", "opera://startpage", "vivaldi://startpage",
            "edge://home"].contains(bare) {
            return true
        }
        // chrome://newtab, brave://newtab, edge://newtab, vivaldi://newtab, chrome://new-tab-page and
        // the like, in any member of the Chromium family.
        guard let schemeEnd = bare.range(of: "://") else { return false }
        let page = bare[schemeEnd.upperBound...]
        return page == "newtab" || page == "new-tab-page" || page == "new-tab-page-third-party"
    }

    /// True for an address a tab Lifeboat closes must be archived with: anything but a blank page.
    /// A local file or a browser's own page (chrome://settings) is archived too, so that no tab
    /// Lifeboat closes is ever lost (constitution principle 8); only the automatic check keeps to
    /// web addresses.
    public static func isArchivable(_ address: String) -> Bool { !isBlankPage(address) }

    /// True for http and https addresses: the ones Lifeboat can pin, route and archive by itself.
    public static func isWebAddress(_ address: String) -> Bool {
        let lower = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }
}
