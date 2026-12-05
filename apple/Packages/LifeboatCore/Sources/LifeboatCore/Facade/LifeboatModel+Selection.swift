import BrowserDriverKit
import Foundation

// Selecting several open tabs and acting on all of them at once (build document X9 item 3), and
// Clear saying what it will do before it does it (X9 item 4). Every bulk action is one entry on
// the undo stack, so one Undo reverses the lot.

/// How a click changes the selection.
public enum SelectionGesture: Sendable {
    /// A plain click: this tab alone.
    case replace
    /// Command-click: adds the tab, or takes it out again. Tabs need not be next to each other.
    case toggle
    /// Shift-click: everything from the last tab clicked to this one, as the sidebar lists them.
    case extend
}

/// The open tabs the user has selected, in the order the sidebar shows them.
public struct TabSelection: Equatable, Sendable {
    public var tabs: [TabRef] = []
    /// The tab a Shift-click extends from: the last one clicked without Shift.
    public var anchor: TabRef?
    /// The tabs the last Shift-click selected. The next Shift-click replaces them and keeps what
    /// was added with Command.
    public var extended: [TabRef] = []

    public init() {}

    public var isEmpty: Bool { tabs.isEmpty }
    public var count: Int { tabs.count }
    public func contains(_ ref: TabRef) -> Bool { tabs.contains(ref) }
}

/// What Clear is about to do, shown before it acts when there are more than a handful of tabs.
public struct ClearRequest: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var space: SpaceID
    public var spaceName: String
    /// How many tabs will be archived and closed.
    public var count: Int
    /// "Clear will archive and close 14 tabs in Work. The tab you are looking at stays open."
    public var message: String
    /// "Clear 14 tabs"
    public var confirmTitle: String
    /// True when the count is large enough that the user is asked first.
    public var needsConfirmation: Bool
}

public extension LifeboatModel {
    /// Clear acts at once up to this many tabs, and asks first above it.
    static let clearConfirmationThreshold = 5

    // MARK: Selecting

    /// A click on an open tab's row with the modifier that was held.
    func selectTab(_ ref: TabRef, _ gesture: SelectionGesture = .replace) {
        guard document.settings.isEnabled(.multiSelect), session.tab(ref) != nil else { return }
        var next = selection
        switch gesture {
        case .replace:
            next.tabs = [ref]
            next.anchor = ref
            next.extended = []
        case .toggle:
            if let index = next.tabs.firstIndex(of: ref) { next.tabs.remove(at: index) } else { next.tabs.append(ref) }
            next.anchor = ref
            next.extended = []
        case .extend:
            let order = tabOrder(in: session.tab(ref)?.spaceId)
            guard let anchor = next.anchor, let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: ref) else {
                next.tabs = [ref]
                next.anchor = ref
                next.extended = []
                break
            }
            // The range replaces whatever the last Shift-click selected, and keeps what was
            // added with Command before it.
            let range = Array(order[min(from, to)...max(from, to)])
            let previous = Set(next.extended)
            next.tabs = next.tabs.filter { !previous.contains($0) }
            for tab in range where !next.tabs.contains(tab) { next.tabs.append(tab) }
            next.extended = range
        }
        next.tabs = inSidebarOrder(next.tabs)
        selection = next
    }

    /// Selects every open tab of a Space: the rows below the divider. Pinned items are not included.
    func selectAllOpenTabs(in space: SpaceID? = nil) {
        guard document.settings.isEnabled(.multiSelect), let spaceID = space ?? session.activeSpaceID else { return }
        let refs = session.openTabs(in: spaceID).map(\.ref)
        var next = TabSelection()
        next.tabs = inSidebarOrder(refs)
        next.anchor = next.tabs.first
        next.extended = next.tabs
        selection = next
    }

    func clearSelection() {
        if !selection.isEmpty || selection.anchor != nil { selection = TabSelection() }
    }

    /// The tabs an action started on one row acts on: the whole selection when that row is part of
    /// it, and that row alone otherwise (as a context menu and a drag behave).
    func actionTargets(for ref: TabRef) -> [TabRef] {
        selection.contains(ref) && selection.count > 1 ? selection.tabs : [ref]
    }

    /// Tabs in the order the sidebar lists them, Space by Space; any that are not listed keep their place at the end.
    internal func inSidebarOrder(_ refs: [TabRef]) -> [TabRef] {
        let wanted = Set(refs)
        var result: [TabRef] = []
        var seen: Set<TabRef> = []
        var spaces: [SpaceID] = []
        if let active = session.activeSpaceID { spaces.append(active) }
        spaces += document.sortedSpaces.map(\.id).filter { !spaces.contains($0) }
        for space in spaces {
            for ref in tabOrder(in: space) where wanted.contains(ref) && seen.insert(ref).inserted { result.append(ref) }
        }
        for ref in refs where seen.insert(ref).inserted { result.append(ref) }
        return result
    }

    /// Drops tabs that have closed from the selection.
    internal func refreshSelection() {
        guard !selection.isEmpty || selection.anchor != nil else { return }
        var next = selection
        next.tabs = next.tabs.filter { session.tab($0) != nil }
        next.extended = next.extended.filter { session.tab($0) != nil }
        if let anchor = next.anchor, session.tab(anchor) == nil { next.anchor = next.tabs.last }
        if !document.settings.isEnabled(.multiSelect) { next = TabSelection() }
        if next != selection { selection = next }
    }

    // MARK: Acting on several tabs

    /// Pins several open tabs, in the order given, as one action. Tabs that are already pinned are
    /// passed over. Returns the new items.
    /// - Parameters:
    ///   - folder: the folder to file them into, or nil for the top level.
    ///   - before: the sibling they go in front of, or nil for the end.
    @discardableResult
    func pinTabs(_ refs: [TabRef], inFolder folder: ItemID? = nil, before: ItemID? = nil) throws -> [Item] {
        try require(.sidebar)
        let tabs = refs.compactMap { session.tab($0) }.filter { $0.itemId == nil && !$0.url.isEmpty && !$0.isInMiniWindow }
        guard !tabs.isEmpty else { return [] }
        var pins: [(tab: LiveTab, pin: Item)] = []
        for tab in tabs {
            guard let spaceID = tab.spaceId ?? session.activeSpaceID else { throw LifeboatError.spaceNotFound }
            pins.append((tab, Item(spaceId: spaceID, parentId: folder, kind: .pin, title: tab.title.isEmpty ? tab.url : tab.title,
                                   customTitle: tab.customTitle, url: tab.url, order: 0)))
        }
        if let folder {
            for spaceID in Set(pins.compactMap(\.pin.spaceId)) { try checkFolder(folder, in: spaceID) }
        }
        let title = pins.count == 1 ? "Pin “\(pins[0].tab.displayTitle)”" : "Pin \(pins.count) tabs"
        let result = try edit(title) { draft in
            for index in pins.indices {
                guard let spaceID = pins[index].pin.spaceId else { continue }
                pins[index].pin.order = Self.order(before: before, among: draft.children(of: folder, in: spaceID), in: &draft)
                draft.items.append(pins[index].pin)
            }
        }
        for entry in pins { session.link(entry.tab.ref, to: entry.pin.id) }
        attachRelink(result.undoID, pins.map { ($0.tab.ref, nil) })
        clearSelection()
        refresh()
        return pins.compactMap { document.item($0.pin.id) }
    }

    /// Moves several open tabs to a Space as one action. A tab that cannot move (its page is not a
    /// web address and the Space uses another browser) stays where it is; the rest move.
    func moveTabs(_ refs: [TabRef], toSpace id: SpaceID) async throws {
        try require(.spaces)
        let target = try space(id)
        var undos: [@MainActor @Sendable () async -> Void] = []
        var firstError: (any Error)?
        for ref in refs {
            do {
                if let undo = try await relocate(ref, to: target) { undos.append(undo) }
            } catch {
                firstError = firstError ?? error
            }
        }
        clearSelection()
        if undos.isEmpty {
            refresh()
            if let firstError { throw firstError }
            return
        }
        let title = undos.count == 1 ? "Move tab to “\(target.name)”" : "Move \(undos.count) tabs to “\(target.name)”"
        registerBrowserUndo(title) { [weak self] in
            // Last moved, first put back, so the tabs return in their old order.
            for undo in undos.reversed() { await undo() }
            self?.refresh()
        }
        if let firstError {
            lastError = Self.describe(firstError)
            logError(firstError)
        }
    }

    /// Closes several tabs as one action. Open tabs are written to the archive first; the tab of
    /// a favorite or pinned item is simply closed, and the item stays. Returns how many closed.
    @discardableResult
    func closeTabs(_ refs: [TabRef]) async throws -> Int {
        defer { refresh() }
        let tabs = inSidebarOrder(refs).compactMap { session.tab($0) }
        guard !tabs.isEmpty else { return 0 }
        // A tab resting on its item's address is reachable through the item; every other tab,
        // including an item's tab that has moved away, is archived.
        let loose = tabs.filter { !session.restsOnItem($0) }.map(\.ref)
        let linked = tabs.filter { session.restsOnItem($0) }.map(\.ref)
        var closed: [ClosedTab] = []
        if !loose.isEmpty { closed += try await session.close(loose, archiving: .manual) }
        if !linked.isEmpty {
            do {
                closed += try await session.close(linked, archiving: nil)
            } catch {
                // What already closed must still be undoable.
                if closed.isEmpty { throw error }
            }
        }
        clearSelection()
        let title = closed.count == 1 ? "Close “\(closed[0].tab.displayTitle)”" : "Close \(closed.count) tabs"
        registerReopen(title, closed)
        diagnostics.record(.tabsClosed, DiagnosticField(.count, .count(closed.count)), DiagnosticField(.reason, .code("manual")))
        return closed.count
    }

    /// Opens several tabs' pages in another browser, a profile or mini windows, as one action.
    @discardableResult
    func openTabs(_ refs: [TabRef], with target: OpenWithTarget) async throws -> [LinkOutcome] {
        try require(.openInBrowser)
        let tabs = inSidebarOrder(refs).compactMap { session.tab($0) }.filter { AddressNormalizer.isWebAddress($0.url) }
        guard !tabs.isEmpty else { throw LifeboatError.tabNotFound }
        let place = title(of: target)
        let title = tabs.count == 1 ? "Open “\(tabs[0].displayTitle)” in \(place)" : "Open \(tabs.count) tabs in \(place)"
        let outcomes = try await openAddresses(tabs.map(\.url), with: target, undoTitle: title)
        clearSelection()
        return outcomes
    }

    // The same four on the selection.

    @discardableResult
    func pinSelection(inFolder folder: ItemID? = nil, before: ItemID? = nil) throws -> [Item] {
        try pinTabs(selection.tabs, inFolder: folder, before: before)
    }

    func moveSelection(toSpace id: SpaceID) async throws {
        try await moveTabs(selection.tabs, toSpace: id)
    }

    @discardableResult
    func closeSelection() async throws -> Int {
        try await closeTabs(selection.tabs)
    }

    @discardableResult
    func openSelection(with target: OpenWithTarget) async throws -> [LinkOutcome] {
        try await openTabs(selection.tabs, with: target)
    }

    // MARK: Clear

    /// What Clear would do in a Space right now. Nil when there is nothing to clear.
    func clearPreview(in space: SpaceID? = nil) -> ClearRequest? {
        guard let spaceID = space ?? session.activeSpaceID, let target = document.space(spaceID) else { return nil }
        let active = session.activeTab(in: spaceID)?.ref
        let count = session.openTabs(in: spaceID).filter { $0.ref != active }.count + session.parkedTabs(in: spaceID).count
        guard count > 0 else { return nil }
        let tabs = ArcImportCounts.plural(count, "tab", "tabs")
        let stays = active.flatMap { session.tab($0) }.map { $0.itemId == nil } ?? false
        var message = "Clear will archive and close \(tabs) in \(target.name)."
        message += stays ? " The tab you are looking at stays open." : ""
        message += " Pinned items and favorites are not touched. Undo reopens every one of them."
        return ClearRequest(id: UUID(), space: spaceID, spaceName: target.name, count: count, message: message,
                            confirmTitle: "Clear \(tabs)", needsConfirmation: count > Self.clearConfirmationThreshold)
    }

    /// Clear, as the button and the command do it: with a handful of tabs or fewer it acts at once
    /// and returns nil; with more it sets `clearRequest`, which names how many tabs will be
    /// archived, and waits for `confirmClear` or `cancelClear`.
    @discardableResult
    func requestClear(in space: SpaceID? = nil) async throws -> ClearRequest? {
        try require(.sidebar)
        guard let request = clearPreview(in: space) else {
            clearRequest = nil
            return nil
        }
        guard request.needsConfirmation else {
            clearRequest = nil
            try await clearOpenTabs(in: request.space)
            return nil
        }
        clearRequest = request
        return request
    }

    /// The user confirmed. Throws `confirmationExpired` when the request is no longer the one
    /// showing, or the number of tabs has changed since it was shown. Returns how many tabs closed.
    @discardableResult
    func confirmClear(_ request: ClearRequest) async throws -> Int {
        guard let current = clearRequest, current.id == request.id else { throw LifeboatError.confirmationExpired }
        clearRequest = nil
        guard let now = clearPreview(in: request.space), now.count == request.count else {
            throw LifeboatError.confirmationExpired
        }
        return try await clearOpenTabs(in: request.space)
    }

    func cancelClear() {
        clearRequest = nil
    }
}
