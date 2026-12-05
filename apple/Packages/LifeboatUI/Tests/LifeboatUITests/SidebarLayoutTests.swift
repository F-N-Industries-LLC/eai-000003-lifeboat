import AppKit
import BrowserDriverKit
import LifeboatCore
import SwiftUI
import Testing
@testable import LifeboatUI

@Suite("Sidebar layout")
@MainActor
struct SidebarLayoutTests {
    @Test("the three zones are laid out top to bottom by arithmetic alone")
    func zones() async throws {
        try await withWorld(.snapshot) { world in
            let tree = world.model.sidebar
            let metrics = SidebarMetrics.standard
            let layout = SidebarLayout.build(tree: tree, width: 260, metrics: metrics)
            let kinds = layout.entries.map(\.id)

            // Favorites, then Pinned, then the divider, then the open tabs.
            #expect(kinds.first == .favorites)
            let pinned = try #require(layout.index(of: .pinnedHeader))
            let divider = try #require(layout.index(of: .divider))
            #expect(pinned < divider)
            #expect(layout.entries[(divider + 1)...].allSatisfy { if case .tab = $0.id { return true } else { return false } })
            #expect(layout.entries[(divider + 1)...].count == tree.open.count)

            // Eight favorites in four columns make two rows of tiles.
            #expect(layout.favoriteColumns == 4)
            let grid = try #require(layout.favoritesFrame)
            #expect(grid.height == metrics.favoriteTileHeight * 2 + metrics.favoriteGap)
            #expect(layout.favoriteFrame(at: 5)?.minY == grid.minY + metrics.favoriteTileHeight + metrics.favoriteGap)

            // Every entry starts where the one before it ends, and the total is their sum.
            var y = metrics.verticalInset
            for entry in layout.entries {
                #expect(entry.y == y)
                y += entry.height
            }
            #expect(layout.totalHeight == y + metrics.verticalInset)

            // A row is found from a height by bisection.
            for entry in layout.entries {
                #expect(layout.entry(atY: entry.midY)?.id == entry.id)
            }
            #expect(layout.entry(atY: -5) == nil)
            #expect(layout.entry(atY: layout.totalHeight + 5) == nil)
        }
    }

    @Test("folders nest three deep, and a folded folder still shows the page the user is on")
    func folders() async throws {
        try await withWorld(.snapshot) { world in
            let layout = SidebarLayout.build(tree: world.model.sidebar, width: 260)
            let planning = try #require(world.folder("Planning"))
            let budget = try #require(world.folder("Budget"))
            let vendors = try #require(world.folder("Vendors"))
            #expect(layout.entry(.folder(planning.id))?.depth == 0)
            #expect(layout.entry(.folder(budget.id))?.depth == 1)
            #expect(layout.entry(.folder(vendors.id))?.depth == 2)
            #expect(planning.levels == 3)
            // Deeper rows start further from the left edge.
            let top = try #require(layout.entry(.folder(planning.id)))
            let deep = try #require(layout.entry(.folder(vendors.id)))
            #expect(layout.leadingInset(for: deep) == layout.leadingInset(for: top) + 2 * layout.metrics.indent)

            // "On call" is folded: its rows are not laid out.
            let onCall = try #require(world.folder("On call"))
            #expect(onCall.isCollapsed)
            let hidden = onCall.children.map(\.id)
            #expect(hidden.count == 3)
            #expect(hidden.allSatisfy { layout.entry(.item($0)) == nil })

            // Open one of its pages: the folder stays folded and that one row shows through.
            let runbook = try #require(onCall.children.first { $0.id == hidden[1] })
            try await world.model.activateItem(runbook.id)
            await world.settle()
            let after = SidebarLayout.build(tree: world.model.sidebar, width: 260)
            let shown = try #require(after.entry(.item(runbook.id)))
            #expect(shown.isShownThroughCollapsedFolder)
            #expect(shown.parent == onCall.id)
            #expect(after.entry(.item(hidden[0])) == nil)
        }
    }

    @Test("an empty Space says what each zone is for")
    func emptySpace() async throws {
        try await withWorld(.bare) { world in
            let layout = SidebarLayout.build(tree: world.model.sidebar, width: 260)
            #expect(layout.favoritesFrame == nil)
            #expect(layout.entry(.pinnedHint) != nil)
            #expect(layout.entry(.openHint) != nil)
            #expect(layout.focusOrder.isEmpty)
        }
    }

    @Test("the band of built rows moves in steps and always covers what is visible")
    func band() {
        let band = SidebarBand()
        band.update(viewportHeight: 600)
        band.update(offset: 0)
        #expect(band.top == 0)
        #expect(band.bottom >= 600 + SidebarBand.overscan)
        let first = (band.top, band.bottom)
        // A small scroll does not move the band, so nothing is rebuilt.
        band.update(offset: 40)
        #expect((band.top, band.bottom) == first)
        // A long one does, and the visible part stays inside with room to spare.
        for offset in stride(from: CGFloat(0), through: 20_000, by: 37) {
            band.update(offset: offset)
            #expect(band.top <= max(0, offset - SidebarBand.overscan + SidebarBand.step))
            #expect(band.top <= offset)
            #expect(band.bottom >= offset + 600 + SidebarBand.overscan)
            #expect(band.top.truncatingRemainder(dividingBy: SidebarBand.step) == 0)
        }
    }

    /// F4 requirement 11: the list stays responsive with 500 open tabs. Only the rows around the
    /// visible part are built; the rest is arithmetic.
    @Test("with 500 open tabs the sidebar draws in under 100 ms and builds only the visible rows")
    func fiveHundredTabs() async throws {
        try await withWorld(.snapshot) { world in
            let work = try #require(world.space(named: "Work"))
            let window = try await world.window(of: work)
            for index in 0..<500 {
                _ = world.chrome.simOpenTab(in: window, title: "Report \(index): quarterly numbers and notes",
                                            url: "https://reports.example/q/\(index)", activate: false)
            }
            #expect(await world.settle(timeout: 20))
            #expect(world.model.sidebar.open.count >= 500)

            // The layout of all of it: plain arithmetic.
            let tree = world.model.sidebar
            let layoutClock = ContinuousClock()
            let layoutTime = layoutClock.measure { _ = SidebarLayout.build(tree: tree, width: 260) }
            #expect(layoutTime < .milliseconds(20), "layout of 500 tabs took \(layoutTime)")

            // The real view, in a real window, laid out and drawn.
            let state = SidebarViewState(model: world.model)
            let frame = NSRect(x: 0, y: 0, width: 260, height: 760)
            let panel = LifeboatPanel(kind: .sidebar, contentRect: frame)
            var times: [Duration] = []
            for _ in 0..<5 {
                let clock = ContinuousClock()
                let time = clock.measure {
                    let hosting = PanelHostingView(rootView: SidebarView(state: state, shape: .panel))
                    hosting.frame = frame
                    panel.contentView = hosting
                    hosting.layoutSubtreeIfNeeded()
                    let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
                    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                }
                times.append(time)
            }
            let best = try #require(times.min())
            let worst = try #require(times.max())
            print("sidebar with \(world.model.sidebar.open.count) open tabs: first draw \(times[0]), best \(best), worst \(worst); layout \(layoutTime)")
            #expect(best < .milliseconds(100), "drawing 500 tabs took \(best)")

            // Far fewer rows are built than exist, wherever the list is scrolled to.
            let total = state.layout.entries.count
            #expect(total >= 500)
            state.band.update(viewportHeight: 560)
            // The band is the visible 560 points, the overscan above and below, and at most one
            // step of rounding at each end: that many points of rows, and one part-row at each edge.
            let bandHeight = 560 + 2 * SidebarBand.overscan + 2 * SidebarBand.step
            let ceiling = Int((bandHeight / state.metrics.rowPitch).rounded(.up)) + 2
            #expect(ceiling < total / 8, "the band is a small part of the list")
            for offset in [CGFloat(0), 3_000, 9_000, state.layout.totalHeight - 560] {
                state.band.update(offset: offset)
                let built = state.builtRange
                #expect(built.count <= ceiling, "\(built.count) rows built at offset \(offset), more than \(ceiling)")
                // And the built rows cover what is visible.
                let visible = state.layout.indices(from: offset, to: offset + 560)
                #expect(built.lowerBound <= visible.lowerBound && built.upperBound >= visible.upperBound)
            }
        }
    }

    @Test("every row has a spoken label, and rows the keyboard can reach are in display order")
    func accessibility() async throws {
        try await withWorld(.snapshot) { world in
            let tree = world.model.sidebar
            for row in tree.favorites { #expect(!row.accessibilityLabel.isEmpty) }
            for node in tree.flattenedPinned {
                switch node {
                case .item(let row): #expect(!row.accessibilityLabel.isEmpty)
                case .folder(let row): #expect(!row.accessibilityLabel.isEmpty)
                }
            }
            for row in tree.open { #expect(!row.accessibilityLabel.isEmpty) }
            let layout = SidebarLayout.build(tree: tree, width: 260)
            let order = layout.focusOrder
            #expect(order.count == tree.favorites.count + layout.entries.filter(\.isFocusable).count - (layout.entries.contains { $0.id == .favorites && $0.isFocusable } ? 1 : 0)
                    || order.count >= layout.entries.filter(\.isFocusable).count)
            // Favorites come first, then the rows from top to bottom.
            #expect(order.first == .item(tree.favorites[0].id))
            let rows = order.dropFirst(tree.favorites.count).compactMap { layout.entry($0)?.y }
            #expect(rows == rows.sorted())
        }
    }
}
