import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Build document X9 items 1, 3, 4, 6 and 7.
@MainActor
@Suite("X9 Recent tabs, several tabs at once, Clear, tab steps, guide")
struct AdditionsX9Tests {
    // MARK: Item 1: the recent-tab picker

    @Test("Item 1: the picker lists every browser's and Space's tabs, most recent first; a tap returns to the previous tab")
    func recentTabPicker() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let inbox = try setup.ref("Inbox"), budget = try setup.ref("Q3 budget"), recipes = try setup.ref("Recipes")
        // Use Q3 budget, then Recipes in Safari (another Space and browser), then come back to Inbox.
        try await model.bringForward(budget)
        try await model.bringForward(recipes)
        try await model.bringForward(inbox)
        await setup.harness.settle()

        try model.beginRecentTabPicker()
        var picker = try unwrap(model.recentTabPicker)
        #expect(picker.rows.first?.ref == inbox)
        #expect(picker.rows.first?.isCurrent == true)
        #expect(Array(picker.rows.prefix(3).map(\.ref)) == [inbox, recipes, budget])
        #expect(picker.rows.count == 4)
        #expect(picker.selectedRow?.ref == recipes)
        #expect(picker.rows[1].spaceName == "Home")
        #expect(picker.rows[1].browserName == "Safari")
        #expect(picker.rows[1].accessibilityLabel == "Recipes, Home, Safari")

        // Repeating the key walks back; it comes round at the end.
        model.advanceRecentTabPicker()
        #expect(model.recentTabPicker?.selectedRow?.ref == budget)
        model.advanceRecentTabPicker(by: -1)
        #expect(model.recentTabPicker?.selectedRow?.ref == recipes)
        model.advanceRecentTabPicker(by: 3)
        #expect(model.recentTabPicker?.selectedRow?.ref == inbox)
        model.selectRecentTab(budget)

        // Releasing the modifier switches, with the Space.
        #expect(try await model.commitRecentTabPicker() == budget)
        await setup.harness.settle()
        #expect(model.recentTabPicker == nil)
        #expect(model.currentTab?.ref == budget)
        #expect(model.activeSpaceID == setup.work.id)

        // One tap of the command and a release: back to Inbox.
        try await model.perform(CommandCatalog.ID.tabShowRecent)
        #expect(model.recentTabPicker?.selectedRow?.ref == inbox)
        try await model.perform(CommandCatalog.ID.tabShowRecent)
        picker = try unwrap(model.recentTabPicker)
        #expect(picker.selection == 2)
        model.cancelRecentTabPicker()
        #expect(model.recentTabPicker == nil)
        #expect(model.currentTab?.ref == budget)

        // A tab that closes while the picker shows leaves it.
        try model.beginRecentTabPicker()
        setup.harness.safari.simCloseTab(recipes)
        await setup.harness.settle()
        #expect(model.recentTabPicker?.rows.contains { $0.ref == recipes } == false)
        model.cancelRecentTabPicker()

        // Switched off, there is no picker.
        try model.setModule(.recentTabs, enabled: false)
        #expect(throws: LifeboatError.moduleDisabled(.recentTabs)) { try model.beginRecentTabPicker() }
    }

    // MARK: Item 3: several tabs at once

    func openMore(_ setup: TwoSpaces) async throws -> [TabRef] {
        for (title, url) in [("Wiki", "https://wiki.example.com/"), ("Chat", "https://chat.example.com/"), ("Maps", "https://maps.example.com/")] {
            setup.harness.chrome.simOpenTab(in: setup.workWindow.ref, title: title, url: url, activate: false)
        }
        await setup.harness.settle()
        return setup.model.tabOrder(in: setup.work.id)
    }

    @Test("Item 3: Command-click and Shift-click select open tabs, also ones that are not next to each other")
    func selecting() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let order = try await openMore(setup)
        #expect(order.count == 6)
        model.selectTab(order[1])
        #expect(model.selection.tabs == [order[1]])
        model.selectTab(order[4], .toggle)
        #expect(model.selection.tabs == [order[1], order[4]])
        model.selectTab(order[1], .toggle)
        #expect(model.selection.tabs == [order[4]])
        // Command-click left the anchor on order[1]: Shift-click extends from there and keeps what Command added.
        model.selectTab(order[2], .extend)
        #expect(model.selection.tabs == [order[1], order[2], order[4]])
        // A second Shift-click replaces the first one's range.
        model.selectTab(order[3], .extend)
        #expect(model.selection.tabs == [order[1], order[2], order[3], order[4]])
        model.selectTab(order[2], .extend)
        #expect(model.selection.tabs == [order[1], order[2], order[4]])
        model.selectTab(order[0], .toggle)
        #expect(model.selection.tabs == [order[0], order[1], order[2], order[4]])
        #expect(model.actionTargets(for: order[2]) == model.selection.tabs)
        #expect(model.actionTargets(for: order[5]) == [order[5]])
        try await model.perform(CommandCatalog.ID.sidebarSelectAll)
        #expect(model.selection.tabs == order)
        model.clearSelection()
        #expect(model.selection.isEmpty)
        // A tab that closes leaves the selection.
        model.selectTab(order[5])
        setup.harness.chrome.simCloseTab(order[5])
        await setup.harness.settle()
        #expect(model.selection.isEmpty)
        try model.setModule(.multiSelect, enabled: false)
        model.selectTab(order[1])
        #expect(model.selection.isEmpty)
    }

    @Test("Item 3: pin, move, close and open-in-browser act on all selected tabs in order, and one Undo reverses each")
    func bulkActions() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let order = try await openMore(setup)
        let items = model.store.document.items.count

        // Pin two non-adjacent tabs.
        model.selectTab(order[1])
        model.selectTab(order[3], .toggle)
        let pinned = try model.pinSelection()
        #expect(pinned.map(\.title) == ["Q3 budget", "Wiki"])
        #expect(model.undoOffer?.title == "Pin 2 tabs")
        #expect(model.selection.isEmpty)
        try await model.undo()
        #expect(model.store.document.items.count == items)
        #expect(model.session.tab(order[1])?.itemId == nil)

        // Move three to Home (Safari): copies open there, the originals close; one Undo brings them back.
        model.selectTab(order[3])
        model.selectTab(order[5], .extend)
        setup.harness.safari.resetCalls()
        try await model.moveSelection(toSpace: setup.home.id)
        await setup.harness.settle()
        #expect(setup.opens(setup.harness.safari).map(\.url.absoluteString)
            == ["https://wiki.example.com/", "https://chat.example.com/", "https://maps.example.com/"])
        #expect(model.undoOffer?.title == "Move 3 tabs to “Home”")
        try await model.undo()
        await setup.harness.settle()
        #expect(model.session.openTabs(in: setup.work.id).count == 6)
        #expect(!model.session.openTabs(in: setup.home.id).contains { $0.url == "https://wiki.example.com/" })

        // Close three: archived, then one Undo reopens all of them.
        let now = model.tabOrder(in: setup.work.id)
        model.selectTab(now[3])
        model.selectTab(now[5], .extend)
        let closed = try await model.closeSelection()
        await setup.harness.settle()
        #expect(closed == 3)
        #expect(await setup.harness.entries().count == 3)
        #expect(model.undoOffer?.title == "Close 3 tabs")
        try await model.undo()
        await setup.harness.settle()
        #expect(model.session.openTabs(in: setup.work.id).count == 6)
        #expect(await setup.harness.entries().isEmpty)

        // Open two in Safari at once, as one action.
        let again = model.tabOrder(in: setup.work.id)
        model.selectTab(again[0])
        model.selectTab(again[1], .extend)
        setup.harness.safari.resetCalls()
        let outcomes = try await model.openSelection(with: .browser(.safari))
        #expect(outcomes.count == 2)
        #expect(setup.opens(setup.harness.safari).count == 2)
        #expect(model.undoOffer?.title == "Open 2 tabs in Safari")
    }

    // MARK: Item 4: Clear says what it will do

    @Test("Item 4: with more than a handful of tabs Clear names how many it will archive, and Undo reopens every one")
    func clearSaysWhatItWillDo() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        _ = try await openMore(setup)
        for index in 0..<3 {
            setup.harness.chrome.simOpenTab(in: setup.workWindow.ref, title: "Extra \(index)", url: "https://x\(index).example.com/", activate: false)
        }
        await setup.harness.settle()
        // 9 tabs, the one showing stays: 8 to archive.
        let request = try unwrap(try await model.requestClear())
        #expect(request.count == 8)
        #expect(request.needsConfirmation)
        #expect(request.message.hasPrefix("Clear will archive and close 8 tabs in Work."))
        #expect(request.confirmTitle == "Clear 8 tabs")
        #expect(model.clearRequest == request)
        #expect(model.session.openTabs(in: setup.work.id).count == 9)
        // Cancel changes nothing.
        model.cancelClear()
        #expect(model.clearRequest == nil)
        #expect(model.session.openTabs(in: setup.work.id).count == 9)

        let second = try unwrap(try await model.requestClear())
        #expect(try await model.confirmClear(second) == 8)
        await setup.harness.settle()
        #expect(model.session.openTabs(in: setup.work.id).count == 1)
        #expect(await setup.harness.entries().count == 8)
        await #expect(throws: LifeboatError.confirmationExpired) { try await model.confirmClear(second) }

        try await model.undo()
        await setup.harness.settle()
        #expect(model.session.openTabs(in: setup.work.id).count == 9)
        #expect(await setup.harness.entries().isEmpty)
        // Every page is back in Work's window.
        #expect(setup.harness.chrome.state.windows.first { $0.ref == setup.workWindow.ref }?.tabs.count == 9)
    }

    @Test("Item 4: a handful of tabs or fewer clears at once; a request whose count changed is refused")
    func clearSmallAndStale() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        #expect(model.clearPreview()?.count == 2)
        #expect(model.clearPreview()?.needsConfirmation == false)
        #expect(try await model.requestClear() == nil)
        await setup.harness.settle()
        #expect(model.session.openTabs(in: setup.work.id).count == 1)
        try await model.undo()
        await setup.harness.settle()

        _ = try await openMore(setup)
        for index in 0..<2 {
            setup.harness.chrome.simOpenTab(in: setup.workWindow.ref, title: "Extra \(index)", url: "https://x\(index).example.com/", activate: false)
        }
        await setup.harness.settle()
        let request = try unwrap(try await model.requestClear())
        setup.harness.chrome.simCloseTab(try unwrap(model.tabOrder(in: setup.work.id).last))
        await setup.harness.settle()
        await #expect(throws: LifeboatError.confirmationExpired) { try await model.confirmClear(request) }
        #expect(model.session.openTabs(in: setup.work.id).count == request.count)
    }

    // MARK: Item 6: moving within a Space

    @Test("Item 6: next and previous tab in the Space follow the sidebar's order and come round; one toggle pins and unpins")
    func stepsAndTogglePin() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let inbox = try setup.ref("Inbox"), budget = try setup.ref("Q3 budget"), board = try setup.ref("Board")
        // Pin Board: it moves above the open tabs in the sidebar's order.
        try model.pinTab(board)
        #expect(model.tabOrder(in: setup.work.id) == [board, inbox, budget])
        #expect(try await model.activateNextTabInSpace() == budget)
        await setup.harness.settle()
        try await model.perform(CommandCatalog.ID.tabNextInSpace)
        await setup.harness.settle()
        #expect(model.session.activeTab(in: setup.work.id)?.ref == board)
        try await model.perform(CommandCatalog.ID.tabPreviousInSpace)
        await setup.harness.settle()
        #expect(model.session.activeTab(in: setup.work.id)?.ref == budget)
        // Tabs of other Spaces are never stepped to.
        #expect(!model.tabOrder(in: setup.work.id).contains(try setup.ref("Recipes")))

        // The toggle: Q3 budget is showing and not pinned.
        #expect(try model.togglePin() == true)
        #expect(model.session.tab(budget)?.itemId != nil)
        try await model.perform(CommandCatalog.ID.tabTogglePin)
        #expect(model.session.tab(budget)?.itemId == nil)
        #expect(model.session.tab(budget) != nil)
    }

    // MARK: Item 7: the first-run guide

    @Test("Item 7: the guide ticks itself off, can be dismissed, and comes back from settings with its ticks")
    func guide() async throws {
        let harness = try Harness()
        await harness.model.start()
        #expect(!harness.model.guide.isVisible)
        try await harness.model.connectBrowser(.chrome)
        try harness.model.finishSetup()
        await harness.settle()
        let model = harness.model
        #expect(model.guide.isVisible)
        #expect(model.guide.items.map(\.step) == [.makeSpace, .pinTab, .openCommandBar, .importFromArc])
        #expect(model.guide.completedCount == 0)
        #expect(model.guide.progress == "0 of 4 done")

        _ = try model.createSpace(name: "Reading", homeBrowser: .chrome)
        #expect(model.guide.items.first { $0.step == .makeSpace }?.isDone == true)
        _ = try model.addFavorite(url: "https://mail.example.com/", title: "Mail")
        #expect(model.guide.items.first { $0.step == .pinTab }?.isDone == true)
        await model.openCommandBar()
        model.closeCommandBar()
        #expect(model.guide.items.first { $0.step == .openCommandBar }?.isDone == true)
        #expect(model.guide.items.first { $0.step == .pinTab }?.accessibilityLabel == "Pin a tab, done")

        // A tick stays: deleting the favorite does not take it back.
        try model.deleteItem(try unwrap(model.store.document.favorites.first).id)
        #expect(model.guide.items.first { $0.step == .pinTab }?.isDone == true)

        model.dismissGuide()
        #expect(!model.guide.isVisible)
        #expect(model.guide.isDismissed)
        try await harness.relaunch()
        #expect(!harness.model.guide.isVisible)
        try await harness.model.perform(CommandCatalog.ID.helpGuide)
        #expect(harness.model.guide.isVisible)
        #expect(harness.model.guide.completedCount == 3)

        // Importing from Arc ticks the last one.
        _ = await harness.model.beginArcImport(from: .file(Fixtures.url("arc/simple.json")))
        _ = await harness.model.confirmArcImport()
        #expect(harness.model.guide.isComplete)

        harness.model.resetGuide()
        #expect(harness.model.guide.isVisible)
        // Reset unticks, but what is plainly done (Spaces made, pins kept) ticks again at once.
        #expect(harness.model.guide.items.first { $0.step == .openCommandBar }?.isDone == false)
        try harness.model.setModule(.guide, enabled: false)
        #expect(!harness.model.guide.isVisible)
    }
}
