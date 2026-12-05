import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// The icons-only sidebar (build document X5 item 1): the same three zones as icons in a narrow
/// column. Every icon names its page in a tooltip and to VoiceOver; a folder shows its items in
/// the folder preview, on a rest or a click.
struct CompactSidebarBody: View {
    let state: SidebarViewState
    let chrome: SidebarChrome
    @Environment(\.lbTheme) private var theme

    /// The width of the icons-only sidebar.
    static let width: CGFloat = 60
    static let iconSide: CGFloat = 20
    static let cell: CGFloat = 40

    var body: some View {
        let model = state.model
        let tree = state.tree
        VStack(spacing: 0) {
            CompactSpaceMenu(state: state)
                .frame(height: 46)
                .frame(maxWidth: .infinity)
                .background(WindowDragArea())
            if chrome.notice != nil || !model.connectionProblems.isEmpty {
                // Notices need words: the full sidebar shows them.
                CompactIcon(systemName: "exclamationmark.triangle.fill", label: "A browser needs attention. Show the full sidebar.",
                            tint: theme.warning) {
                    Task { await model.run { try model.toggleCompactSidebar() } }
                }
            }
            ScrollView(.vertical) {
                LazyVStack(spacing: 2) {
                    ForEach(tree.favorites + tree.overflowFavorites) { row in
                        CompactItem(state: state, row: row, isFavorite: true)
                    }
                    if !(tree.favorites + tree.overflowFavorites).isEmpty { divider }
                    ForEach(tree.pinned) { node in
                        switch node {
                        case .item(let row): CompactItem(state: state, row: row, isFavorite: false)
                        case .folder(let folder): CompactFolder(state: state, folder: folder)
                        }
                    }
                    divider
                    ForEach(tree.open) { row in
                        CompactTab(state: state, row: row)
                    }
                }
                .padding(.vertical, LBSpacing.s)
            }
            .scrollIndicators(.never)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tabs")
            Hairline().opacity(0.6)
            CompactIcon(systemName: "sidebar.left", label: "Show names", hint: "Leaves the icons-only sidebar") {
                Task { await model.run { try model.toggleCompactSidebar() } }
            }
            .padding(.vertical, LBSpacing.xs)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.base.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lifeboat sidebar, icons only")
    }

    private var divider: some View {
        Capsule().fill(theme.separator.color).frame(width: 24, height: 1.5).padding(.vertical, LBSpacing.s)
            .accessibilityHidden(true)
    }
}

/// The Space's mark; a click lists the Spaces.
private struct CompactSpaceMenu: View {
    let state: SidebarViewState
    @Environment(\.lbTheme) private var theme

    var body: some View {
        let model = state.model
        Menu {
            ForEach(model.spaces) { space in
                Button(space.id == model.activeSpaceID ? "✓ \(space.name)" : "    \(space.name)") {
                    Task { await model.run { try await model.activateSpace(space.id) } }
                }
            }
            Divider()
            CommandMenuItem(model: model, id: CommandCatalog.ID.spaceNew, title: "New Space")
            CommandMenuItem(model: model, id: CommandCatalog.ID.sidebarToggleCompact, title: "Show Names")
        } label: {
            if let space = model.activeSpace {
                SpaceMark(icon: space.icon, colorHex: space.color, name: space.name, side: 28)
            } else {
                Image(systemName: "lifepreserver").font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(model.activeSpace.map { "Space: \($0.name)" } ?? "Spaces")
        .accessibilityHint("Lists the Spaces")
    }
}

/// One icon cell: hover fill, the active ring, a tooltip.
private struct CompactCell<Content: View>: View {
    let isActive: Bool
    var isSelected = false
    var isDimmed = false
    let label: String
    let tooltip: String
    let action: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var isHovered = false
    @Environment(\.lbTheme) private var theme

    var body: some View {
        content()
            .opacity(isDimmed ? 0.55 : 1)
            .frame(width: CompactSidebarBody.cell, height: CompactSidebarBody.cell - 4)
            .background(RowBackground(RowAppearance(isActive: isActive, isHovered: isHovered, isSelected: isSelected)))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onTapGesture(perform: action)
            .help(tooltip)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, action)
    }
}

private struct CompactItem: View {
    let state: SidebarViewState
    let row: SidebarItemRow
    let isFavorite: Bool
    @Environment(\.lbTheme) private var theme

    var body: some View {
        CompactCell(isActive: row.isActive, label: row.accessibilityLabel, tooltip: row.title,
                    action: { Task { await state.click(.item(row.id), modifiers: []) } }) {
            ZStack(alignment: .bottom) {
                SiteIcon(title: row.title, url: row.url, icon: row.icon, side: CompactSidebarBody.iconSide, isDimmed: !row.isOpen)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if isFavorite, row.isOpen {
                    Capsule().fill(theme.accent.color(opacity: row.isActive ? 1 : 0.55)).frame(width: 8, height: 2)
                        .padding(.bottom, 3)
                }
            }
        }
        .contextMenu { ItemMenu(row: row, state: state, isFavorite: isFavorite) }
    }
}

private struct CompactFolder: View {
    let state: SidebarViewState
    let folder: SidebarFolderRow
    @Environment(\.lbTheme) private var theme

    var body: some View {
        CompactCell(isActive: folder.activeItem != nil, label: "\(folder.accessibilityLabel). Shows its items",
                    tooltip: folder.title, action: { state.previewFolderNow(folder.id) }) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "folder.fill").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.accent.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Text("\(folder.itemCount)").font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.trailing, 6).padding(.bottom, 4)
            }
        }
        // In the icons-only sidebar every folder is previewed, since none can show its items inline.
        .background(FolderHoverTracker(state: state, folder: folder.id, isCollapsed: true))
    }
}

private struct CompactTab: View {
    let state: SidebarViewState
    let row: SidebarTabRow

    var body: some View {
        let isSelected = row.tab.map { state.model.selection.count > 1 && state.model.selection.contains($0) } ?? false
        CompactCell(isActive: row.isActive, isSelected: isSelected, isDimmed: row.isParked, label: row.accessibilityLabel,
                    tooltip: row.title,
                    action: { Task { await state.click(.tab(row.source), modifiers: NSEvent.modifierFlags) } }) {
            SiteIcon(title: row.title, url: row.url, side: CompactSidebarBody.iconSide, isDimmed: row.isParked)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .contextMenu { TabMenu(row: row, state: state) }
    }
}

private struct CompactIcon: View {
    let systemName: String
    let label: String
    var hint: String?
    var tint: RGB?
    let action: () -> Void
    @Environment(\.lbTheme) private var theme

    var body: some View {
        CompactCell(isActive: false, label: label, tooltip: label, action: action) {
            Image(systemName: systemName).font(.system(size: 13, weight: .medium))
                .foregroundStyle((tint ?? theme.textSecondary).color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHint(hint ?? "")
    }
}
