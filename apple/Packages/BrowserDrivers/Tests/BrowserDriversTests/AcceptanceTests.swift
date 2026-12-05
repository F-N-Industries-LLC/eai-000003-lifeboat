import Foundation
import Testing
@testable import BrowserDrivers

// The four acceptance scenarios of F1 (specs/001-browser-setup/spec.md), as far as the drivers carry
// them: the sidebar that shows the list belongs to another module and gets everything it shows from
// the calls made here. Browsers are canned replies; no real browser is touched.

private let chromeWork = ChromeWindow(id: "101", index: 1, activeTab: 2, tabs: [
    ChromeTab(id: "11", title: "Inbox", url: "https://mail.example.com/"),
    ChromeTab(id: "12", title: "Q3 budget", url: "https://docs.example.com/q3"),
])
private let chromeHome = ChromeWindow(id: "102", index: 2, tabs: [ChromeTab(id: "21", title: "News", url: "https://news.example.com/")])
private let chromeIncognito = ChromeWindow(id: "900", index: 3, mode: "incognito", tabs: [ChromeTab(id: "91", title: "Secret", url: "https://secret.example.com/")])
private let safariFront = SafariWindow(id: 5, name: "Recipes", tabs: [
    SafariTab(url: "https://recipes.example.com/", title: "Recipes"),
    SafariTab(url: "https://maps.example.com/", title: "Maps"),
])
private let safariPrivate = SafariWindow(id: 9, name: "Private Browsing — Bank", tabs: [SafariTab(url: "https://bank.example.com/", title: "Bank")])

private func titles(_ events: [BrowserEvent]) -> [String]? {
    for event in events.reversed() {
        if case .snapshot(let snapshot) = event { return snapshot.allTabs.map(\.title) }
    }
    return nil
}

@Suite("F1 acceptance scenarios", .timeLimit(.minutes(1)))
struct BrowserSetupAcceptanceTests {
    // 1. Given Chrome and Safari are both running with open windows, when the user finishes setup and
    //    allows access to both, then the sidebar lists every open tab from both browsers within 2 seconds.
    @Test func scenario1_everyOpenTabFromBothBrowsersWithinTwoSeconds() async throws {
        let bench = Bench()
        let clock = ManualClock()
        for bundle in [Bench.chromeBundle, Bench.safariBundle] {
            bench.workspace.install(bundle)
            bench.workspace.start(bundle, announce: false)
            bench.automation.set(bundle, .notDetermined, whenAsked: .granted)
        }
        bench.runner.reply("chromium.snapshot", chromiumReply([chromeWork, chromeHome, chromeIncognito]))
        bench.runner.reply("safari.snapshot", safariReply([safariFront, safariPrivate]))
        let catalog = BrowserCatalog(environment: bench.environment(clock: clock), defaultBrowser: FakeDefaultBrowser())
        #expect(catalog.installedBrowsers().map(\.id) == [.chrome, .safari])
        let chrome = try #require(catalog.driver(for: .chrome))
        let safari = try #require(catalog.driver(for: .safari))

        // The sidebar is listening before anything has been allowed. Nothing is sent, nothing is asked.
        let chromeLog = EventLog(chrome.events())
        let safariLog = EventLog(safari.events())
        _ = await clock.nextSleep()
        _ = await clock.nextSleep()
        #expect(bench.runner.scripts.isEmpty)
        #expect(bench.automation.promptCount == 0)
        #expect(chromeLog.events.isEmpty && safariLog.events.isEmpty)

        // The user finishes setup and allows both.
        let started = Date()
        #expect(await chrome.requestAccess() == .granted)
        #expect(await safari.requestAccess() == .granted)
        #expect(await chromeLog.wait(timeout: 2) { titles($0) != nil })
        #expect(await safariLog.wait(timeout: 2) { titles($0) != nil })
        // No polling interval had to pass (the manual clock never moved): the list is there at once.
        #expect(Date().timeIntervalSince(started) < 2)

        #expect(chromeLog.events.first == .accessChanged(.chrome, .granted))
        #expect(safariLog.events.first == .accessChanged(.safari, .granted))
        // Every tab in ordinary windows; Incognito and Private windows are never listed (clarification 2026-11-30).
        #expect(titles(chromeLog.events) == ["Inbox", "Q3 budget", "News"])
        #expect(titles(safariLog.events) == ["Recipes", "Maps"])
        #expect(bench.automation.promptCount == 2)
        // One script per browser was enough.
        #expect(bench.runner.count("chromium.snapshot") == 1 && bench.runner.count("safari.snapshot") == 1)
    }

    // 2. Given the user refused access to Chrome, when they open the sidebar, then one message explains
    //    the problem and a button opens the matching System Settings pane.
    @Test func scenario2_refusedAccessIsOneClearStateWithItsSettingsPane() async throws {
        let bench = Bench()
        let clock = ManualClock()
        for bundle in [Bench.chromeBundle, Bench.safariBundle] {
            bench.workspace.install(bundle)
            bench.workspace.start(bundle, announce: false)
        }
        bench.automation.set(Bench.chromeBundle, .notDetermined, whenAsked: .denied)
        bench.automation.set(Bench.safariBundle, .granted)
        bench.runner.reply("safari.snapshot", safariReply([safariFront]))
        let catalog = BrowserCatalog(environment: bench.environment(clock: clock), defaultBrowser: FakeDefaultBrowser())
        let chrome = try #require(catalog.driver(for: .chrome))
        let safari = try #require(catalog.driver(for: .safari))
        let chromeLog = EventLog(chrome.events())
        _ = await clock.nextSleep()

        // The user says no at the system prompt.
        #expect(await chrome.requestAccess() == .denied)
        #expect(await chromeLog.wait { $0 == [.accessChanged(.chrome, .denied)] })

        // Opening the sidebar: one state to explain, the same from every call, and its pane.
        #expect(await chrome.accessStatus() == .denied)
        await #expect(throws: DriverError.accessDenied) { try await chrome.snapshot() }
        #expect(SystemSettingsPane.automation.url.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
        // Chrome is never sent anything and the user is not asked a second time by reading.
        #expect(!bench.runner.labels.contains { $0.hasPrefix("chromium.") })
        #expect(bench.automation.promptCount == 1)
        // The refusal concerns Chrome alone.
        #expect(try await safari.snapshot().allTabs.map(\.title) == ["Recipes", "Maps"])

        // Once the user allows it in System Settings, the next poll says so and lists the tabs.
        bench.automation.set(Bench.chromeBundle, .granted)
        bench.runner.reply("chromium.snapshot", chromiumReply([chromeWork]))
        clock.elapse()
        #expect(await chromeLog.wait { titles($0) == ["Inbox", "Q3 budget"] })
        #expect(chromeLog.events.contains(.accessChanged(.chrome, .granted)))
    }

    // 3. Given Lifeboat is running, when Safari quits and reopens, then the tab list is correct again
    //    within 5 seconds with no prompt.
    @Test func scenario3_safariQuitsAndReopens() async throws {
        let bench = Bench()
        let clock = ManualClock()
        let safari = bench.readySafari(clock: clock)
        bench.runner.reply("safari.snapshot", safariReply([safariFront]))
        let log = EventLog(safari.events())
        #expect(await clock.nextSleep() == 5)
        #expect(titles(log.events) == ["Recipes", "Maps"])

        bench.workspace.quit(Bench.safariBundle)
        #expect(await clock.nextSleep() == 30)
        #expect(await log.wait { $0.suffix(2) == [.quit(.safari), .snapshot(.notRunning(.safari))] })
        let sentWhileAway = bench.runner.scripts.count

        // Safari reopens with other tabs. Its first answer comes too early: it is still starting.
        let reopened = SafariWindow(id: 3, name: "Maps", tabs: [SafariTab(url: "https://maps.example.com/", title: "Maps")])
        bench.runner.clear("safari.snapshot")
        bench.runner.fail("safari.snapshot", number: -600)
        bench.runner.reply("safari.snapshot", safariReply([reopened]))
        bench.workspace.start(Bench.safariBundle)
        // Asked at once, and then every second while it settles: well inside the 5 seconds.
        var waited = await clock.nextSleep()
        #expect(waited == 1)
        #expect(bench.runner.scripts.count == sentWhileAway + 1)
        clock.elapse()
        waited += await clock.nextSleep()
        #expect(await log.wait { titles($0) == ["Maps"] })
        #expect(waited <= 5)
        #expect(log.events.contains(.launched(.safari)))
        // No prompt, and consent was only read silently.
        #expect(bench.automation.promptCount == 0)
        // The tabs of the new Safari are new tabs.
        guard case .snapshot(let snapshot)? = log.events.last else {
            Issue.record("expected a snapshot last")
            return
        }
        #expect(snapshot.allTabs.map(\.ref) == [TabRef(browser: .safari, windowID: "3", id: "s3")])
    }

    // 4. Given only Safari is installed, when setup runs, then Chrome is shown as not installed and
    //    setup completes with Safari alone.
    @Test func scenario4_onlySafariInstalled() async throws {
        let bench = Bench()
        let clock = ManualClock()
        bench.workspace.install(Bench.safariBundle)
        bench.workspace.start(Bench.safariBundle, announce: false)
        bench.automation.set(Bench.safariBundle, .notDetermined, whenAsked: .granted)
        bench.runner.reply("safari.snapshot", safariReply([safariFront]))
        let catalog = BrowserCatalog(environment: bench.environment(clock: clock), defaultBrowser: FakeDefaultBrowser())

        // Chrome is known, offered with its download page, and reported as not installed.
        #expect(catalog.installedBrowsers().map(\.id) == [.safari])
        #expect(!catalog.isInstalled(.chrome))
        let chrome = try #require(catalog.driver(for: .chrome))
        #expect(await chrome.isInstalled() == false)
        #expect(await chrome.accessStatus() == .notInstalled)
        #expect(await chrome.requestAccess() == .notInstalled)
        #expect(chrome.descriptor.downloadURL == URL(string: "https://www.google.com/chrome/"))
        await #expect(throws: DriverError.notInstalled) { try await chrome.snapshot() }
        // Listening to a browser that is not there is harmless: "not running", and nothing is sent.
        let chromeLog = EventLog(chrome.events())
        #expect(await chromeLog.wait { $0 == [.snapshot(.notRunning(.chrome))] })

        // Setup completes with Safari alone.
        let safari = try #require(catalog.installedDrivers().first)
        #expect(catalog.installedDrivers().count == 1)
        #expect(await safari.requestAccess() == .granted)
        #expect(try await safari.snapshot().allTabs.map(\.title) == ["Recipes", "Maps"])
        #expect(!bench.runner.labels.contains { $0.hasPrefix("chromium.") })
        #expect(bench.workspace.launches.isEmpty && bench.workspace.executions.isEmpty && bench.workspace.opened.isEmpty)
        #expect(bench.automation.promptCount == 1)
    }

    // "Setup can finish with no browser at all" and "a browser is started only during setup, when the
    // user asks" (spec, edge cases): nothing here starts anything by itself.
    @Test func noBrowserAtAllIsAStateNotAnError() async throws {
        let bench = Bench()
        let catalog = BrowserCatalog(environment: bench.environment(clock: ManualClock()), defaultBrowser: FakeDefaultBrowser())
        #expect(catalog.installedBrowsers().isEmpty)
        #expect(catalog.installedDrivers().isEmpty)
        for driver in catalog.allDrivers() {
            #expect(await driver.accessStatus() == .notInstalled)
            #expect(await driver.profiles().isEmpty)
        }
        #expect(catalog.defaultBrowser() == nil)
        #expect(bench.workspace.launches.isEmpty && bench.runner.scripts.isEmpty)
    }

    @Test func aBrowserIsStartedOnlyWhenAskedTo() async throws {
        let bench = Bench()
        bench.workspace.install(Bench.chromeBundle)
        bench.workspace.install(Bench.safariBundle)
        let catalog = BrowserCatalog(environment: bench.environment(clock: ManualClock()), defaultBrowser: FakeDefaultBrowser())
        var logs: [EventLog<BrowserEvent>] = []
        for driver in catalog.installedDrivers() {
            _ = await driver.isRunning()
            _ = await driver.accessStatus()
            _ = await driver.requestAccess()
            _ = try await driver.snapshot()
            _ = await driver.profiles()
            logs.append(EventLog(driver.events()))
        }
        await settle()
        #expect(bench.workspace.launches.isEmpty && bench.workspace.executions.isEmpty && bench.workspace.opened.isEmpty)
        #expect(bench.runner.scripts.isEmpty)
        // During setup the user asks for Safari to be started so it can be allowed.
        let safari = try #require(catalog.driver(for: .safari))
        try await safari.launch()
        #expect(bench.workspace.launches.map(\.application) == [FakeWorkspace.applicationURL(Bench.safariBundle)])
        #expect(await safari.isRunning())
        withExtendedLifetime(logs) {}
    }
}
