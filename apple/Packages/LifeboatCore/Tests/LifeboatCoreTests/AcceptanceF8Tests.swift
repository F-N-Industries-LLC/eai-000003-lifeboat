import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// F8. Auto-archive: the three acceptance scenarios, then the requirements around them.
@MainActor
@Suite("F8 Auto-archive")
struct AcceptanceF8Tests {
    static let hour: TimeInterval = 3600

    /// Work on Chrome with one window: three tabs, the last one showing. The archive is the real
    /// SQLite one in the harness's folder.
    func work(period: ArchivePeriod = .hours12) async throws -> (harness: Harness, work: Space, window: WindowSnapshot) {
        let harness = try Harness(sqliteArchive: true)
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome, archivePeriod: period)
        try await harness.connectBoth()
        let window = harness.chrome.simOpenWindow(tabs: [
            ("Old report", "https://docs.example.com/report"),
            ("Release checklist", "https://tracker.example.com/release"),
            ("Inbox", "https://mail.example.com/inbox"),
        ], active: 2)
        await harness.settle()
        return (harness, work, window)
    }

    func urls(_ driver: FakeBrowserDriver) -> [String] { driver.state.allTabs.map(\.url) }

    // MARK: Acceptance scenarios

    @Test("Given a Space set to 12 hours and a tab last viewed 12 hours ago, when the archive check runs, then the tab is closed and appears at the top of the archive")
    func dueTabIsArchivedAndClosed() async throws {
        let (harness, work, window) = try await work()
        let model = harness.model
        #expect(work.archivePeriod == .hours12)
        // Something older is already in the archive.
        try await harness.archiveStore.add([ArchiveEntry(title: "Last week", url: "https://old.example.com/", spaceId: work.id,
                                                         spaceName: "Work", browser: .chrome,
                                                         closedAt: harness.clock.now.addingTimeInterval(-86_400), reason: .manual)])
        // The user looks at the checklist an hour in, and nothing else after that.
        harness.clock.advance(Self.hour)
        harness.chrome.simActivateTab(window.tabs[1].ref)
        await harness.settle()
        harness.chrome.simActivateTab(window.tabs[2].ref)
        await harness.settle()

        // Eleven hours and fifty-nine minutes after the report was last viewed: nothing is due.
        harness.clock.advance(11 * Self.hour - 60)
        #expect(model.tabsDueForArchive.isEmpty)
        #expect(await model.runAutoArchive().isEmpty)
        #expect(urls(harness.chrome).count == 3)
        #expect(model.nextAutoArchiveDate == harness.clock.now.addingTimeInterval(60))

        // Twelve hours exactly.
        harness.clock.advance(60)
        #expect(model.tabsDueForArchive.map(\.title) == ["Old report"])
        let closed = await model.runAutoArchive()
        await harness.settle()

        #expect(closed.map(\.tab.title) == ["Old report"])
        #expect(urls(harness.chrome) == ["https://tracker.example.com/release", "https://mail.example.com/inbox"])
        #expect(harness.openTitles == ["Release checklist", "Inbox"])
        await model.reloadArchive()
        let top = try unwrap(model.archivePanel.entries.first)
        #expect(model.archivePanel.entries.map(\.title) == ["Old report", "Last week"])
        #expect(top.url == "https://docs.example.com/report")
        #expect(top.reason == .auto)
        // Requirement 6: title, address, Space, browser and time closed.
        #expect(top.title == "Old report")
        #expect(top.spaceId == work.id)
        #expect(top.spaceName == "Work")
        #expect(top.browser == .chrome)
        #expect(top.closedAt == harness.clock.now)
        // The checklist was viewed an hour later, so it has an hour left.
        #expect(model.nextAutoArchiveDate == harness.clock.now.addingTimeInterval(Self.hour))
    }

    @Test("Given the same Space, when the check runs, then pinned items and the active tab remain open")
    func pinnedItemsAndTheActiveTabStay() async throws {
        let (harness, _, window) = try await work()
        let model = harness.model
        let pinned = try model.pinTab(window.tabs[0].ref)
        let favoriteTab = try unwrap(harness.chrome.simOpenTab(in: window.ref, title: "Calendar", url: "https://calendar.example.com/", activate: false))
        await harness.settle()
        let favorite = try model.addFavorite(fromTab: favoriteTab)
        // A second window of the same Space, with its own showing tab.
        let second = harness.chrome.simOpenWindow(tabs: [("Wiki", "https://wiki.example.org/"), ("Design doc", "https://docs.example.com/design")], active: 0)
        await harness.settle()
        harness.chrome.simActivateTab(window.tabs[2].ref)
        await harness.settle()

        harness.clock.advance(13 * Self.hour)
        let closed = await model.runAutoArchive()
        await harness.settle()

        // Only the two plain tabs that are not showing went.
        #expect(Set(closed.map(\.tab.title)) == ["Release checklist", "Design doc"])
        let open = Set(urls(harness.chrome))
        #expect(open == ["https://docs.example.com/report", "https://calendar.example.com/", "https://mail.example.com/inbox",
                         "https://wiki.example.org/"])
        // The pinned item and the favorite still have their tabs.
        #expect(model.session.tab(linkedTo: pinned.id)?.ref == window.tabs[0].ref)
        #expect(model.session.tab(linkedTo: favorite.id)?.ref == favoriteTab)
        // The active tab of each window is still showing.
        #expect(harness.chrome.state.window(window.ref)?.activeTab?.title == "Inbox")
        #expect(harness.chrome.state.window(second.ref)?.activeTab?.title == "Wiki")
        #expect(Set(await harness.entries().map(\.title)) == ["Release checklist", "Design doc"])

        // However long they sit there, they are never archived.
        harness.clock.advance(40 * 24 * Self.hour)
        #expect(await model.runAutoArchive().isEmpty)
        #expect(Set(urls(harness.chrome)) == open)
    }

    @Test("Given an archived page, when the user restores it, then it opens as an open tab in its original Space")
    func restoreReopensInTheOriginalSpace() async throws {
        let (harness, work, window) = try await work()
        let model = harness.model
        let home = try model.createSpace(name: "Home", homeBrowser: .safari)
        harness.safari.simOpenWindow(tabs: [("Recipes", "https://recipes.example.net/")])
        await harness.settle()
        harness.clock.advance(12 * Self.hour)
        await model.runAutoArchive()
        await harness.settle()
        let entries = await harness.entries()
        let entry = try unwrap(entries.first { $0.title == "Old report" })
        #expect(!urls(harness.chrome).contains(entry.url))

        // The user is in Home, in Safari, when they restore it.
        try await model.activateSpace(home.id)
        harness.chrome.resetCalls()
        harness.safari.resetCalls()
        let outcome = try await model.restoreArchiveEntry(entry.id)
        await harness.settle()

        #expect(outcome.place == .space(work.id))
        #expect(outcome.decision.isFallback)
        let tab = try unwrap(outcome.tab)
        // In Work's own window, in Work's browser, as an open (unpinned) tab of Work.
        #expect(tab.window == window.ref)
        #expect(model.session.tab(tab)?.spaceId == work.id)
        #expect(model.session.tab(tab)?.itemId == nil)
        #expect(model.session.openTabs(in: work.id).contains { $0.url == entry.url })
        #expect(urls(harness.chrome).contains(entry.url))
        #expect(!urls(harness.safari).contains(entry.url))
        #expect(harness.safari.calls.isEmpty)
        // It has left the archive.
        #expect(!(await harness.entries()).contains { $0.id == entry.id })
        await #expect(throws: LifeboatError.archiveEntryNotFound) { try await model.restoreArchiveEntry(entry.id) }
        try await model.activateSpace(work.id)
        #expect(model.sidebar.open.contains { $0.url == entry.url })
    }

    // MARK: Requirements

    @Test("Requirement 2: the period is set per Space: 12 hours, 24 hours, 7 days, 30 days or never", arguments: [
        (ArchivePeriod.hours12, 12.0), (.hours24, 24.0), (.days7, 7 * 24.0), (.days30, 30 * 24.0),
    ])
    func periodPerSpace(period: ArchivePeriod, hours: Double) async throws {
        let (harness, work, _) = try await work(period: period)
        let model = harness.model
        #expect(model.spaces.first { $0.id == work.id }?.archivePeriod == period)
        harness.clock.advance(hours * Self.hour - 1)
        #expect(await model.runAutoArchive().isEmpty)
        harness.clock.advance(1)
        #expect(await model.runAutoArchive().count == 2)
        await harness.settle()
        #expect(urls(harness.chrome) == ["https://mail.example.com/inbox"])
    }

    @Test("Requirement 2: a Space set to never keeps its tabs, and each Space goes by its own period")
    func neverAndMixedPeriods() async throws {
        let (harness, work, _) = try await work(period: .never)
        let model = harness.model
        let home = try model.createSpace(name: "Home", homeBrowser: .safari, archivePeriod: .hours24)
        harness.safari.simOpenWindow(tabs: [("Recipes", "https://recipes.example.net/"), ("Trains", "https://trains.example.org/")], active: 1)
        await harness.settle()
        #expect(model.session.tabs(in: home.id).count == 2)

        harness.clock.advance(400 * 24 * Self.hour)
        let closed = await model.runAutoArchive()
        await harness.settle()
        #expect(closed.map(\.tab.title) == ["Recipes"])
        #expect(urls(harness.chrome).count == 3)

        // Changing the period takes effect at the next check.
        try model.setSpaceArchivePeriod(work.id, to: .days7)
        #expect(await model.runAutoArchive().count == 2)
    }

    @Test("Requirement 1: viewing a tab starts its period again")
    func viewingResetsThePeriod() async throws {
        let (harness, _, window) = try await work()
        let model = harness.model
        harness.clock.advance(11 * Self.hour)
        // The user goes to the report and back.
        harness.chrome.simActivateTab(window.tabs[0].ref)
        await harness.settle()
        harness.chrome.simActivateTab(window.tabs[2].ref)
        await harness.settle()
        harness.clock.advance(2 * Self.hour)
        let closed = await model.runAutoArchive()
        await harness.settle()
        #expect(closed.map(\.tab.title) == ["Release checklist"])
        #expect(urls(harness.chrome).contains("https://docs.example.com/report"))
    }

    /// An archive that notes, each time it is written to, which pages were still open in Chrome.
    actor OrderSpy: ArchiveStore {
        let inner = InMemoryArchive()
        let chrome: FakeBrowserDriver
        private(set) var openWhenAdded: [[String]] = []

        init(chrome: FakeBrowserDriver) { self.chrome = chrome }

        func add(_ entries: [ArchiveEntry]) async throws {
            openWhenAdded.append(chrome.state.allTabs.map(\.url))
            try await inner.add(entries)
        }
        func remove(ids: [String]) async throws { try await inner.remove(ids: ids) }
        func allEntries() async throws -> [ArchiveEntry] { try await inner.allEntries() }
        func revision() async -> Int { await inner.revision() }
    }

    @Test("Requirement 4: the entry is written before the tab is closed")
    func entryIsWrittenBeforeTheClose() async throws {
        let chrome = FakeBrowserDriver.chrome()
        let spy = OrderSpy(chrome: chrome)
        let harness = try Harness(chrome: chrome, customArchive: spy)
        _ = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        try await harness.connectBoth()
        chrome.simOpenWindow(tabs: [("Old report", "https://docs.example.com/report"), ("Inbox", "https://mail.example.com/inbox")], active: 1)
        await harness.settle()
        harness.clock.advance(12 * Self.hour)
        #expect(await harness.model.runAutoArchive().count == 1)
        // At the moment the entry was written, the page was still open.
        let seen = await spy.openWhenAdded
        #expect(seen == [["https://docs.example.com/report", "https://mail.example.com/inbox"]])
        #expect(urls(chrome) == ["https://mail.example.com/inbox"])
    }

    @Test("Requirement 4: if the close fails, the entry is removed and the tab stays open")
    func failedCloseRemovesTheEntry() async throws {
        let (harness, _, _) = try await work()
        let model = harness.model
        harness.clock.advance(12 * Self.hour)
        harness.chrome.simFail(.closeTab, with: .failed("The browser is busy."))
        #expect(await model.runAutoArchive().isEmpty)
        await harness.settle()
        #expect(urls(harness.chrome).count == 3)
        #expect(await harness.entries().isEmpty)
        #expect(model.session.allTabs.count == 3)

        // The next check tries again and succeeds.
        harness.chrome.simFail(.closeTab, with: nil)
        #expect(await model.runAutoArchive().count == 2)
        #expect(await harness.entries().count == 2)
    }

    @Test("Requirement 4: if the archive cannot be written, nothing is closed")
    func archiveFailureClosesNothing() async throws {
        struct Full: Error {}
        let harness = try Harness()
        _ = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        try await harness.connectBoth()
        harness.chrome.simOpenWindow(tabs: [("Old report", "https://docs.example.com/report"), ("Inbox", "https://mail.example.com/inbox")], active: 1)
        await harness.settle()
        harness.clock.advance(12 * Self.hour)
        await harness.archive.setFailure(Full())
        #expect(await harness.model.runAutoArchive().isEmpty)
        #expect(urls(harness.chrome).count == 2)
        await harness.archive.setFailure(nil)
        #expect(await harness.model.runAutoArchive().count == 1)
    }

    @Test("Requirement 5: tabs the user closes by hand, and tabs removed by Clear, also enter the archive")
    func manualClosesAndClear() async throws {
        let (harness, work, window) = try await work()
        let model = harness.model
        // By hand, in the browser.
        harness.chrome.simCloseTab(window.tabs[0].ref)
        await harness.settle()
        // From the sidebar.
        harness.clock.advance(60)
        try await model.closeTab(window.tabs[1].ref)
        await harness.settle()
        // And Clear.
        let extra = try unwrap(harness.chrome.simOpenTab(in: window.ref, title: "Wiki", url: "https://wiki.example.org/", activate: false))
        await harness.settle()
        #expect(model.session.tab(extra) != nil)
        harness.clock.advance(60)
        #expect(try await model.clearOpenTabs() == 1)
        await harness.settle()

        await model.reloadArchive()
        #expect(model.archivePanel.entries.map(\.title) == ["Wiki", "Release checklist", "Old report"])
        #expect(model.archivePanel.entries.map(\.reason) == [.clear, .manual, .manual])
        #expect(model.archivePanel.entries.allSatisfy { $0.spaceId == work.id && $0.browser == .chrome })
        #expect(model.archivePanel.totalCount == 3)
    }

    @Test("Requirement 7: the archive can be searched and filtered by Space, newest first")
    func searchAndFilter() async throws {
        let (harness, work, _) = try await work()
        let model = harness.model
        let home = try model.createSpace(name: "Home", homeBrowser: .safari)
        let now = harness.clock.now
        func entry(_ title: String, _ url: String, _ space: Space?, minutesAgo: Double) -> ArchiveEntry {
            ArchiveEntry(title: title, url: url, spaceId: space?.id, spaceName: space?.name, browser: space?.homeBrowser,
                         closedAt: now.addingTimeInterval(-minutesAgo * 60), reason: .auto)
        }
        try await harness.archiveStore.add([
            entry("Q3 budget", "https://docs.example.com/q3-budget", work, minutesAgo: 30),
            entry("Budget for the holiday", "https://notes.example.net/holiday", home, minutesAgo: 10),
            entry("Sourdough starter", "https://recipes.example.net/starter", home, minutesAgo: 20),
            entry("An article", "https://news.example.com/article", nil, minutesAgo: 5),
        ])

        await model.reloadArchive()
        #expect(model.archivePanel.entries.map(\.title) == ["An article", "Budget for the holiday", "Sourdough starter", "Q3 budget"])
        #expect(model.archivePanel.totalCount == 4)
        // Largest first.
        #expect(model.archivePanel.facets.first?.spaceName == "Home")
        #expect(model.archivePanel.facets.map(\.count) == [2, 1, 1])
        #expect(Set(model.archivePanel.facets.map(\.spaceId)) == [home.id, work.id, nil])

        await model.setArchiveSearch(text: "budget")
        #expect(model.archivePanel.entries.map(\.title) == ["Budget for the holiday", "Q3 budget"])
        #expect(model.archivePanel.matchCount == 2)
        #expect(model.archivePanel.totalCount == 4)

        await model.setArchiveSearch(space: .space(work.id))
        #expect(model.archivePanel.entries.map(\.title) == ["Q3 budget"])
        #expect(model.archivePanel.text == "budget")

        await model.setArchiveSearch(text: "", space: .space(home.id))
        #expect(model.archivePanel.entries.map(\.title) == ["Budget for the holiday", "Sourdough starter"])
        await model.setArchiveSearch(space: .noSpace)
        #expect(model.archivePanel.entries.map(\.title) == ["An article"])

        // The same search, directly.
        let direct = try await model.searchArchive(ArchiveQuery(text: "example.net", space: .space(home.id), limit: 1))
        #expect(direct.map(\.title) == ["Budget for the holiday"])

        // The panel follows the archive while it is showing.
        await model.setArchiveSearch(text: "", space: .all)
        try await model.perform(CommandCatalog.ID.archiveOpen)
        #expect(model.panel == .archive)
        harness.clock.advance(12 * Self.hour)
        await model.runAutoArchive()
        #expect(await eventually { model.archivePanel.entries.count == 6 })
        #expect(model.archivePanel.entries.first?.reason == .auto)
    }

    @Test("Requirement 7: the list is fetched a page at a time")
    func paging() async throws {
        let harness = try Harness(sqliteArchive: true)
        try await harness.archiveStore.add(ArchiveStoreTests.manyEntries(450))
        let model = harness.model
        await model.reloadArchive()
        #expect(model.archivePanel.entries.count == 200)
        #expect(model.archivePanel.matchCount == 450)
        #expect(model.archivePanel.hasMore)
        await model.loadMoreArchive()
        #expect(model.archivePanel.entries.count == 400)
        await model.loadMoreArchive()
        #expect(model.archivePanel.entries.count == 450)
        #expect(!model.archivePanel.hasMore)
        let times = model.archivePanel.entries.map(\.closedAt)
        #expect(times == times.sorted(by: >))
    }

    @Test("Requirement 7: entries are kept for 30 days by default; the user can choose longer, or forever")
    func retention() async throws {
        let harness = try Harness(sqliteArchive: true)
        let model = harness.model
        let now = harness.clock.now
        func entry(_ title: String, daysAgo: Double) -> ArchiveEntry {
            ArchiveEntry(title: title, url: "https://example.com/\(Int(daysAgo))", spaceId: nil, spaceName: nil, browser: .chrome,
                         closedAt: now.addingTimeInterval(-daysAgo * 86_400), reason: .auto)
        }
        let entries = [entry("Yesterday", daysAgo: 1), entry("Four weeks", daysAgo: 29), entry("Five weeks", daysAgo: 35),
                       entry("Three months", daysAgo: 95), entry("Two years", daysAgo: 730)]
        try await harness.archiveStore.add(entries)
        #expect(model.settings.archiveRetention == .days(30))

        // Longer.
        try model.setArchiveRetention(.days(90))
        #expect(await model.purgeExpiredArchive() == 2)
        #expect(await harness.entries().map(\.title) == ["Yesterday", "Four weeks", "Five weeks"])

        // Forever: nothing goes, however old.
        try await harness.archiveStore.add(entries)
        try model.setArchiveRetention(.forever)
        #expect(model.settings.archiveRetention == .forever)
        #expect(await model.purgeExpiredArchive() == 0)
        #expect(await harness.entries().count == 5)

        // Back to the default, which starting Lifeboat applies by itself.
        try model.resetSetting(.archiveRetentionDays)
        #expect(model.settings.archiveRetention == .days(30))
        await model.start()
        #expect(await harness.entries().map(\.title) == ["Yesterday", "Four weeks"])

        // Shorter than 30 days is not offered: it is raised to 30.
        try model.setArchiveRetention(.days(7))
        #expect(model.settings.archiveRetention == .days(30))
        #expect(await model.purgeExpiredArchive() == 0)

        // The background check applies it as time passes.
        harness.clock.advance(2 * 86_400)
        await model.runHousekeeping()
        #expect(await harness.entries().map(\.title) == ["Yesterday"])
    }

    @Test("Requirement 8: restoring is subject to routing rules")
    func restoreFollowsRoutingRules() async throws {
        let (harness, work, window) = try await work()
        let model = harness.model
        let home = try model.createSpace(name: "Home", homeBrowser: .safari)
        let homeWindow = harness.safari.simOpenWindow(tabs: [("Recipes", "https://recipes.example.net/")])
        await harness.settle()
        try await model.closeTab(window.tabs[0].ref)
        try await model.closeTab(window.tabs[1].ref)
        await harness.settle()
        let entries = await harness.entries()
        let report = try unwrap(entries.first { $0.title == "Old report" })
        let checklist = try unwrap(entries.first { $0.title == "Release checklist" })

        // A rule now sends docs.example.com to Home.
        let rule = try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "docs.example.com", destination: .space(home.id)))
        let ruled = try await model.restoreArchiveEntry(report.id)
        await harness.settle()
        #expect(ruled.decision.ruleID == rule.id)
        #expect(ruled.place == .space(home.id))
        #expect(ruled.tab?.window == homeWindow.ref)
        #expect(urls(harness.safari).contains(report.url))
        #expect(!urls(harness.chrome).contains(report.url))

        // No rule matches the other page, so it goes back to its own Space, not to the fallback.
        #expect(model.routingFallback == .miniWindow)
        let plain = try await model.restoreArchiveEntry(checklist.id)
        await harness.settle()
        #expect(plain.place == .space(work.id))
        #expect(plain.tab?.window == window.ref)
        #expect(model.miniWindows.isEmpty)
        #expect(await harness.entries().isEmpty)
    }

    @Test("Requirement 8: a page whose Space is gone, or that had none, is restored in the active Space unless a rule sends it elsewhere")
    func restoreWithoutASpace() async throws {
        let (harness, work, _) = try await work()
        let model = harness.model
        let now = harness.clock.now
        let orphan = ArchiveEntry(title: "From a deleted Space", url: "https://gone.example.com/", spaceId: "no-such-space",
                                  spaceName: "Side project", browser: .chrome, closedAt: now, reason: .spaceDeleted)
        let article = ArchiveEntry(title: "An article", url: "https://news.example.com/article", spaceId: nil, spaceName: nil,
                                   browser: .chrome, closedAt: now, reason: .miniWindow)
        try await harness.archiveStore.add([orphan, article])

        // shared/schema/README.md, routing rule 8: the fallback (here the mini window) is not used for a restore.
        #expect(model.routingFallback == .miniWindow)
        let first = try await model.restoreArchiveEntry(article.id)
        await harness.settle()
        #expect(first.place == .space(work.id))
        #expect(model.miniWindows.isEmpty)
        #expect(model.session.openTabs(in: work.id).contains { $0.url == article.url })

        // A rule that matches still decides.
        _ = try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "gone.example.com", destination: .miniWindow))
        let second = try await model.restoreArchiveEntry(orphan.id)
        await harness.settle()
        #expect(second.place == .miniWindow)
        #expect(model.miniWindows.map(\.url) == [orphan.url])
    }

    @Test("Requirement 9: clearing the archive asks for confirmation")
    func clearAsksForConfirmation() async throws {
        let (harness, _, window) = try await work()
        let model = harness.model
        try await model.closeTab(window.tabs[0].ref)
        try await model.closeTab(window.tabs[1].ref)
        await harness.settle()
        #expect(await harness.entries().count == 2)

        // Asking removes nothing.
        let request = try await model.requestClearArchive()
        #expect(request.count == 2)
        #expect(request.message == "Remove 2 archived pages from the archive? They can no longer be searched or restored.")
        #expect(request.confirmTitle == "Clear Archive")
        #expect(model.archiveClearRequest == request)
        #expect(await harness.entries().count == 2)

        // Saying no removes nothing.
        model.cancelClearArchive()
        #expect(model.archiveClearRequest == nil)
        await #expect(throws: LifeboatError.confirmationExpired) { try await model.confirmClearArchive(request) }
        #expect(await harness.entries().count == 2)

        // A dialog left over from an earlier question cannot clear the archive.
        let stale = try await model.requestClearArchive()
        let current = try await model.requestClearArchive()
        await #expect(throws: LifeboatError.confirmationExpired) { try await model.confirmClearArchive(stale) }
        #expect(await harness.entries().count == 2)

        // Saying yes clears it, and Undo brings it back.
        #expect(try await model.confirmClearArchive(current) == 2)
        #expect(await harness.entries().isEmpty)
        #expect(model.archiveClearRequest == nil)
        #expect(model.undoOffer?.title == "Clear the archive")
        try await model.undo()
        #expect(Set(await harness.entries().map(\.title)) == ["Old report", "Release checklist"])

        // The command only asks, too.
        try await model.perform(CommandCatalog.ID.archiveClear)
        #expect(model.archiveClearRequest?.count == 2)
        #expect(model.panel == .archive)
        #expect(await harness.entries().count == 2)
    }

    @Test("One entry can be removed from the archive, and that can be undone")
    func removeOneEntry() async throws {
        let (harness, _, window) = try await work()
        let model = harness.model
        try await model.closeTab(window.tabs[0].ref)
        await harness.settle()
        let entry = try unwrap(await harness.entries().first)
        try await model.removeArchiveEntry(entry.id)
        #expect(await harness.entries().isEmpty)
        #expect(model.undoOffer?.title == "Remove “Old report” from the archive")
        try await model.undo()
        #expect(await harness.entries() == [entry])
        await #expect(throws: LifeboatError.archiveEntryNotFound) { try await model.removeArchiveEntry("no-such-entry") }
    }

    @Test("With auto-archive switched off the check does nothing, and tabs closed by hand are still kept")
    func switchedOff() async throws {
        let (harness, _, window) = try await work()
        let model = harness.model
        try model.setModule(.autoArchive, enabled: false)
        harness.clock.advance(100 * Self.hour)
        #expect(model.tabsDueForArchive.isEmpty)
        #expect(model.nextAutoArchiveDate == nil)
        #expect(await model.runAutoArchive().isEmpty)
        await model.runHousekeeping()
        #expect(urls(harness.chrome).count == 3)
        // Constitution principle 8 holds whatever is switched off.
        harness.chrome.simCloseTab(window.tabs[0].ref)
        await harness.settle()
        #expect(await harness.entries().map(\.title) == ["Old report"])
    }

    @Test("The background check runs by itself and archives what has become due")
    func scheduler() async throws {
        let (harness, _, _) = try await work()
        let model = harness.model
        #expect(!model.isHousekeepingRunning)
        model.startHousekeeping(every: 0.01)
        #expect(model.isHousekeepingRunning)
        // Rounds pass and nothing is due.
        try await Task.sleep(for: .milliseconds(60))
        #expect(urls(harness.chrome).count == 3)
        // Time moves on; the next round finds the tabs.
        harness.clock.advance(12 * Self.hour)
        #expect(await eventually { harness.chrome.state.allTabs.count == 1 })
        #expect(await eventually { harness.model.session.allTabs.count == 1 })
        #expect(Set(await harness.entries().map(\.title)) == ["Old report", "Release checklist"])
        model.stopHousekeeping()
        #expect(!model.isHousekeepingRunning)

        // Starting Lifeboat starts the check when the environment asks for one.
        var environment = model.environment
        environment.housekeepingInterval = 30
        model.environment = environment
        await model.start()
        #expect(model.isHousekeepingRunning)
        await model.shutDown()
        #expect(!model.isHousekeepingRunning)
    }

    @Test("Without being given an archive, Lifeboat keeps it in archive.sqlite beside its data")
    func defaultArchiveIsSQLite() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = ArchiveEntry(title: "Kept", url: "https://example.com/kept", spaceId: nil, spaceName: nil, browser: .chrome,
                                 closedAt: Date(timeIntervalSince1970: 1_800_000_000), reason: .manual)
        do {
            let model = try LifeboatModel(directory: directory, drivers: [FakeBrowserDriver.chrome()],
                                          environment: LifeboatEnvironment(pairingSocket: .disabled, housekeepingInterval: nil))
            #expect(model.archiveStore is SQLiteArchive)
            try await model.archive.add([entry])
            await model.shutDown()
        }
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("archive.sqlite").path))
        let again = try LifeboatModel(directory: directory, drivers: [FakeBrowserDriver.chrome()],
                                      environment: LifeboatEnvironment(pairingSocket: .disabled, housekeepingInterval: nil))
        #expect(try await again.searchArchive(ArchiveQuery(text: "kept")) == [entry])
        await again.shutDown()
    }
}

/// The rule for what is due, on its own.
@Suite("Auto-archive planner")
struct AutoArchivePlannerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func tab(_ id: String, space: SpaceID? = "work", hoursAgo: Double, item: ItemID? = nil, active: Bool = false, mini: Bool = false,
             confirmed: Bool = true, url: String = "https://example.com/") -> LiveTab {
        LiveTab(ref: TabRef(browser: .chrome, windowID: "w1", id: id), spaceId: space, itemId: item, title: id, url: url,
                isActive: active, lastViewed: now.addingTimeInterval(-hoursAgo * 3600), firstSeen: now.addingTimeInterval(-90_000),
                isInMiniWindow: mini, isConfirmed: confirmed)
    }

    @Test("A tab is due once it has gone unviewed for its Space's period, to the second")
    func due() {
        let periods: [SpaceID: ArchivePeriod] = ["work": .hours12, "home": .days7, "keep": .never]
        let tabs = [
            tab("just under", hoursAgo: 11.999), tab("exactly", hoursAgo: 12), tab("long ago", hoursAgo: 500),
            tab("home recent", space: "home", hoursAgo: 100), tab("home old", space: "home", hoursAgo: 168),
            tab("kept", space: "keep", hoursAgo: 10_000),
        ]
        #expect(AutoArchivePlanner.dueTabs(tabs, periods: periods, now: now).map(\.title) == ["long ago", "home old", "exactly"])
        #expect(AutoArchivePlanner.nextDueDate(tabs, periods: periods) == now.addingTimeInterval(-488 * 3600))
        #expect(AutoArchivePlanner.dueDate(of: tabs[0], periods: periods) == now.addingTimeInterval(0.001 * 3600))
        #expect(AutoArchivePlanner.dueDate(of: tabs[5], periods: periods) == nil)
    }

    @Test("Never due: favorites and pinned items, the showing tab, mini windows, tabs without a Space, and pages that cannot be reopened")
    func neverDue() {
        let periods: [SpaceID: ArchivePeriod] = ["work": .hours12]
        let tabs = [
            tab("pinned", hoursAgo: 99, item: "item-1"), tab("showing", hoursAgo: 99, active: true),
            tab("mini", space: nil, hoursAgo: 99, mini: true), tab("no space", space: nil, hoursAgo: 99),
            tab("unknown space", space: "gone", hoursAgo: 99), tab("not yet seen", hoursAgo: 99, confirmed: false),
            tab("settings page", hoursAgo: 99, url: "chrome://settings"), tab("plain", hoursAgo: 99),
        ]
        #expect(AutoArchivePlanner.dueTabs(tabs, periods: periods, now: now).map(\.title) == ["plain"])
        #expect(tabs.filter(AutoArchivePlanner.isEligible).map(\.title) == ["unknown space", "plain"])
    }
}
