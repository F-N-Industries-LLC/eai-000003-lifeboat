import AppKit
import BrowserDriverKit
import BrowserDrivers
import LifeboatCore
import Testing
@testable import LifeboatUI

/// F4, the sidebar: every acceptance scenario, driven through the sidebar's view state and its
/// real window on the pretend browsers.
@Suite("F4 acceptance: sidebar")
@MainActor
struct AcceptanceF4Tests {
    /// Given a closed pinned item "Mail", when it is clicked, then one tab opens at its address in
    /// the Space's browser. When it is clicked again from another tab, then the browser switches
    /// to that same tab.
    @Test("clicking a closed pinned item opens one tab; clicking it again from another tab switches back to that tab")
    func pinnedItemOpensOnce() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            let space = try #require(world.model.activeSpace)
            #expect(space.homeBrowser == .chrome || space.homeBrowser == .safari)
            let driver = try #require(world.driver(for: space.homeBrowser))
            let mail = try world.model.addPinnedItem(url: "https://mail.example/inbox", title: "Mail", inSpace: space.id)
            await stage.settle()
            #expect(world.pinnedItem(id: mail.id)?.isOpen == false)
            driver.resetCalls()

            await stage.sidebar.activate(.item(mail.id))
            await stage.settle()
            func mailTabs() -> [TabSnapshot] { driver.state.windows.flatMap(\.tabs).filter { $0.url == "https://mail.example/inbox" } }
            #expect(mailTabs().count == 1)
            let tab = try #require(world.model.session.tab(linkedTo: mail.id))
            #expect(tab.ref.browser == space.homeBrowser)
            #expect(world.pinnedItem(id: mail.id)?.isOpen == true)
            #expect(world.pinnedItem(id: mail.id)?.isActive == true)

            // The user goes to another tab, then clicks Mail again.
            _ = try await world.openTab("Elsewhere", "https://elsewhere.example/", in: space.id, activate: true)
            await stage.settle()
            #expect(world.pinnedItem(id: mail.id)?.isActive == false)
            driver.resetCalls()
            await stage.sidebar.activate(.item(mail.id))
            await stage.settle()

            #expect(mailTabs().count == 1, "an item never has two tabs")
            #expect(driver.calls.contains(.focusTab(tab.ref)), "the browser switched to the same tab")
            #expect(!driver.calls.contains { if case .open = $0 { return true } else { return false } })
            #expect(world.pinnedItem(id: mail.id)?.isActive == true)
            // The active tab is marked in the window too.
            #expect(world.pinnedItem(id: mail.id)?.accessibilityLabel.localizedCaseInsensitiveContains("current") == true)
            #expect(stage.sidebar.layout.entry(.item(mail.id)).map { if case .item(let row) = $0.kind { return row.isActive } else { return false } } == true)
        }
    }

    /// Given an open tab, when it is dragged above the divider, then it is pinned and Clear no
    /// longer removes it.
    @Test("an open tab dragged above the divider is pinned, and Clear no longer removes it")
    func dragAboveTheDivider() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            let space = try #require(world.model.activeSpace)
            let driver = try #require(world.driver(for: space.homeBrowser))
            for title in ["Keep me", "One", "Two", "Three"] {
                _ = try await world.openTab(title, "https://pages.example/\(title.lowercased().replacingOccurrences(of: " ", with: "-"))", in: space.id)
            }
            _ = try await world.openTab("Reading now", "https://pages.example/now", in: space.id, activate: true)
            await stage.settle()
            let row = try #require(world.openRow("Keep me"))
            let layout = stage.sidebar.layout
            let start = try #require(layout.entry(.tab(row.source)))
            let divider = try #require(layout.dividerEntry)

            // Press on the row, carry it up over the divider's upper half, let go.
            stage.sidebar.dragChanged(.tab(row.source), to: CGPoint(x: 120, y: start.midY))
            stage.sidebar.dragChanged(.tab(row.source), to: CGPoint(x: 120, y: divider.y + 4))
            #expect(stage.sidebar.drag?.proposal?.target == .pinned(folder: nil, before: nil))
            await stage.sidebar.dragEnded()
            await stage.settle()

            let pinned = try #require(world.pinnedItem("Keep me"))
            #expect(pinned.isOpen)
            #expect(world.openRow("Keep me") == nil)

            // Clear: every open tab except the active one goes, the pinned one stays.
            let cleared = await stage.sidebar.clear()
            await stage.settle()
            #expect(cleared == 3)
            #expect(world.openTitles == ["Reading now"])
            #expect(world.pinnedItem("Keep me")?.isOpen == true)
            #expect(driver.state.windows.flatMap(\.tabs).contains { $0.url == "https://pages.example/keep-me" })
            #expect(stage.controller.toasts.current?.message == "Archived 3 open tabs")
            #expect(stage.controller.toasts.current?.actionTitle == "Undo")
        }
    }

    /// Given the docked sidebar, when the browser window is moved or resized, then the sidebar
    /// stays attached to the same edge.
    @Test("a docked sidebar stays on the same edge of the browser window as it moves and resizes",
          arguments: [SidebarMode.dockedLeft, SidebarMode.dockedRight])
    func dockedSidebarFollows(mode: SidebarMode) async throws {
        try await withStage { stage in
            let follower = stage.world.follower
            let controller = stage.controller.sidebar
            let panel = controller.panel
            let screens = stage.controller.services.screens
            try stage.model.setSidebarMode(mode)
            #expect(await eventually { controller.docking == .docked })
            #expect(follower.accessRequestCount == 0, "access was already there, so nothing is asked")
            let pid = try #require(DemoWorld.processIdentifier(of: .chrome))
            #expect(follower.followRequests.last == .init(processIdentifier: pid, target: .focusedWindow))

            @MainActor func expectAttached(to browser: WindowFrame, _ step: String) async {
                let window = screens.appKitRect(from: browser)
                let attached = await eventually {
                    let frame = panel.frame
                    let onEdge = mode == .dockedLeft ? abs(frame.maxX - window.minX) < 0.5 : abs(frame.minX - window.maxX) < 0.5
                    return onEdge && abs(frame.minY - window.minY) < 0.5 && abs(frame.height - window.height) < 0.5
                }
                #expect(attached, "sidebar \(panel.frame) is not on the \(mode) edge of \(window)")
                #expect(panel.frame.width == CGFloat(stage.model.sidebarWidth))
                #expect(await eventually { panel.isVisible }, "the sidebar is hidden after \(step)")
            }
            await expectAttached(to: DemoWorld.browserFrame, "docking")

            // The browser window is moved ...
            let moved = WindowFrame(x: 420, y: 140, width: 980, height: 780)
            follower.send(.moved(moved))
            await expectAttached(to: moved, "a move")
            // ... and resized.
            let resized = WindowFrame(x: 420, y: 140, width: 760, height: 620)
            follower.send(.resized(resized))
            await expectAttached(to: resized, "a resize")

            // Minimised: the sidebar goes with it. Restored: it is back on the same edge.
            follower.send(.minimized)
            #expect(await eventually { !panel.isVisible })
            follower.send(.restored(resized))
            await expectAttached(to: resized, "a restore")

            // Switching to a Space in the other browser follows that browser's window instead.
            let personal = try #require(stage.world.space(named: "Personal"))
            try await stage.model.activateSpace(personal.id)
            let safari = try #require(DemoWorld.processIdentifier(of: .safari))
            #expect(await eventually { follower.followRequests.last?.processIdentifier == safari })
            #expect(follower.activeFollowCount == 1, "the old window is no longer followed")

            // Back to floating: nothing is followed any more.
            try stage.model.setSidebarMode(.floating)
            #expect(await eventually { follower.activeFollowCount == 0 && controller.docking == .floating })
        }
    }

    /// Given a pinned item whose tab has navigated to another site, when the user clicks the
    /// return control, then the tab loads the pinned address.
    @Test("the return control takes a pinned item's tab back to its pinned address")
    func returnToPinnedAddress() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            let space = try #require(world.model.activeSpace)
            let driver = try #require(world.driver(for: space.homeBrowser))
            let docs = try world.model.addPinnedItem(url: "https://docs.example/guide", title: "Guide", inSpace: space.id)
            await stage.sidebar.activate(.item(docs.id))
            await stage.settle()
            let tab = try #require(world.model.session.tab(linkedTo: docs.id))
            #expect(world.pinnedItem(id: docs.id)?.canReturnToPinnedAddress == false)

            // The tab wanders to another site.
            driver.simNavigate(tab.ref, title: "Somewhere else", url: "https://other.example/page")
            await stage.settle()
            let wandered = try #require(world.pinnedItem(id: docs.id))
            #expect(wandered.canReturnToPinnedAddress)
            #expect(wandered.title != "Somewhere else", "the item keeps the name it had at its pinned address")
            #expect(wandered.currentTitle == "Somewhere else")
            // The row the window builds carries the return control.
            let built = stage.sidebar.layout.entry(.item(docs.id)).flatMap { entry -> SidebarItemRow? in
                if case .item(let row) = entry.kind { return row } else { return nil }
            }
            #expect(built?.canReturnToPinnedAddress == true)
            driver.resetCalls()

            // The user clicks the return control.
            await stage.sidebar.returnToPinnedAddress(docs.id)
            await stage.settle()
            #expect(driver.calls.contains(.navigate(tab.ref, URL(string: "https://docs.example/guide")!)))
            #expect(driver.state.windows.flatMap(\.tabs).first { $0.ref == tab.ref }?.url == "https://docs.example/guide")
            #expect(world.pinnedItem(id: docs.id)?.canReturnToPinnedAddress == false)
        }
    }

    // MARK: The other requirements of F4, at the same level

    @Test("closing a pinned item's tab keeps the item, shown as closed; an inline rename survives a new page title")
    func closingAndRenaming() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            let space = try #require(world.model.activeSpace)
            let driver = try #require(world.driver(for: space.homeBrowser))
            let item = try world.model.addPinnedItem(url: "https://news.example/", title: "News", inSpace: space.id)
            await stage.sidebar.activate(.item(item.id))
            await stage.settle()
            let tab = try #require(world.model.session.tab(linkedTo: item.id))

            // Rename in place: Cmd-E on the focused row, type, Return.
            stage.sidebar.focus = .item(item.id)
            stage.sidebar.renameFocused()
            #expect(stage.sidebar.renaming?.text == world.pinnedItem(id: item.id)?.title)
            stage.sidebar.renaming?.text = "Morning paper"
            await stage.sidebar.commitRename()
            #expect(world.pinnedItem(id: item.id).flatMap { $0.title == "Morning paper" ? $0 : nil } != nil)
            driver.simNavigate(tab.ref, title: "Breaking: something happened")
            await stage.settle()
            #expect(world.pinnedItem(id: item.id).flatMap { $0.title == "Morning paper" ? $0 : nil } != nil, "the custom name survives a title change")

            // Escape leaves the name alone.
            stage.sidebar.beginRename(.item(item.id))
            stage.sidebar.renaming?.text = "Scrapped"
            stage.sidebar.cancelRename()
            #expect(world.pinnedItem(id: item.id).flatMap { $0.title == "Morning paper" ? $0 : nil } != nil)

            // Close its tab: the item stays, closed.
            await stage.sidebar.close(.item(item.id))
            await stage.settle()
            let closed = try #require(world.pinnedItem(id: item.id).flatMap { $0.title == "Morning paper" ? $0 : nil })
            #expect(!closed.isOpen)
            #expect(!driver.state.windows.flatMap(\.tabs).contains { $0.ref == tab.ref })
        }
    }

    @Test("the keyboard reaches every row: arrows move, Return opens, Cmd-Delete closes")
    func keyboard() async throws {
        try await withStage { stage in
            let order = stage.sidebar.layout.focusOrder
            #expect(order.count > 20)
            stage.sidebar.focus = nil
            stage.sidebar.moveFocus(by: 1)
            #expect(stage.sidebar.focus == order.first)
            #expect(stage.sidebar.showsFocusRing)
            for _ in 0..<(order.count + 3) { stage.sidebar.moveFocus(by: 1) }
            #expect(stage.sidebar.focus == order.last, "the focus stops at the end")
            stage.sidebar.moveFocus(by: -1)
            #expect(stage.sidebar.focus == order[order.count - 2])

            // Return on an open tab brings it forward; Cmd-Delete closes it.
            let row = try #require(stage.world.openRow("Flaky test dashboard"))
            stage.sidebar.focus = .tab(row.source)
            await stage.sidebar.activateFocused()
            await stage.settle()
            #expect(stage.world.openRow("Flaky test dashboard")?.isActive == true)
            await stage.sidebar.closeFocused()
            await stage.settle()
            #expect(stage.world.openRow("Flaky test dashboard") == nil)

            // Return on a folder folds it.
            let planning = try #require(stage.world.folder("Planning"))
            stage.sidebar.focus = .folder(planning.id)
            await stage.sidebar.activateFocused()
            #expect(stage.world.folder("Planning")?.isCollapsed == true)
        }
    }

    @Test("with no browser connected the sidebar says so and offers one action; a refused browser gets one message and one button")
    func connectionStates() async throws {
        try await withStage { stage in
            let world = stage.world
            let panel = stage.controller.sidebar.panel
            #expect(!speaks(panel, "No browser is connected"))

            // macOS refuses Lifeboat access to Chrome.
            world.chrome.simSetAccess(.denied)
            await world.model.refreshBrowsers()
            await stage.settle()
            let problems = world.model.connectionProblems
            #expect(problems.count == 1)
            let problem = try #require(problems.first)
            #expect(speaks(panel, problem.message))
            let fix = try #require(problem.fix)
            #expect(speaks(panel, fix.title))
            try await world.model.performFix(for: problem)
            #expect(world.openedSystemURLs.urls.last == SystemSettingsPane.automation.url)

            // No browser connected at all.
            try world.model.disconnectBrowser(.chrome)
            try world.model.disconnectBrowser(.safari)
            await stage.settle()
            #expect(speaks(panel, "No browser is connected."))
            #expect(speaks(panel, "Connect a Browser"))
            #expect(!speaks(panel, "Open tabs"), "the list gives way to the message")
        }
    }

    @Test("everything in the sidebar has a spoken label, and the window shows each zone")
    func voiceOver() async throws {
        try await withStage { stage in
            // Every row the sidebar can build says what it is: VoiceOver reads these labels.
            for entry in stage.sidebar.layout.entries {
                switch entry.kind {
                case .item(let row):
                    #expect(row.accessibilityLabel.contains(row.title), "the item “\(row.title)” is read as “\(row.accessibilityLabel)”")
                case .folder(let folder):
                    #expect(folder.accessibilityLabel.contains(folder.title))
                case .tab(let row):
                    #expect(row.accessibilityLabel.contains(row.title))
                default:
                    break
                }
            }
            // Favorites are icons only, so each one must say its name.
            for favorite in stage.model.sidebar.favorites {
                #expect(favorite.accessibilityLabel.contains(favorite.title), "the favorite “\(favorite.title)” is silent")
            }
            // The zones and the controls are on the screen as words.
            let text = spokenText(in: stage.controller.sidebar.panel).joined(separator: "\n")
            for expected in ["Work", "Pinned", "Open tabs", "Clear", "Planning", "Sprint board", "Standup notes, Thursday"] {
                #expect(text.localizedCaseInsensitiveContains(expected), "the window does not show “\(expected)”")
            }
        }
    }
}
