import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

// The pieces of the sidebar that build document section X adds: the dock and float buttons (X5
// item 4), the Space drawer (X5 item 5), the first-run guide (X9 item 7), the Clear confirmation
// (X9 item 4), the bar for several selected tabs (X9 item 3) and the "Open in" menus (X3).

// MARK: - Dock and float buttons

/// Three small buttons on the sidebar itself: dock left, float, dock right. The chosen one is
/// drawn pressed. Docking still asks for Accessibility with one sentence first, as the menu does.
struct SidebarModeButtons: View {
    let model: LifeboatModel
    @Environment(\.lbTheme) private var theme

    struct Choice: Identifiable {
        var mode: SidebarMode
        var symbol: String
        var label: String
        var command: String
        var id: SidebarMode { mode }
    }

    static let choices: [Choice] = [
        Choice(mode: .dockedLeft, symbol: "rectangle.lefthalf.inset.filled", label: "Dock to the left of the browser",
               command: CommandCatalog.ID.sidebarDockLeft),
        Choice(mode: .floating, symbol: "macwindow", label: "Float", command: CommandCatalog.ID.sidebarFloat),
        Choice(mode: .dockedRight, symbol: "rectangle.righthalf.inset.filled", label: "Dock to the right of the browser",
               command: CommandCatalog.ID.sidebarDockRight),
    ]

    var body: some View {
        let current = model.sidebarComfort.mode
        HStack(spacing: 0) {
            ForEach(Self.choices) { choice in
                let isOn = choice.mode == current
                Button {
                    let id = choice.command
                    Task { await model.run { try await model.perform(id) } }
                } label: {
                    Image(systemName: choice.symbol)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle((isOn ? theme.textPrimary : theme.textTertiary).color)
                        .frame(width: 21, height: 18)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isOn ? theme.raised.color : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(choice.label)
                .accessibilityLabel(choice.label)
                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(1.5)
        .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(theme.well.color))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar position")
    }
}

// MARK: - The Space drawer

/// The list of Spaces that drops from the Space's mark: click to switch, drag to reorder, and a
/// button to add one. Every drag step that would change the order gives a light trackpad tap.
struct SpaceDrawer: View {
    let state: SidebarViewState
    @State private var dragging: SpaceID?
    @State private var dragOffset: CGFloat = 0
    @State private var target: Int?
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    static let rowHeight: CGFloat = 40

    var body: some View {
        let model = state.model
        let rows = model.spaceDrawer
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    SpaceDrawerRowView(row: row, isCarried: dragging == row.id)
                        .frame(height: Self.rowHeight)
                        .offset(y: dragging == row.id ? dragOffset : 0)
                        .zIndex(dragging == row.id ? 1 : 0)
                        .overlay(alignment: .top) {
                            if let target, target == index, dragging != nil, dragging != row.id { insertionLine }
                        }
                        .overlay(alignment: .bottom) {
                            if let target, target == rows.count, index == rows.count - 1, dragging != nil { insertionLine }
                        }
                        .onTapGesture { choose(row) }
                        .gesture(DragGesture(minimumDistance: 4)
                            .onChanged { value in drag(row, index: index, rows: rows, translation: value.translation.height) }
                            .onEnded { _ in drop(rows: rows) })
                        // Full keyboard access: Tab reaches each row; Return or Space switches,
                        // Option with an arrow moves the Space, as a drag would.
                        .focusable()
                        .onKeyPress(phases: .down) { press in
                            switch press.key {
                            case .return, .space: choose(row)
                            case .upArrow where press.modifiers.contains(.option): move(row.id, to: index - 1)
                            case .downArrow where press.modifiers.contains(.option): move(row.id, to: index + 1)
                            case .escape: state.isSpaceDrawerOpen = false
                            default: return .ignored
                            }
                            return .handled
                        }
                        .accessibilityAction { choose(row) }
                        .accessibilityAction(named: "Move up") { move(row.id, to: index - 1) }
                        .accessibilityAction(named: "Move down") { move(row.id, to: index + 1) }
                }
            }
            .padding(.vertical, LBSpacing.xs)
            Hairline()
            Button {
                state.isSpaceDrawerOpen = false
                Task { await model.run { try await model.perform(CommandCatalog.ID.spaceNew) } }
            } label: {
                HStack(spacing: LBSpacing.m) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(theme.well.color))
                    Text("New Space").font(type.row)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(theme.textSecondary.color)
                .padding(.horizontal, LBSpacing.l)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New Space")
        }
        .background(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous).fill(theme.window.color)
            .shadow(color: .black.opacity(theme.isDark ? 0.4 : 0.14), radius: 12, x: 0, y: 4))
        .overlay(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous)
            .strokeBorder(theme.separator.color, lineWidth: 1))
        .padding(.horizontal, LBSpacing.m)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spaces")
        .accessibilityHint("Drag a Space, or use its Move up and Move down actions, to change the order")
    }

    private var insertionLine: some View {
        Capsule().fill(theme.accent.color).frame(height: 2).padding(.horizontal, LBSpacing.l)
            .offset(y: -1).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func choose(_ row: SpaceDrawerRow) {
        state.isSpaceDrawerOpen = false
        let model = state.model, id = row.id
        Task { await model.run { try await model.activateSpace(id) } }
    }

    /// The row follows the pointer; the place it would land is where its middle now is.
    private func drag(_ row: SpaceDrawerRow, index: Int, rows: [SpaceDrawerRow], translation: CGFloat) {
        dragging = row.id
        dragOffset = translation
        let landing = SpaceDrawerMath.target(from: index, translation: translation, rowHeight: Self.rowHeight, count: rows.count)
        if landing != target {
            // A tap each time letting go would put the Space somewhere new.
            if target != nil || landing != nil { state.feedback() }
            target = landing
        }
    }

    private func drop(rows: [SpaceDrawerRow]) {
        defer {
            dragging = nil
            dragOffset = 0
            target = nil
        }
        guard let id = dragging, let target else { return }
        let before = target < rows.count ? rows[target].id : nil
        let model = state.model
        Task { await model.run { try model.moveSpace(id, before: before) } }
    }

    private func move(_ id: SpaceID, to index: Int) {
        let model = state.model
        guard index >= 0, index < model.spaces.count else { return }
        Task { await model.run { try model.moveSpace(id, toIndex: index) } }
    }
}

/// Where a Space carried in the drawer would land. Pure, so it is tested without a pointer.
public enum SpaceDrawerMath {
    /// The index of the row the carried one would go before (`count` for the end), or nil when
    /// letting go here changes nothing.
    public static func target(from index: Int, translation: CGFloat, rowHeight: CGFloat, count: Int) -> Int? {
        guard count > 1 else { return nil }
        let steps = Int((translation / rowHeight).rounded())
        let landing = min(max(0, index + steps), count - 1)
        guard landing != index else { return nil }
        // Moving down, the row goes before the one after its landing place.
        return landing > index ? landing + 1 : landing
    }
}

private struct SpaceDrawerRowView: View {
    let row: SpaceDrawerRow
    let isCarried: Bool
    @State private var isHovered = false
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        HStack(spacing: LBSpacing.m) {
            SpaceMark(icon: row.space.icon, colorHex: row.space.color, name: row.space.name, side: 24,
                      isProminent: row.isActive)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.space.name).font(row.isActive ? type.rowEmphasis : type.row)
                    .foregroundStyle(theme.textPrimary.color).lineLimit(1)
                Text(counts).font(type.caption).foregroundStyle(theme.textTertiary.color).lineLimit(1)
            }
            Spacer(minLength: LBSpacing.xs)
            if row.isActive {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(theme.accent.color).accessibilityHidden(true)
            }
            if let shortcut = row.shortcut {
                KeyCaps(display: shortcut.displayString, spoken: shortcut.spokenString)
            }
        }
        .padding(.horizontal, LBSpacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RowBackground(RowAppearance(isActive: isCarried, isHovered: isHovered)))
        .shadow(color: .black.opacity(isCarried ? 0.18 : 0), radius: 6, x: 0, y: 2)
        .padding(.horizontal, LBSpacing.xs)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityAddTraits(row.isActive ? [.isButton, .isSelected] : .isButton)
    }

    private var counts: String {
        let open = row.openTabCount == 1 ? "1 tab" : "\(row.openTabCount) tabs"
        return row.pinnedCount == 0 ? open : "\(open) · \(row.pinnedCount) pinned"
    }
}

// MARK: - The first-run guide

/// A short checklist at the top of the sidebar that ticks itself off. It can be dismissed here and
/// shown again from Settings.
struct GuideCard: View {
    let model: LifeboatModel
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        let guide = model.guide
        if guide.isVisible, model.isEnabled(.guide), !guide.items.isEmpty {
            VStack(alignment: .leading, spacing: LBSpacing.xs) {
                HStack(spacing: LBSpacing.s) {
                    Text("Get started").font(type.rowEmphasis).foregroundStyle(theme.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    Text(guide.progress).font(type.caption).foregroundStyle(theme.textTertiary.color)
                    Spacer(minLength: 0)
                    IconButton("xmark", label: "Hide the guide", hint: "Show it again from Settings, General", side: 18) {
                        model.dismissGuide()
                    }
                }
                .padding(.leading, LBSpacing.xs)
                .padding(.bottom, LBSpacing.xxs)
                ForEach(guide.items) { item in
                    GuideRow(model: model, item: item)
                }
            }
            // The rows draw their hover 4 pt inside, so their text lines up 12 pt in, as in the notice cards.
            .padding(.horizontal, LBSpacing.m)
            .padding(.top, LBSpacing.l - LBSpacing.xxs)
            .padding(.bottom, LBSpacing.m)
            .background(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous).fill(theme.raised.color))
            .overlay(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous)
                .strokeBorder(theme.separator.color, lineWidth: 1))
            .padding(.horizontal, LBSpacing.m)
            .padding(.bottom, LBSpacing.m)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Getting started, \(guide.progress)")
        }
    }
}

private struct GuideRow: View {
    let model: LifeboatModel
    let item: GuideItem
    @State private var isHovered = false
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    private func line(showingShortcut: Bool) -> some View {
        HStack(spacing: LBSpacing.s) {
            Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13 * type.scale, weight: .medium))
                .foregroundStyle((item.isDone ? theme.accent : theme.textTertiary).color)
            Text(item.title).font(type.row)
                .foregroundStyle((item.isDone ? theme.textTertiary : theme.textPrimary).color)
                .strikethrough(item.isDone, color: theme.textTertiary.color)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 0)
            if showingShortcut, let shortcut = item.shortcut, !item.isDone {
                KeyCaps(display: shortcut.displayString, spoken: shortcut.spokenString)
            }
        }
    }

    var body: some View {
        Button {
            let step = item.step
            Task { await model.run { try await model.performGuideStep(step) } }
        } label: {
            // The shortcut shows when there is room for it beside the whole title.
            ViewThatFits(in: .horizontal) {
                line(showingShortcut: true)
                line(showingShortcut: false)
            }
            .padding(.horizontal, LBSpacing.xs)
            .frame(height: 24 * type.scale)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isHovered && !item.isDone ? theme.hover.color : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.isDone)
        .onHover { isHovered = $0 }
        .help(item.detail)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityHint(item.isDone ? "" : item.detail)
    }
}

// MARK: - Clear asks first

/// Above a handful of tabs, Clear names how many it will archive before it acts.
struct ClearConfirmationCard: View {
    let state: SidebarViewState
    let request: ClearRequest
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: LBSpacing.m) {
            HStack(alignment: .firstTextBaseline, spacing: LBSpacing.m) {
                Image(systemName: "arrow.down.to.line.compact")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.warning.color)
                    .accessibilityHidden(true)
                Text(request.message)
                    .font(type.row)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: LBSpacing.m) {
                Spacer(minLength: 0)
                PillButton("Cancel") { state.cancelClear() }
                    .keyboardShortcut(.cancelAction)
                PillButton(request.confirmTitle, kind: .prominent) { Task { await state.confirmClear() } }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(LBSpacing.l)
        .background(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous).fill(theme.window.color)
            .shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.16), radius: 14, x: 0, y: 4))
        .overlay(RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous)
            .strokeBorder(theme.separator.color, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Clear \(request.spaceName)")
        .accessibilityAddTraits(.isModal)
    }
}

// MARK: - Several selected tabs

/// Shown while more than one tab is selected: what can be done to all of them at once.
struct SelectionBar: View {
    let state: SidebarViewState
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        let model = state.model
        let selection = model.selection
        if selection.count > 1, model.isEnabled(.multiSelect) {
            let refs = selection.tabs
            HStack(spacing: LBSpacing.s) {
                Text("\(selection.count) tabs selected")
                    .font(type.rowEmphasis).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                Spacer(minLength: 0)
                IconButton("pin", label: "Pin \(selection.count) tabs", side: 24) {
                    Task { await state.pinTabs(refs) }
                }
                let others = model.spaces.filter { $0.id != model.activeSpaceID }
                if !others.isEmpty {
                    Menu {
                        ForEach(others) { space in
                            Button(space.name) { Task { await state.moveTabs(refs, toSpace: space.id) } }
                        }
                    } label: {
                        Image(systemName: "square.stack.3d.up").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.textSecondary.color).frame(width: 24, height: 24)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Move \(selection.count) tabs to a Space")
                }
                IconButton("xmark.square", label: "Close \(selection.count) tabs", side: 24) {
                    Task { await state.closeTabs(refs) }
                }
                IconButton("xmark", label: "Deselect", side: 20) { model.clearSelection() }
            }
            .padding(.horizontal, LBSpacing.l)
            .frame(height: 36)
            .background(theme.base.mixed(with: theme.accent, theme.isDark ? 0.22 : 0.1).color)
            .overlay(alignment: .top) { Hairline().opacity(0.6) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(selection.count) tabs selected")
        }
    }
}

// MARK: - Open in another browser

/// "Open in": the mini window, each other connected browser and each Chromium profile. Absent
/// when the feature is switched off or there is nowhere else to open it.
struct OpenWithMenu: View {
    let model: LifeboatModel
    let subject: OpenWithSubject
    var title = "Open in"
    var includesMiniWindow = true
    let choose: (OpenWithTarget) -> Void

    var body: some View {
        if model.isEnabled(.openInBrowser) {
            let choices = model.openWithChoices(for: subject, includingMiniWindow: includesMiniWindow)
            if !choices.isEmpty {
                Menu(title) {
                    ForEach(choices) { choice in
                        Button(choice.detail.map { "\(choice.title) (\($0))" } ?? choice.title) { choose(choice.target) }
                            .accessibilityLabel(choice.accessibilityLabel)
                    }
                }
            }
        }
    }
}

// MARK: - The menu of an open tab

/// The menu of an open tab. When the tab is one of several selected, every action names how many
/// tabs it acts on and acts on all of them.
struct TabMenu: View {
    let row: SidebarTabRow
    let state: SidebarViewState

    var body: some View {
        if let ref = row.tab {
            let targets = state.targets(for: ref)
            if targets.count > 1 {
                many(targets)
            } else {
                one(ref)
            }
        } else {
            Button("Reopen") { Task { await state.activate(.tab(row.source)) } }
        }
    }

    @ViewBuilder private func one(_ ref: TabRef) -> some View {
        Button("Go to Tab") { Task { await state.activate(.tab(row.source)) } }
        OpenWithMenu(model: state.model, subject: .tab(ref)) { target in
            Task { await state.open(.tab(ref), with: target) }
        }
        // What a paired extension adds (E6 requirement 4): Peek, Split View, the site's Boosts.
        TabExtensionMenuItems(ref: ref, state: state)
        Divider()
        Button("Pin") { Task { await state.pin(ref) } }
        let folders = FolderDestinations.folders(in: state.tree.pinned)
        if !folders.isEmpty {
            Menu("Pin in Folder") {
                ForEach(folders, id: \.id) { folder in
                    Button(String(repeating: "    ", count: folder.depth) + folder.title) {
                        Task { await state.pin(ref, inFolder: folder.id) }
                    }
                }
            }
        }
        Button("Add to Favorites") { Task { await state.addToFavorites(ref) } }
            .disabled(state.tree.favorites.count >= 12)
        let others = state.model.spaces.filter { $0.id != state.model.activeSpaceID }
        if !others.isEmpty {
            Menu("Move to Space") {
                ForEach(others) { space in
                    Button(space.name) { Task { await state.move(ref, toSpace: space.id) } }
                }
            }
        }
        Button("Rename…") { state.beginRename(.tab(row.source)) }
        Divider()
        Button("Close Tab", role: .destructive) { Task { await state.close(.tab(row.source)) } }
    }

    @ViewBuilder private func many(_ refs: [TabRef]) -> some View {
        let count = refs.count
        Button("Pin \(count) Tabs") { Task { await state.pinTabs(refs) } }
        let folders = FolderDestinations.folders(in: state.tree.pinned)
        if !folders.isEmpty {
            Menu("Pin \(count) Tabs in Folder") {
                ForEach(folders, id: \.id) { folder in
                    Button(String(repeating: "    ", count: folder.depth) + folder.title) {
                        Task { await state.pinTabs(refs, inFolder: folder.id) }
                    }
                }
            }
        }
        let others = state.model.spaces.filter { $0.id != state.model.activeSpaceID }
        if !others.isEmpty {
            Menu("Move \(count) Tabs to Space") {
                ForEach(others) { space in
                    Button(space.name) { Task { await state.moveTabs(refs, toSpace: space.id) } }
                }
            }
        }
        if let first = refs.first {
            OpenWithMenu(model: state.model, subject: .tab(first), title: "Open \(count) Tabs in") { target in
                Task { await state.openTabs(refs, with: target) }
            }
        }
        Divider()
        Button("Deselect All") { state.model.clearSelection() }
        Button("Close \(count) Tabs", role: .destructive) { Task { await state.closeTabs(refs) } }
    }
}
