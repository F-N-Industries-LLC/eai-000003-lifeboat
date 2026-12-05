import BrowserDriverKit
import Foundation

/// Where an Arc import stands. The UI shows one screen per case.
public enum ArcImportState: Equatable, Sendable {
    case idle
    /// Arc is running and may be writing its file. The UI offers two ways on: quit Arc and begin
    /// again, or `importArcAnyway()` (build document X1 item 10). `ArcImportPreview.arcIsRunningMessage`
    /// is the sentence to show.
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
    /// The browser profile chosen for each Space, by position.
    var profiles: [Int: BrowserProfile] = [:]
    /// The user chose Import Anyway while Arc was running.
    var arcWasRunning = false
}

public extension LifeboatModel {
    /// True when Arc's sidebar file is on this Mac, so import can be offered without the user searching for it.
    var arcSidebarIsAvailable: Bool {
        FileManager.default.fileExists(atPath: environment.arcSidebarURL.path)
    }

    /// Starts an import: finds the file, checks that Arc is not running, reads it and shows the
    /// preview. Nothing is written until `confirmArcImport`, and Arc's file is only ever read.
    ///
    /// - Parameter evenIfArcIsRunning: Import Anyway. The file is read although Arc may be writing
    ///   it, and the preview says that the copy may be a few seconds old.
    @discardableResult
    func beginArcImport(from source: ArcImportSource = .arcLibrary, evenIfArcIsRunning: Bool = false) async -> ArcImportState {
        pendingArcImport = nil
        guard document.settings.isEnabled(.arcImport) else {
            return finishArcImport(.failed(message: LifeboatError.moduleDisabled(.arcImport).message, part: nil))
        }
        let url: URL
        switch source {
        case .arcLibrary: url = environment.arcSidebarURL
        case .file(let chosen): url = chosen
        }
        let running = await arcMayBeWriting(url, source: source)
        if running, !evenIfArcIsRunning {
            return finishArcImport(.arcIsRunning(source: source))
        }
        do {
            let sidebar = try ArcImporter.read(url)
            let fallback = defaultHomeBrowser
            var browsers: [Int: BrowserID] = [:]
            for index in sidebar.spaces.indices { browsers[index] = fallback }
            pendingArcImport = PendingArcImport(source: source, url: url, sidebar: sidebar,
                                                included: Set(sidebar.spaces.indices), homeBrowsers: browsers,
                                                arcWasRunning: running)
            return finishArcImport(.preview(arcPreview()))
        } catch {
            diagnostics.record(.importFailed, DiagnosticField(.source, .code("arc")),
                               DiagnosticField(.part, .code(error.part.map { DiagnosticCode($0) } ?? "file")))
            return finishArcImport(.failed(message: error.message, part: error.part))
        }
    }

    /// Import Anyway (build document X1 item 10): reads Arc's file although Arc is running. Only
    /// does something while the import is waiting at `.arcIsRunning`.
    @discardableResult
    func importArcAnyway() async -> ArcImportState {
        guard case .arcIsRunning(let source) = arcImport else { return arcImport }
        return await beginArcImport(from: source, evenIfArcIsRunning: true)
    }

    /// Ticks or unticks a Space in the preview. `index` is the Space's position in the file.
    func setArcSpaceIncluded(_ index: Int, _ included: Bool) {
        guard var pending = pendingArcImport, pending.sidebar.spaces.indices.contains(index) else { return }
        if included { pending.included.insert(index) } else { pending.included.remove(index) }
        pendingArcImport = pending
        arcImport = .preview(arcPreview())
    }

    /// Chooses the home browser of a Space about to be imported. A profile chosen for another
    /// browser is dropped.
    func setArcSpaceHomeBrowser(_ index: Int, _ browser: BrowserID) {
        guard var pending = pendingArcImport, pending.sidebar.spaces.indices.contains(index) else { return }
        if pending.homeBrowsers[index] != browser { pending.profiles[index] = nil }
        pending.homeBrowsers[index] = browser
        pendingArcImport = pending
        arcImport = .preview(arcPreview())
    }

    /// Chooses the profile of its home browser that a Space about to be imported will use, by the
    /// profile's directory. Nil leaves the choice to the browser. A directory the home browser
    /// does not have, or a browser that cannot target profiles, changes nothing.
    func setArcSpaceProfile(_ index: Int, directory: String?) {
        guard var pending = pendingArcImport, pending.sidebar.spaces.indices.contains(index) else { return }
        if let directory {
            let browser = pending.homeBrowsers[index] ?? defaultHomeBrowser
            guard session.capabilities(of: browser)?.profiles ?? false,
                  let profile = session.connection(for: browser)?.profiles.first(where: { $0.directory == directory }) else { return }
            pending.profiles[index] = profile
        } else {
            pending.profiles[index] = nil
        }
        pendingArcImport = pending
        arcImport = .preview(arcPreview())
    }

    /// Takes the profile the preview suggests for a Space: its home browser becomes the suggested
    /// browser and its profile the one with the same name as the Space's Arc profile.
    func useSuggestedArcProfile(_ index: Int) {
        guard var pending = pendingArcImport, pending.sidebar.spaces.indices.contains(index),
              let suggestion = profileSuggestion(for: pending.sidebar.spaces[index].space) else { return }
        pending.homeBrowsers[index] = suggestion.browser
        pending.profiles[index] = BrowserProfile(directory: suggestion.directory, name: suggestion.name)
        pendingArcImport = pending
        arcImport = .preview(arcPreview())
    }

    /// Applies the import shown in the preview. It opens no tabs: imported items appear closed
    /// until clicked. All of it is one change, so it either happens completely or not at all, and
    /// it can be undone.
    @discardableResult
    func confirmArcImport() async -> ArcImportState {
        guard let pending = pendingArcImport else { return arcImport }
        if !pending.arcWasRunning, await arcMayBeWriting(pending.url, source: pending.source) {
            return finishArcImport(.arcIsRunning(source: pending.source))
        }
        let result = pending.sidebar.result(including: pending.included)
        guard !result.counts.isEmpty else {
            return finishArcImport(.failed(message: ArcImportError.nothingSelected.message, part: nil))
        }
        var browsers: [String: BrowserID] = [:]
        var profiles: [String: BrowserProfile] = [:]
        for index in pending.included.sorted() {
            let name = pending.sidebar.spaces[index].space.name
            browsers[name] = pending.homeBrowsers[index]
            profiles[name] = pending.profiles[index]
        }
        let fallback = defaultHomeBrowser
        var summary: ArcImportSummary?
        // The empty Space Lifeboat made at setup gives way, so the imported Spaces keep their order.
        let starter = untouchedStarterSpaceID
        do {
            try edit("Import from Arc") { draft in
                if let starter { draft.spaces.removeAll { $0.id == starter } }
                summary = ArcImporter.apply(result, homeBrowsers: browsers, profiles: profiles, defaultBrowser: fallback, to: &draft)
            }
        } catch {
            diagnostics.record(.importFailed, DiagnosticField(.source, .code("arc")), DiagnosticField(.part, .code("save")))
            return finishArcImport(.failed(message: "The import could not be saved, so nothing was changed. \(Self.describe(error))",
                                           part: nil))
        }
        pendingArcImport = nil
        session.ensureActiveSpace()
        guard let summary else { return finishArcImport(.idle) }
        logImport("arc", summary.added, skipped: summary.skipped.total)
        return finishArcImport(.finished(summary))
    }

    /// Leaves the import without changing anything.
    func cancelArcImport() {
        pendingArcImport = nil
        arcImport = .idle
    }

    internal func logImport(_ source: DiagnosticCode, _ added: ArcImportCounts, skipped: Int) {
        diagnostics.record(.importFinished, DiagnosticField(.source, .code(source)), DiagnosticField(.spaces, .count(added.spaces)),
                           DiagnosticField(.folders, .count(added.folders)), DiagnosticField(.pins, .count(added.pinnedTabs)),
                           DiagnosticField(.favorites, .count(added.favorites)), DiagnosticField(.skipped, .count(skipped)))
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

    /// A profile of a connected browser whose display name equals the Space's profile in the file.
    /// The Space's home browser is tried first.
    internal func profileSuggestion(for space: ArcImportedSpace, preferring browser: BrowserID? = nil) -> ArcProfileSuggestion? {
        guard let wanted = space.sourceProfile.map(ImportText.nameKey), !wanted.isEmpty else { return nil }
        var candidates = session.connections.filter { $0.isConnected && (session.capabilities(of: $0.id)?.profiles ?? false) }
        if let browser, let index = candidates.firstIndex(where: { $0.id == browser }) {
            candidates.insert(candidates.remove(at: index), at: 0)
        }
        for connection in candidates {
            if let profile = connection.profiles.first(where: { ImportText.nameKey($0.name) == wanted }) {
                return ArcProfileSuggestion(browser: connection.id, browserName: connection.descriptor.displayName,
                                            directory: profile.directory, name: profile.name)
            }
        }
        return nil
    }

    /// The preview rows for a parsed sidebar, shared by the Arc and the `search-spaces` import.
    internal func spaceChoices(for sidebar: ArcSidebar, included: Set<Int>, homeBrowsers: [Int: BrowserID],
                               profiles: [Int: BrowserProfile]) -> [ArcSpaceChoice] {
        let document = self.document
        let fallback = defaultHomeBrowser
        return sidebar.spaces.enumerated().map { index, parsed in
            let browser = homeBrowsers[index] ?? fallback
            let chosen = profiles[index]
            var suggestion = profileSuggestion(for: parsed.space, preferring: browser)
            if let found = suggestion, found.browser == browser, found.directory == chosen?.directory { suggestion = nil }
            return ArcSpaceChoice(id: index, name: parsed.space.name, color: parsed.space.color, icon: parsed.space.icon,
                                  folders: parsed.items.filter { $0.kind == .folder }.count,
                                  pinnedTabs: parsed.items.filter { $0.kind == .pin }.count,
                                  isIncluded: included.contains(index), homeBrowser: browser,
                                  alreadyExists: ArcImporter.match(for: parsed.space, in: document) != nil,
                                  sourceProfile: parsed.space.sourceProfile, note: parsed.space.note,
                                  noteText: parsed.space.note?.message, profile: chosen?.directory, suggestedProfile: suggestion)
        }
    }

    private func arcPreview() -> ArcImportPreview {
        guard let pending = pendingArcImport else {
            return ArcImportPreview(source: .arcLibrary, fileURL: environment.arcSidebarURL, spaces: [],
                                    counts: ArcImportCounts(), skipped: ArcSkippedCounts())
        }
        let result = pending.sidebar.result(including: pending.included)
        let choices = spaceChoices(for: pending.sidebar, included: pending.included, homeBrowsers: pending.homeBrowsers,
                                   profiles: pending.profiles)
        return ArcImportPreview(source: pending.source, fileURL: pending.url, spaces: choices, counts: result.counts,
                                skipped: result.skipped, arcWasRunning: pending.arcWasRunning)
    }
}
