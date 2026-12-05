import AppKit
import LifeboatCore
import SwiftUI

/// The sections of the settings window, in the order the sidebar lists them.
public enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general, browsers, spaces, sidebar, miniWindow, routing, shortcuts, archive, backup, pairing, features, about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "General"
        case .browsers: return "Browsers"
        case .spaces: return "Spaces"
        case .sidebar: return "Sidebar"
        case .miniWindow: return "Mini Window"
        case .routing: return "Link Routing"
        case .shortcuts: return "Shortcuts"
        case .archive: return "Archive"
        case .backup: return "Backup"
        case .pairing: return "Extension Pairing"
        case .features: return "Features"
        case .about: return "About"
        }
    }

    public var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .browsers: return "macwindow.on.rectangle"
        case .spaces: return "square.stack.3d.up"
        case .sidebar: return "sidebar.left"
        case .miniWindow: return "macwindow"
        case .routing: return "arrow.triangle.branch"
        case .shortcuts: return "keyboard"
        case .archive: return "archivebox"
        case .backup: return "externaldrive"
        case .pairing: return "puzzlepiece.extension"
        case .features: return "switch.2"
        case .about: return "info.circle"
        }
    }

    /// The section a command's pane opens at.
    public init(_ pane: SettingsPane?) {
        switch pane {
        case nil, .general?: self = .general
        case .browsers?: self = .browsers
        case .miniWindow?: self = .miniWindow
        case .routing?: self = .routing
        case .shortcuts?: self = .shortcuts
        case .archive?: self = .archive
        case .backup?: self = .backup
        case .pairing?: self = .pairing
        case .features?: self = .features
        }
    }
}

/// Everything the settings panes reach besides the model.
@MainActor
@Observable
public final class SettingsContext {
    public var section: SettingsSection = .general
    /// The Space whose editor the Spaces pane shows.
    public var selectedSpace: SpaceID?

    public let model: LifeboatModel
    public let system: SystemServices
    public let newTab: NewTabTakeover
    public let sidebar: SidebarPanelController
    public let imports: ImportCoordinator
    public let hotKeys: GlobalShortcutController
    public let shortcuts: ShortcutsPaneState
    public let rules: RuleEditorState
    /// The archive-clearing question, while it is asked.
    public private(set) var archiveClear: ArchiveClearRequest?
    /// A sentence to show after something went wrong in a pane.
    public private(set) var problem: String?

    public init(model: LifeboatModel, system: SystemServices, newTab: NewTabTakeover, sidebar: SidebarPanelController,
                imports: ImportCoordinator, hotKeys: GlobalShortcutController) {
        self.model = model
        self.system = system
        self.newTab = newTab
        self.sidebar = sidebar
        self.imports = imports
        self.hotKeys = hotKeys
        shortcuts = ShortcutsPaneState(model: model)
        rules = RuleEditorState(model: model)
        shortcuts.onRecordingChanged = { [weak hotKeys] recording in hotKeys?.isSuspended = recording }
    }

    /// Runs a change and shows its error in the pane instead of an alert.
    public func attempt(_ change: () throws -> Void) {
        do {
            try change()
            problem = nil
        } catch {
            problem = LifeboatModel.describe(error)
        }
    }

    public func attempt(_ change: () async throws -> Void) async {
        do {
            try await change()
            problem = nil
        } catch {
            problem = LifeboatModel.describe(error)
        }
    }

    public func dismissProblem() { problem = nil }

    // MARK: Archive

    public func requestClearArchive() async {
        await attempt { archiveClear = try await model.requestClearArchive() }
    }

    public func confirmClearArchive() async {
        guard let request = archiveClear else { return }
        archiveClear = nil
        await attempt { _ = try await model.confirmClearArchive(request) }
    }

    public func cancelClearArchive() {
        archiveClear = nil
        model.cancelClearArchive()
    }

    // MARK: Starting at login

    public var startsAtLogin: Bool { system.loginItem.status == .enabled || system.loginItem.status == .needsApproval }

    public func setStartsAtLogin(_ on: Bool) {
        attempt { try system.loginItem.setEnabled(on) }
        loginItemRevision += 1
    }

    /// Changes whenever the login item was changed, so views that read it redraw.
    public private(set) var loginItemRevision = 0

    public static let loginItemsSettingsURL = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
}

/// The settings window: a list of sections on the left, the section's settings on the right.
public struct SettingsView: View {
    @Bindable var context: SettingsContext

    public init(context: SettingsContext) {
        self.context = context
    }

    public static let size = NSSize(width: 900, height: 620)
    /// The smallest the user can make the window: tall enough for the Space editor in Spaces
    /// (526 pt) to keep its margins.
    public static let minimumSize = NSSize(width: 860, height: 540)

    public var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false) {
            HStack(spacing: 0) {
                SettingsSidebar(selection: $context.section)
                    .frame(width: 200)
                Divider()
                VStack(spacing: 0) {
                    if let problem = context.problem {
                        HStack {
                            NoteLine(text: problem, tone: .problem)
                            Spacer()
                            Button("OK") { context.dismissProblem() }
                        }
                        .padding(.horizontal, LBSpacing.xl)
                        .padding(.top, 34)
                    }
                    SettingsDetail(context: context)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// The list of sections. Drawn by hand rather than as a sidebar List, so that it looks the same
/// in an inactive window and in the snapshots, which cannot draw vibrancy.
private struct SettingsSidebar: View {
    @Binding var selection: SettingsSection
    @Environment(\.lbTheme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsSection.allCases) { section in
                    let isSelected = section == selection
                    Button {
                        selection = section
                    } label: {
                        HStack(spacing: LBSpacing.m) {
                            Image(systemName: section.symbol)
                                .font(.system(size: 13))
                                .frame(width: 20)
                                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                            Text(section.title)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, LBSpacing.m)
                        .frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? Color.accentColor : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(section.title)
                    .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
                }
            }
            .padding(.horizontal, LBSpacing.m)
            .padding(.top, 40)
        }
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5).ignoresSafeArea())
        // Up and down move between sections, as in System Settings.
        .onKeyPress(.upArrow) { move(by: -1) }
        .onKeyPress(.downArrow) { move(by: 1) }
    }

    private func move(by step: Int) -> KeyPress.Result {
        let all = SettingsSection.allCases
        guard let index = all.firstIndex(of: selection) else { return .ignored }
        selection = all[(index + step + all.count) % all.count]
        return .handled
    }
}

private struct SettingsDetail: View {
    let context: SettingsContext

    var body: some View {
        Group {
            switch context.section {
            case .general: GeneralPane(context: context)
            case .browsers: BrowsersPane(context: context)
            case .spaces: SpacesPane(context: context)
            case .sidebar: SidebarPane(context: context)
            case .miniWindow: MiniWindowPane(context: context)
            case .routing: RoutingPane(context: context)
            case .shortcuts: ShortcutsPane(context: context)
            case .archive: ArchivePane(context: context)
            case .backup: BackupPane(context: context)
            case .pairing: PairingPane(context: context)
            case .features: FeaturesPane(context: context)
            case .about: AboutPane(context: context)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// A pane's heading: the header of a grouped form's first section, or, with `standalone`, the
/// top of a pane drawn without a form (Spaces, Link Routing, Shortcuts).
struct PaneHeader: View {
    /// The margin of a pane drawn without a form: the same as a grouped form's own.
    static let margin: CGFloat = 20

    let title: String
    let text: String?
    /// A form already insets its section headers; a pane without one needs the margin here.
    var standalone = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if let text {
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, standalone ? 18 : 0)
        .padding(.bottom, standalone ? 0 : LBSpacing.xs)
        .padding(.horizontal, standalone ? Self.margin : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shows the settings window when the model asks for it (`Panel.settings`), at the pane asked for.
@MainActor
public final class SettingsWindowController {
    public let context: SettingsContext
    public private(set) var window: ManagedWindow?
    public var activates = true

    private let model: LifeboatModel
    private let screens: ScreenGeometry
    private let frames: PanelFrameStore

    public init(context: SettingsContext, screens: ScreenGeometry) {
        self.context = context
        self.model = context.model
        self.screens = screens
        frames = PanelFrameStore(store: context.model.store)
    }

    /// Opens the window at a section, or brings it forward.
    public func show(_ section: SettingsSection? = nil) {
        if let section { context.section = section }
        context.newTab.recheckAccess()
        context.system.nativeHost.reload()
        Task { await model.refreshDefaultBrowser() }
        if let window {
            window.show(activates: activates)
            return
        }
        let context = self.context
        let made = ManagedWindow(title: "Lifeboat Settings", size: SettingsView.size, resizable: true,
                                 minimumSize: SettingsView.minimumSize, frameKey: "settings", frames: frames,
                                 screens: screens) {
            SettingsView(context: context)
        }
        made.onUserClose = { [weak self] in
            // A recorder still listening stops, so the hot keys come back.
            self?.context.shortcuts.stopRecording()
            self?.window = nil
        }
        window = made
        made.show(activates: activates)
    }

    public func close() {
        context.shortcuts.stopRecording()
        window?.close()
        window = nil
    }
}
