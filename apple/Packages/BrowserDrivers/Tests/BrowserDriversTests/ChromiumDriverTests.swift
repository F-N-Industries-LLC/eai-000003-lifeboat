import Foundation
import Testing
@testable import BrowserDrivers

private let work = ChromeWindow(id: "101", index: 1, bounds: [40, 60, 1320, 860], activeTab: 2, tabs: [
    ChromeTab(id: "11", title: "Inbox", url: "https://mail.example.com/"),
    ChromeTab(id: "12", title: "Q3 budget", url: "https://docs.example.com/q3"),
])
private let home = ChromeWindow(id: "102", index: 2, tabs: [
    ChromeTab(id: "21", title: "News", url: "https://news.example.com/"),
])
private let secret = ChromeWindow(id: "900", index: 1, mode: "incognito", tabs: [
    ChromeTab(id: "91", title: "Secret", url: "https://secret.example.com/"),
])

private func chromeTab(_ window: String, _ id: String) -> TabRef { TabRef(browser: .chrome, windowID: window, id: id) }
private func chromeWindow(_ id: String) -> WindowRef { WindowRef(browser: .chrome, id: id) }
private let article = URL(string: "https://example.com/article")!

@Suite("Chromium driver: presence, access and snapshots", .timeLimit(.minutes(1)))
struct ChromiumDriverSnapshotTests {
    @Test func describesItselfFromTheCatalogue() {
        let bench = Bench()
        let driver = bench.readyChrome()
        #expect(driver.descriptor.id == .chrome)
        #expect(driver.descriptor.bundleIdentifier == "com.google.Chrome")
        #expect(driver.descriptor.family == .chromium)
        #expect(driver.descriptor.capabilities.profiles)
        #expect(driver.descriptor.capabilities.chromelessMiniWindow)
        #expect(!driver.descriptor.capabilities.liveEvents)
        #expect(driver.privateWindowDetection == .reportedByBrowser)
        #expect(driver.localStateURL.path == "/nonexistent/Application Support/Google/Chrome/Local State")
        #expect(ChromiumDriver(browser: .brave, environment: bench.environment())?.descriptor.id == .brave)
        #expect(ChromiumDriver(browser: .safari, environment: bench.environment()) == nil)
        #expect(ChromiumDriver(browser: "netscape", environment: bench.environment()) == nil)
    }

    @Test func theWholeBrowserIsReadInOneScript() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", chromiumReply([work, home]))
        let snapshot = try await driver.snapshot()
        #expect(snapshot.isRunning)
        #expect(snapshot.windows.map(\.ref) == [chromeWindow("101"), chromeWindow("102")])
        #expect(snapshot.allTabs.map(\.title) == ["Inbox", "Q3 budget", "News"])
        #expect(snapshot.windows[0].activeTab?.ref == chromeTab("101", "12"))
        #expect(bench.runner.labels == ["chromium.snapshot"])
        #expect(bench.automation.promptCount == 0)
    }

    @Test func incognitoWindowsNeverLeaveTheDriver() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        var behind = work
        behind.index = 2
        bench.runner.reply("chromium.snapshot", chromiumReply([secret, behind]))
        let snapshot = try await driver.snapshot()
        #expect(snapshot.windows.map(\.ref.id) == ["101"])
        #expect(!snapshot.allTabs.contains { $0.url.contains("secret") || $0.title == "Secret" })
        // The front window is the Incognito one, so no listed window is the front window.
        #expect(!snapshot.windows.contains { $0.isFrontmost })
    }

    @Test func aBrowserThatIsNotInstalledSaysSo() async {
        let bench = Bench()
        let driver = ChromiumDriver(entry: Bench.chromeEntry, environment: bench.environment())
        #expect(await driver.isInstalled() == false)
        #expect(await driver.isRunning() == false)
        #expect(await driver.accessStatus() == .notInstalled)
        #expect(await driver.requestAccess() == .notInstalled)
        await #expect(throws: DriverError.notInstalled) { try await driver.snapshot() }
        await #expect(throws: DriverError.notInstalled) { try await driver.open(OpenRequest(url: article)) }
        await #expect(throws: DriverError.notInstalled) { try await driver.launch() }
        await #expect(throws: DriverError.notInstalled) { try await driver.focus(tab: chromeTab("1", "2")) }
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.automation.silentReadCount == 0 && bench.automation.promptCount == 0)
    }

    // Seen with Chrome 158: a driver's first question about consent was answered "there is no such
    // application running" while Chrome was running, moments after Chrome had been handed a
    // command line. The question is put once more before the browser is called not running.
    @Test func consentIsAskedAboutOnceMoreWhenTheSystemCannotFindARunningBrowser() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.automation.answerFirst(Bench.chromeBundle, [.targetNotRunning])
        #expect(await driver.accessStatus() == .granted)
        #expect(bench.automation.silentReadCount == 2)
        #expect(bench.automation.promptCount == 0)
        // Known now: no further question for this run of the browser.
        #expect(await driver.accessStatus() == .granted)
        #expect(bench.automation.silentReadCount == 2)

        // Twice the same answer is believed, and nothing is sent.
        let other = Bench()
        let second = other.readyChrome()
        other.automation.answerFirst(Bench.chromeBundle, [.targetNotRunning, .targetNotRunning])
        #expect(await second.accessStatus() == .browserNotRunning)
        #expect(other.automation.silentReadCount == 2)
        other.automation.answerFirst(Bench.chromeBundle, [.targetNotRunning, .targetNotRunning])
        await #expect(throws: DriverError.notRunning) { try await second.focus(window: chromeWindow("1")) }
        #expect(other.runner.scripts.isEmpty)
        #expect(other.automation.promptCount == 0)
    }

    @Test func aBrowserThatIsNotRunningIsNeverSentAnything() async throws {
        let bench = Bench()
        bench.workspace.install(Bench.chromeBundle)
        let driver = ChromiumDriver(entry: Bench.chromeEntry, environment: bench.environment())
        #expect(await driver.isInstalled())
        #expect(await driver.isRunning() == false)
        #expect(await driver.accessStatus() == .browserNotRunning)
        #expect(await driver.requestAccess() == .browserNotRunning)
        #expect(try await driver.snapshot() == .notRunning(.chrome))
        await #expect(throws: DriverError.notRunning) { try await driver.focus(tab: chromeTab("1", "2")) }
        await #expect(throws: DriverError.notRunning) { try await driver.close(window: chromeWindow("1")) }
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.workspace.launches.isEmpty)
        #expect(bench.automation.silentReadCount == 0 && bench.automation.promptCount == 0)
    }

    @Test(arguments: [
        (AutomationConsent.notDetermined, AccessStatus.notDetermined, DriverError.accessNotDetermined),
        (AutomationConsent.denied, AccessStatus.denied, DriverError.accessDenied),
    ])
    func nothingIsSentWithoutConsent(consent: AutomationConsent, status: AccessStatus, error: DriverError) async {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.automation.set(Bench.chromeBundle, consent)
        #expect(await driver.accessStatus() == status)
        await #expect(throws: error) { try await driver.snapshot() }
        await #expect(throws: error) { try await driver.focus(tab: chromeTab("101", "11")) }
        await #expect(throws: error) { try await driver.close(tab: chromeTab("101", "11")) }
        await #expect(throws: error) { try await driver.navigate(tab: chromeTab("101", "11"), to: article) }
        await #expect(throws: error) { try await driver.focus(window: chromeWindow("101")) }
        await #expect(throws: error) { try await driver.setFrame(WindowFrame(x: 0, y: 0, width: 1, height: 1), of: chromeWindow("101")) }
        // Not one Apple Event: a request can never bring up the consent prompt by accident.
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.automation.promptCount == 0)
    }

    @Test func onlyRequestAccessAsksTheUser() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.automation.set(Bench.chromeBundle, .notDetermined, whenAsked: .granted)
        #expect(await driver.accessStatus() == .notDetermined)
        #expect(bench.automation.promptCount == 0)
        #expect(await driver.requestAccess() == .granted)
        #expect(bench.automation.promptCount == 1)
        #expect(await driver.accessStatus() == .granted)
        bench.runner.reply("chromium.snapshot", chromiumReply([work]))
        #expect(try await driver.snapshot().windows.count == 1)
    }

    @Test func aRefusalIsReported() async {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.automation.set(Bench.chromeBundle, .notDetermined, whenAsked: .denied)
        #expect(await driver.requestAccess() == .denied)
        #expect(await driver.accessStatus() == .denied)
        await #expect(throws: DriverError.accessDenied) { try await driver.snapshot() }
        #expect(bench.runner.scripts.isEmpty)
    }

    @Test func consentIsConfirmedOncePerBrowserProcessNotOncePerPoll() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", chromiumReply([work]))
        for _ in 0..<5 { _ = try await driver.snapshot() }
        #expect(bench.automation.silentReadCount == 1)
        // A new browser process is asked about again.
        bench.workspace.quit(Bench.chromeBundle)
        bench.workspace.start(Bench.chromeBundle)
        _ = try await driver.snapshot()
        #expect(bench.automation.silentReadCount == 2)
    }

    @Test func consentTakenAwayWhileRunningIsNoticedFromTheScriptError() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", chromiumReply([work]))
        _ = try await driver.snapshot()
        // The user switches Lifeboat off under Privacy & Security, Automation.
        bench.automation.set(Bench.chromeBundle, .denied)
        bench.runner.clear("chromium.snapshot")
        bench.runner.fail("chromium.snapshot", number: -1743, message: "Not authorized to send Apple events to Google Chrome.")
        await #expect(throws: DriverError.accessDenied) { try await driver.snapshot() }
        #expect(await driver.accessStatus() == .denied)
        // And from then on nothing more is sent.
        let sent = bench.runner.scripts.count
        await #expect(throws: DriverError.accessDenied) { try await driver.snapshot() }
        #expect(bench.runner.scripts.count == sent)
    }

    @Test(arguments: [
        (-1712, DriverError.timedOut),
        (-600, DriverError.notRunning),
        (-609, DriverError.notRunning),
        (-1744, DriverError.accessNotDetermined),
        (-1708, DriverError.unsupported("Apple Events")),
    ])
    func scriptFailuresBecomeDriverErrors(number: Int, expected: DriverError) async {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.fail("chromium.snapshot", number: number)
        await #expect(throws: expected) { try await driver.snapshot() }
    }

    @Test func aBrowserThatQuitsBetweenTheCheckAndTheScriptIsNotRunning() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", ["not-running"])
        #expect(try await driver.snapshot() == .notRunning(.chrome))
    }

    @Test func aSnapshotCaughtMidChangeIsTakenAgainOnce() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        let torn: ScriptValue = [
            .text(ChromiumScripts.snapshotMarker), ["normal"], [1],
            ["101"], [1], ["normal"], [[0, 0, 10, 10]], [false], [1],
            [["11", "12"]], [["Inbox"]], [["https://a.example/", "https://b.example/"]], [[false, false]],
        ]
        bench.runner.reply("chromium.snapshot", torn, chromiumReply([work]))
        #expect(try await driver.snapshot().allTabs.count == 2)
        #expect(bench.runner.count("chromium.snapshot") == 2)

        bench.runner.clear("chromium.snapshot")
        bench.runner.reply("chromium.snapshot", torn)
        do {
            _ = try await driver.snapshot()
            Issue.record("expected a failure")
        } catch let error as DriverError {
            guard case .failed = error else {
                Issue.record("expected .failed, got \(error)")
                return
            }
        } catch {
            Issue.record("unexpected \(error)")
        }
        #expect(bench.runner.count("chromium.snapshot") == 4)
    }

    @Test func anAnswerOfAnotherShapeIsAFailureNotACrash() async {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", "hello")
        do {
            _ = try await driver.snapshot()
            Issue.record("expected a failure")
        } catch let error as DriverError {
            guard case .failed = error else {
                Issue.record("expected .failed, got \(error)")
                return
            }
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func launchStartsTheBrowserWithoutBringingItForward() async throws {
        let bench = Bench()
        bench.workspace.install(Bench.chromeBundle)
        let driver = ChromiumDriver(entry: Bench.chromeEntry, environment: bench.environment())
        try await driver.launch()
        #expect(bench.workspace.launches == [
            FakeWorkspace.Launch(application: FakeWorkspace.applicationURL(Bench.chromeBundle), arguments: [], activate: false),
        ])
        #expect(await driver.isRunning())
        // Already running: nothing more is started.
        try await driver.launch()
        #expect(bench.workspace.launches.count == 1)
        #expect(bench.runner.scripts.isEmpty)
    }

    @Test func launchWaitsUntilTheBrowserHasFinishedStarting() async throws {
        let bench = Bench()
        bench.workspace.install(Bench.chromeBundle)
        bench.workspace.launchStartsProcess = false
        let workspace = bench.workspace
        // The process appears while the driver waits, and finishes launching a little later.
        bench.immediate.onSleep = { count in
            if count == 2 { workspace.start(Bench.chromeBundle, finishedLaunching: false) }
            if count == 4 { workspace.finishLaunching(Bench.chromeBundle) }
        }
        let driver = ChromiumDriver(entry: Bench.chromeEntry, environment: bench.environment())
        try await driver.launch()
        #expect(bench.immediate.sleeps.count == 4)
        #expect(bench.workspace.launches.count == 1)
    }

    @Test func launchGivesUpAfterItsTimeout() async {
        let bench = Bench()
        bench.workspace.install(Bench.chromeBundle)
        bench.workspace.launchStartsProcess = false
        let driver = ChromiumDriver(entry: Bench.chromeEntry, environment: bench.environment())
        await #expect(throws: DriverError.timedOut) { try await driver.launch() }
        // launchTimeout 1 s at 0.1 s a look.
        #expect(bench.immediate.sleeps.count == 10)
    }

    @Test func profilesComeFromTheInjectedLocalStateFile() async throws {
        let bench = Bench()
        bench.workspace.install(Bench.chromeBundle)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Local State")
        try Data(localStateFixture.utf8).write(to: file)

        let driver = ChromiumDriver(entry: Bench.chromeEntry, environment: bench.environment(), localStateURL: file)
        #expect(await driver.profiles().map(\.directory) == ["Profile 1", "Default", "Profile 3", "Profile 4", "Profile 2"])
        // Reading never needs the browser, consent or a script.
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.automation.silentReadCount == 0)

        // The default path is under the injected Application Support folder.
        let nested = folder.appendingPathComponent("Google/Chrome")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(localStateFixture.utf8).write(to: nested.appendingPathComponent("Local State"))
        let byDefault = ChromiumDriver(entry: Bench.chromeEntry, environment: bench.environment(supportDirectory: folder))
        #expect(await byDefault.profiles().count == 5)

        // A browser that has never been started has no such file.
        let fresh = ChromiumDriver(entry: BrowserCatalogEntry.entry(for: .brave)!, environment: bench.environment(supportDirectory: folder))
        #expect(await fresh.profiles().isEmpty)
        #expect(fresh.localStateURL.path.hasSuffix("BraveSoftware/Brave-Browser/Local State"))
    }
}

@Suite("Chromium driver: opening", .timeLimit(.minutes(1)))
struct ChromiumDriverOpenTests {
    @Test func aTabOpensInTheFrontOrdinaryWindowAndIsIdentified() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", chromiumReply([work, home]))
        bench.runner.reply("chromium.openTab", ["ok", "101", "77"])
        let result = try await driver.open(OpenRequest(url: article))
        #expect(result == OpenResult(tab: chromeTab("101", "77"), window: chromeWindow("101")))
        #expect(bench.runner.labels == ["chromium.snapshot", "chromium.openTab"])
        let source = try #require(bench.runner.last("chromium.openTab")?.source)
        #expect(source.contains("make new tab at end of tabs of window id \"101\" with properties {URL:\"https://example.com/article\"}"))
        // Nothing was started and no command line was used.
        #expect(bench.workspace.executions.isEmpty && bench.workspace.launches.isEmpty)
    }

    @Test func aTabOpensInTheWindowThatWasAskedFor() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", chromiumReply([work, home]))
        bench.runner.reply("chromium.openTab", ["ok", "102", "78"])
        let result = try await driver.open(OpenRequest(url: article, placement: .tab(in: chromeWindow("102")), activate: false))
        #expect(result.tab == chromeTab("102", "78"))
        let source = try #require(bench.runner.last("chromium.openTab")?.source)
        #expect(source.contains("tabs of window id \"102\""))
        // In the background: the user's tab stays the active one and the browser is not brought forward.
        #expect(source.contains("set active tab index of window id \"102\" to previousIndex"))
        #expect(!source.contains("\t\tactivate"))
    }

    @Test func aWindowThatIsGoneFallsBackToTheFrontWindow() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", chromiumReply([work, home]))
        bench.runner.reply("chromium.openTab", ["ok", "101", "79"])
        let result = try await driver.open(OpenRequest(url: article, placement: .tab(in: chromeWindow("555"))))
        #expect(result.window == chromeWindow("101"))
    }

    @Test func withNoOrdinaryWindowTheAddressGetsAWindowAndNeverAnIncognitoTab() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", chromiumReply([secret]))
        bench.runner.reply("chromium.openWindow", ["ok", "300", "301"])
        let result = try await driver.open(OpenRequest(url: article))
        #expect(result == OpenResult(tab: chromeTab("300", "301"), window: chromeWindow("300")))
        #expect(bench.runner.labels == ["chromium.snapshot", "chromium.openWindow"])
        #expect(!bench.runner.scripts.contains { $0.source.contains("900") })
    }

    @Test func aWindowThatClosesJustBeforeTheTabIsMadeGetsANewWindow() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", chromiumReply([work]))
        bench.runner.reply("chromium.openTab", ["no-window"])
        bench.runner.reply("chromium.openWindow", ["ok", "300", "301"])
        let result = try await driver.open(OpenRequest(url: article))
        #expect(result.window == chromeWindow("300"))
    }

    @Test func aNewWindowIsMadeThroughAppleEvents() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.openWindow", ["ok", "300", "301"])
        let result = try await driver.open(OpenRequest(url: article, placement: .newWindow))
        #expect(result == OpenResult(tab: chromeTab("300", "301"), window: chromeWindow("300")))
        #expect(bench.runner.labels == ["chromium.openWindow"])
        let source = try #require(bench.runner.last("chromium.openWindow")?.source)
        #expect(source.contains("set URL of active tab of newWindow to \"https://example.com/article\""))
    }

    @Test func anAddressWithoutASchemeIsRefusedBeforeAnythingHappens() async {
        let bench = Bench()
        let driver = bench.readyChrome()
        // Would otherwise reach the browser's command line, where "--something" is a switch.
        for text in ["--remote-debugging-port=9222", "example.com/page", "/etc/passwd"] {
            let url = URL(string: text)!
            await #expect(throws: DriverError.self) { try await driver.open(OpenRequest(url: url)) }
            await #expect(throws: DriverError.self) { try await driver.navigate(tab: chromeTab("101", "11"), to: url) }
        }
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.workspace.executions.isEmpty && bench.workspace.launches.isEmpty)
    }

    // F3: "Given Work is tied to the Chrome profile "Company", when a pinned tab in Work is clicked,
    // then it opens in a Chrome window signed in to "Company"."
    // F6: "Given the rule "links from Slack open in Chrome profile Company" ... then it opens in a
    // Chrome window signed in to Company."
    @Test func aLinkForANamedProfileGoesThroughTheCommandLineAndItsWindowIsRemembered() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        let company = ChromeWindow(id: "200", index: 1, tabs: [ChromeTab(id: "201", title: "Article", url: "https://example.com/article")])
        var behind = work
        behind.index = 2
        // Before: one window. After the command line has been handed over: the profile's window too.
        bench.runner.reply("chromium.snapshot", chromiumReply([work]), chromiumReply([work]), chromiumReply([company, behind]))

        let result = try await driver.open(OpenRequest(url: article, profile: "Profile 1"))
        #expect(result == OpenResult(tab: chromeTab("200", "201"), window: chromeWindow("200")))
        #expect(bench.workspace.executions == [FakeWorkspace.Execution(
            executable: URL(fileURLWithPath: "/Applications/com.google.Chrome.app/Contents/MacOS/browser"),
            arguments: ["--profile-directory=Profile 1", "https://example.com/article"])])
        // Chrome was running, so nothing was launched and no Apple Event opened anything.
        #expect(bench.workspace.launches.isEmpty)
        #expect(bench.runner.count("chromium.openTab") == 0 && bench.runner.count("chromium.openWindow") == 0)
        #expect(driver.profile(of: chromeWindow("200")) == "Profile 1")
        #expect(driver.profile(of: chromeWindow("101")) == nil)
        #expect(driver.profile(of: WindowRef(browser: .brave, id: "200")) == nil)

        // The next link for that profile goes straight into the remembered window, exactly.
        bench.runner.reply("chromium.openTab", ["ok", "200", "202"])
        let second = try await driver.open(OpenRequest(url: URL(string: "https://example.com/next")!, profile: "Profile 1"))
        #expect(second == OpenResult(tab: chromeTab("200", "202"), window: chromeWindow("200")))
        #expect(bench.runner.last("chromium.openTab")?.source.contains("tabs of window id \"200\"") == true)
        #expect(bench.workspace.executions.count == 1)

        // A link for another profile never lands in that window.
        bench.runner.clear("chromium.snapshot")
        bench.runner.reply("chromium.snapshot", chromiumReply([company, behind]))
        _ = try await driver.open(OpenRequest(url: article, profile: "Profile 2"))
        #expect(bench.workspace.executions.last?.arguments == ["--profile-directory=Profile 2", "https://example.com/article"])
        #expect(bench.runner.count("chromium.openTab") == 1)
    }

    @Test func aNewWindowInAProfileUsesTheNewWindowSwitch() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        let made = ChromeWindow(id: "200", index: 1, tabs: [ChromeTab(id: "201", title: "", url: "https://example.com/article")])
        bench.runner.reply("chromium.snapshot", chromiumReply([work]), chromiumReply([made, work]))
        let result = try await driver.open(OpenRequest(url: article, profile: "Default", placement: .newWindow))
        #expect(bench.workspace.executions.last?.arguments == ["--profile-directory=Default", "--new-window", "https://example.com/article"])
        #expect(result.window == chromeWindow("200"))
    }

    @Test func aProfileNameThatCouldBeASwitchIsIgnored() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", chromiumReply([work]))
        bench.runner.reply("chromium.openTab", ["ok", "101", "77"])
        for name in ["--no-sandbox", "../Other", "a/b", ""] {
            _ = try await driver.open(OpenRequest(url: article, profile: name))
        }
        #expect(bench.workspace.executions.isEmpty)
        #expect(bench.runner.count("chromium.openTab") == 4)
    }

    // F5: "a mini window shows the page" (requirements 2 and 3: chromeless in Chrome, signed in as the user).
    @Test func theMiniWindowIsAnAppWindowFoundAmongTheWindowsAndSizedThroughAppleEvents() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        let mini = ChromeWindow(id: "300", index: 1, bounds: [0, 0, 500, 400], tabs: [ChromeTab(id: "301", title: "Article", url: "https://example.com/article")])
        var behind = work
        behind.index = 2
        bench.runner.reply("chromium.snapshot", chromiumReply([work]), chromiumReply([mini, behind]))
        bench.runner.reply("chromium.setFrame", ["ok"])
        let frame = WindowFrame(x: 900, y: 80, width: 480, height: 640)

        let result = try await driver.open(OpenRequest(url: article, placement: .miniWindow(frame: frame)))
        #expect(result == OpenResult(tab: chromeTab("300", "301"), window: chromeWindow("300")))
        // A running Chrome ignores --window-size, so only --app is passed and the size is set afterwards.
        #expect(bench.workspace.executions.last?.arguments == ["--app=https://example.com/article"])
        let sizing = try #require(bench.runner.last("chromium.setFrame")?.source)
        #expect(sizing.contains("set bounds of window id \"300\" to {900, 80, 1380, 720}"))
        #expect(bench.runner.count("chromium.setFrame") == 1)
        #expect(driver.appWindowIDs == ["300"])

        // From now on that window is reported as a mini window, and no tab is ever added to it.
        let after = try await driver.snapshot()
        #expect(after.window(chromeWindow("300"))?.kind == .app)
        #expect(after.window(chromeWindow("101"))?.kind == .normal)
        #expect(bench.runner.count("chromium.setFrame") == 1)
        bench.runner.reply("chromium.openTab", ["ok", "101", "88"])
        let tab = try await driver.open(OpenRequest(url: article))
        #expect(tab.window == chromeWindow("101"))
        #expect(bench.runner.last("chromium.openTab")?.source.contains("window id \"101\"") == true)
    }

    @Test func aMiniWindowWithoutAFrameIsCentredOnTheMainDisplay() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        let mini = ChromeWindow(id: "300", index: 1, tabs: [ChromeTab(id: "301", title: "", url: "https://example.com/article")])
        bench.runner.reply("chromium.snapshot", chromiumReply([work]), chromiumReply([mini, work]))
        bench.runner.reply("chromium.setFrame", ["ok"])
        _ = try await driver.open(OpenRequest(url: article, placement: .miniWindow(frame: nil)))
        // 520 x 720 in the middle of a 1440 x 900 display.
        #expect(bench.runner.last("chromium.setFrame")?.source.contains("to {460, 90, 980, 810}") == true)
    }

    @Test func aMiniWindowThatRedirectedBeforeTheFirstLookIsStillRecognised() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        let mini = ChromeWindow(id: "300", index: 1, tabs: [ChromeTab(id: "301", title: "Sign in", url: "https://login.example.net/?next=article")])
        bench.runner.reply("chromium.snapshot", chromiumReply([work]), chromiumReply([mini, work]))
        bench.runner.reply("chromium.setFrame", ["ok"])
        let result = try await driver.open(OpenRequest(url: article, placement: .miniWindow(frame: nil)))
        #expect(result.window == chromeWindow("300"))
    }

    // Found with a real Chrome in use: a person can open a window of their own in the very moment
    // Lifeboat asks for a mini window. Their new-tab page must not be taken for the mini window.
    @Test func aWindowTheUserOpensAtThatMomentIsNeverTakenForTheMiniWindow() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        let theirs = ChromeWindow(id: "400", index: 1, tabs: [ChromeTab(id: "401", title: "New Tab", url: "chrome://newtab/")])
        var behind = work
        behind.index = 2
        // Every look while open() waits shows only the user's new window.
        bench.runner.reply("chromium.snapshot", chromiumReply([work]), chromiumReply([theirs, behind]))
        bench.runner.reply("chromium.setFrame", ["ok"])
        let frame = WindowFrame(x: 900, y: 80, width: 480, height: 640)

        let result = try await driver.open(OpenRequest(url: article, placement: .miniWindow(frame: frame)))
        #expect(result == OpenResult(tab: nil, window: nil))
        #expect(driver.appWindowIDs.isEmpty)
        #expect(bench.runner.count("chromium.setFrame") == 0, "the user's window is not resized")
        #expect(try await driver.snapshot().window(chromeWindow("400"))?.kind == .normal)

        // The mini window itself is recognised when it shows up, and only it is sized.
        let mini = ChromeWindow(id: "300", index: 1, tabs: [ChromeTab(id: "301", title: "Article", url: "https://example.com/article")])
        var second = theirs
        second.index = 2
        behind.index = 3
        bench.runner.clear("chromium.snapshot")
        bench.runner.reply("chromium.snapshot", chromiumReply([mini, second, behind]))
        let later = try await driver.snapshot()
        #expect(later.window(chromeWindow("300"))?.kind == .app)
        #expect(later.window(chromeWindow("400"))?.kind == .normal)
        #expect(driver.appWindowIDs == ["300"])
        #expect(bench.runner.count("chromium.setFrame") == 1)
        #expect(bench.runner.last("chromium.setFrame")?.source.contains("window id \"300\"") == true)
    }

    @Test func aTabTheUserOpensAtThatMomentIsNeverTakenForTheRequestedOne() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        var withNewTab = work
        withNewTab.tabs.append(ChromeTab(id: "13", title: "New Tab", url: "chrome://newtab/"))
        bench.runner.reply("chromium.snapshot", chromiumReply([work]), chromiumReply([work]), chromiumReply([withNewTab]))
        let result = try await driver.open(OpenRequest(url: article, profile: "Profile 1"))
        #expect(result == OpenResult(tab: nil, window: nil))
        #expect(driver.profile(of: chromeWindow("101")) == nil)
    }

    // F5 requirement 8: "If the target browser is not running, Lifeboat starts it and still opens the link."
    @Test func aBrowserThatIsNotRunningIsStartedWithTheLink() async throws {
        let bench = Bench()
        bench.workspace.install(Bench.chromeBundle)
        bench.automation.set(Bench.chromeBundle, .granted)
        let driver = ChromiumDriver(entry: Bench.chromeEntry, environment: bench.environment())
        let mini = ChromeWindow(id: "5", index: 1, tabs: [ChromeTab(id: "6", title: "Article", url: "https://example.com/article")])
        let restored = ChromeWindow(id: "3", index: 2, tabs: [ChromeTab(id: "4", title: "Old", url: "https://old.example.com/")])
        bench.runner.reply("chromium.snapshot", chromiumReply([mini, restored]))
        bench.runner.reply("chromium.setFrame", ["ok"])
        let frame = WindowFrame(x: 100, y: 50, width: 480, height: 640)

        let result = try await driver.open(OpenRequest(url: article, placement: .miniWindow(frame: frame)))
        #expect(bench.workspace.launches == [FakeWorkspace.Launch(
            application: FakeWorkspace.applicationURL(Bench.chromeBundle),
            arguments: ["--app=https://example.com/article", "--window-size=480,640", "--window-position=100,50"],
            activate: true)])
        #expect(bench.workspace.executions.isEmpty)
        // The window is picked out of the windows the starting browser restored.
        #expect(result == OpenResult(tab: chromeTab("5", "6"), window: chromeWindow("5")))
        #expect(driver.appWindowIDs == ["5"])
    }

    @Test func anOrdinaryLinkStartsABrowserThatIsNotRunning() async throws {
        let bench = Bench()
        bench.workspace.install(Bench.chromeBundle)
        bench.automation.set(Bench.chromeBundle, .granted)
        let driver = ChromiumDriver(entry: Bench.chromeEntry, environment: bench.environment())
        let window = ChromeWindow(id: "3", index: 1, tabs: [
            ChromeTab(id: "4", title: "Old", url: "https://old.example.com/"),
            ChromeTab(id: "7", title: "Article", url: "https://www.example.com/article/"),
        ])
        bench.runner.reply("chromium.snapshot", chromiumReply([window]))
        let result = try await driver.open(OpenRequest(url: article, profile: "Profile 1", activate: false))
        #expect(bench.workspace.launches == [FakeWorkspace.Launch(
            application: FakeWorkspace.applicationURL(Bench.chromeBundle),
            arguments: ["--profile-directory=Profile 1", "https://example.com/article"], activate: false)])
        // Recognised by its address (a leading "www." and a trailing slash make no difference).
        #expect(result.tab == chromeTab("3", "7"))
    }

    @Test func withoutConsentTheLinkStillOpensAndNothingIsAsked() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.automation.set(Bench.chromeBundle, .notDetermined)
        let result = try await driver.open(OpenRequest(url: article))
        #expect(result == OpenResult(tab: nil, window: nil))
        #expect(bench.workspace.executions.last?.arguments == ["https://example.com/article"])
        // Not one Apple Event, and no prompt.
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.automation.promptCount == 0)

        // The same when the browser has to be started first.
        bench.workspace.quit(Bench.chromeBundle)
        let cold = try await driver.open(OpenRequest(url: article, placement: .newWindow))
        #expect(cold == OpenResult(tab: nil, window: nil))
        #expect(bench.workspace.launches.last?.arguments == ["--new-window", "https://example.com/article"])
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.automation.promptCount == 0)
    }

    @Test func aBrowserThatDoesNotAnswerStillGetsTheLink() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.fail("chromium.snapshot", number: -1712)
        let result = try await driver.open(OpenRequest(url: article))
        #expect(result == OpenResult(tab: nil, window: nil))
        #expect(bench.workspace.executions.last?.arguments == ["https://example.com/article"])
    }

    @Test func aWindowSeenOnlyLaterIsStillRecognisedAndSized() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        // The new window does not show up while open() is looking.
        bench.runner.reply("chromium.snapshot", chromiumReply([work]))
        bench.runner.reply("chromium.setFrame", ["ok"])
        let frame = WindowFrame(x: 10, y: 20, width: 300, height: 400)
        let result = try await driver.open(OpenRequest(url: article, placement: .miniWindow(frame: frame)))
        #expect(result == OpenResult(tab: nil, window: nil))
        #expect(driver.appWindowIDs.isEmpty)
        // resolveTimeout 0.5 s at 0.1 s a look.
        #expect(bench.immediate.sleeps.count == 5)

        // A poll a moment later sees it.
        let mini = ChromeWindow(id: "300", index: 1, tabs: [ChromeTab(id: "301", title: "Article", url: "https://example.com/article")])
        bench.runner.clear("chromium.snapshot")
        bench.runner.reply("chromium.snapshot", chromiumReply([mini, work]))
        let later = try await driver.snapshot()
        #expect(later.window(chromeWindow("300"))?.kind == .app)
        #expect(bench.runner.last("chromium.setFrame")?.source.contains("set bounds of window id \"300\" to {10, 20, 310, 420}") == true)
        #expect(driver.appWindowIDs == ["300"])
    }

    @Test func aRequestThatWasNeverSeenIsForgottenAfterItsLifetime() async throws {
        let bench = Bench()
        let clock = Locked(Date(timeIntervalSince1970: 1_000))
        bench.workspace.install(Bench.chromeBundle)
        bench.workspace.start(Bench.chromeBundle, announce: false)
        bench.automation.set(Bench.chromeBundle, .granted)
        let driver = ChromiumDriver(entry: Bench.chromeEntry, environment: bench.environment(now: { clock.current }))
        bench.runner.reply("chromium.snapshot", chromiumReply([work]))
        _ = try await driver.open(OpenRequest(url: article, placement: .miniWindow(frame: nil)))

        // 31 seconds later a one-tab window with that address appears: it is somebody else's.
        clock.withLock { $0 = $0.addingTimeInterval(31) }
        let other = ChromeWindow(id: "300", index: 1, tabs: [ChromeTab(id: "301", title: "Article", url: "https://example.com/article")])
        bench.runner.clear("chromium.snapshot")
        bench.runner.reply("chromium.snapshot", chromiumReply([other, work]))
        #expect(try await driver.snapshot().window(chromeWindow("300"))?.kind == .normal)
        #expect(bench.runner.count("chromium.setFrame") == 0)
    }

    @Test func miniWindowsFromBeforeARestartOfLifeboatCanBeAdopted() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        driver.adoptAppWindows(["102", "999"])
        bench.runner.reply("chromium.snapshot", chromiumReply([work, home]))
        let snapshot = try await driver.snapshot()
        #expect(snapshot.windows.map(\.kind) == [.normal, .app])
        // An id that names no window is dropped.
        #expect(driver.appWindowIDs == ["102"])
    }

    @Test func whatIsRememberedAboutWindowsEndsWithTheBrowserProcess() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        driver.adoptAppWindows(["102"])
        bench.runner.reply("chromium.snapshot", chromiumReply([work, home]))
        #expect(try await driver.snapshot().windows[1].kind == .app)

        // Chrome quits and starts again: its window ids start over, so "102" may now be any window.
        bench.workspace.quit(Bench.chromeBundle)
        bench.workspace.start(Bench.chromeBundle)
        #expect(try await driver.snapshot().windows.map(\.kind) == [.normal, .normal])
        #expect(driver.appWindowIDs.isEmpty)
    }

    @Test func aBrowserWithoutAChromelessWindowGetsASmallOrdinaryOne() async throws {
        let bench = Bench()
        let entry = try #require(BrowserCatalogEntry.entry(for: .opera))
        bench.workspace.install(entry.bundleIdentifier)
        bench.workspace.start(entry.bundleIdentifier, announce: false)
        bench.automation.set(entry.bundleIdentifier, .granted)
        let driver = ChromiumDriver(entry: entry, environment: bench.environment())
        #expect(driver.descriptor.capabilities == BrowserCapabilities(profiles: false, chromelessMiniWindow: false))
        #expect(await driver.profiles().isEmpty)

        bench.runner.reply("chromium.openWindow", ["ok", "40", "41"])
        let frame = WindowFrame(x: 10, y: 20, width: 300, height: 400)
        let result = try await driver.open(OpenRequest(url: article, profile: "Profile 1", placement: .miniWindow(frame: frame)))
        #expect(result == OpenResult(tab: TabRef(browser: .opera, windowID: "40", id: "41"), window: WindowRef(browser: .opera, id: "40")))
        let source = try #require(bench.runner.last("chromium.openWindow")?.source)
        #expect(source.contains("application id \"com.operasoftware.Opera\""))
        #expect(source.contains("set bounds of newWindow to {10, 20, 310, 420}"))
        // No --app, no --profile-directory: the capability flags say neither is offered.
        #expect(bench.workspace.executions.isEmpty && bench.workspace.launches.isEmpty)
        #expect(driver.appWindowIDs.isEmpty)
    }
}

@Suite("Chromium driver: acting on tabs and windows", .timeLimit(.minutes(1)))
struct ChromiumDriverActionTests {
    @Test func tabActionsNameTheTabByItsId() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        for label in ["chromium.focusTab", "chromium.closeTab", "chromium.navigate"] { bench.runner.reply(label, ["ok"]) }
        let tab = chromeTab("101", "12")
        try await driver.focus(tab: tab)
        try await driver.close(tab: tab)
        try await driver.navigate(tab: tab, to: article)
        #expect(bench.runner.labels == ["chromium.focusTab", "chromium.closeTab", "chromium.navigate"])
        #expect(bench.runner.last("chromium.focusTab")?.source.contains("set tabIDs to id of tabs of window id \"101\"") == true)
        #expect(bench.runner.last("chromium.focusTab")?.source.contains("as text) is \"12\"") == true)
        #expect(bench.runner.last("chromium.closeTab")?.source.contains("close tab id \"12\" of window id \"101\"") == true)
        #expect(bench.runner.last("chromium.navigate")?.source.contains("set URL of tab id \"12\" of window id \"101\" to \"https://example.com/article\"") == true)
    }

    @Test func aTabDraggedToAnotherWindowIsFoundThere() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        var moved = home
        moved.tabs.append(ChromeTab(id: "12", title: "Q3 budget", url: "https://docs.example.com/q3"))
        bench.runner.reply("chromium.closeTab", ["no-tab"], ["ok"])
        var left = work
        left.tabs.removeLast()
        left.activeTab = 1
        bench.runner.reply("chromium.snapshot", chromiumReply([left, moved]))
        try await driver.close(tab: chromeTab("101", "12"))
        #expect(bench.runner.labels == ["chromium.closeTab", "chromium.snapshot", "chromium.closeTab"])
        #expect(bench.runner.last("chromium.closeTab")?.source.contains("close tab id \"12\" of window id \"102\"") == true)
    }

    @Test func aTabThatIsGoneIsReportedAsNotFound() async {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.focusTab", ["no-window"])
        bench.runner.reply("chromium.snapshot", chromiumReply([home]))
        await #expect(throws: DriverError.tabNotFound) { try await driver.focus(tab: chromeTab("101", "12")) }
        // It is looked for once, not again and again.
        #expect(bench.runner.labels == ["chromium.focusTab", "chromium.snapshot"])

        // A ref that belongs to another browser is not even tried.
        bench.runner.resetLog()
        await #expect(throws: DriverError.tabNotFound) { try await driver.focus(tab: TabRef(browser: .safari, windowID: "1", id: "s1")) }
        await #expect(throws: DriverError.windowNotFound) { try await driver.focus(window: WindowRef(browser: .safari, id: "1")) }
        #expect(bench.runner.scripts.isEmpty)
    }

    @Test func windowActions() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        for label in ["chromium.focusWindow", "chromium.closeWindow", "chromium.setFrame"] { bench.runner.reply(label, ["ok"]) }
        try await driver.focus(window: chromeWindow("101"))
        try await driver.setFrame(WindowFrame(x: 0, y: 25, width: 1000, height: 700), of: chromeWindow("101"))
        try await driver.close(window: chromeWindow("101"))
        #expect(bench.runner.last("chromium.focusWindow")?.source.contains("set index of window id \"101\" to 1") == true)
        #expect(bench.runner.last("chromium.setFrame")?.source.contains("set bounds of window id \"101\" to {0, 25, 1000, 725}") == true)
        #expect(bench.runner.last("chromium.closeWindow")?.source.contains("close window id \"101\"") == true)

        bench.runner.clear("chromium.setFrame")
        bench.runner.reply("chromium.setFrame", ["no-window"])
        await #expect(throws: DriverError.windowNotFound) {
            try await driver.setFrame(WindowFrame(x: 0, y: 0, width: 1, height: 1), of: chromeWindow("101"))
        }
        bench.runner.clear("chromium.closeWindow")
        bench.runner.reply("chromium.closeWindow", ["not-running"])
        await #expect(throws: DriverError.notRunning) { try await driver.close(window: chromeWindow("101")) }
        bench.runner.clear("chromium.focusWindow")
        bench.runner.fail("chromium.focusWindow", number: -1728, message: "Can’t get window id \"101\".")
        await #expect(throws: DriverError.windowNotFound) { try await driver.focus(window: chromeWindow("101")) }
        bench.runner.clear("chromium.focusTab")
        bench.runner.fail("chromium.focusTab", number: -1728)
        await #expect(throws: DriverError.tabNotFound) { try await driver.focus(tab: chromeTab("101", "12")) }
    }

    @Test func idsAreWrittenBackTheWayTheBrowserGaveThem() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        // An older build whose dictionary declares ids as integers.
        bench.runner.reply("chromium.snapshot", chromiumReply([work], numericIDs: true))
        bench.runner.reply("chromium.closeTab", ["ok"])
        let snapshot = try await driver.snapshot()
        try await driver.close(tab: snapshot.windows[0].tabs[1].ref)
        #expect(bench.runner.last("chromium.closeTab")?.source.contains("close tab id 12 of window id 101") == true)
    }

    @Test func anIdThatIsNotAnIdCannotBecomeScript() async throws {
        let bench = Bench()
        let driver = bench.readyChrome()
        bench.runner.reply("chromium.snapshot", chromiumReply([work], numericIDs: true))
        bench.runner.reply("chromium.closeWindow", ["no-window"])
        _ = try await driver.snapshot()
        let hostile = WindowRef(browser: .chrome, id: "1\ntell application \"Finder\" to quit")
        await #expect(throws: DriverError.windowNotFound) { try await driver.close(window: hostile) }
        let source = try #require(bench.runner.last("chromium.closeWindow")?.source)
        #expect(source.contains("window id \"1tell application \\\"Finder\\\" to quit\""))
        #expect(!source.contains("\ntell application \"Finder\""))
    }
}

/// A "Local State" file as Chrome writes it, cut down to what matters and with made-up people.
let localStateFixture = """
{
  "browser": { "enabled_labs_experiments": [] },
  "profile": {
    "info_cache": {
      "Default": {
        "name": "Person 1", "is_using_default_name": true,
        "gaia_name": "Alex Example", "gaia_given_name": "Alex", "user_name": "alex@example.com"
      },
      "Profile 1": {
        "name": "Company", "is_using_default_name": false,
        "gaia_name": "Alex Example", "gaia_given_name": "Alex", "user_name": "alex@company.example"
      },
      "Profile 2": { "name": "Side project", "is_using_default_name": false, "gaia_name": "", "user_name": "" },
      "Profile 3": {
        "name": "Sam", "is_using_default_name": false,
        "gaia_name": "Sam Sample", "gaia_given_name": "Sam", "user_name": "sam@example.com"
      },
      "Profile 4": {
        "name": "Person 4", "is_using_default_name": true,
        "gaia_name": "Robin Roe", "gaia_given_name": "Robin", "user_name": "robin@example.com"
      },
      "Guest Profile": { "name": "Guest" },
      "System Profile": { "name": "System" },
      "Profile 9": { "name": "Temporary", "is_ephemeral": true },
      "Profile 10": { "name": "Hidden", "is_omitted_from_profile_list": true },
      "--remote-debugging-port=9222": { "name": "Not a profile" },
      "../Elsewhere": { "name": "Not a profile either" }
    },
    "last_used": "Profile 1",
    "profiles_order": ["Profile 1", "Default", "Profile 3"]
  }
}
"""

@Suite("Chromium profiles from Local State")
struct ChromiumProfileReaderTests {
    // F1 requirement 3: "For Chrome, Lifeboat lists the user's Chrome profiles by the names Chrome shows."
    @Test func listsProfilesUnderTheNamesTheBrowserShowsInItsOwnOrder() {
        let profiles = ChromiumProfileReader.profiles(localState: Data(localStateFixture.utf8))
        #expect(profiles == [
            // Two profiles of one account show both names, so they can be told apart.
            BrowserProfile(directory: "Profile 1", name: "Alex (Company)"),
            BrowserProfile(directory: "Default", name: "Alex (Person 1)"),
            // Local name and account name say the same thing.
            BrowserProfile(directory: "Profile 3", name: "Sam"),
            // Not in the picker's order list: after the others, by name. A default "Person N" name gives way to the account's.
            BrowserProfile(directory: "Profile 4", name: "Robin"),
            // No account: the local name.
            BrowserProfile(directory: "Profile 2", name: "Side project"),
        ])
    }

    @Test func guestSystemShortLivedAndUnsafeEntriesAreLeftOut() {
        let directories = ChromiumProfileReader.profiles(localState: Data(localStateFixture.utf8)).map(\.directory)
        for hidden in ["Guest Profile", "System Profile", "Profile 9", "Profile 10", "--remote-debugging-port=9222", "../Elsewhere"] {
            #expect(!directories.contains(hidden))
        }
    }

    @Test func aSingleProfileWithoutAnAccount() {
        let json = #"{"profile":{"info_cache":{"Default":{"name":"Person 1","is_using_default_name":true}}}}"#
        #expect(ChromiumProfileReader.profiles(localState: Data(json.utf8)) == [BrowserProfile(directory: "Default", name: "Person 1")])
        let unnamed = #"{"profile":{"info_cache":{"Profile 7":{}}}}"#
        #expect(ChromiumProfileReader.profiles(localState: Data(unnamed.utf8)) == [BrowserProfile(directory: "Profile 7", name: "Profile 7")])
    }

    @Test(arguments: ["", "not json", "[]", "{}", #"{"profile":[]}"#, #"{"profile":{"info_cache":"x"}}"#, #"{"profile":{"info_cache":{"Default":7}}}"#])
    func anythingUnexpectedGivesAnEmptyListNotAnError(text: String) {
        #expect(ChromiumProfileReader.profiles(localState: Data(text.utf8)).isEmpty)
    }

    @Test func aMissingFileGivesAnEmptyList() {
        #expect(ChromiumProfileReader.profiles(localStateURL: URL(fileURLWithPath: "/nonexistent/Local State")).isEmpty)
    }

    @Test func theFileIsOnlyRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Local State")
        try Data(localStateFixture.utf8).write(to: file)
        // Read-only on disk: reading still works, and the bytes and the date are untouched afterwards.
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(ChromiumProfileReader.profiles(localStateURL: file).count == 5)
        #expect(try Data(contentsOf: file) == Data(localStateFixture.utf8))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Local State"])
    }

    @Test func directoryNamesThatAreSafeOnACommandLine() {
        for name in ["Default", "Profile 1", "Profile 12", "Arbeit März", "个人"] {
            #expect(ChromiumProfileReader.isSafeDirectoryName(name), "\(name)")
        }
        for name in ["", ".", "..", "-x", "--profile-directory=Default", "a/b", "a\\b", "a:b", "a\nb", "a\u{7F}", String(repeating: "x", count: 129)] {
            #expect(!ChromiumProfileReader.isSafeDirectoryName(name), "\(name.debugDescription)")
        }
    }
}

@Suite("Recognising an address that was asked for")
struct AddressMatchTests {
    @Test func sameAddress() {
        #expect(AddressMatch.same("https://example.com/article", "https://example.com/article"))
        #expect(AddressMatch.same("https://www.example.com/article/", "https://example.com/article"))
        #expect(AddressMatch.same("HTTPS://Example.COM/article#part", "https://example.com/article"))
        #expect(AddressMatch.same("https://example.com/", "http://example.com"))
        #expect(AddressMatch.same("https://example.com/a?b=1", "https://example.com/a?b=1"))
    }

    @Test func whereARequestMayHaveBeenSentOn() {
        // A site may send the browser anywhere on the web.
        #expect(AddressMatch.couldBeRedirect(from: "https://example.com/article", to: "https://login.example.net/?next=article"))
        #expect(AddressMatch.couldBeRedirect(from: "http://example.com/", to: "https://www.example.com/"))
        #expect(AddressMatch.couldBeRedirect(from: "file:///tmp/a.html", to: "file:///tmp/b.html"))
        // The browser's own pages are never where a web address ended up.
        for own in ["chrome://newtab/", "chrome://settings/", "edge://newtab/", "brave://newtab/", "about:blank",
                    "chrome-extension://abcdefghijklmnop/page.html", "", "   "] {
            #expect(!AddressMatch.couldBeRedirect(from: "https://example.com/article", to: own), "\(own)")
        }
        #expect(!AddressMatch.couldBeRedirect(from: "file:///tmp/a.html", to: "https://example.com/"))
        #expect(!AddressMatch.couldBeRedirect(from: "not an address", to: "https://example.com/"))
    }

    @Test func differentAddress() {
        #expect(!AddressMatch.same("https://example.com/other", "https://example.com/article"))
        #expect(!AddressMatch.same("https://example.com/a?b=2", "https://example.com/a?b=1"))
        #expect(!AddressMatch.same("http://example.com/", "https://example.com/"))
        #expect(!AddressMatch.same("", "https://example.com/"))
        #expect(!AddressMatch.same("https://example.com/Article", "https://example.com/article"))
    }
}
