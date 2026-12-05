import BrowserDriverKit
import CoreGraphics
import LifeboatCore
import Testing
@testable import LifeboatUI

/// The rules for where a dragged row lands, and the keyboard's way of making the same moves.
/// The demo's Work Space is the fixture: Planning > (Q3 roadmap, Sprint board, Budget > (Q3 budget,
/// Headcount plan, Vendors)), Design system, Pull requests, On call (folded), Team wiki.
@Suite("Sidebar drag and drop")
@MainActor
struct SidebarDropTests {
    private func fixture(_ body: @MainActor (DemoWorld, SidebarLayout) async throws -> Void) async throws {
        try await withWorld(.snapshot) { world in
            try await body(world, SidebarLayout.build(tree: world.model.sidebar, width: 260))
        }
    }

    @Test("over a pinned row: the top half means before it, the bottom half after it")
    func halves() async throws {
        try await fixture { world, layout in
            let wiki = try #require(world.pinnedItem("Team wiki"))
            let design = try #require(world.pinnedItem("Design system"))
            let pulls = try #require(world.pinnedItem("Pull requests"))
            let row = try #require(layout.entry(.item(design.id)))
            let payload = SidebarDragPayload.item(wiki.id, isFavorite: false)

            let top = try #require(SidebarDropResolver.proposal(for: payload, at: CGPoint(x: 100, y: row.y + 3), in: layout))
            #expect(top.target == .pinned(folder: nil, before: design.id))
            #expect(top.indicator == .line(y: row.y, inset: layout.leadingInset(for: row)))

            let bottom = try #require(SidebarDropResolver.proposal(for: payload, at: CGPoint(x: 100, y: row.maxY - 3), in: layout))
            #expect(bottom.target == .pinned(folder: nil, before: pulls.id))
            #expect(bottom.indicator == .line(y: row.maxY, inset: layout.leadingInset(for: row)))
        }
    }

    @Test("a row dropped on its own spot goes nowhere")
    func ownSpot() async throws {
        try await fixture { world, layout in
            let design = try #require(world.pinnedItem("Design system"))
            let pulls = try #require(world.pinnedItem("Pull requests"))
            let own = try #require(layout.entry(.item(design.id)))
            let next = try #require(layout.entry(.item(pulls.id)))
            let payload = SidebarDragPayload.item(design.id, isFavorite: false)
            #expect(SidebarDropResolver.proposal(for: payload, at: CGPoint(x: 100, y: own.midY - 4), in: layout) == nil)
            #expect(SidebarDropResolver.proposal(for: payload, at: CGPoint(x: 100, y: own.midY + 4), in: layout) == nil)
            // Just above the row that follows it is also where it already is.
            #expect(SidebarDropResolver.proposal(for: payload, at: CGPoint(x: 100, y: next.y + 2), in: layout) == nil)
        }
    }

    @Test("on a folder heading an item or a tab goes into the folder")
    func intoFolder() async throws {
        try await fixture { world, layout in
            let planning = try #require(world.folder("Planning"))
            let heading = try #require(layout.entry(.folder(planning.id)))
            let tab = try #require(world.model.sidebar.open.first?.tab)
            for y in [heading.y + 2, heading.midY, heading.maxY - 2] {
                let proposal = try #require(SidebarDropResolver.proposal(for: .tab(tab), at: CGPoint(x: 120, y: y), in: layout))
                #expect(proposal.target == .pinned(folder: planning.id, before: nil))
                #expect(proposal.indicator == .folder(planning.id))
            }
        }
    }

    @Test("a folder goes before another heading in its top third and into it lower down, never deeper than three levels")
    func foldersOnFolders() async throws {
        try await fixture { world, layout in
            let planning = try #require(world.folder("Planning"))
            let budget = try #require(world.folder("Budget"))
            let onCall = try #require(world.folder("On call"))
            let vendors = try #require(world.folder("Vendors"))
            let planningRow = try #require(layout.entry(.folder(planning.id)))
            let budgetRow = try #require(layout.entry(.folder(budget.id)))
            let vendorsRow = try #require(layout.entry(.folder(vendors.id)))
            let carried = SidebarDragPayload.folder(onCall.id, levels: 1)

            let before = try #require(SidebarDropResolver.proposal(for: carried, at: CGPoint(x: 100, y: planningRow.y + 3), in: layout))
            #expect(before.target == .pinned(folder: nil, before: planning.id))
            let into = try #require(SidebarDropResolver.proposal(for: carried, at: CGPoint(x: 100, y: planningRow.maxY - 4), in: layout))
            #expect(into.target == .pinned(folder: planning.id, before: nil))
            // Budget is at the second level: a one-level folder still fits inside it.
            let second = try #require(SidebarDropResolver.proposal(for: carried, at: CGPoint(x: 100, y: budgetRow.maxY - 4), in: layout))
            #expect(second.target == .pinned(folder: budget.id, before: nil))
            // Vendors is at the third level: nothing can nest inside it.
            #expect(SidebarDropResolver.proposal(for: carried, at: CGPoint(x: 100, y: vendorsRow.maxY - 4), in: layout) == nil)
            // A folder that carries three levels cannot go inside anything.
            let whole = SidebarDragPayload.folder(planning.id, levels: 3)
            let onCallRow = try #require(layout.entry(.folder(onCall.id)))
            #expect(SidebarDropResolver.proposal(for: whole, at: CGPoint(x: 100, y: onCallRow.maxY - 4), in: layout) == nil)
            // A folder never goes into itself or into the Favorites grid.
            #expect(SidebarDropResolver.proposal(for: SidebarDragPayload.folder(budget.id, levels: 2),
                                                 at: CGPoint(x: 100, y: vendorsRow.midY), in: layout) == nil)
            let grid = try #require(layout.favoritesFrame)
            #expect(SidebarDropResolver.proposal(for: carried, at: CGPoint(x: grid.midX, y: grid.midY), in: layout) == nil)
        }
    }

    @Test("the divider: its upper half ends the Pinned zone, below it a pinned item is unpinned and a tab stays put")
    func divider() async throws {
        try await fixture { world, layout in
            let divider = try #require(layout.dividerEntry)
            let tab = try #require(world.model.sidebar.open.first?.tab)
            let design = try #require(world.pinnedItem("Design system"))

            let pin = try #require(SidebarDropResolver.proposal(for: .tab(tab), at: CGPoint(x: 100, y: divider.y + 3), in: layout))
            #expect(pin.target == .pinned(folder: nil, before: nil))
            #expect(SidebarDropResolver.proposal(for: .tab(tab), at: CGPoint(x: 100, y: divider.maxY + 50), in: layout) == nil)

            let unpin = try #require(SidebarDropResolver.proposal(for: .item(design.id, isFavorite: false),
                                                                   at: CGPoint(x: 100, y: divider.maxY + 50), in: layout))
            #expect(unpin.target == .open)
            #expect(unpin.indicator == .openZone)
            // A folder cannot become an open tab.
            let onCall = try #require(world.folder("On call"))
            #expect(SidebarDropResolver.proposal(for: .folder(onCall.id, levels: 1),
                                                 at: CGPoint(x: 100, y: divider.maxY + 50), in: layout) == nil)
        }
    }

    @Test("the Favorites grid takes a tab at the nearest position, and its lower margin belongs to Pinned")
    func favorites() async throws {
        try await fixture { world, layout in
            let grid = try #require(layout.favoritesFrame)
            let favorites = world.model.sidebar.favorites
            let tab = try #require(world.model.sidebar.open.first?.tab)
            let second = try #require(layout.favoriteFrame(at: 1))

            let left = try #require(SidebarDropResolver.proposal(for: .tab(tab), at: CGPoint(x: second.minX + 3, y: second.midY), in: layout))
            #expect(left.target == .favorites(before: favorites[1].id))
            #expect(left.indicator == .favoriteSlot(1))
            let right = try #require(SidebarDropResolver.proposal(for: .tab(tab), at: CGPoint(x: second.maxX - 3, y: second.midY), in: layout))
            #expect(right.target == .favorites(before: favorites[2].id))

            // Past the last tile: at the end.
            let end = try #require(SidebarDropResolver.proposal(for: .tab(tab), at: CGPoint(x: grid.maxX - 2, y: grid.maxY - 2), in: layout))
            #expect(end.target == .favorites(before: nil))

            // The upper half of the margin under the grid still counts as the grid ...
            let margin = layout.metrics.favoritesBottomMargin
            let upper = SidebarDropResolver.proposal(for: .tab(tab), at: CGPoint(x: grid.midX, y: grid.maxY + margin * 0.25), in: layout)
            if case .favorites? = upper?.target {} else { Issue.record("the upper margin should belong to Favorites") }
            // ... and the lower half to the top of Pinned.
            let lower = try #require(SidebarDropResolver.proposal(for: .tab(tab), at: CGPoint(x: grid.midX, y: grid.maxY + margin * 0.75), in: layout))
            #expect(lower.target == .pinned(folder: nil, before: world.model.sidebar.pinned.first?.id))

            // A favorite dropped on itself goes nowhere.
            let own = try #require(layout.favoriteFrame(at: 2))
            #expect(SidebarDropResolver.proposal(for: .item(favorites[2].id, isFavorite: true),
                                                 at: CGPoint(x: own.midX - 4, y: own.midY), in: layout) == nil)
        }
    }

    @Test("a full Favorites grid takes no more")
    func fullGrid() async throws {
        try await fixture { world, _ in
            for index in 0..<4 {
                _ = try world.model.addFavorite(url: "https://extra\(index).example/", title: "Extra \(index)")
            }
            await world.settle()
            #expect(world.model.sidebar.favorites.count == 12)
            let layout = SidebarLayout.build(tree: world.model.sidebar, width: 260)
            let grid = try #require(layout.favoritesFrame)
            let tab = try #require(world.model.sidebar.open.first?.tab)
            let design = try #require(world.pinnedItem("Design system"))
            #expect(SidebarDropResolver.proposal(for: .tab(tab), at: CGPoint(x: grid.midX, y: grid.midY), in: layout) == nil)
            #expect(SidebarDropResolver.proposal(for: .item(design.id, isFavorite: false), at: CGPoint(x: grid.midX, y: grid.midY), in: layout) == nil)
            // Reordering inside the full grid is still allowed.
            let favorites = world.model.sidebar.favorites
            let first = try #require(layout.favoriteFrame(at: 0))
            let move = SidebarDropResolver.proposal(for: .item(favorites[5].id, isFavorite: true),
                                                    at: CGPoint(x: first.minX + 2, y: first.midY), in: layout)
            #expect(move?.target == .favorites(before: favorites[0].id))
        }
    }

    // MARK: The keyboard's equivalent of every drag

    @Test("moving a pinned row down with the keyboard steps through every place a drag could put it")
    func keyboardSteps() async throws {
        try await fixture { world, layout in
            let tree = world.model.sidebar
            let design = try #require(world.pinnedItem("Design system"))
            let payload = SidebarDragPayload.item(design.id, isFavorite: false)
            let targets = SidebarMoveStepper.targets(for: payload, in: layout, tree: tree)
            // Favorites first (eight tiles and the end), then Pinned in display order, then Open.
            #expect(targets.prefix(9).allSatisfy { if case .favorites = $0 { return true } else { return false } })
            #expect(targets.last == .open)
            #expect(Set(targets.map { String(describing: $0) }).count == targets.count, "no place is listed twice")
            let here = try #require(SidebarMoveStepper.current(of: payload, tree: tree))
            #expect(targets.contains(here))
            // Folded folders are stepped over, open ones are stepped into.
            let onCall = try #require(world.folder("On call"))
            let planning = try #require(world.folder("Planning"))
            #expect(!targets.contains(.pinned(folder: onCall.id, before: nil)))
            #expect(targets.contains(.pinned(folder: planning.id, before: nil)))
        }
    }

    @Test("Option-Down and Option-Up move the row the keyboard is on, one place at a time")
    func keyboardMoves() async throws {
        try await withWorld(.snapshot) { world in
            let state = SidebarViewState(model: world.model)
            _ = state.layout(forWidth: 260)
            let design = try #require(world.pinnedItem("Design system"))
            let pulls = try #require(world.pinnedItem("Pull requests"))
            @MainActor func topLevel() -> [String] {
                world.model.sidebar.pinned.map { node in
                    switch node {
                    case .item(let row): return row.title
                    case .folder(let row): return row.title
                    }
                }
            }
            #expect(topLevel() == ["Planning", "Design system", "Pull requests", "On call", "Team wiki"])

            state.focus = .item(design.id)
            await state.moveFocused(by: 1)
            #expect(topLevel() == ["Planning", "Pull requests", "Design system", "On call", "Team wiki"])
            await state.moveFocused(by: -1)
            #expect(topLevel() == ["Planning", "Design system", "Pull requests", "On call", "Team wiki"])

            // Up once more takes it into the folder above, at its end.
            await state.moveFocused(by: -1)
            let planning = try #require(world.folder("Planning"))
            #expect(planning.children.last?.id == design.id)
            #expect(topLevel() == ["Planning", "Pull requests", "On call", "Team wiki"])

            // An open tab moved up is pinned at the end of the Pinned zone.
            let tab = try #require(world.model.sidebar.open.last)
            state.focus = .tab(tab.source)
            await state.moveFocused(by: -1)
            await world.settle()
            #expect(topLevel().last == tab.title)
            #expect(!world.openTitles.contains(tab.title))

            // The last pinned row moved down is unpinned again.
            let pinned = try #require(world.pinnedItem(tab.title))
            state.focus = .item(pinned.id)
            await state.moveFocused(by: 1)
            await world.settle()
            #expect(world.pinnedItem(tab.title) == nil)
            #expect(world.openTitles.contains(tab.title))
            _ = pulls
        }
    }

    @Test("a drag shows where it will land, and letting go does it")
    func dragLifecycle() async throws {
        try await withWorld(.snapshot) { world in
            let state = SidebarViewState(model: world.model)
            var taps = 0
            state.feedback = { taps += 1 }
            let layout = state.layout(forWidth: 260)
            let tab = try #require(world.openRow("Launch checklist"))
            let planning = try #require(world.folder("Planning"))
            let start = try #require(layout.entry(.tab(tab.source)))
            let heading = try #require(layout.entry(.folder(planning.id)))

            state.dragChanged(.tab(tab.source), to: CGPoint(x: 100, y: start.midY))
            #expect(state.drag?.title == "Launch checklist")
            #expect(state.drag?.proposal == nil, "over its own place nothing is proposed")
            state.dragChanged(.tab(tab.source), to: CGPoint(x: 100, y: heading.midY))
            #expect(state.drag?.proposal?.indicator == .folder(planning.id))
            #expect(taps == 1, "one tap when the landing place changes")
            state.dragChanged(.tab(tab.source), to: CGPoint(x: 104, y: heading.midY + 1))
            #expect(taps == 1)

            await state.dragEnded()
            await world.settle()
            #expect(state.drag == nil)
            let filed = try #require(world.folder("Planning"))
            #expect(filed.children.contains { if case .item(let row) = $0 { return row.title == "Launch checklist" } else { return false } })
            #expect(!world.openTitles.contains("Launch checklist"))

            // Escape during a drag changes nothing.
            let other = try #require(world.openRow("Flaky test dashboard"))
            let before = world.model.sidebar
            state.dragChanged(.tab(other.source), to: CGPoint(x: 100, y: heading.midY))
            state.dragCancelled()
            #expect(state.drag == nil)
            #expect(world.model.sidebar == before)
        }
    }
}
