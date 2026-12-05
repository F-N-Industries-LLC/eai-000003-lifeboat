import BrowserDriverKit
import Foundation

// The sidebar comforts of build document X5, as model and settings: compact mode, text size,
// wrap-around Space switching, what a folder's hover preview lists, the Space drawer, edge reveal,
// and what deleting a folder does. Drawing them, the trackpad tap and the pointer tracking are the
// UI's.

/// The comforts as the sidebar's views read them. Rebuilt on every refresh from settings.
public struct SidebarComfort: Equatable, Sendable {
    /// Icons only (X5 item 1).
    public var isCompact = false
    public var textSize: SidebarTextSize = .medium
    /// Going past the last Space comes round to the first (X5 item 6).
    public var wrapsSpaces = true
    /// Resting the pointer on a collapsed folder lists what is inside (X5 item 3).
    public var showsFolderPreview = true
    /// Floating, docked left or docked right: what the three buttons on the sidebar show as chosen (X5 item 4).
    public var mode: SidebarMode = .floating
    /// The sidebar shows when the pointer rests on the screen edge (X5 item 8).
    public var edgeReveal = false

    public init() {}

    /// What row text is multiplied by.
    public var textScale: Double { textSize.scale }

    /// The one sentence shown before macOS is asked for Accessibility access for edge reveal.
    public static let edgeRevealExplanation =
        "To show the sidebar when the pointer rests on the edge of the screen, Lifeboat needs Accessibility access, so that it can tell where the pointer is while another app is in front."
}

/// What resting the pointer on a collapsed folder shows: its items, most recently viewed first.
public struct FolderPreview: Identifiable, Equatable, Sendable {
    public var folder: ItemID
    public var title: String
    /// Every favorite-like row inside the folder, at any depth. Each can be clicked (`activateItem`).
    public var rows: [SidebarItemRow]
    public var accessibilityLabel: String

    public var id: ItemID { folder }
}

/// One row of the Space drawer (X5 item 5).
public struct SpaceDrawerRow: Identifiable, Equatable, Sendable {
    public var space: Space
    public var isActive: Bool
    public var openTabCount: Int
    public var pinnedCount: Int
    /// The shortcut that switches to this Space, for the first nine.
    public var shortcut: Shortcut?
    public var accessibilityLabel: String

    public var id: SpaceID { space.id }
}

public extension LifeboatModel {
    internal static let itemLastViewedKey = "itemLastViewed"

    // MARK: Settings

    /// Switches the sidebar between full and icons only (the `sidebar.toggleCompact` command).
    func toggleCompactSidebar() throws {
        try require(.sidebar)
        try setCompactSidebar(!document.settings.compactSidebar)
    }

    func setSidebarTextSize(_ size: SidebarTextSize) throws {
        try updateSettings("Change sidebar text size") { $0.sidebarTextSize = size }
    }

    /// Whether going past the last Space comes round to the first, by swipe and by shortcut.
    func setSpaceWrapAround(_ wraps: Bool) throws {
        try updateSettings("Change Space switching") { $0.spaceWrapAround = wraps }
    }

    func setFolderHoverPreview(_ shows: Bool) throws {
        try updateSettings("Change folder preview") { $0.folderHoverPreview = shows }
    }

    /// Turns edge reveal on or off. Turning it on puts `.accessibilityForEdgeReveal` into
    /// `optionalAccessInUse`: the app layer shows `SidebarComfort.edgeRevealExplanation` and asks
    /// macOS for Accessibility access at that moment, never before (constitution principle 7).
    func setSidebarEdgeReveal(_ reveals: Bool) throws {
        try require(.sidebar)
        try updateSettings("Change edge reveal") { $0.sidebarEdgeReveal = reveals }
    }

    internal func refreshSidebarComfort(settings: Settings) {
        var comfort = SidebarComfort()
        comfort.isCompact = settings.compactSidebar
        comfort.textSize = settings.sidebarTextSize
        comfort.wrapsSpaces = settings.spaceWrapAround
        comfort.showsFolderPreview = settings.folderHoverPreview
        comfort.mode = settings.sidebarMode
        comfort.edgeReveal = settings.isEnabled(.sidebar) && settings.sidebarEdgeReveal
        assign(\.sidebarComfort, comfort)
    }

    // MARK: The folder hover preview

    /// What the hover preview of a folder of the active Space lists: every item inside it, at any
    /// depth, the most recently viewed first. Items never viewed follow in sidebar order. Nil when
    /// the folder is not in the sidebar now or the preview is switched off.
    func folderPreview(_ id: ItemID) -> FolderPreview? {
        guard document.settings.folderHoverPreview, let folder = Self.folderRow(id, in: sidebar.pinned) else { return nil }
        var rows: [SidebarItemRow] = []
        func collect(_ nodes: [SidebarNode]) {
            for node in nodes {
                switch node {
                case .item(let row): rows.append(row)
                case .folder(let inner): collect(inner.children)
                }
            }
        }
        collect(folder.children)
        let viewed = itemViewTimes()
        let positions = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        rows.sort { a, b in
            let left = viewed[a.id] ?? .distantPast
            let right = viewed[b.id] ?? .distantPast
            if left != right { return left > right }
            return (positions[a.id] ?? 0) < (positions[b.id] ?? 0)
        }
        let count = ArcImportCounts.plural(rows.count, "item", "items")
        return FolderPreview(folder: id, title: folder.title, rows: rows,
                             accessibilityLabel: "\(folder.title), \(count), most recently viewed first")
    }

    private static func folderRow(_ id: ItemID, in nodes: [SidebarNode]) -> SidebarFolderRow? {
        for node in nodes {
            guard case .folder(let folder) = node else { continue }
            if folder.id == id { return folder }
            if let inner = folderRow(id, in: folder.children) { return inner }
        }
        return nil
    }

    /// When each item was last looked at: now for one whose tab is showing, the tab's own time for
    /// one that is open, and what this Mac remembers for one that is closed.
    internal func itemViewTimes() -> [ItemID: Date] {
        var times = itemLastViewed
        for tab in session.allTabs {
            guard let item = tab.itemId else { continue }
            let viewed = session.lastViewed(of: tab)
            if viewed > (times[item] ?? .distantPast) { times[item] = viewed }
        }
        return times
    }

    /// Remembers when items were last looked at, so the preview is still right after their tabs
    /// close and after a restart. Written to this Mac's state at most once a minute per item.
    internal func refreshItemViewTimes() {
        if itemLastViewed.isEmpty, let stored = store.device.preferences[Self.itemLastViewedKey]?.objectValue {
            for (id, value) in stored {
                if let time = value.stringValue.flatMap(LifeboatTime.parse) { itemLastViewed[id] = time }
            }
        }
        var changed = false
        for tab in session.allTabs {
            guard let item = tab.itemId else { continue }
            let viewed = session.lastViewed(of: tab)
            if viewed.timeIntervalSince(itemLastViewed[item] ?? .distantPast) >= 60 {
                itemLastViewed[item] = viewed
                changed = true
            }
        }
        guard changed else { return }
        // Items that no longer exist are forgotten.
        let existing = Set(document.items.map(\.id))
        itemLastViewed = itemLastViewed.filter { existing.contains($0.key) }
        let stored = itemLastViewed.mapValues { JSONValue.string(LifeboatTime.format($0)) }
        store.updateDevice { $0.preferences[Self.itemLastViewedKey] = .object(stored) }
    }

    // MARK: The Space drawer

    /// The Spaces as the drawer lists them: in order, with what each holds.
    var spaceDrawer: [SpaceDrawerRow] {
        let document = self.document
        let active = session.activeSpaceID
        var openCounts: [SpaceID: Int] = [:]
        for tab in session.allTabs where !tab.isInMiniWindow {
            if let space = tab.spaceId { openCounts[space, default: 0] += 1 }
        }
        var pinnedCounts: [SpaceID: Int] = [:]
        for item in document.items where item.kind == .pin || item.kind == .splitPair {
            if let space = item.spaceId { pinnedCounts[space, default: 0] += 1 }
        }
        let table = shortcuts
        return document.sortedSpaces.enumerated().map { position, space in
            let open = openCounts[space.id] ?? 0
            var label = space.name
            if space.id == active { label += ", current Space" }
            label += ", \(ArcImportCounts.plural(open, "open tab", "open tabs"))"
            return SpaceDrawerRow(space: space, isActive: space.id == active, openTabCount: open,
                                  pinnedCount: pinnedCounts[space.id] ?? 0,
                                  shortcut: position < 9 ? table.binding(for: CommandCatalog.ID.spaceSwitch(position + 1))?.shortcut : nil,
                                  accessibilityLabel: label)
        }
    }

    /// Reordering by drag in the drawer: puts a Space in front of another, or last with nil.
    func moveSpace(_ id: SpaceID, before other: SpaceID?) throws {
        let ordered = document.sortedSpaces.filter { $0.id != id }
        let index = other.flatMap { target in ordered.firstIndex { $0.id == target } } ?? ordered.count
        try moveSpace(id, toIndex: index)
    }

    // MARK: Deleting a folder

    /// Deletes a folder. By default its contents move up into the place the folder was, in order
    /// (X5 item 10). With `keepingContents` false this is "Delete folder and its items". Either way
    /// it is one action that one Undo restores, and no open tab is closed.
    func deleteFolder(_ id: ItemID, keepingContents: Bool = true) throws {
        try require(.sidebar)
        let folder = try item(id)
        guard folder.kind == .folder, let spaceID = folder.spaceId else {
            throw LifeboatError.invalidMove("Only a folder can be deleted this way.")
        }
        guard keepingContents else {
            try deleteFolderAndItems(id)
            return
        }
        try edit("Delete folder “\(folder.displayTitle)”") { draft in
            let inner = draft.children(of: id, in: spaceID)
            var siblings: [Item] = []
            for sibling in draft.children(of: folder.parentId, in: spaceID) {
                if sibling.id == id { siblings += inner } else { siblings.append(sibling) }
            }
            draft.items.removeAll { $0.id == id }
            for (position, sibling) in siblings.enumerated() {
                guard let index = draft.items.firstIndex(where: { $0.id == sibling.id }) else { continue }
                if draft.items[index].parentId != folder.parentId { draft.items[index].parentId = folder.parentId }
                let order = Double(position + 1)
                if draft.items[index].order != order { draft.items[index].order = order }
            }
        }
        refresh()
    }

    /// "Delete folder and its items": the folder and everything inside it, at every depth, in one
    /// action that one Undo restores. Open tabs of the deleted items stay open as ordinary tabs.
    func deleteFolderAndItems(_ id: ItemID) throws {
        try require(.sidebar)
        let folder = try item(id)
        guard folder.kind == .folder else { throw LifeboatError.invalidMove("Only a folder can be deleted this way.") }
        let doomed = Set(document.subtree(of: id).map(\.id))
        let links = session.allTabs.compactMap { tab -> (tab: TabRef, item: ItemID?)? in
            guard let linked = tab.itemId, doomed.contains(linked) else { return nil }
            return (tab.ref, linked)
        }
        let count = doomed.count - 1
        let title = count == 0 ? "Delete folder “\(folder.displayTitle)”"
            : "Delete folder “\(folder.displayTitle)” and \(ArcImportCounts.plural(count, "item", "items"))"
        let result = try edit(title) { $0.items.removeAll { doomed.contains($0.id) } }
        attachRelink(result.undoID, links)
        refresh()
    }
}
