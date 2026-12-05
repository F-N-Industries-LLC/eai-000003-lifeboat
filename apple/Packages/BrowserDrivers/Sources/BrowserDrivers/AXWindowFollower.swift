import AppKit
import ApplicationServices
import Foundation

/// The real window follower: an `AXObserver` on the browser process.
///
/// Costs nothing while the window is still: the Accessibility API pushes a notification when the
/// window moves, resizes, is minimised, closes or loses the focus, and nothing is polled. Once the
/// window starts to move (a notification, or the left button going down on its title bar or an
/// edge), `startFollowing` samples its frame at the display's refresh rate until it has been still
/// for a moment (see `LiveFrameTracker`), so whatever follows it moves with it frame by frame.
public final class AXWindowFollower: WindowFollower, Sendable {
    private let backend: any AccessibilityBackend
    /// Live sampling for `startFollowing`; nil samples nothing (the stream of `follow` never does).
    private let tracking: (@MainActor @Sendable () -> LiveTrackingEnvironment?)

    public init() {
        backend = SystemAccessibilityBackend()
        tracking = { LiveTrackingEnvironment.system }
    }

    init(backend: any AccessibilityBackend, tracking: @escaping @MainActor @Sendable () -> LiveTrackingEnvironment? = { nil }) {
        self.backend = backend
        self.tracking = tracking
    }

    /// Delivers events directly on the main actor and samples live while the window moves.
    @MainActor
    public func startFollowing(processIdentifier: Int32, target: WindowFollowTarget,
                               onEvent: @escaping @MainActor (WindowFollowEvent) -> Void) -> any WindowFollowing {
        let session = WindowFollowSession(
            backend: backend, processIdentifier: processIdentifier, target: target, tracking: tracking(),
            emit: onEvent, finish: {})
        // Started on the next turn of the main run loop, so the caller holds the handle before the
        // first event arrives.
        Task { @MainActor [weak session] in session?.start() }
        return session
    }

    public func accessibilityStatus() -> AccessibilityAccess {
        backend.isTrusted(prompt: false) ? .trusted : .notTrusted
    }

    @discardableResult
    public func requestAccessibility() -> AccessibilityAccess {
        backend.isTrusted(prompt: true) ? .trusted : .notTrusted
    }

    public func follow(processIdentifier: Int32, target: WindowFollowTarget) -> AsyncStream<WindowFollowEvent> {
        let backend = backend
        return AsyncStream { continuation in
            let holder = SessionHolder()
            Task { @MainActor in
                // The consumer may already have gone away.
                guard !holder.isDropped else { return }
                let session = WindowFollowSession(
                    backend: backend, processIdentifier: processIdentifier, target: target,
                    emit: { continuation.yield($0) }, finish: { continuation.finish() })
                holder.session = session
                session.start()
            }
            continuation.onTermination = { _ in
                Task { @MainActor in
                    holder.isDropped = true
                    holder.session?.stop()
                    holder.session = nil
                }
            }
        }
    }

    /// Only ever touched on the main actor.
    private final class SessionHolder: @unchecked Sendable {
        var session: WindowFollowSession?
        var isDropped = false
    }
}

// MARK: - The seam to the Accessibility API

/// A window of the observed process, as a number the backend hands out. The same window always gets the same number.
struct AXWindowToken: Hashable, Sendable {
    let number: Int
}

enum AccessibilityNotification: Sendable {
    case moved, resized, minimized, deminimized, destroyed
    case focusedWindowChanged
    case applicationTerminated
}

/// One observed process.
@MainActor
protocol AccessibilitySession: AnyObject {
    func focusedWindow() -> AXWindowToken?
    func windows() -> [AXWindowToken]
    func frame(of window: AXWindowToken) -> WindowFrame?
    func isMinimized(_ window: AXWindowToken) -> Bool
    /// Start receiving this window's notifications. False when the window is already gone.
    func observe(_ window: AXWindowToken) -> Bool
    func stopObserving(_ window: AXWindowToken)
    func invalidate()
    /// Moves and resizes a window; the frame it ended at, nil when it cannot be moved.
    func setFrame(of window: AXWindowToken, to frame: WindowFrame) -> WindowFrame?
    /// What kind of window it is; nil when that cannot be read.
    func traits(of window: AXWindowToken) -> WindowTraits?
    /// Moves a window without resizing it.
    func setPosition(of window: AXWindowToken, x: Double, y: Double)
}

extension AccessibilitySession {
    func setPosition(of window: AXWindowToken, x: Double, y: Double) {}
    func setFrame(of window: AXWindowToken, to frame: WindowFrame) -> WindowFrame? { nil }
    func traits(of window: AXWindowToken) -> WindowTraits? { nil }
}

/// What the follower needs of the Accessibility API, so its logic can be tested without the API.
protocol AccessibilityBackend: Sendable {
    func isTrusted(prompt: Bool) -> Bool
    /// Starts observing a process. `handler` is called on the main actor; the token is nil for
    /// notifications about the process as a whole.
    @MainActor
    func openSession(processIdentifier: Int32,
                     handler: @escaping @MainActor (AccessibilityNotification, AXWindowToken?) -> Void) -> (any AccessibilitySession)?
}

// MARK: - The follower's logic

@MainActor
final class WindowFollowSession: WindowFollowing {
    private let backend: any AccessibilityBackend
    private let processIdentifier: Int32
    private let target: WindowFollowTarget
    private let emit: @MainActor (WindowFollowEvent) -> Void
    private let finish: @Sendable () -> Void
    private let tracking: LiveTrackingEnvironment?
    private var session: (any AccessibilitySession)?
    private var followed: AXWindowToken?
    private var ended = false
    private var tracker: LiveFrameTracker?
    private var mouseWatch: Any?
    /// The followed window's frame in the last report.
    private var reported: WindowFrame?
    /// The last frame this follower itself gave a window, and until when its echo is expected.
    private var ownWrite: (window: AXWindowToken, frame: WindowFrame, until: Double)?

    /// How far, in points, a window's frame may be from the frame asked for and still be that window.
    static let frameTolerance = 6.0
    /// How far below a window's top edge the left button going down may start a drag of it: the
    /// title bar and tab strip (Safari's toolbar and tab bar are about 90 points).
    static let grabBand = 96.0
    /// How far around a window's edges the left button going down may start a resize.
    static let edgeBand = 8.0
    /// How long after this follower moved a window the window's own notifications of that move are expected.
    static let ownWriteEcho = 0.5

    private(set) var lastSampleTime: Double?
    private(set) var lastSampleSource: String?

    init(backend: any AccessibilityBackend, processIdentifier: Int32, target: WindowFollowTarget,
         tracking: LiveTrackingEnvironment? = nil,
         emit: @escaping @MainActor (WindowFollowEvent) -> Void, finish: @escaping @Sendable () -> Void) {
        self.backend = backend
        self.processIdentifier = processIdentifier
        self.target = target
        self.tracking = tracking
        self.emit = emit
        self.finish = finish
    }

    func start() {
        guard !ended else { return }
        guard backend.isTrusted(prompt: false) else { return end(.notTrusted) }
        guard let session = backend.openSession(processIdentifier: processIdentifier, handler: { [weak self] notification, window in
            self?.handle(notification, window)
        }) else { return end(.processGone) }
        self.session = session

        if let tracking {
            tracker = LiveFrameTracker(
                environment: tracking, processIdentifier: processIdentifier,
                readAccessibility: { [weak self] in self?.followedFrame() },
                onSample: { [weak self] frame, time, source in self?.sampled(frame, at: time, source: source) },
                onSettle: { [weak self] frame in self?.settled(frame) })
            mouseWatch = tracking.watchMouseDown { [weak self] point in self?.mouseWentDown(at: point) }
        }

        switch target {
        case .focusedWindow:
            // No window right now is fine: the first one to take the focus is reported.
            if let window = session.focusedWindow() { attach(window, announce: true) }
        case .window(let frame):
            guard let window = closestWindow(to: frame, in: session) else { return end(.windowNotFound) }
            attach(window, announce: true)
        }
    }

    /// The consumer went away.
    func stop() {
        guard !ended else { return }
        ended = true
        tearDown()
        finish()
    }

    private func end(_ reason: WindowFollowStopReason) {
        guard !ended else { return }
        ended = true
        tearDown()
        emit(.stopped(reason))
        finish()
    }

    private func tearDown() {
        tracker?.stop()
        tracker = nil
        if let mouseWatch, let tracking { tracking.removeMouseDownWatch(mouseWatch) }
        mouseWatch = nil
        if let followed { session?.stopObserving(followed) }
        followed = nil
        session?.invalidate()
        session = nil
    }

    private func attach(_ window: AXWindowToken, announce: Bool) {
        guard let session else { return }
        if let followed, followed != window { session.stopObserving(followed) }
        guard session.observe(window) else {
            followed = nil
            reported = nil
            tracker?.reset(to: nil)
            return
        }
        followed = window
        let frame = session.frame(of: window)
        reported = frame
        tracker?.reset(to: frame)
        guard announce else { return }
        if session.isMinimized(window) {
            emit(.minimized)
        } else if let frame {
            emit(.attached(frame))
        }
    }

    private func closestWindow(to frame: WindowFrame, in session: any AccessibilitySession) -> AXWindowToken? {
        var best: (window: AXWindowToken, distance: Double)?
        for window in session.windows() {
            guard let candidate = session.frame(of: window) else { continue }
            let distance = max(abs(candidate.x - frame.x), abs(candidate.y - frame.y),
                               abs(candidate.width - frame.width), abs(candidate.height - frame.height))
            if distance <= Self.frameTolerance, distance < (best?.distance ?? .infinity) {
                best = (window, distance)
            }
        }
        return best?.window
    }

    private func followedFrame() -> WindowFrame? {
        guard let followed else { return nil }
        return session?.frame(of: followed)
    }

    /// Reports a frame as a move or a resize, against the frame reported before.
    private func report(_ frame: WindowFrame) {
        let resized = reported.map { $0.width != frame.width || $0.height != frame.height } ?? false
        reported = frame
        emit(resized ? .resized(frame) : .moved(frame))
    }

    // MARK: Live sampling

    private func sampled(_ frame: WindowFrame, at time: Double, source: LiveFrameTracker.Source) {
        guard !ended else { return }
        lastSampleTime = time
        lastSampleSource = source.rawValue
        report(frame)
    }

    private func settled(_ frame: WindowFrame) {
        guard !ended else { return }
        reported = frame
        emit(.settled(frame))
    }

    /// The left button went down somewhere: on the followed window's title bar or an edge, a drag
    /// or a resize may be starting, and the window is sampled until it is still again.
    private func mouseWentDown(at point: CGPoint) {
        guard !ended, followed != nil, let frame = reported, let tracker else { return }
        let x = Double(point.x), y = Double(point.y)
        let edge = Self.edgeBand
        guard x >= frame.x - edge, x <= frame.x + frame.width + edge,
              y >= frame.y - edge, y <= frame.y + frame.height + edge else { return }
        let onTop = y <= frame.y + Self.grabBand
        let onEdge = x <= frame.x + edge || x >= frame.x + frame.width - edge || y >= frame.y + frame.height - edge
        guard onTop || onEdge else { return }
        tracker.begin(from: frame, reportsSettle: false)
    }

    // MARK: WindowFollowing

    func cancel() { stop() }

    var windowNumber: Int? { followed?.number }

    func traits(ofWindow number: Int) -> WindowTraits? {
        session?.traits(of: AXWindowToken(number: number))
    }

    func frame(ofWindow number: Int) -> WindowFrame? {
        session?.frame(of: AXWindowToken(number: number))
    }

    func setFrame(_ frame: WindowFrame, ofWindow number: Int) -> WindowFrame? {
        guard !ended, let session else { return nil }
        let window = AXWindowToken(number: number)
        guard let result = session.setFrame(of: window, to: frame) else { return nil }
        ownWrite = (window, result, (tracking?.now() ?? 0) + Self.ownWriteEcho)
        if window == followed {
            reported = result
            tracker?.reset(to: result)
        }
        return result
    }

    func moveWindow(_ number: Int, toX x: Double, y: Double) {
        guard !ended, let session else { return }
        let window = AXWindowToken(number: number)
        session.setPosition(of: window, x: x, y: y)
        if window == followed, var frame = reported {
            frame.x = x
            frame.y = y
            reported = frame
            ownWrite = (window, frame, (tracking?.now() ?? 0) + Self.ownWriteEcho)
        }
    }

    func beginLiveTracking() {
        guard !ended, followed != nil else { return }
        tracker?.begin(from: reported, reportsSettle: true)
    }

    /// True for a notification that only echoes a move this follower made itself.
    private func isOwnEcho(_ window: AXWindowToken, _ frame: WindowFrame?) -> Bool {
        guard let ownWrite, ownWrite.window == window else { return false }
        if let tracking, tracking.now() > ownWrite.until {
            self.ownWrite = nil
            return false
        }
        return frame == ownWrite.frame
    }

    // MARK: Notifications

    private func handle(_ notification: AccessibilityNotification, _ window: AXWindowToken?) {
        guard !ended, let session else { return }
        switch notification {
        case .applicationTerminated:
            end(.processGone)

        case .focusedWindowChanged:
            let focused = session.focusedWindow()
            switch target {
            case .focusedWindow:
                // A dialog, sheet, bubble or other window that is not a standard window (a download
                // box, a save panel, a sign-in prompt) is passing: the follower stays with the
                // window it had, and nothing is reported.
                if let focused, focused != followed, session.traits(of: focused).map({ !$0.isStandard }) ?? false {
                    return
                }
                if focused != followed {
                    if let focused {
                        attach(focused, announce: false)
                    } else {
                        if let followed { session.stopObserving(followed) }
                        followed = nil
                        reported = nil
                        tracker?.reset(to: nil)
                    }
                }
                emit(.focusedWindowChanged(focused.flatMap { session.frame(of: $0) }, isFollowedWindow: focused != nil))
            case .window:
                emit(.focusedWindowChanged(focused.flatMap { session.frame(of: $0) },
                                           isFollowedWindow: focused != nil && focused == followed))
            }

        case .moved, .resized, .minimized, .deminimized, .destroyed:
            guard let window, window == followed else { return }
            switch notification {
            case .moved, .resized:
                if let tracker {
                    // While sampling, the window server's frame is newer than this notification's.
                    guard !tracker.isTracking else {
                        tracker.begin(from: nil, reportsSettle: true)
                        return
                    }
                    guard let frame = session.frame(of: window), !isOwnEcho(window, frame) else { return }
                    lastSampleTime = nil
                    if frame != reported { report(frame) }
                    tracker.begin(from: frame, reportsSettle: true)
                } else if let frame = session.frame(of: window) {
                    reported = frame
                    emit(notification == .moved ? .moved(frame) : .resized(frame))
                }
            case .minimized:
                tracker?.stop()
                emit(.minimized)
            case .deminimized:
                if let frame = session.frame(of: window) {
                    reported = frame
                    tracker?.reset(to: frame)
                    emit(.restored(frame))
                }
            case .destroyed:
                tracker?.reset(to: nil)
                session.stopObserving(window)
                followed = nil
                reported = nil
                emit(.closed)
                if case .window = target {
                    // The one window this follower was for is gone.
                    ended = true
                    tearDown()
                    finish()
                }
            default:
                break
            }
        }
    }
}

// MARK: - The real Accessibility API

struct SystemAccessibilityBackend: AccessibilityBackend {
    func isTrusted(prompt: Bool) -> Bool {
        // "AXTrustedCheckOptionPrompt" is the value of kAXTrustedCheckOptionPrompt.
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @MainActor
    func openSession(processIdentifier: Int32,
                     handler: @escaping @MainActor (AccessibilityNotification, AXWindowToken?) -> Void) -> (any AccessibilitySession)? {
        SystemAccessibilitySession(processIdentifier: processIdentifier, handler: handler)
    }
}

@MainActor
final class SystemAccessibilitySession: AccessibilitySession {
    private let processIdentifier: Int32
    private let application: AXUIElement
    private let handler: @MainActor (AccessibilityNotification, AXWindowToken?) -> Void
    private var observer: AXObserver?
    private var elements: [AXWindowToken: AXUIElement] = [:]
    private var nextNumber = 1
    private var terminationToken: (any NSObjectProtocol)?

    private static let windowNotifications: [(String, AccessibilityNotification)] = [
        (kAXMovedNotification, .moved),
        (kAXResizedNotification, .resized),
        (kAXWindowMiniaturizedNotification, .minimized),
        (kAXWindowDeminiaturizedNotification, .deminimized),
        (kAXUIElementDestroyedNotification, .destroyed),
    ]

    init?(processIdentifier: Int32, handler: @escaping @MainActor (AccessibilityNotification, AXWindowToken?) -> Void) {
        self.processIdentifier = processIdentifier
        self.application = AXUIElementCreateApplication(processIdentifier)
        self.handler = handler

        var created: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, context in
            guard let context else { return }
            // Delivered on the main run loop, where the observer's source was added.
            let name = notification as String
            let session = Unmanaged<SystemAccessibilitySession>.fromOpaque(context).takeUnretainedValue()
            nonisolated(unsafe) let element = element
            MainActor.assumeIsolated { session.received(name, element) }
        }
        guard AXObserverCreate(processIdentifier, callback, &created) == .success, let created else { return nil }
        observer = created
        // Common modes, so notifications still arrive while a menu is open or a drag is being tracked.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        // Every Accessibility call runs on the main thread: a browser that hangs must not hang
        // Lifeboat for the default six seconds.
        AXUIElementSetMessagingTimeout(application, 0.5)

        let context = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverAddNotification(created, application, kAXFocusedWindowChangedNotification as CFString, context) == .success else {
            invalidate()
            return nil
        }

        let watched = processIdentifier
        terminationToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard application?.processIdentifier == watched else { return }
            MainActor.assumeIsolated { self?.handler(.applicationTerminated, nil) }
        }
    }

    private func received(_ name: String, _ element: AXUIElement) {
        if name == kAXFocusedWindowChangedNotification {
            handler(.focusedWindowChanged, nil)
            return
        }
        guard let notification = Self.windowNotifications.first(where: { $0.0 == name })?.1 else { return }
        let window = token(for: element)
        handler(notification, window)
        // A window keeps its number for as long as it exists, so one that was moved can be put back.
        if notification == .destroyed { elements[window] = nil }
    }

    private func token(for element: AXUIElement) -> AXWindowToken {
        if let known = elements.first(where: { CFEqual($0.value, element) }) { return known.key }
        let token = AXWindowToken(number: nextNumber)
        nextNumber += 1
        elements[token] = element
        return token
    }

    private func copyAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    func focusedWindow() -> AXWindowToken? {
        guard let value = copyAttribute(application, kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return token(for: unsafeDowncast(value, to: AXUIElement.self))
    }

    func windows() -> [AXWindowToken] {
        guard let value = copyAttribute(application, kAXWindowsAttribute), let list = value as? [AXUIElement] else { return [] }
        return list.map(token(for:))
    }

    func frame(of window: AXWindowToken) -> WindowFrame? {
        guard let element = elements[window],
              let positionValue = copyAttribute(element, kAXPositionAttribute),
              let sizeValue = copyAttribute(element, kAXSizeAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(positionValue, to: AXValue.self), .cgPoint, &position),
              AXValueGetValue(unsafeDowncast(sizeValue, to: AXValue.self), .cgSize, &size) else { return nil }
        // Accessibility positions are measured from the top left of the main display, as WindowFrame is.
        return WindowFrame(x: position.x, y: position.y, width: size.width, height: size.height)
    }

    func isMinimized(_ window: AXWindowToken) -> Bool {
        guard let element = elements[window], let value = copyAttribute(element, kAXMinimizedAttribute) else { return false }
        return (value as? Bool) ?? false
    }

    func observe(_ window: AXWindowToken) -> Bool {
        guard let observer, let element = elements[window] else { return false }
        let context = Unmanaged.passUnretained(self).toOpaque()
        var attached = false
        for (name, _) in Self.windowNotifications {
            let result = AXObserverAddNotification(observer, element, name as CFString, context)
            if result == .success || result == .notificationAlreadyRegistered { attached = true }
        }
        return attached
    }

    func stopObserving(_ window: AXWindowToken) {
        guard let observer, let element = elements[window] else { return }
        for (name, _) in Self.windowNotifications {
            AXObserverRemoveNotification(observer, element, name as CFString)
        }
    }

    func setFrame(of window: AXWindowToken, to frame: WindowFrame) -> WindowFrame? {
        guard let element = elements[window] else { return nil }
        var position = CGPoint(x: frame.x, y: frame.y)
        var size = CGSize(width: frame.width, height: frame.height)
        guard let positionValue = AXValueCreate(.cgPoint, &position), let sizeValue = AXValueCreate(.cgSize, &size) else { return nil }
        // Position, size, position: a window growing towards a screen edge may be held back by the
        // edge until it has moved, and the size may move it; the second position puts it right.
        let moved = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, positionValue)
        let sized = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, positionValue)
        guard moved == .success || sized == .success else { return nil }
        return self.frame(of: window)
    }

    func setPosition(of window: AXWindowToken, x: Double, y: Double) {
        guard let element = elements[window] else { return }
        var position = CGPoint(x: x, y: y)
        guard let value = AXValueCreate(.cgPoint, &position) else { return }
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }

    func traits(of window: AXWindowToken) -> WindowTraits? {
        guard let element = elements[window] else { return nil }
        let subrole = copyAttribute(element, kAXSubroleAttribute) as? String
        let fullScreen = (copyAttribute(element, "AXFullScreen") as? Bool) ?? false
        return WindowTraits(isStandard: subrole == (kAXStandardWindowSubrole as String), isFullScreen: fullScreen)
    }

    func invalidate() {
        if let terminationToken {
            NSWorkspace.shared.notificationCenter.removeObserver(terminationToken)
            self.terminationToken = nil
        }
        if let observer {
            AXObserverRemoveNotification(observer, application, kAXFocusedWindowChangedNotification as CFString)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            self.observer = nil
        }
        elements.removeAll()
    }
}
