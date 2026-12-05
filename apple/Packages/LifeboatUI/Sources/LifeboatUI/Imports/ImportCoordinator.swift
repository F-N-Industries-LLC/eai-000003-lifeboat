import AppKit
import BrowserDriverKit
import Foundation
import LifeboatCore

/// What the import and backup windows do besides calling the model: choosing files, asking Arc
/// to quit, writing an exported file. The views call this; the tests drive it the same way.
@MainActor
@Observable
public final class ImportCoordinator {
    /// Set while a file is being chosen or read.
    public private(set) var isBusy = false
    /// What an export wrote, for the export window to show.
    public private(set) var exportedFile: URL?
    public private(set) var exportProblem: String?
    /// Whether the export includes the archive.
    public var exportIncludesArchive = false
    /// Arc did not quit when asked.
    public private(set) var quitProblem: String?

    @ObservationIgnored private let model: LifeboatModel
    @ObservationIgnored private let system: SystemServices
    /// Asks Arc to quit and waits for it. The real one asks the running Arc through
    /// NSRunningApplication; true when Arc is no longer running.
    @ObservationIgnored public var quitArc: @MainActor () async -> Bool = ImportCoordinator.quitRunningArc

    public static let arcBundleIdentifier = "company.thebrowser.Browser"

    public init(model: LifeboatModel, system: SystemServices) {
        self.model = model
        self.system = system
    }

    // MARK: Arc

    /// Opening the Arc window: Arc's own file when it is on this Mac. Otherwise the window asks
    /// for a file.
    public func startArcImport() async {
        guard case .idle = model.arcImport, model.panel == .arcImport, model.arcSidebarIsAvailable else { return }
        _ = await model.beginArcImport(from: .arcLibrary)
    }

    /// "Choose File…": a sidebar file the user picked (an Arc sidebar from another Mac, or a copy).
    public func chooseArcFile() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let request = FileRequest(title: "Choose an Arc Sidebar File",
                                  message: "Arc keeps it as StorableSidebar.json in ~/Library/Application Support/Arc.",
                                  extensions: ["json"], directory: model.environment.arcSidebarURL.deletingLastPathComponent())
        guard let url = await system.files.chooseFile(request) else { return }
        model.cancelArcImport()
        _ = await model.beginArcImport(from: .file(url))
    }

    /// "Quit Arc": Arc is asked to quit (it saves its sidebar as it does), then the file is read.
    public func quitArcAndImport() async {
        guard case .arcIsRunning(let source) = model.arcImport, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        quitProblem = nil
        if await quitArc() {
            _ = await model.beginArcImport(from: source)
        } else {
            quitProblem = "Arc did not quit. Quit it yourself, then choose Check Again, or choose Import Anyway."
        }
    }

    public func checkArcAgain() async {
        guard case .arcIsRunning(let source) = model.arcImport else { return }
        quitProblem = nil
        _ = await model.beginArcImport(from: source)
    }

    public func importArcAnyway() async {
        quitProblem = nil
        _ = await model.importArcAnyway()
    }

    public func confirmArcImport() async {
        _ = await model.confirmArcImport()
    }

    /// Closes the Arc window. An import that was not confirmed changes nothing.
    public func closeArcImport() {
        model.cancelArcImport()
        quitProblem = nil
        if model.panel == .arcImport { model.dismissPanel() }
    }

    static func quitRunningArc() async -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: arcBundleIdentifier)
        guard !running.isEmpty else { return true }
        for app in running { app.terminate() }
        for _ in 0..<40 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if running.allSatisfy(\.isTerminated) { return true }
        }
        return false
    }

    // MARK: Bookmarks and search-spaces

    /// The Space a bookmarks file goes into, chosen before the file is read.
    public var bookmarksTarget: SpaceID?

    public func chooseBookmarksFile() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let request = FileRequest(title: "Choose a Bookmarks File",
                                  message: "Every browser can export its bookmarks as an HTML file.", extensions: ["html", "htm"])
        guard let url = await system.files.chooseFile(request) else { return }
        model.cancelSidebarImport()
        _ = await model.beginBookmarksImport(from: url, into: bookmarksTarget ?? model.activeSpaceID)
    }

    public func chooseSearchSpacesFile() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let request = FileRequest(title: "Choose a Search Spaces File",
                                  message: "The Spaces export of the Search browser, a .json file.", extensions: ["json"])
        guard let url = await system.files.chooseFile(request) else { return }
        model.cancelSidebarImport()
        _ = await model.beginSearchSpacesImport(from: url)
    }

    public func confirmSidebarImport() async {
        _ = await model.confirmSidebarImport()
    }

    public func closeSidebarImport() {
        model.cancelSidebarImport()
        model.dismissAuxiliaryPanel()
    }

    // MARK: Backup

    public func chooseBackupFile() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let request = FileRequest(title: "Choose a Lifeboat Backup",
                                  message: "A .lifeboat.json file from Lifeboat on a Mac, on Windows or in the extension.",
                                  extensions: ["json"], directory: model.dailyBackups.first?.deletingLastPathComponent())
        guard let url = await system.files.chooseFile(request) else { return }
        model.cancelBackupImport()
        _ = model.beginBackupImport(from: url, mode: .merge)
    }

    /// Opens a file the user dropped or opened from the Finder as a backup.
    public func openBackup(_ url: URL) {
        model.cancelBackupImport()
        _ = model.beginBackupImport(from: url, mode: .merge)
        model.showPanel(.backupImport)
    }

    public func confirmBackupImport() async {
        _ = await model.confirmBackupImport()
    }

    public func closeBackupImport() {
        model.cancelBackupImport()
        if model.panel == .backupImport { model.dismissPanel() }
    }

    /// "Export…": the file is written where the user says.
    public func export() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        exportProblem = nil
        let request = FileRequest(title: "Export a Lifeboat Backup",
                                  message: exportIncludesArchive ? "Spaces, pinned tabs, rules, settings and the archive."
                                      : "Spaces, pinned tabs, rules and settings.")
        guard let url = await system.files.chooseSaveLocation(request, suggestedName: model.suggestedBackupFileName) else { return }
        do {
            let data = try await model.exportBackup(includingArchive: exportIncludesArchive)
            try data.write(to: url, options: .atomic)
            exportedFile = url
        } catch {
            exportProblem = LifeboatModel.describe(error)
        }
    }

    public func revealExport() {
        if let exportedFile { system.revealInFinder(exportedFile) }
    }

    public func closeExport() {
        exportedFile = nil
        exportProblem = nil
        if model.panel == .backupExport { model.dismissPanel() }
    }

    public func reveal(_ url: URL) { system.revealInFinder(url) }
}
