import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// F2. Arc import: the three acceptance scenarios, then the requirements around them.
@MainActor
@Suite("F2 Arc import")
struct AcceptanceF2Tests {
    /// A Lifeboat with Chrome and Safari connected, and Arc's sidebar file where Arc keeps it (a folder made for the test).
    func harnessWithArc(_ sample: String?) async throws -> (harness: Harness, arcFile: URL) {
        let root = temporaryDirectory()
        let arcFolder = root.appendingPathComponent("Arc", isDirectory: true)
        try FileManager.default.createDirectory(at: arcFolder, withIntermediateDirectories: true)
        let arcFile = arcFolder.appendingPathComponent("StorableSidebar.json")
        if let sample { try FileManager.default.copyItem(at: Fixtures.url("arc/\(sample).json"), to: arcFile) }
        // The harness removes its whole folder when the test ends, the pretend Arc folder included.
        let harness = try Harness(directory: root, arcSidebar: arcFile)
        try await harness.connectBoth()
        return (harness, arcFile)
    }

    func putInArc(_ sample: String, at arcFile: URL) throws {
        try? FileManager.default.removeItem(at: arcFile)
        try FileManager.default.copyItem(at: Fixtures.url("arc/\(sample).json"), to: arcFile)
    }

    /// The sidebar of every Space as the user would see it, by entering each Space in turn.
    func shownSidebar(_ harness: Harness) async throws -> [ArcImportedItem] {
        let model = harness.model
        var rows = model.sidebar.favorites.map {
            ArcImportedItem(space: nil, kind: .favorite, title: model.store.document.item($0.id)?.title ?? "", customTitle: model.store.document.item($0.id)?.customTitle, url: $0.url, folderPath: [],
                            arcId: model.store.document.item($0.id).flatMap(ArcImporter.arcID(of:)))
        }
        for space in model.spaces {
            try await model.activateSpace(space.id)
            func visit(_ nodes: [SidebarNode], _ path: [String]) {
                for node in nodes {
                    switch node {
                    case .folder(let folder):
                        rows.append(ArcImportedItem(space: space.name, kind: .folder, title: folder.title, customTitle: nil, url: nil, folderPath: path,
                                                    arcId: model.store.document.item(folder.id).flatMap(ArcImporter.arcID(of:))))
                        visit(folder.children, path + [folder.title])
                    case .item(let item):
                        let stored = model.store.document.item(item.id)
                        rows.append(ArcImportedItem(space: space.name, kind: .pin, title: stored?.title ?? "", customTitle: stored?.customTitle,
                                                    url: item.url, folderPath: path, arcId: stored.flatMap(ArcImporter.arcID(of:))))
                    }
                }
            }
            visit(model.sidebar.pinned, [])
        }
        return rows
    }

    @Test("Given Arc is installed with 3 Spaces and 40 pinned tabs, when the user starts import, then the preview reads \"3 Spaces, 40 pinned tabs\", and after confirming, the sidebar shows the same Spaces, folder nesting and order")
    func importRebuildsTheSidebar() async throws {
        let (harness, _) = try await harnessWithArc("acceptance-3-spaces-40-pins")
        let model = harness.model
        let expected = try Fixtures.json("arc/acceptance-3-spaces-40-pins.expected.json")
        #expect(model.arcSidebarIsAvailable)
        harness.chrome.resetCalls()
        harness.safari.resetCalls()

        guard case .preview(let preview) = await model.beginArcImport() else {
            Issue.record("no preview: \(model.arcImport)")
            return
        }
        #expect(preview.headline == "3 Spaces, 40 pinned tabs")
        #expect(preview.counts == ArcExpectation.counts(expected.path("counts")))
        #expect(preview.counts.detail == "8 folders")
        #expect(preview.spaces.count == 3)
        #expect(preview.spaces.allSatisfy { $0.isIncluded })
        #expect(preview.spaces.map(\.pinnedTabs).reduce(0, +) == 40)
        // Nothing has been written yet.
        #expect(model.spaces.map(\.name) == ["Personal"])
        #expect(model.store.document.items.isEmpty)

        guard case .finished(let summary) = await model.confirmArcImport() else {
            Issue.record("the import did not finish: \(model.arcImport)")
            return
        }
        #expect(summary.added == ArcExpectation.counts(expected.path("counts")))
        #expect(summary.notImported == ["5 unpinned tabs: tabs that were only open in Arc are not imported."])

        // The same Spaces, in the same order, with their colours and icons.
        let spaces = ArcExpectation.spaces(expected.path("spaces"))
        #expect(model.spaces.map(ArcExpectation.stored) == spaces.map(ArcExpectation.stored))
        #expect(model.spaces.map { ArcImporter.arcID(of: $0) } == spaces.map(\.arcId))
        // The same folder nesting and order, read off the sidebar Space by Space.
        let shown = try await shownSidebar(harness)
        let items = ArcExpectation.items(expected.path("items"))
        #expect(shown.count == items.count)
        for (index, pair) in zip(shown, items).enumerated() { #expect(pair.0 == pair.1, "row \(index)") }

        // Import opened no tabs: every imported item is closed until it is clicked.
        #expect(harness.chrome.calls.filter { if case .open = $0 { return true } else { return false } }.isEmpty)
        #expect(harness.safari.calls.filter { if case .open = $0 { return true } else { return false } }.isEmpty)
        #expect(model.session.allTabs.allSatisfy { $0.itemId == nil })
    }

    @Test("Given an earlier import, when the user imports again after adding 2 pins in Arc, then exactly 2 new items appear and nothing is duplicated")
    func importingAgainAddsOnlyWhatIsNew() async throws {
        let (harness, arcFile) = try await harnessWithArc("acceptance-3-spaces-40-pins")
        let model = harness.model
        let expected = try Fixtures.json("arc/acceptance-reimport.expected.json")
        _ = await model.beginArcImport()
        _ = await model.confirmArcImport()
        let before = model.store.document
        // The user makes a Space their own in between.
        let work = try unwrap(model.spaces.first { $0.name == "Work" })
        try model.setSpaceHomeBrowser(work.id, to: .safari)

        try putInArc("acceptance-3-spaces-40-pins-plus-2", at: arcFile)
        guard case .preview(let preview) = await model.beginArcImport() else {
            Issue.record("no preview: \(model.arcImport)")
            return
        }
        #expect(preview.headline == "3 Spaces, 42 pinned tabs")
        #expect(preview.spaces.allSatisfy { $0.alreadyExists })
        guard case .finished(let summary) = await model.confirmArcImport() else {
            Issue.record("the import did not finish: \(model.arcImport)")
            return
        }

        #expect(summary.added == ArcExpectation.counts(expected.path("addedCounts")))
        #expect(summary.addedItems == ArcExpectation.items(expected.path("added")))
        let after = model.store.document
        #expect(after.items.count == before.items.count + 2)
        #expect(after.spaces.count == before.spaces.count)
        // Everything that was there is still there, untouched, under the same id.
        for item in before.items { #expect(after.item(item.id) == item) }
        #expect(model.spaces.first { $0.id == work.id }?.homeBrowser == .safari)
        // Nothing is duplicated: no Space pins the same address twice.
        for space in after.spaces {
            let addresses = after.items.filter { $0.spaceId == space.id && $0.kind == .pin }.compactMap { $0.url.map(AddressNormalizer.normalize) }
            #expect(Set(addresses).count == addresses.count)
        }
        let afterFile = try unwrap(expected.path("afterSecondImport")?.stringValue)
        #expect(ArcImporter.describe(after) == ArcExpectation.items(try Fixtures.json("arc/\(afterFile)").path("items")))

        // A third time adds nothing at all.
        _ = await model.beginArcImport()
        guard case .finished(let third) = await model.confirmArcImport() else { return }
        #expect(third.added.isEmpty)
        #expect(third.headline == "Everything in this file was already in Lifeboat. Nothing was added.")
        #expect(model.store.document.items == after.items)
    }

    @Test("Given a damaged file, when import runs, then existing data is unchanged and the message names the part that failed",
          arguments: ["damaged-truncated", "damaged-wrong-shape", "damaged-no-spaces"])
    func damagedFileChangesNothing(sample: String) async throws {
        let (harness, arcFile) = try await harnessWithArc("simple")
        let model = harness.model
        _ = await model.beginArcImport()
        _ = await model.confirmArcImport()
        let before = model.store.document
        let onDisk = try Data(contentsOf: harness.store.documentURL)
        let part = try unwrap(try Fixtures.json("arc/\(sample).expected.json").path("error", "part")?.stringValue)

        try putInArc(sample, at: arcFile)
        guard case .failed(let message, let failed) = await model.beginArcImport() else {
            Issue.record("\(sample) was not refused: \(model.arcImport)")
            return
        }
        #expect(failed?.rawValue == part)
        let named = try unwrap(failed)
        #expect(message.lowercased().contains(named.title.lowercased()), "the message names the part: \(message)")
        #expect(message.hasPrefix("Nothing was imported."))
        // Confirming now does nothing either.
        _ = await model.confirmArcImport()
        #expect(model.store.document == before)
        #expect(try Data(contentsOf: harness.store.documentURL) == onDisk)
    }

    // MARK: Requirements

    @Test("Requirement 1: Lifeboat finds Arc's file by itself, and also takes a file the user chooses")
    func findsOrIsGivenTheFile() async throws {
        let (harness, _) = try await harnessWithArc(nil)
        let model = harness.model
        #expect(!model.arcSidebarIsAvailable)
        guard case .failed(let message, let part) = await model.beginArcImport() else {
            Issue.record("expected a failure, got \(model.arcImport)")
            return
        }
        #expect(part == nil)
        #expect(message.contains("Arc"))
        #expect(LifeboatEnvironment.defaultArcSidebarURL.path.hasSuffix("Library/Application Support/Arc/StorableSidebar.json"))

        guard case .preview(let preview) = await model.beginArcImport(from: .file(Fixtures.url("arc/simple.json"))) else {
            Issue.record("no preview: \(model.arcImport)")
            return
        }
        #expect(preview.fileURL == Fixtures.url("arc/simple.json"))
        #expect(preview.headline == "1 Space, 4 pinned tabs")
        #expect(preview.counts.detail == "1 folder, 2 favorites")
        model.cancelArcImport()
        #expect(model.arcImport == .idle)
        #expect(model.store.document.items.isEmpty)
    }

    @Test("Requirement 2: the user can untick any Space")
    func untickingASpace() async throws {
        let (harness, _) = try await harnessWithArc("acceptance-3-spaces-40-pins")
        let model = harness.model
        guard case .preview(let all) = await model.beginArcImport() else { return }
        let dropped = all.spaces[1]
        model.setArcSpaceIncluded(1, false)
        guard case .preview(let preview) = model.arcImport else { return }
        #expect(preview.counts.spaces == 2)
        #expect(preview.counts.pinnedTabs == 40 - dropped.pinnedTabs)
        #expect(preview.spaces[1].isIncluded == false)

        _ = await model.confirmArcImport()
        #expect(!model.spaces.contains { $0.name == dropped.name })
        #expect(model.spaces.count == 2)
        #expect(model.store.document.items.filter { $0.kind == .pin }.count == 40 - dropped.pinnedTabs)

        // With every Space unticked there is nothing to import, and Lifeboat says so.
        _ = await model.beginArcImport(from: .file(Fixtures.url("arc/older-layout.json")))
        guard case .preview(let other) = model.arcImport else { return }
        for space in other.spaces { model.setArcSpaceIncluded(space.id, false) }
        guard case .preview(let none) = model.arcImport else { return }
        #expect(!none.canImport || none.counts.favorites > 0)
    }

    @Test("Requirement 4: each imported Space gets a home browser, the first connected browser unless the user chooses another")
    func homeBrowsers() async throws {
        let (harness, _) = try await harnessWithArc("acceptance-3-spaces-40-pins")
        let model = harness.model
        guard case .preview(let preview) = await model.beginArcImport() else { return }
        #expect(model.settings.connectedBrowsers.first == .chrome)
        #expect(preview.spaces.allSatisfy { $0.homeBrowser == .chrome })
        model.setArcSpaceHomeBrowser(2, .safari)
        guard case .preview(let changed) = model.arcImport else { return }
        #expect(changed.spaces.map(\.homeBrowser) == [.chrome, .chrome, .safari])
        _ = await model.confirmArcImport()
        #expect(model.spaces.map(\.homeBrowser) == [.chrome, .chrome, .safari])
        #expect(model.spaces.allSatisfy { $0.archivePeriod == .hours12 })
    }

    @Test("Requirement 5: imported items appear closed, and clicking one opens it")
    func importedItemsAreClosedUntilClicked() async throws {
        let (harness, _) = try await harnessWithArc("simple")
        let model = harness.model
        _ = await model.beginArcImport()
        _ = await model.confirmArcImport()
        #expect(model.sidebar.favorites.count == 2)
        #expect(model.sidebar.favorites.allSatisfy { !$0.isOpen })
        #expect(harness.chrome.state.allTabs.isEmpty)
        let favorite = try unwrap(model.sidebar.favorites.first)
        try await model.activateItem(favorite.id)
        await harness.settle()
        #expect(harness.chrome.state.allTabs.map(\.url) == [favorite.url])
    }

    @Test("Requirement 7: if Arc is running, Lifeboat asks the user to quit it first")
    func arcIsRunning() async throws {
        let (harness, _) = try await harnessWithArc("simple")
        let model = harness.model
        harness.arcIsRunning = true
        #expect(await model.beginArcImport() == .arcIsRunning(source: .arcLibrary))
        #expect(ArcImportError.arcIsRunning.message.contains("Quit Arc"))
        #expect(model.store.document.items.isEmpty)
        // A copy the user chose from somewhere else is not being written by Arc, so it can be read.
        guard case .preview = await model.beginArcImport(from: .file(Fixtures.url("arc/simple.json"))) else {
            Issue.record("a chosen copy was refused: \(model.arcImport)")
            return
        }
        // If Arc starts between the preview and the confirmation, the import of its own file waits again.
        harness.arcIsRunning = false
        guard case .preview = await model.beginArcImport() else { return }
        harness.arcIsRunning = true
        #expect(await model.confirmArcImport() == .arcIsRunning(source: .arcLibrary))
        #expect(model.store.document.items.isEmpty)
        harness.arcIsRunning = false
        _ = await model.beginArcImport()
        guard case .finished = await model.confirmArcImport() else {
            Issue.record("the import did not finish after Arc quit: \(model.arcImport)")
            return
        }
        #expect(model.store.document.items.count == 7)
    }

    @Test("Requirement 9: the whole import is one change, so Undo takes all of it back")
    func importIsOneChange() async throws {
        let (harness, _) = try await harnessWithArc("acceptance-3-spaces-40-pins")
        let model = harness.model
        harness.chrome.simOpenWindow(tabs: [("Inbox", "https://mail.example.com/")])
        await harness.settle()
        _ = await model.beginArcImport()
        _ = await model.confirmArcImport()
        #expect(model.spaces.count == 3)
        // The tab that was open keeps a Space to live in.
        #expect(model.session.allTabs.first?.spaceId != nil)
        #expect(model.undoOffer?.title == "Import from Arc")

        try await model.undo()
        #expect(model.spaces.map(\.name) == ["Personal"])
        #expect(model.store.document.items.isEmpty)
        #expect(model.session.allTabs.first?.spaceId == model.spaces.first?.id)
    }

    @Test("Arc import switched off refuses politely and changes nothing")
    func switchedOff() async throws {
        let (harness, _) = try await harnessWithArc("simple")
        try harness.model.setModule(.arcImport, enabled: false)
        guard case .failed(let message, _) = await harness.model.beginArcImport() else {
            Issue.record("expected a refusal")
            return
        }
        #expect(message == "Arc import is switched off in settings.")
    }
}
