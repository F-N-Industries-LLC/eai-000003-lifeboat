import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Fixes from the review of merging and storing: nothing changed after a deletion is deleted by it.
@Suite("Review fixes: merge")
struct ReviewMergeFixesTests {
    static let paired = MergeOptions(matchByIDOnly: true, keepJavaScriptEnabled: true, mergesSettingsByTime: true)

    static func document(_ value: JSONValue) throws -> LifeboatDocument {
        try BackupCodec.standard.decode(value)
    }

    @Test("A paired merge keeps a pin changed after its Space was deleted on the other side, and brings the Space back (shared/fixtures/backup/paired-revive.json)")
    func pairedRevival() throws {
        guard case .object(let root) = try Fixtures.json("backup/paired-revive.json"), case .array(let cases) = root["cases"]
        else { throw TestFailure.missing("cases") }
        #expect(cases.count >= 6)
        let formatter = ISO8601DateFormatter()
        for value in cases {
            guard case .object(let row) = value, case .string(let name) = row["name"], let device = row["device"],
                  let incoming = row["incoming"], case .object(let expect) = row["expect"] else { throw TestFailure.missing("row") }
            let plan = BackupImporter.plan(file: try Self.document(incoming), mode: .merge, device: try Self.document(device),
                                           options: Self.paired)
            func ids(_ key: String) -> [String] {
                guard case .array(let list) = expect[key] else { return [] }
                return list.compactMap { if case .string(let id) = $0 { return id } else { return nil } }
            }
            #expect(plan.result.spaces.map(\.id).sorted() == ids("spaces").sorted(), "\(name)")
            #expect(plan.result.items.map(\.id).sorted() == ids("items").sorted(), "\(name)")
            let tombstoned = Set(plan.result.tombstones.map(\.id))
            #expect(tombstoned.isSuperset(of: ids("tombstones")), "\(name)")
            #expect(tombstoned.isDisjoint(with: ids("spaces")), "\(name)")
            if case .string(let stamp) = expect["spaceUpdatedAt"] {
                #expect(plan.result.spaces.first?.updatedAt == formatter.date(from: stamp), "\(name)")
                #expect(plan.revivedSpaceIDs == ids("spaces"), "\(name)")
                #expect(plan.tombstonedSpaceIDs.isEmpty, "\(name)")
            }
            // The result is a valid document: every item's Space and folder exist.
            #expect(BackupValidator.firstDanglingReference(in: plan.result) == nil, "\(name)")
            let spaces = Set(plan.result.spaces.map(\.id))
            let items = Set(plan.result.items.map(\.id))
            for item in plan.result.items {
                if let space = item.spaceId { #expect(spaces.contains(space), "\(name)") }
                if let parent = item.parentId { #expect(items.contains(parent), "\(name)") }
            }
        }
    }
}

/// What a paired extension does with a document the app sends it (extension/src/core/pairing-merge.ts
/// mergeFromApp, as pairing-protocol.md describes it): records by id, the later `updatedAt` winning;
/// the later tombstone of the two for an id; a record whose tombstone is later than its `updatedAt`
/// is gone; a record only one side has, with no tombstone, stays.
func simulatedExtensionMerge(local: LifeboatDocument, incoming: LifeboatDocument) -> LifeboatDocument {
    var result = incoming
    var tombstones: [String: Tombstone] = [:]
    for tombstone in local.tombstones + incoming.tombstones where (tombstones[tombstone.id]?.deletedAt ?? .distantPast) < tombstone.deletedAt {
        tombstones[tombstone.id] = tombstone
    }
    func alive(_ id: String, _ updatedAt: Date?) -> Bool {
        guard let tombstone = tombstones[id] else { return true }
        return (updatedAt ?? .distantPast) > tombstone.deletedAt
    }
    var items: [String: Item] = [:]
    for item in incoming.items { items[item.id] = item }
    for item in local.items where (items[item.id]?.updatedAt ?? .distantPast) < (item.updatedAt ?? .distantPast) || items[item.id] == nil {
        items[item.id] = item
    }
    result.items = items.values.filter { alive($0.id, $0.updatedAt) }.sorted { $0.id < $1.id }
    var spaces: [String: Space] = [:]
    for space in incoming.spaces { spaces[space.id] = space }
    for space in local.spaces where spaces[space.id] == nil || (spaces[space.id]?.updatedAt ?? .distantPast) < (space.updatedAt ?? .distantPast) {
        spaces[space.id] = space
    }
    result.spaces = spaces.values.filter { alive($0.id, $0.updatedAt) }.sorted { $0.id < $1.id }
    let present = Set(result.items.map(\.id)).union(result.spaces.map(\.id))
    result.tombstones = tombstones.values.filter { !present.contains($0.id) }.sorted { $0.id < $1.id }
    return result
}

@MainActor
@Suite("Review fixes: undoing an import while paired")
struct ReviewImportUndoTests {
    @Test("Undoing an import goes out as the newest change: the restored pin and the removed pin both stick after the extension merges")
    func undoSticks() async throws {
        let harness = try Harness()
        let model = harness.model
        let work = try model.createSpace(name: "Work", homeBrowser: .chrome)
        let kept = try model.addPinnedItem(url: "https://docs.example.com/", title: "Docs", inSpace: work.id)
        let start = harness.clock.now

        // The file deletes Docs and adds Board, both after Docs was last changed.
        var file = model.document
        file.items.removeAll { $0.id == kept.id }
        file.tombstones.append(Tombstone(id: kept.id, deletedAt: start.addingTimeInterval(100)))
        let board = Item(spaceId: work.id, kind: .pin, title: "Board", url: "https://board.example.com/", order: 2)
        var stamped = board
        stamped.updatedAt = start.addingTimeInterval(100)
        file.items.append(stamped)
        harness.clock.advance(200)
        guard case .preview = model.beginBackupImport(data: file.serialized(), mode: .merge) else {
            Issue.record("The file was refused")
            return
        }
        _ = await model.confirmBackupImport()
        #expect(model.document.item(kept.id) == nil)
        #expect(model.document.item(board.id) != nil)
        // The extension was sent the document after the import.
        let extensionCopy = model.document

        // The user undoes the import; the app sends its document; the extension merges it and sends back what it holds.
        harness.clock.advance(10)
        try await model.undo()
        #expect(model.document.item(kept.id) != nil)
        #expect(model.document.item(board.id) == nil)
        let returned = simulatedExtensionMerge(local: extensionCopy, incoming: model.document)
        #expect(returned.items.contains { $0.id == kept.id })
        #expect(!returned.items.contains { $0.id == board.id })
        let plan = BackupImporter.plan(file: returned, mode: .merge, device: model.document, options: ReviewMergeFixesTests.paired)
        #expect(plan.result.item(kept.id) != nil)
        #expect(plan.result.item(board.id) == nil)
        #expect(plan.deletedIDs.isEmpty)
    }
}

@MainActor
@Suite("Review fixes: writing the data file")
struct ReviewAtomicWriteTests {
    func space(_ name: String) -> Space {
        Space(name: name, color: "#3366CC", homeBrowser: .chrome, archivePeriod: .hours12, order: 1)
    }

    @Test("A write keeps the old file in place until the new one replaces it, and keeps the old one as the previous copy")
    func writeNeverLeavesNoFile() throws {
        let directory = temporaryDirectory()
        let url = directory.appendingPathComponent("file.json")
        let previous = directory.appendingPathComponent("file.previous.json")
        try FileWriter.atomicWrite(Data("one".utf8), to: url, previous: previous)
        #expect(try String(contentsOf: url, encoding: .utf8) == "one")
        #expect(!FileManager.default.fileExists(atPath: previous.path))
        try FileWriter.atomicWrite(Data("two".utf8), to: url, previous: previous)
        try FileWriter.atomicWrite(Data("three".utf8), to: url, previous: previous)
        #expect(try String(contentsOf: url, encoding: .utf8) == "three")
        #expect(try String(contentsOf: previous, encoding: .utf8) == "two")
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("new").path))
        // The previous copy is its own file: writing the main file again does not change it.
        try FileWriter.atomicWrite(Data("four".utf8), to: url, previous: previous)
        #expect(try String(contentsOf: previous, encoding: .utf8) == "three")
        let attributes = try FileManager.default.attributesOfItem(atPath: previous.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }

    @Test("Lifeboat stopped after the new file was written but before it was moved into place: the newest change is kept")
    func crashBetweenTheRenames() throws {
        let clock = TestClock()
        let directory = temporaryDirectory()
        let store = try DocumentStore(directory: directory, clock: { clock.now })
        try store.transact("Add A") { $0.spaces.append(self.space("A")) }
        try store.transact("Add B") { $0.spaces.append(self.space("B")) }
        let main = directory.appendingPathComponent(DocumentStore.documentFileName)
        let staging = main.appendingPathExtension("new")
        // The state an interrupted write leaves: the complete new file beside a previous copy, and no main file.
        try FileManager.default.moveItem(at: main, to: staging)

        let reopened = try DocumentStore(directory: directory, clock: { clock.now })
        #expect(reopened.document.spaces.map(\.name).sorted() == ["A", "B"])
        #expect(reopened.recovery == .none)
        #expect(FileManager.default.fileExists(atPath: main.path))
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test("A half-written new file is not trusted: the previous copy is used")
    func tornStagingIsIgnored() throws {
        let clock = TestClock()
        let directory = temporaryDirectory()
        let store = try DocumentStore(directory: directory, clock: { clock.now })
        try store.transact("Add A") { $0.spaces.append(self.space("A")) }
        try store.transact("Add B") { $0.spaces.append(self.space("B")) }
        let main = directory.appendingPathComponent(DocumentStore.documentFileName)
        try FileManager.default.removeItem(at: main)
        try Data("{\"format\":\"lifeboat-backup\",\"vers".utf8).write(to: main.appendingPathExtension("new"))
        let reopened = try DocumentStore(directory: directory, clock: { clock.now })
        #expect(reopened.document.spaces.map(\.name) == ["A"])
        #expect(reopened.recovery == .restoredPreviousCopy(damagedCopy: nil))
    }
}

@MainActor
@Suite("Review fixes: settings stamps on import")
struct ReviewImportStampTests {
    @Test("Import with Replace takes settings.settingsUpdatedAt from the file as it is (shared/schema/README.md, Import: Replace)")
    func replaceKeepsTheFilesStamps() async throws {
        let harness = try Harness()
        let model = harness.model
        _ = try model.createSpace(name: "Work", homeBrowser: .chrome)
        var file = model.document
        file.settings.raw["appearance"] = "dark"
        let stamps: JSONObject = ["appearance": "2026-01-02T03:04:05Z", "sidebarMode": "2025-12-31T00:00:00Z"]
        file.settings.raw["settingsUpdatedAt"] = .object(stamps)
        harness.clock.advance(3600)
        guard case .preview = model.beginBackupImport(data: file.serialized(), mode: .replace) else {
            Issue.record("The file was refused")
            return
        }
        _ = await model.confirmBackupImport()
        #expect(model.document.settings.raw["appearance"] == "dark")
        #expect(model.document.settings.raw["settingsUpdatedAt"] == .object(stamps))
    }
}
