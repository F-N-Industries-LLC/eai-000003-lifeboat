import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Build document X1 through the model: what the preview shows, Import Anyway, the profile
/// suggestion, lenient files and the size limit. The fixtures themselves are run one by one in
/// ArcImportTests.
@MainActor
@Suite("X1 Arc import reads imperfect files")
struct AdditionsX1Tests {
    func harness(arcSample: String?, chromeProfiles: [BrowserProfile]? = nil) async throws -> (Harness, URL) {
        let root = temporaryDirectory()
        let folder = root.appendingPathComponent("Arc", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("StorableSidebar.json")
        if let arcSample { try FileManager.default.copyItem(at: Fixtures.url("arc/\(arcSample).json"), to: file) }
        let harness = try Harness(directory: root, arcSidebar: file)
        if let chromeProfiles { harness.chrome.simSetProfiles(chromeProfiles) }
        try await harness.connectBoth()
        return (harness, file)
    }

    @Test("Item 1: a sidebar with items whose parent is missing imports, and the summary counts them")
    func strayItemsAreCounted() async throws {
        let (harness, _) = try await harness(arcSample: "lenient-missing-parent")
        let expected = try Fixtures.json("arc/lenient-missing-parent.expected.json")
        guard case .preview(let preview) = await harness.model.beginArcImport() else {
            Issue.record("refused: \(harness.model.arcImport)")
            return
        }
        #expect(preview.skipped.orphans == Int(expected.path("skipped", "orphans")?.integerValue ?? -1))
        guard case .finished(let summary) = await harness.model.confirmArcImport() else {
            Issue.record("did not finish: \(harness.model.arcImport)")
            return
        }
        #expect(summary.added == ArcExpectation.counts(expected.path("counts")))
        #expect(summary.notImported.contains { $0.hasPrefix("\(preview.skipped.orphans) stray") })
    }

    @Test("Item 2: a Space with no pinned section is imported empty, and the preview says so")
    func spaceWithoutPinnedSection() async throws {
        let (harness, _) = try await harness(arcSample: "lenient-space-without-sections")
        guard case .preview(let preview) = await harness.model.beginArcImport() else {
            Issue.record("refused: \(harness.model.arcImport)")
            return
        }
        let noted = preview.spaces.filter { $0.note == .noPinnedSection }
        #expect(noted.map(\.name) == ["Broken", "Half"])
        #expect(noted.allSatisfy { $0.pinnedTabs == 0 && $0.noteText == ArcSpaceNote.noPinnedSection.message })
        #expect(preview.notes.count == 2)
        #expect(preview.notes.first?.hasPrefix("Broken: ") == true)
        guard case .finished(let summary) = await harness.model.confirmArcImport() else { return }
        #expect(summary.emptySpaces == ["Broken", "Half"])
        #expect(harness.model.spaces.map(\.name).contains("Broken"))
    }

    @Test("Items 3 and 4: newContainerIDs first, either label form, and no global marker", arguments: [
        "container-lists-disagree", "section-labels-strings", "section-labels-objects", "no-global-marker",
    ])
    func layoutsImportThroughTheModel(_ sample: String) async throws {
        let (harness, _) = try await harness(arcSample: sample)
        let expected = try Fixtures.json("arc/\(sample).expected.json")
        guard case .preview(let preview) = await harness.model.beginArcImport() else {
            Issue.record("refused: \(harness.model.arcImport)")
            return
        }
        #expect(preview.counts == ArcExpectation.counts(expected.path("counts")))
        _ = await harness.model.confirmArcImport()
        #expect(ArcImporter.describe(harness.model.store.document) == ArcExpectation.items(expected.path("items")))
    }

    @Test("Item 5: the preview shows each Space's Arc profile and suggests a Chrome profile with the same name")
    func profilesAndSuggestions() async throws {
        let (harness, _) = try await harness(arcSample: "favorites-two-profiles", chromeProfiles: [
            BrowserProfile(directory: "Default", name: "Personal"),
            BrowserProfile(directory: "Profile 7", name: "Profile 3"),
        ])
        let model = harness.model
        let expected = ArcExpectation.spaces(try Fixtures.json("arc/favorites-two-profiles.expected.json").path("spaces"))
        guard case .preview(let preview) = await model.beginArcImport() else {
            Issue.record("refused: \(model.arcImport)")
            return
        }
        #expect(preview.spaces.map(\.arcProfile) == expected.map(\.arcProfile))
        // "Client" is on Arc's "Profile 3"; Chrome has a profile shown as "Profile 3".
        let client = try unwrap(preview.spaces.first { $0.name == "Client" })
        let suggestion = try unwrap(client.suggestedProfile)
        #expect(suggestion.browser == .chrome)
        #expect(suggestion.directory == "Profile 7")
        #expect(suggestion.title == "Use Google Chrome's profile “Profile 3”")
        // Nothing is applied by itself.
        #expect(client.profile == nil)
        // A Space on Arc's Default profile has no Chrome profile named "Default": no suggestion.
        #expect(preview.spaces.first { $0.name == "Home" }?.suggestedProfile == nil)

        model.useSuggestedArcProfile(client.id)
        guard case .preview(let after) = model.arcImport else { return }
        let chosen = try unwrap(after.spaces.first { $0.name == "Client" })
        #expect(chosen.homeBrowser == .chrome)
        #expect(chosen.profile == "Profile 7")
        #expect(chosen.suggestedProfile == nil)
        guard case .finished = await model.confirmArcImport() else { return }
        let space = try unwrap(model.spaces.first { $0.name == "Client" })
        #expect(space.profile == "Profile 7")
        #expect(space.homeBrowser == .chrome)
        // Favorites came profile by profile, the Default profile first.
        let favorites = ArcExpectation.items(try Fixtures.json("arc/favorites-two-profiles.expected.json").path("items"))
            .filter { $0.kind == .favorite }
        #expect(model.store.document.favorites.map(\.url) == favorites.map(\.url))
    }

    @Test("Item 5: no suggestion when no connected browser can target profiles")
    func noSuggestionWithoutProfiles() async throws {
        let (harness, _) = try await harness(arcSample: "favorites-two-profiles")
        try harness.model.disconnectBrowser(.chrome)
        guard case .preview(let preview) = await harness.model.beginArcImport() else { return }
        #expect(preview.spaces.allSatisfy { $0.suggestedProfile == nil })
    }

    @Test("Item 6: addresses that are not http or https are left out, and credentials are removed before storing")
    func addressHygiene() async throws {
        let (harness, _) = try await harness(arcSample: "addresses")
        _ = await harness.model.beginArcImport()
        guard case .finished = await harness.model.confirmArcImport() else {
            Issue.record("did not finish: \(harness.model.arcImport)")
            return
        }
        let stored = harness.model.store.document.items.compactMap(\.url)
        #expect(!stored.isEmpty)
        for url in stored {
            #expect(ImportText.isImportable(url))
            #expect(ImportText.removingCredentials(url) == url)
        }
        #expect(ImportText.removingCredentials("https://sam:hunter2@intranet.example.com/wiki") == "https://intranet.example.com/wiki")
        #expect(ImportText.removingCredentials("https://a@b@example.com/x?y=@z") == "https://example.com/x?y=@z")
        #expect(ImportText.removingCredentials("https://example.com/@user") == "https://example.com/@user")
        #expect(!ImportText.isImportable("javascript:alert(1)"))
        #expect(ImportText.isImportable("HTTPS://EXAMPLE.COM/"))
        let expected = ArcExpectation.items(try Fixtures.json("arc/addresses.expected.json").path("items"))
        #expect(ArcImporter.describe(harness.model.store.document) == expected)
    }

    @Test("Item 7: a file over 64 MB is refused by its size, names the part, and changes nothing")
    func oversizeFileThroughTheModel() async throws {
        let (harness, _) = try await harness(arcSample: nil)
        let model = harness.model
        let before = model.store.document
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let big = try paddedCopy(of: "arc/simple.json", toBytes: ImportLimits.maximumFileBytes + 1, padByte: 32, in: folder,
                                 named: "big.json")
        guard case .failed(let message, let part) = await model.beginArcImport(from: .file(big)) else {
            Issue.record("not refused: \(model.arcImport)")
            return
        }
        #expect(part == .size)
        #expect(message.lowercased().contains(ArcFilePart.size.title))
        #expect(model.store.document == before)
    }

    @Test("Item 10: with Arc running the user may Import Anyway; the preview says the copy may be old, and Arc's file is never changed")
    func importAnyway() async throws {
        let (harness, file) = try await harness(arcSample: "simple")
        let model = harness.model
        let original = try Data(contentsOf: file)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        harness.arcIsRunning = true
        #expect(await model.beginArcImport() == .arcIsRunning(source: .arcLibrary))
        #expect(ArcImportPreview.arcIsRunningMessage.contains("Quit Arc"))
        #expect(ArcImportPreview.arcIsRunningMessage.contains("import anyway"))
        // Import Anyway does nothing unless the import is waiting on Arc.
        guard case .preview(let preview) = await model.importArcAnyway() else {
            Issue.record("Import Anyway did not read the file: \(model.arcImport)")
            return
        }
        #expect(preview.arcWasRunning)
        #expect(preview.staleNote == ArcImportPreview.staleCopyNote)
        #expect(preview.staleNote?.contains("a few seconds old") == true)
        // Arc still running at confirmation does not stop an import the user chose to make anyway.
        guard case .finished = await model.confirmArcImport() else {
            Issue.record("did not finish: \(model.arcImport)")
            return
        }
        #expect(model.store.document.items.count == 7)
        #expect(try Data(contentsOf: file) == original)
        let after = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(after[.modificationDate] as? Date == attributes[.modificationDate] as? Date)
        // Without Arc running, a plain import carries no note.
        harness.arcIsRunning = false
        guard case .preview(let plain) = await model.beginArcImport() else { return }
        #expect(!plain.arcWasRunning)
        #expect(plain.staleNote == nil)
        #expect(await model.importArcAnyway() == model.arcImport)
    }

    @Test("Item 11: text that is not JSON, JSON with no sidebar, and a sidebar with no Spaces are refused with the part named")
    func stillRefused() async throws {
        let (harness, _) = try await harness(arcSample: nil)
        let parts: [(String, ArcFilePart)] = [("damaged-truncated", .json), ("damaged-wrong-shape", .sidebar), ("damaged-no-spaces", .spaces)]
        for (sample, part) in parts {
            let expected = try Fixtures.json("arc/\(sample).expected.json")
            #expect(expected.path("error", "part")?.stringValue == part.rawValue)
            guard case .failed(let message, let failed) = await harness.model.beginArcImport(from: .file(Fixtures.url("arc/\(sample).json"))) else {
                Issue.record("\(sample) was not refused")
                continue
            }
            #expect(failed == part)
            #expect(message.lowercased().contains(part.title.lowercased()))
        }
        #expect(harness.model.store.document.items.isEmpty)
    }

    @Test("Item 9: the Arc id travels in the backup file and still matches after a backup round trip")
    func arcIDSurvivesBackup() async throws {
        let (harness, _) = try await harness(arcSample: "acceptance-3-spaces-40-pins")
        let model = harness.model
        _ = await model.beginArcImport()
        _ = await model.confirmArcImport()
        let data = try await model.exportBackup()
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"arcId\""))
        // A fresh Lifeboat restores the backup, then imports the same Arc file again: nothing new.
        let (other, _) = try await self.harness(arcSample: "acceptance-3-spaces-40-pins")
        _ = other.model.beginBackupImport(data: data, mode: .replace)
        _ = await other.model.confirmBackupImport()
        let count = other.model.store.document.items.count
        #expect(count == model.store.document.items.count)
        _ = await other.model.beginArcImport()
        guard case .finished(let summary) = await other.model.confirmArcImport() else { return }
        #expect(summary.added.isEmpty)
        #expect(other.model.store.document.items.count == count)
    }
}
