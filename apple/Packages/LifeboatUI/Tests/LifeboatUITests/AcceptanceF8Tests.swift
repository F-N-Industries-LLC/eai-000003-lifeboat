import AppKit
import BrowserDriverKit
import LifeboatCore
import Testing
@testable import LifeboatUI

/// F8, auto-archive: every acceptance scenario, with the archive window showing what the user
/// would see, on the pretend browsers and a clock the test moves.
@Suite("F8 acceptance: archive")
@MainActor
struct AcceptanceF8Tests {
    /// A Space set to 12 hours with a pinned item (open), three open tabs, and one of them active.
    private func twelveHourSpace(_ stage: SnapshotStage) async throws -> (space: Space, pinned: ItemID, driver: FakeBrowserDriver) {
        let world = stage.world
        let space = try world.model.createSpace(name: "Research", homeBrowser: .chrome, archivePeriod: .hours12)
        try await world.model.activateSpace(space.id)
        let pinned = try world.model.addPinnedItem(url: "https://papers.example/library", title: "Library", inSpace: space.id)
        try await world.model.activateItem(pinned.id)
        _ = try await world.openTab("Old paper", "https://papers.example/old", in: space.id)
        _ = try await world.openTab("Older paper", "https://papers.example/older", in: space.id)
        _ = try await world.openTab("Reading this now", "https://papers.example/now", in: space.id, activate: true)
        await stage.settle()
        return (space, pinned.id, world.chrome)
    }

    /// Given a Space set to 12 hours and a tab last viewed 12 hours ago, when the archive check
    /// runs, then the tab is closed and appears at the top of the archive.
    @Test("a tab not viewed for the Space's 12 hours is closed by the check and is at the top of the archive")
    func idleTabIsArchived() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            let (space, _, driver) = try await twelveHourSpace(stage)
            #expect(space.archivePeriod == .hours12)

            // Just short of twelve hours: nothing happens.
            world.clock.advance(by: 12 * 3600 - 60)
            await world.model.runHousekeeping()
            await stage.settle()
            #expect(world.openTitles.sorted() == ["Old paper", "Older paper", "Reading this now"])

            // Twelve hours since they were last viewed: the check closes them.
            world.clock.advance(by: 61)
            await world.model.runHousekeeping()
            await stage.settle()
            #expect(world.openTitles == ["Reading this now"])
            let open = driver.state.windows.flatMap(\.tabs).map(\.url)
            #expect(!open.contains("https://papers.example/old"))
            #expect(!open.contains("https://papers.example/older"))

            // The archive window: the closed tabs are at the top, with their Space and why.
            stage.model.showPanel(.archive)
            #expect(await eventually { stage.controller.panels.window?.title == "Archive" })
            await world.model.reloadArchive()
            await stage.settle()
            let top = world.model.archivePanel.entries.prefix(2)
            #expect(Set(top.map(\.title)) == ["Old paper", "Older paper"])
            #expect(top.allSatisfy { $0.reason == .auto && $0.spaceId == space.id && $0.browser == .chrome })
            let window = try #require(stage.controller.panels.window)
            let spoken = spokenText(in: window)
            let first = try #require(spoken.firstIndex { $0.contains("Old paper") || $0.contains("Older paper") })
            // The row's title, then its Space and why it was archived, just below.
            let row = spoken[first..<min(first + 4, spoken.count)].joined(separator: " ")
            #expect(row.contains("Research"), "the row says its Space: \(row)")
            #expect(row.localizedCaseInsensitiveContains("archived"), "the row says why: \(row)")
        }
    }

    /// Given the same Space, when the check runs, then pinned items and the active tab remain open.
    @Test("the check leaves pinned items and the active tab open")
    func pinnedAndActiveStay() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            let (_, pinned, driver) = try await twelveHourSpace(stage)
            world.clock.advance(by: 30 * 3600)
            await world.model.runHousekeeping()
            await stage.settle()

            let open = driver.state.windows.flatMap(\.tabs).map(\.url)
            #expect(open.contains("https://papers.example/library"), "the pinned item's tab is still open")
            #expect(open.contains("https://papers.example/now"), "the active tab is still open")
            #expect(world.pinnedItem(id: pinned)?.isOpen == true)
            #expect(world.model.session.tab(linkedTo: pinned) != nil)
            #expect(world.openTitles == ["Reading this now"])
            #expect(world.openRow("Reading this now")?.isActive == true)
            await world.model.reloadArchive()
            #expect(!world.model.archivePanel.entries.contains { $0.url == "https://papers.example/library" || $0.url == "https://papers.example/now" })
        }
    }

    /// Given an archived page, when the user restores it, then it opens as an open tab in its
    /// original Space.
    @Test("restoring an archived page opens it as an open tab in its original Space")
    func restore() async throws {
        try await withStage { stage in
            let world = stage.world
            let reading = try #require(world.space(named: "Reading"))
            #expect(world.model.activeSpace?.name == "Work")
            stage.model.showPanel(.archive)
            await world.model.reloadArchive()
            await stage.settle()
            let entry = try #require(world.model.archivePanel.entries.first { $0.title == "A short history of the foghorn" })
            #expect(entry.spaceId == reading.id)
            let total = world.model.archivePanel.totalCount
            world.safari.resetCalls()

            // The row's Restore button does this.
            _ = try await world.model.restoreArchiveEntry(entry.id)
            await stage.settle()

            let restored = try #require(world.model.session.openTabs(in: reading.id).first { $0.url == entry.url })
            #expect(restored.itemId == nil, "an ordinary open tab, not a pinned one")
            #expect(restored.ref.browser == .safari, "in its Space's browser")
            #expect(world.safari.calls.contains { if case .open(let request) = $0 { return request.url.absoluteString == entry.url } else { return false } })
            await world.model.reloadArchive()
            #expect(world.model.archivePanel.totalCount == total - 1, "a restored entry leaves the archive")
            #expect(!world.model.archivePanel.entries.contains { $0.id == entry.id })
        }
    }

    // MARK: The archive view's own requirements

    @Test("the archive can be searched and filtered by Space")
    func searchAndFilter() async throws {
        try await withStage { stage in
            let world = stage.world
            stage.model.showPanel(.archive)
            await world.model.reloadArchive()
            #expect(await eventually { stage.controller.panels.window != nil })
            await stage.settle()
            let window = try #require(stage.controller.panels.window)
            #expect(world.model.archivePanel.totalCount == 21)
            #expect(speaks(window, "21 entries"))
            // One chip per Space that has entries, each saying how many.
            #expect(world.model.archivePanel.facets.count == 5)
            let facets = world.model.archivePanel.facets
            for (name, count) in [("Work", 8), ("Reading", 4), ("No Space", 1)] {
                #expect(facets.contains { ($0.spaceName ?? "No Space") == name && $0.count == count }, "no chip for \(name) with \(count)")
                #expect(speaks(window, name), "no chip says “\(name)”")
            }
            #expect(showsLine(window, "All") || speaks(window, "All 21"))
            // The chips keep the sidebar's order of Spaces, with "No Space" last, every time.
            let ordered = SpaceFilterBar.ordered(facets, spaces: world.model.spaces).map { $0.spaceName ?? "No Space" }
            #expect(ordered == ["Work", "Personal", "Side Project", "Reading", "No Space"])
            #expect(SpaceFilterBar.ordered(facets.reversed(), spaces: world.model.spaces).map { $0.spaceName ?? "No Space" } == ordered)

            await world.model.setArchiveSearch(text: "lisbon")
            await stage.settle()
            #expect(world.model.archivePanel.entries.map(\.title) == ["Lisbon: three-day itinerary"])
            #expect(speaks(window, "1 of 21 entries"))
            #expect(!speaks(window, "Q3 budget: draft 2"))

            let work = try #require(world.space(named: "Work"))
            await world.model.setArchiveSearch(text: "", space: .space(work.id))
            await stage.settle()
            #expect(world.model.archivePanel.entries.count == 8)
            #expect(world.model.archivePanel.entries.allSatisfy { $0.spaceId == work.id })
            #expect(speaks(window, "8 of 21 entries"))
            #expect(!speaks(window, "Train to Sintra"))

            // Nothing matches: the view says so instead of showing an empty list.
            await world.model.setArchiveSearch(text: "zebra crossing", space: .all)
            await stage.settle()
            #expect(speaks(window, "No entries match"))
        }
    }

    @Test("clearing the archive asks first: Cancel keeps everything, confirming removes it")
    func clearAsksFirst() async throws {
        try await withStage { stage in
            let world = stage.world
            stage.model.showPanel(.archive)
            await world.model.reloadArchive()
            #expect(await eventually { stage.controller.panels.window != nil })
            let window = try #require(stage.controller.panels.window)

            // "Clear Archive…" only asks.
            let request = try await world.model.requestClearArchive()
            await stage.settle()
            #expect(world.model.archiveClearRequest == request)
            #expect(request.count == 21)
            #expect(world.model.archivePanel.totalCount == 21, "nothing is removed by asking")
            let opening = String(request.message.prefix(40))
            #expect(speaks(window, opening), "the window asks “\(request.message)”")
            #expect(showsLine(window, "Cancel"))
            #expect(speaks(window, request.confirmTitle))

            // Cancel.
            world.model.cancelClearArchive()
            await stage.settle()
            await world.model.reloadArchive()
            #expect(world.model.archiveClearRequest == nil)
            #expect(world.model.archivePanel.totalCount == 21)
            #expect(!speaks(window, opening))

            // Ask again and confirm.
            let again = try await world.model.requestClearArchive()
            _ = try await world.model.confirmClearArchive(again)
            await world.model.reloadArchive()
            await stage.settle()
            #expect(world.model.archivePanel.totalCount == 0)
            #expect(world.model.archiveClearRequest == nil)
            #expect(speaks(window, "The archive is empty"))
        }
    }

    @Test("tabs closed by hand and tabs removed by Clear are in the archive too, and times read naturally")
    func closedAndCleared() async throws {
        try await withStage { stage in
            let world = stage.world
            let row = try #require(world.openRow("Flaky test dashboard"))
            await stage.sidebar.close(.tab(row.source))
            await stage.settle()
            // Nine tabs is more than a handful: Clear names the count first, then acts (X9 item 4).
            #expect(await stage.sidebar.clear() == 0)
            #expect(stage.model.clearRequest?.count == 9)
            let cleared = await stage.sidebar.confirmClear()
            #expect(cleared == 9)
            await world.model.reloadArchive()
            let entries = world.model.archivePanel.entries
            #expect(entries.first { $0.title == "Flaky test dashboard" }?.reason == .manual)
            #expect(entries.filter { $0.reason == .clear }.count >= 9)

            let now = world.clock.now
            #expect(ArchiveText.ago(now.addingTimeInterval(-20), now: now) == "just now")
            #expect(ArchiveText.ago(now.addingTimeInterval(-60), now: now) == "1 minute ago")
            #expect(ArchiveText.ago(now.addingTimeInterval(-3 * 3600), now: now) == "3 hours ago")
            #expect(ArchiveText.ago(now.addingTimeInterval(-30 * 3600), now: now) == "yesterday")
            #expect(ArchiveText.ago(now.addingTimeInterval(-5 * 86_400), now: now) == "5 days ago")
            #expect(ArchiveText.shortAddress("https://www.example.org/tides/") == "example.org/tides")
        }
    }
}
