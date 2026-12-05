import AppKit
import BrowserDriverKit
import Foundation
import LifeboatCore
import Testing
@testable import LifeboatUI

/// The shared fixtures (shared/fixtures), read from the repository.
enum SharedFixtures {
    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("shared/fixtures", isDirectory: true)
    }()

    static func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    static func expected(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: url(path))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Copies a fixture to where a world's model looks for Arc's own sidebar file.
    @MainActor
    static func placeAsArcSidebar(_ path: String, in world: DemoWorld) throws {
        let target = world.model.environment.arcSidebarURL
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.copyItem(at: url(path), to: target)
    }
}

@MainActor
extension SnapshotStage {
    /// The file chooser of this stage's pretend system.
    var files: FakeFileChooser { controller.system.files as! FakeFileChooser }

    /// The window the panel router shows now.
    var panelWindow: NSWindow? { controller.panels.window }

    /// Every folder of the active Space opened, so the sidebar lists everything.
    func expandAllFolders() throws {
        var changed = true
        while changed {
            changed = false
            for node in model.sidebar.flattenedPinned {
                if case .folder(let folder) = node, folder.isCollapsed {
                    try model.setFolderCollapsed(folder.id, false)
                    changed = true
                }
            }
        }
    }
}

/// F2, Arc import: the three acceptance scenarios through the import window, plus the quit-Arc
/// question with Import Anyway (build document X1 item 10).
@MainActor
@Suite("F2 acceptance: Arc import", .serialized)
struct AcceptanceF2Tests {
    /// Given Arc is installed with 3 Spaces and 40 pinned tabs, when the user starts import, then
    /// the preview reads "3 Spaces, 40 pinned tabs", and after confirming, the sidebar shows the
    /// same Spaces, folder nesting and order.
    @Test("the preview reads “3 Spaces, 40 pinned tabs” and the sidebar then shows the same Spaces, nesting and order")
    func importThreeSpaces() async throws {
        try await withStage(.bare) { stage in
            try SharedFixtures.placeAsArcSidebar("arc/acceptance-3-spaces-40-pins.json", in: stage.world)
            try await stage.model.perform(CommandCatalog.ID.arcImportStart)
            #expect(await eventually { stage.panelWindow != nil })
            #expect(await eventually { if case .preview = stage.model.arcImport { return true } else { return false } })
            guard case .preview(let preview) = stage.model.arcImport else { return }
            #expect(preview.headline == "3 Spaces, 40 pinned tabs")
            await stage.settle()
            let window = try #require(stage.panelWindow)
            #expect(speaks(window, "3 Spaces, 40 pinned tabs"))
            #expect(speaks(window, "Work") && speaks(window, "Side Projects"))

            await stage.controller.imports.confirmArcImport()
            guard case .finished(let summary) = stage.model.arcImport else {
                Issue.record("the import did not finish")
                return
            }
            #expect(summary.added.pinnedTabs == 40)

            let expected = try SharedFixtures.expected("arc/acceptance-3-spaces-40-pins.expected.json")
            let spaceNames = (expected["spaces"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            #expect(stage.model.spaces.map(\.name) == spaceNames)
            let items = expected["items"] as? [[String: Any]] ?? []
            for name in spaceNames {
                let space = try #require(stage.world.space(named: name))
                try await stage.model.activateSpace(space.id)
                await stage.settle()
                try stage.expandAllFolders()
                let shown = stage.model.sidebar.flattenedPinned.map { node -> String in
                    switch node {
                    case .folder(let folder): return "folder:\(folder.depth):\(folder.title)"
                    case .item(let item): return "pin:\(item.depth):\(item.title)"
                    }
                }
                let wanted = items.filter { $0["space"] as? String == name }.map { item -> String in
                    let depth = (item["folderPath"] as? [String] ?? []).count
                    return "\(item["kind"] as? String ?? ""):\(depth):\(item["title"] as? String ?? "")"
                }
                #expect(shown == wanted, "the sidebar of \(name) shows the same nesting and order")
            }
            // Nothing was opened: imported items wait, closed, until clicked.
            #expect(!stage.world.chrome.calls.contains { if case .open = $0 { return true } else { return false } })
            #expect(!stage.world.safari.calls.contains { if case .open = $0 { return true } else { return false } })
        }
    }

    /// Given an earlier import, when the user imports again after adding 2 pins in Arc, then
    /// exactly 2 new items appear and nothing is duplicated.
    @Test("importing again after 2 pins were added in Arc adds exactly those 2")
    func reimportAddsTwo() async throws {
        try await withStage(.bare) { stage in
            try SharedFixtures.placeAsArcSidebar("arc/acceptance-3-spaces-40-pins.json", in: stage.world)
            try await stage.model.perform(CommandCatalog.ID.arcImportStart)
            #expect(await eventually { if case .preview = stage.model.arcImport { return true } else { return false } })
            await stage.controller.imports.confirmArcImport()
            stage.controller.imports.closeArcImport()
            let before = stage.model.store.document.items.count

            try SharedFixtures.placeAsArcSidebar("arc/acceptance-3-spaces-40-pins-plus-2.json", in: stage.world)
            try await stage.model.perform(CommandCatalog.ID.arcImportStart)
            #expect(await eventually { if case .preview = stage.model.arcImport { return true } else { return false } })
            await stage.controller.imports.confirmArcImport()
            guard case .finished(let summary) = stage.model.arcImport else {
                Issue.record("the second import did not finish")
                return
            }
            #expect(summary.added.pinnedTabs == 2)
            #expect(summary.added.spaces == 0 && summary.added.folders == 0)
            #expect(stage.model.store.document.items.count == before + 2)
            #expect(stage.model.spaces.count == 3)
            await stage.settle()
            #expect(speaks(try #require(stage.panelWindow), summary.headline))
        }
    }

    /// Given a damaged file, when import runs, then existing data is unchanged and the message
    /// names the part that failed.
    @Test("a damaged file changes nothing and the message names the part that failed")
    func damagedFile() async throws {
        try await withStage(.snapshot) { stage in
            let before = stage.model.store.document.serialized()
            stage.files.files = [SharedFixtures.url("arc/damaged-truncated.json")]
            try await stage.model.perform(CommandCatalog.ID.arcImportStart)
            #expect(await eventually { stage.panelWindow != nil })
            await stage.controller.imports.chooseArcFile()
            guard case .failed(let message, let part) = stage.model.arcImport else {
                Issue.record("a damaged file must fail")
                return
            }
            #expect(part == .json)
            #expect(message.lowercased().contains(ArcFilePart.json.title.lowercased()))
            #expect(stage.model.store.document.serialized() == before, "nothing changed")
            await stage.settle()
            let window = try #require(stage.panelWindow)
            #expect(speaks(window, "Nothing in Lifeboat was changed"))
            #expect(speaks(window, ArcFilePart.json.title))

            // Each refusal of the fixtures names its own part.
            for (file, wanted) in [("arc/damaged-no-spaces.json", ArcFilePart.spaces), ("arc/damaged-wrong-shape.json", .sidebar)] {
                stage.files.files = [SharedFixtures.url(file)]
                await stage.controller.imports.chooseArcFile()
                guard case .failed(let text, let failed) = stage.model.arcImport else {
                    Issue.record("\(file) must fail")
                    continue
                }
                #expect(failed == wanted)
                #expect(text.lowercased().contains(wanted.title.lowercased()), "\(text)")
            }
            #expect(stage.model.store.document.serialized() == before)
        }
    }

    @Test("with Arc running, the window asks to quit it and offers Import Anyway with the stale-copy note")
    func arcIsRunning() async throws {
        try await withStage(.bare) { stage in
            try stage.world.placeArcSidebar()
            stage.world.arcRunning.isOn = true
            try await stage.model.perform(CommandCatalog.ID.arcImportStart)
            #expect(await eventually { if case .arcIsRunning = stage.model.arcImport { return true } else { return false } },
                    "state: \(stage.model.arcImport)")
            await stage.settle()
            let window = try #require(stage.panelWindow)
            #expect(speaks(window, "Quit Arc first"))
            #expect(speaks(window, "Import Anyway"))

            await stage.controller.imports.importArcAnyway()
            guard case .preview(let preview) = stage.model.arcImport else {
                Issue.record("Import Anyway must read the file")
                return
            }
            #expect(preview.staleNote == ArcImportPreview.staleCopyNote)

            // Or: Lifeboat asks Arc to quit, then reads the file.
            stage.model.cancelArcImport()
            try await stage.model.perform(CommandCatalog.ID.arcImportStart)
            #expect(await eventually { if case .arcIsRunning = stage.model.arcImport { return true } else { return false } })
            let world = stage.world
            stage.controller.imports.quitArc = { world.arcRunning.isOn = false; return true }
            await stage.controller.imports.quitArcAndImport()
            guard case .preview(let exact) = stage.model.arcImport else {
                Issue.record("after Arc quits the preview shows")
                return
            }
            #expect(exact.staleNote == nil)
        }
    }

    @Test("the preview's ticks, home browsers and summary of what could not be imported")
    func previewChoices() async throws {
        try await withStage(.bare) { stage in
            try stage.world.placeArcSidebar()
            try await stage.model.perform(CommandCatalog.ID.arcImportStart)
            #expect(await eventually { if case .preview = stage.model.arcImport { return true } else { return false } })
            guard case .preview(let preview) = stage.model.arcImport else { return }
            #expect(preview.spaces.map(\.name) == ["Studio", "Home", "Research"])
            #expect(preview.spaces.first { $0.name == "Research" }?.sourceProfile == "Profile 1")
            stage.model.setArcSpaceIncluded(1, false)
            stage.model.setArcSpaceHomeBrowser(0, .safari)
            guard case .preview(let changed) = stage.model.arcImport else { return }
            #expect(changed.headline == "2 Spaces, 9 pinned tabs")
            await stage.settle()
            let window = try #require(stage.panelWindow)
            #expect(speaks(window, "2 Spaces, 9 pinned tabs"))
            #expect(speaks(window, "Arc profile"))
            await stage.controller.imports.confirmArcImport()
            guard case .finished(let summary) = stage.model.arcImport else { return }
            #expect(stage.world.space(named: "Studio")?.homeBrowser == .safari)
            #expect(stage.world.space(named: "Home") == nil)
            #expect(summary.notImported.contains { $0.hasPrefix("1 Easel") })
            #expect(summary.notImported.contains { $0.hasPrefix("1 split view") })
            await stage.settle()
            #expect(speaks(try #require(stage.panelWindow), "What could not be imported"))
        }
    }
}
