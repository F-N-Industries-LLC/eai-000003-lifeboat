import BrowserDriverKit
import Foundation

// Leftover hand-off tabs (build document X9 item 5): archived and closed 60 seconds after they
// open. Optional, and off until the user turns it on.

/// A hand-off tab that is waiting out its minute.
public struct HandOffTab: Identifiable, Equatable, Sendable {
    public var ref: TabRef
    /// When Lifeboat first saw the tab at a hand-off address.
    public var since: Date
    /// When it will be archived and closed.
    public var closesAt: Date

    public var id: TabRef { ref }
}

public extension LifeboatModel {
    /// Turns closing hand-off tabs on or off.
    func setCloseHandOffTabs(_ closes: Bool) throws {
        try updateSettings("Change hand-off tabs") { $0.closeHandoffTabs = closes }
    }

    /// The user's own patterns, as saved.
    var handOffPatterns: [String] { document.settings.handoffPatterns }

    /// Adds a pattern (`host/path`, `*` for anything). Throws when it has no host, or its host is
    /// too broad to be safe. Returns the pattern as it was saved.
    @discardableResult
    func addHandOffPattern(_ pattern: String) throws -> String {
        guard let cleaned = HandOffPatterns.clean(pattern) else {
            throw LifeboatError.invalidAddress(pattern)
        }
        let patterns = HandOffPatterns.clean(document.settings.handoffPatterns + [cleaned])
        try updateSettings("Add hand-off pattern") { $0.handoffPatterns = patterns }
        return cleaned
    }

    func removeHandOffPattern(_ pattern: String) throws {
        let cleaned = HandOffPatterns.clean(pattern) ?? pattern
        let patterns = document.settings.handoffPatterns.filter { $0 != pattern && $0 != cleaned }
        try updateSettings("Remove hand-off pattern") { $0.handoffPatterns = patterns }
    }

    /// Keeps this one tab open although its address is a hand-off address, until it closes.
    func keepHandOffTab(_ ref: TabRef) {
        handOffExempt.insert(ref)
        refreshHandOffTabs()
    }

    /// Notes when each hand-off tab was first seen, and forgets the ones that have gone or moved
    /// on to another page. Called on every refresh.
    internal func refreshHandOffTabs() {
        let settings = document.settings
        guard settings.isEnabled(.autoArchive), settings.closeHandoffTabs else {
            if !handOffFirstSeen.isEmpty { handOffFirstSeen = [:] }
            handOffLastChecked = nil
            assign(\.handOffTabs, [])
            scheduleHandOffTimer()
            return
        }
        let patterns = settings.handoffPatterns
        let now = self.now
        var seen: [TabRef: Date] = [:]
        for tab in session.allTabs where !handOffExempt.contains(tab.ref) && HandOffPatterns.isHandOff(tab.url, userPatterns: patterns) {
            if let since = handOffFirstSeen[tab.ref] {
                seen[tab.ref] = since
            } else if let checked = handOffLastChecked, tab.firstSeen > checked {
                // A tab that opened since the last look: its minute runs from when it opened.
                seen[tab.ref] = tab.firstSeen
            } else {
                // A tab that was already open and has just arrived at this address, or the
                // feature has just been turned on: its minute starts now.
                seen[tab.ref] = now
            }
        }
        handOffFirstSeen = seen
        handOffLastChecked = now
        let open = Set(session.allTabs.map(\.ref))
        handOffExempt = handOffExempt.filter(open.contains)
        let waiting = seen.map { HandOffTab(ref: $0.key, since: $0.value, closesAt: $0.value.addingTimeInterval(HandOffPatterns.delay)) }
            .sorted { $0.closesAt != $1.closesAt ? $0.closesAt < $1.closesAt : $0.ref.id < $1.ref.id }
        assign(\.handOffTabs, waiting)
        scheduleHandOffTimer()
    }

    /// Keeps one timer for the earliest hand-off deadline. It looks at the clock at least once a
    /// second while it waits, so a clock that jumps (the Mac waking from sleep) is noticed, and
    /// it is not restarted while the deadline it waits for stays the same. Housekeeping still
    /// closes what is due, as a fallback.
    internal func scheduleHandOffTimer() {
        // The tab of a favorite or pinned item is never closed this way, so it sets no deadline.
        guard isHousekeepingRunning,
              let deadline = handOffTabs.first(where: { session.tab($0.ref).map { $0.itemId == nil } ?? false })?.closesAt else {
            cancelHandOffTimer()
            return
        }
        if handOffTimer != nil, handOffTimerDeadline == deadline { return }
        handOffTimer?.cancel()
        handOffTimerDeadline = deadline
        let retry = handOffTimerFired.map { deadline <= $0 } ?? false
        handOffTimer = Task { @MainActor [weak self] in
            if retry { try? await Task.sleep(for: .seconds(5)) }
            while !Task.isCancelled {
                guard let self else { return }
                let remaining = deadline.timeIntervalSince(self.now)
                if remaining <= 0 { break }
                try? await Task.sleep(for: .seconds(min(1, max(0.01, remaining))))
            }
            guard !Task.isCancelled, let self else { return }
            self.handOffTimer = nil
            self.handOffTimerDeadline = nil
            self.handOffTimerFired = deadline
            // Closing refreshes, which sets the timer again for the next deadline.
            await self.closeHandOffTabs()
        }
    }

    internal func cancelHandOffTimer() {
        handOffTimer?.cancel()
        handOffTimer = nil
        handOffTimerDeadline = nil
        handOffTimerFired = nil
    }

    /// Archives and closes the hand-off tabs whose minute is up. The archive entry is written
    /// first, as for every tab Lifeboat closes; the tab of a favorite or pinned item is left alone.
    /// Returns the tabs that were closed. Housekeeping calls this.
    @discardableResult
    func closeHandOffTabs() async -> [ClosedTab] {
        refreshHandOffTabs()
        let due = handOffTabs.filter { $0.closesAt <= now }.compactMap { session.tab($0.ref) }.filter { $0.itemId == nil }
        guard !due.isEmpty else { return [] }
        let closed = (try? await session.close(due.map(\.ref), archiving: .auto)) ?? []
        if !closed.isEmpty {
            diagnostics.record(.handOffTabClosed, DiagnosticField(.count, .count(closed.count)))
            await syncArchiveViews()
        }
        refresh()
        return closed
    }
}
