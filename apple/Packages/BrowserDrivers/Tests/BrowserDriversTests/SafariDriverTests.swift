import Foundation
import Testing
@testable import BrowserDrivers

private let tabA = SafariTab(url: "https://a.example/", title: "A")
private let tabB = SafariTab(url: "https://b.example/", title: "B")
private let tabC = SafariTab(url: "https://c.example/", title: "C")
private let front = SafariWindow(id: 5, name: "B", bounds: [10, 30, 1210, 830], currentTab: 2, tabs: [tabA, tabB])
private let back = SafariWindow(id: 7, name: "C", minimized: true, tabs: [tabC])
private let hidden = SafariWindow(id: 9, name: "Private Browsing — Bank", tabs: [SafariTab(url: "https://bank.example/", title: "Bank")])

private func safariTab(_ window: String, _ id: String) -> TabRef { TabRef(browser: .safari, windowID: window, id: id) }
private func safariWindow(_ id: String) -> WindowRef { WindowRef(browser: .safari, id: id) }
private let article = URL(string: "https://example.com/article")!

@Suite("Safari driver: presence, access and snapshots", .timeLimit(.minutes(1)))
struct SafariDriverSnapshotTests {
    @Test func describesItselfFromTheCatalogue() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        #expect(driver.descriptor.id == .safari)
        #expect(driver.descriptor.bundleIdentifier == "com.apple.Safari")
        #expect(driver.descriptor.family == .safari)
        // No profile can be chosen and the mini window keeps its toolbar; settings say so from these flags.
        #expect(!driver.descriptor.capabilities.profiles)
        #expect(!driver.descriptor.capabilities.chromelessMiniWindow)
        #expect(driver.privateWindowDetection == .windowTitleMarker)
        #expect(await driver.profiles().isEmpty)

        let preview = try #require(SafariDriver(browser: .safariTechnologyPreview, environment: bench.environment()))
        #expect(preview.descriptor.bundleIdentifier == "com.apple.SafariTechnologyPreview")
        #expect(SafariDriver(environment: bench.environment())?.descriptor.id == .safari)
        #expect(SafariDriver(browser: .chrome, environment: bench.environment()) == nil)
    }

    @Test func theWholeBrowserIsReadInOneScript() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        bench.runner.reply("safari.snapshot", safariReply([front, back]))
        let snapshot = try await driver.snapshot()
        #expect(snapshot.browser == .safari && snapshot.isRunning)
        #expect(snapshot.windows.map(\.ref) == [safariWindow("5"), safariWindow("7")])
        #expect(snapshot.windows.map(\.isFrontmost) == [true, false])
        #expect(snapshot.windows.map(\.isMinimized) == [false, true])
        #expect(snapshot.windows.map(\.kind) == [.normal, .normal])
        #expect(snapshot.windows[0].frame == WindowFrame(x: 10, y: 30, width: 1200, height: 800))
        #expect(snapshot.allTabs.map(\.ref) == [safariTab("5", "s1"), safariTab("5", "s2"), safariTab("7", "s3")])
        #expect(snapshot.allTabs.map(\.title) == ["A", "B", "C"])
        #expect(snapshot.allTabs.map(\.url) == ["https://a.example/", "https://b.example/", "https://c.example/"])
        #expect(snapshot.allTabs.map(\.index) == [0, 1, 0])
        #expect(snapshot.allTabs.map(\.isActive) == [false, true, true])
        #expect(snapshot.allTabs.allSatisfy { !$0.isLoading })
        #expect(bench.runner.labels == ["safari.snapshot"])
    }

    @Test func privateWindowsNeverLeaveTheDriver() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        // First as the script answers (already filtered), then as a script that failed to filter would.
        bench.runner.reply("safari.snapshot", safariReply([hidden, front]), safariReply([hidden, front], filtering: false))
        for _ in 0..<2 {
            let snapshot = try await driver.snapshot()
            #expect(snapshot.windows.map(\.ref.id) == ["5"])
            #expect(!snapshot.allTabs.contains { $0.url.contains("bank") || $0.title == "Bank" })
            // The front window is the private one, so no listed window is the front window.
            #expect(!snapshot.windows.contains { $0.isFrontmost })
        }
        // The script the driver sent carries the check and the markers.
        let source = try #require(bench.runner.last("safari.snapshot")?.source)
        #expect(source.contains("on lifeboatIsPrivate(windowName, exactNames, namePatterns, nameNeedles)"))
        #expect(source.contains("\"Private Browsing\""))
        #expect(source.contains("\"Navigation privée\""))
    }

    @Test func tabIdsSurviveReorderingNavigationAndClosing() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        let navigated = SafariTab(url: "https://b.example/next", title: "B2")
        bench.runner.reply(
            "safari.snapshot",
            safariReply([SafariWindow(id: 5, name: "A", tabs: [tabA, tabB, tabC])]),
            safariReply([SafariWindow(id: 5, name: "A", tabs: [tabC, tabA, tabB])]),
            safariReply([SafariWindow(id: 5, name: "A", tabs: [tabC, tabA, navigated])]),
            safariReply([SafariWindow(id: 5, name: "A", tabs: [tabC, navigated])]),
            safariReply([SafariWindow(id: 5, name: "A", tabs: [tabC]), SafariWindow(id: 8, name: "B2", tabs: [navigated])]))
        #expect(try await driver.snapshot().allTabs.map(\.ref.id) == ["s1", "s2", "s3"])
        #expect(try await driver.snapshot().allTabs.map(\.ref.id) == ["s3", "s1", "s2"])
        #expect(try await driver.snapshot().allTabs.map(\.ref.id) == ["s3", "s1", "s2"])
        #expect(try await driver.snapshot().allTabs.map(\.ref.id) == ["s3", "s2"])
        // Dragged out into its own window: the same tab, in another window.
        #expect(try await driver.snapshot().allTabs.map(\.ref) == [safariTab("5", "s3"), safariTab("8", "s2")])
    }

    @Test func tabIdsStartOverWhenSafariRestarts() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        bench.runner.reply("safari.snapshot", safariReply([front]))
        #expect(try await driver.snapshot().allTabs.map(\.ref.id) == ["s1", "s2"])
        bench.workspace.quit(Bench.safariBundle)
        #expect(try await driver.snapshot() == .notRunning(.safari))
        bench.workspace.start(Bench.safariBundle)
        // The same pages in a window with the same id are new tabs; an old ref names nothing.
        #expect(try await driver.snapshot().allTabs.map(\.ref.id) == ["s3", "s4"])
        bench.runner.reply("safari.closeTab", ["ok"])
        await #expect(throws: DriverError.tabNotFound) { try await driver.close(tab: safariTab("5", "s1")) }
        #expect(bench.runner.count("safari.closeTab") == 0)
    }

    @Test func aBrowserThatIsNotInstalledOrNotRunningIsNeverSentAnything() async throws {
        let bench = Bench()
        let driver = SafariDriver(entry: Bench.safariEntry, environment: bench.environment(), privateWindowMarkers: .builtIn)
        #expect(await driver.accessStatus() == .notInstalled)
        await #expect(throws: DriverError.notInstalled) { try await driver.snapshot() }
        await #expect(throws: DriverError.notInstalled) { try await driver.open(OpenRequest(url: article)) }

        bench.workspace.install(Bench.safariBundle)
        #expect(await driver.isInstalled())
        #expect(await driver.isRunning() == false)
        #expect(await driver.accessStatus() == .browserNotRunning)
        #expect(try await driver.snapshot() == .notRunning(.safari))
        await #expect(throws: DriverError.notRunning) { try await driver.focus(tab: safariTab("5", "s1")) }
        await #expect(throws: DriverError.notRunning) { try await driver.focus(window: safariWindow("5")) }
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.automation.silentReadCount == 0 && bench.automation.promptCount == 0)
    }

    @Test(arguments: [
        (AutomationConsent.notDetermined, DriverError.accessNotDetermined),
        (AutomationConsent.denied, DriverError.accessDenied),
    ])
    func nothingIsSentWithoutConsent(consent: AutomationConsent, error: DriverError) async {
        let bench = Bench()
        let driver = bench.readySafari()
        bench.automation.set(Bench.safariBundle, consent)
        await #expect(throws: error) { try await driver.snapshot() }
        await #expect(throws: error) { try await driver.focus(tab: safariTab("5", "s1")) }
        await #expect(throws: error) { try await driver.close(tab: safariTab("5", "s1")) }
        await #expect(throws: error) { try await driver.navigate(tab: safariTab("5", "s1"), to: article) }
        await #expect(throws: error) { try await driver.close(window: safariWindow("5")) }
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.automation.promptCount == 0)
    }

    @Test func scriptFailuresBecomeDriverErrors() async {
        let bench = Bench()
        let driver = bench.readySafari()
        for (number, expected) in [(-1712, DriverError.timedOut), (-600, DriverError.notRunning), (-1743, DriverError.accessDenied)] {
            bench.automation.set(Bench.safariBundle, .granted)
            bench.runner.clear("safari.snapshot")
            bench.runner.fail("safari.snapshot", number: number)
            await #expect(throws: expected) { try await driver.snapshot() }
        }
    }

    @Test func aSnapshotCaughtMidChangeIsTakenAgainOnce() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        let torn: ScriptValue = [.text(SafariScripts.snapshotMarker), [[5, 1, "A", [0, 0, 10, 10], false, 1, ["https://a.example/", "https://b.example/"], ["A"]]]]
        bench.runner.reply("safari.snapshot", torn, safariReply([front]))
        #expect(try await driver.snapshot().allTabs.count == 2)
        #expect(bench.runner.count("safari.snapshot") == 2)
    }

    // The script says so itself when a window opened or closed while it was reading (it may have
    // been a private one): nothing it read is used, and the driver asks once more.
    @Test func windowsThatChangedWhileBeingReadAreReadAgainOnce() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        let changed: ScriptValue = [.text(SafariScripts.snapshotMarker), .text(SafariScripts.snapshotChanged)]
        bench.runner.reply("safari.snapshot", changed, safariReply([front]))
        #expect(try await driver.snapshot().allTabs.count == 2)
        #expect(bench.runner.count("safari.snapshot") == 2)

        // If it keeps changing, the request fails rather than report a half-read browser.
        bench.runner.clear("safari.snapshot")
        bench.runner.reply("safari.snapshot", changed)
        await #expect(throws: DriverError.self) { try await driver.snapshot() }
    }

    @Test func withoutMarkersGivenTheInstalledSafarisAreRead() async throws {
        let bench = Bench()
        bench.workspace.install(Bench.safariBundle)
        bench.workspace.start(Bench.safariBundle, announce: false)
        bench.automation.set(Bench.safariBundle, .granted)
        let driver = SafariDriver(entry: Bench.safariEntry, environment: bench.environment())
        bench.runner.reply("safari.snapshot", safariReply([hidden, front], filtering: false))
        #expect(try await driver.snapshot().windows.map(\.ref.id) == ["5"])
        // The same script text every time, so its compiled form is reused.
        _ = try await driver.snapshot()
        let sources = bench.runner.scripts.map(\.source)
        #expect(sources.count == 2 && sources[0] == sources[1])
        #expect(sources[0].contains("\"Private Browsing\""))
    }
}

@Suite("Safari driver: opening", .timeLimit(.minutes(1)))
struct SafariDriverOpenTests {
    @Test func aTabOpensInTheFrontWindowAndIsIdentified() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        let withNew = SafariWindow(id: 5, name: "B", currentTab: 3, tabs: [tabA, tabB, SafariTab(url: "https://example.com/article", title: "Article")])
        bench.runner.reply("safari.snapshot", safariReply([front, back]), safariReply([withNew, back]))
        bench.runner.reply("safari.openTab", ["ok", 5, 3])
        let result = try await driver.open(OpenRequest(url: article))
        #expect(result == OpenResult(tab: safariTab("5", "s4"), window: safariWindow("5")))
        #expect(bench.runner.labels == ["safari.snapshot", "safari.openTab", "safari.snapshot"])
        let source = try #require(bench.runner.last("safari.openTab")?.source)
        #expect(source.contains("make new tab at end of tabs of window id 5 with properties {URL:\"https://example.com/article\"}"))
        #expect(source.contains("set current tab of window id 5 to newTab"))
        #expect(bench.workspace.opened.isEmpty && bench.workspace.launches.isEmpty)
    }

    @Test func aTabOpensInTheWindowThatWasAskedForInTheBackground() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        bench.runner.reply("safari.snapshot", safariReply([front, back]))
        bench.runner.reply("safari.openTab", ["ok", 7, 2])
        let result = try await driver.open(OpenRequest(url: article, placement: .tab(in: safariWindow("7")), activate: false))
        #expect(result.window == safariWindow("7"))
        let source = try #require(bench.runner.last("safari.openTab")?.source)
        #expect(source.contains("tabs of window id 7"))
        #expect(!source.contains("set current tab") && !source.contains("\tactivate"))
    }

    @Test func aTabIsNeverPutInAPrivateWindow() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        // Only a private window is open: the address gets a window of its own.
        let made = SafariWindow(id: 12, name: "Article", tabs: [SafariTab(url: "https://example.com/article", title: "Article")])
        bench.runner.reply("safari.snapshot", safariReply([hidden]), safariReply([made, hidden]))
        bench.runner.reply("safari.openWindow", ["ok", 12, 1])
        let result = try await driver.open(OpenRequest(url: article))
        #expect(result == OpenResult(tab: safariTab("12", "s1"), window: safariWindow("12")))
        #expect(bench.runner.count("safari.openTab") == 0)
        #expect(!bench.runner.scripts.contains { $0.source.contains("window id 9") })
    }

    // F5 requirement 3: "In Safari it is a small standard window, and settings say so."
    @Test func theMiniWindowIsASmallOrdinaryWindow() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        let made = SafariWindow(id: 12, name: "Article", bounds: [900, 80, 1380, 720], tabs: [SafariTab(url: "https://example.com/article", title: "Article")])
        bench.runner.reply("safari.snapshot", safariReply([made, front]))
        bench.runner.reply("safari.openWindow", ["ok", 12, 1])
        let frame = WindowFrame(x: 900, y: 80, width: 480, height: 640)
        let result = try await driver.open(OpenRequest(url: article, profile: "Profile 1", placement: .miniWindow(frame: frame)))
        #expect(result.window == safariWindow("12"))
        let source = try #require(bench.runner.last("safari.openWindow")?.source)
        #expect(source.contains("make new document with properties {URL:\"https://example.com/article\"}"))
        #expect(source.contains("set bounds of window id newWindowID to {900, 80, 1380, 720}"))
        // An ordinary window, and it is reported as one. The profile was ignored: Safari offers none.
        #expect(try await driver.snapshot().window(safariWindow("12"))?.kind == .normal)
        #expect(!driver.descriptor.capabilities.chromelessMiniWindow)
        #expect(!bench.runner.scripts.contains { $0.source.contains("Profile 1") })

        // Without a frame: centred on the main display.
        _ = try await driver.open(OpenRequest(url: article, placement: .miniWindow(frame: nil)))
        #expect(bench.runner.last("safari.openWindow")?.source.contains("to {460, 90, 980, 810}") == true)
    }

    @Test func aNewWindowThatCannotBeIdentifiedIsStillOpen() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        bench.runner.reply("safari.openWindow", ["opened"])
        let result = try await driver.open(OpenRequest(url: article, placement: .newWindow))
        #expect(result == OpenResult(tab: nil, window: nil))
        #expect(bench.runner.labels == ["safari.openWindow"])
        #expect(bench.workspace.opened.isEmpty)
    }

    @Test func withoutConsentSafariOpensTheAddressItselfAndNothingIsAsked() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        bench.automation.set(Bench.safariBundle, .notDetermined)
        let result = try await driver.open(OpenRequest(url: article, activate: false))
        #expect(result == OpenResult(tab: nil, window: nil))
        #expect(bench.workspace.opened == [FakeWorkspace.Opened(
            urls: [article], application: FakeWorkspace.applicationURL(Bench.safariBundle), activate: false)])
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.automation.promptCount == 0)
    }

    // F5 requirement 8: "If the target browser is not running, Lifeboat starts it and still opens the link."
    @Test func aSafariThatIsNotRunningIsStartedWithTheLink() async throws {
        let bench = Bench()
        bench.workspace.install(Bench.safariBundle)
        let driver = SafariDriver(entry: Bench.safariEntry, environment: bench.environment(), privateWindowMarkers: .builtIn)
        let result = try await driver.open(OpenRequest(url: article))
        #expect(result == OpenResult(tab: nil, window: nil))
        #expect(bench.workspace.opened.count == 1)
        #expect(await driver.isRunning())
        #expect(bench.runner.scripts.isEmpty)
    }

    @Test func whenConsentIsKnownASafariThatIsNotRunningIsStartedAndThePagePlacedExactly() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        let made = SafariWindow(id: 3, name: "Article", tabs: [SafariTab(url: "https://example.com/article", title: "Article")])
        bench.runner.reply("safari.snapshot", safariReply([front]), safariReply([]), safariReply([made]))
        bench.runner.reply("safari.openWindow", ["ok", 3, 1])
        _ = try await driver.snapshot()
        bench.workspace.quit(Bench.safariBundle)
        #expect(await driver.accessStatus() == .granted)

        let result = try await driver.open(OpenRequest(url: article))
        #expect(bench.workspace.launches.count == 1)
        #expect(bench.workspace.opened.isEmpty)
        #expect(result == OpenResult(tab: safariTab("3", "s3"), window: safariWindow("3")))
        #expect(bench.automation.promptCount == 0)
    }

    @Test func anAddressWithoutASchemeIsRefused() async {
        let bench = Bench()
        let driver = bench.readySafari()
        let bare = URL(string: "example.com/page")!
        await #expect(throws: DriverError.self) { try await driver.open(OpenRequest(url: bare)) }
        await #expect(throws: DriverError.self) { try await driver.navigate(tab: safariTab("5", "s1"), to: bare) }
        #expect(bench.runner.scripts.isEmpty && bench.workspace.opened.isEmpty)
    }
}

@Suite("Safari driver: acting on tabs and windows", .timeLimit(.minutes(1)))
struct SafariDriverActionTests {
    @Test func aTabIsAddressedByWhereItIsNowGuardedByItsAddress() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        bench.runner.reply("safari.snapshot", safariReply([front, back]))
        for label in ["safari.focusTab", "safari.closeTab", "safari.navigate"] { bench.runner.reply(label, ["ok"]) }
        let tab = try await driver.snapshot().windows[0].tabs[1].ref
        bench.runner.resetLog()

        try await driver.focus(tab: tab)
        try await driver.navigate(tab: tab, to: article)
        try await driver.close(tab: tab)
        // Each action looks first, then acts.
        #expect(bench.runner.labels == ["safari.snapshot", "safari.focusTab", "safari.snapshot", "safari.navigate", "safari.snapshot", "safari.closeTab"])
        let focus = try #require(bench.runner.last("safari.focusTab")?.source)
        #expect(focus.contains("if currentURL is not \"https://b.example/\" then return {\"stale\"}"))
        #expect(focus.contains("set current tab of window id 5 to tab 2 of window id 5"))
        #expect(bench.runner.last("safari.navigate")?.source.contains("set URL of tab 2 of window id 5 to \"https://example.com/article\"") == true)
        #expect(bench.runner.last("safari.closeTab")?.source.contains("close tab 2 of window id 5") == true)
    }

    @Test func aTabThatMovedSinceTheLastLookIsFoundAtItsNewPlace() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        let three = SafariWindow(id: 5, name: "A", tabs: [tabA, tabB, tabC])
        let two = SafariWindow(id: 5, name: "B", tabs: [tabB, tabC])
        // The caller's look, the driver's look, then the tab strip after tab A closed.
        bench.runner.reply("safari.snapshot", safariReply([three]), safariReply([three]), safariReply([two]))
        bench.runner.reply("safari.closeTab", ["stale"], ["ok"])
        let tab = try await driver.snapshot().windows[0].tabs[1].ref
        #expect(tab == safariTab("5", "s2"))

        try await driver.close(tab: tab)
        let attempts = bench.runner.scripts.filter { $0.label == "safari.closeTab" }.map(\.source)
        #expect(attempts.count == 2)
        #expect(attempts[0].contains("close tab 2 of window id 5"))
        // Tab B is the first tab now. Tab C, which took its old place, is not touched.
        #expect(attempts[1].contains("close tab 1 of window id 5"))
        #expect(attempts[1].contains("if currentURL is not \"https://b.example/\""))
    }

    @Test func aTabThatIsGoneIsNotFoundAndNothingElseIsTouched() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        bench.runner.reply("safari.snapshot", safariReply([front]), safariReply([SafariWindow(id: 5, name: "A", tabs: [tabA])]))
        bench.runner.reply("safari.closeTab", ["ok"])
        let tab = try await driver.snapshot().windows[0].tabs[1].ref
        await #expect(throws: DriverError.tabNotFound) { try await driver.close(tab: tab) }
        #expect(bench.runner.count("safari.closeTab") == 0)

        // An id that was never handed out, and a ref of another browser.
        await #expect(throws: DriverError.tabNotFound) { try await driver.focus(tab: safariTab("5", "s99")) }
        await #expect(throws: DriverError.tabNotFound) { try await driver.focus(tab: TabRef(browser: .chrome, windowID: "5", id: "s1")) }
        #expect(bench.runner.count("safari.focusTab") == 0)
    }

    @Test func aTabStripThatKeepsChangingGivesUpAfterTwoLooks() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        bench.runner.reply("safari.snapshot", safariReply([front]))
        bench.runner.reply("safari.focusTab", ["stale"])
        let tab = try await driver.snapshot().windows[0].tabs[0].ref
        await #expect(throws: DriverError.tabNotFound) { try await driver.focus(tab: tab) }
        #expect(bench.runner.count("safari.focusTab") == 2)
    }

    @Test func windowActions() async throws {
        let bench = Bench()
        let driver = bench.readySafari()
        bench.runner.reply("safari.snapshot", safariReply([front]))
        for label in ["safari.focusWindow", "safari.closeWindow", "safari.setFrame"] { bench.runner.reply(label, ["ok"]) }
        try await driver.focus(window: safariWindow("5"))
        try await driver.setFrame(WindowFrame(x: 0, y: 25, width: 1000, height: 700), of: safariWindow("5"))
        try await driver.close(window: safariWindow("5"))
        // One look first, to know the window is one the driver lists. After that it is known.
        #expect(bench.runner.labels == ["safari.snapshot", "safari.focusWindow", "safari.setFrame", "safari.closeWindow"])
        #expect(bench.runner.last("safari.focusWindow")?.source.contains("set index of window id 5 to 1") == true)
        #expect(bench.runner.last("safari.setFrame")?.source.contains("set bounds of window id 5 to {0, 25, 1000, 725}") == true)
        #expect(bench.runner.last("safari.closeWindow")?.source.contains("close window id 5") == true)

        bench.runner.clear("safari.setFrame")
        bench.runner.reply("safari.setFrame", ["no-window"])
        await #expect(throws: DriverError.windowNotFound) {
            try await driver.setFrame(WindowFrame(x: 0, y: 0, width: 1, height: 1), of: safariWindow("5"))
        }
        bench.runner.clear("safari.closeWindow")
        bench.runner.reply("safari.closeWindow", ["not-running"])
        await #expect(throws: DriverError.notRunning) { try await driver.close(window: safariWindow("5")) }

        // A window the driver does not list is never acted on: not a private one, even when its id
        // is known, and not one that does not exist. One fresh look, then the answer.
        bench.runner.clear("safari.snapshot")
        bench.runner.reply("safari.snapshot", safariReply([hidden, front]))
        bench.runner.clear("safari.closeWindow")
        bench.runner.reply("safari.closeWindow", ["ok"])
        bench.runner.resetLog()
        await #expect(throws: DriverError.windowNotFound) { try await driver.close(window: safariWindow("9")) }
        await #expect(throws: DriverError.windowNotFound) {
            try await driver.setFrame(WindowFrame(x: 0, y: 0, width: 500, height: 500), of: safariWindow("9"))
        }
        await #expect(throws: DriverError.windowNotFound) { try await driver.focus(window: safariWindow("404")) }
        #expect(bench.runner.labels == ["safari.snapshot", "safari.snapshot", "safari.snapshot"])

        // A window id that is not a number cannot be one of Safari's, and never becomes script text.
        bench.runner.resetLog()
        await #expect(throws: DriverError.windowNotFound) {
            try await driver.close(window: safariWindow("5\ntell application \"Finder\" to quit"))
        }
        await #expect(throws: DriverError.windowNotFound) { try await driver.focus(window: WindowRef(browser: .chrome, id: "5")) }
        #expect(bench.runner.scripts.isEmpty)
    }
}
