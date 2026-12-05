import AppKit
import BrowserDriverKit
import BrowserDrivers
import LifeboatCore
import Testing
@testable import LifeboatUI

/// The sidebar exactly as it draws itself now.
@MainActor
private func drawing(of panel: NSWindow) -> NSBitmapImageRep? {
    guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
}

/// The share of pixels that differ between two drawings of the same size.
@MainActor
private func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Double {
    guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return 1 }
    var differing = 0
    for y in stride(from: 0, to: a.pixelsHigh, by: 2) {
        for x in stride(from: 0, to: a.pixelsWide, by: 2) where a.colorAt(x: x, y: y) != b.colorAt(x: x, y: y) {
            differing += 1
        }
    }
    return Double(differing) / Double((a.pixelsWide / 2) * (a.pixelsHigh / 2))
}

@Suite("Icons only and back", .serialized)
@MainActor
struct CompactRoundTripTests {
    @Test("after icons only and back, the sidebar draws what it drew before, floating and docked",
          arguments: [SidebarMode.floating, .dockedLeft])
    func drawsTheSameAfterTheRoundTrip(mode: SidebarMode) async throws {
        try await withWorld(.demo) { world in
            let frame = WindowFrame(x: 300, y: 90, width: 1120, height: 780)
            let follower = FakeWindowFollower(initialFrame: frame)
            follower.setWindow(1, .init(frame: frame))
            follower.setFocusedWindow(1)
            let controller = SidebarPanelController(
                model: world.model, follower: follower, screens: .fixed(),
                processIdentifier: { DemoWorld.processIdentifier(of: $0) },
                isOrdinaryWindow: { _, _ in true }, now: { 1000 })
            controller.start(monitorsScrolling: false)
            defer { controller.stop() }
            try world.model.setSidebarMode(mode)
            try await Task.sleep(for: .milliseconds(400))
            let before = try #require(drawing(of: controller.panel))

            try world.model.toggleCompactSidebar()
            #expect(await eventually { abs(controller.panel.frame.width - CompactSidebarBody.width) < 0.5 })
            try await Task.sleep(for: .milliseconds(400))
            try world.model.toggleCompactSidebar()
            #expect(await eventually { controller.panel.frame.width > CompactSidebarBody.width + 50 })
            try await Task.sleep(for: .milliseconds(400))

            let after = try #require(drawing(of: controller.panel))
            // Before the fix, the Favorites grid kept the icons-only column's width: about a quarter
            // of the sidebar's pixels differed. A clean round trip differs by nothing visible.
            #expect(difference(before, after) < 0.01, "the expanded sidebar does not draw what it drew before")
        }
    }
}
