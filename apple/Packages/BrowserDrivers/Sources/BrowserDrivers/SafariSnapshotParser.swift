import Foundation

/// One Safari window as the snapshot script reports it, before its tabs have been given ids.
public struct SafariRawWindow: Equatable, Sendable {
    public struct Tab: Equatable, Sendable {
        public var url: String
        public var title: String

        public init(url: String, title: String) {
            self.url = url
            self.title = title
        }
    }

    public var id: String
    /// 1 for the front browser window, counting private windows too.
    public var position: Int
    public var name: String
    public var frame: WindowFrame?
    public var isMinimized: Bool
    /// Position of the showing tab, from 1. 0 when unknown.
    public var currentTabIndex: Int
    public var tabs: [Tab]

    public init(id: String, position: Int, name: String, frame: WindowFrame?, isMinimized: Bool,
                currentTabIndex: Int, tabs: [Tab]) {
        self.id = id
        self.position = position
        self.name = name
        self.frame = frame
        self.isMinimized = isMinimized
        self.currentTabIndex = currentTabIndex
        self.tabs = tabs
    }
}

/// Reads the reply of `SafariScripts.snapshot(markers:)`.
public enum SafariSnapshotParser {
    /// The windows to list, or nil when Safari is not running.
    ///
    /// The script has already left out windows it recognised as private. Every name is checked once
    /// more here, with the broader rule of `SafariPrivateWindowMarkers.matches`, and a window that
    /// matches is dropped before anything about it leaves the driver.
    public static func parse(_ reply: ScriptValue, markers: SafariPrivateWindowMarkers) throws -> [SafariRawWindow]? {
        guard let top = reply.listValue, let marker = top.first?.textValue else {
            throw SnapshotParseError.malformed("not a list")
        }
        if marker == ScriptReply.notRunning { return nil }
        if marker == SafariScripts.snapshotMarker, top.count == 2, top[1] == .text(SafariScripts.snapshotChanged) {
            throw SnapshotParseError.inconsistent("a window opened or closed while the windows were being read")
        }
        guard marker == SafariScripts.snapshotMarker, top.count == 2, let rows = top[1].listValue else {
            throw SnapshotParseError.malformed("unknown marker or shape")
        }

        var windows: [SafariRawWindow] = []
        windows.reserveCapacity(rows.count)
        for row in rows {
            guard let fields = row.listValue, fields.count == 8 else {
                throw SnapshotParseError.malformed("window fields")
            }
            guard let id = fields[0].textValue, !id.isEmpty else { throw SnapshotParseError.malformed("window id") }
            let name = fields[2].textValue ?? ""
            if markers.matches(name) { continue }
            guard let urls = fields[6].listValue, let titles = fields[7].listValue else {
                throw SnapshotParseError.malformed("tabs of window \(id)")
            }
            guard urls.count == titles.count else {
                throw SnapshotParseError.inconsistent("window \(id) has \(urls.count) addresses but \(titles.count) names")
            }
            guard !urls.isEmpty else { continue }
            var tabs: [SafariRawWindow.Tab] = []
            tabs.reserveCapacity(urls.count)
            for index in urls.indices {
                // An empty tab reports `missing value` for its address.
                tabs.append(SafariRawWindow.Tab(url: urls[index].textValue ?? "", title: titles[index].textValue ?? ""))
            }
            windows.append(SafariRawWindow(
                id: id,
                position: fields[1].intValue ?? 0,
                name: name,
                frame: ChromiumSnapshotParser.frame(from: fields[3]),
                isMinimized: fields[4].boolValue ?? false,
                currentTabIndex: fields[5].intValue ?? 0,
                tabs: tabs))
        }
        return windows
    }
}

/// Gives Safari's tabs ids that last.
///
/// Safari's dictionary gives a tab no id: a tab is "tab 3 of window id 512", and that changes as soon
/// as a tab to its left closes. The tracker compares each new snapshot with the one before and hands
/// every tab the id it had, as far as that can be told from position, address and title:
///
/// 1. Same window, same position, same address: the same tab.
/// 2. Same window, same address at another position: the tab was dragged along the tab bar.
/// 3. Same window, between the same neighbours: the tab went to another address where it was.
/// 4. Another window, same address: the tab was moved to that window (the id stays; the window part of
///    its `TabRef` changes).
/// 5. Anything left is a new tab and gets a new id.
///
/// Limits, all inherent in having no id from Safari:
/// - Two tabs showing the same address are interchangeable. One that is still at its old position
///   keeps its id; otherwise which of them keeps which id is decided by title, then by nearness.
/// - A tab that changes address and position between two looks, or changes address while a neighbour
///   closes and another opens, is reported as closed and a new one as opened.
/// - A tab moved to another window while it navigates is reported as closed and opened.
/// - Ids start over when Safari quits.
public struct SafariTabTracker: Sendable {
    public struct Location: Equatable, Sendable {
        public var windowID: String
        /// From 1, as Safari counts.
        public var index: Int
        public var url: String

        public init(windowID: String, index: Int, url: String) {
            self.windowID = windowID
            self.index = index
            self.url = url
        }
    }

    private struct Known: Sendable {
        var id: String
        var url: String
        var title: String
    }

    private var windows: [String: [Known]] = [:]
    private var nextNumber = 1

    public init() {}

    public mutating func reset() {
        windows.removeAll()
        // Numbers are not reused, so a ref from before the reset can never name a new tab.
    }

    /// True when the last snapshot listed a window with this id.
    public func lists(window id: String) -> Bool {
        windows[id] != nil
    }

    /// Where the tab with this id was in the last snapshot.
    public func location(of id: String) -> Location? {
        for (windowID, tabs) in windows {
            if let index = tabs.firstIndex(where: { $0.id == id }) {
                return Location(windowID: windowID, index: index + 1, url: tabs[index].url)
            }
        }
        return nil
    }

    /// Ids for every tab of a new snapshot, parallel to `snapshot` and its tabs.
    public mutating func assign(_ snapshot: [SafariRawWindow]) -> [[String]] {
        let old = windows
        var claimed = Set<String>()
        var result: [[String?]] = snapshot.map { Array(repeating: nil, count: $0.tabs.count) }

        // 1. Same window, same position, same address.
        for (w, window) in snapshot.enumerated() {
            guard let before = old[window.id] else { continue }
            for i in 0..<min(before.count, window.tabs.count) where before[i].url == window.tabs[i].url {
                result[w][i] = before[i].id
                claimed.insert(before[i].id)
            }
        }

        // 2. Same window, same address, another position.
        for (w, window) in snapshot.enumerated() {
            guard let before = old[window.id], result[w].contains(where: { $0 == nil }) else { continue }
            // Old positions by address, so a long tab bar is not searched once per tab.
            var positions: [String: [Int]] = [:]
            for (j, candidate) in before.enumerated() where !claimed.contains(candidate.id) {
                positions[candidate.url, default: []].append(j)
            }
            for i in window.tabs.indices where result[w][i] == nil {
                let tab = window.tabs[i]
                var best: (index: Int, sameTitle: Bool, distance: Int)?
                for j in positions[tab.url] ?? [] where !claimed.contains(before[j].id) {
                    let candidate = before[j]
                    let option = (index: j, sameTitle: candidate.title == tab.title, distance: abs(j - i))
                    if let current = best {
                        if (option.sameTitle && !current.sameTitle)
                            || (option.sameTitle == current.sameTitle && option.distance < current.distance) {
                            best = option
                        }
                    } else {
                        best = option
                    }
                }
                if let best {
                    result[w][i] = before[best.index].id
                    claimed.insert(before[best.index].id)
                }
            }
        }

        // 3. Same window, between the same neighbours: navigation in place.
        for (w, window) in snapshot.enumerated() {
            guard let before = old[window.id] else { continue }
            let oldPosition = Dictionary(uniqueKeysWithValues: before.enumerated().map { ($1.id, $0) })
            // Anchors: tabs already recognised, kept only while they run left to right in both
            // snapshots (a tab that was dragged past others is not a fixed point).
            var anchors: [(new: Int, old: Int)] = []
            for i in window.tabs.indices {
                guard let id = result[w][i], let j = oldPosition[id] else { continue }
                if let last = anchors.last, j <= last.old { continue }
                anchors.append((i, j))
            }
            var newStart = 0
            var oldStart = 0
            for boundary in anchors + [(new: window.tabs.count, old: before.count)] {
                let newGap = (newStart..<boundary.new).filter { result[w][$0] == nil }
                let oldGap = (oldStart..<boundary.old).filter { !claimed.contains(before[$0].id) }
                if !newGap.isEmpty, newGap.count == oldGap.count {
                    for (i, j) in zip(newGap, oldGap) {
                        result[w][i] = before[j].id
                        claimed.insert(before[j].id)
                    }
                } else if !newGap.isEmpty, !oldGap.isEmpty {
                    // More closed than opened, or the other way round: only a tab that stayed on
                    // its site is taken to be the same tab.
                    var remaining = oldGap
                    for i in newGap {
                        guard let host = Self.host(window.tabs[i].url),
                              let pick = remaining.firstIndex(where: { Self.host(before[$0].url) == host }) else { continue }
                        let j = remaining.remove(at: pick)
                        result[w][i] = before[j].id
                        claimed.insert(before[j].id)
                    }
                }
                newStart = boundary.new + 1
                oldStart = boundary.old + 1
            }
        }

        // 4. Another window, same address.
        for (w, window) in snapshot.enumerated() {
            for i in window.tabs.indices where result[w][i] == nil {
                let tab = window.tabs[i]
                guard !tab.url.isEmpty else { continue }
                var candidates: [(id: String, sameTitle: Bool)] = []
                for (otherID, others) in old where otherID != window.id {
                    for candidate in others where candidate.url == tab.url && !claimed.contains(candidate.id) {
                        candidates.append((candidate.id, candidate.title == tab.title))
                    }
                }
                // Same title first, then the oldest tab, so the choice never depends on dictionary order.
                let best = candidates.min { left, right in
                    if left.sameTitle != right.sameTitle { return left.sameTitle }
                    return Self.number(left.id) < Self.number(right.id)
                }
                if let best {
                    result[w][i] = best.id
                    claimed.insert(best.id)
                }
            }
        }

        // 5. New tabs.
        var assigned: [[String]] = []
        assigned.reserveCapacity(snapshot.count)
        var remembered: [String: [Known]] = [:]
        for (w, window) in snapshot.enumerated() {
            var ids: [String] = []
            ids.reserveCapacity(window.tabs.count)
            var known: [Known] = []
            known.reserveCapacity(window.tabs.count)
            for (i, tab) in window.tabs.enumerated() {
                let id: String
                if let existing = result[w][i] {
                    id = existing
                } else {
                    id = "s\(nextNumber)"
                    nextNumber += 1
                }
                ids.append(id)
                known.append(Known(id: id, url: tab.url, title: tab.title))
            }
            assigned.append(ids)
            remembered[window.id] = known
        }
        windows = remembered
        return assigned
    }

    private static func number(_ id: String) -> Int {
        Int(id.dropFirst()) ?? .max
    }

    private static func host(_ address: String) -> String? {
        guard let host = URLComponents(string: address)?.host?.lowercased(), !host.isEmpty else { return nil }
        return host
    }
}
