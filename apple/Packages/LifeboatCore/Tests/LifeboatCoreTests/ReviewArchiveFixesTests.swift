import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Fixes from the review of the archive paths: no tab Lifeboat closes is lost (constitution
/// principle 8), whatever its address and whatever is switched off.
@MainActor
@Suite("Review fixes: archive")
struct ReviewArchiveFixesTests {
    static let pdf = "file:///Users/someone/Documents/report.pdf"
    static let settingsPage = "chrome://settings/"

    /// Work on Chrome: Board (showing), a local PDF, Chrome's settings page, a blank new tab and a wiki page.
    func work() async throws -> (harness: Harness, work: Space, window: WindowSnapshot) {
        let harness = try Harness(sqliteArchive: true)
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        try await harness.connectBoth()
        let window = harness.chrome.simOpenWindow(tabs: [
            ("Board", "https://board.example.com/"),
            ("report.pdf", Self.pdf),
            ("Settings", Self.settingsPage),
            ("New Tab", "chrome://newtab/"),
            ("Wiki", "https://wiki.example.org/"),
        ], active: 0)
        await harness.settle()
        return (harness, work, window)
    }

    func urls(_ driver: FakeBrowserDriver) -> [String] { driver.state.allTabs.map(\.url) }

    /// Lets the undo offer run out, so only the archive can bring a page back.
    func expireUndo(_ harness: Harness) {
        harness.clock.advance(3600)
        harness.store.undoStack.prune(now: harness.clock.now)
    }

    // MARK: Finding 1: tabs that are not web addresses

    @Test("Clear writes an archive entry for a local file and a browser page, never for a blank new tab")
    func clearArchivesNonWebTabs() async throws {
        let (harness, work, _) = try await work()
        let model = harness.model
        #expect(try await model.clearOpenTabs() == 4)
        await harness.settle()
        expireUndo(harness)
        #expect(urls(harness.chrome) == ["https://board.example.com/"])
        let entries = await harness.entries()
        #expect(Set(entries.map(\.url)) == [Self.pdf, Self.settingsPage, "https://wiki.example.org/"])
        #expect(entries.allSatisfy { $0.reason == .clear && $0.spaceId == work.id && $0.browser == .chrome })

        // The archive lists and finds them like any other page.
        await model.reloadArchive()
        #expect(model.archivePanel.totalCount == 3)
        await model.setArchiveSearch(text: "report.pdf")
        #expect(model.archivePanel.entries.map(\.url) == [Self.pdf])

        // And restoring one hands it back to its browser, in its Space.
        let pdf = try unwrap(entries.first { $0.url == Self.pdf })
        let outcome = try await model.restoreArchiveEntry(pdf.id)
        await harness.settle()
        #expect(outcome.place == .space(work.id))
        #expect(urls(harness.chrome).contains(Self.pdf))
        #expect(model.session.openTabs(in: work.id).contains { $0.url == Self.pdf })
        #expect(!(await harness.entries()).contains { $0.id == pdf.id })
    }

    @Test("Deleting a Space writes an archive entry for its local file and browser page")
    func deleteSpaceArchivesNonWebTabs() async throws {
        let (harness, work, _) = try await work()
        _ = try harness.model.createSpace(name: "Home", homeBrowser: .safari)
        try await harness.model.deleteSpace(work.id)
        await harness.settle()
        expireUndo(harness)
        let entries = await harness.entries()
        #expect(Set(entries.map(\.url)) == ["https://board.example.com/", Self.pdf, Self.settingsPage, "https://wiki.example.org/"])
        #expect(entries.allSatisfy { $0.reason == .spaceDeleted && $0.spaceName == "Work" })
    }

    @Test("Closing several tabs at once writes an archive entry for a local file and a browser page")
    func multiCloseArchivesNonWebTabs() async throws {
        let (harness, _, window) = try await work()
        #expect(try await harness.model.closeTabs([window.tabs[1].ref, window.tabs[2].ref, window.tabs[3].ref]) == 3)
        await harness.settle()
        expireUndo(harness)
        let entries = await harness.entries()
        #expect(Set(entries.map(\.url)) == [Self.pdf, Self.settingsPage])
        #expect(entries.allSatisfy { $0.reason == .manual })
    }

    @Test("A non-web entry whose browser cannot open it stays in the archive and says why")
    func nonWebRestoreFailureKeepsTheEntry() async throws {
        let (harness, _, window) = try await work()
        let model = harness.model
        try await model.closeTab(window.tabs[2].ref)
        await harness.settle()
        let entry = try unwrap(await harness.entries().first)
        #expect(entry.url == Self.settingsPage)
        harness.chrome.simFail(.open, with: .failed("refused"))
        await #expect(throws: LifeboatError.invalidAddress(Self.settingsPage)) { try await model.restoreArchiveEntry(entry.id) }
        #expect(await harness.entries().map(\.id) == [entry.id])
        harness.chrome.simFail(.open, with: nil)
        _ = try await model.restoreArchiveEntry(entry.id)
        await harness.settle()
        #expect(urls(harness.chrome).contains(Self.settingsPage))
        #expect(await harness.entries().isEmpty)
    }

    @Test("The automatic check still keeps to web addresses")
    func autoArchiveKeepsToWebAddresses() async throws {
        let (harness, _, _) = try await work()
        harness.clock.advance(13 * 3600)
        let closed = await harness.model.runAutoArchive()
        #expect(closed.map(\.tab.url) == ["https://wiki.example.org/"])
        #expect(urls(harness.chrome).contains(Self.pdf))
    }

    @Test("Blank and new-tab pages hold nothing to lose; everything else is archivable")
    func blankPages() {
        for blank in ["", "  ", "about:blank", "about:newtab", "chrome://newtab/", "edge://newtab/", "brave://newtab",
                      "vivaldi://newtab/", "chrome://new-tab-page/", "favorites://", "opera://startpage/"] {
            #expect(AddressNormalizer.isBlankPage(blank), "\(blank)")
            #expect(!AddressNormalizer.isArchivable(blank), "\(blank)")
        }
        for page in [Self.pdf, Self.settingsPage, "https://example.com/", "about:config", "chrome://newtab/extra", "mailto:a@example.com"] {
            #expect(AddressNormalizer.isArchivable(page), "\(page)")
        }
    }

    // MARK: Finding 2: the archive with auto-archive switched off

    @Test("With auto-archive switched off, a cleared tab can still be restored, directly and from the command bar")
    func restoreWithAutoArchiveOff() async throws {
        let (harness, work, window) = try await work()
        let model = harness.model
        try model.setModule(.autoArchive, enabled: false)
        try await model.closeTabs([window.tabs[1].ref, window.tabs[2].ref, window.tabs[3].ref])
        await harness.settle()
        #expect(try await model.clearOpenTabs() == 1)
        await harness.settle()
        expireUndo(harness)
        let wiki = try unwrap(await harness.entries().first { $0.url == "https://wiki.example.org/" })

        // Directly.
        let outcome = try await model.restoreArchiveEntry(wiki.id)
        await harness.settle()
        #expect(outcome.place == .space(work.id))
        #expect(model.session.openTabs(in: work.id).contains { $0.url == wiki.url })

        // Cleared again (Board in front), then restored from the command bar's archive row.
        harness.chrome.simActivateTab(window.tabs[0].ref)
        await harness.settle()
        #expect(try await model.clearOpenTabs() == 1)
        await harness.settle()
        let again = try unwrap(await harness.entries().first { $0.url == "https://wiki.example.org/" })
        await model.openCommandBar()
        model.setCommandBarQuery("wiki")
        let row = try unwrap(model.commandBar.results.first { $0.target == .archiveEntry(again.id) })
        try await model.performCommandBarResult(row)
        await harness.settle()
        #expect(model.session.openTabs(in: work.id).contains { $0.url == wiki.url })
        #expect(!(await harness.entries()).contains { $0.url == wiki.url })

        // The archive's own commands are offered and run.
        #expect(model.canPerform(CommandCatalog.ID.archiveOpen))
        try await model.perform(CommandCatalog.ID.archiveOpen)
        #expect(model.panel == .archive)
        try await model.perform(CommandCatalog.ID.archiveClear)
        #expect(model.archiveClearRequest != nil)
        // The automatic check alone stays off.
        #expect(!model.canPerform(CommandCatalog.ID.archiveRunCheck))
    }

    // MARK: Finding 9: a page whose Space is gone

    @Test("A web page whose Space is gone, or that had none, is restored in the active Space, not by the fallback")
    func orphanRestoreGoesToTheActiveSpace() async throws {
        let (harness, work, _) = try await work()
        let model = harness.model
        #expect(model.routingFallback == .miniWindow)
        let orphan = ArchiveEntry(title: "Gone", url: "https://gone.example.com/", spaceId: "no-such-space", spaceName: "Side",
                                  browser: .chrome, closedAt: harness.clock.now, reason: .spaceDeleted)
        try await harness.archiveStore.add([orphan])
        let outcome = try await model.restoreArchiveEntry(orphan.id)
        await harness.settle()
        #expect(outcome.place == .space(work.id))
        #expect(model.miniWindows.isEmpty)
    }

    // MARK: Finding 12: an item's tab that moved away from the item's address

    @Test("Closing a pinned tab that moved to a deeper page archives that page")
    func closingAMovedPinArchivesIt() async throws {
        let (harness, _, window) = try await work()
        let model = harness.model
        let tab = try unwrap(harness.chrome.simOpenTab(in: window.ref, title: "News", url: "https://news.example.com/"))
        await harness.settle()
        let pin = try model.pinTab(tab)
        harness.chrome.simNavigate(tab, title: "Deep article", url: "https://news.example.com/2026/12/deep-article")
        await harness.settle()
        try await model.closeTab(tab)
        await harness.settle()
        expireUndo(harness)
        #expect(await harness.entries().map(\.url) == ["https://news.example.com/2026/12/deep-article"])
        #expect(model.document.item(pin.id) != nil)

        // A pin still at its own address is closed without an entry: the pin brings it back.
        try await model.activateItem(pin.id)
        await harness.settle()
        let back = try unwrap(model.session.tab(linkedTo: pin.id))
        try await model.closeTab(back.ref)
        await harness.settle()
        #expect(await harness.entries().count == 1)
    }

    @Test("Deleting a Space archives a favorite's tab that moved away; one still at its address stays out")
    func deletingASpaceArchivesAMovedFavorite() async throws {
        let (harness, work, window) = try await work()
        let model = harness.model
        _ = try model.createSpace(name: "Home", homeBrowser: .safari)
        let moved = try unwrap(harness.chrome.simOpenTab(in: window.ref, title: "Mail", url: "https://mail.example.com/"))
        let resting = try unwrap(harness.chrome.simOpenTab(in: window.ref, title: "Calendar", url: "https://calendar.example.com/"))
        await harness.settle()
        _ = try model.addFavorite(fromTab: moved)
        _ = try model.addFavorite(fromTab: resting)
        harness.chrome.simNavigate(moved, title: "Thread 42", url: "https://mail.example.com/thread/42")
        await harness.settle()
        try await model.deleteSpace(work.id)
        await harness.settle()
        expireUndo(harness)
        let urls = Set(await harness.entries().map(\.url))
        #expect(urls.contains("https://mail.example.com/thread/42"))
        #expect(!urls.contains("https://calendar.example.com/"))
        #expect(harness.chrome.state.allTabs.isEmpty)
    }

    @Test("Closing several tabs archives a pinned tab that moved away; one still at its address stays out")
    func multiCloseArchivesAMovedPin() async throws {
        let (harness, _, window) = try await work()
        let model = harness.model
        let moved = try unwrap(harness.chrome.simOpenTab(in: window.ref, title: "Docs", url: "https://docs.example.com/"))
        let resting = try unwrap(harness.chrome.simOpenTab(in: window.ref, title: "Tracker", url: "https://tracker.example.com/"))
        await harness.settle()
        _ = try model.pinTab(moved)
        _ = try model.pinTab(resting)
        harness.chrome.simNavigate(moved, title: "Q3 plan", url: "https://docs.example.com/q3-plan")
        await harness.settle()
        #expect(try await model.closeTabs([moved, resting]) == 2)
        await harness.settle()
        #expect(await harness.entries().map(\.url) == ["https://docs.example.com/q3-plan"])
        // Undo reopens both and takes the entry back out, as for loose tabs.
        try await model.undo()
        await harness.settle()
        #expect(await harness.entries().isEmpty)
        #expect(Set(harness.chrome.state.allTabs.map(\.url)).isSuperset(of: ["https://docs.example.com/q3-plan", "https://tracker.example.com/"]))
    }

    @Test("Closing by hand, in the browser, a pinned tab that moved away archives that page")
    func handClosedMovedPinIsArchived() async throws {
        let (harness, _, window) = try await work()
        let model = harness.model
        let tab = try unwrap(harness.chrome.simOpenTab(in: window.ref, title: "News", url: "https://news.example.com/"))
        await harness.settle()
        _ = try model.pinTab(tab)
        harness.chrome.simNavigate(tab, title: "Deep article", url: "https://news.example.com/deep")
        await harness.settle()
        harness.chrome.simCloseTab(tab)
        await harness.settle()
        #expect(await harness.entries().map(\.url) == ["https://news.example.com/deep"])
        #expect(await harness.entries().first?.reason == .manual)
    }
}

/// A browser that only says what it shows when asked: no events at all. A key pressed before a
/// polling driver's next look must still act on what the browser shows now.
final class SilentDriver: BrowserDriver, @unchecked Sendable {
    private let base: FakeBrowserDriver

    init(_ base: FakeBrowserDriver) { self.base = base }

    var descriptor: BrowserDescriptor { base.descriptor }
    func isInstalled() async -> Bool { await base.isInstalled() }
    func isRunning() async -> Bool { await base.isRunning() }
    func accessStatus() async -> AccessStatus { await base.accessStatus() }
    func requestAccess() async -> AccessStatus { await base.requestAccess() }
    func profiles() async -> [BrowserProfile] { await base.profiles() }
    func snapshot() async throws -> BrowserSnapshot { try await base.snapshot() }
    func launch() async throws { try await base.launch() }
    func open(_ request: OpenRequest) async throws -> OpenResult { try await base.open(request) }
    func focus(tab: TabRef) async throws { try await base.focus(tab: tab) }
    func focus(window: WindowRef) async throws { try await base.focus(window: window) }
    func close(tab: TabRef) async throws { try await base.close(tab: tab) }
    func close(window: WindowRef) async throws { try await base.close(window: window) }
    func navigate(tab: TabRef, to url: URL) async throws { try await base.navigate(tab: tab, to: url) }
    func setFrame(_ frame: WindowFrame, of window: WindowRef) async throws { try await base.setFrame(frame, of: window) }
    func events() -> AsyncStream<BrowserEvent> { AsyncStream { _ in } }
}

@MainActor
@Suite("Review fixes: quick keys")
struct ReviewQuickKeyFixesTests {
    @Test("The copy keys copy the page the browser shows now, even before a polling driver has looked again")
    func copyKeysLookFirst() async throws {
        let harness = try Harness()
        _ = try harness.model.createSpace(name: "Home", homeBrowser: .safari)
        try await harness.connectBoth()
        let model = harness.model
        let window = harness.safari.simOpenWindow(tabs: [("Recipes", "https://recipes.example.net/"),
                                                         ("Trains", "https://trains.example.org/")], active: 0)
        await harness.settle()
        await model.session.replaceDriver(for: .safari, with: SilentDriver(harness.safari))
        model.noteFrontmostBrowser(.safari)
        #expect(model.currentTab?.title == "Recipes")

        // The user switches tab in Safari; nothing tells Lifeboat.
        harness.safari.simActivateTab(window.tabs[1].ref)
        #expect(model.session.lastSnapshot(of: .safari)?.windows.first?.activeTab?.title == "Recipes")
        #expect(try await model.copyCurrentTabAddress() == "https://trains.example.org/")
        #expect(harness.pasteboard.string == "https://trains.example.org/")

        // Follows a link, and presses the Markdown key through its shortcut.
        harness.safari.simNavigate(window.tabs[1].ref, title: "Coast", url: "https://trains.example.org/coast")
        #expect(await model.handleShortcut(try unwrap(Shortcut("Alt+Shift+Cmd+C"))))
        #expect(harness.pasteboard.string == "[Coast](https://trains.example.org/coast)")
    }
}
