import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// What the sidebar's window offers beyond the list itself. The panel layer fills this in; a
/// sidebar shown anywhere else (a test, a preview) works with the defaults.
public struct SidebarChrome {
    /// A notice shown above the list with one action and a way to decline: the one sentence
    /// before macOS is asked for Accessibility access, for example.
    public struct Notice: Equatable {
        public var message: String
        public var actionTitle: String
        public var declineTitle: String

        public init(message: String, actionTitle: String, declineTitle: String = "Not Now") {
            self.message = message
            self.actionTitle = actionTitle
            self.declineTitle = declineTitle
        }
    }

    public var notice: Notice?
    public var onNoticeAction: @MainActor () -> Void = {}
    public var onNoticeDecline: @MainActor () -> Void = {}
    /// Forces the increased-contrast look; nil follows the system.
    public var increasedContrast: Bool?

    public init() {}
}

/// The sidebar: the Space's name, connection notices, the three zones, what is playing, and the
/// Space switcher. Tinted with the active Space's colour.
public struct SidebarView: View {
    private let state: SidebarViewState
    private let chrome: SidebarChrome
    private let shape: Shape

    /// The outline the sidebar draws for itself.
    public enum Shape: Sendable {
        /// Inside a window that has its own frame: a plain rectangle.
        case plain
        /// Filling a borderless panel: rounded corners and a hairline edge.
        case panel
    }

    public init(state: SidebarViewState, chrome: SidebarChrome = SidebarChrome(), shape: Shape = .plain) {
        self.state = state
        self.chrome = chrome
        self.shape = shape
    }

    public var body: some View {
        ThemedRoot(spaceHex: state.model.activeSpace?.color, increasedContrast: chrome.increasedContrast) {
            Group {
                if state.model.sidebarComfort.isCompact {
                    switch shape {
                    case .plain: CompactSidebarBody(state: state, chrome: chrome)
                    case .panel: CompactSidebarBody(state: state, chrome: chrome).panelSurface()
                    }
                } else {
                    switch shape {
                    case .plain: SidebarBody(state: state, chrome: chrome)
                    case .panel: SidebarBody(state: state, chrome: chrome).panelSurface()
                    }
                }
            }
            // The sidebar's text-size setting (X5 item 2) scales its type and its rows together.
            .environment(\.lbType, state.type)
        }
    }
}

struct SidebarBody: View {
    let state: SidebarViewState
    let chrome: SidebarChrome
    @Environment(\.lbTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let model = state.model
        VStack(spacing: 0) {
            SidebarHeader(state: state)
            if let notice = chrome.notice {
                NoticeCard(systemName: "hand.raised.fill", message: notice.message, actionTitle: notice.actionTitle,
                           action: chrome.onNoticeAction, declineTitle: notice.declineTitle,
                           decline: chrome.onNoticeDecline)
            }
            ConnectionNotices(model: model)
            GuideCard(model: model)
            if model.connectionProblems.contains(where: { $0.browser == nil }) {
                EmptyState(systemName: "globe", title: "No browser is connected.",
                           message: "Connect Chrome, Safari or another browser you use, and its tabs appear here.",
                           actionTitle: "Connect a Browser") {
                    Task { await model.run { try await model.perform(CommandCatalog.ID.browsersOpen) } }
                }
                .frame(maxHeight: .infinity)
            } else if model.spaces.isEmpty {
                EmptyState(systemName: "square.stack.3d.up", title: "No Spaces yet",
                           message: "A Space keeps the tabs for one part of your day together.",
                           actionTitle: "New Space") {
                    Task { await model.run { try await model.perform(CommandCatalog.ID.spaceNew) } }
                }
                .frame(maxHeight: .infinity)
            } else {
                SidebarList(state: state)
            }
            MediaStrip(model: model)
            SelectionBar(state: state)
            SpaceSwitcherBar(state: state)
        }
        .background(theme.base.color)
        .overlay(alignment: .top) {
            if state.isSpaceDrawerOpen {
                SpaceDrawer(state: state)
                    .padding(.top, 46)
                    .transition(LBMotion.appear(from: .top, reduceMotion: reduceMotion))
            }
        }
        .animation(LBMotion.move(reduceMotion: reduceMotion), value: state.isSpaceDrawerOpen)
        .overlay(alignment: .bottom) {
            if let request = model.clearRequest, request.space == model.activeSpaceID {
                ClearConfirmationCard(state: state, request: request)
                    .padding(.horizontal, LBSpacing.m)
                    .padding(.bottom, 48)
                    .transition(LBMotion.appear(from: .bottom, reduceMotion: reduceMotion))
            } else if let toast = state.toasts.current {
                ToastView(toast: toast,
                          onAction: { Task { await state.toasts.performAction() } },
                          onDismiss: { state.toasts.dismiss() })
                    .padding(.horizontal, LBSpacing.m)
                    .padding(.bottom, 48)
                    .transition(LBMotion.appear(from: .bottom, reduceMotion: reduceMotion))
                    .id(toast.id)
            }
        }
        .animation(LBMotion.move(reduceMotion: reduceMotion), value: state.toasts.current)
        .animation(LBMotion.move(reduceMotion: reduceMotion), value: model.clearRequest)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lifeboat sidebar")
    }
}

// MARK: - Header

/// The Space's mark and name. Clicking it lists the Spaces; the menu at the right holds what
/// applies to the sidebar as a whole. The empty part of the header moves a floating sidebar.
struct SidebarHeader: View {
    let state: SidebarViewState
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    private func spaceButton(_ model: LifeboatModel) -> some View {
        Button {
            state.isSpaceDrawerOpen.toggle()
        } label: {
            HStack(spacing: LBSpacing.m) {
                if let space = model.activeSpace {
                    SpaceMark(icon: space.icon, colorHex: space.color, name: space.name, side: 24)
                    Text(space.name).font(type.title).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                } else {
                    Image(systemName: "lifepreserver").font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.textSecondary.color)
                    Text("Lifeboat").font(type.title).foregroundStyle(theme.textPrimary.color)
                }
                Image(systemName: state.isSpaceDrawerOpen ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.textTertiary.color)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .accessibilityLabel(model.activeSpace.map { "Space: \($0.name)" } ?? "Spaces")
        .accessibilityValue(state.isSpaceDrawerOpen ? "Space list open" : "")
        .accessibilityHint("Shows the list of Spaces, to switch, reorder or add one")
    }

    var body: some View {
        let model = state.model
        HStack(spacing: LBSpacing.m) {
            // The dock and float buttons give way to a long Space name or a large text size;
            // the same three choices stay in the menu beside them.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: LBSpacing.m) {
                    spaceButton(model)
                    Spacer(minLength: 0)
                    SidebarModeButtons(model: model)
                }
                HStack(spacing: LBSpacing.m) {
                    spaceButton(model)
                    Spacer(minLength: 0)
                }
            }

            Menu {
                CommandMenuItem(model: model, id: CommandCatalog.ID.sidebarToggleCompact, title: "Icons Only")
                CommandMenuItem(model: model, id: CommandCatalog.ID.sidebarNewFolder, title: "New Folder")
                CommandMenuItem(model: model, id: CommandCatalog.ID.spaceNew, title: "New Space")
                Divider()
                CommandMenuItem(model: model, id: CommandCatalog.ID.archiveOpen, title: "Archive")
                CommandMenuItem(model: model, id: CommandCatalog.ID.commandBarOpen, title: "Command Bar")
                Divider()
                CommandMenuItem(model: model, id: CommandCatalog.ID.sidebarFloat, title: "Float")
                CommandMenuItem(model: model, id: CommandCatalog.ID.sidebarDockLeft, title: "Dock to the Left of the Browser")
                CommandMenuItem(model: model, id: CommandCatalog.ID.sidebarDockRight, title: "Dock to the Right of the Browser")
                Divider()
                CommandMenuItem(model: model, id: CommandCatalog.ID.settingsOpen, title: "Settings…")
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 26, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Sidebar menu")
        }
        .padding(.leading, LBSpacing.l)
        .padding(.trailing, LBSpacing.m)
        .frame(height: 46)
        .background(WindowDragArea())
    }
}

/// A menu entry that runs a command from the registry and shows its shortcut. It is disabled
/// while the command cannot run, and absent while the command does not exist at all.
struct CommandMenuItem: View {
    let model: LifeboatModel
    let id: String
    var title: String?
    var context: CommandContext = .none

    var body: some View {
        if let row = model.commandRows(for: context).first(where: { $0.id == id }) {
            Button {
                Task { await model.run { try await model.perform(id, context: context) } }
            } label: {
                if let shortcut = row.shortcut {
                    Text("\(title ?? row.title)    \(shortcut.displayString)")
                } else {
                    Text(title ?? row.title)
                }
            }
            .disabled(!row.isEnabled)
        }
    }
}

/// The part of a borderless panel that moves it when dragged.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard let window, window.isMovable else { return super.mouseDown(with: event) }
            window.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

// MARK: - Notices

/// A card above the list: one sentence, one action.
struct NoticeCard: View {
    var systemName: String
    var message: String
    var actionTitle: String?
    var action: (@MainActor () -> Void)?
    var declineTitle: String?
    var decline: (@MainActor () -> Void)?

    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: LBSpacing.m) {
            HStack(alignment: .firstTextBaseline, spacing: LBSpacing.m) {
                Image(systemName: systemName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.warning.color)
                    .accessibilityHidden(true)
                Text(message)
                    .font(type.row)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if actionTitle != nil || declineTitle != nil {
                HStack(spacing: LBSpacing.m) {
                    if let actionTitle, let action {
                        PillButton(actionTitle, kind: .prominent) { action() }
                    }
                    if let declineTitle, let decline {
                        PillButton(declineTitle) { decline() }
                    }
                }
                .padding(.leading, 20)
            }
        }
        .padding(LBSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous).fill(theme.raised.color))
        .overlay(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous)
            .strokeBorder(theme.separator.color, lineWidth: 1))
        .padding(.horizontal, LBSpacing.m)
        .padding(.bottom, LBSpacing.m)
        .accessibilityElement(children: .contain)
    }
}

/// What is wrong with a browser's connection, each with the one action that fixes it (F1
/// requirement 5): access refused opens the matching pane of System Settings.
struct ConnectionNotices: View {
    let model: LifeboatModel

    var body: some View {
        ForEach(model.connectionProblems.filter { $0.browser != nil }) { problem in
            NoticeCard(systemName: problem.status == .accessDenied ? "lock.fill" : "exclamationmark.circle.fill",
                       message: problem.message,
                       actionTitle: problem.fix?.title,
                       action: fix(for: problem))
        }
    }

    private func fix(for problem: ConnectionProblem) -> (@MainActor () -> Void)? {
        guard problem.fix != nil else { return nil }
        let model = self.model
        return {
            Task { await model.run { try await model.performFix(for: problem) } }
        }
    }
}

// MARK: - The list

/// The scrolling part: Favorites, Pinned, the divider with Clear, and Open tabs. Only the rows
/// near the visible band exist as views; each sits where the layout's arithmetic says.
struct SidebarList: View {
    let state: SidebarViewState
    @FocusState private var isFocused: Bool

    static let scrollSpace = "lifeboat.sidebar.scroll"
    static let rowsSpace = "lifeboat.sidebar.rows"
    static let targetID = "lifeboat.sidebar.target"

    var body: some View {
        GeometryReader { viewport in
            SidebarScroller(state: state, layout: state.layout(forWidth: viewport.size.width))
                .onChange(of: viewport.size.height, initial: true) { _, height in
                    state.band.update(viewportHeight: height)
                }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: [.down, .repeat]) { press in handle(press) }
        .onAppear { isFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
    }

    /// The keyboard: arrows move, Return opens, Option with arrows moves the row itself (every
    /// drag has this equivalent), Command-E renames, Command-Delete closes.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard state.renaming == nil else { return .ignored }
        let option = press.modifiers.contains(.option)
        let command = press.modifiers.contains(.command)
        let key = press.key
        if key == .upArrow || (key == .leftArrow && option) {
            if option { Task { await state.moveFocused(by: -1) } } else { state.moveFocus(by: -1) }
            return .handled
        }
        if key == .downArrow || (key == .rightArrow && option) {
            if option { Task { await state.moveFocused(by: 1) } } else { state.moveFocus(by: 1) }
            return .handled
        }
        if key == .return {
            Task { await state.activateFocused() }
            return .handled
        }
        if key == .space {
            if case .folder = state.focus { Task { await state.activateFocused() } }
            return .handled
        }
        if command, key == .delete || key == .deleteForward {
            Task { await state.closeFocused() }
            return .handled
        }
        if command, press.characters.lowercased() == "e" {
            state.renameFocused()
            return .handled
        }
        if key == .escape, state.drag != nil {
            state.dragCancelled()
            return .handled
        }
        if key == .escape, state.isSpaceDrawerOpen {
            state.isSpaceDrawerOpen = false
            return .handled
        }
        if key == .escape, !state.model.selection.isEmpty {
            state.model.clearSelection()
            return .handled
        }
        if key == .escape, state.model.clearRequest != nil {
            state.cancelClear()
            return .handled
        }
        return .ignored
    }
}

/// The scroll view itself, reporting how far it has scrolled to the band.
private struct SidebarScroller: View {
    let state: SidebarViewState
    let layout: SidebarLayout

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    ScrollOffsetReader(state: state)
                    ScrollTargetAnchor(state: state)
                    SidebarRows(state: state)
                }
                .frame(width: layout.width, height: layout.totalHeight, alignment: .topLeading)
            }
            .coordinateSpace(name: SidebarList.scrollSpace)
            .scrollIndicators(.never)
            .onChange(of: state.scrollTarget) { _, target in
                guard target != nil else { return }
                proxy.scrollTo(SidebarList.targetID)
                state.scrollTarget = nil
            }
        }
    }
}

private struct ScrollOffsetReader: View {
    let state: SidebarViewState

    var body: some View {
        GeometryReader { content in
            let offset: CGFloat = -content.frame(in: .named(SidebarList.scrollSpace)).minY
            Color.clear.onChange(of: offset, initial: true) { _, value in
                state.band.update(offset: value)
            }
        }
        .accessibilityHidden(true)
    }
}

/// An invisible view at the place of the row the list was asked to show, for `scrollTo`.
private struct ScrollTargetAnchor: View {
    let state: SidebarViewState

    var body: some View {
        if let target = state.scrollTarget, let frame = frame(of: target) {
            VStack(spacing: 0) {
                Color.clear.frame(height: frame.minY)
                Color.clear.frame(height: frame.height).id(SidebarList.targetID)
                Spacer(minLength: 0)
            }
            .frame(width: 1)
            .accessibilityHidden(true)
        }
    }

    private func frame(of id: SidebarRowID) -> CGRect? {
        let layout = state.layout
        if let entry = layout.entry(id) { return CGRect(x: 0, y: entry.y, width: 1, height: entry.height) }
        if case .item(let item) = id, let index = layout.favorites.firstIndex(where: { $0.id == item }) {
            return layout.favoriteFrame(at: index)
        }
        return nil
    }
}

/// The rows inside the band, each placed by the layout, with the drop indicator and the row
/// being carried drawn on top.
struct SidebarRows: View {
    let state: SidebarViewState

    var body: some View {
        let layout = state.layout
        let range = state.builtRange
        ZStack(alignment: .topLeading) {
            ForEach(layout.entries[range]) { entry in
                SidebarEntryView(entry: entry, state: state, inset: layout.leadingInset(for: entry), layout: layout)
                    .frame(width: layout.width, height: entry.height, alignment: .topLeading)
                    .offset(y: entry.y)
            }
            DropIndicatorView(state: state)
            DragGhost(state: state)
        }
        .frame(width: layout.width, height: layout.totalHeight, alignment: .topLeading)
        .coordinateSpace(name: SidebarList.rowsSpace)
    }
}

/// Shows where a drop will land: a line between rows or a ring round the Open zone. Folder
/// headings and favorite slots highlight themselves.
private struct DropIndicatorView: View {
    let state: SidebarViewState
    @Environment(\.lbTheme) private var theme

    var body: some View {
        let layout = state.layout
        switch state.drag?.proposal?.indicator {
        case .line(let y, let inset):
            HStack(spacing: 0) {
                Circle().strokeBorder(theme.accent.color, lineWidth: 2).frame(width: 7, height: 7)
                Capsule().fill(theme.accent.color).frame(height: 2)
            }
            .frame(width: max(0, layout.width - inset - layout.metrics.horizontalInset))
            .offset(x: inset, y: y - 3.5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        case .openZone:
            if let divider = layout.dividerEntry {
                RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous)
                    .strokeBorder(theme.accent.color, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: max(0, layout.width - layout.metrics.horizontalInset * 2),
                           height: max(layout.metrics.rowPitch, layout.totalHeight - divider.maxY - layout.metrics.verticalInset))
                    .offset(x: layout.metrics.horizontalInset, y: divider.maxY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        case .favoriteSlot(let slot):
            if let frame = layout.favoriteFrame(at: slot) {
                Capsule().fill(theme.accent.color)
                    .frame(width: 2.5, height: frame.height - 8)
                    .offset(x: frame.minX - layout.metrics.favoriteGap / 2 - 1.25, y: frame.minY + 4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        case .folder, .none:
            EmptyView()
        }
    }
}

/// The row being carried, following the pointer.
private struct DragGhost: View {
    let state: SidebarViewState
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        if let drag = state.drag {
            HStack(spacing: LBSpacing.m) {
                SiteIcon(title: drag.title, url: drag.url, icon: drag.icon, side: state.metrics.iconSide)
                Text(drag.title).font(type.row).foregroundStyle(theme.textPrimary.color).lineLimit(1)
            }
            .padding(.horizontal, LBSpacing.m)
            .frame(width: min(220, state.layout.width - 24), height: state.metrics.rowPitch - 2, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous).fill(theme.raised.color)
                .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 3))
            .opacity(0.94)
            .overlay(RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous)
                .strokeBorder(theme.textPrimary.color(opacity: theme.isDark ? 0.14 : 0.08), lineWidth: 1))
            // Just below and right of the pointer, so the row or folder it would land on, and the
            // line that shows where, stay in sight.
            .offset(x: min(max(4, drag.location.x - 12), max(4, state.layout.width - 224)),
                    y: drag.location.y + 10)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
