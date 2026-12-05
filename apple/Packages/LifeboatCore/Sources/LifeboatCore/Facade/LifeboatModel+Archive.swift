import BrowserDriverKit
import Foundation

// The archive (F8): searching, filtering, restoring, retention, clearing, the automatic check and
// the background loop that runs it.

/// The archive list as the archive panel shows it.
public struct ArchivePanelState: Equatable, Sendable {
    /// What the search field holds.
    public var text = ""
    public var space: ArchiveSpaceFilter = .all
    /// The entries that match, newest first. More are fetched with `loadMoreArchive()`.
    public var entries: [ArchiveEntry] = []
    /// How many entries match in all.
    public var matchCount = 0
    /// How many entries the archive holds.
    public var totalCount = 0
    /// The Spaces that have entries, for the filter control.
    public var facets: [ArchiveSpaceFacet] = []
    /// Set when the archive could not be read.
    public var error: String?

    public var hasMore: Bool { entries.count < matchCount }

    public init() {}
}

/// "Clear the archive" waiting for the user's answer (F8 requirement 9).
public struct ArchiveClearRequest: Equatable, Sendable, Identifiable {
    public var id: String
    /// How many entries would go.
    public var count: Int
    /// The question to show.
    public var message: String
    /// The label of the button that goes ahead.
    public var confirmTitle: String
}

public extension LifeboatModel {
    static let archivePageSize = 200

    // MARK: Searching

    /// Searches the archive directly: every word must be in the title or the address, entries can
    /// be limited to one Space, newest first.
    func searchArchive(_ query: ArchiveQuery) async throws -> [ArchiveEntry] {
        do {
            return try await archiveStore.search(query)
        } catch {
            throw LifeboatError.archiveUnavailable(String(describing: error))
        }
    }

    /// Changes what the archive panel searches for and loads the result into `archivePanel`.
    /// Pass only what changed. Typing ahead is safe: an answer to an older question is dropped.
    func setArchiveSearch(text: String? = nil, space: ArchiveSpaceFilter? = nil) async {
        if let text { archivePanel.text = text }
        if let space { archivePanel.space = space }
        await loadArchivePanel(limit: Self.archivePageSize)
    }

    /// Loads the archive panel again with the same search.
    func reloadArchive() async {
        await loadArchivePanel(limit: max(Self.archivePageSize, archivePanel.entries.count))
    }

    /// Fetches the next page of the same search.
    func loadMoreArchive() async {
        guard archivePanel.hasMore else { return }
        await loadArchivePanel(limit: archivePanel.entries.count + Self.archivePageSize)
    }

    private func loadArchivePanel(limit: Int) async {
        archiveSearchGeneration += 1
        let generation = archiveSearchGeneration
        let query = ArchiveQuery(text: archivePanel.text, space: archivePanel.space, limit: limit)
        do {
            let revision = await archiveStore.revision()
            let entries = try await archiveStore.search(query)
            let matching = try await archiveStore.count(query)
            let total = try await archiveStore.count(ArchiveQuery())
            let facets = try await archiveStore.facets()
            guard generation == archiveSearchGeneration else { return }
            var next = archivePanel
            next.entries = entries
            next.matchCount = matching
            next.totalCount = total
            next.facets = facets
            next.error = nil
            if next != archivePanel { archivePanel = next }
            archivePanelRevision = revision
        } catch {
            guard generation == archiveSearchGeneration else { return }
            archivePanel.error = "The archive could not be read. \(String(describing: error))"
        }
    }

    /// Called when something may have been added to or removed from the archive. While the archive
    /// panel or the command bar is showing, what they hold is brought up to date.
    internal func archiveMayHaveChanged() {
        guard panel == .archive || commandBar.isOpen, !archiveSyncIsScheduled else { return }
        archiveSyncIsScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.archiveSyncIsScheduled = false
            await self.syncArchiveViews()
        }
    }

    /// Reloads the archive panel and the command bar's archive rows if the archive changed since
    /// they were loaded.
    internal func syncArchiveViews() async {
        let revision = await archiveStore.revision()
        if panel == .archive, revision < 0 || revision != archivePanelRevision { await reloadArchive() }
        if commandBar.isOpen { await loadCommandBarArchive() }
    }

    // MARK: Restoring and removing

    /// Restores an archived page (F8 requirement 8): it reopens in its original Space, unless a
    /// routing rule sends its address somewhere else (F6 requirement 7). A page whose Space is
    /// gone, or that never had one, opens in the active Space (shared/schema/README.md, routing
    /// rule 8). A page that is not a web address (a local file, a browser's own settings page) has
    /// no rule to match: it reopens in the browser it was closed in, in its Space when that Space
    /// lives in that browser. The entry leaves the archive once the page is open, and stays when
    /// it cannot be opened.
    ///
    /// Restoring is not part of the automatic check: Clear, closing by hand and deleting a Space
    /// fill the archive whatever is switched off, so it works with auto-archive switched off too.
    @discardableResult
    func restoreArchiveEntry(_ id: String) async throws -> LinkOutcome {
        let entry = try await archiveEntry(id)
        var home: SpaceID?
        if let space = entry.spaceId, document.space(space) != nil { home = space }
        let outcome: LinkOutcome
        if AddressNormalizer.isWebAddress(entry.url) {
            outcome = try await route(entry.url, from: nil, unlessRuled: home.map { .space($0) } ?? .activeSpace)
        } else {
            outcome = try await reopenInItsBrowser(entry, home: home)
        }
        do {
            try await archiveStore.remove(ids: [id])
        } catch {
            throw LifeboatError.archiveUnavailable(String(describing: error))
        }
        await syncArchiveViews()
        return outcome
    }

    /// Reopens an entry that is not a web address: the browser it was closed in is asked to open
    /// it, in the entry's Space when that Space lives in that browser. Throws `invalidAddress` when
    /// the address cannot be opened, so the entry is never dropped without its page coming back.
    private func reopenInItsBrowser(_ entry: ArchiveEntry, home: SpaceID?) async throws -> LinkOutcome {
        defer { refresh() }
        let trimmed = entry.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme != nil else {
            throw LifeboatError.invalidAddress(entry.url)
        }
        let browser = entry.browser ?? home.flatMap { document.space($0)?.homeBrowser } ?? session.activeSpace?.homeBrowser
        guard let browser else { throw LifeboatError.invalidAddress(entry.url) }
        guard session.isConnected(browser) else { throw LifeboatError.browserNotConnected(browser) }
        do {
            if let home, document.space(home)?.homeBrowser == browser {
                let tab = try await session.open(url, in: home, activate: true)
                return LinkOutcome(decision: RouteDecision(ruleID: nil, destination: .space(home)), place: .space(home),
                                   tab: tab, window: tab?.window, note: nil)
            }
            let tab = try await session.open(url, inBrowser: browser, activate: true)
            return LinkOutcome(decision: RouteDecision(ruleID: nil, destination: .browser(browser)),
                               place: .browser(browser, profile: nil), tab: tab, window: tab?.window, note: nil)
        } catch {
            throw LifeboatError.invalidAddress(entry.url)
        }
    }

    /// Removes one entry from the archive for good. Can be undone.
    func removeArchiveEntry(_ id: String) async throws {
        let entry = try await archiveEntry(id)
        do {
            try await archiveStore.remove(ids: [id])
        } catch {
            throw LifeboatError.archiveUnavailable(String(describing: error))
        }
        let store = archiveStore
        registerBrowserUndo("Remove “\(entry.title.isEmpty ? entry.url : entry.title)” from the archive") { [weak self] in
            try? await store.add([entry])
            await self?.syncArchiveViews()
        }
        await syncArchiveViews()
    }

    private func archiveEntry(_ id: String) async throws -> ArchiveEntry {
        let found: ArchiveEntry?
        do {
            found = try await archiveStore.entry(id: id)
        } catch {
            throw LifeboatError.archiveUnavailable(String(describing: error))
        }
        guard let found else { throw LifeboatError.archiveEntryNotFound }
        return found
    }

    // MARK: Clearing

    /// The first step of "Clear the archive": nothing is removed yet. The returned request, also
    /// in `archiveClearRequest`, holds the question to ask; `confirmClearArchive` goes ahead and
    /// `cancelClearArchive` drops it.
    @discardableResult
    func requestClearArchive() async throws -> ArchiveClearRequest {
        let count: Int
        do {
            count = try await archiveStore.count(ArchiveQuery())
        } catch {
            throw LifeboatError.archiveUnavailable(String(describing: error))
        }
        let pages = ArcImportCounts.plural(count, "archived page", "archived pages")
        let request = ArchiveClearRequest(
            id: LifeboatID.make(), count: count,
            message: count == 0 ? "The archive is already empty."
                : "Remove \(pages) from the archive? They can no longer be searched or restored.",
            confirmTitle: "Clear Archive")
        archiveClearRequest = request
        return request
    }

    /// The second step: removes every entry. Refused unless `request` is the one now waiting, so a
    /// stale dialog cannot clear an archive that has changed hands. Returns how many entries went.
    /// Can be undone for as long as the undo offer lasts.
    @discardableResult
    func confirmClearArchive(_ request: ArchiveClearRequest) async throws -> Int {
        guard let waiting = archiveClearRequest, waiting.id == request.id else { throw LifeboatError.confirmationExpired }
        archiveClearRequest = nil
        let removed: [ArchiveEntry]
        do {
            removed = try await archiveStore.removeAll()
        } catch {
            throw LifeboatError.archiveUnavailable(String(describing: error))
        }
        if !removed.isEmpty {
            let store = archiveStore
            registerBrowserUndo("Clear the archive") { [weak self] in
                try? await store.add(removed)
                await self?.syncArchiveViews()
            }
        }
        await syncArchiveViews()
        return removed.count
    }

    func cancelClearArchive() {
        archiveClearRequest = nil
    }

    // MARK: Retention

    /// How long entries are kept: 30 days by default, longer, or for ever (F8 requirement 7).
    /// Fewer than 30 days is raised to 30.
    func setArchiveRetention(_ retention: ArchiveRetention) throws {
        var value = retention
        if case .days(let days) = retention { value = .days(max(30, days.rounded())) }
        try updateSettings("Change how long the archive is kept") { $0.archiveRetention = value }
    }

    /// Removes entries older than the keeping time. Returns how many went.
    @discardableResult
    func purgeExpiredArchive() async -> Int {
        lastRetentionPurge = now
        guard case .days(let days) = document.settings.archiveRetention else { return 0 }
        let cutoff = now.addingTimeInterval(-max(30, days) * 86_400)
        let removed = (try? await archiveStore.purge(closedBefore: cutoff)) ?? 0
        if removed > 0 { await syncArchiveViews() }
        return removed
    }

    // MARK: The automatic check

    /// The open tabs that are due now, longest unviewed first.
    var tabsDueForArchive: [LiveTab] {
        guard document.settings.isEnabled(.autoArchive) else { return [] }
        return AutoArchivePlanner.dueTabs(session.allTabs, periods: archivePeriods, now: now, playing: tabsPlayingAudio,
                                          splitPartners: splitPartners)
    }

    /// The tabs a paired extension reports as making sound, or as having a player that is playing
    /// (build document X7). Empty for a browser that is not paired: there Lifeboat cannot tell.
    var tabsPlayingAudio: Set<TabRef> {
        var playing = Set(tabDetails.filter { $0.value.isAudible }.keys)
        for player in mediaPlayers where player.isPlaying {
            if let tab = player.tab { playing.insert(tab) }
        }
        return playing
    }

    /// For each tab a paired extension reports as one half of a split view, the other half.
    var splitPartners: [TabRef: TabRef] {
        var partners: [TabRef: TabRef] = [:]
        for (ref, details) in tabDetails {
            if let other = details.splitWith { partners[ref] = other }
        }
        return partners
    }

    /// When the next tab becomes due. Nil when none will as things stand.
    var nextAutoArchiveDate: Date? {
        guard document.settings.isEnabled(.autoArchive) else { return nil }
        return AutoArchivePlanner.nextDueDate(session.allTabs, periods: archivePeriods)
    }

    private var archivePeriods: [SpaceID: ArchivePeriod] {
        Dictionary(document.spaces.map { ($0.id, $0.archivePeriod) }, uniquingKeysWith: { first, _ in first })
    }

    /// The archive check (F8 requirements 1 to 4): every open tab not viewed for its Space's period
    /// is written to the archive and then closed. Favorites, pinned items and the tab showing in
    /// each window are never touched. If the archive cannot be written nothing is closed; if a tab
    /// cannot be closed its entry is removed again. Returns the tabs that were archived.
    @discardableResult
    func runAutoArchive() async -> [ClosedTab] {
        let due = tabsDueForArchive
        guard !due.isEmpty else { return [] }
        let closed = (try? await session.close(due.map(\.ref), archiving: .auto)) ?? []
        if !closed.isEmpty { diagnostics.record(.autoArchiveRan, DiagnosticField(.count, .count(closed.count))) }
        refresh()
        if !closed.isEmpty { await syncArchiveViews() }
        return closed
    }

    // MARK: The background check

    /// One round of everything Lifeboat does by itself over time: expired undo offers go, unused
    /// tabs are archived, idle mini windows are archived and closed, tabs the archive refused
    /// earlier are offered again, old archive entries are dropped (once an hour) and the daily
    /// backup is written if one is due.
    func runHousekeeping() async {
        store.undoStack.prune(now: now)
        session.heartbeat()
        await runAutoArchive()
        await closeHandOffTabs()
        await closeIdleMiniWindows()
        if !session.unarchived.isEmpty { _ = await session.retryArchive() }
        if lastRetentionPurge.map({ now.timeIntervalSince($0) >= 3600 }) ?? true { await purgeExpiredArchive() }
        _ = try? runDailyBackupIfDue()
        refresh()
    }

    /// Runs `runHousekeeping()` every `interval` seconds until `stopHousekeeping()`. `start()` calls
    /// this with `environment.housekeepingInterval`.
    func startHousekeeping(every interval: TimeInterval) {
        stopHousekeeping()
        let pause = max(0.01, interval)
        housekeepingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled, let self else { return }
                await self.runHousekeeping()
            }
        }
        scheduleHandOffTimer()
    }

    func stopHousekeeping() {
        housekeepingTask?.cancel()
        housekeepingTask = nil
        cancelHandOffTimer()
    }

    var isHousekeepingRunning: Bool { housekeepingTask != nil }
}
