import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Build document X3: open a tab, favorite, pinned item or archive entry in another connected
/// browser or Chromium profile, from its menu and from the command bar's Open With.
@MainActor
@Suite("X3 Open in another browser")
struct AdditionsX3Tests {
    @Test("An open Chrome tab can go to Safari or to either Chrome profile; the mini window comes first; no Safari profile")
    func choicesForATab() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let inbox = try setup.ref("Inbox")
        let choices = model.openWithChoices(for: .tab(inbox))
        #expect(choices.first?.target == .miniWindow)
        #expect(choices.map(\.target).contains(.browser(.safari)))
        // Chrome itself is left out (the tab is there already), its profiles are offered.
        #expect(!choices.map(\.target).contains(.browser(.chrome)))
        #expect(choices.map(\.target).contains(.profile(browser: .chrome, directory: "Default")))
        #expect(choices.map(\.target).contains(.profile(browser: .chrome, directory: "Profile 1")))
        #expect(choices.first { $0.target == .profile(browser: .chrome, directory: "Profile 1") }?.title == "Google Chrome: Company")
        #expect(!choices.contains { if case .profile(.safari, _) = $0.target { return true } else { return false } })
        #expect(choices.allSatisfy { !$0.accessibilityLabel.isEmpty })
        // Without the mini window, for a tab's own menu.
        let withoutMini = model.openWithChoices(for: .tab(inbox), includingMiniWindow: false).map(\.target)
        #expect(!withoutMini.contains(.miniWindow))
        #expect(withoutMini == choices.map(\.target).filter { $0 != .miniWindow })
    }

    @Test("A tab whose window is known to be in a profile is not offered that same profile")
    func knownProfileIsLeftOut() async throws {
        let setup = try await TwoSpaces.make()
        // A window Lifeboat opened in a profile is known to be in it.
        let outcome = try await setup.model.open(.address("https://wiki.example.com/"), with: .profile(browser: .chrome, directory: "Profile 1"))
        await setup.harness.settle()
        let wiki = try unwrap(outcome.tab)
        #expect(setup.harness.session.knownProfile(of: wiki) == "Profile 1")
        let targets = setup.model.openWithChoices(for: .tab(wiki)).map(\.target)
        #expect(!targets.contains(.profile(browser: .chrome, directory: "Profile 1")))
        #expect(targets.contains(.profile(browser: .chrome, directory: "Default")))
    }

    @Test("Opening a tab in Safari opens a copy there; the original stays; one Undo closes the copy")
    func openTabElsewhere() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let budget = try setup.ref("Q3 budget")
        setup.harness.safari.resetCalls()
        let outcome = try await model.open(.tab(budget), with: .browser(.safari))
        await setup.harness.settle()
        #expect(setup.opens(setup.harness.safari).map(\.url.absoluteString) == ["https://docs.example.com/spreadsheets/q3"])
        #expect(outcome.place == .browser(.safari, profile: nil))
        #expect(setup.harness.chrome.state.allTabs.contains { $0.ref == budget })
        #expect(model.undoOffer?.title.contains("Safari") == true)
        try await model.undo()
        await setup.harness.settle()
        #expect(!setup.harness.safari.state.allTabs.contains { $0.url == "https://docs.example.com/spreadsheets/q3" })
        #expect(setup.harness.chrome.state.allTabs.contains { $0.ref == budget })
        // The copy was not archived: the page is still open where it came from.
        #expect(await setup.harness.entries().isEmpty)
    }

    @Test("A pinned item and a favorite open in a named Chrome profile; an archive entry opens in Safari")
    func itemsAndArchiveEntries() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let pin = try model.addPinnedItem(url: "https://wiki.example.org/", title: "Wiki", inSpace: setup.home.id)
        let favorite = try model.addFavorite(url: "https://calendar.example.com/", title: "Calendar")
        setup.harness.chrome.resetCalls()
        try await model.open(.item(pin.id), with: .profile(browser: .chrome, directory: "Profile 1"))
        try await model.open(.item(favorite.id), with: .browser(.chrome))
        let requests = setup.opens(setup.harness.chrome)
        #expect(requests.map(\.url.absoluteString) == ["https://wiki.example.org/", "https://calendar.example.com/"])
        #expect(requests.first?.profile == "Profile 1")
        // A pinned item of Home lives in Safari: Safari is not offered, Chrome is.
        let pinChoices = model.openWithChoices(for: .item(pin.id)).map(\.target)
        #expect(!pinChoices.contains(.browser(.safari)))
        #expect(pinChoices.contains(.browser(.chrome)))

        // An archive entry: the tab is closed by hand, then opened again in Safari from the archive.
        let board = try setup.ref("Board")
        setup.harness.chrome.simCloseTab(board)
        await setup.harness.settle()
        let entry = try unwrap(await setup.harness.entries().first { $0.url == "https://tracker.example.com/board" })
        setup.harness.safari.resetCalls()
        try await model.open(.archiveEntry(entry.id), with: .browser(.safari))
        #expect(setup.opens(setup.harness.safari).map(\.url.absoluteString) == ["https://tracker.example.com/board"])
        await #expect(throws: LifeboatError.archiveEntryNotFound) { try await model.open(.archiveEntry("nothing"), with: .browser(.safari)) }
    }

    @Test("Option+Return in the command bar shows the choices, mini window first; Return there opens and closes the bar")
    func commandBarOpenWith() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        _ = try model.addPinnedItem(url: "https://wiki.example.org/", title: "Team wiki", inSpace: setup.work.id)
        await model.openCommandBar()
        model.setCommandBarQuery("team wiki")
        #expect(model.commandBar.selectedResult?.section == .pinned)
        #expect(try model.beginCommandBarOpenWith())
        let menu = try unwrap(model.openWithMenu)
        #expect(menu.isFromCommandBar)
        #expect(menu.title == "Team wiki")
        #expect(menu.choices.first?.target == .miniWindow)
        // Escape closes the chooser only.
        model.cancelOpenWith()
        #expect(model.openWithMenu == nil)
        #expect(model.commandBar.isOpen)

        #expect(try model.beginCommandBarOpenWith())
        let safari = try unwrap(model.openWithMenu?.choices.first { $0.target == .browser(.safari) })
        model.selectOpenWithChoice(id: safari.id)
        model.moveOpenWithSelection(by: 0)
        setup.harness.safari.resetCalls()
        try await model.commitOpenWith()
        #expect(model.openWithMenu == nil)
        #expect(!model.commandBar.isOpen)
        #expect(setup.opens(setup.harness.safari).map(\.url.absoluteString) == ["https://wiki.example.org/"])

        // A row without an address (a command) has no Open With.
        await model.openCommandBar()
        model.setCommandBarQuery("open the archive")
        #expect(try model.beginCommandBarOpenWith() == false)
        #expect(model.openWithMenu == nil)
    }

    @Test("Option+Return on a typed address offers it in every browser; the chooser tracks a browser that goes away")
    func typedAddressAndDisconnect() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        await model.openCommandBar()
        model.setCommandBarQuery("example.org/page")
        #expect(model.commandBar.selectedResult?.section == .web)
        #expect(try model.beginCommandBarOpenWith())
        let targets = try unwrap(model.openWithMenu).choices.map(\.target)
        #expect(targets.contains(.browser(.chrome)) && targets.contains(.browser(.safari)))
        try model.disconnectBrowser(.safari)
        #expect(!(model.openWithMenu?.choices.map(\.target).contains(.browser(.safari)) ?? true))
    }

    @Test("The tab.openInBrowser command shows the choices for the current tab, or opens at once when a browser is named")
    func command() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        #expect(model.canPerform(CommandCatalog.ID.tabOpenInBrowser))
        try await model.perform(CommandCatalog.ID.tabOpenInBrowser)
        let menu = try unwrap(model.openWithMenu)
        #expect(!menu.isFromCommandBar)
        #expect(!menu.choices.contains { $0.target == .miniWindow })
        model.cancelOpenWith()
        setup.harness.safari.resetCalls()
        try await model.perform(CommandCatalog.ID.tabOpenInBrowser, context: CommandContext(browser: .safari))
        #expect(setup.opens(setup.harness.safari).map(\.url.absoluteString) == ["https://mail.example.com/inbox"])
    }

    @Test("Switched off, nothing is offered and opening is refused")
    func switchedOff() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        try model.setModule(.openInBrowser, enabled: false)
        let inbox = try setup.ref("Inbox")
        #expect(model.openWithChoices(for: .tab(inbox)).isEmpty)
        await #expect(throws: LifeboatError.moduleDisabled(.openInBrowser)) { try await model.open(.tab(inbox), with: .browser(.safari)) }
        #expect(!model.canPerform(CommandCatalog.ID.tabOpenInBrowser))
    }
}
