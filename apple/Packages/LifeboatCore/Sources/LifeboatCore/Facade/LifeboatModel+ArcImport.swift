import BrowserDriverKit
import Foundation

/// Where an Arc import stands. The UI shows one screen per case.
public enum ArcImportState: Equatable, Sendable {
    case idle
    /// Arc is running and may be writing its file. Ask the user to quit Arc, then begin again.
    case arcIsRunning(source: ArcImportSource)
    /// The file was read. Nothing has been written yet.
    case preview(ArcImportPreview)
    /// The import was applied.
    case finished(ArcImportSummary)
    /// The import failed and nothing was changed. `part` names the part of the file that failed.
    case failed(message: String, part: ArcFilePart?)
}

struct PendingArcImport {
    var source: ArcImportSource
    var url: URL
    var sidebar: ArcSidebar
    var included: Set<Int>
    var homeBrowsers: [Int: BrowserID]
}

public extension LifeboatModel {
    /// True when Arc's sidebar file is on this Mac, so import can be offered without the user searching for it.
    var arcSidebarIsAvailable: Bool {
        FileManager.default.fileExists(atPath: environment.arcSidebarURL.path)
    }

    /// Starts an import: finds the file, checks that Arc is not running, reads it and shows the
    /// preview. Nothing is written until `confirmArcImport`.
    @discardableResult
    func beginArcImport(from source: ArcImportSource = .arcLibrary) async -> ArcImportState {
        pendingArcImport = nil
        guard document.settings.isEnabled(.arcImport) else {
            return finishArcImport(.failed(message: LifeboatError.moduleDisabled(.arcImport).message, part: nil))
        }
        let url: URL
        switch source {
        case .arcLibrary: url = environment.arcSidebarURL
        case .file(let chosen): url = chosen
        }
        if await arcMayBeWriting(url, source: source) {
            return finishArcImport(.arcIsRunning(source: source))
        }
        do {
            let sidebar = try ArcImporter.read(url)
            let fallback = defaultHomeBrowser
            var browsers: [Int: BrowserID] = [:]
            for index in sidebar.spaces.indices { browsers[index] = fallback }
            pendingArcImport = PendingArcImport(source: source, url: url, sidebar: sidebar,
                                                included: Set(sidebar.spaces.indices), homeBrowsers: browsers)
            return finishArcImport(.preview(arcPreview()))
        } catch {
            return finishArcImport(.failed(message: error.message, part: error.part))
        }
    }

    /// Ticks or unticks a Space in the preview. `index` is the Space's position in the file.
    func setArcSpaceIncluded(_ index: Int, _ included: Bool) {
        guard var pending = pendingArcImport, pending.sidebar.spaces.indices.contains(index) else { return }
        if included { pending.included.insert(index) } else { pending.included.remove(index) }
        pendingArcImport = pending
        arcImport = .preview(arcPreview())
    }

    /// Chooses the home browser of a Space about to be imported.
    func setArcSpaceHomeBrowser(_ index: Int, _ browser: BrowserID) {
        guard var pending = pendingArcImport, pending.sidebar.spaces.indices.contains(index) else { return }
        pending.homeBrowsers[index] = browser
        pendingArcImport = pending
        arcImport = .preview(arcPreview())
    }

    /// Applies the import shown in the preview. It opens no tabs: imported items appear closed
    /// until clicked. All of it is one change, so it either happens completely or not at all, and
    /// it can be undone.
    @discardableResult
    func confirmArcImport() async -> ArcImportState {
        guard let pending = pendingArcImport else { return arcImport }
        if await arcMayBeWriting(pending.url, source: pending.source) {
            return finishArcImport(.arcIsRunning(source: pending.source))
        }
        let result = pending.sidebar.result(including: pending.included)
        guard !result.counts.isEmpty else {
            return finishArcImport(.failed(message: ArcImportError.nothingSelected.message, part: nil))
        }
        var browsers: [String: BrowserID] = [:]
        for index in pending.included.sorted() {
            browsers[pending.sidebar.spaces[index].space.name] = pending.homeBrowsers[index]
        }
        let fallback = defaultHomeBrowser
        var summary: ArcImportSummary?
        // The empty Space Lifeboat made at setup gives way, so the imported Spaces keep their order.
        let starter = untouchedStarterSpaceID
        do {
            try edit("Import from Arc") { draft in
                if let starter { draft.spaces.removeAll { $0.id == starter } }
                summary = ArcImporter.apply(result, homeBrowsers: browsers, defaultBrowser: fallback, to: &draft)
            }
        } catch {
            return finishArcImport(.failed(message: "The import could not be saved, so nothing was changed. \(Self.describe(error))",
                                           part: nil))
        }
        pendingArcImport = nil
        session.ensureActiveSpace()
        guard let summary else { return finishArcImport(.idle) }
        return finishArcImport(.finished(summary))
    }

    /// Leaves the import without changing anything.
    func cancelArcImport() {
        pendingArcImport = nil
        arcImport = .idle
    }

    private func finishArcImport(_ state: ArcImportState) -> ArcImportState {
        arcImport = state
        refresh()
        return state
    }

    /// Arc may be writing its own file while it runs. A copy somewhere else is safe to read.
    private func arcMayBeWriting(_ url: URL, source: ArcImportSource) async -> Bool {
        let isArcsOwnFile = source == .arcLibrary
            || url.standardizedFileURL.path == environment.arcSidebarURL.standardizedFileURL.path
        guard isArcsOwnFile else { return false }
        return await environment.isArcRunning()
    }

    private func arcPreview() -> ArcImportPreview {
        guard let pending = pendingArcImport else {
            return ArcImportPreview(source: .arcLibrary, fileURL: environment.arcSidebarURL, spaces: [],
                                    counts: ArcImportCounts(), skipped: ArcSkippedCounts())
        }
        let result = pending.sidebar.result(including: pending.included)
        let existing = Set(document.spaces.map { ArcImporter.nameKey($0.name) })
        let fallback = defaultHomeBrowser
        let choices = pending.sidebar.spaces.enumerated().map { index, parsed in
            ArcSpaceChoice(id: index, name: parsed.space.name, color: parsed.space.color, icon: parsed.space.icon,
                           folders: parsed.items.filter { $0.kind == .folder }.count,
                           pinnedTabs: parsed.items.filter { $0.kind == .pin }.count,
                           isIncluded: pending.included.contains(index),
                           homeBrowser: pending.homeBrowsers[index] ?? fallback,
                           alreadyExists: existing.contains(ArcImporter.nameKey(parsed.space.name)))
        }
        return ArcImportPreview(source: pending.source, fileURL: pending.url, spaces: choices, counts: result.counts,
                                skipped: result.skipped)
    }
}
