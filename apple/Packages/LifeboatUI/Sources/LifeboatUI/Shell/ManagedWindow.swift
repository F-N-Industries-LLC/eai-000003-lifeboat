import AppKit
import SwiftUI

/// An ordinary titled window around SwiftUI content, for the windows that live beside the
/// model's panels: setup, settings, the import windows and the pairing question. It remembers its
/// place when given a frame key, and tells its owner when the user closes it.
@MainActor
public final class ManagedWindow: NSObject, NSWindowDelegate {
    public let window: NSWindow
    /// Called when the user closes the window (not when the owner does).
    public var onUserClose: (@MainActor () -> Void)?
    private let frames: PanelFrameStore?
    private let frameKey: String?
    private var isClosingProgrammatically = false

    public init<Content: View>(title: String, size: NSSize, resizable: Bool = false, minimumSize: NSSize? = nil,
                               frameKey: String? = nil, frames: PanelFrameStore? = nil, screens: ScreenGeometry = .system,
                               floats: Bool = false, @ViewBuilder content: () -> Content) {
        var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { mask.insert(.resizable) }
        let screen = screens.underPointer()
        var frame = NSRect(x: (screen.midX - size.width / 2).rounded(), y: (screen.midY - size.height / 2 + screen.height * 0.05).rounded(),
                           width: size.width, height: size.height)
        if let frameKey, let frames, let saved = frames.frame(for: frameKey, fittingIn: screens.visibleFrames()) {
            frame = resizable ? saved : NSRect(origin: saved.origin, size: size)
        }
        window = NSWindow(contentRect: frame, styleMask: mask, backing: .buffered, defer: true)
        self.frames = frames
        self.frameKey = frameKey
        super.init()
        window.title = title
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        if let minimumSize { window.contentMinSize = minimumSize }
        if floats {
            window.level = .floating
            window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        }
        let hosting = NSHostingView(rootView: content())
        hosting.autoresizingMask = [.width, .height]
        hosting.sizingOptions = []
        window.contentView = hosting
        window.setFrame(frame, display: false)
        window.delegate = self
    }

    public var isVisible: Bool { window.isVisible }

    /// Shows the window. `activates` brings Lifeboat forward and gives the window the keyboard;
    /// false only orders it in (the snapshot harness and the tests).
    public func show(activates: Bool) {
        if activates {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }

    /// Closes the window without calling `onUserClose`.
    public func close() {
        guard window.isVisible || window.contentView != nil else { return }
        isClosingProgrammatically = true
        remember()
        window.orderOut(nil)
        isClosingProgrammatically = false
    }

    private func remember() {
        guard let frameKey, let frames else { return }
        frames.save(window.frame, for: frameKey)
    }

    public func windowWillClose(_ notification: Notification) {
        remember()
        guard !isClosingProgrammatically else { return }
        onUserClose?()
    }

    public func windowDidMove(_ notification: Notification) { remember() }
    public func windowDidEndLiveResize(_ notification: Notification) { remember() }
}
