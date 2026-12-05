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
    /// The window was moving or being resized (a drag, a zoom) and has now been still for a moment,
    /// at this frame. Sent once at the end of each run of `.moved`/`.resized` reports that the
    /// follower sampled live; a good moment for work that should not run on every frame.
    case settled(WindowFrame)
}

/// What kind of window is followed, for deciding whether it may be moved.
public struct WindowTraits: Equatable, Sendable {
    /// An ordinary document window (`AXStandardWindow`), not a popup, a dialog or a Chromium app-mode
    /// mini window.
    public var isStandard: Bool
    /// In native full screen, on a Space of its own.
    public var isFullScreen: Bool

    public init(isStandard: Bool = true, isFullScreen: Bool = false) {
        self.isStandard = isStandard
        self.isFullScreen = isFullScreen
    }
}

/// A follow in progress whose events are delivered straight on the main actor, with no task hop
/// per event: what the docked sidebar uses so it can move with the window frame by frame.
/// Windows are named by numbers that stay the same for as long as the follow lasts.
@MainActor
public protocol WindowFollowing: AnyObject {
    /// Stops following. No event is delivered after this returns.
    func cancel()
    /// The window followed now, nil when there is none.
    var windowNumber: Int? { get }
    /// What kind of window `number` is; nil when it cannot be told (or it is gone).
    func traits(ofWindow number: Int) -> WindowTraits?
    /// Where window `number` is now.
    func frame(ofWindow number: Int) -> WindowFrame?
    /// Moves and resizes window `number` (one this follow has seen) and answers the frame it ended
    /// at, which may differ when the browser refuses a size. Nil when windows cannot be moved.
    func setFrame(_ frame: WindowFrame, ofWindow number: Int) -> WindowFrame?
    /// Moves window `number` without resizing it or reading it back: one call, for every frame of a drag.
    func moveWindow(_ number: Int, toX x: Double, y: Double)
    /// Something tied to the followed window is being dragged by the user (the sidebar beside it):
    /// sample the window at the display's rate until it is still.
    func beginLiveTracking()
    /// When the frame in the last `.moved`/`.resized` report was read, in `CACurrentMediaTime`
    /// seconds; nil when that report did not come from a live sample. For measuring lag.
    var lastSampleTime: Double? { get }
    /// How the last live sample was read: "cg" (the window server) or "ax" (Accessibility).
    var lastSampleSource: String? { get }
}

public extension WindowFollower {
    /// The stream of `follow`, bridged to a callback on the main actor. Followers that can deliver
    /// directly (the Accessibility follower) do so without the stream.
    @MainActor
    func startFollowing(processIdentifier: Int32, target: WindowFollowTarget,
                        onEvent: @escaping @MainActor (WindowFollowEvent) -> Void) -> any WindowFollowing {
        StreamWindowFollowing(stream: follow(processIdentifier: processIdentifier, target: target), onEvent: onEvent)
    }
}

/// A follow over the `AsyncStream` of `follow`: reports only, it cannot move windows.
@MainActor
final class StreamWindowFollowing: WindowFollowing {
    private var task: Task<Void, Never>?

    init(stream: AsyncStream<WindowFollowEvent>, onEvent: @escaping @MainActor (WindowFollowEvent) -> Void) {
        task = Task { @MainActor in
            for await event in stream {
                guard !Task.isCancelled else { return }
                onEvent(event)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    var windowNumber: Int? { nil }
    func traits(ofWindow number: Int) -> WindowTraits? { nil }
    func frame(ofWindow number: Int) -> WindowFrame? { nil }
    func setFrame(_ frame: WindowFrame, ofWindow number: Int) -> WindowFrame? { nil }
    func moveWindow(_ number: Int, toX x: Double, y: Double) {}
    func beginLiveTracking() {}
    var lastSampleTime: Double? { nil }
    var lastSampleSource: String? { nil }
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
    /// The same follow, its events delivered on the main actor as they happen, with a handle that
    /// can also move the browser's windows. The default bridges `follow`'s stream (and moves nothing).
    @MainActor
    func startFollowing(processIdentifier: Int32, target: WindowFollowTarget,
                        onEvent: @escaping @MainActor (WindowFollowEvent) -> Void) -> any WindowFollowing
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

    // MARK: Pretend windows, for docking that moves the browser window

    /// A window of the pretend browser that `startFollowing`'s handle can read and move.
    public struct Window: Equatable, Sendable {
        public var frame: WindowFrame
        public var traits: WindowTraits
        /// The narrowest the browser lets it be: a narrower frame is widened, as a real one does.
        public var minimumWidth: Double

        public init(frame: WindowFrame, traits: WindowTraits = WindowTraits(), minimumWidth: Double = 0) {
            self.frame = frame
            self.traits = traits
            self.minimumWidth = minimumWidth
        }
    }

    /// One move made through a handle.
    public struct Write: Equatable, Sendable {
        public var window: Int
        public var asked: WindowFrame
        public var result: WindowFrame
    }

    private struct Windows {
        var all: [Int: Window] = [:]
        var focused: Int?
        var writes: [Write] = []
        var echoesWrites = false
        var liveTrackingRequests = 0
        var moves = 0
    }

    private let windows = Locked(Windows())

    /// Adds or replaces a pretend window. Nothing is reported: send the event that goes with it.
    public func setWindow(_ number: Int, _ window: Window) {
        windows.withLock { $0.all[number] = window }
    }

    /// Which pretend window the handle says is followed. Nothing is reported.
    public func setFocusedWindow(_ number: Int?) {
        windows.withLock { $0.focused = number }
    }

    public func window(_ number: Int) -> Window? { windows.withLock { $0.all[number] } }

    /// When true, every move made through a handle is reported back as the real follower's
    /// Accessibility notifications would be: `.resized` then `.settled` with the frame it took.
    public func setEchoesWrites(_ echoes: Bool) {
        windows.withLock { $0.echoesWrites = echoes }
    }

    /// Every move made through a handle, in order.
    public var writes: [Write] { windows.withLock { $0.writes } }
    /// How many times a handle was asked to sample live.
    public var liveTrackingRequests: Int { windows.withLock { $0.liveTrackingRequests } }
    /// How many moves (without a resize) were made through a handle.
    public var moveCount: Int { windows.withLock { $0.moves } }

    @MainActor
    public func startFollowing(processIdentifier: Int32, target: WindowFollowTarget,
                               onEvent: @escaping @MainActor (WindowFollowEvent) -> Void) -> any WindowFollowing {
        FakeFollowing(fake: self, processIdentifier: processIdentifier,
                      stream: StreamWindowFollowing(stream: follow(processIdentifier: processIdentifier, target: target), onEvent: onEvent))
    }

    @MainActor
    private final class FakeFollowing: WindowFollowing {
        let fake: FakeWindowFollower
        let processIdentifier: Int32
        let stream: StreamWindowFollowing

        init(fake: FakeWindowFollower, processIdentifier: Int32, stream: StreamWindowFollowing) {
            self.fake = fake
            self.processIdentifier = processIdentifier
            self.stream = stream
        }

        func cancel() { stream.cancel() }
        var windowNumber: Int? { fake.windows.withLock { $0.focused } }
        func traits(ofWindow number: Int) -> WindowTraits? { fake.windows.withLock { $0.all[number]?.traits } }
        func frame(ofWindow number: Int) -> WindowFrame? { fake.windows.withLock { $0.all[number]?.frame } }

        func setFrame(_ frame: WindowFrame, ofWindow number: Int) -> WindowFrame? {
            let outcome: (WindowFrame, Bool)? = fake.windows.withLock { state in
                guard var window = state.all[number] else { return nil }
                var result = frame
                result.width = max(result.width, window.minimumWidth)
                window.frame = result
                state.all[number] = window
                state.writes.append(Write(window: number, asked: frame, result: result))
                return (result, state.echoesWrites)
            }
            guard let (result, echoes) = outcome else { return nil }
            if echoes {
                fake.send(.resized(result), toProcess: processIdentifier)
                fake.send(.settled(result), toProcess: processIdentifier)
            }
            return result
        }

        func moveWindow(_ number: Int, toX x: Double, y: Double) {
            fake.windows.withLock { state in
                guard var window = state.all[number] else { return }
                window.frame.x = x
                window.frame.y = y
                state.all[number] = window
                state.moves += 1
            }
        }

        func beginLiveTracking() { fake.windows.withLock { $0.liveTrackingRequests += 1 } }
        var lastSampleTime: Double? { nil }
        var lastSampleSource: String? { nil }
    }

    /// Every `follow` call so far, in order.
    public var followRequests: [FollowRequest] { state.withLock { $0.requests } }
    /// Streams that are still being listened to.
    public var activeFollowCount: Int { state.withLock { $0.streams.count } }
    /// How many times access was asked for.
    public var accessRequestCount: Int { state.withLock { $0.requestCount } }
}
