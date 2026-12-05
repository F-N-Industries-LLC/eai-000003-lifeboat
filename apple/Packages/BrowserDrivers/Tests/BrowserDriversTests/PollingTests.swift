import Foundation
import Testing
@testable import BrowserDrivers

/// The polling hub on its own: a manual clock, a fake workspace, and handlers that count.
private final class HubBench: @unchecked Sendable {
    static let bundle = "com.google.Chrome"
    let workspace = FakeWorkspace()
    let clock = ManualClock()
    let now = Locked(Date(timeIntervalSince1970: 10_000))
    let polls = Locked(0)
    let quits = Locked(0)
    let access = Locked(AccessStatus.granted)
    let content = Locked(HubBench.snapshot(["A"]))
    let failure = Locked<DriverError?>(nil)
    let hub: PollingEventHub

    static func snapshot(_ titles: [String]) -> BrowserSnapshot {
        BrowserSnapshot(browser: .chrome, isRunning: true, windows: [
            WindowSnapshot(ref: WindowRef(browser: .chrome, id: "1"), tabs: titles.enumerated().map { index, title in
                TabSnapshot(ref: TabRef(browser: .chrome, windowID: "1", id: "\(index)"), index: index, title: title,
                            url: "https://example.com/\(title)", isActive: index == 0)
            }),
        ])
    }

    init(running: Bool = true, frontmost: Bool = false) {
        workspace.install(Self.bundle)
        if running { workspace.start(Self.bundle, frontmost: frontmost, announce: false) }
        let now = now
        hub = PollingEventHub(browser: .chrome, bundleIdentifier: Self.bundle, workspace: workspace, clock: clock,
                              timing: .standard, now: { now.current })
        let (polls, quits, access, content, failure) = (polls, quits, access, content, failure)
        hub.setHandlers(PollingEventHub.Handlers(
            accessStatus: { access.current },
            snapshot: { [weak hub] in
                polls.withLock { $0 += 1 }
                if let error = failure.current { throw error }
                let snapshot = content.current
                hub?.offer(snapshot)
                return snapshot
            },
            browserDidQuit: { quits.withLock { $0 += 1 } }))
    }

    func snapshots(_ events: [BrowserEvent]) -> [BrowserSnapshot] {
        events.compactMap { if case .snapshot(let snapshot) = $0 { return snapshot } else { return nil } }
    }
}

@Suite("Polling for events", .timeLimit(.minutes(1)))
struct PollingEventHubTests {
    @Test func nothingRunsUntilSomebodyListens() async {
        let bench = HubBench()
        await settle()
        #expect(bench.polls.current == 0)
        #expect(!bench.hub.isPolling)
        #expect(bench.hub.consumerCount == 0)
        #expect(bench.workspace.watcherCount(HubBench.bundle) == 0)
        #expect(bench.clock.sleeperCount == 0)
        // A snapshot taken for another reason has nobody to go to and starts nothing.
        bench.hub.offer(HubBench.snapshot(["A"]))
        bench.hub.pollSoon()
        await settle()
        #expect(bench.polls.current == 0 && !bench.hub.isPolling)
    }

    @Test func aBrowserInTheBackgroundIsAskedEveryFiveSeconds() async {
        let bench = HubBench()
        let log = EventLog(bench.hub.subscribe())
        #expect(await bench.clock.nextSleep() == 5)
        #expect(bench.polls.current == 1)
        for expected in 2...4 {
            bench.clock.elapse()
            #expect(await bench.clock.nextSleep() == 5)
            #expect(bench.polls.current == expected)
        }
        // Four looks, one piece of news.
        #expect(log.events == [.snapshot(HubBench.snapshot(["A"]))])
    }

    @Test func theFrontmostBrowserIsAskedEverySecond() async {
        let bench = HubBench(frontmost: true)
        let log = EventLog(bench.hub.subscribe())
        #expect(await bench.clock.nextSleep() == 1)
        bench.clock.elapse()
        #expect(await bench.clock.nextSleep() == 1)
        #expect(bench.polls.current == 2)
        log.cancel()
    }

    @Test func comingToTheFrontIsNoticedAtOnceAndChangesTheRate() async {
        let bench = HubBench()
        let log = EventLog(bench.hub.subscribe())
        #expect(await bench.clock.nextSleep() == 5)
        // No time passes: the system's announcement ends the wait.
        bench.workspace.setFrontmost(HubBench.bundle, true)
        #expect(await bench.clock.nextSleep() == 1)
        #expect(bench.polls.current == 2)
        // Going to the back does not cause a look; the next interval is simply longer.
        bench.workspace.setFrontmost(HubBench.bundle, false)
        await settle()
        #expect(bench.polls.current == 2)
        bench.clock.elapse()
        #expect(await bench.clock.nextSleep() == 5)
        #expect(bench.polls.current == 3)
        log.cancel()
    }

    @Test func aSnapshotIsPassedOnOnlyWhenItDiffers() async {
        let bench = HubBench(frontmost: true)
        let log = EventLog(bench.hub.subscribe())
        _ = await bench.clock.nextSleep()
        for _ in 0..<3 {
            bench.clock.elapse()
            _ = await bench.clock.nextSleep()
        }
        #expect(log.events.count == 1)

        bench.content.withLock { $0 = HubBench.snapshot(["A", "B"]) }
        bench.clock.elapse()
        _ = await bench.clock.nextSleep()
        #expect(await log.wait { $0.count == 2 })
        bench.clock.elapse()
        _ = await bench.clock.nextSleep()
        #expect(log.events == [.snapshot(HubBench.snapshot(["A"])), .snapshot(HubBench.snapshot(["A", "B"]))])

        // Going back to an earlier state is a change too.
        bench.content.withLock { $0 = HubBench.snapshot(["A"]) }
        bench.clock.elapse()
        _ = await bench.clock.nextSleep()
        #expect(await log.wait { $0.count == 3 })
    }

    @Test func aRequestToLookSoonEndsTheWait() async {
        let bench = HubBench()
        let log = EventLog(bench.hub.subscribe())
        #expect(await bench.clock.nextSleep() == 5)
        bench.content.withLock { $0 = HubBench.snapshot(["A", "B"]) }
        bench.hub.pollSoon()
        #expect(await bench.clock.nextSleep() == 5)
        #expect(bench.polls.current == 2)
        #expect(await log.wait { $0.count == 2 })
    }

    @Test func pollingStopsWhenTheLastConsumerLeavesAndStartsAgainWithTheNext() async {
        let bench = HubBench()
        let first = EventLog(bench.hub.subscribe())
        let second = EventLog(bench.hub.subscribe())
        #expect(await bench.clock.nextSleep() == 5)
        #expect(bench.hub.consumerCount == 2)
        // One polling loop for both, and both hear the news.
        #expect(bench.polls.current == 1)
        #expect(await first.wait { $0.count == 1 })
        #expect(await second.wait { $0.count == 1 })

        first.cancel()
        #expect(await eventually { bench.hub.consumerCount == 1 })
        #expect(bench.hub.isPolling)
        bench.clock.elapse()
        #expect(await bench.clock.nextSleep() == 5)
        #expect(bench.polls.current == 2)

        second.cancel()
        #expect(await eventually { bench.hub.consumerCount == 0 && !bench.hub.isPolling })
        #expect(await eventually { bench.clock.sleeperCount == 0 })
        #expect(await eventually { bench.workspace.watcherCount(HubBench.bundle) == 0 })
        // Time passing, a request to look and a coming to the front now cause nothing at all.
        bench.clock.elapse()
        bench.hub.pollSoon()
        bench.workspace.setFrontmost(HubBench.bundle, true)
        await settle()
        #expect(bench.polls.current == 2)
        #expect(bench.clock.sleeperCount == 0)

        // A new consumer starts from scratch: it is told the current state, changed or not.
        let third = EventLog(bench.hub.subscribe())
        #expect(await bench.clock.nextSleep() == 1)
        #expect(bench.polls.current == 3)
        #expect(await third.wait { $0 == [.snapshot(HubBench.snapshot(["A"]))] })
    }

    @Test func aConsumerThatJoinsLaterStartsFromWhatIsKnown() async {
        let bench = HubBench()
        let first = EventLog(bench.hub.subscribe())
        _ = await bench.clock.nextSleep()
        let second = EventLog(bench.hub.subscribe())
        #expect(await second.wait { $0 == [.snapshot(HubBench.snapshot(["A"]))] })
        // Joining causes no extra look.
        await settle()
        #expect(bench.polls.current == 1)
        #expect(first.events.count == 1)
    }

    @Test func quittingAndStartingAgainAreAnnouncedAndNothingIsSentInBetween() async {
        let bench = HubBench()
        let log = EventLog(bench.hub.subscribe())
        #expect(await bench.clock.nextSleep() == 5)

        bench.workspace.quit(HubBench.bundle)
        // While the browser is away only the process list is looked at, every 30 seconds.
        #expect(await bench.clock.nextSleep() == 30)
        #expect(await log.wait { $0.count == 3 })
        #expect(log.events == [.snapshot(HubBench.snapshot(["A"])), .quit(.chrome), .snapshot(.notRunning(.chrome))])
        #expect(bench.quits.current == 1)
        bench.clock.elapse()
        #expect(await bench.clock.nextSleep() == 30)
        #expect(bench.polls.current == 1)

        bench.workspace.start(HubBench.bundle)
        // Back in the background, yet asked every second while it settles.
        #expect(await bench.clock.nextSleep() == 1)
        #expect(await log.wait { $0.count == 5 })
        #expect(Array(log.events.suffix(2)) == [.launched(.chrome), .snapshot(HubBench.snapshot(["A"]))])
        #expect(bench.polls.current == 2)
        bench.clock.elapse()
        #expect(await bench.clock.nextSleep() == 1)

        // Ten seconds on, the background rate again.
        bench.now.withLock { $0 = $0.addingTimeInterval(11) }
        bench.clock.elapse()
        #expect(await bench.clock.nextSleep() == 5)
        #expect(bench.quits.current == 1)
    }

    @Test func aMissedAnnouncementIsCaughtByTheSlowLookAtTheProcessList() async {
        let bench = HubBench()
        let log = EventLog(bench.hub.subscribe())
        #expect(await bench.clock.nextSleep() == 5)
        bench.workspace.quit(HubBench.bundle, announce: false)
        bench.clock.elapse()
        #expect(await bench.clock.nextSleep() == 30)
        #expect(await log.wait { $0.contains(.quit(.chrome)) })
        bench.workspace.start(HubBench.bundle, announce: false)
        bench.clock.elapse()
        #expect(await bench.clock.nextSleep() == 1)
        #expect(await log.wait { $0.contains(.launched(.chrome)) })
        #expect(bench.snapshots(log.events).last == HubBench.snapshot(["A"]))
    }

    @Test func aBrowserThatIsNotRunningWhenListeningStartsIsReportedOnceWithoutAQuit() async {
        let bench = HubBench(running: false)
        let log = EventLog(bench.hub.subscribe())
        #expect(await bench.clock.nextSleep() == 30)
        bench.clock.elapse()
        #expect(await bench.clock.nextSleep() == 30)
        #expect(log.events == [.snapshot(.notRunning(.chrome))])
        #expect(bench.polls.current == 0 && bench.quits.current == 0)
    }

    @Test func withoutConsentNothingIsSentAndAChangeOfConsentIsAnnounced() async {
        let bench = HubBench(frontmost: true)
        bench.access.withLock { $0 = .notDetermined }
        let log = EventLog(bench.hub.subscribe())
        #expect(await bench.clock.nextSleep() == 1)
        bench.clock.elapse()
        #expect(await bench.clock.nextSleep() == 1)
        // What consumers find at the start is not a change.
        #expect(log.events.isEmpty)
        #expect(bench.polls.current == 0)

        bench.access.withLock { $0 = .granted }
        bench.clock.elapse()
        _ = await bench.clock.nextSleep()
        #expect(await log.wait { $0.count == 2 })
        #expect(log.events == [.accessChanged(.chrome, .granted), .snapshot(HubBench.snapshot(["A"]))])

        // Taken away again in System Settings.
        bench.access.withLock { $0 = .denied }
        bench.clock.elapse()
        _ = await bench.clock.nextSleep()
        #expect(await log.wait { $0.last == .accessChanged(.chrome, .denied) })
        let polls = bench.polls.current
        bench.clock.elapse()
        _ = await bench.clock.nextSleep()
        #expect(bench.polls.current == polls)
        #expect(log.events.count == 3)
    }

    @Test func consentRefusedByTheBrowserMidPollIsAnnounced() async {
        let bench = HubBench(frontmost: true)
        let log = EventLog(bench.hub.subscribe())
        _ = await bench.clock.nextSleep()
        bench.failure.withLock { $0 = .accessDenied }
        bench.clock.elapse()
        _ = await bench.clock.nextSleep()
        #expect(await log.wait { $0.last == .accessChanged(.chrome, .denied) })
    }

    @Test func aBrowserThatDoesNotAnswerIsSimplyAskedAgainNextTime() async {
        let bench = HubBench(frontmost: true)
        let log = EventLog(bench.hub.subscribe())
        _ = await bench.clock.nextSleep()
        bench.failure.withLock { $0 = .timedOut }
        for _ in 0..<3 {
            bench.clock.elapse()
            #expect(await bench.clock.nextSleep() == 1)
        }
        // What was known stays known: no event, no "not running".
        #expect(log.events.count == 1)
        bench.failure.withLock { $0 = nil }
        bench.content.withLock { $0 = HubBench.snapshot(["A", "B"]) }
        bench.clock.elapse()
        _ = await bench.clock.nextSleep()
        #expect(await log.wait { $0.count == 2 })
    }

    @Test func shuttingDownEndsEveryStream() async {
        let bench = HubBench()
        let log = EventLog(bench.hub.subscribe())
        _ = await bench.clock.nextSleep()
        bench.hub.shutdown()
        #expect(await eventually { log.hasEnded })
        #expect(!bench.hub.isPolling && bench.hub.consumerCount == 0)
        // A stream asked for afterwards ends at once.
        let late = EventLog(bench.hub.subscribe())
        #expect(await eventually { late.hasEnded })
        #expect(late.events.isEmpty)
    }

    @Test func theWakerEndsAWaitEarlyOrLetsItRunOut() async {
        let waker = Waker()
        // Woken before anybody waits: the next wait returns at once.
        waker.wake()
        await waker.wait(seconds: 60, clock: ManualClock())
        // Woken while waiting.
        let second = ManualClock()
        let waiting = Task { await waker.wait(seconds: 60, clock: second) }
        #expect(await second.nextSleep() == 60)
        waker.wake()
        await waiting.value
        // The time runs out.
        let third = ManualClock()
        let timed = Task { await waker.wait(seconds: 60, clock: third) }
        _ = await third.nextSleep()
        third.elapse()
        await timed.value
        // The waiting task is cancelled.
        let fourth = ManualClock()
        let cancelled = Task { await waker.wait(seconds: 60, clock: fourth) }
        _ = await fourth.nextSleep()
        cancelled.cancel()
        await cancelled.value
        #expect(await eventually { second.sleeperCount == 0 && third.sleeperCount == 0 && fourth.sleeperCount == 0 })
        // A wake nobody waited for can be forgotten.
        waker.wake()
        waker.clear()
        let fifth = ManualClock()
        let fresh = Task { await waker.wait(seconds: 60, clock: fifth) }
        _ = await fifth.nextSleep()
        await settle()
        #expect(fifth.sleeperCount == 1)
        fifth.elapse()
        await fresh.value
    }
}

/// Idle cost (constitution 11): what one hour of following an idle browser costs.
@Suite("Idle cost", .timeLimit(.minutes(1)))
struct IdleCostTests {
    @Test func aDriverNobodyListensToDoesNothing() async {
        let bench = Bench()
        let clock = ManualClock()
        let driver = bench.readyChrome(clock: clock)
        _ = driver
        await settle()
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.automation.silentReadCount == 0)
        #expect(clock.sleeperCount == 0)
        #expect(bench.workspace.watcherCount(Bench.chromeBundle) == 0)
    }

    @Test func onePollOfFiveHundredTabsCostsFarLessThanOnePercentOfItsInterval() async throws {
        let bench = Bench()
        let driver = bench.readyChrome(clock: ManualClock())
        let tabs = (0..<500).map { ChromeTab(id: "\($0 + 1000)", title: "Tab number \($0)", url: "https://example.com/page/\($0)") }
        bench.runner.reply("chromium.snapshot", chromiumReply([ChromeWindow(id: "1", index: 1, tabs: tabs)]))
        let log = EventLog(driver.events())
        _ = try await driver.snapshot()
        let started = ProcessInfo.processInfo.systemUptime
        let rounds = 50
        for _ in 0..<rounds { _ = try await driver.snapshot() }
        let each = (ProcessInfo.processInfo.systemUptime - started) / Double(rounds)
        // Everything the driver itself does for one poll of the frontmost browser (once a second):
        // parse, compare, remember. 10 ms would be 1% of a core.
        #expect(each < 0.01, "one poll cost \(each) s")
        // And 51 identical polls are one event.
        await settle()
        #expect(log.events.filter { if case .snapshot = $0 { return true } else { return false } }.count == 1)
    }

    @Test func theRealClockSleepsForTheIntervalItIsGiven() async throws {
        let clock = SystemPollClock()
        let started = Date()
        try await clock.sleep(seconds: 0.2)
        let waited = Date().timeIntervalSince(started)
        #expect(waited >= 0.18 && waited < 1.5)
        let task = Task { try await clock.sleep(seconds: 30) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

@Suite("Driver events", .timeLimit(.minutes(1)))
struct DriverEventTests {
    private let window = ChromeWindow(id: "101", index: 1, tabs: [ChromeTab(id: "11", title: "Inbox", url: "https://mail.example.com/")])

    @Test func aChangeMadeThroughTheDriverShowsUpWithoutWaitingForTheInterval() async throws {
        let bench = Bench()
        let clock = ManualClock()
        let driver = bench.readyChrome(clock: clock)
        bench.runner.reply("chromium.snapshot", chromiumReply([window]))
        bench.runner.reply("chromium.closeTab", ["ok"])
        let log = EventLog(driver.events())
        #expect(await clock.nextSleep() == 5)
        #expect(await log.wait { $0.count == 1 })

        var after = window
        after.tabs = [ChromeTab(id: "12", title: "Calendar", url: "https://calendar.example.com/")]
        bench.runner.clear("chromium.snapshot")
        bench.runner.reply("chromium.snapshot", chromiumReply([after]))
        try await driver.close(tab: TabRef(browser: .chrome, windowID: "101", id: "11"))
        // No time has passed on the clock, and the new list is there.
        #expect(await log.wait { $0.count == 2 })
        let expected = try ChromiumSnapshotParser.parse(chromiumReply([after]), browser: .chrome).snapshot
        #expect(log.events.last == .snapshot(expected))
    }

    @Test func aSnapshotSomebodyTookByHandIsNewsForTheListenersToo() async throws {
        let bench = Bench()
        let clock = ManualClock()
        let driver = bench.readySafari(clock: clock)
        let one = SafariWindow(id: 5, name: "A", tabs: [SafariTab(url: "https://a.example/", title: "A")])
        let two = SafariWindow(id: 5, name: "A", tabs: [SafariTab(url: "https://a.example/", title: "A"), SafariTab(url: "https://b.example/", title: "B")])
        bench.runner.reply("safari.snapshot", safariReply([one]))
        let log = EventLog(driver.events())
        #expect(await clock.nextSleep() == 5)
        bench.runner.clear("safari.snapshot")
        bench.runner.reply("safari.snapshot", safariReply([two]))
        let taken = try await driver.snapshot()
        #expect(await log.wait { $0.count == 2 })
        #expect(log.events.last == .snapshot(taken))
        // The poll that follows finds nothing new.
        clock.elapse()
        #expect(await clock.nextSleep() == 5)
        #expect(log.events.count == 2)
    }

    @Test func whenTheDriverGoesAwayItsStreamsEndAndPollingStops() async {
        let bench = Bench()
        let clock = ManualClock()
        bench.runner.reply("chromium.snapshot", chromiumReply([window]))
        var driver: ChromiumDriver? = bench.readyChrome(clock: clock)
        let log = EventLog(driver!.events())
        #expect(await clock.nextSleep() == 5)
        driver = nil
        #expect(await eventually { log.hasEnded })
        #expect(await eventually { clock.sleeperCount == 0 })
        let sent = bench.runner.scripts.count
        clock.elapse()
        await settle()
        #expect(bench.runner.scripts.count == sent)
    }
}
