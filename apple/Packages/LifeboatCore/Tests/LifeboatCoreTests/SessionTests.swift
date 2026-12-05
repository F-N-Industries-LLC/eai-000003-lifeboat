import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// The live-tab layer on its own, below the facade.
@MainActor
@Suite("Browser session")
struct SessionTests {
    func ready() async throws -> (harness: Harness, work: Space, home: Space) {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let home = try harness.model.createSpace(name: "Home", homeBrowser: .safari)
        try await harness.connectBoth()
        return (harness, work, home)
    }

    @Test("A window the user opens joins the active Space of its browser, and stays there when the active Space changes")
    func windowsBelongToSpaces() async throws {
        let (harness, work, home) = try await ready()
        let session = harness.session
        let first = harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board")])
        await harness.settle()
        #expect(session.windows[first.ref]?.role == .space(work.id))
        #expect(session.window(for: work) == first.ref)

        // A second Chrome Space gets its own window; the first window stays with Work.
        let side = try harness.model.createSpace(name: "Side project", homeBrowser: .chrome)
        try await harness.model.activateSpace(side.id)
        let second = harness.chrome.simOpenWindow(tabs: [("Notes", "https://notes.example.com/")])
        await harness.settle()
        #expect(session.windows[second.ref]?.role == .space(side.id))
        #expect(session.windows[first.ref]?.role == .space(work.id))
        #expect(session.tabs(in: work.id).map(\.title) == ["Board"])
        #expect(session.tabs(in: side.id).map(\.title) == ["Notes"])
        #expect(session.tabs(in: home.id).isEmpty)

        // The mapping is kept across a restart of Lifeboat while the browser keeps running.
        try await harness.relaunch()
        await harness.settle()
        #expect(harness.session.windows[first.ref]?.role == .space(work.id))
        #expect(harness.session.windows[second.ref]?.role == .space(side.id))
        #expect(harness.session.tabs(in: side.id).map(\.title) == ["Notes"])
    }

    @Test("A tab is linked to its item, the link follows the tab while it navigates, and ends when the tab closes")
    func itemTabLinks() async throws {
        let (harness, work, _) = try await ready()
        let session = harness.session
        let mail = try harness.model.addPinnedItem(url: "https://mail.example.com/", title: "Mail", inSpace: work.id)
        let opened = try await session.open(try unwrap(URL(string: "https://mail.example.com/")), in: work.id, linkedTo: mail.id)
        await harness.settle()
        let ref = try unwrap(opened)
        #expect(session.tab(linkedTo: mail.id)?.ref == ref)
        #expect(session.tab(ref)?.itemId == mail.id)

        harness.chrome.simNavigate(ref, title: "Compose", url: "https://mail.example.com/compose")
        await harness.settle()
        #expect(session.tab(linkedTo: mail.id)?.url == "https://mail.example.com/compose")

        // An item never has two tabs: linking another tab moves the link.
        let other = try unwrap(harness.chrome.simOpenTab(in: ref.window, title: "Other", url: "https://other.example.com/"))
        await harness.settle()
        session.link(other, to: mail.id)
        #expect(session.tab(linkedTo: mail.id)?.ref == other)
        #expect(session.tab(ref)?.itemId == nil)
        #expect(session.allTabs.filter { $0.itemId == mail.id }.count == 1)

        harness.chrome.simCloseTab(other)
        await harness.settle()
        #expect(session.tab(linkedTo: mail.id) == nil)
        // The link is kept across a restart of Lifeboat.
        session.link(ref, to: mail.id)
        try await harness.relaunch()
        await harness.settle()
        #expect(harness.session.tab(linkedTo: mail.id)?.ref == ref)
    }

    @Test("A mini window's tab belongs to no Space, and closing it by hand leaves an archive entry")
    func miniWindows() async throws {
        let (harness, work, _) = try await ready()
        let session = harness.session
        harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board")])
        await harness.settle()
        let frame = WindowFrame(x: 100, y: 100, width: 900, height: 700)
        let result = try await session.openMiniWindow(try unwrap(URL(string: "https://en.wikipedia.org/wiki/Lifeboat")), browser: .chrome, frame: frame)
        await harness.settle()
        let tab = try unwrap(result.tab)
        #expect(session.windows[tab.window]?.role == .miniWindow)
        #expect(session.tab(tab)?.isInMiniWindow == true)
        #expect(session.tab(tab)?.spaceId == nil)
        #expect(session.tabs(in: work.id).map(\.title) == ["Board"])
        #expect(session.window(for: work) != tab.window, "a Space's links never open inside a mini window")

        // Closing it by hand still leaves a way back: an archive entry that belongs to no Space.
        harness.chrome.simCloseTab(tab)
        await harness.settle()
        let entries = await harness.entries()
        #expect(entries.map(\.url) == ["https://en.wikipedia.org/wiki/Lifeboat"])
        #expect(entries.first?.reason == .manual)
        #expect(entries.first?.spaceId == nil)
    }

    @Test("When the browser quits, a mini window's page goes to the archive, because nothing will reopen it")
    func miniWindowWhenTheBrowserQuits() async throws {
        let (harness, work, _) = try await ready()
        harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board")])
        await harness.settle()
        _ = try await harness.session.openMiniWindow(try unwrap(URL(string: "https://en.wikipedia.org/wiki/Raft")), browser: .chrome)
        await harness.settle()
        harness.chrome.simQuit()
        await harness.settle()
        let entries = await harness.entries()
        #expect(entries.map(\.url) == ["https://en.wikipedia.org/wiki/Raft"])
        #expect(entries.first?.reason == .miniWindow)
        // The Space's own tab waits for the browser instead.
        #expect(harness.session.parkedTabs(in: work.id).map(\.url) == ["https://tracker.example.com/board"])
    }

    @Test("A browser that shows no windows for a moment while quitting does not get its tabs filed as closed by hand")
    func lastWindowsGoJustBeforeTheQuit() async throws {
        let (harness, work, _) = try await ready()
        let session = harness.session
        let window = harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board"), ("Docs", "https://docs.example.com/")])
        await harness.settle()
        let pinned = try harness.model.pinTab(window.tabs[0].ref)

        // What a quitting browser can look like from outside: first no windows, then not running.
        await session.handle(.snapshot(BrowserSnapshot(browser: .chrome, isRunning: true, windows: [])))
        #expect(await harness.entries().map(\.url) == ["https://docs.example.com/"], "for a moment it looks closed by hand")
        harness.clock.advance(2)
        await session.handle(.snapshot(.notRunning(.chrome)))

        #expect(await harness.entries().isEmpty)
        // The open tab waits to be reopened; the pinned item's tab is remembered with its item.
        #expect(session.parkedTabs(in: work.id).map(\.url) == ["https://docs.example.com/"])
        let waiting = session.parked.filter { $0.spaceId == work.id }
        #expect(waiting.map(\.url) == ["https://tracker.example.com/board", "https://docs.example.com/"])
        #expect(waiting.first?.itemId == pinned.id)
        #expect(waiting.allSatisfy { $0.reason == .browserQuit })
    }

    @Test("Closing the last window by hand and quitting much later keeps the tabs in the archive")
    func lastWindowClosedByHand() async throws {
        let (harness, work, _) = try await ready()
        let session = harness.session
        harness.chrome.simOpenWindow(tabs: [("Docs", "https://docs.example.com/")])
        await harness.settle()
        await session.handle(.snapshot(BrowserSnapshot(browser: .chrome, isRunning: true, windows: [])))
        harness.clock.advance(60)
        await session.handle(.snapshot(.notRunning(.chrome)))
        #expect(await harness.entries().map(\.url) == ["https://docs.example.com/"])
        #expect(await harness.entries().first?.reason == .manual)
        #expect(session.parkedTabs(in: work.id).isEmpty)
    }

    @Test("Closing through Lifeboat writes the archive first; if that fails nothing is closed")
    func archiveBeforeClose() async throws {
        let (harness, _, _) = try await ready()
        let session = harness.session
        let window = harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board"), ("Docs", "https://docs.example.com/")])
        await harness.settle()
        struct Full: Error {}
        await harness.archive.setFailure(Full())
        await #expect(throws: LifeboatError.self) { _ = try await session.close([window.tabs[1].ref], archiving: .manual) }
        #expect(harness.chrome.state.allTabs.count == 2)
        #expect(!harness.chrome.calls.contains(.closeTab(window.tabs[1].ref)))

        await harness.archive.setFailure(nil)
        let closed = try await session.close([window.tabs[1].ref], archiving: .auto)
        await harness.settle()
        #expect(closed.map { $0.tab.url } == ["https://docs.example.com/"])
        let entries = await harness.entries()
        #expect(entries.map(\.reason) == [.auto])
        // The session knows it closed that tab, so the browser's news of it is not archived twice.
        #expect(entries.count == 1)

        // Reopening puts the tab back in its Space and removes the entry.
        await session.reopen(closed)
        await harness.settle()
        #expect(harness.chrome.state.allTabs.map(\.url).contains("https://docs.example.com/"))
        #expect(await harness.entries().isEmpty)
    }

    @Test("If a hand-closed tab cannot be archived, Lifeboat says so, keeps the entry and delivers it later, even after a restart")
    func archiveFailureIsReported() async throws {
        let (harness, _, _) = try await ready()
        let window = harness.chrome.simOpenWindow(tabs: [
            ("Board", "https://tracker.example.com/board"), ("Docs", "https://docs.example.com/"), ("Wiki", "https://wiki.example.org/"),
        ])
        await harness.settle()
        struct Full: Error {}
        await harness.archive.setFailure(Full())
        harness.chrome.simCloseTab(window.tabs[1].ref)
        await harness.settle()
        #expect(harness.session.lastArchiveError != nil)
        #expect(harness.session.unarchived.map(\.url) == ["https://docs.example.com/"])
        #expect(harness.model.unarchivedTabs == 1)
        #expect(harness.model.lastError == "1 closed tab could not be saved to the archive yet. Lifeboat is keeping it and will try again.")
        #expect(await harness.model.retryArchive() == false)

        // Lifeboat is quit and started again while the archive is still unwritable: the entry is not forgotten.
        try await harness.relaunch()
        await harness.settle()
        #expect(harness.session.unarchived.map(\.url) == ["https://docs.example.com/"])
        #expect(harness.model.unarchivedTabs == 1)

        // Once the archive takes entries again, the next closed tab carries the waiting one along.
        await harness.archive.setFailure(nil)
        harness.chrome.simCloseTab(window.tabs[2].ref)
        await harness.settle()
        #expect(Set(await harness.entries().map(\.url)) == ["https://docs.example.com/", "https://wiki.example.org/"])
        #expect(harness.session.unarchived.isEmpty)
        #expect(harness.model.unarchivedTabs == 0)
        #expect(harness.session.lastArchiveError == nil)
        await harness.store.flush()
        #expect(harness.store.device.preferences[BrowserSession.unarchivedKey] == nil)
    }

    @Test("A browser that is not connected is never touched")
    func notConnectedMeansUntouched() async throws {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        try await harness.connect(.safari)
        harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board")])
        await harness.settle()
        harness.chrome.resetCalls()
        #expect(!harness.session.isConnected(.chrome))
        #expect(harness.session.tabs(in: work.id).isEmpty)
        await #expect(throws: LifeboatError.browserNotConnected(.chrome)) {
            _ = try await harness.session.open(try unwrap(URL(string: "https://example.com/")), in: work.id)
        }
        #expect(!harness.chrome.calls.contains { if case .open = $0 { return true } else { return false } })
        #expect(!harness.chrome.calls.contains(.launch))
    }
}
