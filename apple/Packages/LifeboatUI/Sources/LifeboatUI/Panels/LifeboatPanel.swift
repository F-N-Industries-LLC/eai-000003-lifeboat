import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// The panel every floating Lifeboat surface lives in: borderless, drawn entirely by its content,
/// able to take the keyboard without making Lifeboat the active app, and visible on every desktop
/// and over a browser window that is in full screen.
public final class LifeboatPanel: NSPanel {
    /// Escape, when nothing inside the panel took it.
    public var onCancel: (@MainActor () -> Void)?
    /// False for a panel that must never take the keyboard.
    public var takesKeyboard = true

    public enum Kind {
        /// The sidebar: stays up, can be moved and resized.
        case sidebar
        /// The command bar and pickers: above everything, gone when the user looks elsewhere.
        case transient
    }

    public init(kind: Kind, contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: kind == .sidebar ? [.borderless, .nonactivatingPanel, .resizable] : [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        // Shown on every desktop, and over a browser window that is in full screen.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        switch kind {
        case .sidebar:
            level = .floating
            isMovableByWindowBackground = false
            minSize = NSSize(width: SidebarDocking.minimumWidth, height: 320)
            maxSize = NSSize(width: SidebarDocking.maximumWidth, height: 10_000)
        case .transient:
            level = .modalPanel
            isMovable = false
        }
    }

    override public var canBecomeKey: Bool { takesKeyboard }
    override public var canBecomeMain: Bool { false }

    override public func cancelOperation(_ sender: Any?) {
        if let onCancel { onCancel() } else { super.cancelOperation(sender) }
    }
}

/// The rounded, opaque surface a borderless panel's content is drawn on. A panel has no frame of
/// its own, so the content clips itself and draws its own edge.
public struct PanelSurface: ViewModifier {
    @Environment(\.lbTheme) private var theme
    public var radius: CGFloat
    public var fill: (LifeboatTheme) -> RGB

    public init(radius: CGFloat = LBRadius.panel, fill: @escaping (LifeboatTheme) -> RGB = { $0.base }) {
        self.radius = radius
        self.fill = fill
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(fill(theme).color)
            .clipShape(shape)
            .overlay(shape.strokeBorder(theme.textPrimary.color(opacity: theme.isHighContrast ? 0.5 : (theme.isDark ? 0.16 : 0.1)),
                                        lineWidth: 1))
    }
}

public extension View {
    /// Clips a panel's content to the panel shape and draws its edge.
    func panelSurface(radius: CGFloat = LBRadius.panel, fill: @escaping (LifeboatTheme) -> RGB = { $0.base }) -> some View {
        modifier(PanelSurface(radius: radius, fill: fill))
    }
}

/// A hosting view for panel content: it takes the first click (a click on a row acts at once,
/// even while another app is active) and never adds a safe area of its own.
public final class PanelHostingView<Content: View>: NSHostingView<Content> {
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public required init(rootView: Content) {
        super.init(rootView: rootView)
        if #available(macOS 14.0, *) { sizingOptions = [] }
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("PanelHostingView is created in code")
    }
}

/// Remembers where each window was, per mode, on this Mac. Kept with the rest of the device's
/// state in the data folder, so demo mode and tests never touch the user's own preferences.
@MainActor
public struct PanelFrameStore {
    private let store: DocumentStore

    public init(store: DocumentStore) {
        self.store = store
    }

    private func key(_ name: String) -> String { "panelFrame.\(name)" }

    public func frame(for name: String) -> NSRect? {
        guard let text = store.device.preferences[key(name)]?.stringValue else { return nil }
        let rect = NSRectFromString(text)
        return rect.width >= 1 && rect.height >= 1 ? rect : nil
    }

    public func save(_ frame: NSRect, for name: String) {
        let text = NSStringFromRect(frame)
        let key = key(name)
        store.updateDevice { $0.preferences[key] = .string(text) }
    }

    /// The saved frame if it is still on a screen, moved back on screen if it is not.
    public func frame(for name: String, fittingIn screens: [NSRect]) -> NSRect? {
        guard var frame = frame(for: name) else { return nil }
        guard !screens.isEmpty else { return frame }
        if screens.contains(where: { $0.intersects(frame.insetBy(dx: 40, dy: 40)) }) { return frame }
        let screen = screens[0]
        frame.origin.x = min(max(screen.minX + 20, frame.origin.x), screen.maxX - frame.width - 20)
        frame.origin.y = min(max(screen.minY + 20, frame.origin.y), screen.maxY - frame.height - 20)
        return frame
    }
}

/// The screens, as the panel layer needs them. The demo and the tests give fixed ones.
public struct ScreenGeometry: Sendable {
    /// The frame of the main display (the one with the menu bar), in AppKit coordinates.
    public var primary: @MainActor @Sendable () -> NSRect
    /// The usable part of every display.
    public var visibleFrames: @MainActor @Sendable () -> [NSRect]
    /// The usable part of the display the pointer is on.
    public var underPointer: @MainActor @Sendable () -> NSRect

    public init(primary: @escaping @MainActor @Sendable () -> NSRect,
                visibleFrames: @escaping @MainActor @Sendable () -> [NSRect],
                underPointer: @escaping @MainActor @Sendable () -> NSRect) {
        self.primary = primary
        self.visibleFrames = visibleFrames
        self.underPointer = underPointer
    }

    public static let system = ScreenGeometry(
        primary: { NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900) },
        visibleFrames: { NSScreen.screens.map(\.visibleFrame) },
        underPointer: {
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? NSScreen.screens.first
            return screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        })

    /// One display of a fixed size, for the demo's pictures and the tests.
    public static func fixed(width: CGFloat = 1728, height: CGFloat = 1117) -> ScreenGeometry {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let visible = NSRect(x: 0, y: 0, width: width, height: height - 38)
        return ScreenGeometry(primary: { frame }, visibleFrames: { [visible] }, underPointer: { visible })
    }

    /// Turns a frame in the drivers' coordinates (origin at the top left of the main display, y
    /// growing downwards) into AppKit's (origin at the bottom left, y growing upwards).
    @MainActor
    public func appKitRect(from frame: WindowFrame) -> NSRect {
        let height = primary().height
        return NSRect(x: frame.x, y: Double(height) - frame.y - frame.height, width: frame.width, height: frame.height)
    }
}
