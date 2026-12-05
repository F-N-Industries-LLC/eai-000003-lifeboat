import BrowserDriverKit
import Foundation

// Sidebar operations (F4): opening and focusing items, pinning and unpinning, folders, renaming,
// reordering and Clear.

public extension LifeboatModel {
    // MARK: Clicking

    /// A click on a favorite or pinned item: opens it if it is closed, or jumps to its tab if it is
    /// open. An item never has two tabs.
    func activateItem(_ id: ItemID) async throws {
        try require(.sidebar)
        defer { refresh() }
        let item = try item(id)
        guard item.kind != .folder else {
            try setFolderCollapsed(id, !item.isCollapsed)
            return
        }
        if let tab = session.tab(linkedTo: id) {
            do {
                try await session.focus(tab.ref)
                return
            } catch LifeboatError.browser(_, .tabNotFound) {
                // The tab went away a moment ago. Fall through and open it again.
            }
        }
        guard let address = item.url, let url = URL(string: address) else { throw LifeboatError.invalidAddress(item.url ?? "") }
        guard let spaceID = item.spaceId ?? session.activeSpaceID else { throw LifeboatError.spaceNotFound }
        try await session.open(url, in: spaceID, linkedTo: id, activate: true)
        // Without the extension there is no Split View to drive, so the second page of a split
        // pair opens as an ordinary tab beside the first.
        if item.kind == .splitPair, let second = item.secondUrl.flatMap(URL.init(string:)) {
            try await session.open(second, in: spaceID, activate: false)
        }
    }

    /// A click on an open tab: the browser switches to it.
    func activateTab(_ ref: TabRef) async throws {
        defer { refresh() }
        try await session.focus(ref)
    }

    /// A click on a row of the Open zone, live or waiting.
    func activateOpenRow(_ row: SidebarTabRow) async throws {
        defer { refresh() }
        switch row.source {
        case .live(let ref): try await session.focus(ref)
        case .parked(let id): try await session.reopenParkedTab(id)
        }
    }

    /// The return control of a pinned item whose tab has moved away: the tab loads the pinned address.
    func returnToPinnedAddress(_ id: ItemID) async throws {
        defer { refresh() }
        let item = try item(id)
        guard let tab = session.tab(linkedTo: id) else { throw LifeboatError.tabNotFound }
        guard let address = item.url, let url = URL(string: address) else { throw LifeboatError.invalidAddress(item.url ?? "") }
        try await session.navigate(tab.ref, to: url)
    }

    // MARK: Closing

    /// Closes a tab from the sidebar. An unpinned tab is written to the archive first; the tab of a
    /// favorite or pinned item is simply closed, and the item stays, shown as closed. An item's tab
    /// that has moved away from the item's address is archived like any other tab, so that address
    /// is not lost.
    func closeTab(_ ref: TabRef) async throws {
        defer { refresh() }
        guard let tab = session.tab(ref) else { throw LifeboatError.tabNotFound }
        let closed = try await session.close([ref], archiving: session.restsOnItem(tab) ? nil : .manual)
        registerReopen("Close “\(tab.displayTitle)”", closed)
    }

    /// Closes the tab of a favorite or pinned item. The item stays.
    func closeItemTab(_ id: ItemID) async throws {
        guard let tab = session.tab(linkedTo: id) else { return }
        try await closeTab(tab.ref)
    }

    /// Clear: archives and closes every open tab in the Space except the active one. Pinned items
    /// and favorites are never touched. Returns how many tabs were closed.
    @discardableResult
    func clearOpenTabs(in space: SpaceID? = nil) async throws -> Int {
        try require(.sidebar)
        defer { refresh() }
        guard let spaceID = space ?? session.activeSpaceID else { throw LifeboatError.spaceNotFound }
        let active = session.activeTab(in: spaceID)?.ref
        let doomed = session.openTabs(in: spaceID).filter { $0.ref != active }
        let waiting = session.parkedTabs(in: spaceID)
        guard !doomed.isEmpty || !waiting.isEmpty else { return 0 }
        let closed = doomed.isEmpty ? [] : try await session.close(doomed.map(\.ref), archiving: .clear)
        let waitingEntries = try await session.archiveParkedTabs(waiting.map(\.id), reason: .clear)
        diagnostics.record(.tabsCleared, DiagnosticField(.count, .count(closed.count + waiting.count)))
        let session = self.session
        let archive = self.archive
        registerBrowserUndo("Clear") { [weak self] in
            await session.reopen(closed)
            session.restoreParkedTabs(waiting)
            try? await archive.remove(ids: waitingEntries.map(\.id))
            self?.refresh()
        }
        return closed.count + waiting.count
    }

    internal func registerReopen(_ title: String, _ closed: [ClosedTab]) {
        guard !closed.isEmpty else { return }
        let session = self.session
        registerBrowserUndo(title) { [weak self] in
            await session.reopen(closed)
            self?.refresh()
        }
    }

    // MARK: Pinning

    /// Pins an open tab (dragging it above the divider). The tab becomes the one tab of the new
    /// pinned item, so Clear no longer removes it.
    /// - Parameters:
    ///   - folder: the folder to file it into, or nil for the top level.
    ///   - before: the sibling it goes in front of, or nil for the end.
    @discardableResult
    func pinTab(_ ref: TabRef, inFolder folder: ItemID? = nil, before: ItemID? = nil) throws -> Item {
        try require(.sidebar)
        guard let tab = session.tab(ref) else { throw LifeboatError.tabNotFound }
        guard tab.itemId == nil else { return try item(tab.itemId ?? "") }
        guard !tab.url.isEmpty else { throw LifeboatError.invalidAddress(tab.url) }
        guard let spaceID = tab.spaceId ?? session.activeSpaceID else { throw LifeboatError.spaceNotFound }
        if let folder { try checkFolder(folder, in: spaceID) }
        var pin = Item(spaceId: spaceID, parentId: folder, kind: .pin, title: tab.title.isEmpty ? tab.url : tab.title,
                       customTitle: tab.customTitle, url: tab.url, order: 0)
        let result = try edit("Pin “\(tab.displayTitle)”") { draft in
            pin.order = Self.order(before: before, among: draft.children(of: folder, in: spaceID), in: &draft)
            draft.items.append(pin)
        }
        session.link(ref, to: pin.id)
        attachRelink(result.undoID, [(ref, nil)])
        refresh()
        return document.item(pin.id) ?? pin
    }

    /// Unpins an item (dragging it below the divider). The item is removed; if its tab is open it
    /// becomes an ordinary open tab.
    func unpinItem(_ id: ItemID) throws {
        try require(.sidebar)
        let item = try item(id)
        guard item.kind != .folder else { throw LifeboatError.invalidMove("A folder cannot be unpinned. Delete it instead.") }
        let tab = session.tab(linkedTo: id)
        let result = try edit("Unpin “\(item.displayTitle)”") { $0.items.removeAll { $0.id == id } }
        if let tab {
            // What the user called the item stays on the tab.
            if let name = item.customTitle, tab.customTitle == nil { session.rename(tab.ref, to: name) }
            attachRelink(result.undoID, [(tab.ref, id)])
        }
        refresh()
    }

    /// Adds an open tab to Favorites. The grid holds twelve.
    @discardableResult
    func addFavorite(fromTab ref: TabRef, before: ItemID? = nil) throws -> Item {
        try require(.sidebar)
        guard let tab = session.tab(ref) else { throw LifeboatError.tabNotFound }
        let previous = tab.itemId
        let session = self.session
        return try makeFavorite(title: tab.title.isEmpty ? tab.url : tab.title, customTitle: tab.customTitle,
                                url: tab.url, before: before, alsoRemoving: previous) { id, undoID in
            session.link(ref, to: id)
            self.attachRelink(undoID, [(ref, previous)])
        }
    }

    /// Adds an address to Favorites.
    @discardableResult
    func addFavorite(url: String, title: String? = nil) throws -> Item {
        try require(.sidebar)
        return try makeFavorite(title: title ?? url, customTitle: nil, url: url, before: nil, alsoRemoving: nil) { _, _ in }
    }

    private func makeFavorite(title: String, customTitle: String?, url: String, before: ItemID?, alsoRemoving: ItemID?,
                              then link: (ItemID, UUID?) -> Void) throws -> Item {
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { throw LifeboatError.invalidAddress(url) }
        var favorite = Item(spaceId: nil, kind: .favorite, title: title, customTitle: customTitle, url: address, order: 0)
        let result = try edit("Add “\(customTitle ?? title)” to Favorites") { draft in
            guard draft.favorites.count < LifeboatDocument.maximumFavorites else { throw LifeboatError.favoritesFull }
            if let alsoRemoving { draft.items.removeAll { $0.id == alsoRemoving } }
            favorite.order = Self.order(before: before, among: draft.favorites, in: &draft)
            draft.items.append(favorite)
        }
        link(favorite.id, result.undoID)
        refresh()
        return document.item(favorite.id) ?? favorite
    }

    /// After undo puts the document back, the tabs are linked as they were before.
    internal func attachRelink(_ undoID: UUID?, _ links: [(tab: TabRef, item: ItemID?)]) {
        guard let undoID else { return }
        let session = self.session
        store.undoStack.attach(to: undoID) { [weak self] in
            for link in links { session.link(link.tab, to: link.item) }
            self?.refresh()
        }
    }

    // MARK: Moving and reordering

    /// Drag and drop inside the sidebar: reorders an item, files it into a folder, nests a folder,
    /// or moves it between Favorites and a Space's Pinned zone.
    /// - Parameters:
    ///   - zone: where the item lands.
    ///   - before: the sibling it goes in front of, or nil for the end.
    func moveItem(_ id: ItemID, to zone: SidebarDropZone, before: ItemID? = nil) throws {
        try require(.sidebar)
        let moving = try item(id)
        guard before != id else { return }
        let linkedTab = session.tab(linkedTo: id)
        let result = try edit("Move “\(moving.displayTitle)”") { draft in
            guard let index = draft.items.firstIndex(where: { $0.id == id }) else { throw LifeboatError.itemNotFound }
            switch zone {
            case .favorites:
                guard moving.kind != .folder else { throw LifeboatError.invalidMove("A folder cannot be a favorite.") }
                if moving.kind != .favorite, draft.favorites.count >= LifeboatDocument.maximumFavorites {
                    throw LifeboatError.favoritesFull
                }
                let siblings = draft.favorites.filter { $0.id != id }
                draft.items[index].kind = .favorite
                draft.items[index].spaceId = nil
                draft.items[index].parentId = nil
                draft.items[index].order = Self.order(before: before, among: siblings, in: &draft)
            case .pinned(let spaceID, let folder):
                guard draft.space(spaceID) != nil else { throw LifeboatError.spaceNotFound }
                if let folder {
                    guard let target = draft.item(folder), target.kind == .folder, target.spaceId == spaceID else {
                        throw LifeboatError.invalidMove("That folder is not in this Space.")
                    }
                }
                if moving.kind == .folder {
                    if let folder, draft.subtree(of: id).contains(where: { $0.id == folder }) {
                        throw LifeboatError.invalidMove("A folder cannot be moved into itself.")
                    }
                    guard draft.depth(ofFolder: folder) + draft.height(ofFolder: id) <= LifeboatDocument.maximumFolderDepth else {
                        throw LifeboatError.folderTooDeep
                    }
                    // A folder takes everything inside it along to the other Space.
                    for inner in draft.subtree(of: id) {
                        if let innerIndex = draft.items.firstIndex(where: { $0.id == inner.id }) {
                            draft.items[innerIndex].spaceId = spaceID
                        }
                    }
                } else if moving.kind == .favorite {
                    draft.items[index].kind = .pin
                }
                let siblings = draft.children(of: folder, in: spaceID).filter { $0.id != id }
                draft.items[index].spaceId = spaceID
                draft.items[index].parentId = folder
                draft.items[index].order = Self.order(before: before, among: siblings, in: &draft)
            }
        }
        // A pinned item that moved to another Space takes its open tab along, when that Space uses the same browser.
        if let linkedTab, case .pinned(let spaceID, _) = zone, let previous = linkedTab.spaceId, previous != spaceID,
           document.space(spaceID)?.homeBrowser == linkedTab.browser {
            session.assign(linkedTab.ref, to: spaceID)
            if let undoID = result.undoID {
                let session = self.session
                store.undoStack.attach(to: undoID) { [weak self] in
                    session.assign(linkedTab.ref, to: previous)
                    self?.refresh()
                }
            }
        }
        refresh()
    }

    /// Pins an address that is not open: the item appears closed until it is clicked.
    @discardableResult
    func addPinnedItem(url: String, title: String? = nil, inSpace space: SpaceID? = nil, folder: ItemID? = nil,
                       before: ItemID? = nil) throws -> Item {
        try require(.sidebar)
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AddressNormalizer.isWebAddress(address), URL(string: address) != nil else { throw LifeboatError.invalidAddress(url) }
        guard let spaceID = space ?? document.item(folder)?.spaceId ?? session.activeSpaceID else { throw LifeboatError.spaceNotFound }
        _ = try self.space(spaceID)
        if let folder { try checkFolder(folder, in: spaceID) }
        var pin = Item(spaceId: spaceID, parentId: folder, kind: .pin, title: title ?? address, url: address, order: 0)
        try edit("Pin “\(title ?? address)”") { draft in
            pin.order = Self.order(before: before, among: draft.children(of: folder, in: spaceID), in: &draft)
            draft.items.append(pin)
        }
        refresh()
        return document.item(pin.id) ?? pin
    }

    // MARK: Folders

    /// Creates a folder in a Space's Pinned zone. Folders nest three levels deep at most.
    @discardableResult
    func createFolder(named name: String, in parent: ItemID? = nil, space: SpaceID? = nil, before: ItemID? = nil) throws -> Item {
        try require(.sidebar)
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw LifeboatError.emptyName }
        guard let spaceID = space ?? document.item(parent)?.spaceId ?? session.activeSpaceID else { throw LifeboatError.spaceNotFound }
        _ = try self.space(spaceID)
        if let parent { try checkFolder(parent, in: spaceID) }
        guard document.depth(ofFolder: parent) < LifeboatDocument.maximumFolderDepth else { throw LifeboatError.folderTooDeep }
        var folder = Item(spaceId: spaceID, parentId: parent, kind: .folder, title: title, collapsed: false, order: 0)
        try edit("Create folder “\(title)”") { draft in
            folder.order = Self.order(before: before, among: draft.children(of: parent, in: spaceID), in: &draft)
            draft.items.append(folder)
        }
        refresh()
        return document.item(folder.id) ?? folder
    }

    /// Collapses or expands a folder.
    func setFolderCollapsed(_ id: ItemID, _ collapsed: Bool) throws {
        let folder = try item(id)
        guard folder.kind == .folder else { throw LifeboatError.invalidMove("Only a folder can be collapsed.") }
        try edit(collapsed ? "Collapse folder" : "Expand folder", options: .notUndoable) { draft in
            if let index = draft.items.firstIndex(where: { $0.id == id }) { draft.items[index].collapsed = collapsed }
        }
        refresh()
    }

    func toggleFolder(_ id: ItemID) throws {
        try setFolderCollapsed(id, !(try item(id)).isCollapsed)
    }

    internal func checkFolder(_ id: ItemID, in space: SpaceID) throws {
        guard let folder = document.item(id), folder.kind == .folder, folder.spaceId == space else {
            throw LifeboatError.invalidMove("That folder is not in this Space.")
        }
    }

    // MARK: Renaming and deleting

    /// Renames any item. For a favorite or pinned item the name is a custom name that survives page
    /// title changes; nil or an empty name removes it. A folder's name is its title and cannot be empty.
    func renameItem(_ id: ItemID, to name: String?) throws {
        try require(.sidebar)
        let item = try item(id)
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if item.kind == .folder, trimmed.isEmpty { throw LifeboatError.emptyName }
        try edit("Rename “\(item.displayTitle)”") { draft in
            guard let index = draft.items.firstIndex(where: { $0.id == id }) else { throw LifeboatError.itemNotFound }
            if item.kind == .folder {
                draft.items[index].title = trimmed
            } else {
                draft.items[index].customTitle = trimmed.isEmpty ? nil : trimmed
            }
        }
        refresh()
    }

    /// Renames an open tab that is not pinned. The name survives page title changes for as long as the tab is open.
    func renameTab(_ ref: TabRef, to name: String?) throws {
        guard let tab = session.tab(ref) else { throw LifeboatError.tabNotFound }
        if let itemID = tab.itemId {
            try renameItem(itemID, to: name)
        } else {
            session.rename(ref, to: name)
            refresh()
        }
    }

    /// Gives an item an emoji or `symbol:` icon in place of the site icon, or removes it with nil.
    func setItemIcon(_ id: ItemID, to icon: String?) throws {
        let item = try item(id)
        try edit("Change icon of “\(item.displayTitle)”") { draft in
            if let index = draft.items.firstIndex(where: { $0.id == id }) { draft.items[index].icon = self.normalizedIcon(icon) }
        }
        refresh()
    }

    /// Deletes a favorite or a pinned item. Its open tab stays open as an ordinary tab. Deleting a
    /// folder removes the folder alone: its contents move up into its place (build document X5
    /// item 10); `deleteFolderAndItems` is the other choice. Can be undone.
    func deleteItem(_ id: ItemID) throws {
        try require(.sidebar)
        let item = try item(id)
        if item.kind == .folder {
            try deleteFolder(id, keepingContents: true)
            return
        }
        let doomed = Set(document.subtree(of: id).map(\.id))
        let links = session.allTabs.compactMap { tab -> (tab: TabRef, item: ItemID?)? in
            guard let linked = tab.itemId, doomed.contains(linked) else { return nil }
            return (tab.ref, linked)
        }
        let result = try edit("Delete “\(item.displayTitle)”") { $0.items.removeAll { doomed.contains($0.id) } }
        attachRelink(result.undoID, links)
        refresh()
    }

    // MARK: Order arithmetic

    /// The order value that puts a new sibling in front of `before`, or at the end. Renumbers the
    /// siblings first when there is no room left between two of them.
    internal static func order(before: ItemID?, among siblings: [Item], in draft: inout LifeboatDocument) -> Double {
        var sorted = siblings.sorted(by: LifeboatDocument.byOrder)
        guard let before, let position = sorted.firstIndex(where: { $0.id == before }) else {
            return (sorted.last?.order ?? 0) + 1
        }
        if position > 0, sorted[position].order - sorted[position - 1].order < 1e-6 {
            for (offset, sibling) in sorted.enumerated() {
                if let index = draft.items.firstIndex(where: { $0.id == sibling.id }) {
                    draft.items[index].order = Double(offset + 1)
                    sorted[offset].order = Double(offset + 1)
                }
            }
        }
        let upper = sorted[position].order
        return position == 0 ? upper - 1 : (sorted[position - 1].order + upper) / 2
    }
}

/// Where a dragged item is dropped.
public enum SidebarDropZone: Hashable, Sendable {
    /// The Favorites grid.
    case favorites
    /// The Pinned zone of a Space: its top level, or inside a folder.
    case pinned(space: SpaceID, folder: ItemID?)
}
