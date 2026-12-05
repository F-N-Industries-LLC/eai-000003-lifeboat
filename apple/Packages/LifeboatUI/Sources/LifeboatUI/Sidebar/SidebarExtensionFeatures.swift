import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

// What the sidebar gains from a paired extension (build document E6 requirement 4): the browser's
// tab groups in the Open zone, and in a tab's menu Peek, Split View and the switch of each Boost
// for the tab's site. Playing tabs (the audio badge and the media strip) are drawn elsewhere.

extension SidebarViewState {
    // MARK: Tab groups

    /// The tab groups of paired browsers whose extension reports groups, folded as the user
    /// folded them here or, failing that, as the browser has them.
    public var tabGroupRows: [SidebarTabGroupRow] {
        let features = model.extensionFeatures
        return model.tabGroups.compactMap { group in
            guard features[group.browser]?.tabGroups == true, !group.tabs.isEmpty else { return nil }
            return SidebarTabGroupRow(id: group.id, title: group.title, color: group.color,
                                      isCollapsed: tabGroupFolding[group.id] ?? group.isCollapsed, tabs: group.tabs)
        }
    }

    /// Folds or unfolds a tab group in the sidebar. The browser's own tab strip is left as it is.
    public func toggleTabGroup(_ id: String) {
        guard let group = tabGroupRows.first(where: { $0.id == id }) else { return }
        tabGroupFolding[id] = !group.isCollapsed
        focus = .tabGroup(id)
    }

    // MARK: Peek

    /// Whether a link can be shown in a Peek over this tab: the feature is on and the tab's
    /// browser has a paired extension that can.
    public func canPeek(over tab: TabRef) -> Bool {
        model.isEnabled(.peek) && model.extensionFeatures[tab.browser]?.peek == true
    }

    /// Shows `address` in a Peek over the tab.
    public func peek(_ address: String, over tab: TabRef) async {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await model.run { try await self.model.openPeek(trimmed, over: tab) }
    }

    /// "Peek a Link…": asks for the address, offering a web address on the clipboard, then peeks it.
    public func peekLink(over tab: TabRef) async {
        let copied = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggestion = copied.flatMap { AddressNormalizer.isWebAddress($0) ? $0 : nil }
        guard let address = askForPeekAddress(suggestion) else { return }
        await peek(address, over: tab)
    }

    // MARK: Split View

    /// Whether a Split View command can act on this tab now.
    public func canRunSplit(_ commandID: String, on tab: TabRef) -> Bool {
        model.canPerform(commandID, context: CommandContext(tab: tab))
    }

    /// "Split with…", "Remove Split" or "Swap Split" on this tab, as the commands do them.
    public func runSplit(_ commandID: String, on tab: TabRef) async {
        await model.run { try await self.model.perform(commandID, context: CommandContext(tab: tab)) }
    }

    // MARK: Boosts

    /// The Boosts whose site is the tab's site or a site it is part of, when the feature is on.
    public func boosts(for tab: TabRef) -> [Boost] {
        guard model.isEnabled(.boosts), let url = model.session.tab(tab)?.url,
              let site = AddressNormalizer.site(of: url) else { return [] }
        return model.boosts.filter { boost in
            let wanted = boost.site.lowercased()
            return site == wanted || site.hasSuffix("." + wanted)
        }
    }

    /// Switches one Boost on or off; the change is saved and paired extensions apply it at once.
    public func setBoost(_ id: BoostID, enabled: Bool) async {
        await model.run { try await self.model.setBoostEnabled(id, enabled) }
    }
}

/// Peek, Split View and Boost switches in a tab's menu, each shown only where it can work.
struct TabExtensionMenuItems: View {
    let ref: TabRef
    let state: SidebarViewState

    var body: some View {
        let canPeek = state.canPeek(over: ref)
        let split = [CommandCatalog.ID.splitWith, CommandCatalog.ID.splitRemove, CommandCatalog.ID.splitSwap]
            .filter { state.canRunSplit($0, on: ref) }
        let boosts = state.boosts(for: ref)
        if canPeek || !split.isEmpty || !boosts.isEmpty {
            Divider()
        }
        if canPeek {
            Button("Peek a Link…") { Task { await state.peekLink(over: ref) } }
        }
        ForEach(split, id: \.self) { id in
            Button(Self.title(ofSplit: id)) { Task { await state.runSplit(id, on: ref) } }
        }
        ForEach(boosts) { boost in
            Toggle(isOn: Binding(get: { boost.enabled }, set: { on in Task { await state.setBoost(boost.id, enabled: on) } })) {
                Text("Boost for \(boost.site)")
            }
        }
    }

    static func title(ofSplit id: String) -> String {
        switch id {
        case CommandCatalog.ID.splitWith: return "Split with…"
        case CommandCatalog.ID.splitRemove: return "Remove Split"
        default: return "Swap Split"
        }
    }
}

/// The heading of a tab group in the Open zone: its colour, its name, how many tabs, and a
/// chevron. Clicking it folds or unfolds the group here.
struct TabGroupHeaderView: View {
    let group: SidebarTabGroupRow
    let state: SidebarViewState
    let inset: CGFloat
    @State private var isHovered = false
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isFocused = state.showsFocusRing && state.focus == .tabGroup(group.id)
        HStack(spacing: LBSpacing.s) {
            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(theme.textTertiary.color)
                .rotationEffect(.degrees(group.isCollapsed ? 0 : 90))
                .animation(reduceMotion ? nil : LBMotion.fade, value: group.isCollapsed)
                .frame(width: 8)
            Capsule()
                .fill(Self.color(named: group.color))
                .frame(width: 10, height: 10)
            Text(group.title.isEmpty ? "Unnamed group" : group.title)
                .font(type.row.weight(.semibold))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
            Spacer(minLength: LBSpacing.s)
            Text("\(group.count)")
                .font(type.caption)
                .foregroundStyle(theme.textTertiary.color)
        }
        .padding(.leading, inset)
        .padding(.trailing, state.metrics.horizontalInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous)
                .fill(isHovered ? theme.well.color : .clear)
                .padding(.horizontal, LBSpacing.m)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous)
                .strokeBorder(isFocused ? theme.accent.color : .clear, lineWidth: 2)
                .padding(.horizontal, LBSpacing.m)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { state.toggleTabGroup(group.id) }
        .contextMenu {
            Button(group.isCollapsed ? "Expand Group" : "Collapse Group") { state.toggleTabGroup(group.id) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(group.isCollapsed ? "Shows the group's tabs" : "Hides the group's tabs")
        .accessibilityAction { state.toggleTabGroup(group.id) }
    }

    /// The colours Chromium names its tab groups by.
    static func color(named name: String) -> Color {
        switch name.lowercased() {
        case "blue": return Color(red: 0.10, green: 0.45, blue: 0.91)
        case "red": return Color(red: 0.85, green: 0.19, blue: 0.15)
        case "yellow": return Color(red: 0.98, green: 0.74, blue: 0.02)
        case "green": return Color(red: 0.12, green: 0.56, blue: 0.24)
        case "pink": return Color(red: 0.82, green: 0.09, blue: 0.53)
        case "purple": return Color(red: 0.63, green: 0.26, blue: 0.85)
        case "cyan": return Color(red: 0.00, green: 0.51, blue: 0.56)
        case "orange": return Color(red: 0.98, green: 0.56, blue: 0.24)
        default: return Color(red: 0.37, green: 0.39, blue: 0.41)
        }
    }
}

/// Asks for the address of a link to Peek at.
@MainActor
enum PeekPrompt {
    static func ask(suggestion: String?) -> String? {
        let alert = NSAlert()
        alert.messageText = "Peek a Link"
        alert.informativeText = "The page opens in a Peek over this tab."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://"
        field.stringValue = suggestion ?? ""
        field.setAccessibilityLabel("Address to Peek at")
        alert.accessoryView = field
        alert.addButton(withTitle: "Peek")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let address = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return address.isEmpty ? nil : address
    }
}
