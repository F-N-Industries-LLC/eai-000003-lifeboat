import AppKit
import CoreGraphics
import Foundation
import QuartzCore

// Following a window frame by frame while it is dragged or resized.
//
// The Accessibility API's moved and resized notifications are coalesced while the user drags a
// window: they arrive a few times a second, and for some windows only when the drag ends. Window
// utilities that keep something glued to another app's window (Rectangle, Moom, SupaSidebar)
// therefore sample the window's frame at the display's refresh rate for as long as it is moving,
// and stop as soon as it has been still for a moment, so nothing runs while the window is idle.
//
// The frame is read from the window server (`CGWindowListCopyWindowInfo` for one window number):
// that is where a drag actually happens, it needs no Accessibility, and it does not wait on the
// browser's main thread the way an Accessibility read does. The window's number is found once by
// matching its Accessibility frame and process against the window server's list. When no number
// can be found (or the window server's frame turns out not to be the window's), the frame is read
// through Accessibility instead.

/// Something that calls back once per display refresh until invalidated.
@MainActor
protocol FrameTicker: AnyObject {
    func invalidate()
    /// The window is now around `frame` (top-left coordinates): tick at the rate of its display.
    func retarget(near frame: WindowFrame)
}

/// Reads window frames from the window server.
@MainActor
protocol WindowServerBounds {
    /// The window server's number for the window of `processIdentifier` at `frame`; nil when there
    /// is no such window or more than one could be it.
    func windowNumber(processIdentifier: Int32, matching frame: WindowFrame) -> UInt32?
    /// Where window `number` is now, in top-left coordinates; nil when it is gone.
    func bounds(ofWindow number: UInt32) -> WindowFrame?
}

/// What live tracking needs of the system; the tests give a pretend clock, mouse and display.
@MainActor
struct LiveTrackingEnvironment {
    /// Seconds, monotonic (`CACurrentMediaTime`).
    var now: @MainActor () -> Double
    /// Whether any mouse button is held down now.
    var mouseButtonsDown: @MainActor () -> Bool
    /// Starts a ticker on the display showing `frame`.
    var makeTicker: @MainActor (_ near: WindowFrame?, _ tick: @escaping @MainActor () -> Void) -> any FrameTicker
    var windowServer: (any WindowServerBounds)?
    /// Calls `handler` with the pointer position (top-left coordinates) whenever the left mouse
    /// button goes down in another app. Returns something to pass to `removeMouseDownWatch`.
    var watchMouseDown: @MainActor (_ handler: @escaping @MainActor (CGPoint) -> Void) -> Any?
    var removeMouseDownWatch: @MainActor (Any) -> Void

    static var system: LiveTrackingEnvironment {
        LiveTrackingEnvironment(
            now: { CACurrentMediaTime() },
            mouseButtonsDown: { NSEvent.pressedMouseButtons != 0 },
            makeTicker: { frame, tick in DisplayLinkTicker(near: frame, tick: tick) },
            windowServer: SystemWindowServerBounds(),
            watchMouseDown: { handler in
                NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
                    // The pointer in global top-left coordinates, as Accessibility and the window server use.
                    let point = CGEvent(source: nil)?.location ?? .zero
                    MainActor.assumeIsolated { handler(point) }
                }
            },
            removeMouseDownWatch: { NSEvent.removeMonitor($0) })
    }
}

/// Samples one window's frame at the display's rate while it moves.
@MainActor
final class LiveFrameTracker {
    /// How long the window must be still, with no mouse button held, before sampling stops.
    static let stillInterval = 0.25
    /// A button held with the window still this long is not a drag of the window (text being
    /// selected, a long press): sampling stops; the next move notification starts it again.
    static let heldStillInterval = 1.5

    enum Source: String {
        case windowServer = "cg"
        case accessibility = "ax"
    }

    private let environment: LiveTrackingEnvironment
    /// Reads the frame through Accessibility.
    private let readAccessibility: @MainActor () -> WindowFrame?
    private let processIdentifier: Int32
    /// A sample that differs from the one before: the frame, and when and how it was read.
    private let onSample: @MainActor (WindowFrame, Double, Source) -> Void
    /// Sampling stopped; the frame it ended at.
    private let onSettle: @MainActor (WindowFrame) -> Void

    private var ticker: (any FrameTicker)?
    private var last: WindowFrame?
    private var lastChange = 0.0
    private var changed = false
    private var settleWanted = false
    private var serverNumber: UInt32?

    /// True while sampling.
    var isTracking: Bool { ticker != nil }
    /// Samples taken in this run, for the tests and the trace.
    private(set) var ticks = 0

    init(environment: LiveTrackingEnvironment, processIdentifier: Int32,
         readAccessibility: @escaping @MainActor () -> WindowFrame?,
         onSample: @escaping @MainActor (WindowFrame, Double, Source) -> Void,
         onSettle: @escaping @MainActor (WindowFrame) -> Void) {
        self.environment = environment
        self.processIdentifier = processIdentifier
        self.readAccessibility = readAccessibility
        self.onSample = onSample
        self.onSettle = onSettle
    }

    /// Starts sampling, or keeps going if it already is. `frame` is the frame last reported.
    /// - Parameter reportsSettle: send a settle even if nothing changes (the window was already
    ///   seen to move, by a notification).
    func begin(from frame: WindowFrame?, reportsSettle: Bool) {
        lastChange = environment.now()
        if reportsSettle { settleWanted = true }
        guard ticker == nil else { return }
        last = frame ?? last
        // Looked up now, from the frame just read, before the window has gone anywhere else.
        if serverNumber == nil, let last { resolveServerNumber(for: last) }
        changed = false
        ticks = 0
        ticker = environment.makeTicker(last) { [weak self] in self?.tick() }
    }

    /// Stops sampling without a settle (the window was minimised, closed or swapped).
    func stop() {
        ticker?.invalidate()
        ticker = nil
        settleWanted = false
    }

    /// The followed window changed: forget its window-server number.
    func reset(to frame: WindowFrame?) {
        stop()
        last = frame
        serverNumber = nil
        // A window just attached is at rest: the best moment to find it in the window server's list.
        if let frame { resolveServerNumber(for: frame) }
    }

    private func resolveServerNumber(for frame: WindowFrame) {
        serverNumber = environment.windowServer?.windowNumber(processIdentifier: processIdentifier, matching: frame)
    }

    /// The frame last reported.
    var lastFrame: WindowFrame? { last }

    /// One display refresh.
    func tick() {
        guard ticker != nil else { return }
        ticks += 1
        let now = environment.now()
        guard let (frame, source) = read() else {
            // The window is gone or unreadable; whatever ends it is reported by its own notification.
            stop()
            return
        }
        if frame != last {
            let movedDisplay = last.map { !Self.sameDisplayArea($0, frame) } ?? true
            last = frame
            lastChange = now
            changed = true
            onSample(frame, now, source)
            if movedDisplay { ticker?.retarget(near: frame) }
            return
        }
        let still = now - lastChange
        let held = environment.mouseButtonsDown()
        guard still >= Self.stillInterval, !held || still >= Self.heldStillInterval else { return }
        finish()
    }

    private func finish() {
        let report = changed || settleWanted
        ticker?.invalidate()
        ticker = nil
        settleWanted = false
        guard report else { return }
        // The window server's frame is checked against Accessibility's once, at rest: if they
        // disagree, the number found was not this window's, and it is not used again.
        var final = last
        if serverNumber != nil, let accessibility = readAccessibility(), let seen = last,
           max(abs(accessibility.x - seen.x), abs(accessibility.y - seen.y),
               abs(accessibility.width - seen.width), abs(accessibility.height - seen.height)) > 1 {
            serverNumber = nil
            final = accessibility
            last = accessibility
            onSample(accessibility, environment.now(), .accessibility)
        }
        if let final { onSettle(final) }
    }

    private func read() -> (WindowFrame, Source)? {
        if let server = environment.windowServer {
            if let number = serverNumber {
                if let frame = server.bounds(ofWindow: number) { return (frame, .windowServer) }
                serverNumber = nil
            }
        }
        return readAccessibility().map { ($0, .accessibility) }
    }

    /// Roughly whether two frames are on the same display: their centres are within a few points.
    /// Only used to decide when to look again for the display to tick with.
    private static func sameDisplayArea(_ a: WindowFrame, _ b: WindowFrame) -> Bool {
        abs((a.x + a.width / 2) - (b.x + b.width / 2)) < 200 && abs((a.y + a.height / 2) - (b.y + b.height / 2)) < 200
    }
}

// MARK: - The real system

/// `CGWindowListCopyWindowInfo` for one window. Bounds come in global top-left coordinates, the
/// same as Accessibility's, and need no permission (only window titles would).
struct SystemWindowServerBounds: WindowServerBounds {
    func windowNumber(processIdentifier: Int32, matching frame: WindowFrame) -> UInt32? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var matches: [UInt32] = []
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? Int32) == processIdentifier,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? UInt32,
                  let bounds = Self.frame(info) else { continue }
            if abs(bounds.x - frame.x) <= 1, abs(bounds.y - frame.y) <= 1,
               abs(bounds.width - frame.width) <= 1, abs(bounds.height - frame.height) <= 1 {
                matches.append(number)
            }
        }
        // Two windows of the same process at the same frame (Chromium keeps helper windows) cannot
        // be told apart this way: Accessibility is used instead.
        return matches.count == 1 ? matches[0] : nil
    }

    func bounds(ofWindow number: UInt32) -> WindowFrame? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]],
              let info = list.first, (info[kCGWindowNumber as String] as? UInt32) == number else { return nil }
        return Self.frame(info)
    }

    private static func frame(_ info: [String: Any]) -> WindowFrame? {
        guard let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: dictionary) else { return nil }
        return WindowFrame(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }
}

/// Ticks with the refresh of one display (`NSScreen.displayLink`, macOS 14), the one showing the
/// window, so a 120 Hz display is followed at 120 Hz and a 60 Hz one at 60.
@MainActor
final class DisplayLinkTicker: NSObject, FrameTicker {
    private var link: CADisplayLink?
    private var screen: NSScreen?
    private let tick: @MainActor () -> Void

    init(near frame: WindowFrame?, tick: @escaping @MainActor () -> Void) {
        self.tick = tick
        super.init()
        attach(to: frame.flatMap(Self.screen(showing:)) ?? NSScreen.main ?? NSScreen.screens.first)
    }

    func retarget(near frame: WindowFrame) {
        guard let wanted = Self.screen(showing: frame), wanted != screen else { return }
        attach(to: wanted)
    }

    func invalidate() {
        link?.invalidate()
        link = nil
    }

    private func attach(to screen: NSScreen?) {
        link?.invalidate()
        link = nil
        self.screen = screen
        guard let screen else { return }
        let link = screen.displayLink(target: self, selector: #selector(fire))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func fire(_ link: CADisplayLink) {
        tick()
    }

    /// The display with the largest part of `frame` (top-left coordinates), else the nearest.
    static func screen(showing frame: WindowFrame) -> NSScreen? {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return nil }
        let rect = NSRect(x: frame.x, y: primary.frame.maxY - frame.y - frame.height, width: frame.width, height: frame.height)
        var best: (screen: NSScreen, area: CGFloat)?
        for screen in screens {
            let overlap = screen.frame.intersection(rect)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > (best?.area ?? 0) { best = (screen, area) }
        }
        if let best { return best.screen }
        let centre = NSPoint(x: rect.midX, y: rect.midY)
        return screens.min { distance($0.frame, centre) < distance($1.frame, centre) }
    }

    private static func distance(_ rect: NSRect, _ point: NSPoint) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}
