import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

@Suite("Model")
struct ModelTests {
    static let validFiles = [
        "valid-v1.lifeboat.json", "valid-v1-with-archive.lifeboat.json", "valid-v1-unknown-properties.lifeboat.json",
        "merge-device.lifeboat.json", "merge-incoming.lifeboat.json",
    ]

    @Test("A valid file reads and writes back without loss", arguments: validFiles)
    func roundTrip(file: String) throws {
        let original = try Fixtures.json("backup/\(file)")
        let document = try BackupCodec.standard.decode(try Fixtures.data("backup/\(file)"))
        let written = try JSONValue.parse(document.serialized())
        // A key that is null and a key that is absent mean the same thing in this format, and so
        // do an empty list of Boosts or tombstones and no list at all.
        func normalized(_ value: JSONValue) -> JSONValue {
            var object = value.removingNulls.objectValue ?? [:]
            for key in ["boosts", "tombstones"] where object[key]?.arrayValue?.isEmpty == true { object[key] = nil }
            return .object(object)
        }
        let before = normalized(original)
        let after = normalized(written)
        for key in Set((before.objectValue ?? [:]).keys).union((after.objectValue ?? [:]).keys).sorted() {
            #expect(after.path(key) == before.path(key), "\(key) differs")
        }
        // And reading what was written gives the same document.
        #expect(try BackupCodec.standard.decode(document.serialized()) == document)
    }

    @Test("Codable round trip preserves unknown properties")
    func codableKeepsUnknownProperties() throws {
        let document = try BackupCodec.standard.decode(try Fixtures.data("backup/valid-v1-unknown-properties.lifeboat.json"))
        let encoded = try JSONEncoder().encode(document)
        let decoded = try JSONDecoder().decode(LifeboatDocument.self, from: encoded)
        #expect(decoded == document)

        #expect(decoded.extra["futureTopLevelField"]?.path("anything")?.arrayValue?.count == 3)
        #expect(decoded.app?["build"]?.integerValue == 1234)
        #expect(decoded.spaces[0].extra["futureSpaceField"]?.path("pinnedFirst")?.boolValue == true)
        #expect(decoded.items[0].extra["futureItemField"]?.stringValue == "kept")
        #expect(decoded.items[1].extra["futureItemField"]?.integerValue == 42)
        #expect(decoded.rules[0].extra["futureRuleField"]?.arrayValue?.count == 3)
        #expect(decoded.routingFallback.extra["futureFallbackField"]?.boolValue == true)
        #expect(decoded.boosts[0].extra.keys.contains("futureBoostField"))
        #expect(decoded.tombstones[0].extra["futureTombstoneField"]?.stringValue == "x")
        #expect(decoded.settings.raw["futureSetting"]?.integerValue == 3)
        #expect(decoded.settings.shortcuts["future.command"] == "Ctrl+Alt+F")
        #expect(decoded.settings.raw["modules"]?.path("futureFeature")?.boolValue == true)
        // A browser no product knows is still a valid id and is kept.
        #expect(decoded.spaces[0].homeBrowser == BrowserID("orion"))
    }

    @Test("Editing a record keeps its unknown properties")
    func editingKeepsUnknownProperties() throws {
        var document = try BackupCodec.standard.decode(try Fixtures.data("backup/valid-v1-unknown-properties.lifeboat.json"))
        document.spaces[0].name = "Laboratory"
        document.items[1].customTitle = "Runs"
        document.settings.appearance = .dark
        document.settings.setModule(.boosts, enabled: false)
        let written = try JSONValue.parse(document.serialized())
        let space = try unwrap(written.path("spaces")?.arrayValue?.first)
        #expect(space.path("name")?.stringValue == "Laboratory")
        #expect(space.path("futureSpaceField", "pinnedFirst")?.boolValue == true)
        #expect(written.path("items")?.arrayValue?[1].path("futureItemField")?.integerValue == 42)
        #expect(written.path("settings", "futureSetting")?.integerValue == 3)
        #expect(written.path("settings", "modules", "futureFeature")?.boolValue == true)
        #expect(written.path("settings", "modules", "boosts")?.boolValue == false)
        #expect(written.path("settings", "shortcuts", "future.command")?.stringValue == "Ctrl+Alt+F")
    }

    @Test("Every record kind of the schema is modelled")
    func everyRecordKind() throws {
        let document = try BackupCodec.standard.decode(try Fixtures.data("backup/valid-v1.lifeboat.json"))
        #expect(document.spaces.count == 4)
        #expect(Set(document.items.map(\.kind)) == [.favorite, .pin, .folder, .splitPair])
        #expect(Set(document.rules.map(\.matchType)) == Set(RuleMatchType.allCases))
        #expect(Set(document.rules.map(\.destinationKind)) == Set(RuleDestinationKind.allCases))
        #expect(document.boosts.count == 2)
        #expect(document.tombstones.count == 1)
        let split = try unwrap(document.items.first { $0.kind == .splitPair })
        #expect(split.secondUrl != nil)
        let profiled = try unwrap(document.spaces.first { $0.profile != nil })
        #expect(profiled.homeBrowser == .chrome)
        #expect(profiled.profileName != nil)

        let archived = try BackupCodec.standard.decode(try Fixtures.data("backup/valid-v1-with-archive.lifeboat.json"))
        #expect(archived.archive?.count == 6)
        #expect(Set(archived.archive?.map(\.reason) ?? []) == Set(ArchiveReason.allCases))
        #expect(archived.routingFallback.kind == .activeSpace)
        #expect(archived.settings.archiveRetention == .forever)
    }

    @Test("Settings have typed accessors with the documented defaults")
    func settingsDefaults() {
        var settings = Settings()
        #expect(settings.appearance == .system)
        #expect(settings.sidebarMode == .floating)
        #expect(settings.compactSidebar == false)
        #expect(settings.connectedBrowsers.isEmpty)
        #expect(settings.miniWindowEnabled)
        #expect(settings.miniWindowBrowser == nil)
        #expect(settings.miniWindowIdleHours == 6)
        #expect(settings.archiveRetention == .days(30))
        #expect(settings.commandBarReplacesNewTab == false)
        #expect(settings.spacePerWindow == false)
        #expect(settings.checkForUpdates)
        #expect(settings.searchEngine == "https://www.google.com/search?q=%s")
        #expect(settings.searchURL(for: "life boats & rafts")?.absoluteString == "https://www.google.com/search?q=life%20boats%20%26%20rafts")
        for module in FeatureModule.allCases { #expect(settings.isEnabled(module)) }
        #expect(settings.raw.isEmpty)

        // A key that is set is one this device has changed; resetting it forgets that.
        settings.appearance = .dark
        #expect(settings.hasChanged(.appearance))
        #expect(!settings.hasChanged(.sidebarMode))
        settings.reset(.appearance)
        #expect(!settings.hasChanged(.appearance))
        settings.archiveRetention = .forever
        #expect(settings.raw["archiveRetentionDays"]?.isNull == true)
        settings.connectedBrowsers = [.safari, .chrome]
        #expect(settings.connectedBrowsers == [.safari, .chrome])
    }

    @Test("Times are read in every ISO 8601 form the schema allows and written in UTC")
    func times() throws {
        let plain = try unwrap(LifeboatTime.parse("2026-12-01T10:45:00Z"))
        #expect(LifeboatTime.format(plain) == "2026-12-01T10:45:00Z")
        let fractional = try unwrap(LifeboatTime.parse("2026-12-01T10:45:00.250Z"))
        #expect(fractional.timeIntervalSince(plain) == 0.25)
        #expect(LifeboatTime.format(fractional) == "2026-12-01T10:45:00.250Z")
        let offset = try unwrap(LifeboatTime.parse("2026-12-01T11:45:00+01:00"))
        #expect(offset == plain)
        #expect(LifeboatTime.parse("yesterday") == nil)
        #expect(LifeboatID.isValid(LifeboatID.make()))
        #expect(!LifeboatID.isValid("not-an-id"))
    }

    @Test("Address normalisation follows the shared contract")
    func addressNormalisation() {
        #expect(AddressNormalizer.normalize("HTTPS://WWW.Example.com/Path/#section") == "https://example.com/Path")
        #expect(AddressNormalizer.normalize("https://example.com") == AddressNormalizer.normalize("https://example.com/"))
        #expect(AddressNormalizer.normalize("https://example.com/a?b=C#d") == "https://example.com/a?b=C")
        #expect(AddressNormalizer.normalize("http://example.com/") != AddressNormalizer.normalize("https://example.com/"))
        #expect(AddressNormalizer.host(of: "https://User@Sub.Example.com:8443/x") == "sub.example.com")
        #expect(AddressNormalizer.site(of: "https://www.example.com/x") == "example.com")
        #expect(AddressNormalizer.host(of: "not an address") == nil)
        #expect(AddressNormalizer.isWebAddress("https://example.com"))
        #expect(!AddressNormalizer.isWebAddress("chrome://newtab/"))
    }

    @Test("JSON numbers, text and order survive parsing and writing")
    func jsonValue() throws {
        let text = #"{"b": 1.5, "a": [true, null, "é\n", 12345678901234], "c": {"n": 2.0}}"#
        let value = try JSONValue.parse(Data(text.utf8))
        #expect(value.path("b")?.numberValue == 1.5)
        #expect(value.path("a")?.arrayValue?[3].integerValue == 12_345_678_901_234)
        #expect(value.path("a")?.arrayValue?[0].boolValue == true)
        #expect(value.path("a")?.arrayValue?[1].isNull == true)
        let again = try JSONValue.parse(value.serialized(pretty: false))
        #expect(again == value)
        #expect(String(decoding: value.serialized(pretty: false), as: UTF8.self).hasPrefix(#"{"a":[true,null,"é\n",12345678901234],"b":1.5"#))
        #expect(throws: JSONParseError.self) { _ = try JSONValue.parse(Data("{\"a\": ".utf8)) }
        // A byte order mark in front is tolerated.
        let withMark = Data([0xEF, 0xBB, 0xBF]) + Data("{\"a\":1}".utf8)
        #expect(try JSONValue.parse(withMark).path("a")?.integerValue == 1)
    }

    @Test("Folder depth and tree queries")
    func treeQueries() {
        var document = LifeboatDocument()
        let space = Space(name: "Work", color: "#3B82F6", homeBrowser: .chrome, order: 1)
        document.spaces = [space]
        let a = Item(spaceId: space.id, kind: .folder, title: "A", order: 1)
        let b = Item(spaceId: space.id, parentId: a.id, kind: .folder, title: "B", order: 1)
        let c = Item(spaceId: space.id, parentId: b.id, kind: .folder, title: "C", order: 1)
        let pin = Item(spaceId: space.id, parentId: c.id, kind: .pin, title: "Pin", url: "https://example.com/", order: 1)
        document.items = [pin, c, b, a]
        #expect(document.depth(ofFolder: nil) == 0)
        #expect(document.depth(ofFolder: a.id) == 1)
        #expect(document.depth(ofFolder: c.id) == 3)
        #expect(document.height(ofFolder: a.id) == 3)
        #expect(document.height(ofFolder: c.id) == 1)
        #expect(document.subtree(of: a.id).count == 4)
        #expect(document.folderPath(of: pin) == ["A", "B", "C"])
        #expect(document.children(of: nil, in: space.id).map(\.id) == [a.id])
    }
}
