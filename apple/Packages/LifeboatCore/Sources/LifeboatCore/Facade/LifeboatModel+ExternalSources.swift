import BrowserDriverKit
import Foundation

// Bookmarks and history in the command bar (build document X9 item 2). Optional, and off until
// turned on. The app has no bookmarks or history of its own to search: it asks the extension of
// each paired browser (`bookmarks.search` and `history.search` of the pairing protocol) while the
// user types, and shows what comes back as two groups after the archive entries. Nothing that
// comes back is kept: not in the document, not in the archive, not in the log.

/// The two outside sources as settings and the command bar show them.
public struct ExternalSourcesState: Equatable, Sendable {
    public var bookmarksEnabled = false
    public var historyEnabled = false
    /// The paired browsers that can be asked. Empty when no extension is paired.
    public var browsers: [BrowserID] = []
    /// True while an answer for the current query is still on its way.
    public var isSearching = false
    /// Why the switches would do nothing right now, in one sentence. Nil when they would work.
    public var note: String?

    public init() {}

    /// False when no extension is paired: the switches are shown disabled, with `note` beside them.
    public var isAvailable: Bool { !browsers.isEmpty }
}

/// Which outside source a row came from.
public enum ExternalSource: String, Sendable, CaseIterable {
    case bookmarks
    case history

    var command: String {
        switch self {
        case .bookmarks: return PairingCommand.bookmarksSearch
        case .history: return PairingCommand.historySearch
        }
    }

    var section: CommandBarSection {
        switch self {
        case .bookmarks: return .bookmarks
        case .history: return .history
        }
    }
}

public extension LifeboatModel {
    /// How many rows each source may add.
    static let externalResultLimit = 8
    /// How many rows each browser is asked for.
    static let externalRequestLimit = 20

    // MARK: Settings

    /// Turns the bookmarks group of the command bar on or off. The extension asks the browser for
    /// its bookmarks access at the moment the user turns the source on there; until then it
    /// answers `unsupported` and the group stays empty.
    func setBookmarksInCommandBar(_ shown: Bool) throws {
        try updateSettings("Change command bar sources") { $0.bookmarksInCommandBar = shown }
    }

    /// Turns the history group of the command bar on or off.
    func setHistoryInCommandBar(_ shown: Bool) throws {
        try updateSettings("Change command bar sources") { $0.historyInCommandBar = shown }
    }

    internal func refreshExternalSources(settings: Settings) {
        var state = ExternalSourcesState()
        let usable = settings.isEnabled(.commandBar) && settings.isEnabled(.pairing)
        state.bookmarksEnabled = usable && settings.bookmarksInCommandBar
        state.historyEnabled = usable && settings.historyInCommandBar
        state.browsers = pairing.extensions.filter(\.isLive).map(\.browser).reduce(into: [BrowserID]()) { list, browser in
            if !list.contains(browser) { list.append(browser) }
        }
        state.isSearching = externalSources.isSearching && commandBar.isOpen
        if !settings.isEnabled(.pairing) {
            state.note = "Bookmarks and history come from a browser's Lifeboat extension. Pairing is switched off in settings."
        } else if state.browsers.isEmpty {
            state.note = "Bookmarks and history come from a browser's Lifeboat extension. Pair one to search them here."
        }
        assign(\.externalSources, state)
    }

    // MARK: Searching

    /// Asks every paired browser's extension for bookmarks and history that match, and returns
    /// them as command-bar rows: bookmarks first, then history, each address once. A browser whose
    /// extension has the source switched off, or that does not answer, adds nothing.
    func searchExternalSources(_ query: String) async -> [CommandBarResult] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let settings = document.settings
        guard !text.isEmpty, settings.isEnabled(.commandBar), settings.isEnabled(.pairing), let service = pairingService else { return [] }
        var sources: [ExternalSource] = []
        if settings.bookmarksInCommandBar { sources.append(.bookmarks) }
        if settings.historyInCommandBar { sources.append(.history) }
        guard !sources.isEmpty else { return [] }
        let browsers = externalSources.browsers
        guard !browsers.isEmpty else { return [] }

        let started = Date()
        var rows: [CommandBarResult] = []
        var seen: Set<String> = []
        var answered = 0
        for source in sources {
            var found: [(title: String, url: URL, browser: BrowserID, visited: Date?)] = []
            for browser in browsers where !service.unsupported(in: browser).contains(source.command) {
                guard let data = try? await service.command(source.command, ["query": .string(text), "limit": .int(Int64(Self.externalRequestLimit))],
                                                             browser: browser) else { continue }
                answered += 1
                for value in data["items"]?.arrayValue ?? [] {
                    guard let item = value.objectValue, let address = item["url"]?.stringValue,
                          AddressNormalizer.isWebAddress(address), let url = URL(string: address) else { continue }
                    let title = (item["title"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    found.append((title.isEmpty ? address : title, url, browser, item["lastVisited"]?.stringValue.flatMap(LifeboatTime.parse)))
                }
            }
            if source == .history {
                // Most recently visited first, whichever browser it was in.
                found = found.enumerated().sorted { a, b in
                    let left = a.element.visited ?? .distantPast
                    let right = b.element.visited ?? .distantPast
                    return left != right ? left > right : a.offset < b.offset
                }.map(\.element)
            }
            var count = 0
            for entry in found where count < Self.externalResultLimit {
                guard seen.insert(AddressNormalizer.normalize(entry.url.absoluteString)).inserted else { continue }
                let name = session.connection(for: entry.browser)?.descriptor.displayName ?? BrowserCatalog.displayName(for: entry.browser)
                let kind = source == .bookmarks ? "Bookmark" : "History"
                rows.append(CommandBarResult(
                    id: "\(source.rawValue):\(count):\(entry.url.absoluteString)", target: .openAddress(entry.url), section: source.section,
                    title: entry.title, subtitle: entry.url.absoluteString, detail: "\(kind) · \(name)", shortcut: nil,
                    returnHint: "Open in this Space", alternateHint: "Open with…", score: 0,
                    accessibilityLabel: "\(entry.title), \(source == .bookmarks ? "bookmark" : "from history"), \(name)"))
                count += 1
            }
        }
        diagnostics.record(.externalSearch, DiagnosticField(.count, .count(rows.count)), DiagnosticField(.browsers, .count(browsers.count)),
                           DiagnosticField(.ok, .flag(answered > 0)),
                           DiagnosticField(.ms, .milliseconds(Int(Date().timeIntervalSince(started) * 1000))))
        return rows
    }

    /// Called on every keystroke in the command bar: asks the outside sources after a short
    /// pause, and adds their rows when the answer is still for what is typed.
    internal func scheduleExternalSearch() {
        externalSearchTask?.cancel()
        externalSearchGeneration += 1
        let generation = externalSearchGeneration
        let query = commandBar.query
        let settings = document.settings
        let wanted = commandBar.isOpen && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && settings.isEnabled(.pairing) && (settings.bookmarksInCommandBar || settings.historyInCommandBar)
            && !externalSources.browsers.isEmpty
        guard wanted else {
            externalSearchTask = nil
            if externalSources.isSearching { externalSources.isSearching = false }
            return
        }
        if !externalSources.isSearching { externalSources.isSearching = true }
        let delay = externalSearchDelay
        externalSearchTask = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self, self.externalSearchGeneration == generation else { return }
            let rows = await self.searchExternalSources(query)
            guard !Task.isCancelled, self.externalSearchGeneration == generation else { return }
            self.externalSearchTask = nil
            if self.externalSources.isSearching { self.externalSources.isSearching = false }
            guard self.commandBar.isOpen, self.commandBar.query == query else { return }
            self.externalResults = rows
            self.externalResultsQuery = query
            self.applyCommandBarResults(keepingSelection: true)
        }
    }

    /// Waits for the outside sources' answer to what is typed now. For callers that want the
    /// finished list (tests, and a UI that prefers to wait).
    func awaitExternalResults() async {
        await externalSearchTask?.value
    }

    /// Forgets what the outside sources answered. Called when the command bar closes.
    internal func clearExternalResults() {
        externalSearchTask?.cancel()
        externalSearchTask = nil
        externalSearchGeneration += 1
        externalResults = []
        externalResultsQuery = nil
        if externalSources.isSearching { externalSources.isSearching = false }
    }

    /// The local rows with the outside rows for the same query put in after the archive entries.
    /// An outside row whose address is already listed above it is left out.
    internal func withExternalResults(_ local: [CommandBarResult], query: String) -> [CommandBarResult] {
        guard externalResultsQuery == query, !externalResults.isEmpty else { return local }
        var listed: Set<String> = []
        for row in local where row.section < .bookmarks {
            if !row.subtitle.isEmpty, AddressNormalizer.isWebAddress(row.subtitle) { listed.insert(AddressNormalizer.normalize(row.subtitle)) }
        }
        let outside = externalResults.filter { !listed.contains(AddressNormalizer.normalize($0.subtitle)) }
        return local.filter { $0.section < .bookmarks } + outside + local.filter { $0.section > .history }
    }
}
