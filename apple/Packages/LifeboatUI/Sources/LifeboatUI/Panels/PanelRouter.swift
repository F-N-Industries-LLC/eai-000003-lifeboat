import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// A panel the model can ask for, without what it carries.
public enum PanelKind: String, Hashable, Sendable, CaseIterable {
    case archive, settings, miniWindowSearch, spaceEditor, spacePicker, tabPicker, arcImport, backupExport, backupImport

    public init(_ panel: Panel) {
        switch panel {
        case .archive: self = .archive
        case .settings: self = .settings
        case .miniWindowSearch: self = .miniWindowSearch
        case .spaceEditor: self = .spaceEditor
        case .spacePicker: self = .spacePicker
        case .tabPicker: self = .tabPicker
        case .arcImport: self = .arcImport
        case .backupExport: self = .backupExport
        case .backupImport: self = .backupImport
        }
    }
}

/// How a requested panel is shown.
public struct PanelPresentation {
    public enum Style: Equatable {
        /// An ordinary window with a title bar. `frameKey` remembers its size and position.
        case window(resizable: Bool, frameKey: String?)
        /// A small floating window with a title bar that stays above the browser.
        case utility
        /// A borderless panel in the middle of the screen that closes when the user looks elsewhere.
        case transient
    }

    public var title: String
    public var size: NSSize
    public var style: Style
    public var content: AnyView

    public init<Content: View>(title: String, size: NSSize, style: Style, @ViewBuilder content: () -> Content) {
        self.title = title
        self.size = size
        self.style = style
        self.content = AnyView(content())
    }
}

/// Shows the window that matches `model.panel` and closes it when the model moves on. Each kind
/// of panel is registered with a function that builds its content; the engineers who add setup,
/// settings and import register theirs here, and nothing else in the shell changes.
@MainActor
public final class PanelRouter: NSObject, NSWindowDelegate {
    public typealias Presenter = @MainActor (LifeboatModel, Panel) -> PanelPresentation?

    /// The window showing now, and the panel it shows.
    public private(set) var window: NSWindow?
    public private(set) var showing: Panel?
    /// False keeps windows from taking the keyboard and from activating the app (the snapshot harness).
    public var activates = true
    /// Called for a panel nobody registered. The default dismisses it, so the model is never left
    /// waiting on a window that does not exist.
    public var unhandled: @MainActor (Panel) -> Void

    private let model: LifeboatModel
    private let screens: ScreenGeometry
    private let frames: PanelFrameStore
    private var presenters: [PanelKind: Presenter] = [:]
    private var loop: ObservationLoop?
    private var isClosingProgrammatically = false

    public init(model: LifeboatModel, screens: ScreenGeometry = .system) {
        self.model = model
        self.screens = screens
        self.frames = PanelFrameStore(store: model.store)
        self.unhandled = { [weak model] _ in model?.dismissPanel() }
        super.init()
        registerBuiltIn()
    }

    /// Says how one kind of panel is shown. Registering again replaces the earlier presenter.
    public func register(_ kind: PanelKind, _ presenter: @escaping Presenter) {
        presenters[kind] = presenter
    }

    public func isRegistered(_ kind: PanelKind) -> Bool { presenters[kind] != nil }

    /// What `panel` would be shown as, without showing it: the layout tests measure its content
    /// against its size. Settings hands itself to its own window, so it has none.
    func presentation(for panel: Panel) -> PanelPresentation? {
        if case .settings = panel { return nil }
        return presenters[PanelKind(panel)]?(model, panel)
    }

    public func start() {
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        closeWindow()
    }

    /// Brings the window in line with `model.panel`.
    public func sync() {
        let wanted = model.panel
        guard wanted != showing else { return }
        closeWindow()
        guard let wanted else { return }
        guard let presenter = presenters[PanelKind(wanted)], let presentation = presenter(model, wanted) else {
            unhandled(wanted)
            return
        }
        showing = wanted
        present(presentation)
    }

    private func registerBuiltIn() {
        register(.archive) { model, _ in
            PanelPresentation(title: "Archive", size: NSSize(width: 760, height: 560),
                              style: .window(resizable: true, frameKey: "archive")) {
                ArchiveView(model: model)
            }
        }
        register(.spaceEditor) { model, panel in
            guard case .spaceEditor(let id) = panel else { return nil }
            return PanelPresentation(title: "Edit Space", size: NSSize(width: 460, height: 600), style: .utility) {
                SpaceEditorView(model: model, spaceID: id) { model.dismissPanel() }
            }
        }
        register(.spacePicker) { model, panel in
            guard case .spacePicker(let purpose) = panel else { return nil }
            let height = PickerMetrics.height(rows: model.spaces.count)
            return PanelPresentation(title: "Choose a Space", size: NSSize(width: PickerMetrics.width, height: height),
                                     style: .transient) {
                SpacePickerView(model: model, purpose: purpose)
            }
        }
        register(.tabPicker) { model, panel in
            guard case .tabPicker(let purpose) = panel, case .splitWith(let tab) = purpose else { return nil }
            let height = PickerMetrics.height(rows: max(1, model.splitCandidates(for: tab).count))
            return PanelPresentation(title: "Choose a Tab", size: NSSize(width: PickerMetrics.width, height: height),
                                     style: .transient) {
                TabPickerView(model: model, tab: tab)
            }
        }
        register(.miniWindowSearch) { model, _ in
            PanelPresentation(title: "New Mini Window",
                              size: NSSize(width: PickerMetrics.width, height: MiniWindowSearchView.height), style: .transient) {
                MiniWindowSearchView(model: model)
            }
        }
    }

    // MARK: Windows

    private func present(_ presentation: PanelPresentation) {
        let hosting = PanelHostingView(rootView: presentation.content)
        let window: NSWindow
        let screen = screens.underPointer()
        var frame = NSRect(x: (screen.midX - presentation.size.width / 2).rounded(),
                           y: (screen.midY - presentation.size.height / 2 + screen.height * 0.06).rounded(),
                           width: presentation.size.width, height: presentation.size.height)
        switch presentation.style {
        case .window(let resizable, let frameKey):
            var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            if resizable { mask.insert(.resizable) }
            if let frameKey, let saved = frames.frame(for: frameKey, fittingIn: screens.visibleFrames()) { frame = saved }
            let made = NSWindow(contentRect: frame, styleMask: mask, backing: .buffered, defer: true)
            made.titlebarAppearsTransparent = true
            made.isReleasedWhenClosed = false
            made.identifier = frameKey.map { NSUserInterfaceItemIdentifier($0) }
            made.setFrame(frame, display: false)
            window = made
        case .utility:
            let made = NSPanel(contentRect: frame, styleMask: [.titled, .closable, .fullSizeContentView, .utilityWindow],
                               backing: .buffered, defer: true)
            made.titlebarAppearsTransparent = true
            made.isFloatingPanel = true
            made.hidesOnDeactivate = false
            made.isReleasedWhenClosed = false
            made.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
            window = made
        case .transient:
            let made = LifeboatPanel(kind: .transient, contentRect: frame)
            made.onCancel = { [weak self] in self?.model.dismissPanel() }
            made.takesKeyboard = activates
            window = made
        }
        window.title = presentation.title
        window.delegate = self
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        self.window = window
        if activates {
            if presentation.style != .transient { NSApp.activate(ignoringOtherApps: true) }
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }

    private func closeWindow() {
        guard let window else {
            showing = nil
            return
        }
        isClosingProgrammatically = true
        rememberFrame(of: window)
        window.orderOut(nil)
        window.delegate = nil
        window.contentView = nil
        isClosingProgrammatically = false
        self.window = nil
        showing = nil
    }

    private func rememberFrame(of window: NSWindow) {
        guard let key = window.identifier?.rawValue, !key.isEmpty else { return }
        frames.save(window.frame, for: key)
    }

    /// The user closed the window: the model is told, so the panel is no longer wanted.
    public func windowWillClose(_ notification: Notification) {
        guard !isClosingProgrammatically, let closed = notification.object as? NSWindow, closed === window else { return }
        rememberFrame(of: closed)
        let wasShowing = showing
        window = nil
        showing = nil
        if model.panel == wasShowing { model.dismissPanel() }
    }

    /// A transient panel closes when the user clicks elsewhere.
    public func windowDidResignKey(_ notification: Notification) {
        guard !isClosingProgrammatically, activates, let resigned = notification.object as? NSWindow, resigned === window,
              resigned is LifeboatPanel, model.panel == showing else { return }
        model.dismissPanel()
    }
}

// MARK: - Pickers

enum PickerMetrics {
    static let width: CGFloat = 420
    static let header: CGFloat = 46
    static let row: CGFloat = 40

    static func height(rows: Int) -> CGFloat {
        header + CGFloat(min(8, max(1, rows))) * row + 12
    }
}

/// "Move to Space" and "Open in Space": the Spaces, one click or one digit each.
struct SpacePickerView: View {
    let model: LifeboatModel
    let purpose: SpacePickerPurpose

    var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false) {
            PickerList(title: title) {
                ForEach(Array(model.spaces.enumerated()), id: \.element.id) { index, space in
                    PickerRow(title: space.name, detail: index < 9 ? "\(index + 1)" : nil,
                              accessibilityLabel: "\(space.name), Space \(index + 1)") {
                        SpaceMark(icon: space.icon, colorHex: space.color, name: space.name, side: 24)
                    } action: {
                        Task { await model.run { try await model.chooseSpace(space.id) } }
                    }
                    .keyboardShortcut(index < 9 ? KeyEquivalent(Character("\(index + 1)")) : KeyEquivalent(" "), modifiers: [])
                }
            }
        }
    }

    private var title: String {
        switch purpose {
        case .moveTab: return "Move the tab to…"
        case .openMiniWindow: return "Open in Space…"
        }
    }
}

/// "Split with a chosen tab": the tabs that can share a Split View with this one.
struct TabPickerView: View {
    let model: LifeboatModel
    let tab: TabRef

    var body: some View {
        ThemedRoot(spaceHex: model.activeSpace?.color, isTinted: false) {
            let candidates = model.splitCandidates(for: tab)
            PickerList(title: "Split with…") {
                if candidates.isEmpty {
                    PickerEmptyRow(text: "No other tab in this browser can be split with this one.")
                }
                ForEach(candidates) { candidate in
                    PickerRow(title: candidate.displayTitle, detail: nil,
                              accessibilityLabel: candidate.displayTitle) {
                        SiteIcon(title: candidate.displayTitle, url: candidate.url, side: 24)
                    } action: {
                        Task { await model.run { try await model.chooseTab(candidate.ref) } }
                    }
                }
            }
        }
    }
}

private struct PickerList<Rows: View>: View {
    let title: String
    @ViewBuilder var rows: () -> Rows
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(type.headline)
                .foregroundStyle(theme.textPrimary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LBSpacing.xl)
                .frame(height: PickerMetrics.header)
                .accessibilityAddTraits(.isHeader)
            Hairline()
            ScrollView(.vertical) {
                VStack(spacing: 0) { rows() }.padding(.vertical, 6)
            }
            .scrollIndicators(.never)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .panelSurface(radius: 16) { $0.window }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

private struct PickerEmptyRow: View {
    let text: String
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        Text(text).font(type.row).foregroundStyle(theme.textSecondary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LBSpacing.xl)
            .frame(height: PickerMetrics.row)
    }
}

private struct PickerRow<Icon: View>: View {
    let title: String
    let detail: String?
    let accessibilityLabel: String
    @ViewBuilder var icon: () -> Icon
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        Button(action: action) {
            HStack(spacing: LBSpacing.l) {
                icon()
                Text(title).font(type.result).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                Spacer(minLength: 0)
                if let detail { KeyCaps(display: detail, spoken: detail) }
            }
            .padding(.horizontal, LBSpacing.l)
            .frame(height: PickerMetrics.row - 2)
            .background(RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous).fill(isHovered ? theme.well.color : .clear))
            .padding(.horizontal, LBSpacing.m)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(height: PickerMetrics.row)
        .onHover { isHovered = $0 }
        .accessibilityLabel(accessibilityLabel)
    }
}

/// The search field of an empty mini window (F5 requirement 5): type an address or some words,
/// press Return, and the page opens in a mini window.
struct MiniWindowSearchView: View {
    static let height: CGFloat = 96
    let model: LifeboatModel
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false) {
            MiniWindowSearchBody(model: model, text: $text, isFocused: $isFocused)
        }
    }
}

private struct MiniWindowSearchBody: View {
    let model: LifeboatModel
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: LBSpacing.s) {
            HStack(spacing: LBSpacing.l) {
                Image(systemName: "macwindow.on.rectangle").font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.textTertiary.color).accessibilityHidden(true)
                TextField("Search or type an address", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .foregroundStyle(theme.textPrimary.color)
                    .focused(isFocused)
                    .onSubmit {
                        let entered = text
                        Task { await model.run { _ = try await model.submitMiniWindowSearch(entered) } }
                    }
                    .onExitCommand { model.dismissPanel() }
                    .accessibilityLabel("Search or address for a new mini window")
            }
            Text(hint).font(type.caption).foregroundStyle(theme.textTertiary.color).lineLimit(1)
                .padding(.leading, 34)
        }
        .padding(.horizontal, LBSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .panelSurface(radius: 16) { $0.window }
        .onAppear { isFocused.wrappedValue = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New mini window")
    }

    private var hint: String {
        switch model.miniWindowSearchPreview(text) {
        case .address(let url)?: return "Return opens \(url.host ?? url.absoluteString) in a mini window"
        case .search(let words, _)?: return "Return searches the web for “\(words)” in a mini window"
        case nil: return "Opens in \(model.miniWindowSettings.browserName ?? "your browser") as a mini window"
        }
    }
}
