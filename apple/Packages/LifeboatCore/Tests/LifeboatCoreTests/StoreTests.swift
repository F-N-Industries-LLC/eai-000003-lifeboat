import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

@MainActor
@Suite("Document store")
final class StoreTests {
    let directory = temporaryDirectory()
    let clock = TestClock()

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func open(codec: BackupCodec = .standard) throws -> DocumentStore {
        let clock = self.clock
        return try DocumentStore(directory: directory, clock: { clock.now }, codec: codec)
    }

    func addSpace(_ store: DocumentStore, _ name: String, browser: BrowserID = .chrome) throws -> Space {
        let space = Space(name: name, color: "#3B82F6", homeBrowser: browser, order: store.document.nextSpaceOrder)
        try store.transact("Create \(name)") { $0.spaces.append(space) }
        return space
    }

    @Test("The document is one JSON file in the injected directory, in the backup format")
    func oneFile() throws {
        let store = try open()
        _ = try addSpace(store, "Work")
        let data = try Data(contentsOf: directory.appendingPathComponent("lifeboat.json"))
        let onDisk = try BackupCodec.standard.decode(data)
        #expect(onDisk.spaces.map(\.name) == ["Work"])
        #expect(try JSONValue.parse(data).path("app", "product")?.stringValue == "mac")
        #expect(store.directory == directory)
        #expect(DocumentStore.defaultDirectory.path.hasSuffix("Library/Application Support/Lifeboat"))
    }

    @Test("Storage is the only source of truth: a second store on the same folder sees every change")
    func reopen() async throws {
        let store = try open()
        let space = try addSpace(store, "Work")
        try store.transact("Pin") {
            $0.items.append(Item(spaceId: space.id, kind: .pin, title: "Mail", url: "https://mail.example.com/", order: 1))
        }
        store.updateDevice { $0.activeSpaceId = space.id }
        await store.flush()

        let second = try open()
        #expect(second.recovery == .none)
        #expect(second.document.spaces == store.document.spaces)
        #expect(second.document.items == store.document.items)
        #expect(second.device.activeSpaceId == space.id)
    }

    @Test("Every mutation stamps updatedAt on the records it changed, and only on those")
    func stampsUpdatedAt() throws {
        let store = try open()
        let first = try addSpace(store, "Work")
        let created = clock.now
        #expect(store.document.space(first.id)?.updatedAt == created)

        clock.advance(60)
        let second = try addSpace(store, "Home")
        try store.transact("Rename") { draft in
            let index = try unwrap(draft.spaces.firstIndex { $0.id == second.id })
            draft.spaces[index].name = "House"
        }
        #expect(store.document.space(first.id)?.updatedAt == created)
        #expect(store.document.space(second.id)?.updatedAt == clock.now)

        // A change Lifeboat only observed does not count as an edit by the user.
        clock.advance(60)
        try store.transact("Observe", options: .observed) { draft in
            let index = try unwrap(draft.spaces.firstIndex { $0.id == first.id })
            draft.spaces[index].color = "#000000"
        }
        #expect(store.document.space(first.id)?.updatedAt == created)
        #expect(store.document.space(first.id)?.color == "#000000")
    }

    @Test("Deleting a record leaves a tombstone, and bringing it back removes it")
    func tombstones() async throws {
        let store = try open()
        let space = try addSpace(store, "Work")
        clock.advance(10)
        try store.transact("Delete") { $0.spaces.removeAll { $0.id == space.id } }
        #expect(store.document.tombstones.map(\.id) == [space.id])
        #expect(store.document.tombstones.first?.deletedAt == clock.now)

        try await store.undo()
        #expect(store.document.space(space.id)?.name == "Work")
        #expect(store.document.tombstones.isEmpty)
    }

    @Test("Undoing an addition leaves no tombstone, and a change to tombstones alone is still written")
    func tombstonesAreUndoneExactly() async throws {
        let store = try open()
        _ = try addSpace(store, "Work")
        try await store.undo()
        #expect(store.document.spaces.isEmpty)
        #expect(store.document.tombstones.isEmpty, "the Space was never deleted, its creation was taken back")

        // What an import does when the file only brings news of deletions.
        let deleted = Tombstone(id: LifeboatID.make(), deletedAt: clock.now)
        let result = try store.transact("Import") { $0.tombstones.append(deleted) }
        #expect(result.patch.hasNoRecordChanges)
        #expect(!result.patch.isEmpty)
        let reopened = try open()
        #expect(reopened.document.tombstones == [deleted])
        try await store.undo()
        #expect(store.document.tombstones.isEmpty)
    }

    @Test("A change that would leave a document the next launch could not read is refused and changes nothing")
    func neverWritesWhatItCannotRead() throws {
        let store = try open()
        let work = try addSpace(store, "Work")
        let onDisk = try Data(contentsOf: store.documentURL)
        // An id that is not a lowercase UUID, and an item in a Space that does not exist.
        #expect(throws: StoreError.self) {
            try store.transact("Bad id") { $0.spaces.append(Space(id: "not-an-id", name: "X", color: "#111111", homeBrowser: .chrome, order: 2)) }
        }
        #expect(throws: StoreError.self) {
            try store.transact("Dangling") {
                $0.items.append(Item(spaceId: LifeboatID.make(), kind: .pin, title: "Lost", url: "https://lost.example.com/", order: 1))
            }
        }
        #expect(store.document.spaces.map(\.id) == [work.id])
        #expect(store.document.items.isEmpty)
        #expect(try Data(contentsOf: store.documentURL) == onDisk)
        #expect(store.undoStack.offer(now: clock.now)?.title == "Create Work")
        #expect(try open().document.spaces.map(\.id) == [work.id])
    }

    @Test("Tombstones older than 90 days are dropped")
    func oldTombstones() throws {
        let store = try open()
        let space = try addSpace(store, "Work")
        try store.transact("Delete") { $0.spaces.removeAll { $0.id == space.id } }
        clock.advance(91 * 86_400)
        _ = try addSpace(store, "Later")
        #expect(store.document.tombstones.isEmpty)
    }

    @Test("A transaction whose body throws changes nothing")
    func failedTransaction() throws {
        let store = try open()
        _ = try addSpace(store, "Work")
        let before = store.document
        let revision = store.revision
        #expect(throws: LifeboatError.self) {
            try store.transact("Broken") { draft in
                draft.spaces.removeAll()
                throw LifeboatError.spaceNotFound
            }
        }
        #expect(store.document == before)
        #expect(store.revision == revision)
        #expect(store.undoStack.entries.count == 1)
    }

    @Test("Undo puts back exactly what the action changed and leaves later changes alone")
    func undoIsPrecise() async throws {
        let store = try open()
        let work = try addSpace(store, "Work")
        let home = try addSpace(store, "Home")
        try store.transact("Rename Work") { draft in
            let index = try unwrap(draft.spaces.firstIndex { $0.id == work.id })
            draft.spaces[index].name = "Office"
        }
        // Something Lifeboat observed after the rename.
        try store.transact("Observe", options: .observed) { draft in
            let index = try unwrap(draft.spaces.firstIndex { $0.id == home.id })
            draft.spaces[index].color = "#111111"
        }
        let undone = try await store.undo()
        #expect(undone?.title == "Rename Work")
        #expect(store.document.space(work.id)?.name == "Work")
        #expect(store.document.space(home.id)?.color == "#111111")
    }

    @Test("An undo entry with a time limit is gone once the time is up")
    func undoExpires() async throws {
        let store = try open()
        let space = try addSpace(store, "Work")
        try store.transact("Delete", options: TransactionOptions(undoExpiresAfter: 10)) { $0.spaces.removeAll { $0.id == space.id } }
        #expect(store.undoStack.offer(now: clock.now)?.title == "Delete")
        #expect(store.undoStack.offer(now: clock.now)?.expiresAt == clock.now.addingTimeInterval(10))
        clock.advance(11)
        // The entry underneath is the one that is offered now.
        #expect(store.undoStack.offer(now: clock.now)?.title == "Create Work")
    }

    @Test("A write never leaves a torn file: the old copy is kept until the new one is in place")
    func atomicWrite() throws {
        let store = try open()
        _ = try addSpace(store, "Work")
        _ = try addSpace(store, "Home")
        let main = try BackupCodec.standard.decode(try Data(contentsOf: store.documentURL))
        let previous = try BackupCodec.standard.decode(try Data(contentsOf: store.previousDocumentURL))
        #expect(main.spaces.map(\.name) == ["Work", "Home"])
        #expect(previous.spaces.map(\.name) == ["Work"])
        #expect(!FileManager.default.fileExists(atPath: store.documentURL.appendingPathExtension("new").path))
    }

    @Test("A torn data file falls back to the last good copy")
    func tornFile() throws {
        var store: DocumentStore? = try open()
        _ = try addSpace(try unwrap(store), "Work")
        _ = try addSpace(try unwrap(store), "Home")
        let url = try unwrap(store).documentURL
        store = nil
        // A crash in the middle of a write: half the bytes.
        let whole = try Data(contentsOf: url)
        try whole.prefix(whole.count / 2).write(to: url)

        let recovered = try open()
        guard case .restoredPreviousCopy(let damaged) = recovered.recovery else {
            Issue.record("expected the previous copy, got \(recovered.recovery)")
            return
        }
        #expect(recovered.document.spaces.map(\.name) == ["Work"])
        #expect(recovered.recovery.message != nil)
        // The damaged file is kept aside, and a readable file is back in place.
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(try unwrap(damaged)).path))
        #expect(try BackupCodec.standard.decode(try Data(contentsOf: url)).spaces.map(\.name) == ["Work"])
    }

    @Test("A missing data file falls back to the last good copy")
    func missingFile() throws {
        var store: DocumentStore? = try open()
        _ = try addSpace(try unwrap(store), "Work")
        _ = try addSpace(try unwrap(store), "Home")
        let url = try unwrap(store).documentURL
        store = nil
        // A crash between the two renames of a write: the new file never arrived.
        try FileManager.default.removeItem(at: url)

        let recovered = try open()
        #expect(recovered.recovery == .restoredPreviousCopy(damagedCopy: nil))
        #expect(recovered.document.spaces.map(\.name) == ["Work"])
    }

    @Test("With no good copy either, the newest daily backup is used")
    func fallsBackToDailyBackup() throws {
        var store: DocumentStore? = try open()
        _ = try addSpace(try unwrap(store), "Work")
        let backups = try unwrap(store).backupsDirectory
        _ = try BackupExporter.runDailyBackupIfDue(document: try unwrap(store).document, folder: backups, now: clock.now,
                                                   appVersion: "1.0.0")
        let main = try unwrap(store).documentURL
        let previous = try unwrap(store).previousDocumentURL
        store = nil
        try Data("{".utf8).write(to: main)
        try? FileManager.default.removeItem(at: previous)

        let recovered = try open()
        guard case .restoredDailyBackup = recovered.recovery else {
            Issue.record("expected a daily backup, got \(recovered.recovery)")
            return
        }
        #expect(recovered.document.spaces.map(\.name) == ["Work"])
    }

    @Test("With nothing to fall back to, Lifeboat starts empty and says so")
    func startsEmpty() throws {
        try Data("not json".utf8).write(to: directory.appendingPathComponent("lifeboat.json"))
        let store = try open()
        guard case .startedEmpty(let damaged) = store.recovery else {
            Issue.record("expected an empty start, got \(store.recovery)")
            return
        }
        #expect(damaged != nil)
        #expect(store.document.spaces.isEmpty)
        #expect(store.recovery.message != nil)
    }

    @Test("A first launch has nothing to recover")
    func firstLaunch() throws {
        let store = try open()
        #expect(store.recovery == .none)
        #expect(store.document.spaces.isEmpty)
        #expect(store.device.setupCompleted == false)
    }

    @Test("A data file from a newer version is left untouched and the store refuses to open")
    func newerVersionOnDisk() throws {
        let newer = try Fixtures.data("backup/newer-version.lifeboat.json")
        let url = directory.appendingPathComponent("lifeboat.json")
        try newer.write(to: url)
        #expect(throws: StoreError.newerVersion) { _ = try open() }
        #expect(try Data(contentsOf: url) == newer)
    }

    @Test("A data file from an older version is upgraded when the store opens")
    func olderVersionOnDisk() throws {
        // Version 1 pretending to be the old one: a test codec whose current version is 2.
        let store = try open()
        _ = try addSpace(store, "Work")
        let codec = BackupCodec(currentVersion: 2, migrations: [
            BackupMigration(fromVersion: 1) { root in
                var spaces = root["spaces"]?.arrayValue ?? []
                for index in spaces.indices {
                    var space = spaces[index].objectValue ?? [:]
                    space["name"] = .string((space["name"]?.stringValue ?? "") + " (upgraded)")
                    spaces[index] = .object(space)
                }
                root["spaces"] = .array(spaces)
            },
        ])
        let upgraded = try open(codec: codec)
        #expect(upgraded.document.spaces.map(\.name) == ["Work (upgraded)"])
    }

    @Test("Device state is written off the main thread and survives a damaged device file")
    func deviceState() async throws {
        let store = try open()
        store.updateDevice { $0.setupCompleted = true }
        store.updateDevice { $0.preferences["hidesDockIcon"] = true }
        await store.flush()
        #expect(try open().device.setupCompleted)

        store.updateDevice { $0.preferences["hidesDockIcon"] = false }
        await store.flush()
        // The newest device file is torn: the one before it is used.
        try Data("{\"setupCompleted\": tr".utf8).write(to: store.deviceURL)
        let recovered = try open()
        #expect(recovered.device.setupCompleted)
        #expect(recovered.device.preferences["hidesDockIcon"]?.boolValue == true)
    }

    @Test("Flushing waits for a write that had already started, so what is on disk is never older than what was flushed")
    func flushWaitsForWritesUnderWay() async throws {
        let store = try open()
        // The delayed write starts by itself after 400 ms. Flushing right around that moment must
        // still leave the newest state on disk before it returns.
        for (round, delay) in [392, 400, 408].enumerated() {
            store.updateDevice { $0.preferences["round"] = .int(Int64(round)) }
            try await Task.sleep(for: .milliseconds(delay))
            store.updateDevice { $0.preferences["late"] = .int(Int64(round)) }
            await store.flush()
            let onDisk = try JSONDecoder().decode(DeviceState.self, from: try Data(contentsOf: store.deviceURL))
            #expect(onDisk.preferences["round"] == .int(Int64(round)))
            #expect(onDisk.preferences["late"] == .int(Int64(round)))
            #expect(store.lastDeviceWriteError == nil)
        }
    }

    @Test("Observers hear about every change")
    func observers() throws {
        let store = try open()
        var documentChanges = 0
        var deviceChanges = 0
        let token = store.observe { change in
            switch change {
            case .document: documentChanges += 1
            case .device: deviceChanges += 1
            }
        }
        _ = try addSpace(store, "Work")
        store.updateDevice { $0.setupCompleted = true }
        store.updateDevice { $0.setupCompleted = true }
        #expect(documentChanges == 1)
        #expect(deviceChanges == 1)
        store.removeObserver(token)
        _ = try addSpace(store, "Home")
        #expect(documentChanges == 1)
    }
}
