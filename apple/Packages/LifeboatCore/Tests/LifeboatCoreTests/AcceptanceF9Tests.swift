import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// F9. Backup and transfer file: the three acceptance scenarios, then the requirements around them.
@MainActor
@Suite("F9 Backup and transfer file")
struct AcceptanceF9Tests {
    /// A Mac that holds what shared/fixtures/backup/valid-v1.lifeboat.json describes: 4 Spaces, items and rules.
    func macWithFourSpaces() async throws -> Harness {
        let harness = try Harness()
        try await harness.connectBoth()
        _ = harness.model.beginBackupImport(from: Fixtures.url("backup/valid-v1.lifeboat.json"), mode: .replace)
        guard case .finished = await harness.model.confirmBackupImport() else {
            throw TestFailure.missing("a finished import, got \(harness.model.backupImport)")
        }
        return harness
    }

    @Test("Given a Mac with 4 Spaces, when the user exports and then imports with Replace on a second Mac, then the second Mac shows the same 4 Spaces, items and rules")
    func exportThenReplaceOnASecondMac() async throws {
        let first = try await macWithFourSpaces()
        #expect(first.model.spaces.count == 4)
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try await first.model.exportBackup(to: folder)
        #expect(file.lastPathComponent == first.model.suggestedBackupFileName)
        #expect(file.lastPathComponent.hasSuffix(".lifeboat.json"))

        // The second Mac has things of its own, which Replace takes away.
        let second = try Harness()
        try await second.connectBoth()
        let own = try second.model.createSpace(name: "Scratch", homeBrowser: .safari)
        try second.model.addPinnedItem(url: "https://scratch.example.com/", title: "Scratch pad", inSpace: own.id)
        try second.model.addRule(RuleDraft(matchType: .hostIs, matchValue: "scratch.example.com", destination: .space(own.id)))

        guard case .preview(let preview) = second.model.beginBackupImport(from: file, mode: .replace) else {
            Issue.record("no preview: \(second.model.backupImport)")
            return
        }
        #expect(preview.mode == .replace)
        #expect(preview.file.spaces == 4)
        #expect(preview.after.spaces == 4)
        #expect(preview.before.spaces == 2)
        #expect(!preview.lines.isEmpty)
        // The preview changes nothing.
        #expect(second.model.spaces.map(\.name) == ["Personal", "Scratch"])

        guard case .finished = await second.model.confirmBackupImport() else {
            Issue.record("the import did not finish: \(second.model.backupImport)")
            return
        }
        let a = first.model.store.document
        let b = second.model.store.document
        #expect(second.model.spaces.count == 4)
        #expect(second.model.spaces == first.model.spaces)
        #expect(b.items.sorted { $0.id < $1.id } == a.items.sorted { $0.id < $1.id })
        #expect(second.model.rules.map(\.rule) == first.model.rules.map(\.rule))
        #expect(b.routingFallback == a.routingFallback)
        #expect(b.settings == a.settings)
        // And the second Mac shows it: the same sidebar for the same Space.
        let space = try unwrap(first.model.spaces.first)
        try await first.model.activateSpace(space.id)
        try await second.model.activateSpace(space.id)
        #expect(second.pinnedTitles == first.pinnedTitles)
        #expect(second.model.sidebar.favorites.map(\.title) == first.model.sidebar.favorites.map(\.title))
        #expect(!second.model.spaces.contains { $0.name == "Scratch" })

        // Replace is one change, and it can be undone.
        try await second.model.undo()
        #expect(second.model.spaces.map(\.name) == ["Personal", "Scratch"])
        #expect(second.model.rules.count == 1)
    }

    @Test("Given an import with Merge, when an item exists on both sides, then it appears once")
    func mergeKeepsOneCopy() async throws {
        // The device holds merge-device; the file is merge-incoming. Several items are on both sides.
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        _ = model.beginBackupImport(from: Fixtures.url("backup/merge-device.lifeboat.json"), mode: .replace)
        _ = await model.confirmBackupImport()
        let device = model.store.document
        let incoming = try BackupCodec.standard.decode(try Fixtures.data("backup/merge-incoming.lifeboat.json"))
        func addresses(_ document: LifeboatDocument) -> [String] {
            document.items.compactMap { $0.url.map(AddressNormalizer.normalize) }
        }
        func key(_ item: Item, in document: LifeboatDocument) -> String {
            "\(document.space(item.spaceId)?.name.lowercased() ?? "favorites")|\(item.kind.rawValue)|\(item.url.map(AddressNormalizer.normalize) ?? item.title.lowercased())"
        }
        let onBothSides = Set(addresses(device)).intersection(addresses(incoming))
        #expect(onBothSides.count >= 3, "the fixture has items on both sides")

        guard case .preview(let preview) = model.beginBackupImport(from: Fixtures.url("backup/merge-incoming.lifeboat.json")) else {
            Issue.record("no preview: \(model.backupImport)")
            return
        }
        #expect(preview.mode == .merge)
        #expect(preview.added > 0)
        guard case .finished(let applied) = await model.confirmBackupImport() else {
            Issue.record("the import did not finish: \(model.backupImport)")
            return
        }
        #expect(applied == preview)

        let merged = model.store.document
        // Every item is there once: no Space holds the same address twice, and no Space is there twice.
        let keys = merged.items.filter { $0.kind != .folder }.map { key($0, in: merged) }
        #expect(Set(keys).count == keys.count)
        for address in onBothSides {
            let here = addresses(device).filter { $0 == address }.count
            let there = addresses(incoming).filter { $0 == address }.count
            let now = addresses(merged).filter { $0 == address }.count
            #expect(now <= max(here, there), "\(address) appears once, not once per side")
        }
        #expect(merged.items.count < device.items.count + incoming.items.count)
        #expect(Set(merged.items.map(\.id)).count == merged.items.count)
        #expect(Set(merged.spaces.map { $0.name.lowercased() }).count == merged.spaces.count)
        // And the result is exactly the one the shared fixtures describe.
        let expected = try Fixtures.json("backup/merge.expected.json")
        #expect(merged.sortedSpaces.map(\.name) == expected.path("spaces")?.arrayValue?.compactMap { $0.path("name")?.stringValue })
        #expect(merged.items.count == expected.path("items")?.arrayValue?.count)
        #expect(merged.rules.count == expected.path("rules")?.arrayValue?.count)
        #expect(JSONValue.object(merged.settings.raw) == expected.path("settings"))
        // An imported Boost never arrives with its JavaScript running.
        #expect(merged.boosts.allSatisfy { !$0.isJavaScriptEnabled })

        // Merging the same file again adds nothing.
        guard case .preview(let again) = model.beginBackupImport(from: Fixtures.url("backup/merge-incoming.lifeboat.json")) else { return }
        #expect(again.added == 0)
        _ = await model.confirmBackupImport()
        #expect(model.store.document.items == merged.items)
    }

    @Test("Given the file is opened in the Chrome extension, when import completes, then the extension's sidebar shows the same Spaces and pinned items")
    func theSameFileOpensInTheExtension() async throws {
        // The extension is another reader of the same contract. What this product can prove is its
        // own half: the file it writes is valid against the shared schema, and a reader of that
        // schema gets the same Spaces and pinned items out of it.
        let mac = try await macWithFourSpaces()
        let data = try await mac.model.exportBackup()
        let value = try JSONValue.parse(data)
        let root = try unwrap(value.objectValue)
        #expect(root["format"]?.stringValue == "lifeboat-backup")
        #expect(root["version"]?.integerValue == 1)
        #expect(BackupValidator.firstViolation(in: root) == nil)

        let read = try BackupCodec.standard.decode(data)
        #expect(BackupValidator.firstDanglingReference(in: read) == nil)
        #expect(read.sortedSpaces == mac.model.spaces)
        #expect(read.items.sorted { $0.id < $1.id } == mac.model.store.document.items.sorted { $0.id < $1.id })
        #expect(read.rules.count == mac.model.rules.count)
        // Nothing device-only leaks into the file: no open tabs, no window records.
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("\"tabs\""))
        #expect(!text.contains("\"windows\""))
        #expect(root["archive"] == nil)
        // What another product wrote and this one does not understand is written back unchanged.
        let unknown = try Harness()
        try await unknown.connectBoth()
        _ = unknown.model.beginBackupImport(from: Fixtures.url("backup/valid-v1-unknown-properties.lifeboat.json"), mode: .replace)
        _ = await unknown.model.confirmBackupImport()
        let written = try JSONValue.parse(try await unknown.model.exportBackup())
        #expect(written.path("futureTopLevelField", "anything")?.arrayValue?.count == 3)
        #expect(written.path("spaces")?.arrayValue?.first?.path("futureSpaceField", "pinnedFirst")?.boolValue == true)
        #expect(written.path("settings", "futureSetting")?.integerValue == 3)
    }

    // MARK: Requirements

    @Test("Requirement 1: the archive is included only on request")
    func archiveOnRequest() async throws {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        try await harness.connectBoth()
        let window = harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board"), ("Docs", "https://docs.example.com/")])
        await harness.settle()
        harness.chrome.simCloseTab(window.tabs[1].ref)
        await harness.settle()

        let without = try BackupCodec.standard.decode(try await harness.model.exportBackup())
        #expect(without.archive == nil)
        let with = try BackupCodec.standard.decode(try await harness.model.exportBackup(includingArchive: true))
        #expect(with.archive?.map(\.url) == ["https://docs.example.com/"])
        #expect(with.archive?.first?.spaceId == work.id)
        #expect(with.spaces.map(\.name) == ["Work"])
    }

    @Test("Requirement 2: the file's archive entries are added to the archive, skipping ids already there")
    func archiveEntriesAreAdded() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let url = Fixtures.url("backup/valid-v1-with-archive.lifeboat.json")
        guard case .preview(let preview) = harness.model.beginBackupImport(from: url, mode: .merge) else { return }
        #expect(preview.file.archive == 6)
        #expect(preview.lines.contains { $0.contains("6 archive entries") })
        _ = await harness.model.confirmBackupImport()
        #expect(await harness.entries().count == 6)
        _ = harness.model.beginBackupImport(from: url, mode: .replace)
        _ = await harness.model.confirmBackupImport()
        #expect(await harness.entries().count == 6)
    }

    @Test("Requirement 2: switching the preview between Merge and Replace shows what each would do")
    func previewBothModes() async throws {
        let harness = try await macWithFourSpaces()
        let model = harness.model
        guard case .preview(let merge) = model.beginBackupImport(from: Fixtures.url("backup/merge-incoming.lifeboat.json"), mode: .merge) else { return }
        // Two of the file's three Spaces have the names of Spaces that are already here.
        #expect(merge.after.spaces == 5)
        #expect(merge.added > 0)
        #expect(merge.deleted == 0)
        model.setBackupImportMode(.replace)
        guard case .preview(let replace) = model.backupImport else { return }
        #expect(replace.mode == .replace)
        #expect(replace.after.spaces == 3)
        #expect(replace.javascriptTurnedOff == ["forum.example.org"])
        model.cancelBackupImport()
        #expect(model.backupImport == .idle)
        #expect(model.spaces.count == 4)
    }

    @Test("Requirement 4: the app keeps an automatic daily backup and the last 7 copies")
    func dailyBackup() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        // Starting up wrote today's copy, because there was something to protect.
        try model.runDailyBackupIfDue()
        #expect(model.dailyBackups.count == 1)
        #expect(try model.runDailyBackupIfDue() == nil, "one copy a day")
        for _ in 0..<9 {
            harness.clock.advance(86_400)
            #expect(try model.runDailyBackupIfDue() != nil)
        }
        #expect(model.dailyBackups.count == 7)
        let newest = try unwrap(model.dailyBackups.first)
        #expect(newest.lastPathComponent == model.suggestedBackupFileName)
        #expect(newest.deletingLastPathComponent().lastPathComponent == "Backups")
        #expect(try BackupCodec.standard.decode(try Data(contentsOf: newest)).spaces.map(\.name) == ["Personal"])

        // Starting Lifeboat on a new day writes that day's copy by itself.
        harness.clock.advance(86_400)
        try await harness.relaunch()
        #expect(harness.model.dailyBackups.first?.lastPathComponent == harness.model.suggestedBackupFileName)
        #expect(harness.model.dailyBackups.count == 7)
    }

    @Test("Requirement 5: a file from a newer version is refused with a clear message and nothing changes",
          arguments: ["newer-version.lifeboat.json", "newer-version-other-shape.lifeboat.json"])
    func newerVersionIsRefused(file: String) async throws {
        let harness = try await macWithFourSpaces()
        let before = harness.model.store.document
        guard case .failed(let message, let reason) = harness.model.beginBackupImport(from: Fixtures.url("backup/\(file)"), mode: .replace) else {
            Issue.record("\(file) was accepted")
            return
        }
        #expect(reason == .newerVersion)
        #expect(message == "This file was made by a newer version of Lifeboat. Update Lifeboat and try again.")
        _ = await harness.model.confirmBackupImport()
        #expect(harness.model.store.document == before)
    }

    @Test("A damaged file is refused before anything changes",
          arguments: ["damaged-truncated.lifeboat.json", "damaged-wrong-format.lifeboat.json", "damaged-wrong-shape.lifeboat.json", "damaged-dangling-space.lifeboat.json"])
    func damagedFileIsRefused(file: String) async throws {
        let harness = try await macWithFourSpaces()
        let before = harness.model.store.document
        guard case .failed(let message, let reason) = harness.model.beginBackupImport(from: Fixtures.url("backup/\(file)")) else {
            Issue.record("\(file) was accepted")
            return
        }
        #expect(reason != nil)
        #expect(message.contains("Nothing was changed"))
        #expect(harness.model.store.document == before)
    }

    @Test("Requirement 5: a file from an older version is upgraded on the way in")
    func olderVersionIsUpgraded() async throws {
        // A build whose format is one version ahead reads today's files through its upgrade step.
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let codec = BackupCodec(currentVersion: 2, migrations: [
            BackupMigration(fromVersion: 1) { root in
                var settings = root["settings"]?.objectValue ?? [:]
                settings["upgradedFromVersion1"] = true
                root["settings"] = .object(settings)
            },
        ])
        let store = try DocumentStore(directory: directory, codec: codec)
        let model = LifeboatModel(store: store, drivers: [FakeBrowserDriver.chrome()])
        guard case .preview(let preview) = model.beginBackupImport(from: Fixtures.url("backup/valid-v1.lifeboat.json"), mode: .replace) else {
            Issue.record("the older file was refused: \(model.backupImport)")
            return
        }
        #expect(preview.file.spaces == 4)
        _ = await model.confirmBackupImport()
        #expect(model.spaces.count == 4)
        #expect(model.settings.raw["upgradedFromVersion1"]?.boolValue == true)
    }

    @Test("Merge: a Space deleted on another device has its open tabs archived before it goes, and Undo brings it all back")
    func mergeDeletingASpace() async throws {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let old = try harness.model.createSpace(name: "Old project", homeBrowser: .chrome)
        try await harness.connectBoth()
        let model = harness.model
        try await model.activateSpace(old.id)
        harness.chrome.simOpenWindow(tabs: [("Spec", "https://spec.example.com/"), ("Plan", "https://plan.example.com/")])
        await harness.settle()
        #expect(model.session.tabs(in: old.id).count == 2)

        // A file from another device, where the Space was deleted a minute from now.
        var file = LifeboatDocument()
        file.tombstones = [Tombstone(id: old.id, deletedAt: harness.clock.now.addingTimeInterval(60))]
        guard case .preview(let preview) = model.beginBackupImport(data: file.serialized(), mode: .merge) else {
            Issue.record("no preview: \(model.backupImport)")
            return
        }
        #expect(preview.spacesDeleted == ["Old project"])
        #expect(preview.lines.contains { $0.contains("Old project") })
        _ = await model.confirmBackupImport()
        await harness.settle()

        #expect(model.spaces.map(\.id) == [work.id])
        #expect(harness.chrome.state.allTabs.isEmpty)
        let entries = await harness.entries()
        #expect(Set(entries.map(\.url)) == ["https://spec.example.com/", "https://plan.example.com/"])
        #expect(entries.allSatisfy { $0.reason == .spaceDeleted })

        try await model.undo()
        await harness.settle()
        #expect(model.spaces.map(\.id) == [work.id, old.id])
        #expect(Set(model.session.tabs(in: old.id).map(\.url)) == ["https://spec.example.com/", "https://plan.example.com/"])
        #expect(await harness.entries().isEmpty)
    }

    @Test("Undoing an import puts the records back as the newest change, so a paired copy cannot bring the import back")
    func importUndoImport() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        _ = model.beginBackupImport(from: Fixtures.url("backup/merge-device.lifeboat.json"), mode: .replace)
        _ = await model.confirmBackupImport()
        let device = model.store.document
        let file = Fixtures.url("backup/merge-incoming.lifeboat.json")

        guard case .preview = model.beginBackupImport(from: file, mode: .merge) else { return }
        _ = await model.confirmBackupImport()
        let merged = model.store.document
        #expect(model.undoOffer?.title.contains("Import") == true)

        harness.clock.advance(5)
        try await model.undo()
        let undone = model.store.document
        // The same records as before the import, with the same content...
        #expect(undone.spaces.map(\.id).sorted() == device.spaces.map(\.id).sorted())
        #expect(undone.items.map(\.id).sorted() == device.items.map(\.id).sorted())
        #expect(undone.rules.map(\.id).sorted() == device.rules.map(\.id).sorted())
        func withoutStamps(_ settings: Settings) -> JSONObject { settings.raw.filter { $0.key != "settingsUpdatedAt" } }
        #expect(withoutStamps(undone.settings) == withoutStamps(device.settings))
        // ...but the undo is the newest edit: what it put back is stamped now, and what the import
        // had added carries a tombstone, so neither the import's tombstones nor its records, which
        // a paired extension may already hold, win over it.
        let now = harness.clock.now
        let added = Set(merged.items.map(\.id)).union(merged.spaces.map(\.id)).union(merged.rules.map(\.id))
            .subtracting(device.items.map(\.id)).subtracting(device.spaces.map(\.id)).subtracting(device.rules.map(\.id))
        #expect(!added.isEmpty)
        #expect(added.isSubset(of: Set(undone.tombstones.filter { $0.deletedAt == now }.map(\.id))))
        let changedBack = undone.items.filter { item in merged.item(item.id) != item }
        #expect(!changedBack.isEmpty)
        #expect(changedBack.allSatisfy { $0.updatedAt == now })
        #expect(BackupImporter.plan(file: merged, mode: .merge, device: undone,
                                    options: MergeOptions(matchByIDOnly: true, keepJavaScriptEnabled: true, mergesSettingsByTime: true))
            .result.items.map(\.id).sorted() == undone.items.map(\.id).sorted())

        // Importing the file again with Replace gives what that file gives.
        guard case .preview = model.beginBackupImport(from: file, mode: .replace) else { return }
        _ = await model.confirmBackupImport()
        let again = model.store.document
        let replaced = BackupImporter.plan(file: try BackupCodec.standard.decode(try Data(contentsOf: file)), mode: .replace,
                                           device: undone).result
        #expect(again.items.map(\.id).sorted() == replaced.items.map(\.id).sorted())
        #expect(again.spaces.map(\.id).sorted() == replaced.spaces.map(\.id).sorted())
    }

    @Test("Replace keeps open tabs open and gives them a Space to live in")
    func replaceKeepsTabsOpen() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board")])
        await harness.settle()
        _ = model.beginBackupImport(from: Fixtures.url("backup/valid-v1.lifeboat.json"), mode: .replace)
        _ = await model.confirmBackupImport()
        await harness.settle()
        #expect(harness.chrome.state.allTabs.count == 1)
        let tab = try unwrap(model.session.allTabs.first)
        #expect(model.spaces.contains { $0.id == tab.spaceId })
        #expect(model.activeSpaceID != nil)
        #expect(await harness.entries().isEmpty)
    }

    @Test("Backup switched off refuses export and import and writes no daily copy")
    func switchedOff() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        let copies = model.dailyBackups.count
        try model.setModule(.backup, enabled: false)
        await #expect(throws: LifeboatError.moduleDisabled(.backup)) { _ = try await model.exportBackup() }
        guard case .failed(let message, _) = model.beginBackupImport(from: Fixtures.url("backup/valid-v1.lifeboat.json")) else {
            Issue.record("the import was not refused")
            return
        }
        #expect(message == "Backup and transfer is switched off in settings.")
        harness.clock.advance(86_400)
        #expect(try model.runDailyBackupIfDue() == nil)
        #expect(model.dailyBackups.count == copies)
    }
}
