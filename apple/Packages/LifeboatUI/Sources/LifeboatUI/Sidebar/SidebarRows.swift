import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// One entry of the list, whatever it is.
struct SidebarEntryView: View {
    let entry: SidebarEntry
    let state: SidebarViewState
    /// Where the entry's content starts from the left.
    let inset: CGFloat
    /// The layout the list is drawing, for entries that place things inside themselves. Passed in
    /// rather than read from `state`, whose width is deliberately not observed: read from there, the
    /// Favorites grid kept the width of the icons-only sidebar after it was expanded again.
    let layout: SidebarLayout

    var body: some View {
        switch entry.kind {
        case .favorites:
            FavoritesGrid(state: state, layout: layout)
        case .overflowHeader:
            SectionHeader("More favorites").padding(.horizontal, state.metrics.horizontalInset - LBSpacing.m + LBSpacing.m)
        case .pinnedHeader:
            SectionHeader("Pinned") {
                IconButton("folder.badge.plus", label: "New Folder", side: 20) {
                    Task { await state.newFolder() }
                }
            }
            .padding(.leading, state.metrics.horizontalInset)
            .padding(.trailing, state.metrics.horizontalInset - LBSpacing.xs)
        case .pinnedHint:
            ZoneHint(text: "Drag a tab here to pin it. Pinned tabs stay when you clear.")
        case .folder(let folder):
            FolderRowView(folder: folder, entry: entry, state: state, inset: inset)
        case .item(let row):
            ItemRowView(row: row, entry: entry, state: state, inset: inset)
        case .divider:
            ClearDivider(state: state)
        case .tab(let row):
            TabRowView(row: row, entry: entry, state: state, inset: inset)
        case .openHint:
            ZoneHint(text: "No open tabs in this Space.")
        case .tabGroup(let group):
            TabGroupHeaderView(group: group, state: state, inset: inset)
        }
    }
}

/// A sentence inside an empty zone.
private struct ZoneHint: View {
    var text: String
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        Text(text)
            .font(type.caption)
            .foregroundStyle(theme.textTertiary.color)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, LBSpacing.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Row behaviour shared by every movable row

/// Hover, click, drag, focus ring, inline rename and the drop highlight: what every row that can
/// be opened and moved has in common.
private struct RowChrome<Leading: View, Trailing: View, MenuItems: View>: View {
    let id: SidebarRowID
    let state: SidebarViewState
    let inset: CGFloat
    let title: String
    let isActive: Bool
    let isDimmed: Bool
    var isSelected = false
    let accessibilityLabel: String
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: (_ isHovered: Bool) -> Trailing
    @ViewBuilder var menu: () -> MenuItems

    @State private var isHovered = false
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        let isCarried = state.drag?.rowID == id
        let isDropTarget: Bool = {
            if case .folder(let folder) = id, case .folder(let target)? = state.drag?.proposal?.indicator { return folder == target }
            return false
        }()
        let appearance = RowAppearance(isActive: isActive, isHovered: isHovered && state.drag == nil,
                                       isFocused: state.showsFocusRing && state.focus == id, isDropTarget: isDropTarget,
                                       isSelected: isSelected)
        Group {
            if let renaming = state.renaming, renaming.id == id {
                RenameField(state: state, leading: leading)
            } else {
                LBRow(title: title, appearance: appearance, isDimmed: isDimmed, leading: leading) {
                    trailing(isHovered && state.drag == nil)
                }
            }
        }
        .padding(.leading, inset)
        .padding(.trailing, state.metrics.horizontalInset)
        .padding(.vertical, state.metrics.rowGap / 2)
        .opacity(isCarried ? 0.35 : 1)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        // Command-click and Shift-click select several open tabs (X9 item 3); the modifiers are
        // read as the click lands, which needs no permission.
        .onTapGesture { Task { await state.click(id, modifiers: NSEvent.modifierFlags) } }
        .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(SidebarList.rowsSpace))
            .onChanged { value in state.dragChanged(id, to: value.location) }
            .onEnded { _ in Task { await state.dragEnded() } })
        .contextMenu { menu() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isActive || isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { Task { await state.activate(id) } }
        .accessibilityAction(named: "Rename") { state.beginRename(id) }
        .accessibilityAction(named: "Move up") { Task { state.focus = id; await state.moveFocused(by: -1) } }
        .accessibilityAction(named: "Move down") { Task { state.focus = id; await state.moveFocused(by: 1) } }
        .accessibilityAction(named: "Close tab") { Task { await state.close(id) } }
    }
}

/// The text field a row turns into while it is being renamed. Return saves, Escape cancels, and
/// clicking elsewhere saves.
private struct RenameField<Leading: View>: View {
    let state: SidebarViewState
    @ViewBuilder var leading: () -> Leading
    @FocusState private var isFocused: Bool
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        HStack(spacing: LBSpacing.m) {
            leading()
            TextField("Name", text: Binding(
                get: { state.renaming?.text ?? "" },
                set: { state.renaming?.text = $0 }))
                .textFieldStyle(.plain)
                .font(type.row)
                .foregroundStyle(theme.textPrimary.color)
                .focused($isFocused)
                .onSubmit { Task { await state.commitRename() } }
                .onExitCommand { state.cancelRename() }
                .onChange(of: isFocused) { _, focused in
                    if !focused, state.renaming != nil { Task { await state.commitRename() } }
                }
                .accessibilityLabel("Name")
        }
        .padding(.horizontal, LBSpacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous).fill(theme.raised.color))
        .overlay(RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous)
            .strokeBorder(theme.accent.color, lineWidth: 1.5))
        .onAppear { isFocused = true }
    }
}

// MARK: - Pinned items and favorites that overflowed

struct ItemRowView: View {
    let row: SidebarItemRow
    let entry: SidebarEntry
    let state: SidebarViewState
    let inset: CGFloat
    @Environment(\.lbTheme) private var theme

    var body: some View {
        let details = row.tab.flatMap { state.model.tabDetails[$0] }
        RowChrome(id: .item(row.id), state: state, inset: inset, title: displayTitle, isActive: row.isActive,
                  isDimmed: !row.isOpen, accessibilityLabel: row.accessibilityLabel) {
            if row.kind == .splitPair {
                SplitPairIcon(row: row, side: state.metrics.iconSide)
            } else {
                SiteIcon(title: row.title, url: row.url, icon: row.icon, side: state.metrics.iconSide, isDimmed: !row.isOpen)
            }
        } trailing: { isHovered in
            HStack(spacing: LBSpacing.xxs) {
                if details?.isAudible == true {
                    Image(systemName: details?.isMuted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel(details?.isMuted == true ? "Muted" : "Playing sound")
                }
                if row.canReturnToPinnedAddress {
                    IconButton("arrow.uturn.backward", label: "Return to pinned address",
                               hint: "Loads the address this item was pinned at", side: 20) {
                        Task { await state.returnToPinnedAddress(row.id) }
                    }
                }
                if isHovered, row.isOpen {
                    IconButton("xmark", label: "Close tab", side: 20) {
                        Task { await state.close(.item(row.id)) }
                    }
                }
            }
        } menu: {
            ItemMenu(row: row, state: state, isFavorite: entry.isOverflowFavorite)
        }
        .accessibilityAction(named: "Return to pinned address") {
            Task { await state.returnToPinnedAddress(row.id) }
        }
    }

    private var displayTitle: String {
        if row.kind == .splitPair, let second = row.secondTitle, !row.hasCustomTitle { return "\(row.title)  |  \(second)" }
        return row.title
    }
}

/// Two small tiles side by side: a pinned pair of pages.
private struct SplitPairIcon: View {
    let row: SidebarItemRow
    let side: CGFloat

    var body: some View {
        HStack(spacing: 1) {
            SiteIcon(title: row.title, url: row.url, icon: row.icon, side: side, isDimmed: !row.isOpen)
                .frame(width: side / 2 + 1, alignment: .leading).clipped()
            SiteIcon(title: row.secondTitle ?? "", url: row.secondUrl ?? "", side: side, isDimmed: !row.isOpen)
                .frame(width: side / 2 + 1, alignment: .trailing).clipped()
        }
        .frame(width: side + 3, height: side)
        .accessibilityHidden(true)
    }
}

/// The menu of a favorite or pinned item.
struct ItemMenu: View {
    let row: SidebarItemRow
    let state: SidebarViewState
    let isFavorite: Bool

    var body: some View {
        let model = state.model
        Button(row.isOpen ? "Go to Tab" : "Open") { Task { await state.activate(.item(row.id)) } }
        if row.isOpen {
            Button("Close Tab") { Task { await state.close(.item(row.id)) } }
        }
        if row.canReturnToPinnedAddress {
            Button("Return to Pinned Address") { Task { await state.returnToPinnedAddress(row.id) } }
        }
        OpenWithMenu(model: model, subject: .item(row.id)) { target in
            Task { await state.open(.item(row.id), with: target) }
        }
        Divider()
        Button("Rename…") { state.beginRename(.item(row.id)) }
        if isFavorite {
            Button("Move to Pinned") {
                Task { await state.perform(.pinned(folder: nil, before: nil), for: .item(row.id, isFavorite: true)) }
            }
        } else {
            Button("Add to Favorites") {
                Task { await state.perform(.favorites(before: nil), for: .item(row.id, isFavorite: false)) }
            }
            .disabled(model.sidebar.favorites.count >= 12)
            FolderDestinations(state: state) { folder in
                Task { await state.perform(.pinned(folder: folder, before: nil), for: .item(row.id, isFavorite: false)) }
            }
            Button("Unpin") { Task { await state.unpin(row.id) } }
        }
        Divider()
        Button("Move Up") { Task { state.focus = .item(row.id); await state.moveFocused(by: -1) } }
        Button("Move Down") { Task { state.focus = .item(row.id); await state.moveFocused(by: 1) } }
        Divider()
        Button(isFavorite ? "Remove from Favorites" : "Delete", role: .destructive) { Task { await state.delete(row.id) } }
    }
}

/// "Move to Folder": every folder of the Space, and the top level.
struct FolderDestinations: View {
    let state: SidebarViewState
    let choose: (ItemID?) -> Void

    var body: some View {
        let folders = FolderDestinations.folders(in: state.tree.pinned)
        if !folders.isEmpty {
            Menu("Move to Folder") {
                Button("Top Level") { choose(nil) }
                Divider()
                ForEach(folders, id: \.id) { folder in
                    Button(String(repeating: "    ", count: folder.depth) + folder.title) { choose(folder.id) }
                }
            }
        }
    }

    static func folders(in nodes: [SidebarNode]) -> [SidebarFolderRow] {
        nodes.flatMap { node -> [SidebarFolderRow] in
            if case .folder(let folder) = node { return [folder] + folders(in: folder.children) }
            return []
        }
    }
}

// MARK: - Folders

struct FolderRowView: View {
    let folder: SidebarFolderRow
    let entry: SidebarEntry
    let state: SidebarViewState
    let inset: CGFloat
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RowChrome(id: .folder(folder.id), state: state, inset: inset, title: folder.title, isActive: false,
                  isDimmed: false, accessibilityLabel: folder.accessibilityLabel) {
            HStack(spacing: LBSpacing.xs) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(theme.textTertiary.color)
                    .rotationEffect(.degrees(folder.isCollapsed ? 0 : 90))
                    .animation(reduceMotion ? nil : LBMotion.fade, value: folder.isCollapsed)
                    .frame(width: 8)
                folderIcon
            }
        } trailing: { isHovered in
            if isHovered || folder.isCollapsed {
                Text("\(folder.itemCount)")
                    .font(type.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .padding(.trailing, LBSpacing.xxs)
            }
        } menu: {
            Button(folder.isCollapsed ? "Expand" : "Collapse") { Task { await state.activate(.folder(folder.id)) } }
            Button("Rename…") { state.beginRename(.folder(folder.id)) }
            if folder.canContainFolders {
                Button("New Folder Inside") { Task { await state.newFolder(in: folder.id) } }
            }
            Divider()
            Button("Move Up") { Task { state.focus = .folder(folder.id); await state.moveFocused(by: -1) } }
            Button("Move Down") { Task { state.focus = .folder(folder.id); await state.moveFocused(by: 1) } }
            Divider()
            Button("Delete Folder, Keep Its Items") { Task { await state.deleteFolder(folder.id) } }
            Button("Delete Folder and Its Items", role: .destructive) { Task { await state.deleteFolderAndItems(folder.id) } }
        }
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(folder.isCollapsed ? "Collapsed" : "Expanded")
        .accessibilityAction(named: "Delete folder, keep its items") { Task { await state.deleteFolder(folder.id) } }
        // The folder preview (X5 item 3): where the row is on the screen, as the pointer comes and goes.
        .background(FolderHoverTracker(state: state, folder: folder.id, isCollapsed: folder.isCollapsed))
    }

    @ViewBuilder private var folderIcon: some View {
        switch StoredIcon(folder.icon) {
        case .emoji(let emoji):
            Text(emoji).font(.system(size: state.metrics.iconSide * 0.8))
                .frame(width: state.metrics.iconSide, height: state.metrics.iconSide)
        case .symbol(let symbol):
            Image(systemName: symbol).font(.system(size: state.metrics.iconSide * 0.72, weight: .medium))
                .foregroundStyle(theme.accent.color)
                .frame(width: state.metrics.iconSide, height: state.metrics.iconSide)
        case .none:
            Image(systemName: folder.isCollapsed ? "folder.fill" : "folder")
                .font(.system(size: state.metrics.iconSide * 0.72, weight: .medium))
                .foregroundStyle(theme.accent.color)
                .frame(width: state.metrics.iconSide, height: state.metrics.iconSide)
        }
    }
}

// MARK: - Open tabs

struct TabRowView: View {
    let row: SidebarTabRow
    let entry: SidebarEntry
    let state: SidebarViewState
    let inset: CGFloat
    @Environment(\.lbTheme) private var theme

    var body: some View {
        let details = row.tab.flatMap { state.model.tabDetails[$0] }
        let isSelected = row.tab.map { state.model.selection.count > 1 && state.model.selection.contains($0) } ?? false
        RowChrome(id: .tab(row.source), state: state, inset: inset, title: row.title, isActive: row.isActive,
                  isDimmed: row.isParked, isSelected: isSelected,
                  accessibilityLabel: isSelected ? "\(row.accessibilityLabel), selected" : row.accessibilityLabel) {
            SiteIcon(title: row.title, url: row.url, side: state.metrics.iconSide, isDimmed: row.isParked)
        } trailing: { isHovered in
            HStack(spacing: LBSpacing.xxs) {
                if details?.splitWith != nil {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel("In Split View")
                }
                if details?.isAudible == true {
                    Image(systemName: details?.isMuted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel(details?.isMuted == true ? "Muted" : "Playing sound")
                }
                if row.isParked {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.textTertiary.color)
                        .help("Closed with its browser. It reopens when you click it.")
                        .accessibilityHidden(true)
                } else if isHovered {
                    IconButton("xmark", label: "Close tab", side: 20) {
                        Task { await state.close(.tab(row.source)) }
                    }
                }
            }
        } menu: {
            TabMenu(row: row, state: state)
        }
        .accessibilityAction(named: "Pin") {
            if let ref = row.tab { Task { await state.pin(ref) } }
        }
    }
}

// MARK: - The divider

/// The line between Pinned and Open, with the heading of the Open zone and Clear.
struct ClearDivider: View {
    let state: SidebarViewState
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        let tree = state.tree
        let clearable = tree.open.filter { !$0.isActive && !$0.isParked }.count
        HStack(spacing: LBSpacing.m) {
            Text("Open tabs")
                .font(type.section)
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityAddTraits(.isHeader)
            Rectangle().fill(theme.separator.color).frame(height: 1).accessibilityHidden(true)
            PillButton("Clear", systemName: "arrow.down.to.line.compact") {
                Task { await state.clear() }
            }
            .disabled(!tree.canClear)
            .help(tree.canClear ? "Archive every open tab in this Space except the current one" : "Nothing to clear")
            .accessibilityLabel("Clear open tabs")
            .accessibilityHint(tree.canClear
                ? "Archives \(clearable) open \(clearable == 1 ? "tab" : "tabs"). The current tab stays."
                : "There is nothing to clear")
        }
        .padding(.leading, state.metrics.horizontalInset + LBSpacing.m)
        .padding(.trailing, state.metrics.horizontalInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, LBSpacing.xs)
    }
}

// MARK: - Favorites

/// The Favorites grid: up to twelve tiles shared by every Space.
struct FavoritesGrid: View {
    let state: SidebarViewState
    let layout: SidebarLayout

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(layout.favorites.enumerated()), id: \.element.id) { index, row in
                if let frame = layout.favoriteFrame(at: index), let grid = layout.favoritesFrame {
                    FavoriteTile(row: row, state: state)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY - grid.minY)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Favorites")
    }
}

/// One favorite: the site's icon on a tile. A bar under the icon says its page is open; the
/// active one is raised.
struct FavoriteTile: View {
    let row: SidebarItemRow
    let state: SidebarViewState
    @State private var isHovered = false
    @Environment(\.lbTheme) private var theme

    var body: some View {
        let id = SidebarRowID.item(row.id)
        let isFocused = state.showsFocusRing && state.focus == id
        let shape = RoundedRectangle(cornerRadius: LBRadius.card, style: .continuous)
        ZStack {
            shape.fill((row.isActive ? theme.raised : (isHovered ? theme.pressed : theme.favoriteFill)).color)
                .shadow(color: .black.opacity(row.isActive && !theme.isDark ? 0.08 : 0), radius: 1.5, x: 0, y: 0.5)
            if row.isActive, let outline = theme.activeOutline {
                shape.strokeBorder(outline.color, lineWidth: 1.5)
            }
            if isFocused { shape.strokeBorder(theme.accent.color, lineWidth: 2) }
            SiteIcon(title: row.title, url: row.url, icon: row.icon, side: 22)
            if row.isOpen {
                Capsule().fill(theme.accent.color(opacity: row.isActive ? 1 : 0.55))
                    .frame(width: 10, height: 2.5)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 4)
            }
            if row.canReturnToPinnedAddress {
                IconButton("arrow.uturn.backward", label: "Return to pinned address", side: 16) {
                    Task { await state.returnToPinnedAddress(row.id) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(2)
            }
        }
        .opacity(state.drag?.rowID == id ? 0.35 : 1)
        .contentShape(shape)
        .onHover { isHovered = $0 }
        .onTapGesture { Task { await state.activate(id) } }
        .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(SidebarList.rowsSpace))
            .onChanged { value in state.dragChanged(id, to: value.location) }
            .onEnded { _ in Task { await state.dragEnded() } })
        .contextMenu { ItemMenu(row: row, state: state, isFavorite: true) }
        .help(row.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityAddTraits(row.isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { Task { await state.activate(id) } }
        .accessibilityAction(named: "Move left") { Task { state.focus = id; await state.moveFocused(by: -1) } }
        .accessibilityAction(named: "Move right") { Task { state.focus = id; await state.moveFocused(by: 1) } }
        .accessibilityAction(named: "Return to pinned address") { Task { await state.returnToPinnedAddress(row.id) } }
    }
}
