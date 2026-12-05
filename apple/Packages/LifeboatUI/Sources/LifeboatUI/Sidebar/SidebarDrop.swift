import BrowserDriverKit
import CoreGraphics
import LifeboatCore

/// What is being carried: a favorite or pinned item, a folder, or an open tab.
public enum SidebarDragPayload: Equatable, Sendable {
    case item(ItemID, isFavorite: Bool)
    /// `levels` is how many folder levels the folder brings along: 1 for a folder with no folders inside.
    case folder(ItemID, levels: Int)
    case tab(TabRef)

    public var itemID: ItemID? {
        switch self {
        case .item(let id, _), .folder(let id, _): return id
        case .tab: return nil
        }
    }

    var rowID: SidebarRowID {
        switch self {
        case .item(let id, _): return .item(id)
        case .folder(let id, _): return .folder(id)
        case .tab(let ref): return .tab(.live(ref))
        }
    }
}

/// Where letting go would put what is being carried.
public enum SidebarDropTarget: Equatable, Sendable {
    /// Into the Favorites grid, before the favorite with this id (nil: at the end).
    case favorites(before: ItemID?)
    /// Into the Pinned zone: the top level or a folder, before a row (nil: at the end of that level).
    case pinned(folder: ItemID?, before: ItemID?)
    /// Below the divider: a pinned item becomes an ordinary open tab again.
    case open
}

/// What the sidebar draws while something is carried, so the user sees where it will land.
public enum SidebarDropIndicator: Equatable, Sendable {
    /// A line between two rows, at this height and starting this far from the left.
    case line(y: CGFloat, inset: CGFloat)
    /// The heading of the folder it will go into.
    case folder(ItemID)
    /// A gap in the Favorites grid at this position.
    case favoriteSlot(Int)
    /// The Open zone as a whole.
    case openZone
}

public struct SidebarDropProposal: Equatable, Sendable {
    public var target: SidebarDropTarget
    public var indicator: SidebarDropIndicator
}

/// The rules for dropping, as plain arithmetic over the layout. Nothing here hit-tests a view, so
/// the row being carried can never get in its own way.
///
/// - Over a pinned row: before it in its top half, after it in its bottom half.
/// - Over a folder heading: into the folder. A folder being carried goes before another heading
///   in that heading's top third and into it lower down; a drop that would nest deeper than three
///   levels does nothing.
/// - Over the Favorites grid, or the upper half of the margin under it: into the grid at the
///   nearest position.
/// - At or below the divider: a pinned item is unpinned; an open tab stays where it is.
/// - On its own spot: nothing.
public enum SidebarDropResolver {
    public static let maximumFolderLevels = 3

    public static func proposal(for payload: SidebarDragPayload, at point: CGPoint,
                                in layout: SidebarLayout) -> SidebarDropProposal? {
        // The Favorites grid, with half the margin under it still counting as the grid.
        if let grid = layout.favoritesFrame,
           point.y < grid.maxY + layout.metrics.favoritesBottomMargin / 2 {
            return favoritesProposal(for: payload, at: point, grid: grid, layout: layout)
        }
        guard let entry = layout.entry(atY: point.y) ?? edgeEntry(atY: point.y, in: layout) else { return nil }
        switch entry.kind {
        case .favorites:
            // The lower half of the margin under the grid belongs to what follows.
            return topOfPinned(for: payload, layout: layout)
        case .overflowHeader:
            return nil
        case .pinnedHeader, .pinnedHint:
            return topOfPinned(for: payload, layout: layout)
        case .item(let row):
            if entry.isOverflowFavorite { return nil }
            return aroundRow(id: row.id, entry: entry, payload: payload, point: point, layout: layout)
        case .folder(let folder):
            return onFolder(folder, entry: entry, payload: payload, point: point, layout: layout)
        case .divider, .tab, .openHint, .tabGroup:
            return openProposal(for: payload, entry: entry, point: point, layout: layout)
        }
    }

    /// Above the first entry counts as the first, below the last as the last.
    private static func edgeEntry(atY y: CGFloat, in layout: SidebarLayout) -> SidebarEntry? {
        guard let first = layout.entries.first, let last = layout.entries.last else { return nil }
        return y < first.y ? first : (y >= last.maxY ? last : nil)
    }

    // MARK: Favorites

    private static func favoritesProposal(for payload: SidebarDragPayload, at point: CGPoint, grid: CGRect,
                                          layout: SidebarLayout) -> SidebarDropProposal? {
        let favorites = layout.favorites
        let carried: ItemID?
        switch payload {
        case .folder: return nil
        case .item(let id, let isFavorite):
            carried = id
            if !isFavorite && favorites.count >= 12 { return nil }
        case .tab:
            carried = nil
            if favorites.count >= 12 { return nil }
        }
        let metrics = layout.metrics
        let columnPitch = layout.favoriteTileWidth + metrics.favoriteGap
        let rowPitch = metrics.favoriteTileHeight + metrics.favoriteGap
        let row = max(0, Int((point.y - grid.minY) / rowPitch))
        // The left half of a tile means before it, the right half after it.
        let column = min(layout.favoriteColumns, max(0, Int(((point.x - grid.minX) + columnPitch / 2) / columnPitch)))
        let slot = min(favorites.count, row * layout.favoriteColumns + column)
        let before: ItemID? = slot < favorites.count ? favorites[slot].id : nil
        if let carried, let current = favorites.firstIndex(where: { $0.id == carried }) {
            // Its own spot: just before itself, or just after itself.
            if slot == current || slot == current + 1 { return nil }
        }
        return SidebarDropProposal(target: .favorites(before: before), indicator: .favoriteSlot(slot))
    }

    // MARK: Pinned

    private static func topOfPinned(for payload: SidebarDragPayload, layout: SidebarLayout) -> SidebarDropProposal? {
        let first = firstPinned(in: layout)
        if let first, first.id == payload.rowID { return nil }
        let y = (layout.pinnedHeaderEntry?.maxY ?? 0)
        let before: ItemID? = first.flatMap { entry in
            switch entry.kind {
            case .item(let row): return row.id
            case .folder(let folder): return folder.id
            default: return nil
            }
        }
        return SidebarDropProposal(target: .pinned(folder: nil, before: before),
                                   indicator: .line(y: y, inset: layout.metrics.horizontalInset))
    }

    private static func firstPinned(in layout: SidebarLayout) -> SidebarEntry? {
        layout.entries.first { entry in
            guard !entry.isOverflowFavorite else { return false }
            switch entry.kind {
            case .item, .folder: return true
            default: return false
            }
        }
    }

    private static func aroundRow(id: ItemID, entry: SidebarEntry, payload: SidebarDragPayload, point: CGPoint,
                                  layout: SidebarLayout) -> SidebarDropProposal? {
        // Never the carried row itself, and never the one row a collapsed folder lets through.
        if payload.itemID == id || entry.isShownThroughCollapsedFolder { return nil }
        if case .folder(_, let levels) = payload, entry.depth + levels > maximumFolderLevels { return nil }
        let inset = layout.leadingInset(for: entry)
        if point.y < entry.midY {
            if isJustAfterCarried(entry: entry, payload: payload, layout: layout) { return nil }
            return SidebarDropProposal(target: .pinned(folder: entry.parent, before: id),
                                       indicator: .line(y: entry.y, inset: inset))
        }
        let next = nextSibling(after: entry, in: layout)
        if let next, next.id == payload.rowID { return nil }
        return SidebarDropProposal(target: .pinned(folder: entry.parent, before: next.flatMap(itemID(of:))),
                                   indicator: .line(y: entry.maxY, inset: inset))
    }

    private static func onFolder(_ folder: SidebarFolderRow, entry: SidebarEntry, payload: SidebarDragPayload,
                                 point: CGPoint, layout: SidebarLayout) -> SidebarDropProposal? {
        if payload.itemID == folder.id { return nil }
        switch payload {
        case .folder(let carried, let levels):
            if isDescendant(entry, of: carried, in: layout) { return nil }
            if point.y < entry.y + entry.height / 3 {
                guard entry.depth + levels <= maximumFolderLevels else { return nil }
                if isJustAfterCarried(entry: entry, payload: payload, layout: layout) { return nil }
                return SidebarDropProposal(target: .pinned(folder: entry.parent, before: folder.id),
                                           indicator: .line(y: entry.y, inset: layout.leadingInset(for: entry)))
            }
            guard entry.depth + 1 + levels <= maximumFolderLevels else { return nil }
            return SidebarDropProposal(target: .pinned(folder: folder.id, before: nil), indicator: .folder(folder.id))
        case .item, .tab:
            return SidebarDropProposal(target: .pinned(folder: folder.id, before: nil), indicator: .folder(folder.id))
        }
    }

    /// True when `entry` directly follows the carried row at the same level: "before it" is then
    /// where the carried row already is.
    private static func isJustAfterCarried(entry: SidebarEntry, payload: SidebarDragPayload,
                                           layout: SidebarLayout) -> Bool {
        guard let carried = layout.entry(payload.rowID), carried.parent == entry.parent,
              carried.depth == entry.depth, let next = nextSibling(after: carried, in: layout) else { return false }
        return next.id == entry.id
    }

    /// The next row at the same level inside the same folder, skipping whatever is nested in between.
    static func nextSibling(after entry: SidebarEntry, in layout: SidebarLayout) -> SidebarEntry? {
        guard let index = layout.index(of: entry.id) else { return nil }
        for candidate in layout.entries[(index + 1)...] {
            switch candidate.kind {
            case .item, .folder:
                if candidate.isOverflowFavorite { return nil }
                if candidate.depth < entry.depth { return nil }
                if candidate.depth == entry.depth {
                    return candidate.parent == entry.parent ? candidate : nil
                }
            default:
                return nil
            }
        }
        return nil
    }

    private static func itemID(of entry: SidebarEntry) -> ItemID? {
        switch entry.kind {
        case .item(let row): return row.id
        case .folder(let folder): return folder.id
        default: return nil
        }
    }

    /// True when `entry` sits somewhere inside the folder `ancestor`.
    private static func isDescendant(_ entry: SidebarEntry, of ancestor: ItemID, in layout: SidebarLayout) -> Bool {
        var parent = entry.parent
        var hops = 0
        while let current = parent, hops < 8 {
            if current == ancestor { return true }
            parent = layout.entry(.folder(current))?.parent
            hops += 1
        }
        return false
    }

    // MARK: Open

    private static func openProposal(for payload: SidebarDragPayload, entry: SidebarEntry, point: CGPoint,
                                     layout: SidebarLayout) -> SidebarDropProposal? {
        switch payload {
        case .tab:
            // An open tab over the upper half of the divider is still being pinned, at the end.
            if case .divider = entry.kind, point.y < entry.midY {
                return SidebarDropProposal(target: .pinned(folder: nil, before: nil),
                                           indicator: .line(y: entry.y, inset: layout.metrics.horizontalInset))
            }
            return nil
        case .folder:
            if case .divider = entry.kind, point.y < entry.midY { return endOfPinned(for: payload, layout: layout) }
            return nil
        case .item(_, let isFavorite):
            if case .divider = entry.kind, point.y < entry.midY { return endOfPinned(for: payload, layout: layout) }
            // A favorite is shared by every Space; it is not unpinned by dragging it down.
            return isFavorite ? nil : SidebarDropProposal(target: .open, indicator: .openZone)
        }
    }

    private static func endOfPinned(for payload: SidebarDragPayload, layout: SidebarLayout) -> SidebarDropProposal? {
        guard let divider = layout.dividerEntry else { return nil }
        // Already the last top-level row: nothing to do.
        if let carried = layout.entry(payload.rowID), carried.depth == 0, !carried.isOverflowFavorite,
           nextSibling(after: carried, in: layout) == nil, case .item(_, let isFavorite) = payload, !isFavorite {
            return nil
        }
        return SidebarDropProposal(target: .pinned(folder: nil, before: nil),
                                   indicator: .line(y: divider.y, inset: layout.metrics.horizontalInset))
    }
}

/// The keyboard's version of dragging: every place a row can go, in order from the top of the
/// sidebar to the bottom, so that "move up" and "move down" step through exactly the drops a drag
/// could make.
public enum SidebarMoveStepper {
    /// Every target for the payload in display order, without the ones that would leave it where it is.
    public static func targets(for payload: SidebarDragPayload, in layout: SidebarLayout,
                               tree: SidebarTree) -> [SidebarDropTarget] {
        var result: [SidebarDropTarget] = []
        let carried = payload.itemID

        // Favorites.
        var favoritesAllowed: Bool
        switch payload {
        case .folder: favoritesAllowed = false
        case .item(_, let isFavorite): favoritesAllowed = isFavorite || tree.favorites.count < 12
        case .tab: favoritesAllowed = tree.favorites.count < 12
        }
        if tree.favorites.isEmpty, case .tab = payload { favoritesAllowed = true }
        if favoritesAllowed {
            for favorite in tree.favorites where favorite.id != carried {
                result.append(.favorites(before: favorite.id))
            }
            result.append(.favorites(before: nil))
        }

        // Pinned, level by level in the order the rows are shown.
        let levels: Int
        if case .folder(_, let own) = payload { levels = own } else { levels = 0 }
        func visit(_ nodes: [SidebarNode], folder: ItemID?, depth: Int) {
            for node in nodes where node.id != carried {
                result.append(.pinned(folder: folder, before: node.id))
                if case .folder(let row) = node, !row.isCollapsed,
                   levels == 0 || depth + 1 + levels <= SidebarDropResolver.maximumFolderLevels {
                    visit(row.children, folder: row.id, depth: depth + 1)
                }
            }
            result.append(.pinned(folder: folder, before: nil))
        }
        if levels <= SidebarDropResolver.maximumFolderLevels { visit(tree.pinned, folder: nil, depth: 0) }

        // Open: only a pinned item can go there.
        if case .item(_, let isFavorite) = payload, !isFavorite { result.append(.open) }
        return collapsed(result, tree: tree, carried: carried)
    }

    /// Where the payload is now, as one of `targets`. Nil for an open tab, which sits below them all.
    public static func current(of payload: SidebarDragPayload, tree: SidebarTree) -> SidebarDropTarget? {
        guard let id = payload.itemID else { return nil }
        if let index = tree.favorites.firstIndex(where: { $0.id == id }) {
            return .favorites(before: index + 1 < tree.favorites.count ? tree.favorites[index + 1].id : nil)
        }
        func find(_ nodes: [SidebarNode], folder: ItemID?) -> SidebarDropTarget? {
            for (index, node) in nodes.enumerated() {
                if node.id == id {
                    return .pinned(folder: folder, before: index + 1 < nodes.count ? nodes[index + 1].id : nil)
                }
                if case .folder(let row) = node, let found = find(row.children, folder: row.id) { return found }
            }
            return nil
        }
        return find(tree.pinned, folder: nil)
    }

    /// The target one step up (`offset` -1) or down (+1) from where the payload is. Nil at the ends.
    public static func step(_ payload: SidebarDragPayload, by offset: Int, in layout: SidebarLayout,
                            tree: SidebarTree) -> SidebarDropTarget? {
        let all = targets(for: payload, in: layout, tree: tree)
        guard !all.isEmpty else { return nil }
        guard let here = current(of: payload, tree: tree), let index = all.firstIndex(of: here) else {
            // An open tab: up pins it at the end of the Pinned zone; down does nothing.
            if case .tab = payload, offset < 0 { return .pinned(folder: nil, before: nil) }
            return nil
        }
        let next = index + offset
        return all.indices.contains(next) ? all[next] : nil
    }

    /// Two neighbouring targets can mean the same place once the carried row is taken out (the end
    /// of a level whose last row is the carried one). Keep one of each.
    private static func collapsed(_ targets: [SidebarDropTarget], tree: SidebarTree, carried: ItemID?) -> [SidebarDropTarget] {
        var result: [SidebarDropTarget] = []
        for target in targets where result.last != target { result.append(target) }
        return result
    }
}

public extension SidebarFolderRow {
    /// How many folder levels this folder brings along when it is moved: 1 with no folders inside.
    var levels: Int {
        1 + (children.compactMap { node -> Int? in
            if case .folder(let child) = node { return child.levels }
            return nil
        }.max() ?? 0)
    }
}
