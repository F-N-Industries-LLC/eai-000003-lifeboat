import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// F7. Command bar and quick keys: the three acceptance scenarios, then the eight requirements.
@MainActor
@Suite("F7 Command bar and quick keys")
struct AcceptanceF7Tests {
    /// Work on Chrome (three tabs, "Inbox" showing) and Home on Safari (two tabs); the user is in Home.
    func workAndHome() async throws -> (harness: Harness, work: Space, home: Space, workWindow: WindowSnapshot, homeWindow: WindowSnapshot) {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let home = try harness.model.createSpace(name: "Home", homeBrowser: .safari)
        try await harness.connectBoth()
        let workWindow = harness.chrome.simOpenWindow(tabs: [
            ("Inbox", "https://mail.example.com/inbox"),
            ("Q3 budget", "https://docs.example.com/spreadsheets/q3"),
            ("Quarterly 3D build update", "https://builds.example.com/q/3d"),
        ], active: 0)
        let homeWindow = harness.safari.simOpenWindow(tabs: [
            ("Recipes", "https://recipes.example.net/"),
            ("Trains to the coast", "https://trains.example.org/coast"),
        ], active: 0)
        await harness.settle()
        try await harness.model.activateSpace(home.id)
        harness.model.session.noteFrontmostBrowser(.safari)
        await harness.settle()
        harness.chrome.resetCalls()
        harness.safari.resetCalls()
        return (harness, work, home, workWindow, homeWindow)
    }

    func opened(_ driver: FakeBrowserDriver) -> [OpenRequest] {
        driver.calls.compactMap { call in
            if case .open(let request) = call { return request }
            return nil
        }
    }

    // MARK: Acceptance scenarios

    @Test("Given a tab titled \"Q3 budget\" open in another Space, when the user opens the command bar, types \"q3 bud\" and presses Return, then that Space becomes active and the tab is focused")
    func findAndSwitchToATabInAnotherSpace() async throws {
        let (harness, work, home, workWindow, _) = try await workAndHome()
        let model = harness.model
        #expect(model.session.activeSpaceID == home.id)
        #expect(harness.chrome.state.window(workWindow.ref)?.activeTab?.title == "Inbox")

        await model.openCommandBar()
        #expect(model.commandBar.isOpen)
        // Typed a key at a time.
        for prefix in ["q", "q3", "q3 ", "q3 b", "q3 bu", "q3 bud"] { model.setCommandBarQuery(prefix) }
        let first = try unwrap(model.commandBar.results.first)
        #expect(first.title == "Q3 budget")
        #expect(first.section == .openTabs)
        #expect(first.target == .tab(workWindow.tabs[1].ref))
        #expect(first.detail == "Work · Google Chrome")
        #expect(first.returnHint == "Switch to tab")
        // The tab whose letters only match scattered is below it.
        #expect(model.commandBar.results.map(\.title).prefix(2) == ["Q3 budget", "Quarterly 3D build update"])
        #expect(model.commandBar.selection == 0)

        try await model.submitCommandBar()
        await harness.settle()

        #expect(!model.commandBar.isOpen)
        #expect(model.session.activeSpaceID == work.id)
        #expect(model.activeSpaceID == work.id)
        // The browser was told to show that tab, and it does.
        #expect(harness.chrome.calls.contains(.focusTab(workWindow.tabs[1].ref)))
        #expect(harness.chrome.state.window(workWindow.ref)?.activeTab?.title == "Q3 budget")
        #expect(model.session.tab(workWindow.tabs[1].ref)?.isActive == true)
        #expect(model.sidebar.open.first { $0.isActive }?.title == "Q3 budget")
        // Nothing was opened or closed on the way.
        #expect(opened(harness.chrome).isEmpty && opened(harness.safari).isEmpty)
        #expect(harness.chrome.state.allTabs.count == 3)
    }

    @Test("Given the Cmd+T option is on and Chrome is frontmost, when the user presses Cmd+T, then the command bar opens and Chrome opens no new tab")
    func commandBarReplacesNewTab() async throws {
        let (harness, _, _, _, _) = try await workAndHome()
        let model = harness.model
        let chromeBundle = harness.chrome.descriptor.bundleIdentifier
        #expect(chromeBundle == "com.google.Chrome")

        // The option is off until the user turns it on: Cmd+T is Chrome's.
        #expect(!model.settings.commandBarReplacesNewTab)
        #expect(!model.commandBarTakesNewTab(frontmostBundleIdentifier: chromeBundle))
        #expect(await model.handleNewTabShortcut(frontmostBundleIdentifier: chromeBundle) == false)
        #expect(!model.commandBar.isOpen)

        try model.setCommandBarReplacesNewTab(true)
        let tabsBefore = harness.chrome.state.allTabs.count
        harness.chrome.resetCalls()
        // The key handler asks; the answer is "mine", so it does not pass the key on to Chrome.
        #expect(model.commandBarTakesNewTab(frontmostBundleIdentifier: chromeBundle))
        #expect(await model.handleNewTabShortcut(frontmostBundleIdentifier: chromeBundle))
        await harness.settle()

        #expect(model.commandBar.isOpen)
        #expect(model.commandBar.query.isEmpty)
        #expect(harness.chrome.state.allTabs.count == tabsBefore)
        #expect(harness.chrome.calls.isEmpty)

        // Only while a connected browser is in front.
        model.closeCommandBar()
        #expect(await model.handleNewTabShortcut(frontmostBundleIdentifier: "com.apple.TextEdit") == false)
        #expect(await model.handleNewTabShortcut(frontmostBundleIdentifier: nil) == false)
        #expect(await model.handleNewTabShortcut(frontmostBundleIdentifier: "com.apple.Safari"))
        model.closeCommandBar()
        try model.disconnectBrowser(.safari)
        #expect(await model.handleNewTabShortcut(frontmostBundleIdentifier: "com.apple.Safari") == false)
        // And not with the command bar switched off.
        try model.setModule(.commandBar, enabled: false)
        #expect(await model.handleNewTabShortcut(frontmostBundleIdentifier: chromeBundle) == false)
        #expect(!model.commandBar.isOpen)
    }

    @Test("Given Safari is frontmost on any page, when the user presses the copy-address key, then the clipboard holds that page's address")
    func copyAddressKey() async throws {
        let (harness, _, _, _, homeWindow) = try await workAndHome()
        let model = harness.model
        let key = try unwrap(model.shortcuts.binding(for: CommandCatalog.ID.tabCopyURL)?.shortcut)
        #expect(key == Shortcut("Shift+Cmd+C"))
        #expect(harness.pasteboard.string == nil)

        #expect(await model.handleShortcut(key))
        #expect(harness.pasteboard.string == "https://recipes.example.net/")
        #expect(model.lastError == nil)

        // Any page: a long address with a query and a fragment, a local file, a page Lifeboat
        // lists in no Space, and a page that has not been given a title.
        let tab = homeWindow.tabs[0].ref
        let pages = [
            "https://shop.example.co.uk/search?q=caf%C3%A9+tables&sort=price#results",
            "file:///Users/Shared/Notes/plan.html",
            "http://localhost:8080/admin/",
            "https://例え.example/パス",
        ]
        for page in pages {
            harness.safari.simNavigate(tab, title: "", url: page)
            await harness.settle()
            #expect(await model.handleShortcut(key))
            #expect(harness.pasteboard.string == page)
        }
        // A window Lifeboat lists in no Space, such as a pop-up a site opened.
        let other = harness.safari.simOpenWindow(tabs: [("Bank", "https://bank.example.com/accounts")], kind: .app)
        await harness.settle()
        #expect(harness.safari.state.window(other.ref)?.isFrontmost == true)
        #expect(await model.handleShortcut(key))
        #expect(harness.pasteboard.string == "https://bank.example.com/accounts")
        #expect(harness.pasteboard.writes.count == pages.count + 2)
        // Chrome was not asked anything and nothing was opened anywhere.
        #expect(opened(harness.chrome).isEmpty && opened(harness.safari).isEmpty)
    }

    // MARK: Requirements

    @Test("Requirement 1: the global shortcut opens the command bar")
    func globalShortcut() async throws {
        let (harness, _, _, _, _) = try await workAndHome()
        let model = harness.model
        #expect(model.commands.command(CommandCatalog.ID.commandBarOpen)?.descriptor.defaultShortcut == Shortcut("Ctrl+Alt+Space"))
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Alt+Space"))))
        #expect(model.commandBar.isOpen)
        // With nothing typed it lists what is at hand: the tab in front first.
        #expect(model.commandBar.results.first?.title == "Recipes")
        #expect(model.commandBar.sections.map(\.section) == [.openTabs, .actions])
        model.closeCommandBar()

        // It can be given the text to start with.
        await model.openCommandBar(query: "trains")
        #expect(model.commandBar.query == "trains")
        #expect(model.commandBar.results.first?.title == "Trains to the coast")
    }

    @Test("Requirement 3: results list open tabs in every Space and browser, then favorites and pinned items, then archive entries, then actions, then the web row")
    func resultOrder() async throws {
        let (harness, work, home, workWindow, _) = try await workAndHome()
        let model = harness.model
        // A pinned item and a favorite whose tabs are closed, and two archived pages.
        let pinned = try model.pinTab(workWindow.tabs[2].ref)
        try model.renameItem(pinned.id, to: "Budget builds")
        try await model.closeTab(workWindow.tabs[2].ref)
        try model.addFavorite(url: "https://calendar.example.com/budget-days", title: "Budget calendar")
        try await harness.archiveStore.add([
            ArchiveEntry(title: "Budget 2025 retrospective", url: "https://wiki.example.org/budget-2025", spaceId: work.id, spaceName: "Work",
                         browser: .chrome, closedAt: harness.clock.now.addingTimeInterval(-3600), reason: .auto),
            ArchiveEntry(title: "Holiday budget", url: "https://notes.example.net/holiday", spaceId: home.id, spaceName: "Home",
                         browser: .safari, closedAt: harness.clock.now.addingTimeInterval(-60), reason: .manual),
        ])
        // A Safari tab that matches too, and a Space whose name does.
        harness.safari.simOpenTab(in: try unwrap(harness.safari.state.windows.first).ref, title: "Budget airlines",
                                  url: "https://flights.example.com/", activate: false)
        try model.createSpace(name: "Budgeting", homeBrowser: .chrome)
        await harness.settle()

        await model.openCommandBar()
        model.setCommandBarQuery("budget")
        let results = model.commandBar.results
        #expect(results.map(\.section) == [.openTabs, .openTabs, .pinned, .pinned, .archive, .archive, .actions, .web])
        // Within a part the better match comes first: a title that starts with the word, then one that only contains it.
        #expect(results.map(\.title) == ["Budget airlines", "Q3 budget", "Budget calendar", "Budget builds", "Budget 2025 retrospective",
                                         "Holiday budget", "Switch to Budgeting", "Search the web"])
        // Tabs of both Spaces and both browsers.
        #expect(results.prefix(2).map(\.detail) == ["Home · Safari", "Work · Google Chrome"])
        #expect(results[2].detail == "Favorite")
        #expect(results[3].detail == "Pinned in Work")
        #expect(results[4].detail == "Work")
        #expect(results[5].detail == "Home")
        #expect(model.commandBar.sections.map(\.section) == [.openTabs, .pinned, .archive, .actions, .web])
        #expect(model.commandBar.sections.map(\.section.title) == ["Open tabs", "Favorites and pinned", "Archive", "Actions", "Web"])

        // An address ends with "Open address" instead.
        model.setCommandBarQuery("docs.example.com/spreadsheets")
        #expect(model.commandBar.results.map(\.title) == ["Q3 budget", "Open address"])

        // The list follows the browsers while it is open.
        model.setCommandBarQuery("budget")
        harness.safari.simOpenTab(in: try unwrap(harness.safari.state.windows.first).ref, title: "Budget hotels",
                                  url: "https://hotels.example.com/", activate: false)
        #expect(await eventually { model.commandBar.results.contains { $0.title == "Budget hotels" } })
        // And the archive.
        try await model.closeTab(workWindow.tabs[1].ref)
        #expect(await eventually { model.commandBar.results.contains { $0.title == "Q3 budget" && $0.section == .archive } })
        #expect(!model.commandBar.results.contains { $0.title == "Q3 budget" && $0.section == .openTabs })
    }

    @Test("Requirement 4: Return on an address or a search opens a tab in the current Space; Option+Return opens it in a mini window")
    func returnAndOptionReturn() async throws {
        let (harness, _, home, _, homeWindow) = try await workAndHome()
        let model = harness.model

        // An address, Return.
        await model.openCommandBar()
        model.setCommandBarQuery("example.org/timetable")
        #expect(model.commandBar.selectedResult?.title == "Open address")
        try await model.submitCommandBar()
        await harness.settle()
        #expect(!model.commandBar.isOpen)
        let address = try unwrap(model.session.openTabs(in: home.id).first { $0.url == "https://example.org/timetable" })
        #expect(address.window == homeWindow.ref)
        #expect(model.miniWindows.isEmpty)

        // A search, Return.
        await model.openCommandBar()
        model.setCommandBarQuery("lifeboat drill checklist")
        #expect(model.commandBar.results.map(\.title) == ["Search the web"])
        try await model.submitCommandBar()
        await harness.settle()
        #expect(model.session.openTabs(in: home.id).contains { $0.url == "https://www.google.com/search?q=lifeboat%20drill%20checklist" })
        #expect(model.session.activeSpaceID == home.id)

        // An address, Option+Return.
        let tabsInHome = model.session.tabs(in: home.id).count
        await model.openCommandBar()
        model.setCommandBarQuery("example.org/mini")
        try await model.submitCommandBar(alternate: true)
        await harness.settle()
        #expect(model.miniWindows.map(\.url) == ["https://example.org/mini"])
        #expect(model.session.tabs(in: home.id).count == tabsInHome)

        // A search, Option+Return.
        await model.openCommandBar()
        model.setCommandBarQuery("tide tables")
        // Its letters are scattered through the address of the search tab opened above, so that
        // tab is listed first; the user goes down to the web row.
        #expect(model.commandBar.results.map(\.section) == [.openTabs, .web])
        model.moveCommandBarSelection(by: 1)
        #expect(model.commandBar.selectedResult?.id == "web:search")
        try await model.submitCommandBar(alternate: true)
        await harness.settle()
        #expect(Set(model.miniWindows.map(\.url)) == ["https://example.org/mini", "https://www.google.com/search?q=tide%20tables"])
        #expect(model.session.tabs(in: home.id).count == tabsInHome)
    }

    @Test("Requirement 4: Return on a pinned item, an archive entry, a Space or an action does what the row says")
    func returnOnOtherRows() async throws {
        let (harness, work, home, workWindow, _) = try await workAndHome()
        let model = harness.model
        let pinned = try model.pinTab(workWindow.tabs[2].ref)
        try await model.closeTab(workWindow.tabs[2].ref)
        try await model.closeTab(workWindow.tabs[1].ref)
        await harness.settle()
        #expect(await harness.entries().map(\.title) == ["Q3 budget"])
        try await model.activateSpace(home.id)

        // A pinned item whose tab is closed: it opens in its Space, which becomes the active one.
        await model.openCommandBar()
        model.setCommandBarQuery("quarterly build")
        #expect(model.commandBar.selectedResult?.target == .item(pinned.id))
        #expect(model.commandBar.selectedResult?.returnHint == "Open")
        try await model.submitCommandBar()
        await harness.settle()
        #expect(model.session.tab(linkedTo: pinned.id)?.window == workWindow.ref)
        #expect(model.session.activeSpaceID == work.id)

        // An archive entry: restored to its Space.
        try await model.activateSpace(home.id)
        await model.openCommandBar()
        model.setCommandBarQuery("q3 budget")
        let archived = try unwrap(model.commandBar.selectedResult)
        #expect(archived.section == .archive)
        #expect(archived.returnHint == "Restore")
        try await model.submitCommandBar()
        await harness.settle()
        #expect(model.session.openTabs(in: work.id).contains { $0.url == "https://docs.example.com/spreadsheets/q3" })
        #expect(await harness.entries().isEmpty)

        // Option+Return on an open tab shows its page in a mini window and leaves the tab where it is.
        await model.openCommandBar()
        model.setCommandBarQuery("recipes")
        #expect(model.commandBar.selectedResult?.section == .openTabs)
        try await model.submitCommandBar(alternate: true)
        await harness.settle()
        #expect(model.miniWindows.map(\.url) == ["https://recipes.example.net/"])
        #expect(harness.safari.state.allTabs.contains { $0.url == "https://recipes.example.net/" })

        // A Space.
        try await model.activateSpace(work.id)
        await model.openCommandBar()
        model.setCommandBarQuery("switch home")
        #expect(model.commandBar.selectedResult?.target == .space(home.id))
        try await model.submitCommandBar()
        #expect(model.session.activeSpaceID == home.id)

        // An action; Option+Return on a row without an address does what Return does.
        await model.openCommandBar()
        model.setCommandBarQuery("open the archive")
        #expect(model.commandBar.selectedResult?.target == .command(CommandCatalog.ID.archiveOpen))
        try await model.submitCommandBar(alternate: true)
        #expect(model.panel == .archive)
        #expect(!model.commandBar.isOpen)

        // A row chosen with the pointer.
        await model.openCommandBar()
        model.setCommandBarQuery("trains")
        let row = try unwrap(model.commandBar.results.first { $0.title == "Search the web" })
        model.selectCommandBarResult(id: row.id)
        #expect(model.commandBar.selectedResult?.id == "web:search")
        model.moveCommandBarSelection(by: -50)
        #expect(model.commandBar.selection == 0)
        model.moveCommandBarSelection(by: 50)
        #expect(model.commandBar.selection == model.commandBar.results.count - 1)
    }

    @Test("Requirement 5: every command in the app is an action in the command bar")
    func everyCommandIsAnAction() async throws {
        let (harness, work, home, workWindow, _) = try await workAndHome()
        let model = harness.model
        // Put the user on a pinned tab in Work, with something to undo and a mini window open,
        // so that as many commands as possible have something to act on.
        try await model.openInMiniWindow("https://example.org/mini")
        try model.pinTab(workWindow.tabs[1].ref)
        try await model.session.focus(workWindow.tabs[1].ref)
        model.session.noteFrontmostBrowser(.chrome)
        await harness.settle()
        #expect(model.currentTab?.title == "Q3 budget")

        await model.openCommandBar()
        var missing: [String] = []
        for row in model.commandRows where row.isEnabled {
            guard model.commands.command(row.id)?.showsInCommandBar == true else { continue }
            model.setCommandBarQuery(row.title)
            if !model.commandBar.results.contains(where: { $0.target == .command(row.id) && $0.section == .actions }) { missing.append(row.id) }
        }
        #expect(missing.isEmpty, "Not found in the command bar: \(missing)")

        // The ones the requirement names.
        func action(_ text: String) -> CommandBarTarget? {
            model.setCommandBarQuery(text)
            return model.commandBar.results.first { $0.section == .actions }?.target
        }
        #expect(action("switch to home") == .space(home.id))
        #expect(action("new space") == .command(CommandCatalog.ID.spaceNew))
        #expect(action("unpin") == .command(CommandCatalog.ID.tabUnpin))
        #expect(action("clear open tabs") == .command(CommandCatalog.ID.sidebarClear))
        #expect(action("sidebar show hide") == .command(CommandCatalog.ID.sidebarToggle))
        #expect(action("open archive") == .command(CommandCatalog.ID.archiveOpen))
        #expect(action("settings") == .command(CommandCatalog.ID.settingsOpen))
        #expect(action("copy address") == .command(CommandCatalog.ID.tabCopyURL))
        #expect(action("markdown") == .command(CommandCatalog.ID.tabCopyMarkdownLink))
        #expect(action("export") == .command(CommandCatalog.ID.backupExport))
        #expect(action("import arc") == .command(CommandCatalog.ID.arcImportStart))
        // The row shows the shortcut in force.
        model.setCommandBarQuery("clear open tabs")
        #expect(model.commandBar.results.first { $0.target == .command(CommandCatalog.ID.sidebarClear) }?.shortcut == Shortcut("Ctrl+Cmd+Delete"))
        // Pin is offered for a tab that is not pinned yet.
        try await model.session.focus(workWindow.tabs[0].ref)
        await harness.settle()
        #expect(action("pin current tab") == .command(CommandCatalog.ID.tabPin))

        // Running one from the bar: Clear closes Work's other open tabs.
        model.setCommandBarQuery("clear open tabs")
        model.selectCommandBarResult(id: "command:\(CommandCatalog.ID.sidebarClear)")
        try await model.submitCommandBar()
        await harness.settle()
        #expect(model.session.openTabs(in: work.id).map(\.title) == ["Inbox"])
        #expect(await harness.entries().map(\.title) == ["Quarterly 3D build update"])

        // A command of a feature that is switched off is not offered.
        try model.setModule(.miniWindow, enabled: false)
        await model.openCommandBar()
        #expect(action("new mini window") != .command(CommandCatalog.ID.miniWindowNew))
        // The archive is not the automatic check's alone: Clear and closing by hand keep filling
        // it, so it is still offered with auto-archive switched off (constitution principle 13).
        try model.setModule(.autoArchive, enabled: false)
        await model.openCommandBar()
        #expect(action("open the archive") == .command(CommandCatalog.ID.archiveOpen))
    }

    @Test("Requirement 6: matching is fuzzy on the title and on the address")
    func fuzzyOnTitleAndAddress() async throws {
        let (harness, _, _, workWindow, homeWindow) = try await workAndHome()
        let model = harness.model
        await model.openCommandBar()
        func firstTab(_ text: String) -> CommandBarTarget? {
            model.setCommandBarQuery(text)
            return model.commandBar.results.first { $0.section == .openTabs }?.target
        }
        // Letters in order with gaps, in the title.
        #expect(firstTab("qbdgt") == .tab(workWindow.tabs[1].ref))
        // In the address only.
        #expect(firstTab("spreadsheets") == .tab(workWindow.tabs[1].ref))
        #expect(firstTab("trains.example") == .tab(homeWindow.tabs[1].ref))
        // One word from each.
        #expect(firstTab("coast trains.example.org") == .tab(homeWindow.tabs[1].ref))
        // Case does not matter.
        #expect(firstTab("INBOX") == .tab(workWindow.tabs[0].ref))
        // No match: only the web row is left.
        model.setCommandBarQuery("zzzz qqqq")
        #expect(model.commandBar.results.map(\.section) == [.web])
    }

    @Test("Requirement 6: a keystroke takes under 50 ms with 500 open tabs and 10,000 archive entries")
    func keystrokeWith500TabsAnd10000Entries() async throws {
        let harness = try Harness(sqliteArchive: true)
        let model = harness.model
        _ = try model.createSpace(name: "Work", homeBrowser: .chrome)
        _ = try model.createSpace(name: "Home", homeBrowser: .safari)
        try await harness.connectBoth()
        let subjects = ["budget", "roadmap", "invoice", "release notes", "design review", "holiday plans", "recipe"]
        for (driver, windows) in [(harness.chrome, 5), (harness.safari, 5)] {
            for window in 0..<windows {
                let tabs = (0..<50).map { index -> (String, String) in
                    let subject = subjects[(index + window) % subjects.count]
                    return ("\(subject.capitalized) \(window)-\(index) for the planning team",
                            "https://docs.example.com/\(driver.id.rawValue)/\(window)/\(index)/\(subject.replacingOccurrences(of: " ", with: "-"))")
                }
                driver.simOpenWindow(tabs: tabs)
            }
        }
        try await harness.archiveStore.add(ArchiveStoreTests.manyEntries(10_000))
        await harness.settle(timeout: 20)
        #expect(model.session.allTabs.count == 500)

        await model.openCommandBar()
        #expect(model.commandBarIndex.openTabCount == 500)
        #expect(model.commandBarIndex.archiveCount == 10_000)

        let clock = ContinuousClock()
        var worst: Duration = .zero
        var slowest = ""
        for text in ["q3 budget planning", "release notes 4827", "docs.example.com/safari", "rdmp tm", "zz qq", "holiday"] {
            var query = ""
            for character in text {
                query.append(character)
                // The best of three: what a keystroke costs, not what the other tests were doing.
                var elapsed = Duration.seconds(1)
                for _ in 0..<3 { elapsed = min(elapsed, clock.measure { model.setCommandBarQuery(query) }) }
                if elapsed > worst {
                    worst = elapsed
                    slowest = query
                }
                // Between keystrokes the other tests get their turn on the main actor.
                await Task.yield()
            }
        }
        #expect(worst < KeystrokeBudget.limit, "The slowest keystroke (\"\(slowest)\") took \(worst)")
        model.setCommandBarQuery("release notes 4827")
        #expect(model.commandBar.results.contains { $0.section == .archive && $0.title == "Release Notes 4827 for team 17" })
    }

    @Test("Requirement 7: Escape closes the panel with no side effects")
    func escapeHasNoSideEffects() async throws {
        let (harness, _, home, _, _) = try await workAndHome()
        let model = harness.model
        try await harness.archiveStore.add([ArchiveEntry(title: "Old page", url: "https://old.example.com/", spaceId: home.id, spaceName: "Home",
                                                         browser: .safari, closedAt: harness.clock.now, reason: .auto)])
        harness.chrome.resetCalls()
        harness.safari.resetCalls()
        let document = model.document
        let chromeState = harness.chrome.state
        let safariState = harness.safari.state
        let undo = model.undoOffer
        let active = model.session.activeSpaceID
        let current = model.currentTab
        let panel = model.panel
        let recent = model.recentlyUsedTabs

        await model.openCommandBar()
        model.setCommandBarQuery("old")
        model.moveCommandBarSelection(by: 1)
        model.setCommandBarQuery("example.org/never-opened")
        model.moveCommandBarSelection(by: 3)
        model.setCommandBarQuery("clear open tabs")
        model.closeCommandBar()
        await harness.settle()

        #expect(model.commandBar == CommandBarState())
        #expect(model.document == document)
        #expect(harness.chrome.state == chromeState)
        #expect(harness.safari.state == safariState)
        #expect(harness.chrome.calls.isEmpty)
        #expect(harness.safari.calls.isEmpty)
        #expect(model.undoOffer == undo)
        #expect(model.session.activeSpaceID == active)
        #expect(model.currentTab == current)
        #expect(model.panel == panel)
        #expect(model.recentlyUsedTabs == recent)
        #expect(harness.pasteboard.writes.isEmpty)
        #expect(await harness.entries().count == 1)
        #expect(model.lastError == nil)
        // Keys pressed after it closed do nothing either.
        model.setCommandBarQuery("recipes")
        try await model.submitCommandBar()
        #expect(!model.commandBar.isOpen)
        #expect(harness.safari.calls.isEmpty)
    }

    @Test("Requirement 8: copy as a Markdown link, with a title that would break the link made safe")
    func copyAsMarkdownLink() async throws {
        let (harness, _, _, _, homeWindow) = try await workAndHome()
        let model = harness.model
        #expect(await model.handleShortcut(try unwrap(Shortcut("Alt+Shift+Cmd+C"))))
        #expect(harness.pasteboard.string == "[Recipes](https://recipes.example.net/)")

        harness.safari.simNavigate(homeWindow.tabs[0].ref, title: "Bread [part 1] \\ notes", url: "https://recipes.example.net/bread_(sourdough)?a=1 2")
        await harness.settle()
        #expect(try await model.copyCurrentTabAsMarkdownLink() == "[Bread \\[part 1\\] \\\\ notes](https://recipes.example.net/bread_%28sourdough%29?a=1%202)")
        #expect(harness.pasteboard.string == "[Bread \\[part 1\\] \\\\ notes](https://recipes.example.net/bread_%28sourdough%29?a=1%202)")

        // A page without a title uses its address as the text.
        #expect(LifeboatModel.markdownLink(title: "  ", url: "https://example.com/a") == "[https://example.com/a](https://example.com/a)")
        #expect(LifeboatModel.markdownLink(title: "Two\nlines", url: "https://example.com/<x>") == "[Two lines](https://example.com/%3Cx%3E)")
    }

    @Test("Requirement 8: the previous-tab key goes to the tab used before this one, across browsers, and back again")
    func previousTab() async throws {
        let (harness, work, home, workWindow, homeWindow) = try await workAndHome()
        let model = harness.model
        let key = try unwrap(Shortcut("Ctrl+Alt+Tab"))
        // The user looks at Trains in Safari, then at Q3 budget in Chrome, then at Recipes in Safari.
        harness.safari.simActivateTab(homeWindow.tabs[1].ref)
        await harness.settle()
        try await model.session.focus(workWindow.tabs[1].ref)
        model.session.noteFrontmostBrowser(.chrome)
        await harness.settle()
        #expect(model.currentTab?.title == "Q3 budget")
        try await model.session.focus(homeWindow.tabs[0].ref)
        model.session.noteFrontmostBrowser(.safari)
        await harness.settle()
        #expect(model.currentTab?.title == "Recipes")
        #expect(model.recentlyUsedTabs.prefix(3) == [homeWindow.tabs[0].ref, workWindow.tabs[1].ref, homeWindow.tabs[1].ref])
        harness.chrome.resetCalls()

        // Back to Chrome's tab, and Work with it.
        #expect(await model.handleShortcut(key))
        await harness.settle()
        #expect(harness.chrome.calls.contains(.focusTab(workWindow.tabs[1].ref)))
        #expect(model.currentTab?.title == "Q3 budget")
        #expect(model.session.activeSpaceID == work.id)
        // Again: back to Safari's, like Cmd+Tab between two apps.
        #expect(await model.handleShortcut(key))
        await harness.settle()
        #expect(model.currentTab?.title == "Recipes")
        #expect(model.session.activeSpaceID == home.id)
        #expect(try await model.switchToPreviousTab() == workWindow.tabs[1].ref)
        await harness.settle()

        // A previous tab that has been closed is skipped.
        harness.safari.simCloseTab(homeWindow.tabs[0].ref)
        await harness.settle()
        #expect(try await model.switchToPreviousTab() == homeWindow.tabs[1].ref)
        await harness.settle()
        #expect(model.currentTab?.title == "Trains to the coast")
    }

    @Test("Requirement 8: a browser that is only looked at now and then does not put the tab it showed last between the two the user switched between")
    func previousTabWithAPollingDriver() async throws {
        let (harness, _, home, workWindow, homeWindow) = try await workAndHome()
        let model = harness.model
        // The user looks at Trains in Safari, then at Q3 budget in Chrome.
        harness.safari.simActivateTab(homeWindow.tabs[1].ref)
        await harness.settle()
        try await model.session.focus(workWindow.tabs[1].ref)
        model.noteFrontmostBrowser(.chrome)
        await harness.settle()
        #expect(model.recentlyUsedTabs.prefix(2) == [workWindow.tabs[1].ref, homeWindow.tabs[1].ref])

        // Safari is driven by something that reports nothing by itself and has not looked since.
        let lazy = RarelyLookingDriver(harness.safari)
        await model.session.replaceDriver(for: .safari, with: lazy)
        #expect(model.session.lastSnapshot(of: .safari)?.windows.first?.activeTab?.title == "Trains to the coast")
        lazy.stopLooking()

        // Lifeboat brings Recipes forward, and Safari comes to the front.
        try await model.activateTab(homeWindow.tabs[0].ref)
        model.noteFrontmostBrowser(.safari)
        #expect(harness.safari.state.windows.first?.activeTab?.title == "Recipes")
        // What Lifeboat last saw of Safari still shows Trains in front...
        #expect(model.session.lastSnapshot(of: .safari)?.windows.first?.activeTab?.title == "Trains to the coast")
        // ...but the current tab is the one it has just brought forward, and Trains has not jumped the queue.
        #expect(model.currentTab?.title == "Recipes")
        #expect(model.recentlyUsedTabs.prefix(3) == [homeWindow.tabs[0].ref, workWindow.tabs[1].ref, homeWindow.tabs[1].ref])
        #expect(model.session.activeSpaceID == home.id)
        // So the previous-tab key goes back to Chrome's tab, not to Trains.
        #expect(try await model.switchToPreviousTab() == workWindow.tabs[1].ref)
        model.noteFrontmostBrowser(.chrome)
        #expect(model.currentTab?.title == "Q3 budget")

        // Safari is looked at again: what it shows is the truth from here on.
        lazy.lookAgain()
        await model.session.refresh(.safari)
        #expect(model.session.tabBroughtForward(in: .safari) == nil)
        #expect(model.session.lastSnapshot(of: .safari)?.windows.first?.activeTab?.title == "Recipes")
        #expect(model.currentTab?.title == "Q3 budget")
        #expect(model.recentlyUsedTabs.prefix(3) == [workWindow.tabs[1].ref, homeWindow.tabs[0].ref, homeWindow.tabs[1].ref])
    }

    @Test("Requirement 8: the three quick keys can be rebound, and say so when they have nothing to act on")
    func quickKeysAreRebindable() async throws {
        let (harness, _, _, _, _) = try await workAndHome()
        let model = harness.model
        let ids = [CommandCatalog.ID.tabCopyURL, CommandCatalog.ID.tabCopyMarkdownLink, CommandCatalog.ID.tabSwitchToPrevious]
        #expect(ids.map { model.shortcuts.binding(for: $0)?.shortcut?.description } == ["Shift+Cmd+C", "Alt+Shift+Cmd+C", "Ctrl+Alt+Tab"])

        try model.setShortcut(string: "Ctrl+Alt+C", for: CommandCatalog.ID.tabCopyURL)
        try model.setShortcut(string: "Ctrl+Alt+M", for: CommandCatalog.ID.tabCopyMarkdownLink)
        try model.setShortcut(string: "Ctrl+Alt+P", for: CommandCatalog.ID.tabSwitchToPrevious)
        // The old key is no longer Lifeboat's.
        #expect(await model.handleShortcut(try unwrap(Shortcut("Shift+Cmd+C"))) == false)
        #expect(harness.pasteboard.string == nil)
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Alt+C"))))
        #expect(harness.pasteboard.string == "https://recipes.example.net/")
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Alt+M"))))
        #expect(harness.pasteboard.string == "[Recipes](https://recipes.example.net/)")
        #expect(model.commandRows.first { $0.id == CommandCatalog.ID.tabCopyURL }?.shortcut == Shortcut("Ctrl+Alt+C"))

        // A clipboard that refuses is reported, not ignored.
        harness.pasteboard.setRefusesWrites(true)
        await #expect(throws: LifeboatError.clipboardFailed) { try await model.copyCurrentTabAddress() }
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Alt+C"))))
        #expect(model.lastError == LifeboatError.clipboardFailed.message)
        model.dismissError()
        harness.pasteboard.setRefusesWrites(false)

        // No browser running: there is no current tab.
        harness.chrome.simQuit()
        harness.safari.simQuit()
        await harness.settle()
        #expect(model.currentTab == nil)
        await #expect(throws: LifeboatError.noCurrentTab) { try await model.copyCurrentTabAddress() }
        await #expect(throws: LifeboatError.noCurrentTab) { try await model.copyCurrentTabAsMarkdownLink() }
        await #expect(throws: LifeboatError.noPreviousTab) { try await model.switchToPreviousTab() }
        // The keys are still Lifeboat's; they do nothing and complain about nothing.
        let writes = harness.pasteboard.writes.count
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Alt+C"))))
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Alt+P"))))
        #expect(harness.pasteboard.writes.count == writes)
        #expect(model.lastError == nil)

        // With quick keys switched off the intents are refused.
        try model.setModule(.quickKeys, enabled: false)
        await #expect(throws: LifeboatError.moduleDisabled(.quickKeys)) { try await model.copyCurrentTabAddress() }
        #expect(!model.canPerform(CommandCatalog.ID.tabCopyURL))
    }

    @Test("With the command bar switched off it does not open")
    func switchedOff() async throws {
        let (harness, _, _, _, _) = try await workAndHome()
        let model = harness.model
        try model.setModule(.commandBar, enabled: false)
        await model.openCommandBar()
        #expect(!model.commandBar.isOpen)
        #expect(model.lastError == LifeboatError.moduleDisabled(.commandBar).message)
        model.dismissError()
        // Its shortcut is no longer Lifeboat's, so the key goes on to whoever is next.
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Alt+Space"))) == false)
        #expect(!model.commandBar.isOpen)
    }
}

/// A driver that reports nothing by itself and, once told to stop looking, keeps answering with
/// what it saw last: the worst case of a driver that polls. Everything else is the fake's.
private final class RarelyLookingDriver: BrowserDriver, @unchecked Sendable {
    private let base: FakeBrowserDriver
    private let lock = NSLock()
    private var lastLook: BrowserSnapshot?

    init(_ base: FakeBrowserDriver) { self.base = base }

    func stopLooking() {
        let seen = base.state
        lock.withLock { lastLook = seen }
    }

    func lookAgain() {
        lock.withLock { lastLook = nil }
    }

    var descriptor: BrowserDescriptor { base.descriptor }
    func isInstalled() async -> Bool { await base.isInstalled() }
    func isRunning() async -> Bool { await base.isRunning() }
    func accessStatus() async -> AccessStatus { await base.accessStatus() }
    func requestAccess() async -> AccessStatus { await base.requestAccess() }
    func profiles() async -> [BrowserProfile] { await base.profiles() }
    func snapshot() async throws -> BrowserSnapshot {
        if let seen = lock.withLock({ lastLook }) { return seen }
        return try await base.snapshot()
    }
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
