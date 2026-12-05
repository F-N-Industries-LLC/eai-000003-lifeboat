import AppKit
import BrowserDriverKit
import Foundation
import LifeboatCore
import Testing
@testable import LifeboatUI

/// F1, setup and browser connection: the four acceptance scenarios, run on the real setup window
/// and sidebar over the pretend browsers, plus the requirements and clarifications that have no
/// scenario of their own (specs/001-browser-setup/spec.md).
@MainActor
@Suite("F1 acceptance: setup and browser connection", .serialized)
struct AcceptanceF1Tests {
    static func firstLaunch(chromeTabs: [(title: String, url: String)] = [], safariTabs: [(title: String, url: String)] = []) -> DemoWorld.Options {
        let options = SnapshotScenes.firstLaunch
        if !chromeTabs.isEmpty { options.chrome?.simOpenWindow(tabs: chromeTabs) }
        if !safariTabs.isEmpty { options.safari?.simOpenWindow(tabs: safariTabs) }
        return options
    }

    static func flow(_ stage: SnapshotStage) async throws -> SetupFlow {
        await stage.model.refreshBrowsers()
        #expect(await eventually { stage.controller.setupWindow.flow != nil })
        return try #require(stage.controller.setupWindow.flow)
    }

    /// Given Chrome and Safari are both running with open windows, when the user finishes setup and
    /// allows access to both, then the sidebar lists every open tab from both browsers within 2 seconds.
    @Test("finishing setup with both browsers lists every open tab from both within 2 seconds")
    func bothBrowsersListed() async throws {
        let chromeTabs = [(title: "Team board", url: "https://board.example/team"), (title: "Docs", url: "https://docs.example/a")]
        let safariTabs = [(title: "Recipes", url: "https://cooking.example/"), (title: "Weather", url: "https://weather.example/")]
        try await withStage(Self.firstLaunch(chromeTabs: chromeTabs, safariTabs: safariTabs)) { stage in
            let flow = try await Self.flow(stage)
            #expect(stage.controller.setupWindow.window?.isVisible == true)
            flow.begin()
            #expect(Set(flow.chosenInOrder) == [.chrome, .safari], "every installed browser starts ticked")
            flow.continueFromBrowsers()
            #expect(flow.step == .permission(.chrome))
            await flow.allow(.chrome)
            #expect(flow.step == .permission(.safari))
            await flow.allow(.safari)
            #expect(flow.step == .finish)
            await flow.finish()
            let finishedAt = Date()
            let wanted = Set((chromeTabs + safariTabs).map(\.title))
            let listed = await eventually(timeout: 2) {
                Set(stage.model.openTabsByBrowser.flatMap(\.tabs).map(\.title)).isSuperset(of: wanted)
                    && Set(stage.model.sidebar.open.map(\.title)).isSuperset(of: wanted)
            }
            #expect(listed, "every tab of both browsers is in the sidebar")
            #expect(Date().timeIntervalSince(finishedAt) < 2)
            #expect(stage.model.setup.isCompleted)
            #expect(await eventually { stage.controller.setupWindow.window == nil }, "the setup window closes")
            // And the sidebar window shows them.
            await stage.settle()
            let sidebar = stage.controller.sidebar.panel
            #expect(speaks(sidebar, "Team board") && speaks(sidebar, "Recipes"))
        }
    }

    /// Given the user refused access to Chrome, when they open the sidebar, then one message
    /// explains the problem and a button opens the matching System Settings pane.
    @Test("with access to Chrome refused, the sidebar explains it once and its button opens Automation settings")
    func refusedAccess() async throws {
        try await withStage(Self.firstLaunch(safariTabs: [(title: "Recipes", url: "https://cooking.example/")])) { stage in
            stage.world.chrome.simSetAccess(.notDetermined, answerWhenAsked: .denied)
            let flow = try await Self.flow(stage)
            flow.begin()
            flow.continueFromBrowsers()
            await flow.allow(.chrome)
            guard case .problem(let problem)? = flow.outcomes[.chrome] else {
                Issue.record("refusing access must show the problem in setup")
                return
            }
            #expect(problem.status == .accessDenied)
            flow.skip(.chrome)
            await flow.allow(.safari)
            await flow.finish()
            #expect(stage.model.setup.isCompleted)

            stage.model.setSidebarVisible(true)
            await stage.settle()
            let problems = stage.model.connectionProblems.filter { $0.browser == .chrome }
            #expect(problems.count == 1, "one message")
            let sidebar = stage.controller.sidebar.panel
            #expect(speaks(sidebar, "not allowed to control Google Chrome"))
            #expect(speaks(sidebar, "Open System Settings"))
            // The button does what the sidebar's button does.
            try await stage.model.performFix(for: try #require(problems.first))
            let opened = stage.world.openedSystemURLs.urls.map(\.absoluteString)
            #expect(opened.contains { $0.contains("Privacy_Automation") }, "the Automation pane of System Settings")
        }
    }

    /// Given Lifeboat is running, when Safari quits and reopens, then the tab list is correct
    /// again within 5 seconds with no prompt.
    @Test("when Safari quits and reopens, its tabs are listed again within 5 seconds with no prompt")
    func safariRestarts() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            world.safari.simOpenWindow(tabs: [(title: "Recipes", url: "https://cooking.example/")])
            await stage.settle()
            #expect(stage.model.openTabsByBrowser.first { $0.id == .safari }?.tabs.map(\.title) == ["Recipes"])
            world.safari.resetCalls()

            world.safari.simQuit()
            await stage.settle()
            world.safari.simLaunch()
            world.safari.simOpenWindow(tabs: [(title: "Recipes", url: "https://cooking.example/"),
                                               (title: "Weather", url: "https://weather.example/")])
            let reopened = Date()
            let correct = await eventually(timeout: 5) {
                Set(stage.model.openTabsByBrowser.first { $0.id == .safari }?.tabs.map(\.title) ?? []) == ["Recipes", "Weather"]
            }
            #expect(correct)
            #expect(Date().timeIntervalSince(reopened) < 5)
            #expect(!world.safari.calls.contains(.requestAccess), "no prompt")
            #expect(!world.safari.calls.contains(.launch), "Lifeboat never starts a browser after setup")
        }
    }

    /// Given only Safari is installed, when setup runs, then Chrome is shown as not installed and
    /// setup completes with Safari alone.
    @Test("with only Safari installed, setup shows Chrome as not installed and completes with Safari")
    func safariOnly() async throws {
        try await withStage(SnapshotScenes.safariOnly) { stage in
            let flow = try await Self.flow(stage)
            flow.begin()
            let chrome = try #require(flow.rows.first { $0.id == .chrome })
            #expect(!chrome.isInstalled)
            #expect(chrome.statusText == "Not installed")
            #expect(chrome.problem?.fix?.title == "Get Google Chrome")
            await stage.settle()
            let window = try #require(stage.controller.setupWindow.window?.window)
            #expect(showsLine(window, "Not installed"))
            #expect(speaks(window, "Get Google Chrome"))

            // Its one action opens Chrome's download page in a browser the user already has.
            try await stage.model.performFix(for: try #require(chrome.problem))
            #expect(stage.world.openedSystemURLs.urls.contains { $0.host?.contains("google.com") == true })

            #expect(flow.chosenInOrder == [.safari])
            flow.continueFromBrowsers()
            await flow.allow(.safari)
            await flow.finish()
            #expect(stage.model.setup.isCompleted)
            #expect(stage.model.connections.filter(\.isConnected).map(\.id) == [.safari])
        }
    }
}

/// The parts of F1 that have no scenario: the sentence before each prompt, starting a browser
/// during setup only, starting at login offered once, finishing with no browser, profiles shown
/// for information.
@MainActor
@Suite("Setup flow", .serialized)
struct SetupFlowTests {
    @Test("the sentence comes first, and macOS is asked only after Continue")
    func sentenceBeforePrompt() async throws {
        try await withStage(SnapshotScenes.firstLaunch) { stage in
            let flow = try await AcceptanceF1Tests.flow(stage)
            flow.begin()
            flow.continueFromBrowsers()
            #expect(flow.step == .permission(.chrome))
            #expect(flow.explanation(for: .chrome).contains("never reads what is on a page"))
            await stage.settle()
            let window = try #require(stage.controller.setupWindow.window?.window)
            #expect(speaks(window, "Lifeboat needs your permission to control Google Chrome"))
            #expect(!stage.world.chrome.calls.contains(.requestAccess), "nothing is asked before the user reads why")
            await flow.allow(.chrome)
            #expect(stage.world.chrome.calls.contains(.requestAccess))
        }
    }

    @Test("a chosen browser that is not running is started during setup so macOS can ask")
    func startsBrowserDuringSetup() async throws {
        var options = SnapshotScenes.firstLaunch
        let chrome = FakeBrowserDriver.chrome(running: false, access: .notDetermined)
        chrome.simSetAccess(.notDetermined, answerWhenAsked: .granted)
        options.chrome = chrome
        try await withStage(options) { stage in
            let flow = try await AcceptanceF1Tests.flow(stage)
            flow.begin()
            #expect(flow.launchNote(for: .chrome)?.contains("will open it now") == true)
            flow.continueFromBrowsers()
            await flow.allow(.chrome)
            #expect(chrome.calls.contains(.launch))
            #expect(flow.outcomes[.chrome] == .connected)
        }
    }

    @Test("Chromium profiles are listed by the names the browser shows, for information")
    func profilesListed() async throws {
        try await withStage(SnapshotScenes.firstLaunch) { stage in
            let flow = try await AcceptanceF1Tests.flow(stage)
            flow.begin()
            let chrome = try #require(flow.rows.first { $0.id == .chrome })
            #expect(chrome.profiles.map(\.name) == ["Personal", "Work"])
            #expect(flow.rows.first { $0.id == .safari }?.profiles.isEmpty == true)
            await stage.settle()
            #expect(speaks(try #require(stage.controller.setupWindow.window?.window), "Profiles: Personal, Work"))
        }
    }

    @Test("setup finishes with no browser, and the sidebar then offers to connect one")
    func finishWithoutBrowser() async throws {
        try await withStage(SnapshotScenes.firstLaunch) { stage in
            let flow = try await AcceptanceF1Tests.flow(stage)
            flow.begin()
            flow.setChosen(.chrome, false)
            flow.setChosen(.safari, false)
            #expect(flow.browsersButtonTitle == "Continue Without a Browser")
            flow.continueFromBrowsers()
            #expect(flow.step == .finish)
            #expect(flow.summary.hasPrefix("No browser is connected"))
            await flow.finish()
            #expect(stage.model.setup.isCompleted)
            #expect(stage.model.connectionProblems.contains { $0.browser == nil })
            #expect(!stage.world.chrome.calls.contains(.requestAccess) && !stage.world.safari.calls.contains(.requestAccess))
        }
    }

    @Test("starting at login is offered once; the answer is applied and remembered")
    func startAtLoginOfferedOnce() async throws {
        let options = SnapshotScenes.firstLaunch
        try await withWorld(options) { world in
            let login = FakeLoginItem()
            let flow = SetupFlow(model: world.model, loginItem: login)
            #expect(!world.model.setup.startAtLoginWasOffered)
            flow.begin()
            flow.setChosen(.chrome, false)
            flow.continueFromBrowsers()
            await flow.allow(.safari)
            flow.startsAtLogin = true
            await flow.finish()
            #expect(login.changes == [true])
            #expect(login.status == .enabled)
            #expect(world.model.setup.startAtLoginWasOffered)
        }
    }

    @Test("the Arc import is offered when Arc's sidebar is found, and starts after Finish")
    func arcOffer() async throws {
        try await withStage(SnapshotScenes.firstLaunch) { stage in
            let flow = try await AcceptanceF1Tests.flow(stage)
            #expect(!flow.offersArcImport)
            try stage.world.placeArcSidebar()
            #expect(flow.offersArcImport)
            flow.begin()
            flow.setChosen(.chrome, false)
            flow.continueFromBrowsers()
            await flow.allow(.safari)
            await flow.finish()
            #expect(await eventually { if case .preview = stage.model.arcImport { return true } else { return false } })
            #expect(stage.model.panel == .arcImport)
        }
    }

    @Test("the invented Arc sidebar reads as three Spaces with folders, pins and favorites")
    func demoArcSidebarParses() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-arc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("StorableSidebar.json")
        try DemoArcSidebar.data().write(to: url)
        let result = try ArcImporter.read(url).result()
        #expect(result.spaces.map(\.name) == ["Studio", "Home", "Research"])
        #expect(result.counts.favorites == 3)
        #expect(result.counts.folders == 3)
        #expect(result.counts.pinnedTabs == 12)
        #expect(result.skipped.easels == 1 && result.skipped.splitViews == 1 && result.skipped.unpinnedTabs == 2)
    }
}
