import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// One line of shared/fixtures/backup/expected-results.json.
struct BackupVerdict: Sendable, CustomTestStringConvertible {
    var file: String
    var result: String
    var reason: String?
    var counts: [String: Int]?
    var javascriptTurnedOff: [String]?

    var testDescription: String { file }

    static let all: [BackupVerdict] = {
        guard let root = try? Fixtures.json("backup/expected-results.json"), let files = root.path("files")?.arrayValue else { return [] }
        return files.map { entry in
            BackupVerdict(
                file: entry.path("file")?.stringValue ?? "",
                result: entry.path("result")?.stringValue ?? "",
                reason: entry.path("reason")?.stringValue,
                counts: entry.path("counts")?.objectValue?.compactMapValues { $0.integerValue.map(Int.init) },
                javascriptTurnedOff: entry.path("javascriptTurnedOff")?.arrayValue?.compactMap(\.stringValue))
        }
    }()
}

/// Why a codec refuses a file, or nil when it accepts it.
func refusal(_ codec: BackupCodec, _ data: Data) -> BackupError? {
    do {
        _ = try codec.decode(data)
        return nil
    } catch {
        return error
    }
}

@Suite("Backup files")
struct BackupFileTests {
    @Test("The expectations list every backup fixture")
    func everyFixtureIsListed() {
        let onDisk = Fixtures.names(in: "backup", suffix: ".lifeboat.json")
        #expect(onDisk.count == 11)
        #expect(BackupVerdict.all.map(\.file).sorted() == onDisk)
    }

    @Test("Every backup fixture is accepted or refused as expected", arguments: BackupVerdict.all)
    func verdict(_ expected: BackupVerdict) throws {
        let data = try Fixtures.data("backup/\(expected.file)")
        let document: LifeboatDocument
        do {
            document = try BackupCodec.standard.decode(data)
        } catch {
            #expect(expected.result == "refused", "\(expected.file) was refused: \(error.detail)")
            #expect(error.reason.rawValue == expected.reason)
            #expect(!error.message.isEmpty)
            return
        }
        #expect(expected.result == "ok")
        #expect(expected.reason == nil)
        let counts = RecordCounts(document)
        let actual = [
            "spaces": counts.spaces, "favorites": counts.favorites, "pins": counts.pins, "folders": counts.folders,
            "splitPairs": counts.splitPairs, "rules": counts.rules, "boosts": counts.boosts, "archive": counts.archive,
            "tombstones": counts.tombstones,
        ]
        #expect(actual == expected.counts)

        // After an import with Replace, every Boost the file stores with JavaScript on has it off.
        let plan = BackupImporter.plan(file: document, mode: .replace, device: LifeboatDocument())
        #expect(plan.preview.javascriptTurnedOff == expected.javascriptTurnedOff)
        #expect(plan.result.boosts.allSatisfy { !$0.isJavaScriptEnabled })
        #expect(plan.result.spaces == document.spaces)
        #expect(plan.result.items == document.items)
        #expect(plan.result.rules == document.rules)
        #expect(plan.archiveEntries.count == counts.archive)
    }

    @Test("A file from a newer version is refused with the documented message")
    func newerVersionMessage() throws {
        let documented = try unwrap(try Fixtures.json("backup/expected-results.json").path("newerVersionMessage")?.stringValue)
        #expect(BackupError.newerVersionMessage == documented)
        for file in ["newer-version.lifeboat.json", "newer-version-other-shape.lifeboat.json"] {
            let error = refusal(.standard, try Fixtures.data("backup/\(file)"))
            #expect(error?.reason == .newerVersion)
            #expect(error?.message == documented)
        }
    }

    @Test("Refusals are tested in the documented order")
    func refusalOrder() {
        func reason(_ text: String) -> BackupRefusal? {
            do {
                _ = try BackupCodec.standard.decode(Data(text.utf8))
                return nil
            } catch {
                return error.reason
            }
        }
        #expect(reason("[1, 2") == .notJson)
        #expect(reason("[1, 2]") == .wrongFormat)
        #expect(reason(#"{"format": "something-else", "version": 99}"#) == .wrongFormat)
        #expect(reason(#"{"format": "lifeboat-backup", "version": 99, "spaces": 3}"#) == .newerVersion)
        #expect(reason(#"{"format": "lifeboat-backup", "version": 1, "spaces": 3}"#) == .wrongShape)
        #expect(reason(#"{"format": "lifeboat-backup", "version": "1"}"#) == .wrongShape)
    }
}

@Suite("Backup migration")
struct BackupMigrationTests {
    /// A version 1 file as an imagined version 3 build would see it, with two test upgrades.
    static let codec = BackupCodec(currentVersion: 3, migrations: [
        BackupMigration(fromVersion: 1) { root in
            // Version 2 renamed nothing but added a marker to every Space.
            var spaces = root["spaces"]?.arrayValue ?? []
            for index in spaces.indices {
                var space = spaces[index].objectValue ?? [:]
                space["addedInVersion2"] = true
                spaces[index] = .object(space)
            }
            root["spaces"] = .array(spaces)
        },
        BackupMigration(fromVersion: 2) { root in
            var settings = root["settings"]?.objectValue ?? [:]
            settings["addedInVersion3"] = "yes"
            root["settings"] = .object(settings)
        },
    ])

    @Test("A file from an older version is upgraded one version at a time")
    func upgradesStepByStep() throws {
        let document = try Self.codec.decode(try Fixtures.data("backup/valid-v1.lifeboat.json"))
        #expect(document.version == 3)
        #expect(document.spaces.count == 4)
        #expect(document.spaces.allSatisfy { $0.extra["addedInVersion2"]?.boolValue == true })
        #expect(document.settings.raw["addedInVersion3"]?.stringValue == "yes")
    }

    @Test("A file newer than the build is still refused")
    func newerStillRefused() throws {
        #expect(throws: BackupError.self) { _ = try Self.codec.decode(try Fixtures.data("backup/newer-version.lifeboat.json")) }
    }

    @Test("A missing upgrade step refuses the file instead of guessing")
    func missingStep() throws {
        let codec = BackupCodec(currentVersion: 3, migrations: [Self.codec.migrations[1]])
        #expect(refusal(codec, try Fixtures.data("backup/valid-v1.lifeboat.json"))?.reason == .wrongShape)
    }

    @Test("An upgrade that fails refuses the file")
    func failingStep() throws {
        struct Broken: Error {}
        let codec = BackupCodec(currentVersion: 2, migrations: [BackupMigration(fromVersion: 1) { _ in throw Broken() }])
        #expect(refusal(codec, try Fixtures.data("backup/valid-v1.lifeboat.json"))?.reason == .wrongShape)
    }

    @Test("The shipped pipeline reads version 1 as it is")
    func standard() throws {
        #expect(BackupCodec.standard.currentVersion == 1)
        #expect(BackupCodec.standard.migrations.isEmpty)
        #expect(try BackupCodec.standard.decode(try Fixtures.data("backup/valid-v1.lifeboat.json")).version == 1)
    }
}

@Suite("Backup import: Merge and Replace")
struct BackupMergeTests {
    static func load(_ name: String) throws -> LifeboatDocument {
        try BackupCodec.standard.decode(try Fixtures.data("backup/\(name)"))
    }

    /// The device after putting merge-device on it with Replace and importing merge-incoming with Merge.
    static func mergedTrio() throws -> (device: LifeboatDocument, plan: ImportPlan) {
        let device = BackupImporter.plan(file: try load("merge-device.lifeboat.json"), mode: .replace, device: LifeboatDocument()).result
        let plan = BackupImporter.plan(file: try load("merge-incoming.lifeboat.json"), mode: .merge, device: device)
        return (device, plan)
    }

    static func optional(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? .null }

    @Test("Merge trio: the Spaces are as expected")
    func mergeSpaces() throws {
        let (device, plan) = try Self.mergedTrio()
        let expected = try unwrap(try Fixtures.json("backup/merge.expected.json").path("spaces")?.arrayValue)
        let deviceIDs = Set(device.spaces.map(\.id))
        let actual: [JSONValue] = plan.result.sortedSpaces.map { space in
            .object([
                "deviceId": deviceIDs.contains(space.id) ? .string(space.id) : .null,
                "name": .string(space.name), "color": .string(space.color), "icon": Self.optional(space.icon),
                "homeBrowser": .string(space.homeBrowser.rawValue), "profile": Self.optional(space.profile),
                "profileName": Self.optional(space.profileName), "archivePeriod": .string(space.archivePeriod.rawValue),
            ])
        }
        #expect(actual == expected)
    }

    @Test("Merge trio: the items are as expected, each once, in order")
    func mergeItems() throws {
        let (device, plan) = try Self.mergedTrio()
        let expected = try unwrap(try Fixtures.json("backup/merge.expected.json").path("items")?.arrayValue)
        let result = plan.result
        let deviceIDs = Set(device.items.map(\.id))
        func row(_ item: Item, space: String?) -> JSONValue {
            .object([
                "deviceId": deviceIDs.contains(item.id) ? .string(item.id) : .null,
                "space": Self.optional(space), "kind": .string(item.kind.rawValue), "title": .string(item.title),
                "customTitle": Self.optional(item.customTitle), "url": Self.optional(item.url),
                "secondUrl": Self.optional(item.secondUrl),
                "folderPath": .array(result.folderPath(of: item).map(JSONValue.string)),
            ])
        }
        var actual = result.favorites.map { row($0, space: nil) }
        for space in result.sortedSpaces {
            func visit(_ parent: ItemID?) {
                for item in result.children(of: parent, in: space.id) {
                    actual.append(row(item, space: space.name))
                    if item.kind == .folder { visit(item.id) }
                }
            }
            visit(nil)
        }
        #expect(actual.count == expected.count)
        for (index, pair) in zip(actual, expected).enumerated() {
            #expect(pair.0 == pair.1, "item \(index)")
        }
        #expect(actual.count == result.items.count, "every item is reachable from a Space or is a favorite")
    }

    @Test("Merge trio: the rules, Boosts, fallback and settings are as expected")
    func mergeRest() throws {
        let (device, plan) = try Self.mergedTrio()
        let expected = try Fixtures.json("backup/merge.expected.json")
        let result = plan.result

        let ruleIDs = Set(device.rules.map(\.id))
        let rules: [JSONValue] = result.sortedRules.map { rule in
            let isSpace = rule.destinationKind == .space
            return .object([
                "deviceId": ruleIDs.contains(rule.id) ? .string(rule.id) : .null,
                "matchType": .string(rule.matchType.rawValue), "matchValue": .string(rule.matchValue),
                "sourceApp": Self.optional(rule.sourceApp), "destinationKind": .string(rule.destinationKind.rawValue),
                "destinationSpace": isSpace ? Self.optional(result.space(rule.destinationValue)?.name) : .null,
                "destinationValue": isSpace ? .null : Self.optional(rule.destinationValue),
                "enabled": .bool(rule.enabled),
            ])
        }
        #expect(rules == expected.path("rules")?.arrayValue)

        let boostIDs = Set(device.boosts.map(\.id))
        let boosts: [JSONValue] = result.boosts.map { boost in
            .object([
                "deviceId": boostIDs.contains(boost.id) ? .string(boost.id) : .null, "site": .string(boost.site),
                "enabled": .bool(boost.enabled), "tint": Self.optional(boost.tint), "css": .string(boost.css ?? ""),
                "javascriptEnabled": .bool(boost.isJavaScriptEnabled),
            ])
        }
        #expect(boosts == expected.path("boosts")?.arrayValue)

        #expect(JSONValue.object(result.routingFallback.json) == expected.path("routingFallback"))
        #expect(JSONValue.object(result.settings.raw) == expected.path("settings"))
        #expect(plan.deletedIDs == expected.path("deletedDeviceIds")?.arrayValue?.compactMap(\.stringValue))
        #expect(plan.preview.javascriptTurnedOff == ["forum.example.org"])

        // No device record is gone other than the ones listed.
        let before = Set(device.spaces.map(\.id) + device.items.map(\.id) + device.rules.map(\.id) + device.boosts.map(\.id))
        let after = Set(result.spaces.map(\.id) + result.items.map(\.id) + result.rules.map(\.id) + result.boosts.map(\.id))
        #expect(before.subtracting(after) == Set(plan.deletedIDs))
        #expect(plan.preview.deleted == plan.deletedIDs.count)
    }

    @Test("Merging the same file a second time changes nothing")
    func mergeIsIdempotent() throws {
        let (_, plan) = try Self.mergedTrio()
        let again = BackupImporter.plan(file: try Self.load("merge-incoming.lifeboat.json"), mode: .merge, device: plan.result)
        #expect(again.result.spaces == plan.result.spaces)
        #expect(again.result.items == plan.result.items)
        #expect(again.result.rules == plan.result.rules)
        #expect(again.result.boosts == plan.result.boosts)
        #expect(again.preview.added == 0)
        #expect(again.preview.deleted == 0)
    }

    @Test("Merge: the later copy of a matched record wins as a whole and keeps the device's id")
    func laterCopyWins() throws {
        let old = Date(timeIntervalSince1970: 1_000)
        let new = Date(timeIntervalSince1970: 2_000)
        var device = LifeboatDocument()
        device.spaces = [Space(id: "device-space", name: "Work", color: "#111111", homeBrowser: .chrome, order: 1, updatedAt: old)]
        device.items = [
            Item(id: "device-pin", spaceId: "device-space", kind: .pin, title: "Mail", url: "https://mail.example.com/", order: 1, updatedAt: new),
        ]
        var file = LifeboatDocument()
        file.spaces = [Space(id: "file-space", name: "work", color: "#222222", homeBrowser: .safari, order: 5, updatedAt: new)]
        file.items = [
            // The same address once normalised, but changed earlier than the device's copy.
            Item(id: "file-pin", spaceId: "file-space", kind: .pin, title: "Old mail", url: "https://www.mail.example.com", order: 1, updatedAt: old),
            Item(id: "file-new", spaceId: "file-space", kind: .pin, title: "Docs", url: "https://docs.example.com/", order: 2, updatedAt: old),
        ]
        file.rules = [RoutingRule(id: "file-rule", matchType: .hostIs, matchValue: "docs.example.com", destination: .space("file-space"), order: 1)]

        let result = BackupImporter.plan(file: file, mode: .merge, device: device).result
        #expect(result.spaces.count == 1)
        #expect(result.spaces[0].id == "device-space")
        #expect(result.spaces[0].color == "#222222")
        #expect(result.spaces[0].homeBrowser == .safari)
        #expect(result.items.count == 2)
        #expect(result.item("device-pin")?.title == "Mail")
        // References in the file to the other id are rewritten.
        #expect(result.item("file-new")?.spaceId == "device-space")
        #expect(result.rules.first?.destinationValue == "device-space")
    }

    @Test("Merge: settings in the file win only for keys the device has never changed")
    func mergeSettings() throws {
        var device = LifeboatDocument()
        device.settings.appearance = .dark
        device.settings.setStoredShortcut("Ctrl+K", for: "commandBar.open")
        device.settings.setModule(.boosts, enabled: false)
        var file = LifeboatDocument()
        file.settings.appearance = .light
        file.settings.compactSidebar = true
        file.settings.setStoredShortcut("Ctrl+J", for: "commandBar.open")
        file.settings.setStoredShortcut("Ctrl+B", for: "sidebar.toggle")
        file.settings.setModule(.boosts, enabled: true)
        file.settings.setModule(.peek, enabled: false)
        file.routingFallback.kind = .activeSpace

        let result = BackupImporter.plan(file: file, mode: .merge, device: device).result
        #expect(result.settings.appearance == .dark)
        #expect(result.settings.compactSidebar)
        #expect(result.settings.shortcuts == ["commandBar.open": "Ctrl+K", "sidebar.toggle": "Ctrl+B"])
        #expect(!result.settings.isEnabled(.boosts))
        #expect(!result.settings.isEnabled(.peek))
        #expect(result.routingFallback.kind == .miniWindow)
    }

    @Test("Merge: a tombstone deletes the device's copy unless that copy was changed afterwards")
    func mergeTombstones() throws {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 3_000)
        var device = LifeboatDocument()
        device.spaces = [Space(id: "s", name: "Work", color: "#111111", homeBrowser: .chrome, order: 1, updatedAt: early)]
        device.items = [
            Item(id: "stale", spaceId: "s", kind: .pin, title: "Stale", url: "https://stale.example.com/", order: 1, updatedAt: early),
            Item(id: "fresh", spaceId: "s", kind: .pin, title: "Fresh", url: "https://fresh.example.com/", order: 2, updatedAt: late),
        ]
        var file = LifeboatDocument()
        let deleted = Date(timeIntervalSince1970: 2_000)
        file.tombstones = [Tombstone(id: "stale", deletedAt: deleted), Tombstone(id: "fresh", deletedAt: deleted)]

        let plan = BackupImporter.plan(file: file, mode: .merge, device: device)
        #expect(plan.result.items.map(\.id) == ["fresh"])
        #expect(plan.deletedIDs == ["stale"])
        #expect(plan.result.tombstones.contains { $0.id == "stale" })
    }

    @Test("Merge: a Space deleted elsewhere takes its items along and is named in the preview")
    func mergeSpaceTombstone() throws {
        let early = Date(timeIntervalSince1970: 1_000)
        var device = LifeboatDocument()
        device.spaces = [
            Space(id: "keep", name: "Home", color: "#111111", homeBrowser: .safari, order: 1, updatedAt: early),
            Space(id: "gone", name: "Old project", color: "#111111", homeBrowser: .chrome, order: 2, updatedAt: early),
        ]
        device.items = [Item(id: "p", spaceId: "gone", kind: .pin, title: "Spec", url: "https://spec.example.com/", order: 1, updatedAt: early)]
        var file = LifeboatDocument()
        file.tombstones = [Tombstone(id: "gone", deletedAt: Date(timeIntervalSince1970: 2_000))]

        let plan = BackupImporter.plan(file: file, mode: .merge, device: device)
        #expect(plan.result.spaces.map(\.id) == ["keep"])
        #expect(plan.result.items.isEmpty)
        #expect(plan.tombstonedSpaceIDs == ["gone"])
        #expect(plan.preview.spacesDeleted == ["Old project"])
        #expect(Set(plan.deletedIDs) == ["gone", "p"])
    }

    @Test("Replace: the file's records replace the device's and the archive is only ever added to")
    func replace() throws {
        let device = try Self.load("merge-device.lifeboat.json")
        let file = try Self.load("valid-v1-with-archive.lifeboat.json")
        let plan = BackupImporter.plan(file: file, mode: .replace, device: device)
        #expect(plan.result.spaces == file.spaces)
        #expect(plan.result.items == file.items)
        #expect(plan.result.rules == file.rules)
        #expect(plan.result.routingFallback == file.routingFallback)
        #expect(plan.result.settings == file.settings)
        #expect(plan.result.archive == nil)
        #expect(plan.archiveEntries.count == 6)
        #expect(plan.preview.before == RecordCounts(device))
        #expect(plan.preview.after.spaces == 2)
        #expect(!plan.preview.lines.isEmpty)
        // What disappears from the device is recorded as deleted, so a later Merge does not bring it back.
        let gone = Set(device.spaces.map(\.id) + device.items.map(\.id) + device.rules.map(\.id) + device.boosts.map(\.id))
        #expect(Set(plan.deletedIDs) == gone)
    }
}

@Suite("Automatic daily backup")
struct DailyBackupTests {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static func sample() -> LifeboatDocument {
        var document = LifeboatDocument()
        document.spaces = [Space(name: "Work", color: "#3B82F6", homeBrowser: .chrome, order: 1)]
        return document
    }

    @Test("One copy a day, and only the last 7 are kept")
    func keepsSeven() throws {
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = TestClock(Date(timeIntervalSince1970: 1_796_342_400)) // 2026-12-04 00:00 UTC
        var written: [String] = []
        for _ in 0..<10 {
            let first = try BackupExporter.runDailyBackupIfDue(document: Self.sample(), folder: folder, now: clock.now,
                                                               calendar: Self.calendar, appVersion: "1.0.0")
            written.append(try unwrap(first).lastPathComponent)
            // Later the same day nothing is due.
            clock.advance(3 * 3_600)
            let second = try BackupExporter.runDailyBackupIfDue(document: Self.sample(), folder: folder, now: clock.now,
                                                                calendar: Self.calendar, appVersion: "1.0.0")
            #expect(second == nil)
            clock.advance(21 * 3_600)
        }
        #expect(written.first == "Lifeboat-2026-12-04.lifeboat.json")
        let kept = BackupExporter.dailyBackups(in: folder).map(\.lastPathComponent)
        #expect(kept.count == 7)
        #expect(kept == Array(written.suffix(7).reversed()))
        // Each copy is a backup file any product can read.
        let newest = try BackupCodec.standard.decode(try Data(contentsOf: folder.appendingPathComponent(kept[0])))
        #expect(newest.spaces.map(\.name) == ["Work"])
        #expect(newest.app?["product"]?.stringValue == "mac")
    }

    @Test("An empty document is never backed up, so it cannot push out the last good copies")
    func emptyIsSkipped() throws {
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let written = try BackupExporter.runDailyBackupIfDue(document: LifeboatDocument(), folder: folder, now: Date(),
                                                             calendar: Self.calendar, appVersion: "1.0.0")
        #expect(written == nil)
        #expect(BackupExporter.dailyBackups(in: folder).isEmpty)
    }

    @Test("An exported file is stamped with the time and the product that wrote it")
    func exportStamp() throws {
        let now = Date(timeIntervalSince1970: 1_796_342_400)
        let data = BackupExporter.data(from: Self.sample(), archive: nil, now: now, appVersion: "1.2.3")
        let value = try JSONValue.parse(data)
        #expect(value.path("format")?.stringValue == "lifeboat-backup")
        #expect(value.path("version")?.integerValue == 1)
        #expect(value.path("exportedAt")?.stringValue == "2026-12-04T00:00:00Z")
        #expect(value.path("app", "product")?.stringValue == "mac")
        #expect(value.path("app", "version")?.stringValue == "1.2.3")
        #expect(value.path("archive") == nil)
        #expect(BackupValidator.firstViolation(in: try unwrap(value.objectValue)) == nil)
        #expect(BackupExporter.fileName(for: now, calendar: Self.calendar) == "Lifeboat-2026-12-04.lifeboat.json")
    }
}
