import BrowserDriverKit
import CoreGraphics
import LifeboatCore

/// What identifies one entry of the sidebar's list.
public enum SidebarRowID: Hashable, Sendable {
    case favorites
    case overflowHeader
    case pinnedHeader
    case pinnedHint
    case item(ItemID)
    case folder(ItemID)
    case divider
    case tab(SidebarTabRow.Source)
    case openHint
    /// The heading of a tab group a paired extension reports (E6 requirement 4).
    case tabGroup(String)
}

/// A tab group of a paired browser, as the Open zone shows it: a labelled, coloured heading
/// over its tabs, which can be folded away (E6 requirement 4).
public struct SidebarTabGroupRow: Identifiable, Equatable, Sendable {
    /// `TabGroup.id`.
    public var id: String
    public var title: String
    /// The browser's own colour name ("blue", "grey", ...).
    public var color: String
    public var isCollapsed: Bool
    /// The group's tabs, in the browser's order.
    public var tabs: [TabRef]
    /// How many of its tabs the Open zone lists.
    public var count: Int = 0

    public init(id: String, title: String, color: String, isCollapsed: Bool, tabs: [TabRef]) {
        self.id = id
        self.title = title
        self.color = color
        self.isCollapsed = isCollapsed
        self.tabs = tabs
    }

    /// What VoiceOver reads.
    public var accessibilityLabel: String {
        let name = title.isEmpty ? "Unnamed tab group" : "Tab group \(title)"
        return "\(name), \(count == 1 ? "1 tab" : "\(count) tabs"), \(isCollapsed ? "collapsed" : "expanded")"
    }
}

/// What one entry of the list is.
public enum SidebarEntryKind: Equatable, Sendable {
    /// The Favorites grid, as one block.
    case favorites
    /// The heading above favorites that did not fit in the grid of twelve.
    case overflowHeader
    case pinnedHeader
    /// The line shown when a Space has nothing pinned.
    case pinnedHint
    case folder(SidebarFolderRow)
    case item(SidebarItemRow)
    /// The divider with Clear between Pinned and Open.
    case divider
    case tab(SidebarTabRow)
    /// The line shown when a Space has no open tabs.
    case openHint
    /// A tab group's heading; its tabs follow, one level in.
    case tabGroup(SidebarTabGroupRow)
}

/// One entry with its exact place in the list.
public struct SidebarEntry: Identifiable, Equatable, Sendable {
    public var id: SidebarRowID
    public var kind: SidebarEntryKind
    /// Distance from the top of the list's content to the top of this entry.
    public var y: CGFloat
    public var height: CGFloat
    /// Folder nesting: 0 at the top level.
    public var depth: Int
    /// The folder the entry is in, for pinned rows.
    public var parent: ItemID?
    /// True for a favorite that did not fit in the grid.
    public var isOverflowFavorite: Bool
    /// True for the row a collapsed folder still shows because its tab is the active one.
    public var isShownThroughCollapsedFolder: Bool

    public var maxY: CGFloat { y + height }
    public var midY: CGFloat { y + height / 2 }

    /// True for rows the keyboard can move to.
    public var isFocusable: Bool {
        switch kind {
        case .folder, .item, .tab, .tabGroup: return true
        default: return false
        }
    }
}

/// The whole sidebar list laid out by arithmetic: every entry's position is known without
/// measuring a single view. That is what lets the sidebar build only the rows near the visible
/// band and still scroll, hit-test and place drops exactly, with any number of tabs.
public struct SidebarLayout: Equatable, Sendable {
    public var entries: [SidebarEntry]
    public var totalHeight: CGFloat
    public var width: CGFloat
    public var metrics: SidebarMetrics
    /// The favorites in the grid, in order.
    public var favorites: [SidebarItemRow]
    public var favoriteColumns: Int
    public var favoriteTileWidth: CGFloat
    /// The rectangle of the Favorites grid, or nil when there is none.
    public var favoritesFrame: CGRect?
    private var indexByID: [SidebarRowID: Int]

    public static let empty = SidebarLayout.build(tree: .empty, width: 260)

    /// Lays out a tree for a sidebar of the given width. `groups` are the tab groups of paired
    /// browsers: an open tab in one is listed under its group's heading, where the group's first
    /// tab would be, and a folded group shows only its tab that is in front.
    public static func build(tree: SidebarTree, width: CGFloat, metrics: SidebarMetrics = .standard,
                             groups: [SidebarTabGroupRow] = []) -> SidebarLayout {
        var entries: [SidebarEntry] = []
        entries.reserveCapacity(tree.open.count + 32)
        var y = metrics.verticalInset
        var favoritesFrame: CGRect?

        func add(_ id: SidebarRowID, _ kind: SidebarEntryKind, height: CGFloat, depth: Int = 0, parent: ItemID? = nil,
                 overflow: Bool = false, through: Bool = false) {
            entries.append(SidebarEntry(id: id, kind: kind, y: y, height: height, depth: depth, parent: parent,
                                        isOverflowFavorite: overflow, isShownThroughCollapsedFolder: through))
            y += height
        }

        let columns = metrics.favoriteColumns(forWidth: width)
        if !tree.favorites.isEmpty {
            let rows = (tree.favorites.count + columns - 1) / columns
            let gridHeight = CGFloat(rows) * metrics.favoriteTileHeight + CGFloat(max(0, rows - 1)) * metrics.favoriteGap
            favoritesFrame = CGRect(x: metrics.horizontalInset, y: y, width: max(0, width - metrics.horizontalInset * 2),
                                    height: gridHeight)
            add(.favorites, .favorites, height: gridHeight + metrics.favoritesBottomMargin)
        }
        if !tree.overflowFavorites.isEmpty {
            add(.overflowHeader, .overflowHeader, height: metrics.sectionHeaderHeight)
            for row in tree.overflowFavorites {
                add(.item(row.id), .item(row), height: metrics.rowPitch, overflow: true)
            }
        }

        add(.pinnedHeader, .pinnedHeader, height: metrics.sectionHeaderHeight)
        if tree.pinned.isEmpty {
            add(.pinnedHint, .pinnedHint, height: metrics.hintHeight)
        }
        func visit(_ nodes: [SidebarNode], parent: ItemID?) {
            for node in nodes {
                switch node {
                case .item(let row):
                    add(.item(row.id), .item(row), height: metrics.rowPitch, depth: row.depth, parent: parent)
                case .folder(let folder):
                    add(.folder(folder.id), .folder(folder), height: metrics.rowPitch, depth: folder.depth, parent: parent)
                    if folder.isCollapsed {
                        // A folded folder still shows the page the user is on inside it.
                        if let active = SidebarLayout.activeItem(in: folder.children) {
                            add(.item(active.id), .item(active), height: metrics.rowPitch, depth: folder.depth + 1,
                                parent: folder.id, through: true)
                        }
                    } else {
                        visit(folder.children, parent: folder.id)
                    }
                }
            }
        }
        visit(tree.pinned, parent: nil)

        add(.divider, .divider, height: metrics.dividerHeight)
        if tree.open.isEmpty {
            add(.openHint, .openHint, height: metrics.hintHeight)
        }
        var groupOfTab: [TabRef: Int] = [:]
        for (index, group) in groups.enumerated() {
            for tab in group.tabs where groupOfTab[tab] == nil { groupOfTab[tab] = index }
        }
        var members: [Int: [SidebarTabRow]] = [:]
        for row in tree.open {
            if let ref = row.tab, let index = groupOfTab[ref] { members[index, default: []].append(row) }
        }
        var placed: Set<Int> = []
        for row in tree.open {
            guard let ref = row.tab, let index = groupOfTab[ref] else {
                add(.tab(row.source), .tab(row), height: metrics.rowPitch)
                continue
            }
            guard placed.insert(index).inserted else { continue }
            var group = groups[index]
            let tabs = members[index] ?? []
            group.count = tabs.count
            add(.tabGroup(group.id), .tabGroup(group), height: metrics.rowPitch)
            for member in tabs where !group.isCollapsed || member.isActive {
                add(.tab(member.source), .tab(member), height: metrics.rowPitch, depth: 1)
            }
        }
        y += metrics.verticalInset

        var indexByID: [SidebarRowID: Int] = [:]
        indexByID.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() { indexByID[entry.id] = index }
        return SidebarLayout(entries: entries, totalHeight: y, width: width, metrics: metrics, favorites: tree.favorites,
                             favoriteColumns: columns, favoriteTileWidth: metrics.favoriteTileWidth(forWidth: width),
                             favoritesFrame: favoritesFrame, indexByID: indexByID)
    }

    private static func activeItem(in nodes: [SidebarNode]) -> SidebarItemRow? {
        for node in nodes {
            switch node {
            case .item(let row): if row.isActive { return row }
            case .folder(let folder): if let found = activeItem(in: folder.children) { return found }
            }
        }
        return nil
    }

    // MARK: Looking things up

    public func index(of id: SidebarRowID) -> Int? { indexByID[id] }

    public func entry(_ id: SidebarRowID) -> SidebarEntry? { indexByID[id].map { entries[$0] } }

    /// The entry whose span holds `y`, found by bisection.
    public func entry(atY y: CGFloat) -> SidebarEntry? {
        guard let index = index(atY: y) else { return nil }
        return entries[index]
    }

    public func index(atY y: CGFloat) -> Int? {
        guard let first = entries.first, let last = entries.last, y >= first.y, y < last.maxY else { return nil }
        var low = 0, high = entries.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if entries[middle].y <= y { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The entries that touch the band from `top` to `bottom`, as a range of indices. This is the
    /// only part of the list the sidebar builds views for.
    public func indices(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        guard !entries.isEmpty, bottom > top else { return 0..<0 }
        // First entry whose bottom edge is below `top`.
        var low = 0, high = entries.count
        while low < high {
            let middle = (low + high) / 2
            if entries[middle].maxY <= top { low = middle + 1 } else { high = middle }
        }
        let start = low
        // First entry whose top edge is at or below `bottom`.
        high = entries.count
        while low < high {
            let middle = (low + high) / 2
            if entries[middle].y < bottom { low = middle + 1 } else { high = middle }
        }
        return start..<max(start, low)
    }

    /// The frame of a favorite tile in the grid.
    public func favoriteFrame(at index: Int) -> CGRect? {
        guard let grid = favoritesFrame, index >= 0 else { return nil }
        let column = index % favoriteColumns
        let row = index / favoriteColumns
        return CGRect(x: grid.minX + CGFloat(column) * (favoriteTileWidth + metrics.favoriteGap),
                      y: grid.minY + CGFloat(row) * (metrics.favoriteTileHeight + metrics.favoriteGap),
                      width: favoriteTileWidth, height: metrics.favoriteTileHeight)
    }

    /// The rows the keyboard moves through, top to bottom: favorites first, then every pinned row
    /// and open tab that is showing.
    public var focusOrder: [SidebarRowID] {
        favorites.map { SidebarRowID.item($0.id) } + entries.filter(\.isFocusable).map(\.id)
    }

    /// Where an entry's content starts from the left, given its folder depth.
    public func leadingInset(for entry: SidebarEntry) -> CGFloat {
        metrics.horizontalInset + CGFloat(entry.depth) * metrics.indent
    }

    public var dividerEntry: SidebarEntry? { entry(.divider) }
    public var pinnedHeaderEntry: SidebarEntry? { entry(.pinnedHeader) }
}
