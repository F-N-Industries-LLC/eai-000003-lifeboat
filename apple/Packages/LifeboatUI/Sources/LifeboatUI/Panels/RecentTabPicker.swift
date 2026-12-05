import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

// The recent-tab picker (build document X9 item 1). Tapping the shortcut (Option-Tab unless the
// user changed it) goes back to the previous tab. Holding the modifier and pressing the key again
// walks back through recently used tabs in a small list; letting go of the modifier switches.
//
// Whether the modifier is still held is read from `NSEvent.modifierFlags`, the state of the
// keyboard's modifier keys, which needs no permission at all: no Accessibility, no event tap. It
// is read only while the picker is up, every 20 ms.

/// How the picker was opened.
public enum RecentTabPickerMode: Equatable, Sendable {
    /// From the shortcut, with its modifiers still held: letting go of them switches.
    case holding(NSEvent.ModifierFlags.RawValue)
    /// From the command bar, a menu or a link: it stays until Return, a click or Escape.
    case sticky
}

/// Shows the picker's panel while `model.recentTabPicker` is set, and turns the release of the
/// modifier into the switch.
@MainActor
public final class RecentTabPickerController {
    /// A quick tap switches without the list ever appearing.
    public var showDelay: TimeInterval = 0.14
    public var pollInterval: TimeInterval = 0.02
    /// The modifier keys held now. Tests replace it.
    public var modifierState: @MainActor () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    /// False keeps the panel from taking the keyboard (the snapshot harness).
    public var takesKeyboard = true

    public let panel: LifeboatPanel
    public private(set) var mode: RecentTabPickerMode?
    public var isShowing: Bool { panel.isVisible }

    private let model: LifeboatModel
    private let screens: ScreenGeometry
    private var loop: ObservationLoop?
    private var poll: Task<Void, Never>?
    private var reveal: Task<Void, Never>?
    private var hosting: PanelHostingView<AnyView>?
    /// The display the list opened on. It stays there while the highlight moves.
    private var screen: NSRect?

    public static let width: CGFloat = 480
    static let rowHeight: CGFloat = 46
    static let headerHeight: CGFloat = 40

    public init(model: LifeboatModel, screens: ScreenGeometry = .system) {
        self.model = model
        self.screens = screens
        panel = LifeboatPanel(kind: .transient, contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200))
        panel.title = "Recent tabs"
        panel.setAccessibilityTitle("Recent tabs")
        panel.onCancel = { [weak model] in model?.cancelRecentTabPicker() }
        let view = AnyView(RecentTabPickerView(model: model))
        let hosting = PanelHostingView(rootView: view)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.hosting = hosting
    }

    public func start() {
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        finish()
    }

    /// The modifiers of the picker's shortcut, as AppKit names them. Empty when it has none.
    public var shortcutModifiers: NSEvent.ModifierFlags {
        guard let shortcut = model.shortcuts.binding(for: CommandCatalog.ID.tabShowRecent)?.shortcut else { return [] }
        var flags: NSEvent.ModifierFlags = []
        if shortcut.modifiers.contains(.control) { flags.insert(.control) }
        if shortcut.modifiers.contains(.option) { flags.insert(.option) }
        if shortcut.modifiers.contains(.shift) { flags.insert(.shift) }
        if shortcut.modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }

    func sync() {
        guard let picker = model.recentTabPicker else {
            finish()
            return
        }
        if mode == nil {
            let needed = shortcutModifiers
            let held = modifierState().intersection(.deviceIndependentFlagsMask)
            if !needed.isEmpty, held.isSuperset(of: needed) {
                mode = .holding(needed.rawValue)
                watchModifiers(needed)
                reveal = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64((self?.showDelay ?? 0) * 1_000_000_000))
                    guard !Task.isCancelled, let self, self.model.recentTabPicker != nil else { return }
                    self.show()
                }
            } else {
                mode = .sticky
                show()
            }
        }
        if panel.isVisible { place(rows: picker.rows.count) }
    }

    /// Reads the modifier keys until the ones the shortcut needs are let go, then switches.
    private func watchModifiers(_ needed: NSEvent.ModifierFlags) {
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64((self?.pollInterval ?? 0.02) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                guard self.model.recentTabPicker != nil else { return }
                if !self.modifierState().isSuperset(of: needed) {
                    self.commit()
                    return
                }
            }
        }
    }

    /// Switches to the highlighted tab.
    public func commit() {
        let model = self.model
        Task { await model.run { _ = try await model.commitRecentTabPicker() } }
    }

    private func show() {
        guard let picker = model.recentTabPicker else { return }
        if !panel.isVisible { screen = screens.underPointer() }
        place(rows: picker.rows.count)
        guard !panel.isVisible else { return }
        panel.takesKeyboard = takesKeyboard
        if takesKeyboard { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    }

    private func place(rows: Int) {
        let height = Self.height(rows: rows)
        let screen = self.screen ?? screens.underPointer()
        self.screen = screen
        let frame = NSRect(x: (screen.midX - Self.width / 2).rounded(), y: (screen.midY - height / 2 + screen.height * 0.08).rounded(),
                           width: Self.width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    public static func height(rows: Int) -> CGFloat {
        headerHeight + CGFloat(max(1, min(LifeboatModel.recentTabPickerLimit, rows))) * rowHeight + 12
    }

    private func finish() {
        poll?.cancel()
        poll = nil
        reveal?.cancel()
        reveal = nil
        mode = nil
        screen = nil
        if panel.isVisible { panel.orderOut(nil) }
    }
}

/// The list: the tab in front first, then the tabs used before it, from every browser and Space.
struct RecentTabPickerView: View {
    let model: LifeboatModel

    var body: some View {
        ThemedRoot(spaceHex: model.activeSpace?.color, isTinted: false) {
            RecentTabPickerBody(model: model)
        }
    }
}

private struct RecentTabPickerBody: View {
    let model: LifeboatModel
    @FocusState private var isFocused: Bool
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        let picker = model.recentTabPicker
        VStack(spacing: 0) {
            HStack {
                Text("Recent tabs").font(type.headline).foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Let go to switch").font(type.caption).foregroundStyle(theme.textTertiary.color)
            }
            .padding(.horizontal, LBSpacing.xl)
            .frame(height: RecentTabPickerController.headerHeight)
            Hairline()
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(Array((picker?.rows ?? []).enumerated()), id: \.element.id) { index, row in
                            RecentTabRowView(row: row, isSelected: index == picker?.selection) {
                                model.selectRecentTab(row.ref)
                            } onChoose: {
                                model.selectRecentTab(row.ref)
                                Task { await model.run { _ = try await model.commitRecentTabPicker() } }
                            }
                            .frame(height: RecentTabPickerController.rowHeight)
                            .id(row.id)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.never)
                .onChange(of: picker?.selection) { _, _ in
                    if let row = model.recentTabPicker?.selectedRow { proxy.scrollTo(row.id) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .panelSurface(radius: 16) { $0.window }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(phases: [.down, .repeat]) { press in
            switch press.key {
            case .downArrow, .tab:
                model.advanceRecentTabPicker(by: press.modifiers.contains(.shift) ? -1 : 1)
            case .upArrow:
                model.advanceRecentTabPicker(by: -1)
            case .return:
                Task { await model.run { _ = try await model.commitRecentTabPicker() } }
            case .escape:
                model.cancelRecentTabPicker()
            default:
                return .ignored
            }
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recent tabs")
    }
}

private struct RecentTabRowView: View {
    let row: RecentTabRow
    let isSelected: Bool
    let onHover: () -> Void
    let onChoose: () -> Void
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        HStack(spacing: LBSpacing.l) {
            SiteIcon(title: row.title, url: row.url, side: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(type.result).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                Text(detail).font(type.caption).foregroundStyle(theme.textTertiary.color).lineLimit(1)
            }
            Spacer(minLength: LBSpacing.m)
            if row.isCurrent {
                Text("Current").font(type.caption).foregroundStyle(theme.textSecondary.color)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(theme.well.color))
            }
        }
        .padding(.horizontal, LBSpacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: LBRadius.row + 1, style: .continuous)
            .fill(isSelected ? theme.well.mixed(with: theme.accent, theme.isDark ? 0.22 : 0.12).color : .clear))
        .overlay {
            if isSelected, theme.isHighContrast {
                RoundedRectangle(cornerRadius: LBRadius.row + 1, style: .continuous).strokeBorder(theme.textPrimary.color, lineWidth: 1.5)
            }
        }
        .padding(.horizontal, LBSpacing.m)
        .contentShape(Rectangle())
        .onHover { if $0 { onHover() } }
        .onTapGesture(perform: onChoose)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onChoose)
    }

    private var detail: String {
        [row.spaceName, row.browserName].compactMap { $0 }.joined(separator: "  ·  ")
    }
}

// MARK: - Open With

/// The Open With chooser when it is asked for outside the command bar (the `tab.openInBrowser`
/// command): a small panel in the middle of the screen. From the command bar the same list is
/// drawn inside the bar itself.
@MainActor
public final class OpenWithChooserController {
    public let panel: LifeboatPanel
    public var takesKeyboard = true
    private let model: LifeboatModel
    private let screens: ScreenGeometry
    private var loop: ObservationLoop?
    /// The display the chooser opened on, kept while it stays open.
    private var screen: NSRect?

    public init(model: LifeboatModel, screens: ScreenGeometry = .system) {
        self.model = model
        self.screens = screens
        panel = LifeboatPanel(kind: .transient, contentRect: NSRect(x: 0, y: 0, width: PickerMetrics.width, height: 200))
        panel.title = "Open With"
        panel.setAccessibilityTitle("Open With")
        panel.onCancel = { [weak model] in model?.cancelOpenWith() }
        let hosting = PanelHostingView(rootView: AnyView(ThemedRoot(spaceHex: nil, isTinted: false) {
            OpenWithChooserView(model: model)
        }))
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
    }

    public func start() { loop = ObservationLoop { [weak self] in self?.sync() } }

    public func stop() {
        loop?.cancel()
        loop = nil
        panel.orderOut(nil)
    }

    func sync() {
        guard let menu = model.openWithMenu, !menu.isFromCommandBar else {
            screen = nil
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        let height = PickerMetrics.height(rows: menu.choices.count)
        let screen = (panel.isVisible ? self.screen : nil) ?? screens.underPointer()
        self.screen = screen
        let frame = NSRect(x: (screen.midX - PickerMetrics.width / 2).rounded(),
                           y: (screen.midY - height / 2 + screen.height * 0.06).rounded(), width: PickerMetrics.width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        guard !panel.isVisible else { return }
        panel.takesKeyboard = takesKeyboard
        if takesKeyboard { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    }
}

/// The choices, keyboard first: arrows move, Return opens, Escape closes with nothing done.
struct OpenWithChooserView: View {
    let model: LifeboatModel
    @FocusState private var isFocused: Bool
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        VStack(spacing: 0) {
            Text("Open “\(model.openWithMenu?.title ?? "")” in…")
                .font(type.headline).foregroundStyle(theme.textPrimary.color).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LBSpacing.xl)
                .frame(height: PickerMetrics.header)
                .accessibilityAddTraits(.isHeader)
            Hairline()
            OpenWithList(model: model).padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .panelSurface(radius: 16) { $0.window }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(phases: [.down, .repeat]) { press in
            switch press.key {
            case .downArrow: model.moveOpenWithSelection(by: 1)
            case .upArrow: model.moveOpenWithSelection(by: -1)
            case .return: Task { await model.run { _ = try await model.commitOpenWith() } }
            case .escape: model.cancelOpenWith()
            default: return .ignored
            }
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open With")
    }
}

/// The rows of the Open With chooser, shared by its panel and the command bar.
struct OpenWithList: View {
    let model: LifeboatModel
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    nonisolated static let rowHeight: CGFloat = 40

    var body: some View {
        let menu = model.openWithMenu
        VStack(spacing: 0) {
            ForEach(Array((menu?.choices ?? []).enumerated()), id: \.element.id) { index, choice in
                let isSelected = index == menu?.selection
                HStack(spacing: LBSpacing.l) {
                    Image(systemName: Self.symbol(for: choice.target))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.well.color))
                    Text(choice.title).font(type.result).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                    if let detail = choice.detail {
                        Text(detail).font(type.caption).foregroundStyle(theme.textTertiary.color).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if isSelected { KeyCaps(display: "↩", spoken: "Return") }
                }
                .padding(.horizontal, LBSpacing.l)
                .frame(height: Self.rowHeight - 2)
                .background(RoundedRectangle(cornerRadius: LBRadius.row + 1, style: .continuous)
                    .fill(isSelected ? theme.well.mixed(with: theme.accent, theme.isDark ? 0.22 : 0.12).color : .clear))
                .padding(.horizontal, LBSpacing.m)
                .frame(height: Self.rowHeight)
                .contentShape(Rectangle())
                .onHover { if $0 { model.selectOpenWithChoice(id: choice.id) } }
                .onTapGesture {
                    model.selectOpenWithChoice(id: choice.id)
                    Task { await model.run { _ = try await model.commitOpenWith() } }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(choice.accessibilityLabel)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction {
                    model.selectOpenWithChoice(id: choice.id)
                    Task { await model.run { _ = try await model.commitOpenWith() } }
                }
            }
        }
    }

    static func symbol(for target: OpenWithTarget) -> String {
        switch target {
        case .miniWindow: return "macwindow.on.rectangle"
        case .browser: return "globe"
        case .profile: return "person.crop.circle"
        }
    }
}
