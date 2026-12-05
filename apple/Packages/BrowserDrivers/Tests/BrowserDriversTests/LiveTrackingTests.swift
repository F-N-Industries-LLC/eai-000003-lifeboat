import CoreGraphics
import Foundation
import Testing
@testable import BrowserDrivers

// Live tracking with everything pretend: the Accessibility API, the window server, the clock, the
// mouse and the display link. The test turns the display link by hand, one refresh at a time.

@MainActor
private final class TrackingAXSession: AccessibilitySession {
    var focused: AXWindowToken?
    var frames: [AXWindowToken: WindowFrame] = [:]
    var traitsByWindow: [AXWindowToken: WindowTraits] = [:]
    var handler: (@MainActor (AccessibilityNotification, AXWindowToken?) -> Void)?
    var reads = 0
    var writes: [(AXWindowToken, WindowFrame)] = []
    var positions: [(AXWindowToken, Double, Double)] = []

    func focusedWindow() -> AXWindowToken? { focused }
    func windows() -> [AXWindowToken] { Array(frames.keys) }
    func frame(of window: AXWindowToken) -> WindowFrame? {
        reads += 1
        return frames[window]
    }
    func isMinimized(_ window: AXWindowToken) -> Bool { false }
    func observe(_ window: AXWindowToken) -> Bool { frames[window] != nil }
    func stopObserving(_ window: AXWindowToken) {}
    func invalidate() {}
    func setFrame(of window: AXWindowToken, to frame: WindowFrame) -> WindowFrame? {
        writes.append((window, frame))
        frames[window] = frame
        return frame
    }
    func setPosition(of window: AXWindowToken, x: Double, y: Double) {
        positions.append((window, x, y))
        frames[window]?.x = x
        frames[window]?.y = y
    }
    func traits(of window: AXWindowToken) -> WindowTraits? { traitsByWindow[window] }

    func notify(_ notification: AccessibilityNotification, _ window: AXWindowToken? = nil) {
        handler?(notification, window)
    }
}

private final class TrackingAXBackend: AccessibilityBackend, @unchecked Sendable {
    @MainActor let session: TrackingAXSession
    @MainActor init(session: TrackingAXSession) { self.session = session }
    func isTrusted(prompt: Bool) -> Bool { true }
    @MainActor
    func openSession(processIdentifier: Int32,
                     handler: @escaping @MainActor (AccessibilityNotification, AXWindowToken?) -> Void) -> (any AccessibilitySession)? {
        session.handler = handler
        return session
    }
}

@MainActor
private final class PretendWindowServer: WindowServerBounds {
    var numbers: [UInt32: WindowFrame] = [:]
    var lookups = 0
    var reads = 0
    /// Tells apart windows by frame, as the real one does: nil when none or more than one match.
    func windowNumber(processIdentifier: Int32, matching frame: WindowFrame) -> UInt32? {
        lookups += 1
        let matches = numbers.filter { $0.value == frame }.map(\.key)
        return matches.count == 1 ? matches[0] : nil
    }
    func bounds(ofWindow number: UInt32) -> WindowFrame? {
        reads += 1
        return numbers[number]
    }
}

@MainActor
private final class PretendTicker: FrameTicker {
    var isLive = true
    var retargets: [WindowFrame] = []
    func invalidate() { isLive = false }
    func retarget(near frame: WindowFrame) { retargets.append(frame) }
}

@MainActor
private final class Rig {
    let ax = TrackingAXSession()
    let server = PretendWindowServer()
    var time = 100.0
    var mouseDown = false
    var tickers: [PretendTicker] = []
    var tick: (@MainActor () -> Void)?
    var mouseHandler: (@MainActor (CGPoint) -> Void)?
    var events: [WindowFollowEvent] = []
    var session: WindowFollowSession!

    static let w1 = AXWindowToken(number: 1)
    static let w2 = AXWindowToken(number: 2)
    /// On the main display.
    static let f1 = WindowFrame(x: 200, y: 100, width: 1200, height: 800)
    /// On a display to the left of the main one: negative x.
    static let f2 = WindowFrame(x: -1700, y: 60, width: 1400, height: 900)

    init(useServer: Bool = true) {
        ax.frames = [Self.w1: Self.f1, Self.w2: Self.f2]
        ax.traitsByWindow = [Self.w1: WindowTraits(), Self.w2: WindowTraits()]
        ax.focused = Self.w1
        server.numbers = [11: Self.f1, 22: Self.f2]
        let environment = LiveTrackingEnvironment(
            now: { [unowned self] in self.time },
            mouseButtonsDown: { [unowned self] in self.mouseDown },
            makeTicker: { [unowned self] _, tick in
                let ticker = PretendTicker()
                self.tickers.append(ticker)
                self.tick = tick
                return ticker
            },
            windowServer: useServer ? server : nil,
            watchMouseDown: { [unowned self] handler in
                self.mouseHandler = handler
                return "watch"
            },
            removeMouseDownWatch: { [unowned self] _ in self.mouseHandler = nil })
        session = WindowFollowSession(backend: TrackingAXBackend(session: ax), processIdentifier: 7, target: .focusedWindow,
                                      tracking: environment, emit: { [unowned self] in self.events.append($0) }, finish: {})
        session.start()
    }

    var isSampling: Bool { tickers.last?.isLive ?? false }

    /// One display refresh, `step` seconds after the last.
    func refresh(after step: Double = 1.0 / 60) {
        time += step
        if isSampling { tick?() }
    }

    /// The user drags window `server` number `number` to `frame`: only the window server knows yet.
    func drag(_ number: UInt32, _ token: AXWindowToken, to frame: WindowFrame) {
        server.numbers[number] = frame
        ax.frames[token] = frame
    }
}

@Suite("Following a window frame by frame", .timeLimit(.minutes(1)))
@MainActor
struct LiveTrackingTests {
    @Test("nothing is sampled while the window is still")
    func idleCostsNothing() {
        let rig = Rig()
        #expect(rig.events == [.attached(Rig.f1)])
        #expect(rig.tickers.isEmpty, "no display link until something moves")
        for _ in 0..<10 { rig.refresh() }
        #expect(rig.server.reads == 0)
    }

    @Test("a move notification starts sampling at the display's rate from the window server, and it stops once the window is still")
    func samplingStartsAndStops() {
        let rig = Rig()
        let step1 = WindowFrame(x: 230, y: 100, width: 1200, height: 800)
        rig.mouseDown = true
        rig.drag(11, Rig.w1, to: step1)
        rig.ax.notify(.moved, Rig.w1)
        #expect(rig.events.last == .moved(step1))
        #expect(rig.isSampling)

        // Every refresh that finds the window somewhere new reports it at once, read off the window server.
        let axReadsBefore = rig.ax.reads
        var expected: [WindowFollowEvent] = []
        for index in 1...30 {
            let frame = WindowFrame(x: 230 + Double(index) * 7, y: 100 + Double(index), width: 1200, height: 800)
            rig.server.numbers[11] = frame
            rig.refresh()
            expected.append(.moved(frame))
        }
        #expect(Array(rig.events.suffix(30)) == expected)
        #expect(rig.session.lastSampleSource == "cg")
        #expect(rig.session.lastSampleTime == rig.time)
        #expect(rig.ax.reads - axReadsBefore <= 1, "the window's frame is not read through Accessibility per frame")

        // Held still with the button down: still sampling (the user may go on dragging).
        for _ in 0..<20 { rig.refresh() }
        #expect(rig.isSampling)
        // Let go, then still for a quarter of a second: sampling stops, and the rest is reported once.
        rig.mouseDown = false
        let final = rig.server.numbers[11]!
        rig.ax.frames[Rig.w1] = final
        for _ in 0..<20 { rig.refresh() }
        #expect(!rig.isSampling)
        #expect(rig.events.last == .settled(final))
        #expect(rig.events.filter { if case .settled = $0 { return true } else { return false } }.count == 1)
        let reads = rig.server.reads
        for _ in 0..<10 { rig.refresh() }
        #expect(rig.server.reads == reads, "nothing runs once the window is still")
    }

    @Test("a resize is reported as a resize, and a move that changes display retargets the display link")
    func resizeAndDisplayChange() {
        let rig = Rig()
        rig.ax.notify(.moved, Rig.w1)
        #expect(rig.isSampling)
        let wider = WindowFrame(x: 200, y: 100, width: 1300, height: 800)
        rig.server.numbers[11] = wider
        rig.refresh()
        #expect(rig.events.last == .resized(wider))
        // Dragged onto the display on the left.
        let left = WindowFrame(x: -1500, y: 100, width: 1300, height: 800)
        rig.server.numbers[11] = left
        rig.refresh()
        #expect(rig.events.last == .moved(left))
        #expect(rig.tickers.last?.retargets.last == left)
    }

    @Test("the left button going down on the window's title bar or an edge starts sampling; on the page it does not")
    func mouseDownStartsSampling() throws {
        let rig = Rig()
        let handler = try #require(rig.mouseHandler)
        handler(CGPoint(x: 700, y: 500))
        #expect(!rig.isSampling, "a click on the page")
        handler(CGPoint(x: 700, y: 120))
        #expect(rig.isSampling, "the tab strip")
        // A click that moves nothing stops after the still interval and reports nothing.
        let count = rig.events.count
        for _ in 0..<20 { rig.refresh() }
        #expect(!rig.isSampling)
        #expect(rig.events.count == count)
        handler(CGPoint(x: 1398, y: 500))
        #expect(rig.isSampling, "the right edge")
    }

    @Test("without a window-server number the frame is sampled through Accessibility")
    func fallsBackToAccessibility() {
        let rig = Rig(useServer: false)
        rig.ax.notify(.moved, Rig.w1)
        let frame = WindowFrame(x: 260, y: 100, width: 1200, height: 800)
        rig.ax.frames[Rig.w1] = frame
        rig.refresh()
        #expect(rig.events.last == .moved(frame))
        #expect(rig.session.lastSampleSource == "ax")
    }

    @Test("a window-server number that turns out to be another window's is dropped at rest")
    func wrongNumberIsDropped() {
        let rig = Rig()
        rig.ax.notify(.moved, Rig.w1)
        rig.refresh()
        // The window server's window 11 stays put while the real window (Accessibility) moved.
        let real = WindowFrame(x: 400, y: 100, width: 1200, height: 800)
        rig.ax.frames[Rig.w1] = real
        for _ in 0..<20 { rig.refresh() }
        #expect(rig.events.suffix(2) == [.moved(real), .settled(real)])
    }

    @Test("focus going to a window on another display moves the follower there and samples that window")
    func focusOnAnotherDisplay() {
        let rig = Rig()
        rig.ax.focused = Rig.w2
        rig.ax.notify(.focusedWindowChanged)
        #expect(rig.events.last == .focusedWindowChanged(Rig.f2, isFollowedWindow: true))
        #expect(rig.session.windowNumber == 2)
        rig.ax.notify(.moved, Rig.w2)
        let moved = WindowFrame(x: -1600, y: 60, width: 1400, height: 900)
        rig.server.numbers[22] = moved
        rig.refresh()
        #expect(rig.events.last == .moved(moved))
        // The old window moving is no longer reported.
        rig.ax.notify(.moved, Rig.w1)
        #expect(rig.events.last == .moved(moved))
    }

    @Test("a dialog, sheet or bubble taking the focus (a download box, a sign-in prompt) is passed over: the follower stays")
    func dialogsAreNotFollowed() {
        let rig = Rig()
        let before = rig.events.count
        rig.ax.traitsByWindow[Rig.w2] = WindowTraits(isStandard: false)
        rig.ax.focused = Rig.w2
        rig.ax.notify(.focusedWindowChanged)
        #expect(rig.events.count == before, "a passing dialog was reported")
        #expect(rig.session.windowNumber == 1, "the follower moved to the dialog")
        // The followed window still reports its moves.
        let moved = WindowFrame(x: 140, y: 100, width: 1200, height: 800)
        rig.ax.frames[Rig.w1] = moved
        rig.server.numbers[11] = moved
        rig.ax.notify(.moved, Rig.w1)
        rig.refresh()
        #expect(rig.events.contains(.moved(moved)))
        // A standard window taking the focus is followed as before.
        rig.ax.traitsByWindow[Rig.w2] = WindowTraits(isStandard: true)
        rig.ax.notify(.focusedWindowChanged)
        #expect(rig.session.windowNumber == 2)
    }

    @Test("a frame the follower gave the window is not reported back as a move")
    func ownWritesAreNotEchoed() {
        let rig = Rig()
        let planned = WindowFrame(x: 460, y: 100, width: 940, height: 800)
        #expect(rig.session.setFrame(planned, ofWindow: 1) == planned)
        rig.server.numbers[11] = planned
        let count = rig.events.count
        rig.ax.notify(.resized, Rig.w1)
        rig.ax.notify(.moved, Rig.w1)
        #expect(rig.events.count == count, "the echo of Lifeboat's own move")
        #expect(!rig.isSampling)
        // Later, a real move by the user is reported again.
        rig.time += 1
        let user = WindowFrame(x: 500, y: 100, width: 940, height: 800)
        rig.ax.frames[Rig.w1] = user
        rig.ax.notify(.moved, Rig.w1)
        #expect(rig.events.last == .moved(user))
    }

    @Test("traits and moves go to the window by its number")
    func handleReadsAndMoves() {
        let rig = Rig()
        rig.ax.traitsByWindow[Rig.w2] = WindowTraits(isStandard: false, isFullScreen: false)
        #expect(rig.session.traits(ofWindow: 1) == WindowTraits())
        #expect(rig.session.traits(ofWindow: 2)?.isStandard == false)
        rig.session.moveWindow(1, toX: 300, y: 120)
        #expect(rig.ax.positions.count == 1)
        #expect(rig.session.frame(ofWindow: 1) == WindowFrame(x: 300, y: 120, width: 1200, height: 800))
    }

    @Test("startFollowing hands back its handle before the first event")
    func handleBeforeFirstEvent() async {
        let bench = TrackingAXSession()
        bench.frames = [Rig.w1: Rig.f1]
        bench.focused = Rig.w1
        let follower = AXWindowFollower(backend: TrackingAXBackend(session: bench))
        let handle = follower.startFollowing(processIdentifier: 3, target: .focusedWindow) { _ in }
        // Started on the next turn of the run loop, so the handle is held before the first event.
        #expect(handle.windowNumber == nil)
        for _ in 0..<50 where handle.windowNumber == nil { await Task.yield() }
        #expect(handle.windowNumber == 1)
        handle.cancel()
    }
}

@Suite("The pretend follower's windows")
@MainActor
struct FakeFollowerWindowTests {
    @Test("a pretend window is moved, held to its minimum width, and the move is echoed when asked")
    func fakeWrites() async {
        let fake = FakeWindowFollower(initialFrame: Rig.f1)
        fake.setWindow(5, .init(frame: Rig.f1, minimumWidth: 1000))
        fake.setFocusedWindow(5)
        fake.setEchoesWrites(true)
        var events: [WindowFollowEvent] = []
        let handle = fake.startFollowing(processIdentifier: 1, target: .focusedWindow) { events.append($0) }
        #expect(handle.windowNumber == 5)
        let result = handle.setFrame(WindowFrame(x: 460, y: 100, width: 940, height: 800), ofWindow: 5)
        #expect(result == WindowFrame(x: 460, y: 100, width: 1000, height: 800))
        #expect(fake.writes.count == 1)
        for _ in 0..<100 where events.count < 3 { await Task.yield() }
        #expect(events == [.attached(Rig.f1), .resized(result!), .settled(result!)])
        handle.cancel()
    }
}
