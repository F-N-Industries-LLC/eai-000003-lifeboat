import BrowserDriverKit
import Foundation

// The other ways in (build document X2): a bookmarks HTML file into one Space the user chose, and
// the `search-spaces` export of the Search browser. Both go through the preview, the matching and
// the all-or-nothing saving that Arc import uses: nothing is written before the user confirms,
// importing twice adds nothing the second time, and a failure changes nothing.

/// What the user sees before anything is written.
public struct SidebarImportPreview: Equatable, Sendable {
    public var kind: SidebarImportKind
    public var fileURL: URL
    /// A bookmarks file: the Space everything goes into, and the Spaces it could go into instead.
    public var targetSpace: SpaceID?
    public var targetSpaceName: String?
    /// A `search-spaces` file: its Spaces, each with a tick box, a home browser and its profile's name.
    public var spaces: [ArcSpaceChoice]
    /// What the file holds, for the Spaces that are ticked.
    public var counts: ArcImportCounts
    /// What would not be imported. For a bookmarks file `other` counts the links that are not web
    /// pages; for a `search-spaces` file `unpinnedTabs` counts its open tabs.
    public var skipped: ArcSkippedCounts
    /// What confirming would add to Lifeboat as it is now. Less than `counts` when some of it is already there.
    public var willAdd: ArcImportCounts
    /// How many of the file's items are already in Lifeboat and would be left as they are.
    public var alreadyPresent: Int

    /// "12 pinned tabs, 3 folders into Work" or "2 Spaces, 14 pinned tabs".
    public var headline: String {
        switch kind {
        case .bookmarks:
            var parts = [ArcImportCounts.plural(counts.pinnedTabs, "pinned tab", "pinned tabs")]
            if counts.folders > 0 { parts.append(ArcImportCounts.plural(counts.folders, "folder", "folders")) }
            return parts.joined(separator: ", ") + (targetSpaceName.map { " into \($0)" } ?? "")
        case .searchSpaces:
            return counts.headline
        }
    }

    /// False when confirming would add nothing.
    public var canImport: Bool { !willAdd.isEmpty }
    /// Said in place of the Import button's promise when everything is already there.
    public var nothingNewNote: String? {
        guard willAdd.isEmpty, !counts.isEmpty else { return nil }
        return "Everything in this file is already in Lifeboat. Importing it would add nothing."
    }
}

/// What an import did.
public struct SidebarImportSummary: Equatable, Sendable {
    public var kind: SidebarImportKind
    /// What was added. Items that were already in Lifeboat are not counted.
    public var added: ArcImportCounts
    /// The items that were added, in sidebar order.
    public var addedItems: [ArcImportedItem]
    /// Items of the file that were already in Lifeboat and were left as they are.
    public var alreadyPresent: Int
    /// What was not imported. For a bookmarks file `duplicates` includes the links that were
    /// already pinned in the Space, and `other` counts the links that are not web pages.
    public var skipped: ArcSkippedCounts
    /// A bookmarks file: the Space it went into.
    public var spaceName: String?

    public var headline: String {
        guard !added.isEmpty else { return "Everything in this file was already in Lifeboat. Nothing was added." }
        var parts: [String] = []
        if added.spaces > 0 { parts.append(ArcImportCounts.plural(added.spaces, "Space", "Spaces")) }
        if added.pinnedTabs > 0 { parts.append(ArcImportCounts.plural(added.pinnedTabs, "pinned tab", "pinned tabs")) }
        if added.folders > 0 { parts.append(ArcImportCounts.plural(added.folders, "folder", "folders")) }
        if added.favorites > 0 { parts.append(ArcImportCounts.plural(added.favorites, "favorite", "favorites")) }
        return "Imported \(parts.joined(separator: ", "))" + (spaceName.map { " into \($0)." } ?? ".")
    }

    /// One line for each kind of thing that was not imported, each naming what and how many.
    public var notImported: [String] {
        var lines: [String] = []
        func add(_ count: Int, _ one: String, _ many: String, _ reason: String) {
            if count > 0 { lines.append("\(ArcImportCounts.plural(count, one, many)): \(reason)") }
        }
        switch kind {
        case .bookmarks:
            add(skipped.duplicates, "duplicate", "duplicates", "the same address is already pinned in this Space.")
            add(skipped.other, "link", "links", "only links to web pages are imported.")
        case .searchSpaces:
            add(skipped.unpinnedTabs, "open tab", "open tabs", "tabs that were only open are not imported.")
            add(skipped.duplicates, "duplicate", "duplicates", "the same address was already imported in the same place.")
            add(skipped.other, "other item", "other items", "live folders and pins without a web address are not imported.")
        }
        return lines
    }
}

/// Where a bookmarks or `search-spaces` import stands. The UI shows one screen per case.
public enum SidebarImportState: Equatable, Sendable {
    case idle
    /// The file was read. Nothing has been written yet.
    case preview(SidebarImportPreview)
    /// The import was applied.
    case finished(SidebarImportSummary)
    /// The import failed and nothing was changed. `part` names the part of the file that failed.
    case failed(message: String, part: ImportFilePart?)
}

struct PendingSidebarImport {
    var kind: SidebarImportKind
    var url: URL
    var bookmarks: BookmarksFile?
    var sidebar: ArcSidebar?
    var target: SpaceID?
    var included: Set<Int> = []
    var homeBrowsers: [Int: BrowserID] = [:]
    var profiles: [Int: BrowserProfile] = [:]
}

public extension LifeboatModel {
    // MARK: Beginning

    /// Reads a bookmarks HTML file and shows the preview. Nothing is written until
    /// `confirmSidebarImport`.
    /// - Parameter space: the Space the file goes into. Nil means the active Space; the user can
    ///   change it in the preview with `setImportTargetSpace`.
    @discardableResult
    func beginBookmarksImport(from url: URL, into space: SpaceID? = nil) async -> SidebarImportState {
        pendingSidebarImport = nil
        guard document.settings.isEnabled(.otherImports) else {
            return finishSidebarImport(.failed(message: LifeboatError.moduleDisabled(.otherImports).message, part: nil))
        }
        guard let target = space.flatMap({ document.space($0)?.id }) ?? session.activeSpaceID ?? document.sortedSpaces.first?.id else {
            return finishSidebarImport(.failed(message: SidebarImportError.noSpace.message, part: nil))
        }
        do throws(SidebarImportError) {
            let file = try await Self.offMain { Result { () throws(SidebarImportError) in try BookmarksHTMLParser.read(url) } }
            guard !file.isEmpty else { throw SidebarImportError.nothingToImport(.bookmarks) }
            pendingSidebarImport = PendingSidebarImport(kind: .bookmarks, url: url, bookmarks: file, target: target)
            return finishSidebarImport(.preview(sidebarImportPreview()))
        } catch {
            return failSidebarImport(error, kind: .bookmarks)
        }
    }

    /// Reads a `search-spaces` file and shows the preview. Nothing is written until `confirmSidebarImport`.
    @discardableResult
    func beginSearchSpacesImport(from url: URL) async -> SidebarImportState {
        pendingSidebarImport = nil
        guard document.settings.isEnabled(.otherImports) else {
            return finishSidebarImport(.failed(message: LifeboatError.moduleDisabled(.otherImports).message, part: nil))
        }
        do throws(SidebarImportError) {
            let sidebar = try await Self.offMain { Result { () throws(SidebarImportError) in try SearchSpacesParser.read(url) } }
            let fallback = defaultHomeBrowser
            var browsers: [Int: BrowserID] = [:]
            for index in sidebar.spaces.indices { browsers[index] = fallback }
            pendingSidebarImport = PendingSidebarImport(kind: .searchSpaces, url: url, sidebar: sidebar,
                                                        included: Set(sidebar.spaces.indices), homeBrowsers: browsers)
            return finishSidebarImport(.preview(sidebarImportPreview()))
        } catch {
            return failSidebarImport(error, kind: .searchSpaces)
        }
    }

    /// Reads a file away from the main actor, so that a large one does not stall the window.
    private static func offMain<Value: Sendable>(_ work: @escaping @Sendable () -> Result<Value, SidebarImportError>) async throws(SidebarImportError) -> Value {
        let result = await Task.detached(priority: .userInitiated) { work() }.value
        return try result.get()
    }

    // MARK: The preview's choices

    /// A bookmarks import: chooses the Space the file goes into.
    func setImportTargetSpace(_ id: SpaceID) {
        guard var pending = pendingSidebarImport, pending.kind == .bookmarks, document.space(id) != nil else { return }
        pending.target = id
        pendingSidebarImport = pending
        sidebarImport = .preview(sidebarImportPreview())
    }

    /// A `search-spaces` import: ticks or unticks a Space. `index` is the Space's position in the file.
    func setImportSpaceIncluded(_ index: Int, _ included: Bool) {
        guard var pending = pendingSidebarImport, pending.sidebar?.spaces.indices.contains(index) == true else { return }
        if included { pending.included.insert(index) } else { pending.included.remove(index) }
        pendingSidebarImport = pending
        sidebarImport = .preview(sidebarImportPreview())
    }

    /// A `search-spaces` import: chooses the home browser of a Space about to be imported.
    func setImportSpaceHomeBrowser(_ index: Int, _ browser: BrowserID) {
        guard var pending = pendingSidebarImport, pending.sidebar?.spaces.indices.contains(index) == true else { return }
        if pending.homeBrowsers[index] != browser { pending.profiles[index] = nil }
        pending.homeBrowsers[index] = browser
        pendingSidebarImport = pending
        sidebarImport = .preview(sidebarImportPreview())
    }

    /// A `search-spaces` import: chooses the profile of its home browser a new Space will use.
    func setImportSpaceProfile(_ index: Int, directory: String?) {
        guard var pending = pendingSidebarImport, pending.sidebar?.spaces.indices.contains(index) == true else { return }
        if let directory {
            let browser = pending.homeBrowsers[index] ?? defaultHomeBrowser
            guard session.capabilities(of: browser)?.profiles ?? false,
                  let profile = session.connection(for: browser)?.profiles.first(where: { $0.directory == directory }) else { return }
            pending.profiles[index] = profile
        } else {
            pending.profiles[index] = nil
        }
        pendingSidebarImport = pending
        sidebarImport = .preview(sidebarImportPreview())
    }

    /// A `search-spaces` import: takes the browser profile the preview suggests for a Space.
    func useSuggestedImportProfile(_ index: Int) {
        guard var pending = pendingSidebarImport, let sidebar = pending.sidebar, sidebar.spaces.indices.contains(index),
              let suggestion = profileSuggestion(for: sidebar.spaces[index].space) else { return }
        pending.homeBrowsers[index] = suggestion.browser
        pending.profiles[index] = BrowserProfile(directory: suggestion.directory, name: suggestion.name)
        pendingSidebarImport = pending
        sidebarImport = .preview(sidebarImportPreview())
    }

    // MARK: Confirming

    /// Applies the import shown in the preview. It opens no tabs. All of it is one change, so it
    /// either happens completely or not at all, and one Undo takes it back.
    @discardableResult
    func confirmSidebarImport() async -> SidebarImportState {
        guard let pending = pendingSidebarImport else { return sidebarImport }
        var outcome: (summary: ArcImportSummary, space: String?)?
        do {
            switch pending.kind {
            case .bookmarks:
                guard let target = pending.target, let space = document.space(target) else { throw SidebarImportError.noSpace }
                guard let file = pending.bookmarks, !file.isEmpty else { throw SidebarImportError.nothingToImport(.bookmarks) }
                let fallback = defaultHomeBrowser
                try edit("Import bookmarks into “\(space.name)”") { draft in
                    outcome = (ArcImporter.apply(file.result, defaultBrowser: fallback, into: target, to: &draft), space.name)
                }
            case .searchSpaces:
                guard let plan = sidebarImportPlan(pending), !plan.result.counts.isEmpty else {
                    throw SidebarImportError.nothingToImport(.searchSpaces)
                }
                let fallback = defaultHomeBrowser
                // The empty Space Lifeboat made at setup gives way, so the imported Spaces keep their order.
                let starter = untouchedStarterSpaceID
                try edit("Import Spaces from Search") { draft in
                    if let starter { draft.spaces.removeAll { $0.id == starter } }
                    outcome = (ArcImporter.apply(plan.result, homeBrowsers: plan.browsers, profiles: plan.profiles,
                                                 defaultBrowser: fallback, to: &draft), nil)
                }
            }
        } catch let error as SidebarImportError {
            return failSidebarImport(error, kind: pending.kind)
        } catch {
            diagnostics.record(.importFailed, DiagnosticField(.source, .code(DiagnosticCode(pending.kind))),
                               DiagnosticField(.part, .code("save")))
            return finishSidebarImport(.failed(message: "The import could not be saved, so nothing was changed. \(Self.describe(error))",
                                               part: nil))
        }
        pendingSidebarImport = nil
        session.ensureActiveSpace()
        guard let outcome else { return finishSidebarImport(.idle) }
        var skipped = outcome.summary.skipped
        // A link already pinned in the chosen Space is a duplicate, as one repeated in the file is.
        if pending.kind == .bookmarks { skipped.duplicates += outcome.summary.alreadyPresentPinnedTabs }
        let summary = SidebarImportSummary(kind: pending.kind, added: outcome.summary.added, addedItems: outcome.summary.addedItems,
                                           alreadyPresent: outcome.summary.alreadyPresent, skipped: skipped, spaceName: outcome.space)
        logImport(DiagnosticCode(pending.kind), summary.added, skipped: skipped.total)
        return finishSidebarImport(.finished(summary))
    }

    /// Leaves the import without changing anything.
    func cancelSidebarImport() {
        pendingSidebarImport = nil
        sidebarImport = .idle
    }

    // MARK: Internals

    private func finishSidebarImport(_ state: SidebarImportState) -> SidebarImportState {
        sidebarImport = state
        refresh()
        return state
    }

    private func failSidebarImport(_ error: SidebarImportError, kind: SidebarImportKind) -> SidebarImportState {
        pendingSidebarImport = nil
        diagnostics.record(.importFailed, DiagnosticField(.source, .code(DiagnosticCode(kind))),
                           DiagnosticField(.part, .code(error.part.map { DiagnosticCode($0) } ?? "file")))
        return finishSidebarImport(.failed(message: error.message, part: error.part))
    }

    private func sidebarImportPlan(_ pending: PendingSidebarImport)
        -> (result: ArcImportResult, browsers: [String: BrowserID], profiles: [String: BrowserProfile])? {
        guard let sidebar = pending.sidebar else { return nil }
        var browsers: [String: BrowserID] = [:]
        var profiles: [String: BrowserProfile] = [:]
        for index in pending.included.sorted() where sidebar.spaces.indices.contains(index) {
            let name = sidebar.spaces[index].space.name
            browsers[name] = pending.homeBrowsers[index]
            profiles[name] = pending.profiles[index]
        }
        return (sidebar.result(including: pending.included), browsers, profiles)
    }

    private func sidebarImportPreview() -> SidebarImportPreview {
        guard let pending = pendingSidebarImport else {
            return SidebarImportPreview(kind: .bookmarks, fileURL: URL(fileURLWithPath: "/"), targetSpace: nil, targetSpaceName: nil,
                                        spaces: [], counts: ArcImportCounts(), skipped: ArcSkippedCounts(),
                                        willAdd: ArcImportCounts(), alreadyPresent: 0)
        }
        // A rehearsal on a copy says what confirming would add, without writing anything.
        var copy = document
        let fallback = defaultHomeBrowser
        switch pending.kind {
        case .bookmarks:
            let file = pending.bookmarks ?? BookmarksFile(items: [], skipped: BookmarksSkippedCounts())
            var rehearsal = ArcImportSummary(added: ArcImportCounts(), addedItems: [], alreadyPresent: 0, skipped: ArcSkippedCounts())
            if let target = pending.target, copy.space(target) != nil {
                rehearsal = ArcImporter.apply(file.result, defaultBrowser: fallback, into: target, to: &copy)
            }
            return SidebarImportPreview(kind: .bookmarks, fileURL: pending.url, targetSpace: pending.target,
                                        targetSpaceName: document.space(pending.target)?.name, spaces: [], counts: file.counts,
                                        skipped: file.result.skipped, willAdd: rehearsal.added,
                                        alreadyPresent: rehearsal.alreadyPresent)
        case .searchSpaces:
            guard let sidebar = pending.sidebar, let plan = sidebarImportPlan(pending) else {
                return SidebarImportPreview(kind: .searchSpaces, fileURL: pending.url, targetSpace: nil, targetSpaceName: nil,
                                            spaces: [], counts: ArcImportCounts(), skipped: ArcSkippedCounts(),
                                            willAdd: ArcImportCounts(), alreadyPresent: 0)
            }
            let rehearsal = ArcImporter.apply(plan.result, homeBrowsers: plan.browsers, profiles: plan.profiles,
                                              defaultBrowser: fallback, to: &copy)
            let choices = spaceChoices(for: sidebar, included: pending.included, homeBrowsers: pending.homeBrowsers,
                                       profiles: pending.profiles)
            return SidebarImportPreview(kind: .searchSpaces, fileURL: pending.url, targetSpace: nil, targetSpaceName: nil,
                                        spaces: choices, counts: plan.result.counts, skipped: plan.result.skipped,
                                        willAdd: rehearsal.added, alreadyPresent: rehearsal.alreadyPresent)
        }
    }
}
