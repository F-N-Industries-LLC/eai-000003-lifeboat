import AppKit
import ApplicationServices
import Foundation

/// The real window follower: an `AXObserver` on the browser process.
///
/// Costs nothing while the window is still: the Accessibility API pushes a notification when the
/// window moves, resizes, is minimised, closes or loses the focus, and nothing is polled.
public final class AXWindowFollower: WindowFollower, Sendable {
    private let backend: any AccessibilityBackend

    public init() {
        backend = SystemAccessibilityBackend()
    }

    init(backend: any AccessibilityBackend) {
        self.backend = backend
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
final class WindowFollowSession {
    private let backend: any AccessibilityBackend
    private let processIdentifier: Int32
    private let target: WindowFollowTarget
    private let emit: @Sendable (WindowFollowEvent) -> Void
    private let finish: @Sendable () -> Void
    private var session: (any AccessibilitySession)?
    private var followed: AXWindowToken?
    private var ended = false

    /// How far, in points, a window's frame may be from the frame asked for and still be that window.
    static let frameTolerance = 6.0

    init(backend: any AccessibilityBackend, processIdentifier: Int32, target: WindowFollowTarget,
         emit: @escaping @Sendable (WindowFollowEvent) -> Void, finish: @escaping @Sendable () -> Void) {
        self.backend = backend
        self.processIdentifier = processIdentifier
        self.target = target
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
            return
        }
        followed = window
        guard announce else { return }
        if session.isMinimized(window) {
            emit(.minimized)
        } else if let frame = session.frame(of: window) {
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

    private func handle(_ notification: AccessibilityNotification, _ window: AXWindowToken?) {
        guard !ended, let session else { return }
        switch notification {
        case .applicationTerminated:
            end(.processGone)

        case .focusedWindowChanged:
            let focused = session.focusedWindow()
            switch target {
            case .focusedWindow:
                if focused != followed {
                    if let focused {
                        attach(focused, announce: false)
                    } else {
                        if let followed { session.stopObserving(followed) }
                        followed = nil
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
            case .moved:
                if let frame = session.frame(of: window) { emit(.moved(frame)) }
            case .resized:
                if let frame = session.frame(of: window) { emit(.resized(frame)) }
            case .minimized:
                emit(.minimized)
            case .deminimized:
                if let frame = session.frame(of: window) { emit(.restored(frame)) }
            case .destroyed:
                session.stopObserving(window)
                followed = nil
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
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)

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
        handler(notification, token(for: element))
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
        elements[window] = nil
    }

    func invalidate() {
        if let terminationToken {
            NSWorkspace.shared.notificationCenter.removeObserver(terminationToken)
            self.terminationToken = nil
        }
        if let observer {
            AXObserverRemoveNotification(observer, application, kAXFocusedWindowChangedNotification as CFString)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            self.observer = nil
        }
        elements.removeAll()
    }
}
