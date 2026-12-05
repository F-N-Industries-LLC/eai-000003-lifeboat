import AppKit
import BrowserDriverKit
import Foundation
import LifeboatCore
import Testing
@testable import LifeboatUI

@MainActor
extension SnapshotStage {
    var settingsContext: SettingsContext { controller.settings.context }
    var settingsWindow: NSWindow? { controller.settings.window?.window }

    /// Makes a rule through the settings window's editor, as the user does.
    func addRule(_ matchType: RuleMatchType, _ value: String, source: String? = nil, to destination: RuleDestination) {
        let editor = settingsContext.rules
        editor.begin()
        editor.update {
            $0.matchType = matchType
            $0.matchValue = value
            $0.sourceApp = source
            $0.destination = destination
        }
        #expect(editor.save(), "the rule saves: \(editor.saveProblem ?? "")")
    }

    /// A link arriving from another app, as macOS hands it over.
    func linkArrives(_ address: String, from app: String, identifier: String) async {
        let before = controller.links.handledCount
        controller.links.receive(LinkReceiver.Arrival(address: address, source: SourceApp(identifier: identifier, displayName: app)))
        #expect(controller.links.handledCount == before + 1)
        await settle()
    }

    func tabs(of browser: FakeBrowserDriver, at address: String) -> [TabSnapshot] {
        browser.state.windows.flatMap(\.tabs).filter { $0.url == address }
    }
}

/// F6, link routing, through the settings window and links arriving from other apps.
@MainActor
@Suite("F6 acceptance: link routing", .serialized)
struct AcceptanceF6Tests {
    /// Given the rule "host is zoom.us, open in Work", when a Zoom link is clicked in Calendar,
    /// then it opens as a tab in Work's window and no mini window appears.
    @Test("“host is zoom.us, open in Work”: a Zoom link from Calendar opens in Work's window, no mini window")
    func zoomToWork() async throws {
        try await withStage(.snapshot) { stage in
            stage.controller.settings.show(.routing)
            let work = try #require(stage.world.space(named: "Work"))
            let workWindow = try await stage.world.window(of: work)
            stage.addRule(.hostIs, "zoom.us", to: .space(work.id))
            await stage.linkArrives("https://zoom.us/j/5551234", from: "Calendar", identifier: "com.apple.iCal")
            let opened = stage.tabs(of: stage.world.chrome, at: "https://zoom.us/j/5551234")
            #expect(opened.count == 1)
            #expect(opened.first?.ref.windowID == workWindow.id, "in Work's window")
            #expect(stage.model.miniWindows.isEmpty, "no mini window")
        }
    }

    /// Given rule A "contains github.com/acme, open in Work" above rule B "host is github.com, open
    /// in Home", when a link to github.com/acme/app arrives, then it opens in Work.
    @Test("rule A above rule B: github.com/acme/app opens in Work, after reordering by drag")
    func firstMatchWins() async throws {
        try await withStage(.bare) { stage in
            let home = try stage.model.createSpace(name: "Home", color: nil, icon: nil, homeBrowser: .safari, profile: nil,
                                                   archivePeriod: .hours12)
            let work = try stage.model.createSpace(name: "Work", color: nil, icon: nil, homeBrowser: .chrome, profile: nil,
                                                   archivePeriod: .hours12)
            stage.controller.settings.show(.routing)
            stage.addRule(.hostIs, "github.com", to: .space(home.id))
            stage.addRule(.contains, "github.com/acme", to: .space(work.id))
            // The user drags A above B: the pane's move.
            let a = try #require(stage.model.rules.last)
            try stage.model.moveRule(a.id, toIndex: 0)
            #expect(stage.model.rules.map(\.rule.matchValue) == ["github.com/acme", "github.com"])
            await stage.settle()
            #expect(speaks(try #require(stage.settingsWindow), "contains github.com/acme"))

            await stage.linkArrives("https://github.com/acme/app", from: "Slack", identifier: "com.tinyspeck.slackmacgap")
            let workSpace = try #require(stage.world.space(named: "Work"))
            let workWindow = try #require(stage.model.session.window(for: workSpace))
            let opened = stage.tabs(of: stage.world.chrome, at: "https://github.com/acme/app")
            #expect(opened.first?.ref.windowID == workWindow.id)
            #expect(stage.tabs(of: stage.world.safari, at: "https://github.com/acme/app").isEmpty)
        }
    }

    /// Given the rule "links from Slack open in Chrome profile Company", when a link is clicked in
    /// Slack while a Safari window is frontmost, then it opens in a Chrome window signed in to Company.
    @Test("“links from Slack open in Chrome profile Company” works while Safari is in front")
    func slackToCompanyProfile() async throws {
        try await withStage(.bare) { stage in
            let profiles = stage.model.ruleDestinationOptions.filter { $0.destination.kind == .profile }
            let company = try #require(profiles.first { $0.title.contains("Company") })
            stage.controller.settings.show(.routing)
            stage.addRule(.contains, "://", source: "Slack", to: company.destination)
            stage.controller.noteFrontmost(bundleIdentifier: stage.world.safari.descriptor.bundleIdentifier, isLifeboat: false)
            await stage.linkArrives("https://docs.example/plan", from: "Slack", identifier: "com.tinyspeck.slackmacgap")
            let opened = try #require(stage.tabs(of: stage.world.chrome, at: "https://docs.example/plan").first)
            #expect(stage.world.chrome.profile(of: WindowRef(browser: .chrome, id: opened.ref.windowID)) == "Profile 1")
            #expect(stage.tabs(of: stage.world.safari, at: "https://docs.example/plan").isEmpty)

            // The same address from another app takes the fallback instead.
            await stage.linkArrives("https://docs.example/other", from: "Mail", identifier: "com.apple.mail")
            #expect(stage.tabs(of: stage.world.chrome, at: "https://docs.example/other").allSatisfy {
                stage.world.chrome.profile(of: WindowRef(browser: .chrome, id: $0.ref.windowID)) != "Profile 1"
            })
        }
    }

    /// Given the test field, when the user pastes an address that no rule matches, then it shows
    /// the fallback destination.
    @Test("the test field shows the fallback for an address no rule matches")
    func testFieldShowsFallback() async throws {
        try await withStage(.snapshot) { stage in
            stage.controller.settings.show(.routing)
            let editor = stage.settingsContext.rules
            editor.testAddress = "https://nothing-matches.example/page"
            let result = try #require(editor.testResult)
            #expect(result.rule == nil)
            #expect(result.decision.isFallback)
            #expect(stage.model.miniWindows.isEmpty, "testing opens nothing")
            await stage.settle()
            let window = try #require(stage.settingsWindow)
            #expect(speaks(window, result.summary))
            // A matching address names its rule.
            editor.testAddress = "https://zoom.us/j/1"
            #expect(editor.testResult?.rule != nil)
        }
    }

    @Test("a Safari profile is never offered; every match type and destination kind is")
    func destinationsAndMatchTypes() async throws {
        try await withStage(.snapshot) { stage in
            let options = stage.model.ruleDestinationOptions
            #expect(!options.contains { if case .profile(let browser, _) = $0.destination { return browser == .safari } else { return false } })
            let kinds = Set(options.map(\.destination.kind))
            #expect(kinds == [.space, .browser, .profile, .miniWindow])
            #expect(RuleMatchType.allCases.map(RuleEditorState.title(of:)).count == 5)
            stage.controller.settings.show(.routing)
            stage.settingsContext.rules.begin()
            await stage.settle()
            let window = try #require(stage.settingsWindow)
            let sheet = try #require(window.attachedSheet)
            #expect(speaks(sheet, "Safari profiles cannot be chosen"))
            stage.settingsContext.rules.cancel()
        }
    }

    @Test("a rule switched off is skipped; a rule that cannot work says why and is not saved")
    func switchAndProblems() async throws {
        try await withStage(.bare) { stage in
            let work = try #require(stage.world.space(named: "Personal"))
            stage.controller.settings.show(.routing)
            stage.addRule(.hostIs, "zoom.us", to: .space(work.id))
            let rule = try #require(stage.model.rules.first)
            try stage.model.setRuleEnabled(rule.id, false)
            #expect(stage.settingsContext.rules.testResult == nil)
            stage.settingsContext.rules.testAddress = "https://zoom.us/j/1"
            #expect(stage.settingsContext.rules.testResult?.rule == nil, "switched off: the fallback decides")

            let editor = stage.settingsContext.rules
            editor.begin()
            editor.update { $0.matchType = .contains; $0.matchValue = ""; $0.destination = nil }
            #expect(!editor.problems.isEmpty)
            #expect(!editor.save())
            #expect(editor.saveProblem != nil)
            editor.cancel()
            #expect(stage.model.rules.count == 1)
        }
    }
}
