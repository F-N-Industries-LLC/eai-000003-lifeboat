import AppKit
import BrowserDriverKit
import LifeboatCore
import Observation
import SwiftUI

/// The part of the list that is on screen, in steps. The rows view reads only this, so scrolling
/// re-evaluates that one view, and only when the band crosses a step.
@MainActor
@Observable
public final class SidebarBand {
    /// The band's edges in the list's own coordinates, already widened by the overscan.
    public private(set) var top: CGFloat = 0
    public private(set) var bottom: CGFloat = 1200

    /// The band moves in steps of this many points.
    public static let step: CGFloat = 160
    /// How far beyond the visible part rows are kept built, so a quick scroll shows no gap.
    public static let overscan: CGFloat = 320

    /// How far the content has scrolled up, and how tall the visible part is, as last reported.
    @ObservationIgnored public private(set) var offset: CGFloat = 0
    @ObservationIgnored public private(set) var viewportHeight: CGFloat = 560

    public init() {}

    /// Called as the list scrolls. `offset` is how far the content has scrolled up.
    public func update(offset: CGFloat) {
        self.offset = offset
        recompute()
    }

    public func update(viewportHeight: CGFloat) {
        self.viewportHeight = viewportHeight
        recompute()
    }

    private func recompute() {
        let newTop = max(0, ((offset - Self.overscan) / Self.step).rounded(.down) * Self.step)
        let newBottom = ((offset + max(viewportHeight, 1) + Self.overscan) / Self.step).rounded(.up) * Self.step
        if newTop != top { top = newTop }
        if newBottom != bottom { bottom = newBottom }
    }
}

/// Everything the sidebar's views need beyond the model: which row has the keyboard, which is
/// being renamed, what is being dragged and where it would land. The views hold no logic; they
/// read this and call it, and it calls the model.
@MainActor
@Observable
public final class SidebarViewState {
    public struct Renaming: Equatable, Sendable {
        public var id: SidebarRowID
        public var text: String
    }

    public struct Drag: Equatable, Sendable {
        public var payload: SidebarDragPayload
        public var rowID: SidebarRowID
        public var title: String
        public var url: String
        public var icon: String?
        /// Where the pointer is, in the list's coordinates.
        public var location: CGPoint
        public var proposal: SidebarDropProposal?
    }

    @ObservationIgnored public let model: LifeboatModel
    public let toasts: ToastCenter
    public let band = SidebarBand()

    public var metrics: SidebarMetrics = .standard
    /// The width of the list, as last laid out. Not observed: the list passes its width in when
    /// it lays itself out, and everything else reads the layout that came of it.
    @ObservationIgnored public private(set) var width: CGFloat = CGFloat(SidebarDocking.defaultWidth)
    /// The row the keyboard is on.
    public var focus: SidebarRowID?
    /// True once the keyboard has been used to move; the focus ring shows only then.
    public var showsFocusRing = false
    public var renaming: Renaming?
    public private(set) var drag: Drag?
    /// Set to ask the list to bring a row into view; the list clears it.
    public var scrollTarget: SidebarRowID?

    /// A light tap on the trackpad, given when a drag or a swipe crosses the point where letting
    /// go changes something. Tests replace it.
    @ObservationIgnored public var feedback: @MainActor () -> Void = {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    @ObservationIgnored private var cachedLayout: (tree: SidebarTree, width: CGFloat, metrics: SidebarMetrics, layout: SidebarLayout)?
    @ObservationIgnored private var swipe = SpaceSwipeRecognizer()
    @ObservationIgnored private var wheel = SpaceWheelRecognizer()
    @ObservationIgnored private var wasPastHalfway = false

    public init(model: LifeboatModel, toasts: ToastCenter? = nil) {
        self.model = model
        self.toasts = toasts ?? ToastCenter(model: model)
    }

    // MARK: Layout

    public var tree: SidebarTree { model.sidebar }

    /// The layout for a list of this width. The list calls this as it lays itself out.
    public func layout(forWidth width: CGFloat) -> SidebarLayout {
        if width > 0 { self.width = width }
        return layout
    }

    /// The list laid out for the current tree and width. Computed once per change.
    public var layout: SidebarLayout {
        let tree = model.sidebar
        if let cached = cachedLayout, cached.width == width, cached.metrics == metrics, cached.tree == tree {
            return cached.layout
        }
        let layout = SidebarLayout.build(tree: tree, width: width, metrics: metrics)
        cachedLayout = (tree, width, metrics, layout)
        return layout
    }

    /// The rows that are built as views right now: those in the band around the visible part of
    /// the list. Everything outside it is arithmetic only, which is what keeps a list of five
    /// hundred tabs as quick as a list of twenty.
    public var builtRange: Range<Int> {
        layout.indices(from: band.top, to: band.bottom)
    }

    // MARK: Opening, closing, returning

    /// A click or Return on a row: a favorite or pinned item opens or jumps to its one tab, an
    /// open tab comes forward, a folder folds or unfolds.
    public func activate(_ id: SidebarRowID) async {
        focus = id
        switch id {
        case .item(let item):
            await model.run { try await self.model.activateItem(item) }
        case .folder(let folder):
            await model.run { try self.model.toggleFolder(folder) }
        case .tab(let source):
            guard let row = tree.open.first(where: { $0.source == source }) else { return }
            await model.run { try await self.model.activateOpenRow(row) }
        default:
            break
        }
    }

    public func close(_ id: SidebarRowID) async {
        switch id {
        case .item(let item):
            await model.run { try await self.model.closeItemTab(item) }
        case .tab(.live(let ref)):
            await model.run { try await self.model.closeTab(ref) }
        default:
            break
        }
    }

    public func returnToPinnedAddress(_ item: ItemID) async {
        await model.run { try await self.model.returnToPinnedAddress(item) }
    }

    /// Clear: archives every open tab of the Space except the active one. Returns how many.
    @discardableResult
    public func clear() async -> Int {
        let count = await model.run { try await self.model.clearOpenTabs() } ?? 0
        if count > 0 {
            toasts.sync()
            toasts.describeCurrentUndo(as: count == 1 ? "Archived 1 open tab" : "Archived \(count) open tabs")
        }
        return count
    }

    // MARK: Pinning and filing

    @discardableResult
    public func pin(_ tab: TabRef, inFolder folder: ItemID? = nil) async -> ItemID? {
        let item = await model.run { try self.model.pinTab(tab, inFolder: folder) }
        if let item { focus = .item(item.id) }
        return item?.id
    }

    public func unpin(_ item: ItemID) async {
        let tab = itemRow(item)?.tab
        await model.run { try self.model.unpinItem(item) }
        if let tab { focus = .tab(.live(tab)) }
    }

    public func addToFavorites(_ tab: TabRef) async {
        await model.run { _ = try self.model.addFavorite(fromTab: tab) }
    }

    public func delete(_ item: ItemID) async {
        await model.run { try self.model.deleteItem(item) }
    }

    public func move(_ tab: TabRef, toSpace space: SpaceID) async {
        await model.run { try await self.model.moveTab(tab, toSpace: space) }
    }

    /// Makes a folder in the Pinned zone (inside `parent` when given) and starts renaming it.
    public func newFolder(in parent: ItemID? = nil) async {
        let folder = await model.run { try self.model.createFolder(named: "New Folder", in: parent) }
        if let folder {
            focus = .folder(folder.id)
            scrollTarget = .folder(folder.id)
            renaming = Renaming(id: .folder(folder.id), text: folder.title)
        }
    }

    // MARK: Renaming

    public func beginRename(_ id: SidebarRowID) {
        guard let title = title(of: id) else { return }
        focus = id
        renaming = Renaming(id: id, text: title)
    }

    /// Saves the name being typed. An empty name goes back to the page's own title.
    public func commitRename() async {
        guard let renaming else { return }
        self.renaming = nil
        let text = renaming.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch renaming.id {
        case .item(let id):
            await model.run { try self.model.renameItem(id, to: text.isEmpty ? nil : text) }
        case .folder(let id):
            guard !text.isEmpty else { return }
            await model.run { try self.model.renameItem(id, to: text) }
        case .tab(.live(let ref)):
            await model.run { try self.model.renameTab(ref, to: text.isEmpty ? nil : text) }
        default:
            break
        }
    }

    public func cancelRename() {
        renaming = nil
    }

    // MARK: Looking rows up

    public func itemRow(_ id: ItemID) -> SidebarItemRow? {
        if let favorite = tree.favorites.first(where: { $0.id == id }) { return favorite }
        if let overflow = tree.overflowFavorites.first(where: { $0.id == id }) { return overflow }
        func find(_ nodes: [SidebarNode]) -> SidebarItemRow? {
            for node in nodes {
                switch node {
                case .item(let row): if row.id == id { return row }
                case .folder(let folder): if let found = find(folder.children) { return found }
                }
            }
            return nil
        }
        return find(tree.pinned)
    }

    public func folderRow(_ id: ItemID) -> SidebarFolderRow? {
        func find(_ nodes: [SidebarNode]) -> SidebarFolderRow? {
            for node in nodes {
                if case .folder(let folder) = node {
                    if folder.id == id { return folder }
                    if let found = find(folder.children) { return found }
                }
            }
            return nil
        }
        return find(tree.pinned)
    }

    public func tabRow(_ source: SidebarTabRow.Source) -> SidebarTabRow? {
        tree.open.first { $0.source == source }
    }

    public func title(of id: SidebarRowID) -> String? {
        switch id {
        case .item(let item): return itemRow(item)?.title
        case .folder(let folder): return folderRow(folder)?.title
        case .tab(let source): return tabRow(source)?.title
        default: return nil
        }
    }

    func isFavorite(_ id: ItemID) -> Bool {
        tree.favorites.contains { $0.id == id } || tree.overflowFavorites.contains { $0.id == id }
    }

    /// What dragging (or moving with the keyboard) this row carries. Nil for rows that cannot move.
    public func payload(for id: SidebarRowID) -> SidebarDragPayload? {
        switch id {
        case .item(let item):
            guard itemRow(item) != nil else { return nil }
            return .item(item, isFavorite: isFavorite(item))
        case .folder(let folder):
            guard let row = folderRow(folder) else { return nil }
            return .folder(folder, levels: row.levels)
        case .tab(.live(let ref)):
            return .tab(ref)
        default:
            return nil
        }
    }

    // MARK: Dragging

    /// The pointer moved while a row is carried. `location` is in the list's coordinates.
    public func dragChanged(_ id: SidebarRowID, to location: CGPoint) {
        guard let payload = drag?.payload ?? payload(for: id) else { return }
        let proposal = SidebarDropResolver.proposal(for: payload, at: location, in: layout)
        if var current = drag {
            if current.proposal != proposal, proposal != nil { feedback() }
            current.location = location
            current.proposal = proposal
            drag = current
        } else {
            renaming = nil
            let row: (title: String, url: String, icon: String?)
            switch id {
            case .item(let item):
                let found = itemRow(item)
                row = (found?.title ?? "", found?.url ?? "", found?.icon)
            case .folder(let folder):
                row = (folderRow(folder)?.title ?? "", "", "symbol:folder")
            case .tab(let source):
                let found = tabRow(source)
                row = (found?.title ?? "", found?.url ?? "", nil)
            default:
                row = ("", "", nil)
            }
            drag = Drag(payload: payload, rowID: id, title: row.title, url: row.url, icon: row.icon,
                        location: location, proposal: proposal)
        }
    }

    /// The row was let go. Whatever the last proposal was is carried out.
    public func dragEnded() async {
        guard let finished = drag else { return }
        drag = nil
        if let proposal = finished.proposal {
            await perform(proposal.target, for: finished.payload)
        }
    }

    public func dragCancelled() {
        drag = nil
    }

    /// Carries out a drop. The keyboard uses the same path.
    public func perform(_ target: SidebarDropTarget, for payload: SidebarDragPayload) async {
        switch (payload, target) {
        case (.tab(let ref), .favorites(let before)):
            let item = await model.run { try self.model.addFavorite(fromTab: ref, before: before) }
            if let item { focus = .item(item.id) }
        case (.tab(let ref), .pinned(let folder, let before)):
            let item = await model.run { try self.model.pinTab(ref, inFolder: folder, before: before) }
            if let item { focus = .item(item.id) }
        case (.tab, .open):
            break
        case (.item(let id, _), .favorites(let before)), (.folder(let id, _), .favorites(let before)):
            await model.run { try self.model.moveItem(id, to: .favorites, before: before) }
        case (.item(let id, _), .pinned(let folder, let before)), (.folder(let id, _), .pinned(let folder, let before)):
            guard let space = model.activeSpaceID else { return }
            await model.run { try self.model.moveItem(id, to: .pinned(space: space, folder: folder), before: before) }
        case (.item(let id, _), .open):
            await unpin(id)
        case (.folder, .open):
            break
        }
    }

    // MARK: Keyboard

    /// Up and Down: the focus moves through favorites, pinned rows and open tabs.
    public func moveFocus(by offset: Int) {
        let order = layout.focusOrder
        guard !order.isEmpty else { return }
        showsFocusRing = true
        guard let focus, let index = order.firstIndex(of: focus) else {
            self.focus = offset >= 0 ? order.first : order.last
            scrollTarget = self.focus
            return
        }
        let next = min(order.count - 1, max(0, index + offset))
        self.focus = order[next]
        scrollTarget = self.focus
    }

    public func activateFocused() async {
        guard let focus else { return }
        await activate(focus)
    }

    /// The keyboard's drag: moves the focused row one place up or down through every place a drag
    /// could drop it (reorder, into and out of folders, to Favorites, and across the divider to
    /// pin or unpin).
    public func moveFocused(by offset: Int) async {
        guard let focus, let payload = payload(for: focus) else { return }
        showsFocusRing = true
        guard let target = SidebarMoveStepper.step(payload, by: offset, in: layout, tree: tree) else { return }
        await perform(target, for: payload)
        switch payload {
        case .folder(let id, _):
            self.focus = .folder(id)
        case .item(let id, _):
            // An item keeps its id wherever it goes; unpinning removes it and focuses its tab.
            if itemRow(id) != nil { self.focus = .item(id) }
        case .tab:
            break
        }
        scrollTarget = self.focus
    }

    public func renameFocused() {
        guard let focus else { return }
        beginRename(focus)
    }

    public func closeFocused() async {
        guard let focus else { return }
        await close(focus)
    }

    // MARK: Spaces

    public func switchSpace(by step: SpaceStep) async {
        if step > 0 {
            await model.run { try await self.model.activateNextSpace() }
        } else if step < 0 {
            await model.run { try await self.model.activatePreviousSpace() }
        }
    }

    /// One scroll event over the sidebar. Returns true when it was taken as part of a sideways
    /// swipe or wheel turn, in which case the list must not scroll with it.
    public func handleScroll(phase: SpaceSwipeRecognizer.Phase?, isMomentum: Bool, deltaX: Double, deltaY: Double,
                             isPrecise: Bool, at time: TimeInterval) -> Bool {
        guard model.spaces.count > 1 else { return false }
        if let phase {
            let step = swipe.handle(phase: phase, isMomentum: isMomentum, deltaX: deltaX, deltaY: deltaY, at: time)
            if swipe.isPastHalfway != wasPastHalfway {
                wasPastHalfway = swipe.isPastHalfway
                if wasPastHalfway { feedback() }
            }
            if let step { Task { await self.switchSpace(by: step) } }
            return swipe.isSideways
        }
        if isMomentum { return false }
        guard abs(deltaX) > abs(deltaY) else { return false }
        if let step = wheel.handle(deltaX: deltaX, isPrecise: isPrecise, at: time) {
            Task { await self.switchSpace(by: step) }
        }
        return true
    }
}
