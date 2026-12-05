import AppKit
import LifeboatCore
import SwiftUI

/// The measures of the command bar. Its height is arithmetic over the rows, so the panel can be
/// sized before anything is drawn and the list hangs below a field that never moves.
public enum CommandBarMetrics {
    public static let width: CGFloat = 680
    public static let fieldHeight: CGFloat = 58
    public static let rowHeight: CGFloat = 44
    public static let sectionHeight: CGFloat = 26
    public static let footerHeight: CGFloat = 34
    public static let listPadding: CGFloat = 6
    /// The list scrolls beyond this height.
    public static let maximumListHeight: CGFloat = 418

    public static func listContentHeight(for state: CommandBarState) -> CGFloat {
        guard !state.results.isEmpty else { return 0 }
        return CGFloat(state.results.count) * rowHeight + CGFloat(state.sections.count) * sectionHeight + listPadding * 2
    }

    public static func height(for state: CommandBarState) -> CGFloat {
        let list = min(maximumListHeight, listContentHeight(for: state))
        return fieldHeight + (state.results.isEmpty ? emptyHeight(for: state) : list + footerHeight)
    }

    static func emptyHeight(for state: CommandBarState) -> CGFloat {
        state.query.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : 54
    }

    /// The distance from the top of the list's content to the top of a result row.
    public static func offset(ofResultAt index: Int, in state: CommandBarState) -> CGFloat {
        var y = listPadding
        var remaining = index
        for section in state.sections {
            y += sectionHeight
            if remaining < section.results.count { return y + CGFloat(remaining) * rowHeight }
            y += CGFloat(section.results.count) * rowHeight
            remaining -= section.results.count
        }
        return y
    }
}

/// The command bar: one field, and under it the engine's results in the engine's order. Return
/// runs the highlighted row, Option-Return opens its address in a mini window, Escape closes the
/// panel and does nothing else.
public struct CommandBarView: View {
    private let model: LifeboatModel
    private let increasedContrast: Bool?

    public init(model: LifeboatModel, increasedContrast: Bool? = nil) {
        self.model = model
        self.increasedContrast = increasedContrast
    }

    public var body: some View {
        ThemedRoot(spaceHex: model.activeSpace?.color, isTinted: false, increasedContrast: increasedContrast) {
            CommandBarBody(model: model)
        }
    }
}

private struct CommandBarBody: View {
    let model: LifeboatModel
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        let state = model.commandBar
        VStack(spacing: 0) {
            HStack(spacing: LBSpacing.l) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
                CommandField(model: model, query: state.query, ink: theme.textPrimary.nsColor,
                             placeholderInk: theme.textTertiary.nsColor)
                    .frame(height: 28)
                if let space = model.activeSpace {
                    HStack(spacing: LBSpacing.s) {
                        SpaceMark(icon: space.icon, colorHex: space.color, name: space.name, side: 18)
                        Text(space.name).font(type.caption.weight(.medium)).foregroundStyle(theme.textSecondary.color)
                    }
                    .padding(.leading, LBSpacing.xs)
                    .padding(.trailing, LBSpacing.m)
                    .padding(.vertical, LBSpacing.xs)
                    .background(Capsule(style: .continuous).fill(theme.well.color))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Current Space: \(space.name)")
                }
            }
            .padding(.horizontal, LBSpacing.xl)
            .frame(height: CommandBarMetrics.fieldHeight)

            if !state.results.isEmpty {
                Hairline()
                CommandResultList(model: model, state: state)
                    .frame(height: min(CommandBarMetrics.maximumListHeight, CommandBarMetrics.listContentHeight(for: state)))
                Hairline()
                CommandFooter(result: state.selectedResult)
                    .frame(height: CommandBarMetrics.footerHeight - 2)
            } else if CommandBarMetrics.emptyHeight(for: state) > 0 {
                Hairline()
                Text("Nothing matches “\(state.query.trimmingCharacters(in: .whitespaces))”.")
                    .font(type.row)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LBSpacing.xl)
                    .frame(height: CommandBarMetrics.emptyHeight(for: state) - 1)
            }
        }
        .frame(width: CommandBarMetrics.width, alignment: .top)
        .panelSurface(radius: 16) { $0.window }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command bar")
    }
}

private struct CommandResultList: View {
    let model: LifeboatModel
    let state: CommandBarState

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(state.sections, id: \.section) { section in
                        CommandSectionHeader(title: section.section.title)
                            .frame(height: CommandBarMetrics.sectionHeight)
                        ForEach(section.results) { result in
                            CommandResultRow(result: result, isSelected: result.id == state.selectedResult?.id) {
                                model.selectCommandBarResult(id: result.id)
                            } onRun: {
                                Task { await model.run { try await model.performCommandBarResult(result) } }
                            }
                            .frame(height: CommandBarMetrics.rowHeight)
                            .id(result.id)
                        }
                    }
                }
                .padding(.vertical, CommandBarMetrics.listPadding)
            }
            .scrollIndicators(.never)
            .onChange(of: state.selectedResult?.id) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }
}

private struct CommandSectionHeader: View {
    let title: String
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        Text(title)
            .font(type.section)
            .foregroundStyle(theme.textTertiary.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.horizontal, LBSpacing.xl)
            .padding(.bottom, LBSpacing.xs)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct CommandResultRow: View {
    let result: CommandBarResult
    let isSelected: Bool
    let onHover: () -> Void
    let onRun: () -> Void
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        HStack(spacing: LBSpacing.l) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(result.title).font(type.result).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                if !result.subtitle.isEmpty {
                    Text(result.subtitle).font(type.caption).foregroundStyle(theme.textTertiary.color)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: LBSpacing.m)
            if let detail = result.detail, !detail.isEmpty {
                Text(detail).font(type.caption).foregroundStyle(theme.textSecondary.color).lineLimit(1)
            }
            if let shortcut = result.shortcut {
                KeyCaps(display: shortcut.displayString, spoken: shortcut.spokenString)
            }
        }
        .padding(.horizontal, LBSpacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: LBRadius.row + 1, style: .continuous)
            .fill(isSelected ? theme.well.mixed(with: theme.accent, theme.isDark ? 0.22 : 0.12).color : .clear))
        .overlay {
            if isSelected, theme.isHighContrast {
                RoundedRectangle(cornerRadius: LBRadius.row + 1, style: .continuous)
                    .strokeBorder(theme.textPrimary.color, lineWidth: 1.5)
            }
        }
        .padding(.horizontal, LBSpacing.m)
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onHover { if $0 { onHover() } }
        .onTapGesture(perform: onRun)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(result.accessibilityLabel)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onRun)
    }

    @ViewBuilder private var icon: some View {
        let side: CGFloat = 26
        switch result.target {
        case .tab, .parkedTab, .item, .archiveEntry:
            ZStack(alignment: .bottomTrailing) {
                SiteIcon(title: result.title, url: result.subtitle.contains("://") ? result.subtitle : "https://\(result.subtitle)",
                         side: side)
                if let badge {
                    Image(systemName: badge)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(width: 13, height: 13)
                        .background(Circle().fill(theme.window.color))
                        .offset(x: 4, y: 4)
                }
            }
            .frame(width: side, height: side)
        case .command, .space, .openAddress, .searchWeb:
            Image(systemName: glyph)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: side, height: side)
                .background(RoundedRectangle(cornerRadius: side * 0.3, style: .continuous).fill(theme.well.color))
        }
    }

    /// A small mark on the icon of a row that is not an open tab.
    private var badge: String? {
        switch result.target {
        case .item: return "pin.fill"
        case .archiveEntry: return "archivebox.fill"
        case .parkedTab: return "moon.zzz.fill"
        default: return nil
        }
    }

    private var glyph: String {
        switch result.target {
        case .command: return "command"
        case .space: return "square.stack.3d.up.fill"
        case .openAddress: return "arrow.up.right"
        case .searchWeb: return "magnifyingglass"
        default: return "circle"
        }
    }
}

/// The line at the bottom: what Return and Option-Return do for the highlighted row.
private struct CommandFooter: View {
    let result: CommandBarResult?
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        HStack(spacing: LBSpacing.xl) {
            if let result {
                hint(keys: "↩", spoken: "Return", text: result.returnHint)
                if let alternate = result.alternateHint {
                    hint(keys: "⌥↩", spoken: "Option Return", text: alternate)
                }
            }
            Spacer(minLength: 0)
            hint(keys: "esc", spoken: "Escape", text: "Close")
        }
        .padding(.horizontal, LBSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.well.color(opacity: 0.6))
    }

    private func hint(keys: String, spoken: String, text: String) -> some View {
        HStack(spacing: LBSpacing.s) {
            KeyCaps(display: keys, spoken: spoken)
            Text(text).font(type.caption).foregroundStyle(theme.textSecondary.color).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The search field. It is an AppKit field so that it can take the keyboard the instant the panel
/// appears and so that the arrow keys, Return, Option-Return and Escape are read exactly, without
/// waiting on SwiftUI's focus system. Each keystroke goes straight to the model.
struct CommandField: NSViewRepresentable {
    let model: LifeboatModel
    /// The model's query. Typing sets it to what the field holds, so the two differ only when
    /// the model changed it by itself: the bar opened empty, or opened with a query given.
    let query: String
    let ink: NSColor
    let placeholderInk: NSColor

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> CommandTextField {
        let field = CommandTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20, weight: .regular)
        field.delegate = context.coordinator
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Search tabs, pinned items, the archive and actions")
        field.stringValue = query
        return field
    }

    func updateNSView(_ field: CommandTextField, context: Context) {
        field.textColor = ink
        field.placeholderAttributedString = NSAttributedString(
            string: "Search tabs and actions, or type an address",
            attributes: [.foregroundColor: placeholderInk, .font: NSFont.systemFont(ofSize: 20, weight: .regular)])
        if field.stringValue != query {
            field.stringValue = query
            field.currentEditor()?.selectedRange = NSRange(location: (query as NSString).length, length: 0)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        let model: LifeboatModel

        init(model: LifeboatModel) {
            self.model = model
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            model.setCommandBarQuery(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let model = self.model
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                model.moveCommandBarSelection(by: -1)
            case #selector(NSResponder.moveDown(_:)):
                model.moveCommandBarSelection(by: 1)
            case #selector(NSResponder.insertNewline(_:)):
                Task { await model.run { try await model.submitCommandBar() } }
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), #selector(NSResponder.insertLineBreak(_:)):
                // Option-Return (and Control-Return).
                Task { await model.run { try await model.submitCommandBar(alternate: true) } }
            case #selector(NSResponder.cancelOperation(_:)):
                model.closeCommandBar()
            default:
                return false
            }
            return true
        }
    }
}

/// A text field that takes the keyboard as soon as it is in a window.
final class CommandTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }
}
