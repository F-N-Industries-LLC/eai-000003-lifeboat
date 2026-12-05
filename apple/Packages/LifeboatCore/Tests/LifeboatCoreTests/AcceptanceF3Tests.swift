import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// F3. Spaces: the four acceptance scenarios, then the requirements around them.
@MainActor
@Suite("F3 Spaces")
struct AcceptanceF3Tests {
    /// Work on Chrome and Home on Safari, each with a window of open tabs.
    func workAndHome() async throws -> (harness: Harness, work: Space, home: Space, workWindow: WindowSnapshot, homeWindow: WindowSnapshot) {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let home = try harness.model.createSpace(name: "Home", homeBrowser: .safari)
        try await harness.connectBoth()
        let workWindow = harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board"), ("Docs", "https://docs.example.com/")])
        let homeWindow = harness.safari.simOpenWindow(tabs: [("Recipes", "https://recipes.example.net/"), ("News", "https://news.example.org/")])
        await harness.settle()
        return (harness, work, home, workWindow, homeWindow)
    }

    @Test("Given Spaces \"Work\" (Chrome) and \"Home\" (Safari) with open tabs, when the user switches to Home, then Safari's Home window comes forward and the sidebar lists only Home's tabs")
    func switchingBringsTheSpacesWindowForward() async throws {
        let (harness, work, home, _, homeWindow) = try await workAndHome()
        let model = harness.model
        #expect(model.spaces.map(\.name) == ["Work", "Home"])
        #expect(model.activeSpaceID == work.id)
        #expect(harness.openTitles == ["Board", "Docs"])
        // The user is in another app's window for a moment, so Safari's window is not in front.
        harness.safari.resetCalls()

        try await model.activateSpace(home.id)
        await harness.settle()

        #expect(model.activeSpaceID == home.id)
        #expect(harness.safari.calls == [.focusWindow(homeWindow.ref)])
        #expect(harness.safari.state.window(homeWindow.ref)?.isFrontmost == true)
        #expect(harness.openTitles == ["Recipes", "News"])
        #expect(model.sidebar.spaceID == home.id)
        #expect(model.sidebar.open.allSatisfy { $0.browser == .safari })
    }

    @Test("Given Work is tied to the Chrome profile \"Company\", when a pinned tab in Work is clicked, then it opens in a Chrome window signed in to \"Company\"")
    func pinnedTabOpensInTheSpacesProfile() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        // A Chrome window the user opened themselves, in whatever profile it happens to be.
        let own = harness.chrome.simOpenWindow(tabs: [("Inbox", "https://mail.example.com/")], profile: "Default")
        let work = try model.createSpace(name: "Work", homeBrowser: .chrome, profile: "Profile 1")
        #expect(work.profileName == "Company")
        let pin = try model.addPinnedItem(url: "https://tracker.example.com/board", title: "Board", inSpace: work.id)
        let second = try model.addPinnedItem(url: "https://docs.example.com/", title: "Docs", inSpace: work.id)
        try await model.activateSpace(work.id)
        await harness.settle()
        harness.chrome.resetCalls()

        try await model.activateItem(pin.id)
        await harness.settle()

        let request = try unwrap(harness.chrome.calls.compactMap { call -> OpenRequest? in
            if case .open(let request) = call { return request }
            return nil
        }.first)
        #expect(request.profile == "Profile 1")
        #expect(request.placement == .newWindow)
        let tab = try unwrap(model.session.tab(linkedTo: pin.id))
        #expect(tab.ref.window != own.ref)
        #expect(harness.chrome.profile(of: tab.ref.window) == "Profile 1")
        #expect(model.profileChoice(forSpace: work.id).profiles.first { $0.directory == "Profile 1" }?.name == "Company")

        // The next pinned tab joins the same Company window rather than the user's other one.
        try await model.activateItem(second.id)
        await harness.settle()
        let other = try unwrap(model.session.tab(linkedTo: second.id))
        #expect(other.ref.window == tab.ref.window)
        #expect(harness.chrome.state.window(own.ref)?.tabs.count == 1)
    }

    @Test("Given a Space with 12 open tabs, when the user deletes it and chooses Undo within 10 seconds, then the Space and its 12 tabs are back")
    func deletingASpaceCanBeUndone() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        let project = try model.createSpace(name: "Project", color: "#EF4444", icon: "🚀", homeBrowser: .chrome)
        try await model.activateSpace(project.id)
        let addresses = (1...12).map { "https://project.example.com/page/\($0)" }
        harness.chrome.simOpenWindow(tabs: addresses.enumerated().map { ("Page \($0.offset + 1)", $0.element) })
        await harness.settle()
        let pin = try model.addPinnedItem(url: "https://project.example.com/plan", title: "Plan", inSpace: project.id)
        #expect(model.session.tabs(in: project.id).count == 12)

        try await model.deleteSpace(project.id)
        await harness.settle()

        #expect(!model.spaces.contains { $0.id == project.id })
        #expect(model.store.document.item(pin.id) == nil)
        #expect(harness.chrome.state.allTabs.isEmpty)
        // Its open tabs went to the archive before they were closed.
        var entries = await harness.entries()
        #expect(entries.count == 12)
        #expect(entries.allSatisfy { $0.reason == .spaceDeleted && $0.spaceName == "Project" && $0.spaceId == project.id })
        #expect(Set(entries.map(\.url)) == Set(addresses))
        let offer = try unwrap(model.undoOffer)
        #expect(offer.title == "Delete Space “Project”")
        #expect(offer.expiresAt == harness.clock.now.addingTimeInterval(10))

        harness.clock.advance(9)
        let undone = try await model.undo()
        await harness.settle()

        #expect(undone == "Delete Space “Project”")
        let restored = try unwrap(model.spaces.first { $0.id == project.id })
        #expect(restored.name == "Project")
        #expect(restored.color == "#EF4444")
        #expect(restored.icon == "🚀")
        #expect(model.store.document.item(pin.id)?.title == "Plan")
        #expect(model.session.tabs(in: project.id).map(\.url) == addresses)
        #expect(harness.chrome.state.allTabs.map(\.url) == addresses)
        #expect(model.activeSpaceID == project.id)
        entries = await harness.entries()
        #expect(entries.isEmpty)
    }

    @Test("Given a Space whose home browser is Safari, when the user opens its settings, then no profile choice is offered and a note says Safari profiles cannot be targeted")
    func safariSpacesOfferNoProfile() async throws {
        let (harness, work, home, _, _) = try await workAndHome()
        let model = harness.model
        let choice = model.profileChoice(forSpace: home.id)
        #expect(!choice.isOffered)
        #expect(choice.profiles.isEmpty)
        #expect(choice.selected == nil)
        #expect(choice.note == "Safari profiles cannot be targeted.")
        #expect(throws: LifeboatError.profilesNotSupported(.safari)) { try model.setSpaceProfile(home.id, to: "Work") }
        #expect(throws: LifeboatError.profilesNotSupported(.safari)) {
            try model.createSpace(name: "Travel", homeBrowser: .safari, profile: "Work")
        }

        // Chrome, by contrast, offers its profiles by name.
        let chromeChoice = model.profileChoice(forSpace: work.id)
        #expect(chromeChoice.isOffered)
        #expect(chromeChoice.note == nil)
        #expect(chromeChoice.profiles.map(\.name) == ["Personal", "Company"])
        try model.setSpaceProfile(work.id, to: "Profile 1")
        #expect(model.profileChoice(forSpace: work.id).selected == "Profile 1")
        // Moving the Space to Safari drops the profile, because it can no longer be honoured.
        try model.setSpaceHomeBrowser(work.id, to: .safari)
        #expect(model.spaces.first { $0.id == work.id }?.profile == nil)
        #expect(model.spaces.first { $0.id == work.id }?.profileName == nil)
    }

    // MARK: Requirements

    @Test("Requirement 1: create, rename, reorder, recolour and set an icon, and all of it survives a restart")
    func editingSpaces() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        let work = try model.createSpace(name: "  Work  ", homeBrowser: .chrome)
        let home = try model.createSpace(name: "Home", homeBrowser: .safari)
        #expect(model.spaces.map(\.name) == ["Personal", "Work", "Home"])
        #expect(Set(model.spaces.map(\.color)).count == 3)

        try model.renameSpace(work.id, to: "Office")
        try model.setSpaceColor(work.id, to: "#aabbcc")
        try model.setSpaceIcon(work.id, to: "symbol:briefcase")
        try model.setSpaceArchivePeriod(work.id, to: .days7)
        try model.moveSpace(home.id, toIndex: 0)
        #expect(model.spaces.map(\.name) == ["Home", "Personal", "Office"])
        #expect(throws: LifeboatError.emptyName) { try model.renameSpace(work.id, to: "   ") }
        #expect(throws: LifeboatError.self) { try model.setSpaceColor(work.id, to: "blue") }
        #expect(throws: LifeboatError.spaceNotFound) { try model.renameSpace("nope", to: "X") }

        try await harness.relaunch()
        let office = try unwrap(harness.model.spaces.first { $0.id == work.id })
        #expect(harness.model.spaces.map(\.name) == ["Home", "Personal", "Office"])
        #expect(office.color == "#AABBCC")
        #expect(office.icon == "symbol:briefcase")
        #expect(office.archivePeriod == .days7)

        // Each of those edits can be undone, newest first.
        #expect(try await harness.model.undo() == nil, "undo history does not outlive the app")
        try harness.model.renameSpace(work.id, to: "Lab")
        #expect(try await harness.model.undo() == "Rename Space")
        #expect(harness.model.spaces.first { $0.id == work.id }?.name == "Office")
    }

    @Test("Requirement 2: each Space owns its pinned tabs, folders and open tabs, and favorites are shared")
    func ownership() async throws {
        let (harness, work, home, _, _) = try await workAndHome()
        let model = harness.model
        try model.addFavorite(url: "https://mail.example.com/", title: "Mail")
        let folder = try model.createFolder(named: "Reading", space: work.id)
        try model.addPinnedItem(url: "https://papers.example.org/a", title: "Paper A", folder: folder.id)
        try model.addPinnedItem(url: "https://recipes.example.net/soup", title: "Soup", inSpace: home.id)

        #expect(model.sidebar.favorites.map(\.title) == ["Mail"])
        #expect(harness.pinnedTitles == ["Reading", "Paper A"])
        #expect(harness.openTitles == ["Board", "Docs"])
        try await model.activateSpace(home.id)
        await harness.settle()
        #expect(model.sidebar.favorites.map(\.title) == ["Mail"])
        #expect(harness.pinnedTitles == ["Soup"])
        #expect(harness.openTitles == ["Recipes", "News"])
    }

    @Test("Requirement 5: switch to the next, the previous and Space 1 to 9")
    func switchingByShortcut() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        let model = harness.model
        let work = try model.createSpace(name: "Work", homeBrowser: .chrome)
        let home = try model.createSpace(name: "Home", homeBrowser: .safari)
        let personal = try unwrap(model.spaces.first).id
        #expect(model.activeSpaceID == personal)

        try await model.activateNextSpace()
        #expect(model.activeSpaceID == work.id)
        try await model.activateNextSpace()
        #expect(model.activeSpaceID == home.id)
        try await model.activateNextSpace()
        #expect(model.activeSpaceID == personal, "next wraps round")
        try await model.activatePreviousSpace()
        #expect(model.activeSpaceID == home.id, "previous wraps round")
        try await model.activateSpace(number: 2)
        #expect(model.activeSpaceID == work.id)
        try await model.activateSpace(number: 1)
        #expect(model.activeSpaceID == personal)
        try await model.activateSpace(number: 9)
        #expect(model.activeSpaceID == personal, "there is no ninth Space, so nothing happens")
        #expect(model.activeSpace?.id == personal)
    }

    @Test("Requirement 6: a tab opened while a Space is active belongs to that Space")
    func newTabsJoinTheActiveSpace() async throws {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let research = try harness.model.createSpace(name: "Research", homeBrowser: .chrome)
        try await harness.connectBoth()
        let model = harness.model
        let workWindow = harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board")])
        await harness.settle()

        try await model.activateSpace(research.id)
        // A new window while Research is active is Research's.
        let researchWindow = harness.chrome.simOpenWindow(tabs: [("Paper", "https://papers.example.org/a")])
        await harness.settle()
        #expect(model.session.tab(try unwrap(researchWindow.tabs.first?.ref))?.spaceId == research.id)
        #expect(model.activeSpaceID == research.id)
        // A new tab in Research's window is Research's too.
        let added = try unwrap(harness.chrome.simOpenTab(in: researchWindow.ref, title: "Notes", url: "https://notes.example.com/"))
        await harness.settle()
        #expect(model.session.tab(added)?.spaceId == research.id)
        #expect(harness.openTitles == ["Paper", "Notes"])
        // Work's tab stayed where it was.
        #expect(model.session.tab(try unwrap(workWindow.tabs.first?.ref))?.spaceId == work.id)

        // When the user clicks Work's window in Chrome, Lifeboat follows them there.
        harness.chrome.simActivateTab(workWindow.tabs[0].ref)
        await harness.settle()
        #expect(model.activeSpaceID == work.id)
        #expect(harness.openTitles == ["Board"])
    }

    @Test("Requirement 6: a tab moves to another Space of the same browser without being touched")
    func movingATabWithinABrowser() async throws {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let research = try harness.model.createSpace(name: "Research", homeBrowser: .chrome)
        try await harness.connectBoth()
        let model = harness.model
        let window = harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board"), ("Paper", "https://papers.example.org/a")])
        await harness.settle()
        harness.chrome.resetCalls()
        let paper = window.tabs[1].ref

        try await model.moveTab(paper, toSpace: research.id)
        #expect(model.session.tab(paper)?.spaceId == research.id)
        #expect(harness.openTitles == ["Board"])
        #expect(harness.chrome.calls.isEmpty)
        try await model.activateSpace(research.id)
        #expect(harness.openTitles == ["Paper"])

        try await model.undo()
        #expect(model.session.tab(paper)?.spaceId == work.id)
    }

    @Test("Requirement 6: a tab moved to a Space with a different browser is reopened there")
    func movingATabAcrossBrowsers() async throws {
        let (harness, work, home, workWindow, homeWindow) = try await workAndHome()
        let model = harness.model
        let docs = workWindow.tabs[1].ref
        try model.renameTab(docs, to: "Handbook")
        harness.chrome.resetCalls()
        harness.safari.resetCalls()

        try await model.moveTab(docs, toSpace: home.id)
        await harness.settle()

        #expect(harness.chrome.state.allTabs.map(\.url) == ["https://tracker.example.com/board"])
        #expect(harness.safari.state.allTabs.map(\.url).contains("https://docs.example.com/"))
        #expect(harness.chrome.calls == [.closeTab(docs)])
        // It joined Home's own window and kept the name the user gave it.
        let moved = try unwrap(model.session.tabs(in: home.id).first { $0.url == "https://docs.example.com/" })
        #expect(moved.ref.window == homeWindow.ref)
        #expect(moved.customTitle == "Handbook")
        #expect(model.session.tabs(in: work.id).map(\.title) == ["Board"])
        // Moving is not closing: nothing went to the archive.
        #expect(await harness.entries().isEmpty)

        try await model.undo()
        await harness.settle()
        #expect(model.session.tabs(in: work.id).map(\.url).contains("https://docs.example.com/"))
        #expect(!harness.safari.state.allTabs.map(\.url).contains("https://docs.example.com/"))
    }

    @Test("Requirement 7: Spaces survive quitting the browser, and a Space's tabs are reopened only when the user enters it")
    func tabsAreReopenedOnlyOnEntering() async throws {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let research = try harness.model.createSpace(name: "Research", homeBrowser: .chrome)
        try await harness.connectBoth()
        let model = harness.model
        let workWindow = harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board"), ("Docs", "https://docs.example.com/")])
        await harness.settle()
        let pin = try model.pinTab(workWindow.tabs[0].ref)
        try await model.activateSpace(research.id)
        harness.chrome.simOpenWindow(tabs: [("Paper A", "https://papers.example.org/a"), ("Paper B", "https://papers.example.org/b")])
        await harness.settle()

        harness.chrome.simQuit()
        await harness.settle()
        #expect(model.session.allTabs.isEmpty)
        // The tabs are remembered, shown as waiting, and nothing was archived.
        #expect(model.sidebar.open.map(\.title) == ["Paper A", "Paper B"])
        #expect(model.sidebar.open.allSatisfy { $0.isParked })
        #expect(await harness.entries().isEmpty)

        // Lifeboat itself restarts too; the browser comes back empty.
        try await harness.relaunch()
        harness.chrome.simLaunch()
        await harness.settle()
        harness.chrome.resetCalls()
        #expect(harness.model.activeSpaceID == research.id)
        #expect(harness.chrome.state.allTabs.isEmpty, "nothing is reopened until a Space is entered")

        try await harness.model.activateSpace(work.id)
        await harness.settle()
        // Only Work's unpinned tab came back. Its pinned item is simply closed until it is clicked.
        #expect(harness.chrome.state.allTabs.map(\.url) == ["https://docs.example.com/"])
        #expect(harness.model.session.tabs(in: work.id).map(\.url) == ["https://docs.example.com/"])
        #expect(harness.model.session.tab(linkedTo: pin.id) == nil)
        #expect(harness.model.sidebar.open.map(\.isParked) == [false])

        try await harness.model.activateSpace(research.id)
        await harness.settle()
        #expect(harness.model.session.tabs(in: research.id).map(\.url) == ["https://papers.example.org/a", "https://papers.example.org/b"])
        #expect(harness.chrome.state.allTabs.count == 3)
        #expect(!harness.chrome.calls.contains(.launch))
    }

    @Test("Requirement 8: if the archive cannot be written, the Space is not deleted and no tab is closed")
    func deleteNeedsTheArchive() async throws {
        let (harness, work, _, _, _) = try await workAndHome()
        let model = harness.model
        struct Full: Error {}
        await harness.archive.setFailure(Full())
        harness.chrome.resetCalls()

        await #expect(throws: LifeboatError.self) { try await model.deleteSpace(work.id) }
        #expect(model.spaces.contains { $0.id == work.id })
        #expect(harness.chrome.calls.isEmpty)
        #expect(harness.chrome.state.allTabs.count == 2)

        await harness.archive.setFailure(nil)
        try await model.deleteSpace(work.id)
        #expect(!model.spaces.contains { $0.id == work.id })
        #expect(await harness.entries().count == 2)
    }

    @Test("Requirement 1: after 10 seconds the deletion can no longer be undone and the tabs stay in the archive")
    func undoWindowCloses() async throws {
        let (harness, work, home, _, _) = try await workAndHome()
        let model = harness.model
        try await model.deleteSpace(work.id)
        await harness.settle()
        #expect(model.activeSpaceID == home.id)
        #expect(model.undoOffer?.title == "Delete Space “Work”")

        harness.clock.advance(11)
        model.expireUndoOffers()
        #expect(model.undoOffer?.title != "Delete Space “Work”")
        let undone = try await model.undo()
        #expect(undone != "Delete Space “Work”")
        #expect(!model.spaces.contains { $0.name == "Work" })
        #expect(await harness.entries().count == 2)
    }

    @Test("A pinned item's tab that belongs to a favorite is closed without an archive entry when its Space is deleted")
    func deletingKeepsFavoritesReachable() async throws {
        let (harness, work, _, workWindow, _) = try await workAndHome()
        let model = harness.model
        let favorite = try model.addFavorite(fromTab: workWindow.tabs[0].ref)
        try await model.deleteSpace(work.id)
        await harness.settle()
        #expect(model.store.document.item(favorite.id) != nil)
        // Only the unpinned tab needed the archive: the favorite still leads to its page.
        #expect(await harness.entries().map(\.url) == ["https://docs.example.com/"])
        #expect(harness.chrome.state.allTabs.isEmpty)
    }
}
