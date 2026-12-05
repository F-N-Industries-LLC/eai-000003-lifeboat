import AppKit
import BrowserDriverKit
import LifeboatCore
import Testing
@testable import LifeboatUI

/// F3, Spaces: every acceptance scenario, driven through the app's own windows and view state on
/// the pretend browsers.
@Suite("F3 acceptance: Spaces")
@MainActor
struct AcceptanceF3Tests {
    /// Given Spaces "Work" (Chrome) and "Home" (Safari) with open tabs, when the user switches to
    /// Home, then Safari's Home window comes forward and the sidebar lists only Home's tabs.
    @Test("switching to a Space brings its browser window forward and lists only its tabs")
    func switchingSpace() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            let work = try world.model.createSpace(name: "Work", homeBrowser: .chrome)
            let home = try world.model.createSpace(name: "Home", homeBrowser: .safari)
            for (title, address) in [("Roadmap", "https://work.example/roadmap"), ("Budget", "https://work.example/budget")] {
                _ = try await world.openTab(title, address, in: work.id)
            }
            for (title, address) in [("Recipes", "https://home.example/recipes"), ("Holiday", "https://home.example/holiday"),
                                     ("Bank", "https://home.example/bank")] {
                _ = try await world.openTab(title, address, in: home.id)
            }
            try await world.model.activateSpace(work.id)
            await stage.settle()
            #expect(world.openTitles.sorted() == ["Budget", "Roadmap"])
            world.safari.resetCalls()

            // The user clicks Home in the Space switcher (the chip does exactly this).
            let index = try #require(world.model.spaces.firstIndex { $0.id == home.id })
            let current = try #require(world.model.spaces.firstIndex { $0.id == work.id })
            await stage.sidebar.switchSpace(by: index - current)
            await stage.settle()

            #expect(world.model.activeSpaceID == home.id)
            // Safari's Home window came forward.
            let homeWindow = try #require(world.model.session.window(for: home))
            let focused = world.safari.calls.contains { call in
                switch call {
                case .focusWindow(let window): return window == homeWindow
                case .focusTab(let tab): return tab.window == homeWindow
                default: return false
                }
            }
            #expect(focused, "Safari was asked to bring Home's window forward: \(world.safari.calls)")
            #expect(world.safari.state.windows.first { $0.ref == homeWindow }?.isFrontmost == true)

            // The sidebar lists only Home's tabs, in the model and in what the window says.
            #expect(world.openTitles.sorted() == ["Bank", "Holiday", "Recipes"])
            let spoken = spokenText(in: stage.controller.sidebar.panel).joined(separator: "\n")
            for title in ["Bank", "Holiday", "Recipes"] { #expect(spoken.contains(title)) }
            for title in ["Roadmap", "Budget"] { #expect(!spoken.contains(title)) }
        }
    }

    /// Given Work is tied to the Chrome profile "Company", when a pinned tab in Work is clicked,
    /// then it opens in a Chrome window signed in to "Company".
    @Test("a pinned tab of a Space tied to a Chrome profile opens in a window of that profile")
    func chromeProfile() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            world.chrome.simSetProfiles([BrowserProfile(directory: "Default", name: "Me"),
                                         BrowserProfile(directory: "Profile 1", name: "Company")])
            await world.model.refreshBrowsers()
            let work = try world.model.createSpace(name: "Work", homeBrowser: .chrome, profile: "Profile 1")
            let wiki = try world.model.addPinnedItem(url: "https://wiki.example/home", title: "Wiki", inSpace: work.id)
            try await world.model.activateSpace(work.id)
            await stage.settle()
            #expect(world.model.spaces.first { $0.id == work.id }?.profileName == "Company")
            world.chrome.resetCalls()

            // The user clicks the pinned row.
            await stage.sidebar.activate(.item(wiki.id))
            await stage.settle()

            let opened = world.chrome.calls.compactMap { call -> OpenRequest? in
                if case .open(let request) = call { return request } else { return nil }
            }
            #expect(opened.count == 1)
            #expect(opened.first?.url.absoluteString == "https://wiki.example/home")
            #expect(opened.first?.profile == "Profile 1", "the window is asked for in the Company profile")
            let tab = try #require(world.model.session.tab(linkedTo: wiki.id))
            #expect(world.chrome.profile(of: tab.ref.window) == "Profile 1")
        }
    }

    /// Given a Space with 12 open tabs, when the user deletes it and chooses Undo within 10
    /// seconds, then the Space and its 12 tabs are back.
    @Test("deleting a Space with 12 open tabs and choosing Undo within 10 seconds brings back the Space and its tabs")
    func deleteAndUndo() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            let trip = try world.model.createSpace(name: "Trip", homeBrowser: .chrome)
            for index in 1...12 {
                _ = try await world.openTab("Stop \(index)", "https://trip.example/stops/\(index)", in: trip.id)
            }
            try await world.model.activateSpace(trip.id)
            await stage.settle()
            #expect(world.openTitles.count == 12)
            let addresses = Set(world.model.sidebar.open.map(\.url))
            let archivedBefore = world.model.archivePanel.totalCount

            // Delete Space, from the Space editor.
            stage.model.showPanel(.spaceEditor(trip.id))
            await stage.settle()
            try await stage.model.deleteSpace(trip.id)
            await stage.settle()
            #expect(world.space(named: "Trip") == nil)
            #expect(!world.chrome.state.windows.flatMap(\.tabs).contains { addresses.contains($0.url) }, "its tabs are closed")
            await world.model.reloadArchive()
            #expect(world.model.archivePanel.totalCount == archivedBefore + 12, "and archived first")

            // The toast offers Undo for ten seconds.
            let toast = try #require(stage.controller.toasts.current)
            #expect(toast.kind == .undo)
            #expect(toast.message == "Deleted Space “Trip”")
            #expect(toast.actionTitle == "Undo")
            let remaining = toast.expiresAt.timeIntervalSince(world.clock.now)
            #expect(remaining > 9 && remaining <= 10)
            await SnapshotRunner.turnRunLoop(for: 0.5) // the toast slides in
            #expect(speaks(stage.controller.sidebar.panel, "Deleted Space"))
            #expect(showsLine(stage.controller.sidebar.panel, "Undo"))

            // Seven seconds later the user presses Undo.
            world.clock.advance(by: 7)
            await stage.controller.toasts.performAction()
            await stage.settle()
            let back = try #require(world.space(named: "Trip"))
            #expect(back.id == trip.id)
            try await world.model.activateSpace(back.id)
            await stage.settle()
            #expect(Set(world.model.sidebar.open.map(\.url)) == addresses)
            #expect(world.model.sidebar.open.count == 12)
            #expect(stage.controller.toasts.current == nil)
        }
    }

    @Test("after the 10 seconds the Undo for a deleted Space is gone")
    func undoExpires() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            let trip = try world.model.createSpace(name: "Trip", homeBrowser: .chrome)
            try await stage.model.deleteSpace(trip.id)
            await stage.settle()
            let toast = try #require(stage.controller.toasts.current)
            world.clock.advance(by: 10.5)
            stage.controller.toasts.expire(toast.id)
            #expect(stage.controller.toasts.current == nil)
            #expect(world.model.undoOffer?.id.uuidString != toast.id, "the deletion can no longer be undone")
            #expect(world.model.undoOffer?.title.localizedCaseInsensitiveContains("delete") != true)
            #expect(world.space(named: "Trip") == nil)
        }
    }

    /// Given a Space whose home browser is Safari, when the user opens its settings, then no
    /// profile choice is offered and a note says Safari profiles cannot be targeted.
    @Test("the editor of a Safari Space offers no profile and says Safari profiles cannot be targeted")
    func safariProfileNote() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            world.chrome.simSetProfiles([BrowserProfile(directory: "Default", name: "Me"),
                                         BrowserProfile(directory: "Profile 1", name: "Company")])
            await world.model.refreshBrowsers()
            let home = try world.model.createSpace(name: "Home", homeBrowser: .safari)
            let work = try world.model.createSpace(name: "Work", homeBrowser: .chrome)

            stage.model.showPanel(.spaceEditor(home.id))
            #expect(await eventually { stage.controller.panels.window?.title == "Edit Space" })
            await stage.settle()
            var window = try #require(stage.controller.panels.window)
            #expect(speaks(window, "Safari profiles cannot be targeted"))
            #expect(!showsLine(window, "Profile"), "no profile choice is offered")
            #expect(!world.model.profileChoice(forSpace: home.id).isOffered)

            // A Chrome Space, for contrast, offers the choice and has no such note.
            stage.model.showPanel(.spaceEditor(work.id))
            #expect(await eventually { stage.controller.panels.showing == .spaceEditor(work.id) })
            await stage.settle()
            window = try #require(stage.controller.panels.window)
            #expect(showsLine(window, "Profile"))
            #expect(!speaks(window, "cannot be targeted"))
        }
    }

    @Test("a two-finger swipe over the sidebar switches Space, and the shortcuts for next, previous and Space 1 to 9 do too")
    func swipeAndShortcuts() async throws {
        try await withStage { stage in
            var taps = 0
            stage.sidebar.feedback = { taps += 1 }
            #expect(stage.model.activeSpace?.name == "Work")
            // Fingers move left across the sidebar: the next Space comes in.
            #expect(!stage.sidebar.handleScroll(phase: .began, isMomentum: false, deltaX: 0, deltaY: 0, isPrecise: true, at: 0))
            var consumed = false
            for index in 1...9 {
                consumed = stage.sidebar.handleScroll(phase: .changed, isMomentum: false, deltaX: -7, deltaY: 0, isPrecise: true,
                                                      at: Double(index) * 0.01) || consumed
            }
            #expect(consumed, "a sideways swipe is the sidebar's, not the list's")
            #expect(await eventually { stage.model.activeSpace?.name == "Personal" })
            #expect(taps >= 1)
            _ = stage.sidebar.handleScroll(phase: .ended, isMomentum: false, deltaX: 0, deltaY: 0, isPrecise: true, at: 0.2)

            // The commands behind the shortcuts.
            try await stage.model.perform(CommandCatalog.ID.spaceNext)
            #expect(stage.model.activeSpace?.name == "Side Project")
            try await stage.model.perform(CommandCatalog.ID.spacePrevious)
            #expect(stage.model.activeSpace?.name == "Personal")
            try await stage.model.perform("space.switch4")
            #expect(stage.model.activeSpace?.name == "Reading")
            await stage.settle()
        }
    }

    @Test("the Space editor's changes go through the model: name, colour, icon, archive period")
    func editingASpace() async throws {
        try await withStage { stage in
            let work = try #require(stage.world.space(named: "Work"))
            stage.model.showPanel(.spaceEditor(work.id))
            #expect(await eventually { stage.controller.panels.window != nil })
            await stage.settle()
            let window = try #require(stage.controller.panels.window)
            for label in ["Color", "Icon", "Home browser", "Archive tabs not viewed for", "Delete Space", "Done"] {
                #expect(speaks(window, label), "the editor has “\(label)”")
            }
            try stage.model.renameSpace(work.id, to: "Day job")
            try stage.model.setSpaceColor(work.id, to: "#EF4444")
            try stage.model.setSpaceIcon(work.id, to: "symbol:star")
            try stage.model.setSpaceArchivePeriod(work.id, to: .days30)
            await stage.settle()
            let changed = try #require(stage.model.spaces.first { $0.id == work.id })
            #expect(changed.name == "Day job" && changed.color == "#EF4444" && changed.icon == "symbol:star" && changed.archivePeriod == .days30)
            // The sidebar's header and tint follow.
            #expect(speaks(stage.controller.sidebar.panel, "Day job"))
        }
    }
}
