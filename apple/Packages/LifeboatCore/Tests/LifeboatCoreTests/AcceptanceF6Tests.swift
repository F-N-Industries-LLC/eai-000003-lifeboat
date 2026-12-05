import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// F6. Link routing: the four acceptance scenarios, then the requirements around them.
@MainActor
@Suite("F6 Link routing")
struct AcceptanceF6Tests {
    /// Work on Chrome and Home on Safari, each with its own window.
    func workAndHome() async throws -> (harness: Harness, work: Space, home: Space, workWindow: WindowSnapshot, homeWindow: WindowSnapshot) {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let home = try harness.model.createSpace(name: "Home", homeBrowser: .safari)
        try await harness.connectBoth()
        let workWindow = harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board")])
        let homeWindow = harness.safari.simOpenWindow(tabs: [("Recipes", "https://recipes.example.net/")])
        await harness.settle()
        harness.chrome.resetCalls()
        harness.safari.resetCalls()
        return (harness, work, home, workWindow, homeWindow)
    }

    func opens(_ driver: FakeBrowserDriver) -> [OpenRequest] {
        driver.calls.compactMap { call in
            if case .open(let request) = call { return request }
            return nil
        }
    }

    func isMiniWindow(_ request: OpenRequest) -> Bool {
        if case .miniWindow = request.placement { return true }
        return false
    }

    @Test("Given the rule \"host is zoom.us, open in Work\", when a Zoom link is clicked in Calendar, then it opens as a tab in Work's window and no mini window appears")
    func hostRuleOpensInTheSpace() async throws {
        let (harness, work, home, workWindow, _) = try await workAndHome()
        let model = harness.model
        let rule = try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "zoom.us", destination: .space(work.id)))
        #expect(model.rules.first?.summary == "host is zoom.us, open in Work")
        // The user is in Home when the link arrives.
        try await model.activateSpace(home.id)
        harness.chrome.resetCalls()
        harness.safari.resetCalls()

        let outcome = try await model.openLink("https://zoom.us/j/123456789", from: SourceApp(identifier: "com.apple.iCal", displayName: "Calendar"))
        await harness.settle()

        #expect(outcome.decision.ruleID == rule.id)
        #expect(outcome.place == .space(work.id))
        #expect(outcome.note == nil)
        let requests = opens(harness.chrome)
        #expect(requests.count == 1)
        #expect(requests.first?.placement == .tab(in: workWindow.ref))
        #expect(!requests.contains { isMiniWindow($0) })
        #expect(opens(harness.safari).isEmpty)
        // A tab in Work's own window, belonging to Work.
        let tab = try unwrap(outcome.tab)
        #expect(tab.window == workWindow.ref)
        #expect(model.session.tab(tab)?.spaceId == work.id)
        #expect(harness.chrome.state.windows.count == 1)
        #expect(harness.chrome.state.windows.allSatisfy { $0.kind == .normal })
        #expect(harness.safari.state.windows.count == 1)
    }

    @Test("Given rule A \"contains github.com/acme, open in Work\" above rule B \"host is github.com, open in Home\", when a link to github.com/acme/app arrives, then it opens in Work")
    func firstMatchingRuleWins() async throws {
        let (harness, work, home, workWindow, homeWindow) = try await workAndHome()
        let model = harness.model
        let a = try model.addRule(RuleDraft(matchType: .contains, matchValue: "github.com/acme", destination: .space(work.id)))
        let b = try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "github.com", destination: .space(home.id)))
        #expect(model.rules.map(\.id) == [a.id, b.id])

        let outcome = try await model.openLink("https://github.com/acme/app")
        await harness.settle()
        #expect(outcome.decision.ruleID == a.id)
        #expect(outcome.place == .space(work.id))
        #expect(outcome.tab?.window == workWindow.ref)
        #expect(opens(harness.safari).isEmpty)

        // Any other GitHub link falls through to rule B and lands in Home.
        let other = try await model.openLink("https://github.com/someone/else")
        await harness.settle()
        #expect(other.decision.ruleID == b.id)
        #expect(other.tab?.window == homeWindow.ref)

        // Order decides: with B dragged above A, the same link goes to Home.
        try model.moveRule(b.id, toIndex: 0)
        #expect(model.rules.map(\.id) == [b.id, a.id])
        let reordered = try await model.openLink("https://github.com/acme/app")
        #expect(reordered.decision.ruleID == b.id)
        #expect(reordered.place == .space(home.id))
        // And a rule that is switched off is passed over.
        try model.setRuleEnabled(b.id, false)
        #expect(model.testRoute("https://github.com/acme/app").decision.ruleID == a.id)
    }

    @Test("Given the rule \"links from Slack open in Chrome profile Company\", when a link is clicked in Slack while a Safari window is frontmost, then it opens in a Chrome window signed in to Company")
    func sourceAppRuleOpensInTheProfile() async throws {
        let (harness, _, home, workWindow, _) = try await workAndHome()
        let model = harness.model
        let rule = try model.addRule(RuleDraft(matchValue: "", sourceApp: "Slack", destination: .profile(browser: .chrome, directory: "Profile 1")))
        #expect(model.rules.first?.summary == "links from Slack, open in Google Chrome, profile Company")
        // A Safari window is frontmost.
        try await model.activateSpace(home.id)
        model.noteFrontmostBrowser(.safari)
        harness.chrome.resetCalls()
        harness.safari.resetCalls()

        let outcome = try await model.openLink("https://intranet.example.com/handbook", from: SourceApp(identifier: "com.tinyspeck.slackmacgap", displayName: "Slack"))
        await harness.settle()

        #expect(outcome.decision.ruleID == rule.id)
        #expect(outcome.place == .browser(.chrome, profile: "Profile 1"))
        #expect(opens(harness.safari).isEmpty)
        let request = try unwrap(opens(harness.chrome).first)
        #expect(request.profile == "Profile 1")
        let window = try unwrap(outcome.window)
        #expect(window.browser == .chrome)
        #expect(harness.chrome.profile(of: window) == "Profile 1")
        // Not the window Lifeboat knows nothing about the profile of.
        #expect(window != workWindow.ref)
        #expect(harness.chrome.state.window(window)?.tabs.map(\.url) == ["https://intranet.example.com/handbook"])

        // The same link from another app is not caught by the rule.
        #expect(model.testRoute("https://intranet.example.com/handbook", from: SourceApp(displayName: "Mail")).decision.isFallback)
    }

    @Test("Given the test field, when the user pastes an address that no rule matches, then it shows the fallback destination")
    func testFieldShowsTheFallback() async throws {
        let (harness, work, _, _, _) = try await workAndHome()
        let model = harness.model
        try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "zoom.us", destination: .space(work.id)))

        let unmatched = model.testRoute("  https://en.wikipedia.org/wiki/Lifeboat  ")
        #expect(unmatched.rule == nil)
        #expect(unmatched.decision.isFallback)
        #expect(unmatched.decision.destination == .miniWindow)
        #expect(unmatched.summary == "No rule matches. It opens in the mini window.")

        try model.setRoutingFallback(.activeSpace)
        #expect(model.routingFallback == .activeSpace)
        let afterwards = model.testRoute("https://en.wikipedia.org/wiki/Lifeboat")
        #expect(afterwards.decision.destination == .activeSpace)
        #expect(afterwards.summary == "No rule matches. It opens in the active Space.")

        let matched = model.testRoute("https://zoom.us/j/1")
        #expect(matched.rule?.matchValue == "zoom.us")
        #expect(matched.summary == "Rule 1 (host is zoom.us) opens this in Work.")
        // The test field opens nothing.
        #expect(harness.chrome.calls.isEmpty)
        #expect(harness.safari.calls.isEmpty)
    }

    // MARK: Requirements

    @Test("Requirement 1 to 4: rules are created, edited, reordered, switched off and deleted, and deleting can be undone")
    func editingRules() async throws {
        let (harness, work, home, _, _) = try await workAndHome()
        let model = harness.model
        let first = try model.addRule(RuleDraft(matchType: .startsWith, matchValue: " docs.example.com/team ", destination: .space(work.id)))
        let second = try model.addRule(RuleDraft(matchType: .regex, matchValue: "^https://(www\\.)?recipes\\.", destination: .browser(.safari)))
        let third = try model.addRule(RuleDraft(matchType: .hostEndsWith, matchValue: "example.org", sourceApp: " ", destination: .miniWindow))
        #expect(first.matchValue == "docs.example.com/team")
        #expect(third.sourceApp == nil)
        #expect(model.rules.map(\.destinationTitle) == ["Work", "Safari", "The mini window"])
        #expect(model.rules.allSatisfy { $0.problems.isEmpty && !$0.isSkipped })

        var draft = RuleDraft(second)
        draft.destination = .space(home.id)
        draft.matchType = .hostIs
        draft.matchValue = "recipes.example.net"
        try model.updateRule(second.id, draft)
        #expect(model.rules[1].summary == "host is recipes.example.net, open in Home")

        try model.moveRule(third.id, toIndex: 0)
        #expect(model.rules.map(\.id) == [third.id, first.id, second.id])
        try model.setRuleEnabled(third.id, false)
        #expect(model.rules[0].isSkipped)
        try model.deleteRule(first.id)
        #expect(model.rules.map(\.id) == [third.id, second.id])
        try await model.undo()
        #expect(model.rules.map(\.id) == [third.id, first.id, second.id])
        #expect(throws: LifeboatError.ruleNotFound) { try model.deleteRule("nope") }

        // Rules survive a restart, in order.
        try await harness.relaunch()
        #expect(harness.model.rules.map(\.id) == [third.id, first.id, second.id])
        #expect(harness.model.rules[0].rule.enabled == false)
    }

    @Test("A regular expression that does not compile is flagged on the rule, and the rule never matches")
    func uncompilableRegularExpression() async throws {
        let (harness, work, _, _, _) = try await workAndHome()
        let model = harness.model
        let draft = RuleDraft(matchType: .regex, matchValue: "([unclosed", destination: .space(work.id))
        #expect(model.problems(in: draft).count == 1)
        let rule = try model.addRule(draft)
        let row = try unwrap(model.rules.first { $0.id == rule.id })
        guard case .invalidRegularExpression = try unwrap(row.problems.first) else {
            Issue.record("the rule was not flagged: \(row.problems)")
            return
        }
        #expect(row.isSkipped)
        #expect(model.testRoute("https://([unclosed.example/").decision.isFallback)
        // Fixing the pattern clears the flag.
        var fixed = draft
        fixed.matchValue = "^https://meet\\."
        try model.updateRule(rule.id, fixed)
        #expect(model.rules.first?.problems.isEmpty == true)
        #expect(model.testRoute("https://meet.example.com/x").rule?.id == rule.id)
    }

    @Test("A rule with nothing to match or nowhere to go is refused")
    func incompleteRules() async throws {
        let (harness, work, _, _, _) = try await workAndHome()
        let model = harness.model
        #expect(model.problems(in: RuleDraft()) == [.nothingToMatch, .destinationIncomplete])
        #expect(throws: LifeboatError.self) { try model.addRule(RuleDraft(matchValue: "x")) }
        #expect(throws: LifeboatError.invalidRule([.nothingToMatch])) {
            try model.addRule(RuleDraft(matchValue: "", destination: .space(work.id)))
        }
        #expect(model.rules.isEmpty)
    }

    @Test("Requirement 8: a Safari profile is never offered as a destination, and never accepted")
    func noSafariProfiles() async throws {
        let (harness, work, home, _, _) = try await workAndHome()
        let model = harness.model
        // Even if Safari reported profiles, they would not be offered.
        harness.safari.simSetProfiles([BrowserProfile(directory: "Work", name: "Work")])
        await model.refreshBrowsers()

        let options = model.ruleDestinationOptions
        #expect(options.map(\.title) == ["Work", "Home", "Google Chrome", "Safari", "Google Chrome, profile Personal", "Google Chrome, profile Company", "The mini window"])
        #expect(options.map(\.destination).contains(.space(work.id)))
        #expect(options.map(\.destination).contains(.space(home.id)))
        for option in options {
            if case .profile(let browser, _) = option.destination { #expect(browser == .chrome) }
        }
        #expect(Set(options.map(\.id)).count == options.count)

        let draft = RuleDraft(matchType: .hostIs, matchValue: "bank.example.com", destination: .profile(browser: .safari, directory: "Work"))
        #expect(model.problems(in: draft) == [.profileNotSupported(.safari)])
        #expect(throws: LifeboatError.invalidRule([.profileNotSupported(.safari)])) { try model.addRule(draft) }
        #expect(model.rules.isEmpty)
    }

    @Test("Requirement 3 and 5: a link no rule matches opens in the mini window, or in the active Space when the fallback says so")
    func fallbackDestinations() async throws {
        let (harness, work, _, workWindow, _) = try await workAndHome()
        let model = harness.model

        let mini = try await model.openLink("https://en.wikipedia.org/wiki/Lifeboat")
        await harness.settle()
        #expect(mini.decision.isFallback)
        #expect(mini.place == .miniWindow)
        let request = try unwrap(opens(harness.chrome).first)
        #expect(isMiniWindow(request))
        // The mini window's page belongs to no Space and is not in the sidebar.
        let miniTab = try unwrap(mini.tab)
        #expect(model.session.tab(miniTab)?.isInMiniWindow == true)
        #expect(model.session.tab(miniTab)?.spaceId == nil)
        #expect(harness.openTitles == ["Board"])
        #expect(model.openTabsByBrowser.first { $0.id == .chrome }?.tabs.count == 1)

        try model.setRoutingFallback(.activeSpace)
        harness.chrome.resetCalls()
        let active = try await model.openLink("https://en.wikipedia.org/wiki/Raft")
        await harness.settle()
        #expect(active.place == .space(work.id))
        #expect(active.tab?.window == workWindow.ref)
        #expect(!opens(harness.chrome).contains { isMiniWindow($0) })

        // A rule can also send links to the mini window explicitly, or to a browser.
        try model.addRule(RuleDraft(matchType: .hostEndsWith, matchValue: "example.org", destination: .miniWindow))
        try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "maps.example.com", destination: .browser(.safari)))
        #expect(try await model.openLink("https://news.example.org/today").place == .miniWindow)
        let maps = try await model.openLink("https://maps.example.com/")
        await harness.settle()
        #expect(maps.place == .browser(.safari, profile: nil))
        #expect(maps.tab?.browser == .safari)
        // A link sent to a browser joins the Space that lives in that browser.
        let safariSpace = try unwrap(model.spaces.first { $0.homeBrowser == .safari })
        #expect(model.session.tab(try unwrap(maps.tab))?.spaceId == safariSpace.id)
    }

    @Test("A link is never dropped: when its destination cannot take it, it goes to the fallback and says why")
    func neverDropsALink() async throws {
        let (harness, _, home, _, _) = try await workAndHome()
        let model = harness.model
        try model.setRoutingFallback(.activeSpace)
        try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "recipes.example.net", destination: .space(home.id)))
        try model.disconnectBrowser(.safari)

        let outcome = try await model.openLink("https://recipes.example.net/soup")
        await harness.settle()
        #expect(outcome.decision.destination == .space(home.id))
        #expect(outcome.place == .space(try unwrap(model.activeSpaceID)))
        #expect(outcome.note?.contains("Safari") == true)
        #expect(harness.chrome.state.allTabs.map(\.url).contains("https://recipes.example.net/soup"))

        await #expect(throws: LifeboatError.invalidAddress("mailto:someone@example.com")) {
            try await model.openLink("mailto:someone@example.com")
        }
    }

    @Test("With link routing switched off every link takes the fallback, and with the mini window off its links go to the active Space")
    func switchedOff() async throws {
        let (harness, work, home, _, _) = try await workAndHome()
        let model = harness.model
        try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "zoom.us", destination: .space(home.id)))
        try model.setModule(.routing, enabled: false)
        #expect(model.testRoute("https://zoom.us/j/1").decision.isFallback)
        #expect(throws: LifeboatError.moduleDisabled(.routing)) {
            try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "a.example", destination: .miniWindow))
        }
        // The rules are kept for when routing is switched on again.
        #expect(model.rules.count == 1)

        try model.setModule(.miniWindow, enabled: false)
        let outcome = try await model.openLink("https://zoom.us/j/1")
        #expect(outcome.place == .space(work.id))
        #expect(!opens(harness.chrome).contains { isMiniWindow($0) })

        try model.setModule(.routing, enabled: true)
        #expect(model.testRoute("https://zoom.us/j/1").decision.destination == .space(home.id))
    }

    @Test("Requirement 9: rules travel in the backup file")
    func rulesTravel() async throws {
        let (harness, work, _, _, _) = try await workAndHome()
        let model = harness.model
        try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "zoom.us", sourceApp: "com.apple.iCal", destination: .space(work.id)))
        try model.setRoutingFallback(.activeSpace)
        let file = try BackupCodec.standard.decode(try await model.exportBackup())
        #expect(file.rules.count == 1)
        #expect(file.rules.first?.destination == .space(work.id))
        #expect(file.rules.first?.sourceApp == "com.apple.iCal")
        #expect(file.routingFallback.kind == .activeSpace)
    }
}
