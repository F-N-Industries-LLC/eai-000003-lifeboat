import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

// Resting the pointer on a collapsed folder previews its items in a small list that can be
// clicked (build document X5 item 3). The list is a panel of its own that never takes the
// keyboard, so the browser keeps it. It opens after a short rest, forgives the pointer leaving
// for a moment (on its way into the list, say), and closes on a click, a key, or when the user
// moves to another app.

/// Reports where the pointer is over one folder row. A tracking area, not a SwiftUI hover: it
/// fires whatever is drawn above it and knows the row's place on the screen.
struct FolderHoverTracker: NSViewRepresentable {
    let state: SidebarViewState
    let folder: ItemID
    /// Only a collapsed folder is previewed; an open one shows its items already.
    let isCollapsed: Bool

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.report = report
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.report = report
    }

    private var report: @MainActor (Bool, CGRect) -> Void {
        let state = self.state, folder = self.folder, isCollapsed = self.isCollapsed
        return { inside, frame in
            state.hoverFolder(folder, isInside: inside && isCollapsed, frame: frame)
        }
    }

    final class TrackingView: NSView {
        var report: (@MainActor (Bool, CGRect) -> Void)?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas { removeTrackingArea(area) }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func mouseEntered(with event: NSEvent) { report?(true, screenFrame) }
        override func mouseExited(with event: NSEvent) { report?(false, screenFrame) }

        private var screenFrame: CGRect {
            guard let window else { return .zero }
            return window.convertToScreen(convert(bounds, to: nil))
        }
    }
}

/// Shows and hides the folder preview's panel, following where the pointer rests.
@MainActor
public final class FolderPreviewController {
    /// How long the pointer rests on a folder before its preview opens.
    public var openDelay: TimeInterval = 0.45
    /// How long the preview waits after the pointer leaves the folder or the list before closing.
    public var closeGrace: TimeInterval = 0.35

    public let panel: LifeboatPanel
    /// The preview showing now.
    public private(set) var showing: FolderPreview?

    private let model: LifeboatModel
    private let state: SidebarViewState
    private let screens: ScreenGeometry
    private var loop: ObservationLoop?
    private var pending: Task<Void, Never>?
    private var pendingFolder: ItemID?
    private var isPointerInPreview = false
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var hosting: PanelHostingView<AnyView>?

    public static let width: CGFloat = 264
    static let rowHeight: CGFloat = 30
    static let headerHeight: CGFloat = 32
    static let maximumRows = 10

    public init(model: LifeboatModel, state: SidebarViewState, screens: ScreenGeometry = .system) {
        self.model = model
        self.state = state
        self.screens = screens
        panel = LifeboatPanel(kind: .transient, contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120))
        panel.takesKeyboard = false
        panel.level = .popUpMenu
        panel.title = "Folder preview"
        panel.setAccessibilityTitle("Folder preview")
    }

    /// - Parameter watchesEvents: false leaves out the click, key and app-switch watchers (the
    ///   snapshot harness has no events).
    public func start(watchesEvents: Bool = true) {
        loop = ObservationLoop { [weak self] in self?.sync() }
        guard watchesEvents else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            // A click inside the list is the list's own; anything else closes it.
            if let self, self.showing != nil, event.window !== self.panel { self.close() }
            return event
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        close()
    }

    /// Follows the pointer: a folder rested on opens after `openDelay`; leaving closes after `closeGrace`.
    func sync() {
        let hovered = state.hoveredFolder
        if let now = state.folderPreviewNow {
            state.folderPreviewNow = nil
            if let hovered, hovered.folder == now {
                open(hovered)
                return
            }
        }
        let enabled = model.sidebarComfort.showsFolderPreview && model.isSidebarVisible
        _ = model.sidebar
        guard enabled else {
            close()
            return
        }
        if let showing, model.folderPreview(showing.folder) == nil {
            close()
            return
        }
        if let hovered {
            if showing?.folder == hovered.folder {
                cancelPending()
                refreshShowing()
            } else if pendingFolder != hovered.folder {
                // Moving from one folder to the next while a preview shows switches quickly.
                schedule(after: showing == nil ? openDelay : min(openDelay, 0.15), folder: hovered.folder) { [weak self] in
                    self?.open(hovered)
                }
            }
        } else {
            if pendingFolder != nil { cancelPending() }
            if showing != nil, !isPointerInPreview, pending == nil {
                schedule(after: closeGrace, folder: nil) { [weak self] in self?.close() }
            }
        }
    }

    /// Opens the preview of a folder at once (a click on a folder in the icons-only sidebar).
    public func open(_ hover: SidebarViewState.FolderHover) {
        cancelPending()
        guard let preview = model.folderPreview(hover.folder) else { return }
        showing = preview
        install(preview)
        place(beside: hover.frame, rows: preview.rows.count)
        panel.orderFrontRegardless()
    }

    public func close() {
        cancelPending()
        isPointerInPreview = false
        guard showing != nil || panel.isVisible else { return }
        showing = nil
        panel.orderOut(nil)
    }

    private func refreshShowing() {
        guard let current = showing, let fresh = model.folderPreview(current.folder), fresh != current else { return }
        showing = fresh
        install(fresh)
    }

    private func schedule(after delay: TimeInterval, folder: ItemID?, _ action: @escaping @MainActor () -> Void) {
        pending?.cancel()
        pendingFolder = folder
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.pendingFolder = nil
            action()
        }
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
        pendingFolder = nil
    }

    /// The pointer came into the list or left it.
    func pointerInPreview(_ inside: Bool) {
        isPointerInPreview = inside
        if inside {
            cancelPending()
        } else if state.hoveredFolder == nil {
            schedule(after: closeGrace, folder: nil) { [weak self] in self?.close() }
        }
    }

    /// A row was clicked: its page opens or comes forward, and the preview closes.
    func choose(_ row: SidebarItemRow) {
        close()
        let model = self.model, id = row.id
        Task { await model.run { try await model.activateItem(id) } }
    }

    private func install(_ preview: FolderPreview) {
        let view = AnyView(ThemedRoot(spaceHex: model.activeSpace?.color) {
            FolderPreviewView(preview: preview, onPointer: { [weak self] inside in self?.pointerInPreview(inside) },
                              onChoose: { [weak self] row in self?.choose(row) })
                .environment(\.lbType, state.type)
        })
        if let hosting {
            hosting.rootView = view
        } else {
            let hosting = PanelHostingView(rootView: view)
            hosting.autoresizingMask = [.width, .height]
            panel.contentView = hosting
            self.hosting = hosting
        }
    }

    /// Beside the folder's row, on whichever side of the sidebar has room, top edges aligned.
    private func place(beside row: CGRect, rows: Int) {
        let height = Self.height(rows: rows, scale: CGFloat(model.sidebarComfort.textScale))
        let visible = screens.visibleFrames()
        let screen = visible.first { $0.intersects(row) } ?? visible.first ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        var x = row.maxX + 10
        if x + Self.width > screen.maxX { x = row.minX - 10 - Self.width }
        var y = row.maxY - height + 4
        y = min(max(screen.minY + 8, y), screen.maxY - height - 8)
        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: Self.width, height: height), display: true)
    }

    public static func height(rows: Int, scale: CGFloat = 1) -> CGFloat {
        let shown = CGFloat(max(1, min(maximumRows, rows)))
        return ((headerHeight + shown * rowHeight) * scale).rounded() + 12
    }
}

/// The list itself: the folder's name, then its items, the most recently viewed first.
struct FolderPreviewView: View {
    let preview: FolderPreview
    let onPointer: (Bool) -> Void
    let onChoose: (SidebarItemRow) -> Void
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: LBSpacing.s) {
                Image(systemName: "folder").font(.system(size: 11 * type.scale, weight: .semibold))
                    .foregroundStyle(theme.accent.color).accessibilityHidden(true)
                Text(preview.title).font(type.section).foregroundStyle(theme.textSecondary.color).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text("\(preview.rows.count)").font(type.caption).foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, LBSpacing.l)
            .frame(height: FolderPreviewController.headerHeight * type.scale)
            if preview.rows.isEmpty {
                Text("This folder is empty.").font(type.row).foregroundStyle(theme.textTertiary.color)
                    .padding(.horizontal, LBSpacing.l)
                    .frame(height: FolderPreviewController.rowHeight * type.scale)
            }
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(preview.rows) { row in
                        FolderPreviewRow(row: row) { onChoose(row) }
                            .frame(height: FolderPreviewController.rowHeight * type.scale)
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .panelSurface(radius: 12) { $0.window }
        .onHover(perform: onPointer)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(preview.accessibilityLabel)
    }
}

private struct FolderPreviewRow: View {
    let row: SidebarItemRow
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        Button(action: action) {
            HStack(spacing: LBSpacing.m) {
                SiteIcon(title: row.title, url: row.url, icon: row.icon, side: 16 * type.scale, isDimmed: !row.isOpen)
                Text(row.title).font(row.isActive ? type.rowEmphasis : type.row)
                    .foregroundStyle((row.isOpen ? theme.textPrimary : theme.textSecondary).color).lineLimit(1)
                Spacer(minLength: 0)
                if row.isOpen {
                    Circle().fill(theme.accent.color).frame(width: 5, height: 5).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, LBSpacing.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RowBackground(RowAppearance(isActive: row.isActive, isHovered: isHovered)))
            .padding(.horizontal, LBSpacing.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(row.accessibilityLabel)
    }
}
