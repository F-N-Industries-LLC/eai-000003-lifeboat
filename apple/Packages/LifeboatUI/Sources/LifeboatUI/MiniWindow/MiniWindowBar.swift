import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// The controls of a live mini window (F5 requirement 4): a small bar that sits on the mini
/// window's top edge with the page, an Open in Space menu and Close. The mini window itself is
/// the browser's own window, which Lifeboat cannot draw into, so the controls are a panel of
/// Lifeboat's own that follows it. The bar shows while the mini window's browser or Lifeboat is
/// in front, and never takes the keyboard from the page.
@MainActor
public final class MiniWindowBarController {
    public private(set) var panel: LifeboatPanel?
    /// The mini window the bar is for now.
    public private(set) var showing: BrowserDriverKit.WindowRef?

    private let model: LifeboatModel
    private let screens: ScreenGeometry
    private let frontmost: FrontmostApp
    private var loop: ObservationLoop?

    public static let height: CGFloat = 40
    public static let width: CGFloat = 380

    public init(model: LifeboatModel, screens: ScreenGeometry, frontmost: FrontmostApp) {
        self.model = model
        self.screens = screens
        self.frontmost = frontmost
    }

    public func start() {
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        close()
    }

    /// The mini window the bar should be on now, or nil.
    public var wanted: MiniWindowState? {
        guard model.isEnabled(.miniWindow), let mini = model.frontMiniWindow else { return nil }
        let bundle = model.connections.first { $0.id == mini.browser }?.descriptor.bundleIdentifier
        guard frontmost.isLifeboat || (bundle != nil && frontmost.bundleIdentifier == bundle) else { return nil }
        return mini
    }

    func sync() {
        guard let mini = wanted else {
            close()
            return
        }
        let frame = barFrame(for: mini)
        if let panel, showing == mini.window {
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            return
        }
        close()
        let made = LifeboatPanel(kind: .transient, contentRect: frame)
        made.takesKeyboard = false
        made.hidesOnDeactivate = false
        let model = self.model
        let window = mini.window
        let hosting = PanelHostingView(rootView: MiniWindowBarView(model: model, window: window))
        hosting.autoresizingMask = [.width, .height]
        made.contentView = hosting
        made.setFrame(frame, display: false)
        made.orderFrontRegardless()
        panel = made
        showing = mini.window
    }

    private func close() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        showing = nil
    }

    /// Centred just above the mini window, inside its top edge when there is no room above. The
    /// window's frame comes from the observed mini window state, so moving or resizing the window
    /// moves the bar with it.
    func barFrame(for mini: MiniWindowState) -> NSRect {
        let windowFrame = screens.appKitRect(from: mini.frame ?? model.nextMiniWindowFrame)
        let visible = screens.visibleFrames().first { $0.intersects(windowFrame) } ?? screens.underPointer()
        let width = min(Self.width, max(240, windowFrame.width))
        var origin = NSPoint(x: windowFrame.midX - width / 2, y: windowFrame.maxY + 6)
        if origin.y + Self.height > visible.maxY { origin.y = windowFrame.maxY - Self.height - 34 }
        origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - width - 4)
        return NSRect(origin: origin, size: NSSize(width: width, height: Self.height)).integral
    }
}

struct MiniWindowBarView: View {
    let model: LifeboatModel
    let window: BrowserDriverKit.WindowRef

    var body: some View {
        ThemedRoot(spaceHex: nil, isTinted: false) {
            MiniWindowBarContent(model: model, window: window)
        }
    }
}

private struct MiniWindowBarContent: View {
    let model: LifeboatModel
    let window: BrowserDriverKit.WindowRef
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        let mini = model.miniWindows.first { $0.window == window }
        HStack(spacing: LBSpacing.m) {
            if let mini {
                SiteIcon(title: mini.title, url: mini.url, side: 18)
                Text(Self.place(of: mini))
                    .font(type.caption.weight(.medium))
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: LBSpacing.s)
                Menu {
                    ForEach(Array(model.spaces.enumerated()), id: \.element.id) { index, space in
                        Button(index < 9 ? "\(space.name)  ⌃\(index + 1)" : space.name) {
                            Task { await model.run { _ = try await model.openMiniWindowInSpace(window, space: space.id) } }
                        }
                    }
                } label: {
                    Label("Open in Space", systemImage: "square.stack.3d.up")
                        .font(type.caption.weight(.semibold))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(model.spaces.isEmpty)
                .help(shortcutHelp)
                .accessibilityLabel("Open this page in a Space")
                IconButton("xmark", label: "Close the mini window") {
                    Task { await model.run { try await model.closeMiniWindow(window) } }
                }
            }
        }
        .padding(.horizontal, LBSpacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelSurface(radius: 12) { $0.window }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mini window controls")
    }

    /// The page's site, which is what a glance needs.
    static func place(of mini: MiniWindowState) -> String {
        if let host = URL(string: mini.url)?.host {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return mini.title
    }

    private var shortcutHelp: String {
        guard let shortcut = model.shortcuts.binding(for: CommandCatalog.ID.miniWindowOpenInSpace)?.shortcut else {
            return "Open this page in a Space"
        }
        return "Open this page in a Space (\(shortcut.displayString))"
    }
}
