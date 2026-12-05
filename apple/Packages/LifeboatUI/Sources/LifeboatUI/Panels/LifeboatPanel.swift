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

    /// How many times the panel's size changed, which is when its content is laid out again.
    /// Moving it without resizing costs no layout; the docked sidebar relies on that while it
    /// follows a window frame by frame.
    public private(set) var sizeChangeCount = 0

    override public func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if frameRect.size != frame.size { sizeChangeCount += 1 }
        super.setFrame(frameRect, display: flag)
    }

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
///
/// Two coordinate systems meet here. The drivers and the Accessibility API measure from the top
/// left of the main display (the one with the menu bar), y growing downwards; AppKit measures from
/// its bottom left, y growing upwards. Both are global: a display to the left of the main one has
/// negative x in both, and one above it has negative y in the drivers' and y past the main
/// display's height in AppKit's. x is the same number in both; only y is turned over, around the
/// main display's top edge, whatever the sizes of the other displays.
public struct ScreenGeometry: Sendable {
    /// One display, in AppKit coordinates.
    public struct Display: Equatable, Sendable {
        public var frame: NSRect
        /// The part not taken by the menu bar and the Dock.
        public var visibleFrame: NSRect
        public var scale: CGFloat

        public init(frame: NSRect, visibleFrame: NSRect, scale: CGFloat = 2) {
            self.frame = frame
            self.visibleFrame = visibleFrame
            self.scale = scale
        }
    }

    /// The frame of the main display (the one with the menu bar), in AppKit coordinates.
    public var primary: @MainActor @Sendable () -> NSRect
    /// The usable part of every display.
    public var visibleFrames: @MainActor @Sendable () -> [NSRect]
    /// The usable part of the display the pointer is on.
    public var underPointer: @MainActor @Sendable () -> NSRect
    /// Every display, the main one first.
    public var displays: @MainActor @Sendable () -> [Display]

    public init(primary: @escaping @MainActor @Sendable () -> NSRect,
                visibleFrames: @escaping @MainActor @Sendable () -> [NSRect],
                underPointer: @escaping @MainActor @Sendable () -> NSRect) {
        self.primary = primary
        self.visibleFrames = visibleFrames
        self.underPointer = underPointer
        // Only the usable parts are known: each stands for its whole display.
        self.displays = { visibleFrames().map { Display(frame: $0, visibleFrame: $0) } }
    }

    /// Displays given whole; the first is the main one.
    public init(displays: @escaping @MainActor @Sendable () -> [Display],
                underPointer: (@MainActor @Sendable () -> NSRect)? = nil) {
        self.displays = displays
        self.primary = { displays().first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900) }
        self.visibleFrames = { displays().map(\.visibleFrame) }
        self.underPointer = underPointer ?? { displays().first?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875) }
    }

    public static let system = ScreenGeometry(
        displays: { NSScreen.screens.map { Display(frame: $0.frame, visibleFrame: $0.visibleFrame, scale: $0.backingScaleFactor) } },
        underPointer: {
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? NSScreen.screens.first
            return screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        })

    /// One display of a fixed size, for the demo's pictures and the tests.
    public static func fixed(width: CGFloat = 1728, height: CGFloat = 1117) -> ScreenGeometry {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let visible = NSRect(x: 0, y: 0, width: width, height: height - 38)
        return ScreenGeometry(displays: { [Display(frame: frame, visibleFrame: visible)] }, underPointer: { visible })
    }

    /// Fixed displays, the main one first, for the tests.
    public static func arranged(_ displays: [Display]) -> ScreenGeometry {
        ScreenGeometry(displays: { displays })
    }

    /// Turns a frame in the drivers' coordinates (origin at the top left of the main display, y
    /// growing downwards) into AppKit's (origin at the bottom left, y growing upwards).
    @MainActor
    public func appKitRect(from frame: WindowFrame) -> NSRect {
        let top = primary().maxY
        return NSRect(x: frame.x, y: Double(top) - frame.y - frame.height, width: frame.width, height: frame.height)
    }

    /// The other way: an AppKit rectangle in the drivers' coordinates.
    @MainActor
    public func windowFrame(from rect: NSRect) -> WindowFrame {
        let top = primary().maxY
        return WindowFrame(x: Double(rect.minX), y: Double(top - rect.maxY), width: Double(rect.width), height: Double(rect.height))
    }

    /// The display a window (AppKit coordinates) is on: the one with the largest part of it, else
    /// the nearest. Not the first one it touches: a window across two displays belongs to the one
    /// that shows most of it, which is also the one macOS shows it on when displays have separate Spaces.
    @MainActor
    public func display(for rect: NSRect) -> Display? {
        Self.display(for: rect, among: displays())
    }

    static func display(for rect: NSRect, among displays: [Display]) -> Display? {
        var best: (display: Display, area: CGFloat)?
        for display in displays {
            let overlap = display.frame.intersection(rect)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > 0, area > (best?.area ?? 0) { best = (display, area) }
        }
        if let best { return best.display }
        let centre = NSPoint(x: rect.midX, y: rect.midY)
        return displays.min { distance($0.frame, centre) < distance($1.frame, centre) }
    }

    private static func distance(_ rect: NSRect, _ point: NSPoint) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}
