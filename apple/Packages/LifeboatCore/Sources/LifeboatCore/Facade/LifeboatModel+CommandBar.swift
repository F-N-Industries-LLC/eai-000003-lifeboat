import BrowserDriverKit
import Foundation

// The command bar (F7) as state and intents. The search itself is `CommandBarEngine`; this file
// keeps its index up to date and carries out what the user chose.

public struct CommandBarState: Equatable, Sendable {
    public var isOpen = false
    public var query = ""
    /// The rows in the order they are shown: open tabs, favorites and pinned items, archive
    /// entries, actions, then "Open address" or "Search the web".
    public var results: [CommandBarResult] = []
    /// The index in `results` of the highlighted row. Return acts on it.
    public var selection = 0
    /// True once the user has moved the highlight with the arrow keys or the pointer. Until then
    /// the highlight follows the rows: it sits on the row Return should act on.
    public var hasMovedSelection = false

    public init() {}

    public var selectedResult: CommandBarResult? {
        results.indices.contains(selection) ? results[selection] : nil
    }

    /// The rows grouped under their headings, in order.
    public var sections: [(section: CommandBarSection, results: [CommandBarResult])] {
        CommandBarSection.allCases.compactMap { section in
            let rows = results.filter { $0.section == section }
            return rows.isEmpty ? nil : (section, rows)
        }
    }
}

public extension LifeboatModel {
    /// How many archive entries the command bar searches: the newest ones.
    static let commandBarArchiveLimit = 20_000

    // MARK: Opening and closing

    /// Opens the command bar (F7 requirement 1). The panel can be shown at once: open tabs, pinned
    /// items and actions are searchable immediately, and archive entries join as soon as they are
    /// read, which this call waits for.
    func openCommandBar(query: String = "") async {
        guard document.settings.isEnabled(.commandBar) else {
            lastError = LifeboatError.moduleDisabled(.commandBar).message
            return
        }
        rebuildCommandBarLiveIndex()
        var state = CommandBarState()
        state.isOpen = true
        state.query = query
        state.results = CommandBarEngine.search(query, in: commandBarIndex, settings: document.settings)
        state.selection = CommandBarEngine.defaultSelection(in: state.results, query: query)
        clearExternalResults()
        commandBar = state
        markGuideStep(.openCommandBar)
        scheduleExternalSearch()
        await loadCommandBarArchive()
    }

    /// Escape: closes the panel. Nothing else happens (F7 requirement 7).
    func closeCommandBar() {
        guard commandBar.isOpen else { return }
        clearExternalResults()
        if openWithMenu?.isFromCommandBar == true { openWithMenu = nil }
        commandBar = CommandBarState()
    }

    /// The Cmd+T option (F7 requirement 2): true when the command bar should take the keystroke
    /// instead of the browser, which is when the option is on and the frontmost app is a connected
    /// browser. The app layer's key handler asks this before deciding whether to swallow Cmd+T.
    func commandBarTakesNewTab(frontmostBundleIdentifier: String?) -> Bool {
        let settings = document.settings
        guard settings.isEnabled(.commandBar), settings.commandBarReplacesNewTab,
              let bundle = frontmostBundleIdentifier, !bundle.isEmpty else { return false }
        return connections.contains { $0.isConnected && $0.descriptor.bundleIdentifier == bundle }
    }

    /// Handles Cmd+T pressed while `frontmostBundleIdentifier` is in front. Returns true when the
    /// command bar opened in the browser's place; the caller must then not pass the key on, so the
    /// browser opens no tab. Returns false when the key is the browser's to handle.
    @discardableResult
    func handleNewTabShortcut(frontmostBundleIdentifier: String?) async -> Bool {
        guard commandBarTakesNewTab(frontmostBundleIdentifier: frontmostBundleIdentifier) else { return false }
        await openCommandBar()
        return true
    }

    /// Whether the command bar replaces Cmd+T while a connected browser is frontmost.
    func setCommandBarReplacesNewTab(_ replaces: Bool) throws {
        try updateSettings("Change what Cmd+T does") { $0.commandBarReplacesNewTab = replaces }
    }

    // MARK: Typing and moving

    /// A keystroke in the search field. The rows are recomputed here, synchronously, from the
    /// prepared index. The highlight starts on the row Return should act on: an action the whole
    /// phrase names, otherwise the first row that is not an action (build document X6). Bookmarks
    /// and history, when they are on, join a moment later.
    func setCommandBarQuery(_ query: String) {
        guard commandBar.isOpen else { return }
        var state = commandBar
        state.query = query
        state.results = withExternalResults(CommandBarEngine.search(query, in: commandBarIndex, settings: document.settings), query: query)
        state.selection = CommandBarEngine.defaultSelection(in: state.results, query: query)
        state.hasMovedSelection = false
        commandBar = state
        scheduleExternalSearch()
    }

    /// Arrow keys: moves the highlight, stopping at either end.
    func moveCommandBarSelection(by offset: Int) {
        guard commandBar.isOpen, !commandBar.results.isEmpty else { return }
        commandBar.selection = min(max(0, commandBar.selection + offset), commandBar.results.count - 1)
        commandBar.hasMovedSelection = true
    }

    /// Highlights a row, for the pointer.
    func selectCommandBarResult(id: String) {
        guard let index = commandBar.results.firstIndex(where: { $0.id == id }) else { return }
        commandBar.selection = index
        commandBar.hasMovedSelection = true
    }

    /// The command Return would run right now without the user having moved: one the whole query
    /// names. Nil when Return would do something else.
    var commandNamedByQuery: CommandDescriptor? {
        guard commandBar.isOpen, let result = commandBar.results.first(where: \.isWholeMatch),
              case .command(let id) = result.target else { return nil }
        return commands.command(id)?.descriptor
    }

    // MARK: Return

    /// Return (F7 requirement 4) on the highlighted row, or Option+Return with `alternate`. The
    /// panel closes first. Does nothing when there are no rows.
    func submitCommandBar(alternate: Bool = false) async throws {
        guard commandBar.isOpen, let result = commandBar.selectedResult else { return }
        try await performCommandBarResult(result, alternate: alternate)
    }

    /// Carries out a row:
    ///
    /// - an open tab: the browser switches to it and its Space becomes the active one;
    /// - a tab waiting for its browser: it is reopened in its Space;
    /// - a favorite or pinned item: it opens, or its tab is focused, in its Space;
    /// - an archive entry: it is restored (to its Space, subject to routing rules);
    /// - an action: the command runs; a Space: Lifeboat switches to it;
    /// - "Open address" or "Search the web": a new tab in the current Space.
    ///
    /// With `alternate` (Option+Return) the row's address opens in a mini window instead; a row
    /// without an address (an action, a Space) does what Return does.
    func performCommandBarResult(_ result: CommandBarResult, alternate: Bool = false) async throws {
        closeCommandBar()
        defer { refresh() }
        if alternate, let address = address(of: result.target) {
            try await openInMiniWindow(address)
            return
        }
        switch result.target {
        case .tab(let ref):
            try await session.focus(ref)
        case .parkedTab(let id):
            let space = session.parked.first { $0.id == id }?.spaceId
            try await session.reopenParkedTab(id)
            if let space, document.settings.isEnabled(.spaces) { session.setActiveSpace(space) }
        case .item(let id):
            let space = document.item(id)?.spaceId
            try await activateItem(id)
            if let space, document.settings.isEnabled(.spaces) { session.setActiveSpace(space) }
        case .archiveEntry(let id):
            try await restoreArchiveEntry(id)
        case .command(let id):
            try await perform(id)
        case .space(let id):
            try await activateSpace(id)
        case .openAddress(let url):
            try await openInActiveSpace(url.absoluteString)
        case .searchWeb(_, let url):
            try await openInActiveSpace(url.absoluteString)
        }
    }

    private func address(of target: CommandBarTarget) -> String? {
        switch target {
        case .tab(let ref): return session.tab(ref)?.url
        case .parkedTab(let id): return session.parked.first { $0.id == id }?.url
        case .item(let id): return document.item(id)?.url
        case .archiveEntry(let id): return commandBarIndex.archiveAddress(of: id)
        case .openAddress(let url): return url.absoluteString
        case .searchWeb(_, let url): return url.absoluteString
        case .command, .space: return nil
        }
    }

    // MARK: Keeping the index

    /// Called on every refresh: while the command bar is open, its rows follow the tabs, the
    /// document and the settings.
    internal func refreshCommandBar() {
        guard commandBar.isOpen else { return }
        rebuildCommandBarLiveIndex()
        recomputeCommandBarResults()
    }

    private func recomputeCommandBarResults() {
        applyCommandBarResults(keepingSelection: true)
    }

    /// Computes the rows again for what is typed. The highlight stays on the row it was on when
    /// the user put it there; otherwise it goes to the row Return should act on.
    internal func applyCommandBarResults(keepingSelection: Bool) {
        guard commandBar.isOpen else { return }
        let selected = commandBar.selectedResult?.id
        let query = commandBar.query
        let results = withExternalResults(CommandBarEngine.search(query, in: commandBarIndex, settings: document.settings), query: query)
        guard results != commandBar.results else { return }
        var state = commandBar
        state.results = results
        if keepingSelection, state.hasMovedSelection, let index = selected.flatMap({ id in results.firstIndex { $0.id == id } }) {
            state.selection = index
        } else if state.hasMovedSelection {
            state.selection = min(state.selection, max(0, results.count - 1))
        } else {
            state.selection = CommandBarEngine.defaultSelection(in: results, query: query)
        }
        commandBar = state
    }

    /// Reads the archive rows again if the archive changed since they were read.
    internal func loadCommandBarArchive() async {
        let revision = await archiveStore.revision()
        if revision >= 0, revision == commandBarArchiveRevision { return }
        guard let entries = try? await archiveStore.search(ArchiveQuery(limit: Self.commandBarArchiveLimit)) else { return }
        commandBarIndex.setArchive(entries.map { entry in
            CommandBarIndex.Candidate(target: .archiveEntry(entry.id), title: entry.title.isEmpty ? entry.url : entry.title,
                                      subtitle: entry.url, detail: entry.spaceName ?? "Mini window")
        })
        commandBarArchiveRevision = revision
        if commandBar.isOpen { recomputeCommandBarResults() }
    }

    /// Builds the open-tab, pinned and action rows from what is true now.
    internal func rebuildCommandBarLiveIndex() {
        let document = self.document
        let spaceNames = Dictionary(document.spaces.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var browserNames: [BrowserID: String] = [:]
        for connection in connections { browserNames[connection.id] = connection.descriptor.displayName }
        func place(_ space: SpaceID?, _ browser: BrowserID, mini: Bool) -> String {
            let name = browserNames[browser] ?? BrowserCatalog.displayName(for: browser)
            if mini { return "Mini window · \(name)" }
            if let space, let spaceName = spaceNames[space] { return "\(spaceName) · \(name)" }
            return name
        }

        // Open tabs: the ones used most recently first, then the rest by when they were last viewed.
        var rank: [TabRef: Int] = [:]
        for (position, ref) in recentTabs.enumerated() { rank[ref] = position }
        let live = session.allTabs.sorted { a, b in
            let left = rank[a.ref] ?? Int.max
            let right = rank[b.ref] ?? Int.max
            if left != right { return left < right }
            let viewedA = session.lastViewed(of: a)
            let viewedB = session.lastViewed(of: b)
            return viewedA != viewedB ? viewedA > viewedB : BrowserSession.inWindowOrder(a, b)
        }
        var openTabs = live.map { tab in
            CommandBarIndex.Candidate(target: .tab(tab.ref), title: tab.displayTitle, subtitle: tab.url,
                                      detail: place(tab.spaceId, tab.browser, mini: tab.isInMiniWindow))
        }
        // Tabs waiting for their browser to come back are still the Space's open tabs.
        for parked in session.parked where parked.reason == .browserQuit && parked.itemId == nil {
            openTabs.append(CommandBarIndex.Candidate(target: .parkedTab(parked.id), title: parked.displayTitle, subtitle: parked.url,
                                                      detail: place(parked.spaceId, parked.browser, mini: false) + " · closed with its browser"))
        }

        // Favorites and pinned items whose tab is not open (an open one is already listed above).
        let linked = Set(session.allTabs.compactMap(\.itemId))
        var pinned: [CommandBarIndex.Candidate] = []
        if document.settings.isEnabled(.sidebar) {
            let spaceOrder = Dictionary(document.sortedSpaces.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            let items = document.items.filter { $0.kind != .folder && $0.url != nil && !linked.contains($0.id) }.sorted { a, b in
                let left = a.kind == .favorite ? -1 : (a.spaceId.flatMap { spaceOrder[$0] } ?? Int.max)
                let right = b.kind == .favorite ? -1 : (b.spaceId.flatMap { spaceOrder[$0] } ?? Int.max)
                return left != right ? left < right : LifeboatDocument.byOrder(a, b)
            }
            pinned = items.map { item in
                let detail = item.kind == .favorite ? "Favorite" : "Pinned in \(item.spaceId.flatMap { spaceNames[$0] } ?? "a Space")"
                return CommandBarIndex.Candidate(target: .item(item.id), title: item.displayTitle, subtitle: item.url ?? "", detail: detail)
            }
        }

        // Actions: one row per Space to switch to, then every command that can run now.
        var actions: [CommandBarIndex.Candidate] = []
        if document.settings.isEnabled(.spaces) {
            for (position, space) in document.sortedSpaces.enumerated() where space.id != session.activeSpaceID {
                let shortcut = position < 9 ? shortcuts.binding(for: CommandCatalog.ID.spaceSwitch(position + 1))?.shortcut : nil
                actions.append(CommandBarIndex.Candidate(target: .space(space.id), title: "Switch to \(space.name)", subtitle: "Spaces",
                                                         detail: browserNames[space.homeBrowser], shortcut: shortcut))
            }
        }
        for row in commandRows(for: .none) where row.isEnabled {
            guard commands.command(row.id)?.showsInCommandBar == true else { continue }
            actions.append(CommandBarIndex.Candidate(target: .command(row.id), title: row.title, subtitle: row.category,
                                                     detail: row.shortcut?.displayString, shortcut: row.shortcut,
                                                     aliases: commands.command(row.id)?.descriptor.aliases ?? []))
        }
        commandBarIndex.setLive(openTabs: openTabs, pinned: pinned, actions: actions)
    }
}

extension CommandBarIndex {
    /// The address of an archive row, for Option+Return.
    func archiveAddress(of id: String) -> String? {
        archive.candidates.first { $0.target == .archiveEntry(id) }?.subtitle
    }
}
