import AppKit
import BrowserDriverKit
import Foundation
import LifeboatCore
import Testing
@testable import LifeboatUI

/// F9, backup and transfer file, through the export and import windows; and the other ways in
/// (build document X2): bookmarks HTML and search-spaces files, through their window.
@MainActor
@Suite("F9 acceptance: backup and transfer", .serialized)
struct AcceptanceF9Tests {
    static func temporaryFile(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-\(UUID().uuidString)-\(name)")
    }

    /// Exports through the window and returns the file written.
    static func export(from stage: SnapshotStage, includingArchive: Bool = false) async throws -> URL {
        let file = temporaryFile("export.lifeboat.json")
        stage.files.saveLocations = [file]
        try await stage.model.perform(CommandCatalog.ID.backupExport)
        #expect(await eventually { stage.panelWindow != nil })
        stage.controller.imports.exportIncludesArchive = includingArchive
        await stage.controller.imports.export()
        #expect(stage.controller.imports.exportedFile == file)
        stage.controller.imports.closeExport()
        return file
    }

    /// Given a Mac with 4 Spaces, when the user exports and then imports with Replace on a second
    /// Mac, then the second Mac shows the same 4 Spaces, items and rules.
    @Test("exporting 4 Spaces and importing with Replace on a second Mac gives the same Spaces, items and rules")
    func exportAndReplace() async throws {
        var file: URL?
        var spaces: [String] = []
        var itemCount = 0
        var rules: [String] = []
        try await withStage(.snapshot) { first in
            spaces = first.model.spaces.map(\.name)
            #expect(spaces.count == 4)
            itemCount = first.model.store.document.items.count
            rules = first.model.rules.map(\.summary)
            file = try await Self.export(from: first)
        }
        let exported = try #require(file)
        defer { try? FileManager.default.removeItem(at: exported) }
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: exported)) as? [String: Any])
        #expect(object["format"] as? String == "lifeboat-backup")

        try await withStage(.bare) { second in
            #expect(second.model.spaces.map(\.name) != spaces)
            second.files.files = [exported]
            try await second.model.perform(CommandCatalog.ID.backupImport)
            #expect(await eventually { second.panelWindow != nil })
            await second.controller.imports.chooseBackupFile()
            guard case .preview(let merge) = second.model.backupImport else {
                Issue.record("the file must preview")
                return
            }
            #expect(merge.mode == .merge, "Merge is offered first")
            second.model.setBackupImportMode(.replace)
            guard case .preview(let preview) = second.model.backupImport else { return }
            #expect(preview.mode == .replace)
            #expect(preview.after.spaces == 4)
            await second.settle()
            let window = try #require(second.panelWindow)
            #expect(speaks(window, "Everything in Lifeboat on this Mac is replaced by the file"))
            #expect(showsLine(window, "Replace") || speaks(window, "Replace"))

            await second.controller.imports.confirmBackupImport()
            guard case .finished = second.model.backupImport else {
                Issue.record("the import must finish")
                return
            }
            #expect(second.model.spaces.map(\.name) == spaces)
            #expect(second.model.store.document.items.count == itemCount)
            #expect(second.model.rules.map(\.summary) == rules)
        }
    }

    /// Given an import with Merge, when an item exists on both sides, then it appears once.
    @Test("merging a file whose items are already here shows each of them once")
    func mergeKeepsOneCopy() async throws {
        try await withStage(.snapshot) { stage in
            let file = try await Self.export(from: stage)
            defer { try? FileManager.default.removeItem(at: file) }
            let before = stage.model.store.document.items.count
            let urls = stage.model.store.document.items.compactMap(\.url)

            stage.files.files = [file]
            try await stage.model.perform(CommandCatalog.ID.backupImport)
            #expect(await eventually { stage.panelWindow != nil })
            await stage.controller.imports.chooseBackupFile()
            guard case .preview(let preview) = stage.model.backupImport else {
                Issue.record("the file must preview")
                return
            }
            #expect(preview.mode == .merge)
            #expect(preview.added == 0)
            await stage.controller.imports.confirmBackupImport()
            #expect(stage.model.store.document.items.count == before)
            #expect(stage.model.store.document.items.compactMap(\.url).sorted() == urls.sorted(), "each item once")
        }
    }

    /// The same file opens in the app and in the extension: the Mac side writes exactly the shared
    /// format and reads the shared fixtures' files. (The extension's own suite opens this format.)
    @Test("a file from a newer version is refused with a clear message, and nothing changes")
    func newerVersionRefused() async throws {
        try await withStage(.snapshot) { stage in
            let before = stage.model.store.document.serialized()
            stage.files.files = [SharedFixtures.url("backup/newer-version.lifeboat.json")]
            try await stage.model.perform(CommandCatalog.ID.backupImport)
            #expect(await eventually { stage.panelWindow != nil })
            await stage.controller.imports.chooseBackupFile()
            guard case .failed(let message, let reason) = stage.model.backupImport else {
                Issue.record("a newer file must be refused")
                return
            }
            #expect(reason == .newerVersion)
            #expect(message.contains("newer version of Lifeboat"))
            await stage.settle()
            #expect(speaks(try #require(stage.panelWindow), "newer version of Lifeboat"))
            #expect(stage.model.store.document.serialized() == before)
        }
    }

    @Test("the shared valid backup previews and imports through the window")
    func sharedFixtureImports() async throws {
        try await withStage(.bare) { stage in
            stage.files.files = [SharedFixtures.url("backup/valid-v1.lifeboat.json")]
            try await stage.model.perform(CommandCatalog.ID.backupImport)
            #expect(await eventually { stage.panelWindow != nil })
            await stage.controller.imports.chooseBackupFile()
            guard case .preview = stage.model.backupImport else {
                Issue.record("the shared fixture must preview")
                return
            }
            await stage.controller.imports.confirmBackupImport()
            guard case .finished = stage.model.backupImport else {
                Issue.record("the shared fixture must import")
                return
            }
        }
    }

    @Test("the export can include the archive")
    func exportWithArchive() async throws {
        try await withStage(.snapshot) { stage in
            let without = try await Self.export(from: stage)
            let with = try await Self.export(from: stage, includingArchive: true)
            defer {
                try? FileManager.default.removeItem(at: without)
                try? FileManager.default.removeItem(at: with)
            }
            let plain = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: without)) as? [String: Any])
            let full = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: with)) as? [String: Any])
            #expect(plain["archive"] == nil)
            #expect((full["archive"] as? [Any])?.isEmpty == false)
        }
    }
}

@MainActor
@Suite("Bookmarks and search-spaces import windows", .serialized)
struct OtherImportTests {
    @Test("a bookmarks file goes into the chosen Space through a preview, and a second import adds nothing")
    func bookmarks() async throws {
        try await withStage(.bare) { stage in
            let personal = try #require(stage.world.space(named: "Personal"))
            try await stage.model.perform(CommandCatalog.ID.importBookmarks)
            #expect(await eventually { stage.controller.auxiliary.window != nil })
            stage.controller.imports.bookmarksTarget = personal.id
            stage.files.files = [SharedFixtures.url("bookmarks-html/chrome.html")]
            await stage.controller.imports.chooseBookmarksFile()
            guard case .preview(let preview) = stage.model.sidebarImport else {
                Issue.record("the file must preview")
                return
            }
            #expect(preview.targetSpace == personal.id)
            #expect(preview.counts.pinnedTabs == 12 && preview.counts.folders == 3)
            await stage.settle()
            let window = try #require(stage.controller.auxiliary.window?.window)
            #expect(speaks(window, "12 pinned tabs, 3 folders into Personal"))
            await stage.controller.imports.confirmSidebarImport()
            guard case .finished(let summary) = stage.model.sidebarImport else { return }
            #expect(summary.added.pinnedTabs == 12)
            stage.controller.imports.closeSidebarImport()
            #expect(await eventually { stage.controller.auxiliary.window == nil })

            // The same file again adds nothing.
            try await stage.model.perform(CommandCatalog.ID.importBookmarks)
            stage.files.files = [SharedFixtures.url("bookmarks-html/chrome.html")]
            await stage.controller.imports.chooseBookmarksFile()
            guard case .preview(let again) = stage.model.sidebarImport else { return }
            #expect(!again.canImport)
            #expect(again.nothingNewNote != nil)
        }
    }

    @Test("a damaged bookmarks file names the part and changes nothing")
    func damagedBookmarks() async throws {
        try await withStage(.bare) { stage in
            let before = stage.model.store.document.serialized()
            try await stage.model.perform(CommandCatalog.ID.importBookmarks)
            stage.files.files = [SharedFixtures.url("bookmarks-html/damaged-not-a-bookmarks-file.html")]
            await stage.controller.imports.chooseBookmarksFile()
            guard case .failed(let message, let part) = stage.model.sidebarImport else {
                Issue.record("must be refused")
                return
            }
            #expect(part == .format)
            #expect(message.lowercased().contains(ImportFilePart.format.title.lowercased()))
            #expect(stage.model.store.document.serialized() == before)
            await stage.settle()
            #expect(speaks(try #require(stage.controller.auxiliary.window?.window), "Nothing in Lifeboat was changed"))
        }
    }

    @Test("a search-spaces file shows its Spaces with ticks and imports them")
    func searchSpaces() async throws {
        try await withStage(.bare) { stage in
            stage.model.showAuxiliaryPanel(.searchSpacesImport)
            #expect(await eventually { stage.controller.auxiliary.window != nil })
            stage.files.files = [SharedFixtures.url("search-spaces/simple.json")]
            await stage.controller.imports.chooseSearchSpacesFile()
            guard case .preview(let preview) = stage.model.sidebarImport else {
                Issue.record("the file must preview")
                return
            }
            #expect(preview.spaces.map(\.name) == ["Home"])
            await stage.controller.imports.confirmSidebarImport()
            guard case .finished(let summary) = stage.model.sidebarImport else { return }
            #expect(summary.added.pinnedTabs == 5)
            #expect(stage.world.space(named: "Home") != nil)
        }
    }
}
