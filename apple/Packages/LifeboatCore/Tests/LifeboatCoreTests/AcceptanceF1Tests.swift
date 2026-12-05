import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// F1. Setup and browser connection: the four acceptance scenarios, then the requirements around them.
@MainActor
@Suite("F1 Setup and browser connection")
struct AcceptanceF1Tests {
    @Test("Given Chrome and Safari are both running with open windows, when the user finishes setup and allows access to both, then the sidebar lists every open tab from both browsers within 2 seconds")
    func setupListsEveryOpenTab() async throws {
        let harness = try Harness(chrome: .chrome(access: .notDetermined), safari: .safari(access: .notDetermined))
        harness.chrome.simOpenWindow(tabs: [("Inbox", "https://mail.example.com/"), ("Board", "https://tracker.example.com/board")])
        harness.chrome.simOpenWindow(tabs: [("Docs", "https://docs.example.com/")])
        harness.safari.simOpenWindow(tabs: [("News", "https://news.example.org/"), ("Recipes", "https://recipes.example.net/")])
        let model = harness.model
        await model.start()

        // Setup lists the browsers it found and nothing has been asked for yet.
        #expect(model.needsSetup)
        #expect(model.setup.browsers.map(\.id) == [.chrome, .safari])
        #expect(model.setup.browsers.allSatisfy { $0.isInstalled && $0.isRunning && !$0.isChosen })
        #expect(harness.chrome.calls.isEmpty)
        #expect(harness.safari.calls.isEmpty)
        // One sentence says what the permission is for, before macOS asks.
        #expect(model.permissionExplanation(for: .chrome)?.contains("Google Chrome") == true)
        #expect(model.permissionExplanation(for: .safari)?.contains("Safari") == true)

        let started = Date()
        try await model.connectBrowser(.chrome)
        try await model.connectBrowser(.safari)
        try model.finishSetup()
        let listed = await eventually(timeout: 2) {
            model.openTabsByBrowser.map(\.tabs.count) == [3, 2] && model.sidebar.open.count == 5
        }
        #expect(listed)
        #expect(Date().timeIntervalSince(started) < 2)

        #expect(model.openTabsByBrowser.map(\.id) == [.chrome, .safari])
        #expect(Set(model.sidebar.open.map(\.title)) == ["Inbox", "Board", "Docs", "News", "Recipes"])
        #expect(Set(model.sidebar.open.map(\.browser)) == [.chrome, .safari])
        #expect(model.connectionProblems.isEmpty)
        #expect(model.setup.isCompleted)
        #expect(!model.needsSetup)
        // macOS was asked once for each browser, and neither browser had to be started.
        #expect(harness.chrome.calls == [.requestAccess])
        #expect(harness.safari.calls == [.requestAccess])
    }

    @Test("Given the user refused access to Chrome, when they open the sidebar, then one message explains the problem and a button opens the matching System Settings pane")
    func refusedAccessOffersSystemSettings() async throws {
        let harness = try Harness()
        harness.chrome.simSetAccess(.notDetermined, answerWhenAsked: .denied)
        harness.chrome.simOpenWindow(tabs: [("Inbox", "https://mail.example.com/")])
        harness.safari.simOpenWindow(tabs: [("News", "https://news.example.org/")])
        try await harness.connectBoth()
        let model = harness.model

        #expect(model.connectionProblems.count == 1)
        let problem = try unwrap(model.connectionProblems.first)
        #expect(problem.browser == .chrome)
        #expect(problem.status == .accessDenied)
        #expect(problem.message.contains("Google Chrome"))
        #expect(problem.message.contains("not allowed"))
        let fix = try unwrap(problem.fix)
        #expect(fix.title == "Open System Settings")
        #expect(fix.kind == .openSystemSettings(BrowserConnection.automationSettingsURL))

        try await model.performFix(for: problem)
        #expect(harness.opened.urls == [BrowserConnection.automationSettingsURL])
        #expect(harness.opened.urls.first?.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")

        // Everything else keeps working: Safari's tabs are listed, Chrome's are not.
        #expect(harness.openTitles == ["News"])
        #expect(model.openTabsByBrowser.first { $0.id == .chrome }?.tabs.isEmpty == true)

        // When the user allows it in System Settings, the tabs appear with nothing more to do.
        harness.chrome.simSetAccess(.granted)
        let listed = await eventually { model.connectionProblems.isEmpty && Set(harness.openTitles) == ["News", "Inbox"] }
        #expect(listed)
    }

    @Test("Given Lifeboat is running, when Safari quits and reopens, then the tab list is correct again within 5 seconds with no prompt")
    func survivesBrowserRestart() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        harness.chrome.simOpenWindow(tabs: [("Inbox", "https://mail.example.com/")])
        let tabs = [("News", "https://news.example.org/"), ("Recipes", "https://recipes.example.net/"), ("Maps", "https://maps.example.com/")]
        harness.safari.simOpenWindow(tabs: tabs, active: 1)
        await harness.settle()
        #expect(model.openTabsByBrowser.map(\.tabs.count) == [1, 3])
        harness.safari.resetCalls()
        harness.chrome.resetCalls()

        harness.safari.simQuit()
        await harness.settle()
        // Lifeboat keeps working while Safari is gone, and says nothing is wrong.
        #expect(model.openTabsByBrowser.map(\.tabs.count) == [1, 0])
        #expect(model.connections.first { $0.id == .safari }?.status == .connectedNotRunning)
        #expect(model.connectionProblems.isEmpty)
        #expect(await harness.entries().isEmpty)

        let started = Date()
        harness.safari.simLaunch()
        harness.safari.simOpenWindow(tabs: tabs, active: 1)
        let correct = await eventually(timeout: 5) {
            model.openTabsByBrowser.map { $0.tabs.map(\.title) } == [["Inbox"], ["News", "Recipes", "Maps"]]
        }
        #expect(correct)
        #expect(Date().timeIntervalSince(started) < 5)
        await harness.settle()

        // Each tab is listed once, nothing is left waiting, and nothing went to the archive.
        #expect(Set(harness.openTitles) == ["Inbox", "News", "Recipes", "Maps"])
        #expect(model.sidebar.open.count == 4)
        #expect(!model.sidebar.open.contains { $0.isParked })
        #expect(await harness.entries().isEmpty)
        #expect(model.connections.first { $0.id == .safari }?.status == .connected)
        // No prompt, and Lifeboat did not start the browser itself.
        #expect(harness.safari.calls.isEmpty)
        #expect(harness.chrome.calls.isEmpty)
    }

    @Test("Given only Safari is installed, when setup runs, then Chrome is shown as not installed and setup completes with Safari alone")
    func setupWithSafariAlone() async throws {
        let chrome = FakeBrowserDriver.chrome(running: false)
        chrome.simSetInstalled(false)
        let harness = try Harness(chrome: chrome)
        harness.safari.simOpenWindow(tabs: [("News", "https://news.example.org/")])
        let model = harness.model
        await model.start()

        let row = try unwrap(model.setup.browsers.first { $0.id == .chrome })
        #expect(!row.isInstalled)
        #expect(row.status == .notInstalled)
        #expect(row.statusText == "Not installed")
        #expect(row.problem?.message == "Google Chrome is not installed.")
        #expect(row.problem?.fix?.kind == .openDownloadPage(try unwrap(URL(string: "https://www.google.com/chrome/"))))
        #expect(model.setup.browsers.first { $0.id == .safari }?.isInstalled == true)
        #expect(!model.setup.canFinish)
        #expect(throws: LifeboatError.self) { try model.finishSetup() }

        try await model.connectBrowser(.safari)
        #expect(model.setup.canFinish)
        try model.finishSetup()
        await harness.settle()
        #expect(model.setup.isCompleted)
        #expect(model.settings.connectedBrowsers == [.safari])
        #expect(harness.openTitles == ["News"])
        // A browser nobody asked for is not a problem to report.
        #expect(model.connectionProblems.isEmpty)
        #expect(chrome.calls.isEmpty)
    }

    // MARK: Requirements

    @Test("Requirement 3: Chrome's profiles are listed by the names Chrome shows")
    func chromeProfiles() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let chrome = try unwrap(harness.model.setup.browsers.first { $0.id == .chrome })
        #expect(chrome.profiles.map(\.name) == ["Personal", "Company"])
        #expect(chrome.profiles.map(\.directory) == ["Default", "Profile 1"])
        #expect(harness.model.setup.browsers.first { $0.id == .safari }?.profiles.isEmpty == true)
    }

    @Test("Requirement 4: starting at login is offered once and the Dock icon can be hidden")
    func menuBarAndDock() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        #expect(!harness.model.setup.startAtLoginWasOffered)
        #expect(!harness.model.setup.hidesDockIcon)
        harness.model.markStartAtLoginOffered()
        harness.model.setHidesDockIcon(true)
        try await harness.relaunch()
        #expect(harness.model.setup.startAtLoginWasOffered)
        #expect(harness.model.setup.hidesDockIcon)
        #expect(harness.model.setup.isCompleted)
    }

    @Test("Requirement 5: with no browser connected, one message says so and offers to connect one")
    func noBrowserConnected() async throws {
        let harness = try Harness()
        await harness.model.start()
        #expect(harness.model.connectionProblems == [BrowserConnection.noBrowserProblem])
        #expect(harness.model.connectionProblems.first?.fix?.kind == .connectBrowser)
    }

    @Test("Requirement 5: a connected browser that was uninstalled is named, with the page to get it again")
    func connectedBrowserGoesMissing() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        harness.chrome.simSetInstalled(false)
        await harness.model.refreshBrowsers()
        let problem = try unwrap(harness.model.connectionProblems.first)
        #expect(harness.model.connectionProblems.count == 1)
        #expect(problem.status == .notInstalled)
        try await harness.model.performFix(for: problem)
        #expect(harness.opened.urls.map(\.absoluteString) == ["https://www.google.com/chrome/"])
    }

    @Test("Requirement 6: a browser chosen while it is not running is asked for access when the user opens it, and is never started by Lifeboat after setup")
    func asksWhenTheBrowserOpens() async throws {
        let harness = try Harness(safari: .safari(running: false, access: .notDetermined))
        try await harness.connect(.chrome)
        let model = harness.model
        harness.safari.resetCalls()

        // Setup is over, so connecting Safari in settings must not start it.
        try await model.connectBrowser(.safari)
        await harness.settle()
        #expect(!harness.safari.calls.contains(.launch))
        #expect(harness.safari.state.isRunning == false)
        let waiting = try unwrap(model.connectionProblems.first)
        #expect(waiting.status == .waitingForBrowser)
        #expect(waiting.fix == nil)

        harness.safari.simLaunch()
        harness.safari.simOpenWindow(tabs: [("News", "https://news.example.org/")])
        let listed = await eventually { model.openTabsByBrowser.first { $0.id == .safari }?.tabs.count == 1 }
        #expect(listed)
        #expect(model.connectionProblems.isEmpty)
        #expect(harness.safari.calls == [.requestAccess])
    }

    @Test("Requirement 6: during setup a browser that is not running is started so that access can be asked for")
    func setupMayStartABrowser() async throws {
        let harness = try Harness(chrome: .chrome(running: false, access: .notDetermined))
        await harness.model.start()
        try await harness.model.connectBrowser(.chrome)
        await harness.settle()
        #expect(harness.chrome.calls == [.launch, .requestAccess])
        #expect(harness.model.connections.first { $0.id == .chrome }?.status == .connected)
    }

    @Test("Requirement 7: optional access is wanted only once the feature that needs it is turned on")
    func optionalAccess() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        #expect(!model.optionalAccessInUse.contains(.accessibilityForDockedSidebar))
        #expect(!model.optionalAccessInUse.contains(.accessibilityForNewTabTakeover))
        try model.setSidebarMode(.dockedLeft)
        #expect(model.optionalAccessInUse.contains(.accessibilityForDockedSidebar))
        try model.updateSettings { $0.commandBarReplacesNewTab = true }
        #expect(model.optionalAccessInUse.contains(.accessibilityForNewTabTakeover))
        #expect(model.optionalAccessInUse.contains(.defaultBrowser))
        try model.setModule(.routing, enabled: false)
        try model.setModule(.miniWindow, enabled: false)
        #expect(!model.optionalAccessInUse.contains(.defaultBrowser))
    }

    @Test("Requirement 8: a browser can be disconnected and connected again without losing data")
    func disconnectAndReconnect() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        let home = try model.createSpace(name: "Home", homeBrowser: .safari)
        let window = harness.safari.simOpenWindow(tabs: [("News", "https://news.example.org/"), ("Recipes", "https://recipes.example.net/")])
        await harness.settle()
        let pinned = try model.pinTab(try unwrap(window.tabs.first?.ref))
        try model.renameTab(window.tabs[1].ref, to: "Dinner ideas")
        #expect(model.session.tab(window.tabs[1].ref)?.spaceId == home.id)
        harness.safari.resetCalls()

        try model.disconnectBrowser(.safari)
        await harness.settle()
        #expect(model.settings.connectedBrowsers == [.chrome])
        #expect(model.openTabsByBrowser.map(\.id) == [.chrome])
        #expect(model.session.allTabs.filter { $0.browser == .safari }.isEmpty)
        // The Space, its pinned item and what Lifeboat knew about the tabs are all still there.
        #expect(model.spaces.contains { $0.id == home.id })
        #expect(model.store.document.item(pinned.id) != nil)
        #expect(await harness.entries().isEmpty)
        // Lifeboat leaves the browser alone: nothing was closed.
        #expect(harness.safari.calls.isEmpty)
        #expect(harness.safari.state.allTabs.count == 2)

        try await model.connectBrowser(.safari)
        await harness.settle()
        try await model.activateSpace(home.id)
        await harness.settle()
        #expect(model.session.tab(linkedTo: pinned.id)?.ref == window.tabs[0].ref)
        #expect(model.session.tab(window.tabs[1].ref)?.customTitle == "Dinner ideas")
        #expect(model.session.tab(window.tabs[1].ref)?.spaceId == home.id)
        #expect(harness.openTitles == ["Dinner ideas"])
        // It was allowed before, so macOS has nothing to ask.
        #expect(!harness.safari.calls.contains(.launch))
    }

    @Test("Lifeboat's own restart keeps every tab in its Space and linked to its item")
    func survivesLifeboatRestart() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let window = harness.chrome.simOpenWindow(tabs: [("Inbox", "https://mail.example.com/"), ("Board", "https://tracker.example.com/board")])
        await harness.settle()
        let pinned = try harness.model.pinTab(window.tabs[0].ref)
        try harness.model.renameTab(window.tabs[1].ref, to: "Sprint")
        let space = try unwrap(harness.model.activeSpaceID)

        try await harness.relaunch()
        let model = harness.model
        #expect(model.activeSpaceID == space)
        #expect(model.session.tab(linkedTo: pinned.id)?.ref == window.tabs[0].ref)
        #expect(harness.openTitles == ["Sprint"])
        #expect(harness.pinnedTitles == ["Inbox"])
        #expect(await harness.entries().isEmpty)
    }
}
