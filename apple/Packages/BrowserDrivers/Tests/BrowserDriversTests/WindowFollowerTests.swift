import Foundation
import Testing
@testable import BrowserDrivers

// The Accessibility API replaced by a double: windows are numbers, and the test sends the notifications.

@MainActor
private final class FakeAXSession: AccessibilitySession {
    var focused: AXWindowToken?
    var all: [AXWindowToken] = []
    var frames: [AXWindowToken: WindowFrame] = [:]
    var minimized: Set<AXWindowToken> = []
    /// Windows that are already gone when the follower tries to observe them.
    var unobservable: Set<AXWindowToken> = []
    var observed: Set<AXWindowToken> = []
    var invalidated = false
    var handler: (@MainActor (AccessibilityNotification, AXWindowToken?) -> Void)?

    func focusedWindow() -> AXWindowToken? { focused }
    func windows() -> [AXWindowToken] { all }
    func frame(of window: AXWindowToken) -> WindowFrame? { frames[window] }
    func isMinimized(_ window: AXWindowToken) -> Bool { minimized.contains(window) }

    func observe(_ window: AXWindowToken) -> Bool {
        guard !unobservable.contains(window) else { return false }
        observed.insert(window)
        return true
    }

    func stopObserving(_ window: AXWindowToken) { observed.remove(window) }
    func invalidate() { invalidated = true }

    /// The system reports something.
    func notify(_ notification: AccessibilityNotification, _ window: AXWindowToken? = nil) {
        handler?(notification, window)
    }
}

private final class FakeAXBackend: AccessibilityBackend, @unchecked Sendable {
    private let state = Locked<(trusted: Bool, trustedAfterPrompt: Bool, prompts: Int, opened: [Int32])>((true, true, 0, []))
    @MainActor var session: FakeAXSession?

    @MainActor
    init(session: FakeAXSession?, trusted: Bool = true, trustedAfterPrompt: Bool = true) {
        self.session = session
        state.withLock {
            $0.trusted = trusted
            $0.trustedAfterPrompt = trustedAfterPrompt
        }
    }

    var promptCount: Int { state.withLock { $0.prompts } }
    var openedProcesses: [Int32] { state.withLock { $0.opened } }

    func isTrusted(prompt: Bool) -> Bool {
        state.withLock { state in
            if prompt {
                state.prompts += 1
                state.trusted = state.trustedAfterPrompt
            }
            return state.trusted
        }
    }

    @MainActor
    func openSession(processIdentifier: Int32,
                     handler: @escaping @MainActor (AccessibilityNotification, AXWindowToken?) -> Void) -> (any AccessibilitySession)? {
        state.withLock { $0.opened.append(processIdentifier) }
        session?.handler = handler
        return session
    }
}

private let w1 = AXWindowToken(number: 1)
private let w2 = AXWindowToken(number: 2)
private let frame1 = WindowFrame(x: 100, y: 80, width: 1200, height: 800)
private let frame2 = WindowFrame(x: 300, y: 120, width: 900, height: 700)

@MainActor
private struct FollowBench {
    let system = FakeAXSession()
    let backend: FakeAXBackend
    let events = Locked<[WindowFollowEvent]>([])
    let finishes = Locked(0)

    init(trusted: Bool = true, processExists: Bool = true) {
        system.all = [w1, w2]
        system.frames = [w1: frame1, w2: frame2]
        system.focused = w1
        backend = FakeAXBackend(session: processExists ? system : nil, trusted: trusted)
    }

    func session(_ target: WindowFollowTarget) -> WindowFollowSession {
        let (events, finishes) = (events, finishes)
        return WindowFollowSession(
            backend: backend, processIdentifier: 4242, target: target,
            emit: { event in events.withLock { $0.append(event) } },
            finish: { finishes.withLock { $0 += 1 } })
    }
}

@Suite("Following a browser window", .timeLimit(.minutes(1)))
@MainActor
struct WindowFollowSessionTests {
    @Test func attachesToTheFocusedWindowAndReportsItsFrame() {
        let bench = FollowBench()
        let session = bench.session(.focusedWindow)
        session.start()
        #expect(bench.events.current == [.attached(frame1)])
        #expect(bench.system.observed == [w1])
        #expect(bench.backend.openedProcesses == [4242])
        #expect(bench.backend.promptCount == 0)
        #expect(bench.finishes.current == 0)
    }

    // F4: "Given the docked sidebar, when the browser window is moved or resized, then the sidebar
    // stays attached to the same edge." The follower's part: every move and resize is reported with
    // the window's new frame, so the panel can be put back against the same edge.
    @Test func everyMoveAndResizeIsReportedWithTheNewFrame() {
        let bench = FollowBench()
        let session = bench.session(.focusedWindow)
        session.start()

        let moved = WindowFrame(x: 400, y: 200, width: 1200, height: 800)
        bench.system.frames[w1] = moved
        bench.system.notify(.moved, w1)
        let resized = WindowFrame(x: 400, y: 200, width: 1000, height: 640)
        bench.system.frames[w1] = resized
        bench.system.notify(.resized, w1)
        #expect(bench.events.current == [.attached(frame1), .moved(moved), .resized(resized)])
        // The right edge the sidebar hangs on can be worked out from each report.
        #expect(moved.x + moved.width == 1600 && resized.x + resized.width == 1400)

        // A window dragged in steps reports every step.
        for step in 1...5 {
            bench.system.frames[w1] = WindowFrame(x: 400 + Double(step * 10), y: 200, width: 1000, height: 640)
            bench.system.notify(.moved, w1)
        }
        #expect(bench.events.current.count == 8)
        #expect(bench.events.current.last == .moved(WindowFrame(x: 450, y: 200, width: 1000, height: 640)))
        _ = session
    }

    @Test func minimisingRestoringAndClosingAreReported() {
        let bench = FollowBench()
        let session = bench.session(.focusedWindow)
        session.start()
        bench.system.minimized = [w1]
        bench.system.notify(.minimized, w1)
        bench.system.minimized = []
        bench.system.notify(.deminimized, w1)
        bench.system.notify(.destroyed, w1)
        #expect(bench.events.current == [.attached(frame1), .minimized, .restored(frame1), .closed])
        // Following the focused window goes on: the browser may have other windows.
        #expect(bench.finishes.current == 0)
        #expect(bench.system.observed.isEmpty)
        #expect(!bench.system.invalidated)

        bench.system.focused = w2
        bench.system.notify(.focusedWindowChanged)
        #expect(bench.events.current.last == .focusedWindowChanged(frame2, isFollowedWindow: true))
        #expect(bench.system.observed == [w2])
        _ = session
    }

    @Test func whatHappensToOtherWindowsIsNotReported() {
        let bench = FollowBench()
        let session = bench.session(.focusedWindow)
        session.start()
        for notification in [AccessibilityNotification.moved, .resized, .minimized, .deminimized, .destroyed] {
            bench.system.notify(notification, w2)
            bench.system.notify(notification, nil)
        }
        #expect(bench.events.current == [.attached(frame1)])
        #expect(bench.system.observed == [w1])
        _ = session
    }

    @Test func theFollowerMovesWithTheFocus() {
        let bench = FollowBench()
        let session = bench.session(.focusedWindow)
        session.start()
        bench.system.focused = w2
        bench.system.notify(.focusedWindowChanged)
        #expect(bench.events.current.last == .focusedWindowChanged(frame2, isFollowedWindow: true))
        #expect(bench.system.observed == [w2])

        // From now on it is the second window that is reported, not the first.
        bench.system.frames[w1] = WindowFrame(x: 0, y: 0, width: 10, height: 10)
        bench.system.notify(.moved, w1)
        let moved = WindowFrame(x: 310, y: 120, width: 900, height: 700)
        bench.system.frames[w2] = moved
        bench.system.notify(.moved, w2)
        #expect(bench.events.current == [.attached(frame1), .focusedWindowChanged(frame2, isFollowedWindow: true), .moved(moved)])

        // The focus stays where it is: reported, nothing re-attached.
        bench.system.notify(.focusedWindowChanged)
        #expect(bench.events.current.last == .focusedWindowChanged(moved, isFollowedWindow: true))
        // The browser has no focused window any more.
        bench.system.focused = nil
        bench.system.notify(.focusedWindowChanged)
        #expect(bench.events.current.last == .focusedWindowChanged(nil, isFollowedWindow: false))
        #expect(bench.system.observed.isEmpty)
        _ = session
    }

    @Test func aBrowserWithNoWindowYetIsFollowedFromItsFirstWindow() {
        let bench = FollowBench()
        bench.system.focused = nil
        let session = bench.session(.focusedWindow)
        session.start()
        #expect(bench.events.current.isEmpty)
        #expect(bench.finishes.current == 0)
        bench.system.focused = w1
        bench.system.notify(.focusedWindowChanged)
        #expect(bench.events.current == [.focusedWindowChanged(frame1, isFollowedWindow: true)])
        #expect(bench.system.observed == [w1])
        _ = session
    }

    @Test func aWindowThatIsMinimisedWhenFollowingStartsIsReportedAsMinimised() {
        let bench = FollowBench()
        bench.system.minimized = [w1]
        let session = bench.session(.focusedWindow)
        session.start()
        #expect(bench.events.current == [.minimized])
        _ = session
    }

    @Test func aWindowIsPickedOutByTheFrameADriverReported() {
        let bench = FollowBench()
        // Within a few points of the second window: Apple Events and Accessibility round differently.
        let session = bench.session(.window(frame: WindowFrame(x: 302, y: 118, width: 900, height: 703)))
        session.start()
        #expect(bench.events.current == [.attached(frame2)])
        #expect(bench.system.observed == [w2])

        // The focus is on the other window: said so, and the follower stays with its own.
        bench.system.notify(.focusedWindowChanged)
        #expect(bench.events.current.last == .focusedWindowChanged(frame1, isFollowedWindow: false))
        #expect(bench.system.observed == [w2])
        bench.system.focused = w2
        bench.system.notify(.focusedWindowChanged)
        #expect(bench.events.current.last == .focusedWindowChanged(frame2, isFollowedWindow: true))

        // When that one window closes there is nothing left to follow.
        bench.system.notify(.destroyed, w2)
        #expect(bench.events.current.last == .closed)
        #expect(bench.finishes.current == 1)
        #expect(bench.system.invalidated)
        bench.system.notify(.moved, w2)
        #expect(bench.events.current.last == .closed)
        _ = session
    }

    @Test func theClosestOfSeveralNearbyWindowsIsChosen() {
        let bench = FollowBench()
        let near = AXWindowToken(number: 3)
        bench.system.all = [w1, near]
        bench.system.frames[near] = WindowFrame(x: 104, y: 80, width: 1200, height: 800)
        let session = bench.session(.window(frame: WindowFrame(x: 103, y: 80, width: 1200, height: 800)))
        session.start()
        #expect(bench.events.current == [.attached(WindowFrame(x: 104, y: 80, width: 1200, height: 800))])
        _ = session
    }

    @Test func noWindowAtThatFrameEndsTheFollowWithAReason() {
        let bench = FollowBench()
        let session = bench.session(.window(frame: WindowFrame(x: 100, y: 80, width: 1200, height: 807)))
        session.start()
        #expect(bench.events.current == [.stopped(.windowNotFound)])
        #expect(bench.finishes.current == 1)
        #expect(bench.system.invalidated)
        #expect(bench.system.observed.isEmpty)
        _ = session
    }

    @Test func withoutAccessibilityAccessNothingIsObservedAndNothingIsAsked() {
        let bench = FollowBench(trusted: false)
        let session = bench.session(.focusedWindow)
        session.start()
        #expect(bench.events.current == [.stopped(.notTrusted)])
        #expect(bench.finishes.current == 1)
        #expect(bench.backend.openedProcesses.isEmpty)
        #expect(bench.backend.promptCount == 0)
        _ = session
    }

    @Test func aProcessThatCannotBeObservedOrQuitsEndsTheFollow() {
        let gone = FollowBench(processExists: false)
        let first = gone.session(.focusedWindow)
        first.start()
        #expect(gone.events.current == [.stopped(.processGone)])
        #expect(gone.finishes.current == 1)

        let bench = FollowBench()
        let second = bench.session(.focusedWindow)
        second.start()
        bench.system.notify(.applicationTerminated)
        #expect(bench.events.current == [.attached(frame1), .stopped(.processGone)])
        #expect(bench.finishes.current == 1)
        #expect(bench.system.invalidated && bench.system.observed.isEmpty)
        // Nothing after the end, and the end is said once.
        bench.system.notify(.applicationTerminated)
        bench.system.notify(.moved, w1)
        second.stop()
        #expect(bench.events.current.count == 2 && bench.finishes.current == 1)
    }

    @Test func stoppingLetsGoOfEverything() {
        let bench = FollowBench()
        let session = bench.session(.focusedWindow)
        session.start()
        session.stop()
        #expect(bench.events.current == [.attached(frame1)])
        #expect(bench.finishes.current == 1)
        #expect(bench.system.invalidated && bench.system.observed.isEmpty)
        bench.system.notify(.moved, w1)
        session.stop()
        session.start()
        #expect(bench.events.current == [.attached(frame1)])
        #expect(bench.finishes.current == 1)
    }

    @Test func aWindowThatVanishesBeforeItCanBeObservedIsNotReported() {
        let bench = FollowBench()
        bench.system.unobservable = [w1]
        let session = bench.session(.focusedWindow)
        session.start()
        #expect(bench.events.current.isEmpty)
        #expect(bench.system.observed.isEmpty)
        _ = session
    }
}

@Suite("The window follower's public face", .timeLimit(.minutes(1)))
struct WindowFollowerTests {
    @Test @MainActor func theFollowerDeliversEventsAsAStreamAndCleansUpWhenItIsDropped() async {
        let bench = FollowBench()
        let follower = AXWindowFollower(backend: bench.backend)
        #expect(follower.accessibilityStatus() == .trusted)
        let log = EventLog(follower.follow(processIdentifier: 77, target: .focusedWindow))
        #expect(await log.wait { $0 == [.attached(frame1)] })
        #expect(bench.backend.openedProcesses == [77])

        let moved = WindowFrame(x: 5, y: 6, width: 700, height: 800)
        bench.system.frames[w1] = moved
        bench.system.notify(.moved, w1)
        #expect(await log.wait { $0.last == .moved(moved) })

        log.cancel()
        #expect(await eventually { bench.system.invalidated })
        #expect(bench.system.observed.isEmpty)
    }

    @Test @MainActor func aFollowThatEndsClosesItsStream() async {
        let bench = FollowBench()
        let follower = AXWindowFollower(backend: bench.backend)
        let log = EventLog(follower.follow(processIdentifier: 77, target: .window(frame: frame2)))
        #expect(await log.wait { $0 == [.attached(frame2)] })
        bench.system.notify(.applicationTerminated)
        #expect(await eventually { log.hasEnded })
        #expect(log.events == [.attached(frame2), .stopped(.processGone)])
    }

    @Test @MainActor func accessIsOnlyAskedForOnRequest() {
        let bench = FollowBench(trusted: false)
        let follower = AXWindowFollower(backend: bench.backend)
        #expect(follower.accessibilityStatus() == .notTrusted)
        #expect(follower.accessibilityStatus() == .notTrusted)
        #expect(bench.backend.promptCount == 0)
        // The user switches Lifeboat on in System Settings when asked.
        #expect(follower.requestAccessibility() == .trusted)
        #expect(bench.backend.promptCount == 1)
        #expect(follower.accessibilityStatus() == .trusted)
    }

    @Test func theRealFollowerReadsItsAccessWithoutAPromptAndRefusesToFollowWithoutIt() async {
        let follower = AXWindowFollower()
        let status = follower.accessibilityStatus()
        guard status == .notTrusted else { return }
        let log = EventLog(follower.follow(processIdentifier: ProcessInfo.processInfo.processIdentifier, target: .focusedWindow))
        #expect(await eventually { log.hasEnded })
        #expect(log.events == [.stopped(.notTrusted)])
    }

    @Test func theFakeFollowerDoesWhatTheTestSays() async {
        let fake = FakeWindowFollower(initialFrame: frame1)
        #expect(fake.accessibilityStatus() == .trusted)
        let chrome = EventLog(fake.follow(processIdentifier: 10, target: .focusedWindow))
        let safari = EventLog(fake.follow(processIdentifier: 20, target: .window(frame: frame2)))
        #expect(fake.followRequests == [
            FakeWindowFollower.FollowRequest(processIdentifier: 10, target: .focusedWindow),
            FakeWindowFollower.FollowRequest(processIdentifier: 20, target: .window(frame: frame2)),
        ])
        #expect(fake.activeFollowCount == 2)

        fake.send(.moved(frame2), toProcess: 10)
        fake.send(.minimized)
        #expect(await chrome.wait { $0 == [.attached(frame1), .moved(frame2), .minimized] })
        #expect(await safari.wait { $0 == [.attached(frame1), .minimized] })

        fake.send(.stopped(.processGone), toProcess: 20)
        #expect(await eventually { safari.hasEnded })
        #expect(safari.events.last == .stopped(.processGone))
        #expect(fake.activeFollowCount == 1)
        chrome.cancel()
        #expect(await eventually { fake.activeFollowCount == 0 })
    }

    @Test func theFakeFollowerCanBeWithoutAccess() async {
        let fake = FakeWindowFollower(access: .notTrusted, accessAfterRequest: .notTrusted)
        let refused = EventLog(fake.follow(processIdentifier: 10, target: .focusedWindow))
        #expect(await eventually { refused.hasEnded })
        #expect(refused.events == [.stopped(.notTrusted)])
        #expect(fake.requestAccessibility() == .notTrusted)
        #expect(fake.accessRequestCount == 1)

        fake.setAccess(.notTrusted, afterRequest: .trusted)
        #expect(fake.requestAccessibility() == .trusted)
        #expect(fake.accessibilityStatus() == .trusted)
        let allowed = EventLog(fake.follow(processIdentifier: 10, target: .focusedWindow))
        fake.send(.closed)
        #expect(await allowed.wait { $0 == [.closed] })
    }
}
