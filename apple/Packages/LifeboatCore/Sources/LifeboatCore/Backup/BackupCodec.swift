import Foundation

/// Why a backup file was refused. The cases are tested in this order and the first that applies wins
/// (shared/fixtures/backup/README.md).
public enum BackupRefusal: String, Sendable, CaseIterable {
    /// The bytes are not a JSON document.
    case notJson
    /// The document is not an object, or `format` is not `lifeboat-backup`.
    case wrongFormat
    /// `version` is a whole number greater than the one this build reads.
    case newerVersion
    /// Anything else the schema rejects.
    case wrongShape
    /// An item names a Space or a folder that is not in the file.
    case danglingReference
}

public struct BackupError: Error, Equatable, Sendable {
    public var reason: BackupRefusal
    /// What exactly was wrong, for logs and bug reports.
    public var detail: String

    public init(_ reason: BackupRefusal, _ detail: String = "") {
        self.reason = reason
        self.detail = detail
    }

    public static let newerVersionMessage =
        "This file was made by a newer version of Lifeboat. Update Lifeboat and try again."

    /// The sentence shown to the user. Nothing on the device has changed when it is shown.
    public var message: String {
        switch reason {
        case .notJson: return "This file is damaged or incomplete, so it could not be read. Nothing was changed."
        case .wrongFormat: return "This is not a Lifeboat backup file. Nothing was changed."
        case .newerVersion: return Self.newerVersionMessage
        case .wrongShape:
            return "This backup file is damaged: part of it is missing or has the wrong form. Nothing was changed."
        case .danglingReference:
            return "This backup file is damaged: an item points to a Space or folder that is not in the file. Nothing was changed."
        }
    }
}

/// One step of the upgrade path for older files: turns a document of `fromVersion` into the next version.
public struct BackupMigration: Sendable {
    public var fromVersion: Int
    public var upgrade: @Sendable (inout JSONObject) throws -> Void

    public init(fromVersion: Int, upgrade: @escaping @Sendable (inout JSONObject) throws -> Void) {
        self.fromVersion = fromVersion
        self.upgrade = upgrade
    }
}

/// Reads backup files: refuses what it must, upgrades older versions in memory, and hands back a
/// document that passed the schema and the reference checks.
public struct BackupCodec: Sendable {
    /// The version this reader knows. Anything greater is refused.
    public var currentVersion: Int
    public var migrations: [BackupMigration]

    public init(currentVersion: Int = LifeboatDocument.currentVersion, migrations: [BackupMigration] = []) {
        self.currentVersion = currentVersion
        self.migrations = migrations
    }

    /// Version 1 is the first version, so there is nothing to upgrade from yet.
    public static let standard = BackupCodec()

    public func decode(_ data: Data) throws(BackupError) -> LifeboatDocument {
        let value: JSONValue
        do {
            value = try JSONValue.parse(data)
        } catch {
            throw BackupError(.notJson, error.message)
        }
        return try decode(value)
    }

    public func decode(_ value: JSONValue) throws(BackupError) -> LifeboatDocument {
        guard var object = value.objectValue else { throw BackupError(.wrongFormat, "The document is not an object.") }
        guard object.string("format") == LifeboatDocument.format else {
            throw BackupError(.wrongFormat, "format is not \(LifeboatDocument.format).")
        }
        // The version is checked before the shape, so a newer file with a layout this build cannot
        // read still gets the "newer version" message and not "damaged".
        if let version = object["version"]?.integerValue, version > Int64(currentVersion) {
            throw BackupError(.newerVersion, "version \(version) is newer than \(currentVersion).")
        }
        guard var version = object["version"]?.integerValue.map(Int.init) else {
            throw BackupError(.wrongShape, "version is not a whole number.")
        }
        while version < currentVersion {
            guard let step = migrations.first(where: { $0.fromVersion == version }) else {
                throw BackupError(.wrongShape, "There is no upgrade from version \(version).")
            }
            do {
                try step.upgrade(&object)
            } catch {
                throw BackupError(.wrongShape, "The upgrade from version \(version) failed: \(error)")
            }
            version += 1
            object["version"] = .int(Int64(version))
        }
        if let violation = BackupValidator.firstViolation(in: object) {
            throw BackupError(.wrongShape, violation)
        }
        guard var document = LifeboatDocument(json: object) else {
            throw BackupError(.wrongShape, "A record could not be read.")
        }
        if let dangling = BackupValidator.firstDanglingReference(in: document) {
            throw BackupError(.danglingReference, dangling)
        }
        // A favorite is shared by all Spaces and sits in no folder, whatever the file says.
        for index in document.items.indices where document.items[index].kind == .favorite {
            document.items[index].spaceId = nil
            document.items[index].parentId = nil
        }
        return document
    }
}

/// The checks of shared/schema/backup.schema.json, written out by hand. Unknown properties are
/// never a violation.
public enum BackupValidator {
    /// Nil when the object fits the schema. Otherwise one sentence naming the first thing that does not.
    public static func firstViolation(in root: JSONObject) -> String? {
        var checker = Checker()
        checker.root(root)
        return checker.violation
    }

    /// The schema cannot say that an item's Space and folder must exist, so this does.
    public static func firstDanglingReference(in document: LifeboatDocument) -> String? {
        let spaceIDs = Set(document.spaces.map(\.id))
        var folders: [ItemID: Item] = [:]
        for item in document.items where item.kind == .folder { folders[item.id] = item }
        for item in document.items where item.kind != .favorite {
            guard let spaceID = item.spaceId, spaceIDs.contains(spaceID) else {
                return "Item \(item.id) names a Space that is not in the file."
            }
            var parent = item.parentId
            var seen: Set<ItemID> = [item.id]
            while let parentID = parent {
                guard let folder = folders[parentID], folder.spaceId == spaceID else {
                    return "Item \(item.id) names a folder that is not in its Space."
                }
                guard seen.insert(parentID).inserted else {
                    return "Item \(item.id) is inside a folder that is inside itself."
                }
                parent = folder.parentId
            }
        }
        return nil
    }

    private struct Checker {
        var violation: String?

        mutating func fail(_ message: String) {
            if violation == nil { violation = message }
        }

        mutating func root(_ object: JSONObject) {
            for key in ["format", "version", "exportedAt", "spaces", "items", "rules", "routingFallback", "settings"]
            where object[key] == nil {
                fail("\(key) is missing.")
            }
            guard violation == nil else { return }
            if let version = object["version"]?.integerValue {
                if version < 1 { fail("version is below 1.") }
            } else {
                fail("version is not a whole number.")
            }
            time(object["exportedAt"], "exportedAt")
            if let app = object["app"] {
                if let app = app.objectValue {
                    if let product = app["product"] { oneOf(product, ["mac", "extension", "windows"], "app.product") }
                    if let version = app["version"], version.stringValue == nil { fail("app.version is not text.") }
                } else {
                    fail("app is not an object.")
                }
            }
            array(object["spaces"], "spaces") { $0.space($1, $2) }
            array(object["items"], "items") { $0.item($1, $2) }
            array(object["rules"], "rules") { $0.rule($1, $2) }
            if let fallback = object["routingFallback"]?.objectValue {
                required(fallback, ["kind"], "routingFallback")
                if let kind = fallback["kind"] { oneOf(kind, ["miniWindow", "activeSpace"], "routingFallback.kind") }
            } else {
                fail("routingFallback is not an object.")
            }
            if object["boosts"] != nil { array(object["boosts"], "boosts") { $0.boost($1, $2) } }
            if let settings = object["settings"]?.objectValue {
                self.settings(settings)
            } else {
                fail("settings is not an object.")
            }
            if object["archive"] != nil { array(object["archive"], "archive") { $0.archiveEntry($1, $2) } }
            if object["tombstones"] != nil {
                array(object["tombstones"], "tombstones") { checker, tombstone, path in
                    checker.required(tombstone, ["id", "deletedAt"], path)
                    checker.id(tombstone["id"], "\(path).id")
                    checker.time(tombstone["deletedAt"], "\(path).deletedAt")
                }
            }
        }

        mutating func space(_ space: JSONObject, _ path: String) {
            required(space, ["id", "name", "color", "homeBrowser", "archivePeriod", "order"], path)
            id(space["id"], "\(path).id")
            if let name = space["name"] {
                if let name = name.stringValue {
                    if name.isEmpty { fail("\(path).name is empty.") }
                } else {
                    fail("\(path).name is not text.")
                }
            }
            color(space["color"], "\(path).color", nullable: false)
            nullableString(space["icon"], "\(path).icon")
            browser(space["homeBrowser"], "\(path).homeBrowser", nullable: false)
            nullableString(space["profile"], "\(path).profile")
            nullableString(space["profileName"], "\(path).profileName")
            if let period = space["archivePeriod"] { oneOf(period, ArchivePeriod.allCases.map(\.rawValue), "\(path).archivePeriod") }
            number(space["order"], "\(path).order")
            optionalTime(space["updatedAt"], "\(path).updatedAt")
        }

        mutating func item(_ item: JSONObject, _ path: String) {
            required(item, ["id", "kind", "title", "order"], path)
            id(item["id"], "\(path).id")
            nullableID(item["spaceId"], "\(path).spaceId")
            nullableID(item["parentId"], "\(path).parentId")
            if let kind = item["kind"] { oneOf(kind, ItemKind.allCases.map(\.rawValue), "\(path).kind") }
            if let title = item["title"], title.stringValue == nil { fail("\(path).title is not text.") }
            for key in ["customTitle", "url", "secondUrl", "secondTitle", "icon"] {
                nullableString(item[key], "\(path).\(key)")
            }
            for key in ["collapsed", "peekDisabled"] { optionalBool(item[key], "\(path).\(key)") }
            number(item["order"], "\(path).order")
            optionalTime(item["updatedAt"], "\(path).updatedAt")
        }

        mutating func rule(_ rule: JSONObject, _ path: String) {
            required(rule, ["id", "matchType", "matchValue", "destinationKind", "enabled", "order"], path)
            id(rule["id"], "\(path).id")
            if let type = rule["matchType"] { oneOf(type, RuleMatchType.allCases.map(\.rawValue), "\(path).matchType") }
            if let value = rule["matchValue"], value.stringValue == nil { fail("\(path).matchValue is not text.") }
            nullableString(rule["sourceApp"], "\(path).sourceApp")
            if let kind = rule["destinationKind"] {
                oneOf(kind, RuleDestinationKind.allCases.map(\.rawValue), "\(path).destinationKind")
            }
            nullableString(rule["destinationValue"], "\(path).destinationValue")
            if let enabled = rule["enabled"], enabled.boolValue == nil { fail("\(path).enabled is not true or false.") }
            number(rule["order"], "\(path).order")
            optionalTime(rule["updatedAt"], "\(path).updatedAt")
        }

        mutating func boost(_ boost: JSONObject, _ path: String) {
            required(boost, ["id", "site", "enabled"], path)
            id(boost["id"], "\(path).id")
            if let site = boost["site"], site.stringValue == nil { fail("\(path).site is not text.") }
            if let enabled = boost["enabled"], enabled.boolValue == nil { fail("\(path).enabled is not true or false.") }
            if boost["tint"] != nil { color(boost["tint"], "\(path).tint", nullable: true) }
            if let scheme = boost["colorScheme"], !scheme.isNull { oneOf(scheme, ["light", "dark"], "\(path).colorScheme") }
            nullableString(boost["font"], "\(path).font")
            if let size = boost["textSize"], !size.isNull, size.numberValue == nil { fail("\(path).textSize is not a number.") }
            if let hidden = boost["hiddenElements"] {
                if let hidden = hidden.arrayValue {
                    if hidden.contains(where: { $0.stringValue == nil }) { fail("\(path).hiddenElements holds something that is not text.") }
                } else {
                    fail("\(path).hiddenElements is not a list.")
                }
            }
            for key in ["css", "javascript"] {
                if let value = boost[key], value.stringValue == nil { fail("\(path).\(key) is not text.") }
            }
            optionalBool(boost["javascriptEnabled"], "\(path).javascriptEnabled")
            optionalTime(boost["updatedAt"], "\(path).updatedAt")
        }

        mutating func archiveEntry(_ entry: JSONObject, _ path: String) {
            required(entry, ["id", "title", "url", "closedAt", "reason"], path)
            id(entry["id"], "\(path).id")
            for key in ["title", "url"] {
                if let value = entry[key], value.stringValue == nil { fail("\(path).\(key) is not text.") }
            }
            nullableID(entry["spaceId"], "\(path).spaceId")
            nullableString(entry["spaceName"], "\(path).spaceName")
            if entry["browser"] != nil { browser(entry["browser"], "\(path).browser", nullable: true) }
            time(entry["closedAt"], "\(path).closedAt")
            if let reason = entry["reason"] { oneOf(reason, ArchiveReason.allCases.map(\.rawValue), "\(path).reason") }
        }

        mutating func settings(_ settings: JSONObject) {
            if let value = settings["appearance"] { oneOf(value, Appearance.allCases.map(\.rawValue), "settings.appearance") }
            if let value = settings["sidebarMode"] { oneOf(value, SidebarMode.allCases.map(\.rawValue), "settings.sidebarMode") }
            for key in ["compactSidebar", "miniWindowEnabled", "commandBarReplacesNewTab", "spacePerWindow", "checkForUpdates"] {
                optionalBool(settings[key], "settings.\(key)")
            }
            if let browsers = settings["connectedBrowsers"] {
                if let browsers = browsers.arrayValue {
                    for value in browsers { browser(value, "settings.connectedBrowsers", nullable: false) }
                } else {
                    fail("settings.connectedBrowsers is not a list.")
                }
            }
            if settings["miniWindowBrowser"] != nil {
                browser(settings["miniWindowBrowser"], "settings.miniWindowBrowser", nullable: true)
            }
            if let hours = settings["miniWindowIdleHours"], hours.numberValue == nil {
                fail("settings.miniWindowIdleHours is not a number.")
            }
            if let days = settings["archiveRetentionDays"], !days.isNull, days.numberValue == nil {
                fail("settings.archiveRetentionDays is not a number.")
            }
            if let engine = settings["searchEngine"], engine.stringValue == nil { fail("settings.searchEngine is not text.") }
            if let shortcuts = settings["shortcuts"] {
                if let shortcuts = shortcuts.objectValue {
                    if shortcuts.values.contains(where: { $0.stringValue == nil }) { fail("settings.shortcuts holds something that is not text.") }
                } else {
                    fail("settings.shortcuts is not an object.")
                }
            }
            if let modules = settings["modules"] {
                if let modules = modules.objectValue {
                    if modules.values.contains(where: { $0.boolValue == nil }) { fail("settings.modules holds something that is not true or false.") }
                } else {
                    fail("settings.modules is not an object.")
                }
            }
        }

        // MARK: Primitive checks

        mutating func required(_ object: JSONObject, _ keys: [String], _ path: String) {
            for key in keys where object[key] == nil { fail("\(path).\(key) is missing.") }
        }

        mutating func array(_ value: JSONValue?, _ path: String,
                            _ each: (inout Checker, JSONObject, String) -> Void) {
            guard let elements = value?.arrayValue else {
                fail("\(path) is not a list.")
                return
            }
            for (index, element) in elements.enumerated() {
                guard violation == nil else { return }
                guard let object = element.objectValue else {
                    fail("\(path)[\(index)] is not an object.")
                    return
                }
                each(&self, object, "\(path)[\(index)]")
            }
        }

        mutating func id(_ value: JSONValue?, _ path: String) {
            guard let value else { return }
            guard let string = value.stringValue, LifeboatID.isValid(string) else {
                fail("\(path) is not a lowercase UUID.")
                return
            }
        }

        mutating func nullableID(_ value: JSONValue?, _ path: String) {
            guard let value, !value.isNull else { return }
            id(value, path)
        }

        mutating func time(_ value: JSONValue?, _ path: String) {
            guard let value else { return }
            guard let string = value.stringValue, LifeboatTime.parse(string) != nil else {
                fail("\(path) is not a time.")
                return
            }
        }

        mutating func optionalTime(_ value: JSONValue?, _ path: String) { time(value, path) }

        mutating func number(_ value: JSONValue?, _ path: String) {
            if let value, value.numberValue == nil { fail("\(path) is not a number.") }
        }

        mutating func optionalBool(_ value: JSONValue?, _ path: String) {
            if let value, value.boolValue == nil { fail("\(path) is not true or false.") }
        }

        mutating func nullableString(_ value: JSONValue?, _ path: String) {
            if let value, !value.isNull, value.stringValue == nil { fail("\(path) is not text.") }
        }

        mutating func oneOf(_ value: JSONValue, _ allowed: [String], _ path: String) {
            guard let string = value.stringValue, allowed.contains(string) else {
                fail("\(path) is not one of \(allowed.joined(separator: ", ")).")
                return
            }
        }

        mutating func color(_ value: JSONValue?, _ path: String, nullable: Bool) {
            guard let value else { return }
            if nullable, value.isNull { return }
            guard let string = value.stringValue, string.utf8.count == 7, string.hasPrefix("#"),
                  string.dropFirst().allSatisfy(\.isHexDigit) else {
                fail("\(path) is not a #RRGGBB colour.")
                return
            }
        }

        mutating func browser(_ value: JSONValue?, _ path: String, nullable: Bool) {
            guard let value else { return }
            if nullable, value.isNull { return }
            guard let string = value.stringValue, !string.isEmpty,
                  string.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D })
            else {
                fail("\(path) is not a browser id.")
                return
            }
        }
    }
}
