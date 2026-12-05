import BrowserDriverKit
import Foundation

/// How far a pinned item's tab is from the address it was pinned at.
public enum AddressDrift: String, Sendable {
    /// The tab shows the pinned address (or the item is closed).
    case none
    /// Another page of the same site.
    case sameSite
    /// Another site altogether.
    case otherSite
}

/// A favorite, a pinned tab or a pinned split pair, ready to draw.
public struct SidebarItemRow: Identifiable, Equatable, Sendable {
    public var id: ItemID
    public var kind: ItemKind
    /// The custom name if there is one, else the page title last seen.
    public var title: String
    public var hasCustomTitle: Bool
    public var url: String
    public var secondUrl: String?
    public var secondTitle: String?
    /// Emoji or `symbol:` name that replaces the site icon.
    public var icon: String?
    /// The item's one tab, when it is open.
    public var tab: TabRef?
    public var isOpen: Bool { tab != nil }
    /// True when the item's tab is the one the user is looking at.
    public var isActive: Bool
    public var isLoading: Bool
    public var drift: AddressDrift
    /// Show the control that returns the tab to the pinned address.
    public var canReturnToPinnedAddress: Bool { drift != .none }
    /// The title of the page the tab shows now, when it has moved away.
    public var currentTitle: String?
    /// 0 at the top level, 1 inside a folder, and so on.
    public var depth: Int
    /// What VoiceOver reads for the row.
    public var accessibilityLabel: String
}

public struct SidebarFolderRow: Identifiable, Equatable, Sendable {
    public var id: ItemID
    public var title: String
    public var icon: String?
    public var isCollapsed: Bool
    /// 0 for a top-level folder.
    public var depth: Int
    /// True when a folder may still be created or dropped inside this one.
    public var canContainFolders: Bool
    public var children: [SidebarNode]
    /// How many pinned items are inside, at any depth.
    public var itemCount: Int
    public var accessibilityLabel: String
    /// The item inside the folder, at any depth, whose tab the user is looking at. A collapsed
    /// folder still shows this one row, so the current tab never disappears from the sidebar
    /// (build document X5 item 9).
    public var activeItem: SidebarItemRow?

    /// The rows drawn under the folder's own row: all of them when it is expanded, and only the
    /// active item, if there is one, when it is collapsed.
    public var visibleChildren: [SidebarNode] {
        if !isCollapsed { return children }
        guard var active = activeItem else { return [] }
        active.depth = depth + 1
        return [.item(active)]
    }
}

public enum SidebarNode: Identifiable, Equatable, Sendable {
    case item(SidebarItemRow)
    case folder(SidebarFolderRow)

    public var id: ItemID {
        switch self {
        case .item(let row): return row.id
        case .folder(let row): return row.id
        }
    }
}

/// An unpinned tab in the Open zone.
public struct SidebarTabRow: Identifiable, Equatable, Sendable {
    public enum Source: Hashable, Sendable {
        case live(TabRef)
        /// A tab waiting to be reopened since its browser quit.
        case parked(String)
    }

    public var source: Source
    public var id: Source { source }
    public var title: String
    public var hasCustomTitle: Bool
    public var url: String
    public var browser: BrowserID
    public var isActive: Bool
    public var isLoading: Bool
    /// True for a tab that is waiting to be reopened.
    public var isParked: Bool
    public var lastViewed: Date
    public var accessibilityLabel: String

    public var tab: TabRef? {
        if case .live(let ref) = source { return ref }
        return nil
    }
}

/// The three zones of the sidebar for one Space, ready to render (F4 requirement 1).
public struct SidebarTree: Equatable, Sendable {
    public var spaceID: SpaceID?
    /// The Favorites grid: shared by all Spaces, at most twelve.
    public var favorites: [SidebarItemRow]
    /// Favorites beyond the twelfth (possible after a Merge). Shown apart, never lost.
    public var overflowFavorites: [SidebarItemRow]
    /// The Pinned zone of the Space, with folders nested.
    public var pinned: [SidebarNode]
    /// The Open zone: the Space's unpinned tabs.
    public var open: [SidebarTabRow]
    /// The tab the user is looking at in this Space.
    public var activeTab: TabRef?
    /// True when Clear would close something: an open tab other than the active one.
    public var canClear: Bool

    public static let empty = SidebarTree(spaceID: nil, favorites: [], overflowFavorites: [], pinned: [], open: [],
                                          activeTab: nil, canClear: false)

    /// Every pinned row in display order, folders included, for keyboard navigation.
    public var flattenedPinned: [SidebarNode] {
        var result: [SidebarNode] = []
        func visit(_ nodes: [SidebarNode]) {
            for node in nodes {
                result.append(node)
                if case .folder(let folder) = node { visit(folder.visibleChildren) }
            }
        }
        visit(pinned)
        return result
    }
}

/// Builds the sidebar tree. Pure and fast: one pass over the items and one over the tabs, so it
/// stays well under 100 ms with 500 open tabs (constitution principle 11).
public enum SidebarBuilder {
    public static func build(space spaceID: SpaceID?, document: LifeboatDocument, tabs: [LiveTab],
                             parked: [ParkedTab] = [], activeTab: TabRef? = nil, now: Date = Date()) -> SidebarTree {
        var tabByItem: [ItemID: LiveTab] = [:]
        var openTabs: [LiveTab] = []
        for tab in tabs where !tab.isInMiniWindow {
            if let item = tab.itemId {
                tabByItem[item] = tab
            } else if let spaceID, tab.spaceId == spaceID {
                openTabs.append(tab)
            }
        }

        var favorites: [Item] = []
        var childrenByParent: [ItemID?: [Item]] = [:]
        for item in document.items {
            if item.kind == .favorite {
                favorites.append(item)
            } else if let spaceID, item.spaceId == spaceID {
                childrenByParent[item.parentId, default: []].append(item)
            }
        }
        favorites.sort(by: LifeboatDocument.byOrder)
        for key in childrenByParent.keys { childrenByParent[key]?.sort(by: LifeboatDocument.byOrder) }

        func row(_ item: Item, depth: Int) -> SidebarItemRow {
            let tab = tabByItem[item.id]
            var drift = AddressDrift.none
            if let tab, let pinned = item.url, !tab.url.isEmpty,
               AddressNormalizer.normalize(tab.url) != AddressNormalizer.normalize(pinned) {
                drift = AddressNormalizer.site(of: tab.url) == AddressNormalizer.site(of: pinned) ? .sameSite : .otherSite
            }
            let isActive = tab != nil && tab?.ref == activeTab
            let title = item.displayTitle
            var label = title
            if item.kind == .splitPair, let second = item.secondTitle ?? item.secondUrl { label += " and \(second)" }
            label += tab == nil ? ", closed" : (isActive ? ", current tab" : ", open")
            if drift != .none { label += ", moved away from its pinned address" }
            return SidebarItemRow(
                id: item.id, kind: item.kind, title: title, hasCustomTitle: !(item.customTitle ?? "").isEmpty,
                url: item.url ?? "", secondUrl: item.secondUrl, secondTitle: item.secondTitle, icon: item.icon,
                tab: tab?.ref, isActive: isActive, isLoading: tab?.isLoading ?? false, drift: drift,
                currentTitle: drift == .none ? nil : tab?.title, depth: depth, accessibilityLabel: label)
        }

        var visited: Set<ItemID> = []
        func nodes(under parent: ItemID?, depth: Int) -> [SidebarNode] {
            var result: [SidebarNode] = []
            for item in childrenByParent[parent] ?? [] where visited.insert(item.id).inserted {
                if item.kind == .folder {
                    let children = nodes(under: item.id, depth: depth + 1)
                    let count = children.reduce(0) { total, node in
                        switch node {
                        case .item: return total + 1
                        case .folder(let inner): return total + inner.itemCount
                        }
                    }
                    var active: SidebarItemRow?
                    for node in children where active == nil {
                        switch node {
                        case .item(let row): if row.isActive { active = row }
                        case .folder(let inner): active = inner.activeItem
                        }
                    }
                    let name = item.displayTitle
                    var label = "\(name), folder, \(count) \(count == 1 ? "item" : "items"), \(item.isCollapsed ? "collapsed" : "expanded")"
                    if item.isCollapsed, let active { label += ", holds the current tab, \(active.title)" }
                    result.append(.folder(SidebarFolderRow(
                        id: item.id, title: name, icon: item.icon, isCollapsed: item.isCollapsed, depth: depth,
                        canContainFolders: depth + 1 < LifeboatDocument.maximumFolderDepth, children: children,
                        itemCount: count, accessibilityLabel: label, activeItem: active)))
                } else {
                    result.append(.item(row(item, depth: depth)))
                }
            }
            return result
        }
        var pinned = nodes(under: nil, depth: 0)
        // An item whose folder is missing is shown at the top level rather than hidden.
        if spaceID != nil {
            for (parent, items) in childrenByParent where parent != nil {
                for item in items where !visited.contains(item.id) {
                    visited.insert(item.id)
                    if item.kind == .folder {
                        pinned.append(contentsOf: nodes(under: item.id, depth: 0))
                    } else {
                        pinned.append(.item(row(item, depth: 0)))
                    }
                }
            }
        }

        openTabs.sort(by: BrowserSession.inWindowOrder)
        var open = openTabs.map { tab -> SidebarTabRow in
            let isActive = tab.ref == activeTab
            let title = tab.displayTitle
            return SidebarTabRow(source: .live(tab.ref), title: title, hasCustomTitle: !(tab.customTitle ?? "").isEmpty,
                                 url: tab.url, browser: tab.browser, isActive: isActive, isLoading: tab.isLoading,
                                 isParked: false, lastViewed: tab.isActive ? now : tab.lastViewed,
                                 accessibilityLabel: title + (isActive ? ", current tab" : ", open tab"))
        }
        if let spaceID {
            for tab in parked where tab.spaceId == spaceID && tab.reason == .browserQuit && tab.itemId == nil {
                let title = tab.displayTitle
                open.append(SidebarTabRow(source: .parked(tab.id), title: title,
                                          hasCustomTitle: !(tab.customTitle ?? "").isEmpty, url: tab.url,
                                          browser: tab.browser, isActive: false, isLoading: false, isParked: true,
                                          lastViewed: tab.lastViewed, accessibilityLabel: "\(title), closed with its browser"))
            }
        }

        let favoriteRows = favorites.map { row($0, depth: 0) }
        let limit = LifeboatDocument.maximumFavorites
        return SidebarTree(
            spaceID: spaceID, favorites: Array(favoriteRows.prefix(limit)), overflowFavorites: Array(favoriteRows.dropFirst(limit)),
            pinned: pinned, open: open, activeTab: activeTab,
            canClear: open.contains { !$0.isActive })
    }
}

/// Where a docked sidebar sits beside its browser window (F4 requirement 10). Pure geometry, so
/// the window code only has to apply the frame it is given.
public enum SidebarDocking {
    public static let defaultWidth: Double = 260
    public static let minimumWidth: Double = 180
    public static let maximumWidth: Double = 480

    public static func clampedWidth(_ width: Double) -> Double {
        min(maximumWidth, max(minimumWidth, width))
    }

    /// The sidebar's frame for a browser window's frame, in the same coordinates. Nil for a
    /// floating sidebar, which keeps whatever frame the user gave it.
    public static func frame(beside window: WindowFrame, mode: SidebarMode, width: Double) -> WindowFrame? {
        let width = clampedWidth(width)
        switch mode {
        case .floating: return nil
        case .dockedLeft: return WindowFrame(x: window.x - width, y: window.y, width: width, height: window.height)
        case .dockedRight: return WindowFrame(x: window.x + window.width, y: window.y, width: width, height: window.height)
        }
    }
}
