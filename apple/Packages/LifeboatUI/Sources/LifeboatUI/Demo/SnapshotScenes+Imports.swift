import AppKit
import BrowserDriverKit
import LifeboatCore

extension SnapshotScenes {
    /// A file in the world's own temporary folder.
    static func demoFile(_ name: String, _ contents: Data, in stage: SnapshotStage) throws -> URL {
        let url = stage.world.directory.appendingPathComponent(name)
        try contents.write(to: url, options: .atomic)
        return url
    }

    static var files: (SnapshotStage) -> FakeFileChooser? {
        { $0.controller.system.files as? FakeFileChooser }
    }

    static func panelWindow(_ stage: SnapshotStage) throws -> SnapshotSubject {
        guard let window = stage.controller.panels.window else { throw SceneError.missing("import window") }
        return .window(window)
    }

    /// An invented bookmarks file, in the shape Chrome exports.
    static let demoBookmarks = Data("""
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
    <TITLE>Bookmarks</TITLE>
    <H1>Bookmarks</H1>
    <DL><p>
        <DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
        <DL><p>
            <DT><A HREF="https://news.example/front">Front page</A>
            <DT><A HREF="https://read.example/later">Read later</A>
            <DT><H3>Recipes</H3>
            <DL><p>
                <DT><A HREF="https://cooking.example/weeknight-ramen">Weeknight ramen</A>
                <DT><A HREF="https://cooking.example/focaccia">Focaccia</A>
            </DL><p>
            <DT><A HREF="javascript:void(0)">A bookmarklet</A>
        </DL><p>
        <DT><H3>Travel</H3>
        <DL><p>
            <DT><A HREF="https://flights.example/lis">Flights to Lisbon</A>
            <DT><A HREF="https://maps.example/alfama">Alfama walking map</A>
        </DL><p>
    </DL><p>
    """.utf8)

    static var imports: [SnapshotScene] {
        [
            SnapshotScene("import-arc-preview", options: .bare) { stage in
                try stage.world.placeArcSidebar()
                try await stage.model.perform(CommandCatalog.ID.arcImportStart)
                await stage.settle()
                return try panelWindow(stage)
            },
            SnapshotScene("import-arc-running", options: .bare) { stage in
                try stage.world.placeArcSidebar()
                stage.world.arcRunning.isOn = true
                try await stage.model.perform(CommandCatalog.ID.arcImportStart)
                await stage.settle()
                return try panelWindow(stage)
            },
            SnapshotScene("import-arc-summary", options: .bare) { stage in
                try stage.world.placeArcSidebar()
                try await stage.model.perform(CommandCatalog.ID.arcImportStart)
                await stage.settle()
                await stage.controller.imports.confirmArcImport()
                return try panelWindow(stage)
            },
            SnapshotScene("import-arc-failed", options: .bare) { stage in
                let damaged = DemoArcSidebar.data().prefix(900)
                let url = try demoFile("StorableSidebar-copy.json", Data(damaged), in: stage)
                files(stage)?.files = [url]
                try await stage.model.perform(CommandCatalog.ID.arcImportStart)
                await stage.settle()
                await stage.controller.imports.chooseArcFile()
                return try panelWindow(stage)
            },
            SnapshotScene("import-bookmarks-preview") { stage in
                let url = try demoFile("Bookmarks.html", demoBookmarks, in: stage)
                files(stage)?.files = [url]
                try await stage.model.perform(CommandCatalog.ID.importBookmarks)
                await stage.settle()
                stage.controller.imports.bookmarksTarget = stage.world.space(named: "Reading")?.id
                await stage.controller.imports.chooseBookmarksFile()
                guard let window = stage.controller.auxiliary.window?.window else { throw SceneError.missing("bookmarks window") }
                return .window(window)
            },
            SnapshotScene("backup-export") { stage in
                try await stage.model.perform(CommandCatalog.ID.backupExport)
                await stage.settle()
                return try panelWindow(stage)
            },
            SnapshotScene("backup-import-preview") { stage in
                let data = try await stage.model.exportBackup()
                let url = try demoFile("Lifeboat-2026-12-07.lifeboat.json", data, in: stage)
                // A rule and a pin on this Mac that the file does not have.
                try stage.model.addPinnedItem(url: "https://garden.example/calendar", title: "Seed calendar",
                                              inSpace: try space("Personal", in: stage).id)
                files(stage)?.files = [url]
                try await stage.model.perform(CommandCatalog.ID.backupImport)
                await stage.settle()
                await stage.controller.imports.chooseBackupFile()
                stage.model.setBackupImportMode(.replace)
                return try panelWindow(stage)
            },
            SnapshotScene("backup-import-refused") { stage in
                let newer = Data(#"{"format":"lifeboat-backup","version":99,"exportedAt":"2027-01-01T00:00:00Z","spaces":[]}"#.utf8)
                let url = try demoFile("From-a-newer-Lifeboat.lifeboat.json", newer, in: stage)
                files(stage)?.files = [url]
                try await stage.model.perform(CommandCatalog.ID.backupImport)
                await stage.settle()
                await stage.controller.imports.chooseBackupFile()
                return try panelWindow(stage)
            },
        ]
    }
}
