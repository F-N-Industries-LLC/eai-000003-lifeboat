import AppKit
import Foundation
import Testing
import BrowserDriverKit
@testable import BrowserDrivers

// The live suite: the real drivers against the real browsers on this Mac.
//
//     LIFEBOAT_LIVE=1 swift test --filter LiveBrowserTests
//
// Off unless LIFEBOAT_LIVE=1, so the default `swift test` never touches a browser. See
// LiveSupport.swift for the rules these tests keep (own windows only, everything closed again,
// nothing about anybody else's windows printed, no consent prompt ever).
//
// What cannot be shown here and is therefore not attempted: quitting and relaunching (the browsers
// belong to the person using the Mac), and anything that needs Accessibility.

@Suite("Live browsers (opt-in)", .enabled(if: liveEnabled), .serialized, .timeLimit(.minutes(3)))
struct LiveBrowserTests {
    /// The Chromium-family browser the `chrome...` tests drive: Chrome unless `LIFEBOAT_LIVE_CHROMIUM`
    /// names another catalogue id (`brave`, `edge`, `vivaldi`, `opera`, `chromium`, ...).
    static let chromium: BrowserCatalogEntry = {
        let wanted = ProcessInfo.processInfo.environment["LIFEBOAT_LIVE_CHROMIUM"].map { BrowserID($0.lowercased()) } ?? .chrome
        guard let entry = BrowserCatalogEntry.entry(for: wanted), entry.family == .chromium else {
            preconditionFailure("LIFEBOAT_LIVE_CHROMIUM=\(wanted.rawValue) is not a Chromium-family browser of the catalogue")
        }
        return entry
    }()

    /// The command-line switch that opens a private window in that browser. Test knowledge only: the
    /// driver itself never opens one, it only has to leave it alone.
    static var privateWindowSwitch: String {
        switch chromium.id {
        case .edge: return "--inprivate"
        case .opera: return "--private"
        default: return "--incognito"
        }
    }

    static func chrome(_ runner: CountingRunner) throws -> ChromiumDriver {
        ChromiumDriver(entry: chromium, environment: DriverEnvironment(makeScriptRunner: { _ in runner }))
    }

    static func safari(_ runner: CountingRunner) throws -> SafariDriver {
        try #require(SafariDriver(browser: .safari, environment: DriverEnvironment(makeScriptRunner: { _ in runner })))
    }

    // MARK: Reading

    /// Access reads as granted without a prompt, and a snapshot of whatever is open is well formed.
    /// Prints how many windows and tabs there were and how long the look took; never what they are.
    private func reading(_ session: LiveSession) async throws {
        let first = session.baseline
        let second = try await session.driver.snapshot()
        liveNote(session.name, "access granted; \(first.windows.count) windows, \(first.allTabs.count) tabs, first snapshot \(LiveMeasure.milliseconds(session.firstSnapshotSeconds))")
        // Only Bools and counts go into the expectations here: `first` is the owner's browser.
        let running = first.isRunning
        let seconds = session.firstSnapshotSeconds
        #expect(running)
        #expect(seconds < 2)

        let uniqueTabs = Set(first.allTabs.map(\.ref)).count == first.allTabs.count
        let uniqueWindows = Set(first.windows.map(\.ref)).count == first.windows.count
        #expect(uniqueTabs, "tab refs are unique")
        #expect(uniqueWindows, "window refs are unique")
        // Somebody may be using the browser, so allow for a tab or two coming and going.
        let kept = Set(first.allTabs.map(\.ref)).intersection(second.allTabs.map(\.ref)).count
        let fewest = min(first.allTabs.count, second.allTabs.count)
        #expect(kept >= fewest - 2, "the same tabs keep their refs from one look to the next")

        let allOrdinary = first.windows.allSatisfy { $0.kind == .normal }
        let indexed = first.windows.allSatisfy { $0.tabs.map(\.index) == Array($0.tabs.indices) }
        let oneActiveEach = first.windows.allSatisfy { $0.tabs.filter(\.isActive).count == 1 }
        let framed = first.windows.allSatisfy { ($0.frame?.width ?? 0) > 0 && ($0.frame?.height ?? 0) > 0 }
        let noneEmpty = first.windows.allSatisfy { !$0.tabs.isEmpty }
        #expect(allOrdinary, "every listed window is an ordinary one")
        #expect(indexed, "tab positions run from 0")
        #expect(oneActiveEach, "every window has exactly one active tab")
        #expect(framed, "every window has a frame")
        #expect(noneEmpty, "no window without tabs is listed")
        let frontmost = first.windows.filter(\.isFrontmost).count
        #expect(frontmost <= 1)
    }

    // MARK: Changing

    /// A window of our own: two tabs, focus, navigation, frame, closing.
    private func lifecycle(_ session: LiveSession) async throws {
        let driver = session.driver
        let a = session.address("example.com", "a")
        let b = session.address("example.org", "b")
        let c = session.address("example.net", "c")

        // A tab in a new window. The answer names both.
        let wasFrontmost = session.browserIsFrontmost
        let opened = try await driver.open(OpenRequest(url: a, placement: .newWindow, activate: false))
        session.track(opened.window)
        // Not an expectation: somebody may be using this Mac and switch applications at any moment,
        // and Chrome brings itself forward for every new window whatever it is asked (see the README).
        if !wasFrontmost {
            liveNote(session.name, session.browserIsFrontmost
                ? "a window opened with activate: false brought the browser to the front"
                : "a window opened with activate: false left the browser in the background")
        }
        let window = try #require(opened.window, "the new window was identified")
        let tabA = try #require(opened.tab, "the new tab was identified")
        #expect(!session.wasThereBefore(window))
        #expect(tabA.window == window)
        var snapshot = try await session.wait("the new window shows its address") {
            $0.window(window)?.tabs.map(\.url) == [a.absoluteString]
        }
        var mine = try #require(snapshot.window(window))
        #expect(mine.kind == .normal)
        #expect(mine.tabs.map(\.ref) == [tabA])
        #expect(mine.tabs.map(\.isActive) == [true])
        #expect(mine.isMinimized == false)
        #expect((mine.frame?.width ?? 0) > 0)
        // Where the browser itself put the window. It goes back there before it is closed, so that
        // the size this test gives it is not what the browser remembers for its owner's next window.
        let natural = try #require(mine.frame)

        // A second tab in that window, without showing it.
        let inBackgroundBeforeTab = !session.browserIsFrontmost
        let second = try await driver.open(OpenRequest(url: b, placement: .tab(in: window), activate: false))
        let tabB = try #require(second.tab, "the second tab was identified")
        #expect(second.window == window)
        #expect(tabB != tabA)
        snapshot = try await session.wait("the window lists both tabs") {
            $0.window(window)?.tabs.map(\.url) == [a.absoluteString, b.absoluteString]
        }
        mine = try #require(snapshot.window(window))
        #expect(mine.tabs.map(\.ref) == [tabA, tabB])
        #expect(mine.tabs.map(\.index) == [0, 1])
        #expect(mine.tabs.map(\.isActive) == [true, false], "a tab opened without activating stays in the background")
        if inBackgroundBeforeTab {
            liveNote(session.name, session.browserIsFrontmost
                ? "a tab opened with activate: false brought the browser to the front"
                : "a tab opened with activate: false left the browser in the background")
        }

        // Focus moves the active flag, and brings the window forward.
        try await driver.focus(tab: tabB)
        snapshot = try await session.wait("the second tab is the active one") {
            $0.window(window)?.tabs.map(\.isActive) == [false, true]
        }
        try await session.cameToFront(window, after: "focusing a tab")
        try await driver.focus(tab: tabA)
        snapshot = try await session.wait("the first tab is the active one again") {
            $0.window(window)?.tabs.map(\.isActive) == [true, false]
        }
        #expect(snapshot.window(window)?.tabs.map(\.ref) == [tabA, tabB])

        // Another address in the same tab: the tab keeps its ref.
        try await driver.navigate(tab: tabB, to: c)
        snapshot = try await session.wait("the second tab shows the new address") {
            $0.tab(tabB)?.url == c.absoluteString
        }
        mine = try #require(snapshot.window(window))
        #expect(mine.tabs.map(\.ref) == [tabA, tabB])
        #expect(mine.tabs.map(\.url) == [a.absoluteString, c.absoluteString])
        #expect(mine.tabs.map(\.isActive) == [true, false], "navigating a background tab does not show it")

        // Frame: what is set is what is read back, and the window server agrees.
        let frame = WindowFrame(x: 140, y: 160, width: 900, height: 640)
        try await driver.setFrame(frame, of: window)
        snapshot = try await session.wait("the window has the frame it was given") { $0.window(window)?.frame == frame }
        let serverFrames = session.windowServerFrames()
        if serverFrames.isEmpty {
            liveNote(session.name, "the window server listed no windows for the browser; frame not cross-checked")
        } else {
            #expect(serverFrames.contains(frame), "the window server reports the same frame (top-left origin, points)")
        }

        // Closing a tab closes that tab and no other.
        try await driver.close(tab: tabB)
        snapshot = try await session.wait("only the first tab is left") {
            $0.window(window)?.tabs.map(\.ref) == [tabA]
        }
        #expect(snapshot.window(window)?.tabs.map(\.url) == [a.absoluteString])
        #expect(snapshot.window(window)?.tabs.map(\.isActive) == [true])
        await #expect(throws: DriverError.tabNotFound) { try await driver.close(tab: tabB) }

        // A second window, to see focus move between windows.
        let other = try await driver.open(OpenRequest(url: b, placement: .newWindow, activate: false))
        session.track(other.window)
        let otherWindow = try #require(other.window)
        #expect(otherWindow != window)
        try await session.wait("the second window is listed") { $0.window(otherWindow)?.tabs.count == 1 }
        try await driver.focus(window: window)
        if try await session.cameToFront(window, after: "focusing the first of two windows") {
            let look = try await session.look()
            #expect(look.window(otherWindow)?.isFrontmost == false)
        }
        try await driver.focus(window: otherWindow)
        if try await session.cameToFront(otherWindow, after: "focusing the second of two windows") {
            let look = try await session.look()
            #expect(look.window(window)?.isFrontmost == false)
        }

        try await driver.setFrame(natural, of: window)
        try await session.wait("the first window is back where the browser put it") { $0.window(window)?.frame == natural }

        // Closing windows. A window that is gone is reported as gone, not as closed again.
        try await driver.close(window: otherWindow)
        try await driver.close(window: window)
        try await session.wait("both windows are gone") { $0.window(window) == nil && $0.window(otherWindow) == nil }
        await #expect(throws: DriverError.windowNotFound) { try await driver.close(window: window) }
        await #expect(throws: DriverError.windowNotFound) { try await driver.setFrame(frame, of: window) }
        await #expect(throws: DriverError.windowNotFound) { try await driver.focus(window: window) }
        await #expect(throws: DriverError.tabNotFound) { try await driver.focus(tab: tabA) }
    }

    @Test func chromeReadsWhatIsOpen() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.chrome")
        try await withLiveSession(name: LiveBrowserTests.chromium.displayName, driver: try Self.chrome(runner), runner: runner) { try await reading($0) }
    }

    @Test func safariReadsWhatIsOpen() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.safari")
        try await withLiveSession(name: "Safari", driver: try Self.safari(runner), runner: runner) { try await reading($0) }
    }

    @Test func chromeOpensFocusesNavigatesSizesAndCloses() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.chrome")
        try await withLiveSession(name: LiveBrowserTests.chromium.displayName, driver: try Self.chrome(runner), runner: runner) { try await lifecycle($0) }
    }

    @Test func safariOpensFocusesNavigatesSizesAndCloses() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.safari")
        try await withLiveSession(name: "Safari", driver: try Self.safari(runner), runner: runner) { try await lifecycle($0) }
    }

    // MARK: Events

    /// The stream reports a change the driver did not make itself within one polling interval, and
    /// nothing is sent to the browser once the consumer has gone.
    ///
    /// `other` is a second driver for the same browser. It makes the changes, so that the driver
    /// under test is told nothing and can only learn of them by looking.
    private func events(_ session: LiveSession, other: any BrowserDriver) async throws {
        let driver = session.driver
        let timing = DriverTiming.standard
        let a = session.address("example.com", "events-a")
        let b = session.address("example.org", "events-b")

        let opened = try await other.open(OpenRequest(url: a, placement: .newWindow, activate: false))
        session.track(opened.window)
        let window = try #require(opened.window)

        func saw(_ events: [BrowserEvent], _ condition: (WindowSnapshot) -> Bool) -> Bool {
            events.contains { event in
                if case .snapshot(let snapshot) = event, let mine = snapshot.window(window) { return condition(mine) }
                return false
            }
        }

        let log = EventLog(driver.events())
        let listed = await log.wait(timeout: 6) { saw($0) { _ in true } }
        #expect(listed, "the stream starts with what is open now")

        // The change, made behind the driver's back. Nothing wakes the polling loop.
        let frontmost = session.browserIsFrontmost
        let interval = frontmost ? timing.frontmostPollInterval : timing.backgroundPollInterval
        let changed = Date()
        _ = try await other.open(OpenRequest(url: b, placement: .tab(in: window), activate: false))
        // One interval (the system may stretch a sleep by a tenth) and the look itself.
        let allowance = interval * 1.1 + 1.5
        let reported = await log.wait(timeout: allowance + 2) { saw($0) { $0.tabs.count == 2 } }
        let latency = Date().timeIntervalSince(changed)
        #expect(reported, "the new tab is reported")
        #expect(latency <= allowance, "within one polling interval")
        liveNote(session.name, "a tab opened behind the driver's back was reported after \(String(format: "%.1f", latency)) s (browser \(frontmost ? "frontmost: 1 s" : "in the background: 5 s") polling)")

        // The consumer goes away. A look already under way may finish; after that, nothing.
        log.cancel()
        try await Task.sleep(for: .milliseconds(800))
        let sentBefore = session.runner.total
        let processorBefore = LiveMeasure.ownProcessorSeconds()
        let quiet = interval * 2.2 + 1
        try await Task.sleep(for: .seconds(quiet))
        let sent = session.runner.total - sentBefore
        let processor = LiveMeasure.ownProcessorSeconds() - processorBefore
        #expect(sent == 0, "nothing is sent to the browser once nobody listens")
        liveNote(session.name, "with no consumer: \(sent) scripts sent in \(String(format: "%.0f", quiet)) s, test process used \(LiveMeasure.milliseconds(processor)) of processor time")

        // A consumer that comes back is told the current state at once.
        let again = EventLog(driver.events())
        let caughtUp = await again.wait(timeout: 6) { saw($0) { $0.tabs.count == 2 } }
        again.cancel()
        #expect(caughtUp, "a new consumer starts from the current state")
    }

    @Test func chromeEventsFollowTheBrowserAndStopWhenNobodyListens() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.chrome")
        let otherRunner = CountingRunner(threadName: "app.lifeboat.live.chrome.other")
        let other = try Self.chrome(otherRunner)
        try await withLiveSession(name: LiveBrowserTests.chromium.displayName, driver: try Self.chrome(runner), runner: runner) { session in
            session.audit(otherRunner)
            try await events(session, other: other)
        }
    }

    @Test func safariEventsFollowTheBrowserAndStopWhenNobodyListens() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.safari")
        let otherRunner = CountingRunner(threadName: "app.lifeboat.live.safari.other")
        let other = try Self.safari(otherRunner)
        try await withLiveSession(name: "Safari", driver: try Self.safari(runner), runner: runner) { session in
            session.audit(otherRunner)
            try await events(session, other: other)
        }
    }

    // MARK: Mini window

    /// `chromeless` says what the browser's capabilities promise; the window is checked either way.
    private func miniWindow(_ session: LiveSession, chromeless: Bool) async throws {
        let driver = session.driver
        #expect(driver.capabilities.chromelessMiniWindow == chromeless)
        let url = session.address("example.com", "mini")
        let frame = WindowFrame(x: 180, y: 140, width: 520, height: 700)

        let started = Date()
        let opened = try await driver.open(OpenRequest(url: url, placement: .miniWindow(frame: frame), activate: false))
        let seconds = Date().timeIntervalSince(started)
        session.track(opened.window)
        let window = try #require(opened.window, "the mini window was found among the browser's windows")
        let tab = try #require(opened.tab, "its tab was identified")
        #expect(!session.wasThereBefore(window))
        liveNote(session.name, "mini window opened and identified in \(LiveMeasure.milliseconds(seconds))")

        var snapshot = try await session.wait("the mini window is listed with its address and the frame asked for") {
            guard let mine = $0.window(window) else { return false }
            return mine.tabs.map(\.url) == [url.absoluteString] && mine.frame == frame
        }
        var mine = try #require(snapshot.window(window))
        #expect(mine.kind == (chromeless ? .app : .normal))
        #expect(mine.tabs.map(\.ref) == [tab])
        #expect(mine.tabs.map(\.isActive) == [true])

        // It stays where it was put. (Chrome places a new app window itself a moment after showing it.)
        try await Task.sleep(for: .seconds(2))
        snapshot = try await session.look()
        mine = try #require(snapshot.window(window))
        #expect(mine.frame == frame, "the frame is still the one asked for two seconds later")
        #expect(mine.kind == (chromeless ? .app : .normal))
        let serverFrames = session.windowServerFrames()
        if !serverFrames.isEmpty { #expect(serverFrames.contains(frame), "the window server reports the same frame") }

        // It can be sized again, and closed.
        let smaller = WindowFrame(x: 220, y: 180, width: 480, height: 560)
        try await driver.setFrame(smaller, of: window)
        try await session.wait("the mini window has its new frame") { $0.window(window)?.frame == smaller }
        try await driver.close(window: window)
        try await session.wait("the mini window is gone") { $0.window(window) == nil }
        await #expect(throws: DriverError.windowNotFound) { try await driver.close(window: window) }
    }

    @Test func chromeMiniWindowIsAnAppWindowThatCanBeSizedAndClosed() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.chrome")
        let driver = try Self.chrome(runner)
        try await withLiveSession(name: LiveBrowserTests.chromium.displayName, driver: driver, runner: runner) { session in
            try await miniWindow(session, chromeless: Self.chromium.capabilities.chromelessMiniWindow)
            #expect(driver.appWindowIDs.isEmpty, "a closed mini window is forgotten")
        }
    }

    /// What the driver knows about app windows is in its memory only. A driver that starts later
    /// (Lifeboat restarted while the browser kept running) sees an ordinary window until it is told.
    @Test(.enabled(if: chromium.capabilities.chromelessMiniWindow, "the catalogue does not claim a chromeless mini window (--app) for this browser"))
    func chromeAppWindowIsRecognisedAgainOnceAdopted() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.chrome")
        let driver = try Self.chrome(runner)
        try await withLiveSession(name: LiveBrowserTests.chromium.displayName, driver: driver, runner: runner) { session in
            let url = session.address("example.org", "adopt")
            let opened = try await driver.open(OpenRequest(url: url, placement: .miniWindow(frame: nil), activate: false))
            session.track(opened.window)
            let window = try #require(opened.window)
            let snapshot = try await session.wait("the mini window is listed as an app window") { $0.window(window)?.kind == .app }
            #expect(driver.appWindowIDs == [window.id])
            // No frame was given: the driver's default, centred on the main display.
            let size = snapshot.window(window)?.frame
            #expect(size?.width == 520)
            #expect(size?.height == 720)

            let laterRunner = CountingRunner(threadName: "app.lifeboat.live.chrome.later")
            session.audit(laterRunner)
            let later = try Self.chrome(laterRunner)
            let unknown = try await later.snapshot().window(window)?.kind
            #expect(unknown == .normal)
            later.adoptAppWindows([window.id])
            let adopted = try await later.snapshot().window(window)?.kind
            #expect(adopted == .app)

            try await driver.close(window: window)
            try await session.wait("the mini window is gone") { $0.window(window) == nil }
        }
    }

    @Test func safariMiniWindowIsASmallOrdinaryWindow() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.safari")
        try await withLiveSession(name: "Safari", driver: try Self.safari(runner), runner: runner) { session in
            try await miniWindow(session, chromeless: false)
        }
    }

    // MARK: Chromium only

    /// An Incognito window is never listed, never reported through events and cannot be acted on.
    /// The window is opened the way a person could from Terminal, and closed by this test.
    @Test func chromeNeverListsOrTouchesAnIncognitoWindow() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.chrome")
        let driver = try Self.chrome(runner)
        try await withLiveSession(name: LiveBrowserTests.chromium.displayName, driver: driver, runner: runner) { session in
            // Ids only. Of an Incognito window that is not ours, nothing else is ever read.
            func incognitoIDs() async throws -> Set<String> {
                let reply = try await session.rawScript("live.incognitoIDs", ["return id of (every window whose mode is \"incognito\")"])
                return Set((reply.listValue ?? []).compactMap(\.textValue))
            }
            let before = try await incognitoIDs()
            session.protect(before)
            let url = session.address("example.com", "incognito")
            let application = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: session.bundleIdentifier))

            let log = EventLog(driver.events())
            defer { log.cancel() }

            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-na", application.path, "--args", Self.privateWindowSwitch, url.absoluteString]
            try open.run()
            open.waitUntilExit()
            #expect(open.terminationStatus == 0)

            var ours: Set<String> = []
            for _ in 0..<60 where ours.isEmpty {
                try await Task.sleep(for: .milliseconds(200))
                ours = try await incognitoIDs().subtracting(before)
            }
            // Whatever happens next, the window is closed again.
            func closeOurs() async {
                for id in ours {
                    let literal = AppleScriptLiteral.string(id)
                    _ = try? await session.rawScript("live.closeIncognito", [
                        "if not (exists window id \(literal)) then return \"gone\"",
                        "repeat with address in (get URL of tabs of window id \(literal))",
                        "\tif address does not contain \(AppleScriptLiteral.string(session.token)) then return \"not ours\"",
                        "end repeat",
                        // A window of several tabs may ask first (Opera) or stay open (Brave): tabs first.
                        "repeat while (count of tabs of window id \(literal)) > 1",
                        "\tclose tab (count of tabs of window id \(literal)) of window id \(literal)",
                        "end repeat",
                        "close window id \(literal)",
                        "return \"closed\"",
                    ])
                }
            }
            do {
                #expect(ours.count == 1, "one Incognito window appeared")
                let id = try #require(ours.first)
                let incognito = WindowRef(browser: Self.chromium.id, id: id)

                // Wait until it really shows our address, so that "not listed" is not just "not loaded".
                var loaded = false
                for _ in 0..<40 where !loaded {
                    let reply = try await session.rawScript("live.incognitoAddress", ["return URL of tabs of window id \(AppleScriptLiteral.string(id))"])
                    loaded = (reply.listValue ?? []).compactMap(\.textValue) == [url.absoluteString]
                    if !loaded { try await Task.sleep(for: .milliseconds(200)) }
                }
                #expect(loaded, "the Incognito window shows the test address")

                // Positions only, front to back. Somebody using Chrome may bring another window
                // forward at any moment, so "ours is in front" is asked each time, not assumed.
                func oursIsInFront() async throws -> Bool {
                    let reply = try await session.rawScript("live.incognitoPosition", [
                        "return {index of window id \(AppleScriptLiteral.string(id)), index of windows}",
                    ])
                    guard let parts = reply.listValue, parts.count == 2, let own = parts[0].intValue,
                          let all = parts[1].listValue?.compactMap(\.intValue), let front = all.min() else { return false }
                    return own == front
                }
                var checkedInFront = 0
                for _ in 0..<4 {
                    let inFrontBefore = try await oursIsInFront()
                    let snapshot = try await driver.snapshot()
                    let inFrontAfter = try await oursIsInFront()
                    let listed = snapshot.window(incognito) != nil
                    let leaked = snapshot.allTabs.contains { $0.url.contains(session.token) }
                    let frontCount = snapshot.windows.filter(\.isFrontmost).count
                    #expect(!listed, "the Incognito window is not in the snapshot")
                    #expect(!leaked, "none of its tabs is in the snapshot")
                    if inFrontBefore && inFrontAfter {
                        // It is in front of every ordinary window, so no listed window is the front one.
                        checkedInFront += 1
                        #expect(frontCount == 0, "no ordinary window is called frontmost while an Incognito window is in front")
                    }
                    try await Task.sleep(for: .milliseconds(300))
                }
                liveNote(session.name, "the Incognito window was left out of 4 snapshots; it was the front window in \(checkedInFront) of them, and no listed window was called frontmost then")
                let eventLeak = log.events.contains { event in
                    if case .snapshot(let snapshot) = event {
                        return snapshot.window(incognito) != nil || snapshot.allTabs.contains { $0.url.contains(session.token) }
                    }
                    return false
                }
                #expect(!eventLeak, "no event carried the Incognito window")

                // Even with its id in hand, the driver will not act on it.
                let tab = TabRef(browser: Self.chromium.id, windowID: id, id: "1")
                await #expect(throws: DriverError.windowNotFound) { try await driver.setFrame(WindowFrame(x: 100, y: 100, width: 500, height: 500), of: incognito) }
                await #expect(throws: DriverError.windowNotFound) { try await driver.focus(window: incognito) }
                await #expect(throws: DriverError.windowNotFound) { try await driver.close(window: incognito) }
                await #expect(throws: DriverError.tabNotFound) { try await driver.close(tab: tab) }
                await #expect(throws: DriverError.tabNotFound) { try await driver.navigate(tab: tab, to: session.address("example.org", "never")) }
                let stillThere = try await incognitoIDs().contains(id)
                #expect(stillThere, "the Incognito window is still open after the driver was asked to close it")
            } catch {
                await closeOurs()
                throw error
            }
            await closeOurs()
            let after = try await incognitoIDs()
            #expect(after == before, "the test's Incognito window was closed again")
        }
    }

    /// True when this process may read Chrome's "Local State". A restricted session may not, and
    /// then no existing profile directory is known.
    static let chromeProfilesAreReadable: Bool = {
        guard liveEnabled, chromium.capabilities.profiles else { return false }
        return !ChromiumProfileReader.profiles(localStateURL: ChromiumDriver(entry: chromium).localStateURL).isEmpty
    }()

    /// The real "Local State" of the browser under test, read the way `profiles()` reads it, whether
    /// or not the catalogue claims profiles for it. Read only; sends nothing to the browser. Prints
    /// counts only, never a profile's name.
    @Test func chromeLocalStateIsReadOnlyWhereThisSessionMayReadIt() throws {
        let url = ChromiumDriver(entry: Self.chromium).localStateURL
        let name = Self.chromium.displayName
        guard FileManager.default.fileExists(atPath: url.path) else {
            liveNote(name, "no Local State file: the browser has not been started with its own profile yet")
            return
        }
        do {
            _ = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            let code = (error as NSError).code
            liveNote(name, "Local State exists but this session may not read it (error \(code)); no profile directory is known")
            return
        }
        let profiles = ChromiumProfileReader.profiles(localStateURL: url)
        let unique = Set(profiles.map(\.directory)).count == profiles.count
        let named = profiles.allSatisfy { !$0.name.isEmpty && ChromiumProfileReader.isSafeDirectoryName($0.directory) }
        let count = profiles.count
        #expect(count > 0, "a browser that has been started has at least one profile")
        #expect(unique, "every profile directory is listed once")
        #expect(named, "every profile has a name and a safe directory")
        liveNote(name, "Local State read: \(count) profile(s); the catalogue \(Self.chromium.capabilities.profiles ? "offers" : "does not offer") a profile choice for this browser")
    }

    /// `--profile-directory`, only ever with a profile directory that already exists: a name that
    /// does not exist would make the browser create a profile. Skipped, not passed, where the list
    /// of profiles cannot be read.
    @Test(.enabled(if: chromeProfilesAreReadable, "the catalogue claims no profiles for this browser, or this session may not read its Local State, so no existing profile directory is known"))
    func chromeOpensALinkInAnExistingProfile() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.chrome")
        let driver = try Self.chrome(runner)
        try await withLiveSession(name: LiveBrowserTests.chromium.displayName, driver: driver, runner: runner) { session in
            let profiles = await driver.profiles()
            liveNote(session.name, "\(profiles.count) profile(s) read from the real Local State")
            try #require(!profiles.isEmpty)
            let unique = Set(profiles.map(\.directory)).count == profiles.count
            let named = profiles.allSatisfy { !$0.name.isEmpty && ChromiumProfileReader.isSafeDirectoryName($0.directory) }
            #expect(unique, "every profile directory is listed once")
            #expect(named, "every profile has a name and a directory that is safe on a command line")
            for (position, profile) in profiles.prefix(2).enumerated() {
                let url = session.address("example.com", "profile-\(position)")
                let opened = try await driver.open(OpenRequest(url: url, profile: profile.directory, placement: .newWindow, activate: false))
                session.track(opened.window)
                let window = try #require(opened.window, "the window opened in an existing profile was found")
                try await session.wait("the profile's window shows the address") { $0.window(window)?.tabs.map(\.url) == [url.absoluteString] }
                let remembered = driver.profile(of: window) == profile.directory
                #expect(remembered, "the driver remembers which profile it opened the window in")
                try await driver.close(window: window)
                try await session.wait("the profile's window is gone") { $0.window(window) == nil }
            }
            let unchanged = await driver.profiles().count == profiles.count
            #expect(unchanged, "no profile was created")
        }
    }

    // MARK: Safari only

    /// Safari gives a tab no id. The ids the driver derives follow a tab when it is moved along the
    /// tab bar and into another window, and requests by ref still reach the right tab afterwards.
    /// The moves are made through Safari's own `move` command, which needs no Accessibility.
    @Test func safariTabsKeepTheirRefsWhenMoved() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.safari")
        let driver = try Self.safari(runner)
        try await withLiveSession(name: "Safari", driver: driver, runner: runner) { session in
            let a = session.address("example.com", "a")
            let b = session.address("example.org", "b")
            let c = session.address("example.net", "c")
            let d = session.address("example.com", "d")

            let opened = try await driver.open(OpenRequest(url: a, placement: .newWindow, activate: false))
            session.track(opened.window)
            let window = try #require(opened.window)
            let tabA = try #require(opened.tab)
            let tabB = try #require(try await driver.open(OpenRequest(url: b, placement: .tab(in: window), activate: false)).tab)
            let tabC = try #require(try await driver.open(OpenRequest(url: c, placement: .tab(in: window), activate: false)).tab)
            #expect(Set([tabA, tabB, tabC]).count == 3)
            var snapshot = try await session.wait("the window lists three tabs") {
                $0.window(window)?.tabs.map(\.url) == [a, b, c].map(\.absoluteString)
            }
            #expect(snapshot.window(window)?.tabs.map(\.ref) == [tabA, tabB, tabC])

            // The first tab goes to the end of the tab bar.
            _ = try await session.rawScript("live.moveTab", ["move tab 1 of window id \(window.id) to after tab 3 of window id \(window.id)"])
            snapshot = try await session.wait("the tabs are in their new order") {
                $0.window(window)?.tabs.map(\.url) == [b, c, a].map(\.absoluteString)
            }
            #expect(snapshot.window(window)?.tabs.map(\.ref) == [tabB, tabC, tabA], "each tab kept its ref")

            // Requests by ref reach the tab where it is now.
            try await driver.navigate(tab: tabA, to: d)
            snapshot = try await session.wait("the moved tab shows the new address") {
                $0.window(window)?.tabs.map(\.url) == [b, c, d].map(\.absoluteString)
            }
            #expect(snapshot.window(window)?.tabs.map(\.ref) == [tabB, tabC, tabA], "navigating in place keeps the ref")
            try await driver.focus(tab: tabC)
            try await session.wait("the middle tab is the active one") {
                $0.window(window)?.tabs.map(\.isActive) == [false, true, false]
            }
            try await driver.close(tab: tabB)
            snapshot = try await session.wait("the first tab is closed") {
                $0.window(window)?.tabs.map(\.url) == [c, d].map(\.absoluteString)
            }
            #expect(snapshot.window(window)?.tabs.map(\.ref) == [tabC, tabA], "the others kept their refs when their positions shifted")

            // A tab moved to another window keeps its id; the window part of its ref changes.
            let second = try await driver.open(OpenRequest(url: b, placement: .newWindow, activate: false))
            session.track(second.window)
            let otherWindow = try #require(second.window)
            try await session.wait("the second window is listed") { $0.window(otherWindow)?.tabs.count == 1 }
            _ = try await session.rawScript("live.moveTabAcross", ["move tab 2 of window id \(window.id) to end of tabs of window id \(otherWindow.id)"])
            snapshot = try await session.wait("the tab is in the other window") {
                $0.window(otherWindow)?.tabs.map(\.url) == [b, d].map(\.absoluteString) && $0.window(window)?.tabs.count == 1
            }
            let moved = try #require(snapshot.window(otherWindow)?.tabs.last)
            #expect(moved.ref.id == tabA.id, "the tab kept its id across windows")
            #expect(moved.ref.windowID == otherWindow.id)
            #expect(snapshot.window(window)?.tabs.map(\.ref) == [tabC])
            // The ref from before the move still finds it.
            try await driver.close(tab: tabA)
            try await session.wait("the moved tab is closed") { $0.window(otherWindow)?.tabs.map(\.url) == [b.absoluteString] }

            try await driver.close(window: otherWindow)
            try await driver.close(window: window)
            try await session.wait("both windows are gone") { $0.window(window) == nil && $0.window(otherWindow) == nil }
        }
    }

    /// Safari's dictionary does not say which windows are private; the driver goes by the words
    /// Safari puts at the start of a private window's title. A private window cannot be opened
    /// without a click or a keystroke, so this is the nearest thing that can be driven: an ordinary
    /// window of the test's own, showing a page (served from this Mac) whose title begins with
    /// those words. It proves, against the real Safari, that a window with such a name is left out
    /// of snapshots and events, that the windows behind it are still read correctly (the script's
    /// one-window-at-a-time path), and that the driver will not act on it. It does not prove that
    /// Safari 27 names a real private window that way.
    @Test func safariHidesAndLeavesAloneAWindowNamedLikeAPrivateOne() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.safari")
        let driver = try Self.safari(runner)
        try await withLiveSession(name: "Safari", driver: driver, runner: runner) { session in
            // The run's token is in the title, so the window can be asked for by its exact name and
            // nothing has to be read of any other window to find it.
            let title = "Private Browsing \u{2014} Lifeboat live test \(session.token)"
            let pages = try await LocalPages.start(titles: ["/marked": title])
            defer { pages.stop() }
            func markedIDs() async throws -> [Int] {
                let reply = try await session.rawScript("live.markedIDs", ["return id of (every window whose name is \(AppleScriptLiteral.string(title)))"])
                return (reply.listValue ?? []).compactMap(\.intValue)
            }
            // The window is closed here, by id, after checking that every tab in it is the test's:
            // once it is hidden the driver cannot close it, which is the point.
            func closeMarked() async -> [String] {
                var answers: [String] = []
                for id in (try? await markedIDs()) ?? [] {
                    let reply = try? await session.rawScript("live.closeMarked", [
                        "if not (exists window id \(id)) then return \"gone\"",
                        "if (count of tabs of window id \(id)) is 0 then return \"gone\"",
                        "repeat with address in (get URL of tabs of window id \(id))",
                        "\tif address does not contain \(AppleScriptLiteral.string(session.token)) then return \"not ours\"",
                        "end repeat",
                        "close window id \(id)",
                        "return \"closed\"",
                    ])
                    answers.append(reply?.textValue ?? "no answer")
                }
                return answers
            }

            let ordinary = try await driver.open(OpenRequest(url: session.address("example.com", "behind"), placement: .newWindow, activate: false))
            session.track(ordinary.window)
            let behind = try #require(ordinary.window)
            try await session.wait("the ordinary window is listed") { $0.window(behind)?.tabs.count == 1 }

            let log = EventLog(driver.events())
            defer { log.cancel() }

            let address = pages.address("/marked", token: session.token, label: "marked")
            // The page comes from this Mac and is there at once, so the window may already carry
            // its title when the driver looks for what it opened. Then it has no ref to give.
            let opened = try await driver.open(OpenRequest(url: address, placement: .newWindow, activate: false))
            session.track(opened.window)
            do {
                // Until the page has loaded the window is called after its address. Wait for the title.
                var found: [Int] = []
                for _ in 0..<50 where found.isEmpty {
                    found = try await markedIDs()
                    if found.isEmpty { try await Task.sleep(for: .milliseconds(200)) }
                }
                #expect(found.count == 1, "the test window is named after its page's title")
                let markedID = try #require(found.first)
                let marked = BrowserDriverKit.WindowRef(browser: .safari, id: String(markedID))
                // Safari tabs have no id of their own; the driver numbers the tabs it lists. A tab it
                // never listed has no number, so any ref into the hidden window is one it does not know.
                let markedTab = opened.tab ?? TabRef(browser: .safari, windowID: marked.id, id: "s\(Int32.max)")
                liveNote(session.name, opened.window == nil
                    ? "the open result named no window: it was already hidden when the driver looked for it"
                    : "the open result named the window: the driver saw it before its page had a title")

                for _ in 0..<4 {
                    let snapshot = try await driver.snapshot()
                    let listed = snapshot.window(marked) != nil
                    let leaked = snapshot.allTabs.contains { $0.url.contains("\(session.token)-marked") }
                    let other = snapshot.window(behind)
                    #expect(!listed, "the window is not in the snapshot")
                    #expect(!leaked, "its tab is not in the snapshot")
                    // The window behind it is read as before, and is not called the front one.
                    #expect(other?.tabs.map(\.url) == [session.address("example.com", "behind").absoluteString])
                    #expect(other?.isFrontmost == false)
                    let listedCount = snapshot.windows.count
                    let expectedCount = session.baseline.windows.count + 1
                    #expect(listedCount == expectedCount)
                    try await Task.sleep(for: .milliseconds(300))
                }
                // Long enough for a poll with the title in place (5 s while Safari is in the background).
                try await Task.sleep(for: .seconds(6))
                let lastEventLeaks = log.events.last.map { event -> Bool in
                    if case .snapshot(let snapshot) = event { return snapshot.window(marked) != nil }
                    return false
                } ?? false
                #expect(!lastEventLeaks, "the latest event does not carry the window")

                // Even with its id in hand, the driver will not act on it.
                let requestsBefore = runner.scripts.filter { !$0.label.hasSuffix("snapshot") }.count
                await #expect(throws: DriverError.windowNotFound) { try await driver.setFrame(WindowFrame(x: 100, y: 100, width: 500, height: 500), of: marked) }
                await #expect(throws: DriverError.windowNotFound) { try await driver.focus(window: marked) }
                await #expect(throws: DriverError.windowNotFound) { try await driver.close(window: marked) }
                await #expect(throws: DriverError.tabNotFound) { try await driver.close(tab: markedTab) }
                await #expect(throws: DriverError.tabNotFound) { try await driver.navigate(tab: markedTab, to: session.address("example.org", "never")) }
                await #expect(throws: DriverError.tabNotFound) { try await driver.focus(tab: markedTab) }
                let requestsAfter = runner.scripts.filter { !$0.label.hasSuffix("snapshot") }.count
                #expect(requestsAfter == requestsBefore, "nothing but looks was sent to Safari for those six requests")
                let still = try await session.rawScript("live.markedStill", ["return URL of tabs of window id \(markedID)"])
                #expect((still.listValue ?? []).compactMap(\.textValue) == [address.absoluteString], "the window is still open, at the same address")
                liveNote(session.name, "a window whose name starts with the private-browsing words was left out of 4 snapshots and of the events, and 6 requests naming it were refused without being sent")
            } catch {
                _ = await closeMarked()
                throw error
            }
            let closing = await closeMarked()
            #expect(closing == ["closed"], "the test's window was closed again")
        }
    }

    /// Found by this suite: at the moment Safari's last window closes, the system's list of
    /// running applications leaves Safari out for a little under a millisecond, while Safari runs
    /// on. The drivers' own check (`ProcessPresence`) must not call it gone. Whether the gap shows
    /// in a given run is up to the system; the note says how often it did.
    @Test func safariIsNotCalledGoneWhileItsLastWindowsClose() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.safari")
        let driver = try Self.safari(runner)
        try await withLiveSession(name: "Safari", driver: driver, runner: runner) { session in
            let watch = PresenceWatch(bundleIdentifier: session.bundleIdentifier)
            watch.start()
            var result = PresenceWatch.Result()
            do {
                for round in 0..<3 {
                    let first = try await driver.open(OpenRequest(url: session.address("example.com", "gap\(round)a"), placement: .newWindow, activate: false))
                    session.track(first.window)
                    let second = try await driver.open(OpenRequest(url: session.address("example.org", "gap\(round)b"), placement: .newWindow, activate: false))
                    session.track(second.window)
                    let windows = [try #require(first.window), try #require(second.window)]
                    try await session.wait("both windows are listed") { snapshot in windows.allSatisfy { snapshot.window($0) != nil } }
                    for window in windows { try await driver.close(window: window) }
                    try await session.wait("both windows are gone") { snapshot in windows.allSatisfy { snapshot.window($0) == nil } }
                    let stillRunning = await driver.isRunning()
                    #expect(stillRunning)
                    try await Task.sleep(for: .milliseconds(500))
                }
            } catch {
                _ = watch.stop()
                throw error
            }
            result = watch.stop()
            #expect(result.looks > 1000)
            #expect(result.calledGone == 0, "the drivers never called Safari gone")
            liveNote(session.name, "\(result.looks) looks while windows opened and closed: the system's list of running applications left Safari out in \(result.unlisted) of them, the drivers' check in \(result.calledGone)")
        }
    }

    /// Safari keeps a window it has closed in its list for a while, without tabs and not shown, and
    /// accepts requests on it without doing anything. The driver must say the window is gone.
    @Test func safariTreatsAClosedWindowAsGone() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.safari")
        let driver = try Self.safari(runner)
        try await withLiveSession(name: "Safari", driver: driver, runner: runner) { session in
            let url = session.address("example.com", "closed")
            let opened = try await driver.open(OpenRequest(url: url, placement: .newWindow, activate: false))
            session.track(opened.window)
            let window = try #require(opened.window)
            let tab = try #require(opened.tab)
            try await session.wait("the window is listed") { $0.window(window)?.tabs.count == 1 }
            try await driver.close(window: window)
            try await session.wait("the window is no longer listed") { $0.window(window) == nil }

            // What Safari itself says about the window now.
            let reply = try await session.rawScript("live.closedWindow", [
                "if not (exists window id \(window.id)) then return {false, 0}",
                "return {true, count of tabs of window id \(window.id)}",
            ])
            let lingering = reply.listValue?.first?.boolValue ?? false

            let frame = WindowFrame(x: 100, y: 100, width: 600, height: 500)
            await #expect(throws: DriverError.windowNotFound) { try await driver.close(window: window) }
            await #expect(throws: DriverError.windowNotFound) { try await driver.setFrame(frame, of: window) }
            await #expect(throws: DriverError.windowNotFound) { try await driver.focus(window: window) }
            await #expect(throws: DriverError.tabNotFound) { try await driver.close(tab: tab) }
            await #expect(throws: DriverError.tabNotFound) { try await driver.navigate(tab: tab, to: session.address("example.org", "never")) }
            liveNote(session.name, "after closing, Safari \(lingering ? "still says the window exists (without tabs); the driver says it is gone" : "no longer knows the window")")
        }
    }
}

/// How long a look takes and what listening costs, against the real browsers:
///
///     LIFEBOAT_LIVE=1 LIFEBOAT_LIVE_MEASURE=1 swift test --filter LiveMeasurementTests
///
/// `chrome` and `safari` are read-only (nothing is opened, changed or closed) and take about a
/// minute and three quarters each. The two `...SnapshotTimeByNumberOfWindows` tests open four
/// windows of their own in the background and close them again. Everything prints numbers only
/// (how many windows and tabs, never which).
@Suite("Live measurements (opt-in)", .enabled(if: liveMeasurementsEnabled), .serialized, .timeLimit(.minutes(5)))
struct LiveMeasurementTests {
    private func measure(_ session: LiveSession) async throws {
        let driver = session.driver
        let name = session.name

        // 1. One look at everything that is open.
        var seconds: [Double] = []
        var windows = 0
        var tabs = 0
        for _ in 0..<10 {
            let started = Date()
            let snapshot = try await driver.snapshot()
            seconds.append(Date().timeIntervalSince(started))
            windows = snapshot.windows.count
            tabs = snapshot.allTabs.count
            try await Task.sleep(for: .milliseconds(200))
        }
        liveNote(name, "one snapshot of \(windows) windows and \(tabs) tabs: median \(LiveMeasure.milliseconds(LiveMeasure.median(seconds))), fastest \(LiveMeasure.milliseconds(seconds.min() ?? 0)), slowest \(LiveMeasure.milliseconds(seconds.max() ?? 0)) over 10 looks; the very first look of this process took \(LiveMeasure.milliseconds(session.firstSnapshotSeconds)) (it compiles the script)")
        #expect(LiveMeasure.median(seconds) < 1)

        // 2. Half a minute of nothing, to know what the browser uses when it is left alone.
        let pid = session.browserProcess?.processIdentifier
        var browserBefore = pid.flatMap(LiveMeasure.processorSeconds(ofProcess:))
        try await Task.sleep(for: .seconds(30))
        var browserAfter = pid.flatMap(LiveMeasure.processorSeconds(ofProcess:))
        let browserQuiet: Double? = (browserBefore != nil && browserAfter != nil) ? (browserAfter! - browserBefore!) * 2 : nil

        // 3. A minute with one consumer listening.
        let sentBefore = session.runner.total
        var frontmostSamples = session.browserIsFrontmost ? 1 : 0
        let log = EventLog(driver.events())
        let ownBefore = LiveMeasure.ownProcessorSeconds()
        browserBefore = pid.flatMap(LiveMeasure.processorSeconds(ofProcess:))
        let started = Date()
        for _ in 0..<12 {
            try await Task.sleep(for: .seconds(5))
            if session.browserIsFrontmost { frontmostSamples += 1 }
        }
        let elapsed = Date().timeIntervalSince(started)
        let own = LiveMeasure.ownProcessorSeconds() - ownBefore
        browserAfter = pid.flatMap(LiveMeasure.processorSeconds(ofProcess:))
        let sent = session.runner.total - sentBefore
        let received = log.events.count
        log.cancel()

        let percent = own / elapsed * 100
        let where_ = frontmostSamples == 0 ? "in the background throughout (5 s polling)"
            : frontmostSamples == 13 ? "frontmost throughout (1 s polling)"
            : "frontmost at \(frontmostSamples) of 13 checks (1 s polling while frontmost, 5 s otherwise)"
        liveNote(name, "listening for \(String(format: "%.0f", elapsed)) s with the browser \(where_): \(sent) scripts sent, \(received) events received, this process used \(LiveMeasure.milliseconds(own)) of processor time = \(String(format: "%.3f", percent)) % of one core\(sent > 0 ? ", \(String(format: "%.1f", own / Double(sent) * 1000)) ms per look" : "")")
        if let browserQuiet, let before = browserBefore, let after = browserAfter {
            liveNote(name, "the browser's own main process used \(LiveMeasure.milliseconds(after - before)) in that minute, against \(LiveMeasure.milliseconds(browserQuiet)) per minute just before while nothing was asked of it (it is in use, so this is a rough comparison)")
        } else {
            liveNote(name, "the browser's own processor time could not be read in this session")
        }
        // Constitution 11: the app idles under 1 % of a processor.
        #expect(percent < 1, "listening costs less than 1 % of one core")
    }

    /// How the time of one look grows with what is open, measured on windows of our own: four
    /// windows of three tabs each are opened in the background, looked at ten times, and closed.
    private func scaling(_ session: LiveSession) async throws {
        let driver = session.driver
        func look() async throws -> (seconds: Double, processor: Double, windows: Int, tabs: Int) {
            var seconds: [Double] = []
            var windows = 0
            var tabs = 0
            let processorBefore = LiveMeasure.ownProcessorSeconds()
            for _ in 0..<10 {
                let started = Date()
                let snapshot = try await driver.snapshot()
                seconds.append(Date().timeIntervalSince(started))
                windows = snapshot.windows.count
                tabs = snapshot.allTabs.count
                try await Task.sleep(for: .milliseconds(150))
            }
            let processor = (LiveMeasure.ownProcessorSeconds() - processorBefore) / 10
            return (LiveMeasure.median(seconds), processor, windows, tabs)
        }
        let before = try await look()
        var opened: [BrowserDriverKit.WindowRef] = []
        let hosts = ["example.com", "example.org", "example.net"]
        for w in 0..<4 {
            let first = try await driver.open(OpenRequest(url: session.address(hosts[0], "w\(w)t0"), placement: .newWindow, activate: false))
            session.track(first.window)
            let window = try #require(first.window)
            opened.append(window)
            for t in 1..<3 {
                _ = try await driver.open(OpenRequest(url: session.address(hosts[t], "w\(w)t\(t)"), placement: .tab(in: window), activate: false))
            }
        }
        try await session.wait("the twelve tabs are listed") { snapshot in
            opened.allSatisfy { snapshot.window($0)?.tabs.count == 3 }
        }
        let with = try await look()
        for window in opened { try await driver.close(window: window) }
        try await session.wait("the windows are gone") { snapshot in opened.allSatisfy { snapshot.window($0) == nil } }
        let perWindow = (with.seconds - before.seconds) / 4
        liveNote(session.name, "one snapshot: \(LiveMeasure.milliseconds(before.seconds)) for \(before.windows) windows and \(before.tabs) tabs, \(LiveMeasure.milliseconds(with.seconds)) for \(with.windows) windows and \(with.tabs) tabs (median of 10): about \(LiveMeasure.milliseconds(perWindow)) more per window of three tabs")
        liveNote(session.name, "processor time of this process per snapshot: \(String(format: "%.1f", before.processor * 1000)) ms for \(before.windows) windows, \(String(format: "%.1f", with.processor * 1000)) ms for \(with.windows) windows (mean of 10)")
    }

    @Test func chromeSnapshotTimeByNumberOfWindows() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.chrome")
        try await withLiveSession(name: LiveBrowserTests.chromium.displayName, driver: try LiveBrowserTests.chrome(runner), runner: runner) { try await scaling($0) }
    }

    @Test func safariSnapshotTimeByNumberOfWindows() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.safari")
        try await withLiveSession(name: "Safari", driver: try LiveBrowserTests.safari(runner), runner: runner) { try await scaling($0) }
    }

    @Test func chrome() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.chrome")
        try await withLiveSession(name: LiveBrowserTests.chromium.displayName, driver: try LiveBrowserTests.chrome(runner), runner: runner) { try await measure($0) }
    }

    @Test func safari() async throws {
        let runner = CountingRunner(threadName: "app.lifeboat.live.safari")
        try await withLiveSession(name: "Safari", driver: try LiveBrowserTests.safari(runner), runner: runner) { try await measure($0) }
    }
}
