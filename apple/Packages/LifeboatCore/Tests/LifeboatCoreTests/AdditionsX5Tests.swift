import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// Build document X5 as model and settings. Drawing, the trackpad tap and pointer tracking are the UI's.
@MainActor
@Suite("X5 Sidebar comforts")
struct AdditionsX5Tests {
    @Test("Item 1: compact mode is a setting with a command, and survives a restart")
    func compactMode() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        #expect(!harness.model.sidebarComfort.isCompact)
        try await harness.model.perform(CommandCatalog.ID.sidebarToggleCompact)
        #expect(harness.model.sidebarComfort.isCompact)
        #expect(harness.model.settings.compactSidebar)
        try await harness.relaunch()
        #expect(harness.model.sidebarComfort.isCompact)
        try harness.model.toggleCompactSidebar()
        #expect(!harness.model.sidebarComfort.isCompact)
        try harness.model.setModule(.sidebar, enabled: false)
        #expect(!harness.model.canPerform(CommandCatalog.ID.sidebarToggleCompact))
    }

    @Test("Item 2: the sidebar text size is a setting with four steps")
    func textSize() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        #expect(harness.model.sidebarComfort.textSize == .medium)
        #expect(harness.model.sidebarComfort.textScale == 1)
        try harness.model.setSidebarTextSize(.larger)
        #expect(harness.model.sidebarComfort.textSize == .larger)
        #expect(harness.model.sidebarComfort.textScale > 1)
        #expect(SidebarTextSize.allCases.map(\.scale) == SidebarTextSize.allCases.map(\.scale).sorted())
        try harness.model.resetSetting(.sidebarTextSize)
        #expect(harness.model.sidebarComfort.textSize == .medium)
    }

    @Test("Item 3: a collapsed folder's preview lists its items, most recently viewed first, each clickable")
    func folderPreview() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let folder = try model.createFolder(named: "Reading", in: nil, space: setup.work.id)
        let first = try model.addPinnedItem(url: "https://a.example.com/", title: "A", inSpace: setup.work.id, folder: folder.id)
        let second = try model.addPinnedItem(url: "https://b.example.com/", title: "B", inSpace: setup.work.id, folder: folder.id)
        let inner = try model.createFolder(named: "Inner", in: folder.id, space: setup.work.id)
        let third = try model.addPinnedItem(url: "https://c.example.com/", title: "C", inSpace: setup.work.id, folder: inner.id)
        try model.setFolderCollapsed(folder.id, true)
        // Never viewed: sidebar order.
        #expect(model.folderPreview(folder.id)?.rows.map(\.id) == [first.id, second.id, third.id])
        // Open C, then B: B was viewed last.
        try await model.activateItem(third.id)
        await setup.harness.settle()
        setup.harness.clock.advance(120)
        try await model.activateItem(second.id)
        await setup.harness.settle()
        setup.harness.clock.advance(120)
        let preview = try unwrap(model.folderPreview(folder.id))
        #expect(preview.rows.map(\.id) == [second.id, third.id, first.id])
        #expect(preview.accessibilityLabel.contains("3 items"))
        #expect(preview.title == "Reading")
        // A row is clicked like any item.
        try await model.activateItem(preview.rows[2].id)
        #expect(model.session.tab(linkedTo: first.id) != nil)
        // Switched off, there is no preview.
        try model.setFolderHoverPreview(false)
        #expect(model.folderPreview(folder.id) == nil)
    }

    @Test("Item 5: the Space drawer lists Spaces in order with what they hold, and reorders by drag")
    func spaceDrawer() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let third = try model.createSpace(name: "Third", homeBrowser: .chrome)
        var drawer = model.spaceDrawer
        #expect(drawer.map(\.space.name) == ["Work", "Home", "Third"])
        #expect(drawer.first?.isActive == true)
        #expect(drawer.first?.openTabCount == 3)
        #expect(drawer.first?.accessibilityLabel == "Work, current Space, 3 open tabs")
        #expect(drawer.first?.shortcut == Shortcut("Ctrl+1"))
        try model.moveSpace(third.id, before: setup.work.id)
        drawer = model.spaceDrawer
        #expect(drawer.map(\.space.name) == ["Third", "Work", "Home"])
        try model.moveSpace(third.id, before: nil)
        #expect(model.spaces.map(\.name) == ["Work", "Home", "Third"])
        // Adding from the drawer is space.new.
        try await model.perform(CommandCatalog.ID.spaceNew)
        #expect(model.spaces.count == 4)
    }

    @Test("Item 6: wrap-around is an option; without it the ends stay ends")
    func wrapAround() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        #expect(model.sidebarComfort.wrapsSpaces)
        try await model.activateSpace(setup.home.id)
        try await model.activateNextSpace()
        #expect(model.activeSpaceID == setup.work.id)
        try model.setSpaceWrapAround(false)
        #expect(!model.sidebarComfort.wrapsSpaces)
        try await model.activateSpace(setup.home.id)
        try await model.activateNextSpace()
        #expect(model.activeSpaceID == setup.home.id)
        try await model.activateSpace(setup.work.id)
        try await model.activatePreviousSpace()
        #expect(model.activeSpaceID == setup.work.id)
    }

    @Test("Item 8: edge reveal is a setting that puts Accessibility among the access in use, and explains why")
    func edgeReveal() async throws {
        let harness = try Harness()
        try await harness.connectBoth()
        #expect(!harness.model.optionalAccessInUse.contains(.accessibilityForEdgeReveal))
        try harness.model.setSidebarEdgeReveal(true)
        #expect(harness.model.sidebarComfort.edgeReveal)
        #expect(harness.model.optionalAccessInUse.contains(.accessibilityForEdgeReveal))
        #expect(SidebarComfort.edgeRevealExplanation.contains("Accessibility"))
        try harness.model.setSidebarEdgeReveal(false)
        #expect(!harness.model.optionalAccessInUse.contains(.accessibilityForEdgeReveal))
    }

    @Test("Item 9: a collapsed folder still shows the item whose tab is active")
    func collapsedFolderShowsActiveItem() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let folder = try model.createFolder(named: "Projects", in: nil, space: setup.work.id)
        let inner = try model.createFolder(named: "Deep", in: folder.id, space: setup.work.id)
        _ = try model.addPinnedItem(url: "https://a.example.com/", title: "Alpha", inSpace: setup.work.id, folder: folder.id)
        let beta = try model.addPinnedItem(url: "https://b.example.com/", title: "Beta", inSpace: setup.work.id, folder: inner.id)
        try model.setFolderCollapsed(folder.id, true)
        #expect(setup.harness.pinnedTitles == ["Projects"])
        try await model.activateItem(beta.id)
        await setup.harness.settle()
        guard case .folder(let row) = try unwrap(model.sidebar.pinned.first) else { return }
        #expect(row.isCollapsed)
        #expect(row.activeItem?.id == beta.id)
        #expect(row.visibleChildren.count == 1)
        // The row shows the open tab's title, as every open item's row does.
        #expect(model.sidebar.flattenedPinned.map(\.id) == [folder.id, beta.id])
        #expect(row.accessibilityLabel.contains("holds the current tab, \(row.activeItem?.title ?? "?")"))
        // Expanded, every row shows as before.
        try model.setFolderCollapsed(folder.id, false)
        #expect(model.sidebar.flattenedPinned.count == 4)
    }

    @Test("Item 10: deleting a folder moves its contents up in its place; with its items it is one action; one Undo restores either")
    func deletingFolders() async throws {
        let setup = try await TwoSpaces.make()
        let model = setup.model
        let before = try model.addPinnedItem(url: "https://first.example.com/", title: "First", inSpace: setup.work.id)
        let folder = try model.createFolder(named: "Box", in: nil, space: setup.work.id)
        let after = try model.addPinnedItem(url: "https://last.example.com/", title: "Last", inSpace: setup.work.id)
        _ = try model.addPinnedItem(url: "https://one.example.com/", title: "One", inSpace: setup.work.id, folder: folder.id)
        let sub = try model.createFolder(named: "Sub", in: folder.id, space: setup.work.id)
        _ = try model.addPinnedItem(url: "https://two.example.com/", title: "Two", inSpace: setup.work.id, folder: sub.id)
        #expect(setup.harness.pinnedTitles == ["First", "Box", "One", "Sub", "Two", "Last"])
        let items = model.store.document.items

        try model.deleteFolder(folder.id)
        #expect(setup.harness.pinnedTitles == ["First", "One", "Sub", "Two", "Last"])
        #expect(model.store.document.item(sub.id)?.parentId == nil)
        #expect(model.undoOffer?.title == "Delete folder “Box”")
        try await model.undo()
        #expect(Set(model.store.document.items.map(\.id)) == Set(items.map(\.id)))
        #expect(setup.harness.pinnedTitles == ["First", "Box", "One", "Sub", "Two", "Last"])

        // An open tab of an item inside stays open when the folder and its items go.
        let one = try unwrap(model.store.document.items.first { $0.title == "One" })
        try await model.activateItem(one.id)
        await setup.harness.settle()
        let tabs = model.session.allTabs.count
        try model.deleteFolderAndItems(folder.id)
        #expect(setup.harness.pinnedTitles == ["First", "Last"])
        #expect(model.undoOffer?.title == "Delete folder “Box” and 3 items")
        #expect(model.session.allTabs.count == tabs)
        try await model.undo()
        #expect(model.sidebar.flattenedPinned.map(\.id) == [before.id, folder.id, one.id, sub.id] + [model.store.document.items.first { $0.title == "Two" }?.id ?? "", after.id])
        #expect(model.session.tab(linkedTo: one.id) != nil)
        _ = (before, after)
        // Only a folder can be deleted this way.
        #expect(throws: LifeboatError.self) { try model.deleteFolder(before.id) }
    }
}
