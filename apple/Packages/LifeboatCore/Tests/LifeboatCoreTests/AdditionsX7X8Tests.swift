import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Build document X7 (auto-archive details) and X8 (routing details).
@MainActor
@Suite("X7 Auto-archive details")
struct AdditionsX7Tests {
    static func tab(_ id: String, viewed: Date, space: SpaceID = "s1", active: Bool = false) -> LiveTab {
        LiveTab(ref: TabRef(browser: .chrome, windowID: "w1", id: id), spaceId: space, itemId: nil, title: id, url: "https://example.com/\(id)",
                customTitle: nil, index: 0, isActive: active, isLoading: false, lastViewed: viewed, firstSeen: viewed,
                isInMiniWindow: false, isConfirmed: true)
    }

    @Test("A tab that is playing audio is never due; the two tabs of a split pair are due together or not at all")
    func plannerRules() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let old = now.addingTimeInterval(-13 * 3600)
        let recent = now.addingTimeInterval(-60)
        let a = Self.tab("a", viewed: old), b = Self.tab("b", viewed: old), c = Self.tab("c", viewed: recent), d = Self.tab("d", viewed: old)
        let periods: [SpaceID: ArchivePeriod] = ["s1": .hours12]
        let tabs = [a, b, c, d]
        #expect(Set(AutoArchivePlanner.dueTabs(tabs, periods: periods, now: now).map(\.ref.id)) == ["a", "b", "d"])
        // d plays audio.
        #expect(Set(AutoArchivePlanner.dueTabs(tabs, periods: periods, now: now, playing: [d.ref], splitPartners: [:]).map(\.ref.id)) == ["a", "b"])
        // a is split with c, which is not due: neither goes. b is split with d: both go.
        let partners = [a.ref: c.ref, c.ref: a.ref, b.ref: d.ref, d.ref: b.ref]
        #expect(Set(AutoArchivePlanner.dueTabs(tabs, periods: periods, now: now, playing: [], splitPartners: partners).map(\.ref.id)) == ["b", "d"])
        // d plays audio, so its partner b stays too.
        #expect(AutoArchivePlanner.dueTabs(tabs, periods: periods, now: now, playing: [d.ref], splitPartners: partners).isEmpty)
    }

    @Test("The idle clock runs on wall-clock time while Lifeboat is quit, for the tab that was showing too")
    func idleClockAcrossQuits() async throws {
        let setup = try await TwoSpaces.make()
        let harness = setup.harness
        try harness.model.setSpaceArchivePeriod(setup.work.id, to: .hours12)
        try harness.model.setSpaceArchivePeriod(setup.home.id, to: .never)
        #expect(harness.model.tabsDueForArchive.isEmpty)
        let budget = try setup.ref("Q3 budget")
        // Lifeboat quits. Thirteen hours later, with Lifeboat still quit, the user switches from
        // Inbox to Q3 budget in Chrome; then Lifeboat starts again.
        try await harness.relaunch {
            harness.clock.advance(13 * 3600)
            harness.chrome.simActivateTab(budget)
        }
        let due = Set(harness.model.tabsDueForArchive.map(\.title))
        // Board idled all along; Inbox stopped showing while Lifeboat was away, and was last seen
        // showing 13 hours ago; Q3 budget is showing now.
        #expect(due == ["Board", "Inbox"])
        let closed = await harness.model.runAutoArchive()
        #expect(Set(closed.map(\.tab.title)) == ["Board", "Inbox"])
        #expect(Set(await harness.entries().map(\.title)) == ["Board", "Inbox"])
    }

    @Test("Without a quit, nothing is due before its period, and the heartbeat is written at most twice a minute")
    func heartbeat() async throws {
        let setup = try await TwoSpaces.make()
        let harness = setup.harness
        harness.session.heartbeat(force: true)
        let first = harness.store.device.preferences[BrowserSession.seenAtKey]?.stringValue
        #expect(first != nil)
        harness.clock.advance(10)
        harness.session.heartbeat()
        #expect(harness.store.device.preferences[BrowserSession.seenAtKey]?.stringValue == first)
        harness.clock.advance(30)
        harness.session.heartbeat()
        #expect(harness.store.device.preferences[BrowserSession.seenAtKey]?.stringValue != first)
    }

    @Test("Where the paired extension says a tab plays audio, or is split with one that is not going, it is not archived")
    func pairedAudioAndSplit() async throws {
        let e6 = AcceptanceE6Tests()
        let pair = try await e6.paired()
        let model = pair.model
        let clock = pair.harness.clock
        try model.setSpaceArchivePeriod(pair.work.id, to: .hours12)
        let board = pair.window.tabs[2].ref
        let inbox = pair.window.tabs[0].ref
        let docs = try unwrap(pair.ext.userOpensTab(in: pair.window.ref, title: "Docs", url: "https://docs.example.org/", activate: false))
        #expect(await eventually { model.session.tab(e6.live(docs)) != nil })
        pair.ext.setExtra(board, "audible", true)
        pair.ext.sendSnapshot()
        #expect(await eventually { model.tabDetails[e6.live(board)]?.isAudible == true })
        clock.advance(13 * 3600)
        // Board has idled 13 hours but plays audio; Docs has idled as long and goes.
        #expect(model.tabsPlayingAudio.contains(e6.live(board)))
        #expect(!model.tabsDueForArchive.contains { $0.ref == e6.live(board) })
        #expect(model.tabsDueForArchive.contains { $0.ref == e6.live(docs) })

        // Silent again, but split with Docs, which the user has just looked at: still not due.
        pair.ext.setExtra(board, "audible", false)
        pair.ext.setExtra(board, "splitWith", FakeExtension.number(docs.id))
        pair.ext.setExtra(docs, "splitWith", FakeExtension.number(board.id))
        pair.ext.userActivatesTab(docs)
        #expect(await eventually { model.tabDetails[e6.live(board)]?.splitWith == e6.live(docs) })
        #expect(await eventually { model.session.tab(e6.live(docs))?.isActive == true })
        pair.ext.userActivatesTab(inbox)
        #expect(await eventually { model.session.tab(e6.live(inbox))?.isActive == true })
        #expect(model.splitPartners[e6.live(docs)] == e6.live(board))
        #expect(!model.tabsDueForArchive.contains { $0.ref == e6.live(board) || $0.ref == e6.live(docs) })

        // Both idle: both are due, together.
        clock.advance(13 * 3600)
        #expect(Set(model.tabsDueForArchive.map(\.ref)) == [e6.live(board), e6.live(docs)])
    }
}

@MainActor
@Suite("X8 Routing details")
struct AdditionsX8Tests {
    @Test("A host typed into a host rule is stored normalised", arguments: [
        ("https://www.Example.com/x", "example.com"), ("example.com", "example.com"), ("*.example.com", "example.com"),
        ("  EXAMPLE.com/  ", "example.com"), ("http://Docs.Example.com?x=1", "docs.example.com"), ("www.example.com#top", "example.com"),
        ("*.www.example.com", "example.com"), ("sub.example.co.uk", "sub.example.co.uk"),
    ])
    func normalised(_ typed: String, _ stored: String) {
        #expect(RuleHost.normalize(typed) == stored)
    }

    @Test("Saving and editing a host rule stores the host alone; other match types keep what was typed")
    func savedRules() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let host = try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "https://www.Example.com/x", destination: .space(setup.home.id)))
        #expect(host.matchValue == "example.com")
        let ends = try model.addRule(RuleDraft(matchType: .hostEndsWith, matchValue: "*.example.org", destination: .miniWindow))
        #expect(ends.matchValue == "example.org")
        let contains = try model.addRule(RuleDraft(matchType: .contains, matchValue: "https://www.Example.com/X", destination: .miniWindow))
        #expect(contains.matchValue == "https://www.Example.com/X")
        try model.updateRule(contains.id, RuleDraft(matchType: .hostIs, matchValue: "WWW.Zoom.US/j/1", destination: .miniWindow))
        #expect(model.store.document.rule(contains.id)?.matchValue == "zoom.us")
        // The stored rule matches the way it did before.
        #expect(model.testRoute("https://www.example.com/page").rule?.id == host.id)
        #expect(model.testRoute("https://a.b.example.org/").rule?.id == ends.id)
        // A value that is nothing once normalised is refused, as an empty one is.
        #expect(throws: LifeboatError.self) { try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "https://", destination: .miniWindow)) }
    }

    @Test("The fallback applies only to links from other apps; a tab a page opens stays where it opened")
    func fallbackOnlyForOutsideLinks() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        try model.setMiniWindowEnabled(true)
        try model.setRoutingFallback(.miniWindow)
        // A page in Chrome opens a tab: no rule matches it, and it stays in Chrome, in Work.
        let opened = try unwrap(setup.harness.chrome.simOpenTab(in: setup.workWindow.ref, title: "Popup", url: "https://popup.example.com/"))
        await setup.harness.settle()
        #expect(model.session.tab(opened)?.spaceId == setup.work.id)
        #expect(model.miniWindows.isEmpty)
        #expect(setup.harness.chrome.state.allTabs.contains { $0.ref == opened })
        // The same address arriving from another app takes the fallback.
        let outcome = try await model.linkArrived("https://popup.example.com/", from: SourceApp(identifier: "com.example.chat", displayName: "Chat"))
        #expect(outcome.place == .miniWindow)
        #expect(outcome.decision.ruleID == nil)
    }
}
