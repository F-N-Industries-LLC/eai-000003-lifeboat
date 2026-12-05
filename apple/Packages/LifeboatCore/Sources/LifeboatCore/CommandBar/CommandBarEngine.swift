import BrowserDriverKit
import Foundation

/// What a line of typed text means: an address to open, or words to search the web for.
public enum ResolvedInput: Equatable, Sendable {
    case address(URL)
    case search(query: String, url: URL)

    public var url: URL {
        switch self {
        case .address(let url): return url
        case .search(_, let url): return url
        }
    }
}

/// Reads what the user typed into the command bar or the mini window's search field.
public enum AddressInput {
    /// Nil for empty text. An address when the text has a web scheme or looks like a host
    /// ("example.com/page", "localhost:3000", "192.168.1.1"); otherwise a search with the
    /// chosen search engine.
    public static func resolve(_ text: String, settings: Settings) -> ResolvedInput? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = address(from: trimmed) { return .address(url) }
        guard let url = settings.searchURL(for: trimmed) else { return nil }
        return .search(query: trimmed, url: url)
    }

    /// The address typed, completed with a scheme when it has none. Nil when the text is not an address.
    public static func address(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        if AddressNormalizer.isWebAddress(trimmed) {
            guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else { return nil }
            return url
        }
        guard !trimmed.contains("://") else { return nil }
        // The host is everything before the first slash, question mark or hash, without a port.
        let authority = trimmed.prefix { !"/?#".contains($0) }
        var host = String(authority)
        var hasPort = false
        if let colon = host.lastIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return nil }
            host = String(host[..<colon])
            hasPort = true
        }
        guard !host.isEmpty, !host.hasPrefix("."), !host.hasSuffix("."), !host.contains("@") else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }) else { return nil }
        let isLocal = host.lowercased() == "localhost"
        let isNumeric = labels.count == 4 && labels.allSatisfy { $0.allSatisfy(\.isNumber) && (Int($0) ?? 256) <= 255 }
        let hasTopLevelName = labels.count >= 2 && (labels.last.map { $0.count >= 2 && $0.allSatisfy(\.isLetter) } ?? false)
        guard isLocal || isNumeric || hasTopLevelName || (hasPort && labels.count == 1) else { return nil }
        let scheme = (isLocal || isNumeric || (hasPort && labels.count == 1)) ? "http" : "https"
        return URL(string: "\(scheme)://\(trimmed)")
    }
}

/// The parts of the command bar's list, in the order they are shown (F7 requirement 3).
public enum CommandBarSection: Int, Sendable, CaseIterable, Comparable {
    case openTabs
    case pinned
    case archive
    /// Bookmarks of a paired browser (build document X9 item 2). Empty until the source is turned on.
    case bookmarks
    /// History of a paired browser. Empty until the source is turned on.
    case history
    case actions
    case web

    public static func < (lhs: CommandBarSection, rhs: CommandBarSection) -> Bool { lhs.rawValue < rhs.rawValue }

    public var title: String {
        switch self {
        case .openTabs: return "Open tabs"
        case .pinned: return "Favorites and pinned"
        case .archive: return "Archive"
        case .bookmarks: return "Bookmarks"
        case .history: return "History"
        case .actions: return "Actions"
        case .web: return "Web"
        }
    }
}

/// What a row of the command bar stands for.
public enum CommandBarTarget: Hashable, Sendable {
    case tab(TabRef)
    /// A tab that is waiting for its browser to come back.
    case parkedTab(String)
    case item(ItemID)
    case archiveEntry(String)
    case command(String)
    /// Switch to this Space.
    case space(SpaceID)
    case openAddress(URL)
    case searchWeb(query: String, url: URL)
}

public struct CommandBarResult: Identifiable, Equatable, Sendable {
    public var id: String
    public var target: CommandBarTarget
    public var section: CommandBarSection
    public var title: String
    /// The address, or what a command belongs to.
    public var subtitle: String
    /// The Space and browser, or a command's shortcut as a menu shows it.
    public var detail: String?
    public var shortcut: Shortcut?
    /// What Return does, for the hint beside the row.
    public var returnHint: String
    /// What Option+Return does, when that is something else.
    public var alternateHint: String?
    public var score: Int
    public var accessibilityLabel: String
    /// For an action: the whole query is its title or one of its aliases, so Return runs it
    /// without the user moving to it (build document X6).
    public var isWholeMatch = false
    /// The row matched only because a typing mistake was forgiven. It ranks below every exact match.
    public var isTypoMatch = false
}

/// How many rows each part of the list may hold.
public struct CommandBarLimits: Equatable, Sendable {
    public var openTabs: Int
    public var pinned: Int
    public var archive: Int
    public var actions: Int

    public init(openTabs: Int = 20, pinned: Int = 10, archive: Int = 10, actions: Int = 10) {
        self.openTabs = openTabs
        self.pinned = pinned
        self.archive = archive
        self.actions = actions
    }

    public static let standard = CommandBarLimits()
}

/// Everything the command bar can find, prepared for searching. Built when the bar opens and
/// when the tabs, the document or the archive change, never per keystroke.
///
/// Each part lists its candidates in the order they should appear when nothing sets them apart:
/// open tabs most recently used first, pinned items as the sidebar shows them, archive entries
/// newest first, actions as the menus list them. Equal matches keep that order.
public struct CommandBarIndex: Sendable {
    public struct Candidate: Sendable {
        public var target: CommandBarTarget
        public var title: String
        public var subtitle: String
        public var detail: String?
        public var shortcut: Shortcut?
        /// Other names an action answers to. They are searched like its title, and the whole
        /// query equal to one of them makes Return run the action.
        public var aliases: [String]

        public init(target: CommandBarTarget, title: String, subtitle: String, detail: String? = nil,
                    shortcut: Shortcut? = nil, aliases: [String] = []) {
            self.target = target
            self.title = title
            self.subtitle = subtitle
            self.detail = detail
            self.shortcut = shortcut
            self.aliases = aliases
        }
    }

    struct Part: Sendable {
        var candidates: [Candidate] = []
        var corpus = SearchCorpus()

        init(_ candidates: [Candidate] = [], searchingSubtitle: Bool = true) {
            self.candidates = candidates
            corpus.reserve(rows: candidates.count)
            for candidate in candidates {
                var second = searchingSubtitle ? candidate.subtitle : ""
                // An alias is found like the title is. A line break keeps a match from running across two.
                for alias in candidate.aliases { second += "\n" + alias }
                corpus.append(title: candidate.title, url: second)
            }
        }

        /// The rows whose title or alias is exactly this phrase (see `CommandBarEngine.phraseKey`).
        func rowsNamed(_ phrase: String) -> [Int] {
            guard !phrase.isEmpty else { return [] }
            return candidates.indices.filter { row in
                let candidate = candidates[row]
                return CommandBarEngine.phraseKey(candidate.title) == phrase
                    || candidate.aliases.contains { CommandBarEngine.phraseKey($0) == phrase }
            }
        }
    }

    var openTabs = Part()
    var pinned = Part()
    var archive = Part()
    var actions = Part()

    public init(openTabs: [Candidate] = [], pinned: [Candidate] = [], archive: [Candidate] = [], actions: [Candidate] = []) {
        self.openTabs = Part(openTabs)
        self.pinned = Part(pinned)
        self.archive = Part(archive)
        self.actions = Part(actions)
    }

    public var openTabCount: Int { openTabs.candidates.count }
    public var pinnedCount: Int { pinned.candidates.count }
    public var archiveCount: Int { archive.candidates.count }
    public var actionCount: Int { actions.candidates.count }

    mutating func setArchive(_ candidates: [Candidate]) { archive = Part(candidates) }
    mutating func setLive(openTabs: [Candidate], pinned: [Candidate], actions: [Candidate]) {
        self.openTabs = Part(openTabs)
        self.pinned = Part(pinned)
        self.actions = Part(actions)
    }
}

/// The command bar's search (F7 requirements 3 and 6). Pure: text and an index in, rows out.
public enum CommandBarEngine {
    /// Results in the documented order: open tabs in every Space and browser, favorites and pinned
    /// items, archive entries, actions, then "Open address" or "Search the web".
    public static func search(_ text: String, in index: CommandBarIndex, settings: Settings,
                              limits: CommandBarLimits = .standard) -> [CommandBarResult] {
        let query = FuzzyQuery(text)
        let typos = settings.commandBarTypos
        var results: [CommandBarResult] = []
        results += rows(index.openTabs, query, .openTabs, limits.openTabs, typos: typos)
        results += rows(index.pinned, query, .pinned, limits.pinned, typos: typos)
        results += rows(index.archive, query, .archive, limits.archive, typos: typos)
        results += rows(index.actions, query, .actions, limits.actions, typos: typos, phrase: phraseKey(text))
        if let input = AddressInput.resolve(text, settings: settings) {
            switch input {
            case .address(let url):
                results.append(CommandBarResult(
                    id: "web:address", target: .openAddress(url), section: .web, title: "Open address",
                    subtitle: url.absoluteString, detail: nil, shortcut: nil, returnHint: "Open in this Space",
                    alternateHint: "Open in a mini window", score: 0,
                    accessibilityLabel: "Open address \(url.absoluteString)"))
            case .search(let words, let url):
                results.append(CommandBarResult(
                    id: "web:search", target: .searchWeb(query: words, url: url), section: .web, title: "Search the web",
                    subtitle: words, detail: nil, shortcut: nil, returnHint: "Search in this Space",
                    alternateHint: "Search in a mini window", score: 0,
                    accessibilityLabel: "Search the web for \(words)"))
            }
        }
        return results
    }

    /// How whole phrases are compared (build document X6): lowercased, outer spaces gone, runs of
    /// white space made one.
    public static func phraseKey(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The row Return acts on before the user has moved (build document X6): a command the whole
    /// query names; otherwise the first row that is not a command, so that a command which only
    /// partly matches, or matches through a typing mistake, is offered and not run. A Space row
    /// (switching destroys nothing) may be that row. With nothing typed, or with nothing but
    /// commands to show, it is the first row.
    public static func defaultSelection(in results: [CommandBarResult], query: String) -> Int {
        guard !results.isEmpty, !phraseKey(query).isEmpty else { return 0 }
        if let named = results.firstIndex(where: \.isWholeMatch) { return named }
        return results.firstIndex { if case .command = $0.target { return false } else { return true } } ?? 0
    }

    /// The score of an action the whole query names: above anything matching can give.
    static let wholeMatchScore = 10_000_000

    private static func rows(_ part: CommandBarIndex.Part, _ query: FuzzyQuery, _ section: CommandBarSection,
                             _ limit: Int, typos: Bool, phrase: String? = nil) -> [CommandBarResult] {
        guard limit > 0, !part.candidates.isEmpty else { return [] }
        let candidates = part.candidates
        // With nothing typed, each part shows its first rows in their own order.
        if query.isEmpty { return candidates.prefix(limit).map { result($0, section, 0) } }
        var matches = part.corpus.matches(query, typos: typos)
        // An action the whole query names comes first among the actions, whatever else matches.
        let named = Set(phrase.map(part.rowsNamed) ?? [])
        if !named.isEmpty {
            for index in matches.indices where named.contains(matches[index].row) { matches[index].score = wholeMatchScore }
            let found = Set(matches.map(\.row))
            for row in named.sorted() where !found.contains(row) { matches.append((row, wholeMatchScore)) }
        }
        guard !matches.isEmpty else { return [] }
        if matches.count > limit {
            // Keep the best `limit` before sorting: everything above the score of the last row
            // that fits, then rows at that score in their own order until the list is full.
            let floor = matches.map(\.score).sorted(by: >)[limit - 1]
            var room = limit - matches.reduce(0) { $1.score > floor ? $0 + 1 : $0 }
            var kept: [(row: Int, score: Int)] = []
            kept.reserveCapacity(limit)
            for match in matches {
                if match.score > floor {
                    kept.append(match)
                } else if match.score == floor, room > 0 {
                    kept.append(match)
                    room -= 1
                }
            }
            matches = kept
        }
        matches.sort { $0.score != $1.score ? $0.score > $1.score : $0.row < $1.row }
        return matches.map { match in
            var row = result(candidates[match.row], section, match.score)
            row.isWholeMatch = named.contains(match.row)
            row.isTypoMatch = FuzzyMatcher.isTypoScore(match.score)
            return row
        }
    }

    static func result(_ candidate: CommandBarIndex.Candidate, _ section: CommandBarSection, _ score: Int) -> CommandBarResult {
        let id: String
        let hint: String
        var alternate: String? = "Open in a mini window"
        var label = candidate.title
        switch candidate.target {
        case .tab(let ref):
            id = "tab:\(ref.browser.rawValue)/\(ref.windowID)/\(ref.id)"
            hint = "Switch to tab"
            label += ", open tab"
        case .parkedTab(let parkedID):
            id = "parked:\(parkedID)"
            hint = "Reopen tab"
            label += ", closed with its browser"
        case .item(let itemID):
            id = "item:\(itemID)"
            hint = "Open"
            label += ", pinned"
        case .archiveEntry(let entryID):
            id = "archive:\(entryID)"
            hint = "Restore"
            label += ", in the archive"
        case .command(let commandID):
            id = "command:\(commandID)"
            hint = "Run"
            alternate = nil
            label += ", action"
        case .space(let spaceID):
            id = "space:\(spaceID)"
            hint = "Switch"
            alternate = nil
            label += ", action"
        case .openAddress(let url):
            id = "web:address"
            hint = "Open in this Space"
            label = "Open address \(url.absoluteString)"
        case .searchWeb(let words, _):
            id = "web:search"
            hint = "Search in this Space"
            label = "Search the web for \(words)"
        }
        if let detail = candidate.detail, !detail.isEmpty { label += ", \(detail)" }
        if let shortcut = candidate.shortcut { label += ", \(shortcut.spokenString)" }
        return CommandBarResult(id: id, target: candidate.target, section: section, title: candidate.title,
                                subtitle: candidate.subtitle, detail: candidate.detail, shortcut: candidate.shortcut,
                                returnHint: hint, alternateHint: alternate, score: score, accessibilityLabel: label)
    }
}
