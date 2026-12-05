import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// F4. Sidebar: the four acceptance scenarios, then the requirements around them.
@MainActor
@Suite("F4 Sidebar: favorites, pinned tabs, folders, open tabs")
struct AcceptanceF4Tests {
    /// One Space on Chrome with a window of three tabs, the first one showing.
    func workWithThreeTabs() async throws -> (harness: Harness, work: Space, window: WindowSnapshot) {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        try await harness.connectBoth()
        let window = harness.chrome.simOpenWindow(tabs: [
            ("Board", "https://tracker.example.com/board"), ("Docs", "https://docs.example.com/"), ("Wiki", "https://wiki.example.org/"),
        ])
        await harness.settle()
        return (harness, work, window)
    }

    func opens(_ driver: FakeBrowserDriver) -> [OpenRequest] {
        driver.calls.compactMap { call in
            if case .open(let request) = call { return request }
            return nil
        }
    }

    @Test("Given a closed pinned item \"Mail\", when it is clicked, then one tab opens at its address in the Space's browser. When it is clicked again from another tab, then the browser switches to that same tab")
    func clickingAPinnedItem() async throws {
        let (harness, work, window) = try await workWithThreeTabs()
        let model = harness.model
        let mail = try model.addPinnedItem(url: "https://mail.example.com/inbox", title: "Mail")
        var row = try unwrap(model.sidebar.pinned.first)
        guard case .item(let closed) = row else { Issue.record("Mail is not an item row"); return }
        #expect(closed.title == "Mail")
        #expect(!closed.isOpen)
        #expect(closed.accessibilityLabel == "Mail, closed")
        harness.chrome.resetCalls()
        harness.safari.resetCalls()

        try await model.activateItem(mail.id)
        await harness.settle()

        // One tab, at the pinned address, in the Space's browser and in the Space's own window.
        #expect(opens(harness.chrome).map(\.url.absoluteString) == ["https://mail.example.com/inbox"])
        #expect(harness.safari.calls.isEmpty)
        let tab = try unwrap(model.session.tab(linkedTo: mail.id))
        #expect(tab.browser == work.homeBrowser)
        #expect(tab.ref.window == window.ref)
        #expect(tab.spaceId == work.id)
        #expect(harness.chrome.state.allTabs.filter { $0.url == "https://mail.example.com/inbox" }.count == 1)
        row = try unwrap(model.sidebar.pinned.first)
        guard case .item(let open) = row else { return }
        #expect(open.isOpen)
        #expect(open.isActive)
        #expect(open.tab == tab.ref)
        // The item's tab is not listed a second time among the open tabs.
        #expect(harness.openTitles == ["Board", "Docs", "Wiki"])

        // The user goes to another tab, then clicks Mail again.
        harness.chrome.simActivateTab(window.tabs[1].ref)
        await harness.settle()
        #expect(model.sidebar.activeTab == window.tabs[1].ref)
        harness.chrome.resetCalls()

        try await model.activateItem(mail.id)
        await harness.settle()

        #expect(harness.chrome.calls == [.focusTab(tab.ref)])
        #expect(harness.chrome.state.window(window.ref)?.activeTab?.ref == tab.ref)
        #expect(harness.chrome.state.allTabs.filter { $0.url == "https://mail.example.com/inbox" }.count == 1)
        #expect(model.session.allTabs.filter { $0.itemId == mail.id }.count == 1)
        #expect(model.sidebar.activeTab == tab.ref)
    }

    @Test("Given an open tab, when it is dragged above the divider, then it is pinned and Clear no longer removes it")
    func pinningProtectsFromClear() async throws {
        let (harness, work, window) = try await workWithThreeTabs()
        let model = harness.model
        let docs = window.tabs[1].ref
        #expect(model.sidebar.canClear)

        let pinned = try model.pinTab(docs)
        #expect(pinned.kind == .pin)
        #expect(pinned.spaceId == work.id)
        #expect(pinned.url == "https://docs.example.com/")
        #expect(harness.pinnedTitles == ["Docs"])
        #expect(harness.openTitles == ["Board", "Wiki"])
        #expect(model.session.tab(docs)?.itemId == pinned.id)

        let cleared = try await model.clearOpenTabs()
        await harness.settle()

        // Wiki went to the archive. Board is the active tab and Docs is pinned, so both are still open.
        #expect(cleared == 1)
        #expect(harness.chrome.state.allTabs.map(\.title) == ["Board", "Docs"])
        #expect(harness.pinnedTitles == ["Docs"])
        #expect(model.session.tab(linkedTo: pinned.id)?.ref == docs)
        #expect(harness.openTitles == ["Board"])
        let entries = await harness.entries()
        #expect(entries.map(\.url) == ["https://wiki.example.org/"])
        #expect(entries.first?.reason == .clear)
        #expect(entries.first?.spaceName == "Work")
        #expect(!model.sidebar.canClear)
    }

    @Test("Given the docked sidebar, when the browser window is moved or resized, then the sidebar stays attached to the same edge")
    func dockedSidebarFollowsTheWindow() async throws {
        let (harness, _, window) = try await workWithThreeTabs()
        let model = harness.model
        #expect(model.dockedSidebarFrame == nil, "a floating sidebar is not tied to any window")
        harness.chrome.simSetFrame(WindowFrame(x: 400, y: 80, width: 1200, height: 800), of: window.ref)
        await harness.settle()

        try model.setSidebarMode(.dockedLeft)
        model.setSidebarWidth(280)
        #expect(model.dockedSidebarFrame == WindowFrame(x: 120, y: 80, width: 280, height: 800))

        // Moved.
        harness.chrome.simSetFrame(WindowFrame(x: 700, y: 140, width: 1200, height: 800), of: window.ref)
        await harness.settle()
        #expect(model.dockedSidebarFrame == WindowFrame(x: 420, y: 140, width: 280, height: 800))
        // Resized.
        harness.chrome.simSetFrame(WindowFrame(x: 700, y: 140, width: 900, height: 600), of: window.ref)
        await harness.settle()
        #expect(model.dockedSidebarFrame == WindowFrame(x: 420, y: 140, width: 280, height: 600))

        // The right edge behaves the same way.
        try model.setSidebarMode(.dockedRight)
        #expect(model.dockedSidebarFrame == WindowFrame(x: 1600, y: 140, width: 280, height: 600))
        harness.chrome.simSetFrame(WindowFrame(x: 100, y: 50, width: 1000, height: 700), of: window.ref)
        await harness.settle()
        #expect(model.dockedSidebarFrame == WindowFrame(x: 1100, y: 50, width: 280, height: 700))

        try model.setSidebarMode(.floating)
        #expect(model.dockedSidebarFrame == nil)
    }

    @Test("Given a pinned item whose tab has navigated to another site, when the user clicks the return control, then the tab loads the pinned address")
    func returningToThePinnedAddress() async throws {
        let (harness, _, window) = try await workWithThreeTabs()
        let model = harness.model
        let board = window.tabs[0].ref
        let pinned = try model.pinTab(board)
        func row() throws -> SidebarItemRow {
            guard case .item(let row) = try unwrap(model.sidebar.pinned.first) else { throw TestFailure.missing("item row") }
            return row
        }
        #expect(try row().drift == .none)
        #expect(try !row().canReturnToPinnedAddress)

        // Another page of the same site: still moved away, but not far.
        harness.chrome.simNavigate(board, title: "Issue 42", url: "https://tracker.example.com/issues/42")
        await harness.settle()
        #expect(try row().drift == .sameSite)
        // Another site altogether.
        harness.chrome.simNavigate(board, title: "Somewhere else", url: "https://elsewhere.example.net/page")
        await harness.settle()
        #expect(try row().drift == .otherSite)
        #expect(try row().canReturnToPinnedAddress)
        #expect(try row().currentTitle == "Somewhere else")
        // The item keeps its address and its own title while the tab is away.
        #expect(try row().title == "Board")
        #expect(model.store.document.item(pinned.id)?.url == "https://tracker.example.com/board")
        harness.chrome.resetCalls()

        try await model.returnToPinnedAddress(pinned.id)
        await harness.settle()

        #expect(harness.chrome.calls == [.navigate(board, try unwrap(URL(string: "https://tracker.example.com/board")))])
        #expect(harness.chrome.state.allTabs.first { $0.ref == board }?.url == "https://tracker.example.com/board")
        #expect(try row().drift == .none)
        #expect(try !row().canReturnToPinnedAddress)
        #expect(try row().tab == board)
    }

    // MARK: Requirements

    @Test("Requirement 1: three zones, with Favorites shared and capped at 12")
    func threeZones() async throws {
        let (harness, _, window) = try await workWithThreeTabs()
        let model = harness.model
        for index in 1...12 { try model.addFavorite(url: "https://f\(index).example.net/", title: "F\(index)") }
        #expect(model.sidebar.favorites.count == 12)
        #expect(throws: LifeboatError.favoritesFull) { try model.addFavorite(url: "https://f13.example.net/") }
        #expect(throws: LifeboatError.favoritesFull) { try model.addFavorite(fromTab: window.tabs[2].ref) }
        #expect(model.sidebar.favorites.count == 12)
        #expect(model.sidebar.overflowFavorites.isEmpty)
        #expect(LifeboatError.favoritesFull.message.contains("12"))

        let folder = try model.createFolder(named: "Reading")
        try model.pinTab(window.tabs[1].ref, inFolder: folder.id)
        #expect(harness.pinnedTitles == ["Reading", "Docs"])
        #expect(harness.openTitles == ["Board", "Wiki"])
        #expect(model.sidebar.spaceID == model.activeSpaceID)
    }

    @Test("Requirement 2: clicking a favorite opens it in the active Space, and it never has two tabs")
    func favoritesOpenOnce() async throws {
        let (harness, work, _) = try await workWithThreeTabs()
        let model = harness.model
        let mail = try model.addFavorite(url: "https://mail.example.com/", title: "Mail")
        try await model.activateItem(mail.id)
        await harness.settle()
        let first = try unwrap(model.session.tab(linkedTo: mail.id))
        #expect(first.spaceId == work.id)
        try await model.activateItem(mail.id)
        try await model.activateItem(mail.id)
        await harness.settle()
        #expect(model.session.tab(linkedTo: mail.id)?.ref == first.ref)
        #expect(harness.chrome.state.allTabs.filter { $0.url == "https://mail.example.com/" }.count == 1)
        #expect(model.sidebar.favorites.first?.isOpen == true)
    }

    @Test("Requirement 2: a tab that vanished a moment ago is opened again rather than reported as an error")
    func clickingAnItemWhoseTabJustWentAway() async throws {
        let (harness, _, _) = try await workWithThreeTabs()
        let model = harness.model
        let mail = try model.addPinnedItem(url: "https://mail.example.com/", title: "Mail")
        try await model.activateItem(mail.id)
        await harness.settle()
        let first = try unwrap(model.session.tab(linkedTo: mail.id)).ref
        // The browser lost the tab and Lifeboat has not heard yet.
        harness.chrome.simFail(.focusTab, with: .tabNotFound)
        try await model.activateItem(mail.id)
        harness.chrome.simFail(.focusTab, with: nil)
        await harness.settle()
        let second = try unwrap(model.session.tab(linkedTo: mail.id)).ref
        #expect(second != first)
        #expect(model.session.allTabs.filter { $0.itemId == mail.id }.count == 1)
    }

    @Test("Requirement 4: closing a pinned item's tab keeps the item, shown as closed")
    func closingAPinnedTab() async throws {
        let (harness, _, window) = try await workWithThreeTabs()
        let model = harness.model
        let pinned = try model.pinTab(window.tabs[1].ref)

        // The user closes the tab in the browser.
        harness.chrome.simCloseTab(window.tabs[1].ref)
        await harness.settle()
        #expect(harness.pinnedTitles == ["Docs"])
        guard case .item(let row) = try unwrap(model.sidebar.pinned.first) else { return }
        #expect(!row.isOpen)
        #expect(model.store.document.item(pinned.id) != nil)
        // A pinned item is not lost by closing its tab, so it does not go to the archive.
        #expect(await harness.entries().isEmpty)

        // Closing it from the sidebar does the same.
        try await model.activateItem(pinned.id)
        await harness.settle()
        #expect(model.session.tab(linkedTo: pinned.id) != nil)
        try await model.closeItemTab(pinned.id)
        await harness.settle()
        #expect(model.session.tab(linkedTo: pinned.id) == nil)
        #expect(model.store.document.item(pinned.id) != nil)
        #expect(await harness.entries().isEmpty)
    }

    @Test("A tab the user closes by hand is reported to the archive")
    func handClosedTabsAreArchived() async throws {
        let (harness, work, window) = try await workWithThreeTabs()
        try harness.model.renameTab(window.tabs[2].ref, to: "Team wiki")
        harness.chrome.simCloseTab(window.tabs[2].ref)
        await harness.settle()
        let entries = await harness.entries()
        #expect(entries.count == 1)
        let entry = try unwrap(entries.first)
        #expect(entry.url == "https://wiki.example.org/")
        #expect(entry.title == "Team wiki")
        #expect(entry.reason == .manual)
        #expect(entry.spaceId == work.id)
        #expect(entry.spaceName == "Work")
        #expect(entry.browser == .chrome)
        #expect(entry.closedAt == harness.clock.now)
        #expect(harness.openTitles == ["Board", "Docs"])

        // A new-tab page is not something anyone wants back.
        let blank = try unwrap(harness.chrome.simOpenTab(in: window.ref, title: "New Tab", url: "chrome://newtab/"))
        await harness.settle()
        harness.chrome.simCloseTab(blank)
        await harness.settle()
        #expect(await harness.entries().count == 1)
    }

    @Test("Closing an open tab from the sidebar archives it first, and Undo reopens it")
    func closingFromTheSidebar() async throws {
        let (harness, work, window) = try await workWithThreeTabs()
        let model = harness.model
        try await model.closeTab(window.tabs[2].ref)
        await harness.settle()
        #expect(harness.openTitles == ["Board", "Docs"])
        #expect(await harness.entries().map(\.url) == ["https://wiki.example.org/"])

        try await model.undo()
        await harness.settle()
        #expect(model.session.tabs(in: work.id).map(\.url).contains("https://wiki.example.org/"))
        #expect(await harness.entries().isEmpty)

        // If the browser refuses to close the tab, its archive entry is taken back.
        harness.chrome.simFail(.closeTab, with: .failed("busy"))
        await #expect(throws: LifeboatError.self) { try await model.closeTab(window.tabs[1].ref) }
        harness.chrome.simFail(.closeTab, with: nil)
        #expect(await harness.entries().isEmpty)
        #expect(model.session.tab(window.tabs[1].ref) != nil)
    }

    @Test("Requirement 5: drag to reorder, to unpin, and onto a folder to file")
    func dragAndDrop() async throws {
        let (harness, work, window) = try await workWithThreeTabs()
        let model = harness.model
        let board = try model.pinTab(window.tabs[0].ref)
        let docs = try model.pinTab(window.tabs[1].ref)
        let wiki = try model.pinTab(window.tabs[2].ref)
        #expect(harness.pinnedTitles == ["Board", "Docs", "Wiki"])

        // Reorder: Wiki to the top, then Board between the other two.
        try model.moveItem(wiki.id, to: .pinned(space: work.id, folder: nil), before: board.id)
        #expect(harness.pinnedTitles == ["Wiki", "Board", "Docs"])
        try model.moveItem(wiki.id, to: .pinned(space: work.id, folder: nil), before: nil)
        #expect(harness.pinnedTitles == ["Board", "Docs", "Wiki"])
        try model.moveItem(wiki.id, to: .pinned(space: work.id, folder: nil), before: docs.id)
        #expect(harness.pinnedTitles == ["Board", "Wiki", "Docs"])
        // Dropping a new pin at a chosen place.
        let extra = try model.addPinnedItem(url: "https://extra.example.com/", title: "Extra", before: board.id)
        #expect(harness.pinnedTitles == ["Extra", "Board", "Wiki", "Docs"])
        try model.deleteItem(extra.id)

        // Onto a folder.
        let folder = try model.createFolder(named: "Reference")
        try model.moveItem(docs.id, to: .pinned(space: work.id, folder: folder.id))
        try model.moveItem(wiki.id, to: .pinned(space: work.id, folder: folder.id), before: docs.id)
        #expect(harness.pinnedTitles == ["Board", "Reference", "Wiki", "Docs"])
        #expect(model.store.document.item(docs.id)?.parentId == folder.id)
        // Back out again.
        try model.moveItem(docs.id, to: .pinned(space: work.id, folder: nil), before: board.id)
        #expect(harness.pinnedTitles == ["Docs", "Board", "Reference", "Wiki"])

        // Below the divider: unpinned, and the tab is an ordinary open tab again.
        try model.unpinItem(board.id)
        #expect(harness.pinnedTitles == ["Docs", "Reference", "Wiki"])
        #expect(harness.openTitles == ["Board"])
        #expect(model.session.tab(window.tabs[0].ref)?.itemId == nil)
        #expect(harness.chrome.state.allTabs.count == 3, "unpinning closes nothing")
        try await model.undo()
        #expect(harness.pinnedTitles == ["Docs", "Board", "Reference", "Wiki"])
        #expect(model.session.tab(window.tabs[0].ref)?.itemId == board.id)

        // To Favorites and back.
        try model.moveItem(board.id, to: .favorites)
        #expect(model.sidebar.favorites.map(\.title) == ["Board"])
        #expect(model.store.document.item(board.id)?.spaceId == nil)
        #expect(model.sidebar.favorites.first?.isOpen == true)
        try model.moveItem(board.id, to: .pinned(space: work.id, folder: nil))
        #expect(model.sidebar.favorites.isEmpty)
        #expect(model.store.document.item(board.id)?.kind == .pin)
    }

    @Test("Requirement 6: folders can be created, renamed, nested 3 levels deep and collapsed")
    func folders() async throws {
        let (harness, work, _) = try await workWithThreeTabs()
        let model = harness.model
        let one = try model.createFolder(named: "One")
        let two = try model.createFolder(named: "Two", in: one.id)
        let three = try model.createFolder(named: "Three", in: two.id)
        #expect(throws: LifeboatError.folderTooDeep) { try model.createFolder(named: "Four", in: three.id) }
        #expect(throws: LifeboatError.emptyName) { try model.createFolder(named: "  ") }
        try model.addPinnedItem(url: "https://deep.example.com/", title: "Deep", folder: three.id)
        #expect(harness.pinnedTitles == ["One", "Two", "Three", "Deep"])

        guard case .folder(let top) = try unwrap(model.sidebar.pinned.first) else { Issue.record("no folder row"); return }
        #expect(top.depth == 0)
        #expect(top.itemCount == 1)
        #expect(top.canContainFolders)
        guard case .folder(let middle) = try unwrap(top.children.first), case .folder(let bottom) = try unwrap(middle.children.first) else { return }
        #expect(bottom.depth == 2)
        #expect(!bottom.canContainFolders)
        guard case .item(let deep) = try unwrap(bottom.children.first) else { return }
        #expect(deep.depth == 3)

        // Nesting by dragging respects the same limit, counting what the folder brings along.
        let other = try model.createFolder(named: "Other")
        let inner = try model.createFolder(named: "Inner", in: other.id)
        #expect(throws: LifeboatError.folderTooDeep) { try model.moveItem(other.id, to: .pinned(space: work.id, folder: two.id)) }
        try model.moveItem(inner.id, to: .pinned(space: work.id, folder: two.id))
        #expect(model.store.document.item(inner.id)?.parentId == two.id)
        #expect(throws: LifeboatError.self) { try model.moveItem(one.id, to: .pinned(space: work.id, folder: three.id)) }
        #expect(throws: LifeboatError.self) { try model.moveItem(one.id, to: .favorites) }

        try model.renameItem(one.id, to: "First")
        #expect(throws: LifeboatError.emptyName) { try model.renameItem(one.id, to: "") }
        try model.setFolderCollapsed(one.id, true)
        #expect(harness.pinnedTitles == ["First", "Other"])
        guard case .folder(let collapsed) = try unwrap(model.sidebar.pinned.first) else { return }
        #expect(collapsed.isCollapsed)
        #expect(collapsed.accessibilityLabel == "First, folder, 1 item, collapsed")
        try model.toggleFolder(one.id)
        #expect(harness.pinnedTitles.first == "First")
        #expect(harness.pinnedTitles.contains("Deep"))

        // Collapsed state survives a restart.
        try model.setFolderCollapsed(two.id, true)
        try await harness.relaunch()
        #expect(harness.model.store.document.item(two.id)?.isCollapsed == true)

        // Deleting a folder moves its contents up by default (build document X5 item 10); "Delete
        // folder and its items" takes them along. Either is one action that one Undo reverses.
        let before = harness.model.store.document.items.count
        try harness.model.deleteItem(one.id)
        #expect(harness.model.store.document.items.count == before - 1)
        try await harness.model.undo()
        #expect(harness.model.store.document.items.count == before)
        try harness.model.deleteFolderAndItems(one.id)
        #expect(harness.model.store.document.items.count == before - 5)
        try await harness.model.undo()
        #expect(harness.model.store.document.items.count == before)
    }

    @Test("Requirement 7: any item can be renamed and the custom name survives page title changes")
    func customNames() async throws {
        let (harness, _, window) = try await workWithThreeTabs()
        let model = harness.model
        let pinned = try model.pinTab(window.tabs[0].ref)
        try model.renameItem(pinned.id, to: "Sprint board")
        #expect(harness.pinnedTitles == ["Sprint board"])

        harness.chrome.simNavigate(window.tabs[0].ref, title: "Board (3 new)")
        await harness.settle()
        #expect(harness.pinnedTitles == ["Sprint board"])
        // Underneath, the page title is kept up to date for when the custom name is removed.
        #expect(model.store.document.item(pinned.id)?.title == "Board (3 new)")
        try model.renameItem(pinned.id, to: nil)
        #expect(harness.pinnedTitles == ["Board (3 new)"])
        // A title Lifeboat only observed is not an edit: nothing to undo and no new timestamp.
        #expect(model.undoOffer?.title == "Rename “Sprint board”")

        // An open tab can be renamed too.
        try model.renameTab(window.tabs[1].ref, to: "Handbook")
        harness.chrome.simNavigate(window.tabs[1].ref, title: "Docs – Getting started")
        await harness.settle()
        #expect(harness.openTitles == ["Handbook", "Wiki"])
        #expect(model.sidebar.open.first?.hasCustomTitle == true)
        try model.renameTab(window.tabs[1].ref, to: "")
        #expect(harness.openTitles == ["Docs – Getting started", "Wiki"])
        // Pinning a renamed tab keeps its name.
        try model.renameTab(window.tabs[2].ref, to: "Team wiki")
        let wiki = try model.pinTab(window.tabs[2].ref)
        #expect(wiki.customTitle == "Team wiki")
        #expect(wiki.title == "Wiki")
    }

    @Test("Requirement 8: Clear archives every open tab in the Space except the active one, and can be undone")
    func clear() async throws {
        let (harness, work, window) = try await workWithThreeTabs()
        let model = harness.model
        let home = try model.createSpace(name: "Home", homeBrowser: .safari)
        harness.safari.simOpenWindow(tabs: [("Recipes", "https://recipes.example.net/")])
        harness.chrome.simActivateTab(window.tabs[1].ref)
        await harness.settle()
        #expect(model.session.tabs(in: home.id).count == 1)
        #expect(model.sidebar.activeTab == window.tabs[1].ref)

        let cleared = try await model.clearOpenTabs()
        await harness.settle()
        #expect(cleared == 2)
        #expect(harness.chrome.state.allTabs.map(\.title) == ["Docs"])
        #expect(harness.openTitles == ["Docs"])
        let entries = await harness.entries()
        #expect(Set(entries.map(\.url)) == ["https://tracker.example.com/board", "https://wiki.example.org/"])
        #expect(entries.allSatisfy { $0.reason == .clear })
        // Another Space's tabs are not touched.
        #expect(harness.safari.state.allTabs.count == 1)

        #expect(model.undoOffer?.title == "Clear")
        try await model.undo()
        await harness.settle()
        #expect(Set(model.session.tabs(in: work.id).map(\.url)) == ["https://tracker.example.com/board", "https://docs.example.com/", "https://wiki.example.org/"])
        #expect(await harness.entries().isEmpty)
        // With nothing but the active tab open, Clear has nothing to do.
        try await model.clearOpenTabs()
        try await model.clearOpenTabs()
        await harness.settle()
        #expect(harness.chrome.state.allTabs.count == 1)
    }

    @Test("Requirement 8: if the archive cannot be written, Clear closes nothing")
    func clearNeedsTheArchive() async throws {
        let (harness, _, _) = try await workWithThreeTabs()
        struct Full: Error {}
        await harness.archive.setFailure(Full())
        await #expect(throws: LifeboatError.self) { try await harness.model.clearOpenTabs() }
        #expect(harness.chrome.state.allTabs.count == 3)
        #expect(harness.model.lastError == nil)
        // Through `run`, the same failure becomes a sentence to show.
        let result = await harness.model.run { try await harness.model.clearOpenTabs() }
        #expect(result == nil)
        #expect(harness.model.lastError?.contains("no tab was closed") == true)
        harness.model.dismissError()
        #expect(harness.model.lastError == nil)
    }

    @Test("Requirement 9: the sidebar marks the active tab, and remembers when each tab was last viewed")
    func activeTabAndLastViewed() async throws {
        let (harness, _, window) = try await workWithThreeTabs()
        let model = harness.model
        let opened = harness.clock.now
        #expect(model.sidebar.activeTab == window.tabs[0].ref)
        #expect(model.sidebar.open.map(\.isActive) == [true, false, false])
        #expect(model.sidebar.open.first?.accessibilityLabel == "Board, current tab")

        harness.clock.advance(600)
        harness.chrome.simActivateTab(window.tabs[2].ref)
        await harness.settle()
        #expect(model.sidebar.open.map(\.isActive) == [false, false, true])
        let switched = harness.clock.now
        harness.clock.advance(300)
        let session = model.session
        // Board was being viewed until the switch. Docs has not been looked at since it was first seen.
        #expect(session.lastViewed(of: try unwrap(session.tab(window.tabs[0].ref))) == switched)
        #expect(session.lastViewed(of: try unwrap(session.tab(window.tabs[1].ref))) == opened)
        // The tab that is showing is being viewed now.
        #expect(session.lastViewed(of: try unwrap(session.tab(window.tabs[2].ref))) == harness.clock.now)

        // Clicking a row in the sidebar switches the browser to that tab.
        try await model.activateOpenRow(try unwrap(model.sidebar.open.first { $0.title == "Docs" }))
        await harness.settle()
        #expect(harness.chrome.state.window(window.ref)?.activeTab?.ref == window.tabs[1].ref)
        #expect(model.sidebar.activeTab == window.tabs[1].ref)
    }

    @Test("A feature that is switched off refuses its own intents and leaves the rest working")
    func sidebarSwitchedOff() async throws {
        let (harness, _, window) = try await workWithThreeTabs()
        let model = harness.model
        try model.setModule(.sidebar, enabled: false)
        #expect(model.sidebar == .empty)
        #expect(throws: LifeboatError.moduleDisabled(.sidebar)) { try model.pinTab(window.tabs[0].ref) }
        // Spaces, the plain tab list and link routing all still work.
        #expect(model.openTabsByBrowser.first?.tabs.count == 3)
        _ = try model.createSpace(name: "Home", homeBrowser: .safari)
        try model.setModule(.sidebar, enabled: true)
        #expect(harness.openTitles == ["Board", "Docs", "Wiki"])
    }
}
