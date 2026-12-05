import BrowserDriverKit
import Foundation

// Moving between tabs from the keyboard (build document X9 items 1 and 6): next and previous tab
// in the current Space, one toggle for pin and unpin, and the recent-tab picker.

/// One row of the recent-tab picker.
public struct RecentTabRow: Identifiable, Equatable, Sendable {
    public var ref: TabRef
    public var title: String
    public var url: String
    public var spaceId: SpaceID?
    /// The Space's name, or "Mini window" for a mini window's page. Nil when the tab is in no Space.
    public var spaceName: String?
    public var browser: BrowserID
    public var browserName: String
    public var isInMiniWindow: Bool
    /// True for the tab the user is looking at now: the first row.
    public var isCurrent: Bool
    public var accessibilityLabel: String

    public var id: TabRef { ref }
}

/// The recent-tab picker: every open tab of every connected browser and Space in one list, the
/// most recently used first. It shows while the user holds the shortcut's modifier.
public struct RecentTabPicker: Equatable, Sendable {
    public var rows: [RecentTabRow]
    /// The index in `rows` of the highlighted row. Releasing the modifier switches to it.
    public var selection: Int

    public var selectedRow: RecentTabRow? { rows.indices.contains(selection) ? rows[selection] : nil }
}

public extension LifeboatModel {
    /// How many tabs the recent-tab picker lists.
    static let recentTabPickerLimit = 12

    // MARK: Next and previous tab in the Space

    /// The open tabs of a Space in the order the sidebar shows them: the favorites whose tab is in
    /// the Space, its pinned items from top to bottom (inside folders too), then its open tabs.
    func tabOrder(in space: SpaceID? = nil) -> [TabRef] {
        guard let spaceID = space ?? session.activeSpaceID else { return [] }
        let document = self.document
        let tabs = session.tabs(in: spaceID)
        var byItem: [ItemID: TabRef] = [:]
        for tab in tabs { if let item = tab.itemId { byItem[item] = tab.ref } }
        var order: [TabRef] = []
        for favorite in document.favorites { if let ref = byItem[favorite.id] { order.append(ref) } }
        var seen: Set<ItemID> = []
        func visit(_ parent: ItemID?) {
            for item in document.children(of: parent, in: spaceID) where seen.insert(item.id).inserted {
                if item.kind == .folder { visit(item.id) } else if let ref = byItem[item.id] { order.append(ref) }
            }
        }
        visit(nil)
        let listed = Set(order)
        // A tab linked to an item that sits somewhere unusual (another Space's pin) still has a place.
        order += tabs.filter { $0.itemId != nil && !listed.contains($0.ref) }.map(\.ref)
        order += tabs.filter { $0.itemId == nil }.map(\.ref)
        return order
    }

    /// Switches to the tab after the current one in the Space, coming round to the first after the
    /// last. Returns the tab switched to, or nil when the Space has no other tab.
    @discardableResult
    func activateNextTabInSpace() async throws -> TabRef? {
        try await stepTabInSpace(by: 1)
    }

    /// Switches to the tab before the current one in the Space, coming round to the last.
    @discardableResult
    func activatePreviousTabInSpace() async throws -> TabRef? {
        try await stepTabInSpace(by: -1)
    }

    private func stepTabInSpace(by offset: Int) async throws -> TabRef? {
        try require(.quickKeys)
        defer { refresh() }
        guard let spaceID = session.activeSpaceID else { throw LifeboatError.spaceNotFound }
        let order = tabOrder(in: spaceID)
        guard !order.isEmpty else { return nil }
        let current = session.activeTab(in: spaceID)?.ref
        let target: TabRef
        if let current, let index = order.firstIndex(of: current) {
            guard order.count > 1 else { return nil }
            target = order[((index + offset) % order.count + order.count) % order.count]
        } else {
            target = offset > 0 ? order[0] : order[order.count - 1]
        }
        try await session.focus(target)
        return target
    }

    /// Whether there is another tab in the Space to step to.
    internal var canStepTabInSpace: Bool {
        guard let spaceID = session.activeSpaceID else { return false }
        let count = session.tabs(in: spaceID).count
        return count > 1 || (count == 1 && session.activeTab(in: spaceID) == nil)
    }

    // MARK: Pin or unpin

    /// One toggle for pin and unpin: an open tab that is not pinned becomes a pinned item, and the
    /// tab of a pinned item or favorite is unpinned. Returns true when the tab is pinned afterwards.
    @discardableResult
    func togglePin(_ ref: TabRef? = nil) throws -> Bool {
        try require(.sidebar)
        let tab: LiveTab?
        if let ref { tab = session.tab(ref) } else { tab = currentTab.flatMap { $0.isListed ? session.tab($0.ref) : nil } }
        guard let tab else { throw LifeboatError.noCurrentTab }
        if let item = tab.itemId {
            try unpinItem(item)
            return false
        }
        try pinTab(tab.ref)
        return true
    }

    // MARK: The recent-tab picker

    /// The tabs of every connected browser and Space, most recently used first. The current tab is
    /// first; after the tabs Lifeboat has seen in front come the rest, by when each was last viewed.
    func recentTabRows(limit: Int = LifeboatModel.recentTabPickerLimit) -> [RecentTabRow] {
        let document = self.document
        var rank: [TabRef: Int] = [:]
        for (position, ref) in recentTabs.enumerated() { rank[ref] = position }
        let current = currentTab?.ref
        let tabs = session.allTabs.sorted { a, b in
            let left = rank[a.ref] ?? Int.max
            let right = rank[b.ref] ?? Int.max
            if left != right { return left < right }
            let viewedA = session.lastViewed(of: a)
            let viewedB = session.lastViewed(of: b)
            return viewedA != viewedB ? viewedA > viewedB : BrowserSession.inWindowOrder(a, b)
        }
        return tabs.prefix(max(0, limit)).map { tab in
            let browserName = session.connection(for: tab.browser)?.descriptor.displayName ?? BrowserCatalog.displayName(for: tab.browser)
            let spaceName = tab.isInMiniWindow ? "Mini window" : tab.spaceId.flatMap { document.space($0)?.name }
            var label = tab.displayTitle
            if let spaceName { label += ", \(spaceName)" }
            label += ", \(browserName)"
            if tab.ref == current { label += ", current tab" }
            return RecentTabRow(ref: tab.ref, title: tab.displayTitle, url: tab.url, spaceId: tab.spaceId, spaceName: spaceName,
                                browser: tab.browser, browserName: browserName, isInMiniWindow: tab.isInMiniWindow,
                                isCurrent: tab.ref == current, accessibilityLabel: label)
        }
    }

    /// Shows the picker with the previously used tab highlighted, so that letting go at once
    /// returns to it. Throws when there is no other tab to go to.
    func beginRecentTabPicker() throws {
        try require(.recentTabs)
        refreshCurrentTab()
        let rows = recentTabRows()
        guard rows.count > 1 || (rows.count == 1 && !rows[0].isCurrent) else { throw LifeboatError.noPreviousTab }
        // The first row is the tab in front; the one before it is where a single tap goes.
        let start = rows.count > 1 && rows[0].isCurrent ? 1 : 0
        recentTabPicker = RecentTabPicker(rows: rows, selection: start)
    }

    /// Repeating the key: moves the highlight on (or back, with a negative step), coming round at
    /// either end.
    func advanceRecentTabPicker(by offset: Int = 1) {
        guard var picker = recentTabPicker, !picker.rows.isEmpty else { return }
        picker.selection = ((picker.selection + offset) % picker.rows.count + picker.rows.count) % picker.rows.count
        recentTabPicker = picker
    }

    /// Highlights a row, for the pointer.
    func selectRecentTab(_ ref: TabRef) {
        guard var picker = recentTabPicker, let index = picker.rows.firstIndex(where: { $0.ref == ref }) else { return }
        picker.selection = index
        recentTabPicker = picker
    }

    /// Releasing the modifier: the picker closes and the highlighted tab comes to the front, with
    /// its window, its browser and its Space. Returns the tab, or nil when the picker was not showing.
    @discardableResult
    func commitRecentTabPicker() async throws -> TabRef? {
        guard let picker = recentTabPicker else { return nil }
        recentTabPicker = nil
        guard let row = picker.selectedRow else { return nil }
        if row.isCurrent { return row.ref }
        return try await bringForward(row.ref)
    }

    /// Escape: the picker closes and nothing else happens.
    func cancelRecentTabPicker() {
        recentTabPicker = nil
    }

    /// The `tab.showRecent` command: the first press shows the picker, each further press while it
    /// shows moves on by one.
    func showRecentTabs() throws {
        if recentTabPicker != nil {
            advanceRecentTabPicker(by: 1)
        } else {
            try beginRecentTabPicker()
        }
    }

    /// Brings a tab to the front, in whichever browser it is, and puts it first in the
    /// recently-used order with the tab that was in front right behind it.
    @discardableResult
    internal func bringForward(_ target: TabRef) async throws -> TabRef {
        refreshCurrentTab()
        let current = currentTab?.ref
        defer { refresh() }
        do {
            try await session.focus(target)
        } catch {
            recentTabs.removeAll { $0 == target }
            throw error
        }
        if let front = session.frontmostBrowser, front != target.browser {
            // The browser of that tab is in front now; the app layer will say so too when macOS
            // reports it. Its state is read first, so the active Space follows the tab just focused.
            await session.refresh(target.browser)
            session.noteFrontmostBrowser(target.browser)
        }
        if let current { recentTabs.removeAll { $0 == current || $0 == target } } else { recentTabs.removeAll { $0 == target } }
        recentTabs.insert(target, at: 0)
        if let current, current != target { recentTabs.insert(current, at: 1) }
        return target
    }

    /// Keeps the picker's rows true while it shows: a tab that closed leaves the list.
    internal func refreshRecentTabPicker() {
        guard var picker = recentTabPicker else { return }
        let open = Set(session.allTabs.map(\.ref))
        let selected = picker.selectedRow?.ref
        let rows = picker.rows.filter { open.contains($0.ref) }
        guard rows != picker.rows else { return }
        if rows.isEmpty {
            recentTabPicker = nil
            return
        }
        picker.rows = rows
        picker.selection = selected.flatMap { ref in rows.firstIndex { $0.ref == ref } } ?? min(picker.selection, rows.count - 1)
        recentTabPicker = picker
    }
}
