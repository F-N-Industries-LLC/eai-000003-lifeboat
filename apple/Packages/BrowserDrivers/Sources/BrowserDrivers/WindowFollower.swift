import Foundation

// Following a browser window, for the docked sidebar (F4 requirement 10).
//
// The follower reports where a window is and what happens to it. It owns no panel and moves
// nothing: the sidebar's own code places its panel from the frames reported here.

public enum AccessibilityAccess: String, Sendable {
    /// Lifeboat is allowed under Privacy & Security, Accessibility.
    case trusted
    case notTrusted
}

/// Which window of the browser to follow.
public enum WindowFollowTarget: Equatable, Sendable {
    /// Whichever window of the browser has the focus. When the focus moves to another window, the
    /// follower moves with it.
    case focusedWindow
    /// The window at this frame right now: how a `WindowSnapshot` from a driver is tied to the window
    /// on screen (the two systems share no id). The follower stays with that window until it closes.
    case window(frame: WindowFrame)
}

public enum WindowFollowStopReason: String, Sendable {
    /// Accessibility access is missing, or was taken away.
    case notTrusted
    /// The browser quit, or could not be observed.
    case processGone
    /// No window of the browser is at the frame that was asked for.
    case windowNotFound
}

/// Frames use the driver contract's coordinates: points, origin at the top left of the main display.
public enum WindowFollowEvent: Equatable, Sendable {
    /// The follower has its window. Sent once after `follow`, with the window's frame at that moment.
    case attached(WindowFrame)
    case moved(WindowFrame)
    case resized(WindowFrame)
    case minimized
    /// Back from the Dock.
    case restored(WindowFrame)
    /// The followed window closed.
    case closed
    /// The browser's focus went to another of its windows (nil frame: it has none now).
    /// `isFollowedWindow` says whether that is the window this follower reports on: always true when
    /// following `.focusedWindow` (the follower has already moved to it), and for `.window` true
    /// only when the focus came back to that window.
    case focusedWindowChanged(WindowFrame?, isFollowedWindow: Bool)
    /// Nothing more will be reported. The stream ends after this.
    case stopped(WindowFollowStopReason)
}

/// Reports what happens to one browser window. Behind a protocol so the sidebar's docking code can be
/// tested with `FakeWindowFollower`.
public protocol WindowFollower: Sendable {
    /// Whether Lifeboat may use the Accessibility API. Never shows anything.
    func accessibilityStatus() -> AccessibilityAccess
    /// Asks for Accessibility access. If it is missing, macOS shows its prompt pointing at System
    /// Settings; the answer only changes once the user has switched Lifeboat on there. The caller has
    /// already said in one sentence what the access is for (constitution 7).
    @discardableResult
    func requestAccessibility() -> AccessibilityAccess
    /// Follows a window of the process until the stream is dropped, the window closes (for a
    /// `.window` target) or the process quits. Each call is independent.
    func follow(processIdentifier: Int32, target: WindowFollowTarget) -> AsyncStream<WindowFollowEvent>
}

/// A window follower for tests and previews. Nothing happens until the test says so.
public final class FakeWindowFollower: WindowFollower, @unchecked Sendable {
    public struct FollowRequest: Equatable, Sendable {
        public var processIdentifier: Int32
        public var target: WindowFollowTarget

        public init(processIdentifier: Int32, target: WindowFollowTarget) {
            self.processIdentifier = processIdentifier
            self.target = target
        }
    }

    private struct State {
        var access: AccessibilityAccess
        var accessAfterRequest: AccessibilityAccess
        var initialFrame: WindowFrame?
        var requestCount = 0
        var requests: [FollowRequest] = []
        var streams: [UUID: (pid: Int32, continuation: AsyncStream<WindowFollowEvent>.Continuation)] = [:]
    }

    private let state: Locked<State>

    /// - Parameters:
    ///   - access: what `accessibilityStatus()` answers.
    ///   - accessAfterRequest: what it answers once `requestAccessibility()` has been called.
    ///   - initialFrame: if set, every `follow` starts with `.attached(initialFrame)`.
    public init(access: AccessibilityAccess = .trusted, accessAfterRequest: AccessibilityAccess = .trusted,
                initialFrame: WindowFrame? = nil) {
        state = Locked(State(access: access, accessAfterRequest: accessAfterRequest, initialFrame: initialFrame))
    }

    public func accessibilityStatus() -> AccessibilityAccess { state.withLock { $0.access } }

    @discardableResult
    public func requestAccessibility() -> AccessibilityAccess {
        state.withLock { state in
            state.requestCount += 1
            state.access = state.accessAfterRequest
            return state.access
        }
    }

    public func follow(processIdentifier: Int32, target: WindowFollowTarget) -> AsyncStream<WindowFollowEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            let (trusted, frame): (Bool, WindowFrame?) = state.withLock { state in
                state.requests.append(FollowRequest(processIdentifier: processIdentifier, target: target))
                guard state.access == .trusted else { return (false, nil) }
                state.streams[id] = (processIdentifier, continuation)
                return (true, state.initialFrame)
            }
            guard trusted else {
                continuation.yield(.stopped(.notTrusted))
                continuation.finish()
                return
            }
            if let frame { continuation.yield(.attached(frame)) }
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { $0.streams[id] = nil }
            }
        }
    }

    // MARK: Driving the fake

    /// Delivers an event to everyone following `processIdentifier`, or to every follower when nil.
    /// A `.stopped` event also ends the streams it reaches, as the real follower does.
    public func send(_ event: WindowFollowEvent, toProcess processIdentifier: Int32? = nil) {
        let targets = state.withLock { state in
            state.streams.filter { processIdentifier == nil || $0.value.pid == processIdentifier }
        }
        for (id, target) in targets {
            target.continuation.yield(event)
            if case .stopped = event {
                target.continuation.finish()
                state.withLock { $0.streams[id] = nil }
            }
        }
    }

    public func setAccess(_ access: AccessibilityAccess, afterRequest: AccessibilityAccess? = nil) {
        state.withLock { state in
            state.access = access
            if let afterRequest { state.accessAfterRequest = afterRequest }
        }
    }

    /// Every `follow` call so far, in order.
    public var followRequests: [FollowRequest] { state.withLock { $0.requests } }
    /// Streams that are still being listened to.
    public var activeFollowCount: Int { state.withLock { $0.streams.count } }
    /// How many times access was asked for.
    public var accessRequestCount: Int { state.withLock { $0.requestCount } }
}
