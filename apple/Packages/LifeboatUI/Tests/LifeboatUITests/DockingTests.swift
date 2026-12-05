import AppKit
import BrowserDriverKit
import BrowserDrivers
import LifeboatCore
import Testing
@testable import LifeboatUI

// Docking on several displays, following frame by frame, and attaching (making room in the
// browser window). Everything is pretend: the displays, the follower and its windows, the clock.

/// Three displays, in AppKit coordinates: the main one in the middle (Retina), one to its left
/// with negative x and its bottom lower, and one above it, taller, wider and at another scale.
@MainActor
enum ThreeDisplays {
    static let main = ScreenGeometry.Display(frame: NSRect(x: 0, y: 0, width: 1728, height: 1117),
                                             visibleFrame: NSRect(x: 0, y: 0, width: 1728, height: 1079), scale: 2)
    static let left = ScreenGeometry.Display(frame: NSRect(x: -1920, y: -200, width: 1920, height: 1080),
                                             visibleFrame: NSRect(x: -1920, y: -200, width: 1920, height: 1080), scale: 1)
    static let above = ScreenGeometry.Display(frame: NSRect(x: 200, y: 1117, width: 2560, height: 1440),
                                              visibleFrame: NSRect(x: 200, y: 1117, width: 2560, height: 1415), scale: 1)
    static let geometry = ScreenGeometry.arranged([main, left, above])

    // The same displays' usable areas in the drivers' coordinates (top left of the main display, y down).
    /// Main: y 38 to 1117.
    static let mainTop = 1117.0 - 1079.0
    /// Left: y 237 to 1317.
    static let leftTop = 1117.0 - 880.0
    /// Above: y -1415 to 0.
    static let aboveTop = -1415.0
}

@MainActor
private final class Clock {
    var time = 1_000.0
}

@MainActor
private struct DockRig {
    let world: DemoWorld
    let follower: FakeWindowFollower
    let controller: SidebarPanelController
    let clock: Clock
    var panel: LifeboatPanel { controller.panel }
    var model: LifeboatModel { world.model }
    let screens: ScreenGeometry

    /// The panel sits against `side` of `browser` (drivers' coordinates), on its display.
    func isAttached(to browser: WindowFrame, side: SidebarMode) -> Bool {
        let window = screens.appKitRect(from: browser)
        let frame = panel.frame
        let edge = side == .dockedLeft ? abs(frame.maxX - window.minX) < 0.5 : abs(frame.minX - window.maxX) < 0.5
        return edge && abs(frame.minY - window.minY) < 0.5 && abs(frame.height - window.height) < 0.5
    }
}

/// A docked sidebar with a pretend follower whose window 1 is at `frame`.
@MainActor
private func withDock(mode: SidebarMode = .dockedLeft, attach: Bool = true, frame: WindowFrame,
                      traits: WindowTraits = WindowTraits(), minimumWidth: Double = 0, echoes: Bool = true,
                      ordinary: Bool = true, screens: ScreenGeometry = ThreeDisplays.geometry,
                      _ body: @MainActor (DockRig) async throws -> Void) async throws {
    try await withWorld(.bare) { world in
        let follower = FakeWindowFollower(initialFrame: frame)
        follower.setWindow(1, .init(frame: frame, traits: traits, minimumWidth: minimumWidth))
        follower.setFocusedWindow(1)
        follower.setEchoesWrites(echoes)
        let clock = Clock()
        let controller = SidebarPanelController(
            model: world.model, follower: follower, screens: screens,
            processIdentifier: { DemoWorld.processIdentifier(of: $0) },
            isOrdinaryWindow: { _, _ in ordinary }, now: { clock.time })
        try world.model.updateSettings { $0.sidebarAttach = attach }
        controller.start(monitorsScrolling: false)
        defer { controller.stop() }
        try world.model.setSidebarMode(mode)
        #expect(await eventually { controller.docking == .docked }, "never docked")
        let rig = DockRig(world: world, follower: follower, controller: controller, clock: clock, screens: screens)
        try await body(rig)
    }
}

@Suite("Docking on every display, frame by frame, and making room", .serialized)
@MainActor
struct DockingTests {
    // MARK: Coordinates and the display chosen

    @Test("the drivers' coordinates and AppKit's convert both ways on every display of three")
    func conversionOnThreeDisplays() {
        let screens = ThreeDisplays.geometry
        let cases: [(WindowFrame, NSRect, ScreenGeometry.Display)] = [
            (WindowFrame(x: 100, y: 100, width: 800, height: 600), NSRect(x: 100, y: 417, width: 800, height: 600), ThreeDisplays.main),
            // Left of the main display, and lower: negative x, y past the main display's height.
            (WindowFrame(x: -1800, y: 300, width: 1000, height: 900), NSRect(x: -1800, y: -83, width: 1000, height: 900), ThreeDisplays.left),
            // Above it: negative y in the drivers' coordinates, past its top in AppKit's.
            (WindowFrame(x: 400, y: -1300, width: 1600, height: 1000), NSRect(x: 400, y: 1417, width: 1600, height: 1000), ThreeDisplays.above),
        ]
        for (frame, rect, display) in cases {
            #expect(screens.appKitRect(from: frame) == rect)
            #expect(screens.windowFrame(from: rect) == frame)
            #expect(screens.display(for: rect) == display)
        }
        // Off every display: the nearest one.
        #expect(screens.display(for: NSRect(x: -3000, y: 100, width: 100, height: 100)) == ThreeDisplays.left)
    }

    @Test("a window across two displays belongs to the one showing most of it, not the first in the list")
    func largestOverlapWins() async throws {
        // Mostly on the left display, 60 points onto the main one (the first display in the list).
        let browser = WindowFrame(x: -1500, y: 400, width: 1560, height: 800)
        try await withDock(attach: false, frame: browser) { rig in
            let rect = try #require(rig.controller.dockedRect(beside: browser))
            // Against the window's left edge on the left display; before, it was pushed to x = 0 on the main one.
            #expect(rect.maxX == -1500)
            #expect(ThreeDisplays.left.visibleFrame.contains(rect))
        }
    }

    @Test("the sidebar stays inside the usable part of the display, top and bottom included")
    func clampedVertically() async throws {
        // On the display above, taller than its usable area allows below the menu bar.
        let browser = WindowFrame(x: 900, y: -1440, width: 1200, height: 1440)
        try await withDock(attach: false, frame: browser) { rig in
            let rect = try #require(rig.controller.dockedRect(beside: browser))
            #expect(ThreeDisplays.above.visibleFrame.contains(rect))
            #expect(rect.height == ThreeDisplays.above.visibleFrame.height)
        }
    }

    // MARK: Following

    @Test("focus going to a browser window on another display takes the sidebar there, on each of three displays")
    func focusMovesAcrossDisplays() async throws {
        let onMain = WindowFrame(x: 400, y: 100, width: 1100, height: 800)
        try await withDock(attach: false, frame: onMain) { rig in
            #expect(await eventually { rig.isAttached(to: onMain, side: .dockedLeft) })
            let onLeft = WindowFrame(x: -1400, y: ThreeDisplays.leftTop + 50, width: 1200, height: 900)
            rig.follower.send(.focusedWindowChanged(onLeft, isFollowedWindow: true))
            #expect(await eventually { rig.isAttached(to: onLeft, side: .dockedLeft) })
            #expect(ThreeDisplays.left.visibleFrame.contains(rig.panel.frame))
            let onAbove = WindowFrame(x: 1000, y: -1300, width: 1400, height: 1000)
            rig.follower.send(.focusedWindowChanged(onAbove, isFollowedWindow: true))
            #expect(await eventually { rig.isAttached(to: onAbove, side: .dockedLeft) })
            #expect(ThreeDisplays.above.visibleFrame.contains(rig.panel.frame))
            #expect(rig.panel.isVisible)
            #expect(rig.controller.docking == .docked)
        }
    }

    @Test("moves that keep the size only move the panel: no resize, no layout, no docking change, no reordering")
    func originOnlyUpdates() async throws {
        let browser = WindowFrame(x: 400, y: 100, width: 1100, height: 800)
        try await withDock(attach: false, frame: browser) { rig in
            #expect(await eventually { rig.isAttached(to: browser, side: .dockedLeft) })
            var dockingChanges = 0
            rig.controller.onDockingChange = { _ in dockingChanges += 1 }
            let sizes = rig.panel.sizeChangeCount
            var last = browser
            for step in 1...40 {
                last = WindowFrame(x: 400 + Double(step) * 9, y: 100 + Double(step) * 2, width: 1100, height: 800)
                rig.controller.handle(.moved(last))
                // Applied at once, on the same turn: no task hop per frame.
                #expect(rig.isAttached(to: last, side: .dockedLeft))
            }
            #expect(rig.panel.sizeChangeCount == sizes, "moving alone must not resize (and so lay out) the sidebar")
            #expect(dockingChanges == 0)
            // A resize does set the size, once.
            let taller = WindowFrame(x: last.x, y: last.y, width: 1100, height: 700)
            rig.controller.handle(.resized(taller))
            #expect(rig.panel.sizeChangeCount == sizes + 1)
            #expect(rig.isAttached(to: taller, side: .dockedLeft))
        }
    }

    // MARK: Making room

    @Test("docking makes room in the browser window: the two fill the space the window had", arguments: [SidebarMode.dockedLeft, .dockedRight])
    func attaches(mode: SidebarMode) async throws {
        let browser = WindowFrame(x: 300, y: 90, width: 1120, height: 780)
        try await withDock(mode: mode, frame: browser) { rig in
            let width = rig.model.sidebarWidth
            let expected = mode == .dockedLeft
                ? WindowFrame(x: 300 + width, y: 90, width: 1120 - width, height: 780)
                : WindowFrame(x: 300, y: 90, width: 1120 - width, height: 780)
            #expect(await eventually { rig.follower.writes.count == 1 })
            #expect(rig.follower.writes.first?.asked == expected)
            #expect(await eventually { rig.isAttached(to: expected, side: mode) })
            let pair = rig.panel.frame.union(rig.screens.appKitRect(from: expected))
            #expect(pair == rig.screens.appKitRect(from: browser), "sidebar and window fill the window's old space exactly")
        }
    }

    @Test("a window filling the display's usable area: the pair fills it exactly")
    func maximised() async throws {
        let visible = ThreeDisplays.main.visibleFrame
        let browser = WindowFrame(x: 0, y: ThreeDisplays.mainTop, width: Double(visible.width), height: Double(visible.height))
        try await withDock(frame: browser) { rig in
            #expect(await eventually { rig.follower.writes.count == 1 })
            let attached = try #require(rig.follower.window(1)?.frame)
            #expect(await eventually { rig.isAttached(to: attached, side: .dockedLeft) })
            #expect(rig.panel.frame.union(rig.screens.appKitRect(from: attached)) == visible)
        }
    }

    @Test("with too little room the window is narrowed only to its minimum, taking room beside it, never overlapped")
    func notEnoughRoom() async throws {
        // 700 wide against the left edge of the main display: 700 - 260 would leave 440.
        let browser = WindowFrame(x: 0, y: 100, width: 700, height: 800)
        try await withDock(frame: browser) { rig in
            #expect(await eventually { rig.follower.writes.count == 1 })
            let attached = try #require(rig.follower.window(1)?.frame)
            // Narrowed to the 600 point minimum, and the pair takes 160 points beside the window's old space.
            #expect(attached == WindowFrame(x: 260, y: 100, width: 600, height: 800))
            #expect(await eventually { rig.isAttached(to: attached, side: .dockedLeft) })
            #expect(rig.panel.frame.minX >= 0)
            #expect(!rig.panel.frame.intersects(rig.screens.appKitRect(from: attached)))
        }
        // A display too narrow for both: the window is left alone and the sidebar overlaps its edge.
        #expect(DockPlanner.plan(browser: WindowFrame(x: 0, y: 0, width: 700, height: 500), side: .left, need: 260,
                                 minimumBrowserWidth: 600, room: (0, 800)) == nil)
        #expect(DockPlanner.plan(browser: WindowFrame(x: 100, y: 0, width: 1000, height: 500), side: .right, need: 260,
                                 minimumBrowserWidth: 600, room: (0, 1440)) == WindowFrame(x: 100, y: 0, width: 740, height: 500))
    }

    @Test("dragging the browser: the sidebar follows, and at rest the window is only changed when the sidebar would not fit, on any display")
    func userDragsTheBrowser() async throws {
        let browser = WindowFrame(x: 400, y: 100, width: 1100, height: 800)
        try await withDock(frame: browser) { rig in
            #expect(await eventually { rig.follower.writes.count == 1 })
            let attached = try #require(rig.follower.window(1)?.frame)
            rig.clock.time += 5
            // Dragged to the middle of the left display, frame by frame: nothing is written meanwhile.
            var frame = attached
            for step in 1...20 {
                frame = WindowFrame(x: attached.x - Double(step) * 100, y: ThreeDisplays.leftTop + 40, width: attached.width, height: attached.height)
                rig.controller.handle(.moved(frame))
                // Right against the window, except while the sidebar would straddle the two displays:
                // then it stays whole on the display with most of the window.
                let straddles = frame.x - rig.model.sidebarWidth < 0 && frame.x > 0
                #expect(straddles ? ThreeDisplays.main.visibleFrame.contains(rig.panel.frame)
                                  : rig.isAttached(to: frame, side: .dockedLeft), "step \(step)")
            }
            rig.controller.handle(.settled(frame))
            #expect(rig.follower.writes.count == 1, "the sidebar fits beside it: the window is left as the user put it")
            #expect(rig.controller.attachedWindows[1]?.userMoved == true)
            // Against the left display's left edge: no room for the sidebar, so the window makes room again.
            let atEdge = WindowFrame(x: -1920, y: ThreeDisplays.leftTop + 40, width: attached.width, height: attached.height)
            rig.follower.setWindow(1, .init(frame: atEdge))
            rig.controller.handle(.settled(atEdge))
            #expect(rig.follower.writes.count == 2)
            let roomMade = try #require(rig.follower.window(1)?.frame)
            #expect(roomMade.x == -1920 + rig.model.sidebarWidth)
            #expect(rig.isAttached(to: roomMade, side: .dockedLeft))
            #expect(ThreeDisplays.left.visibleFrame.contains(rig.panel.frame))
        }
    }

    @Test("dragging the sidebar moves the browser window with it, and the two end up attached")
    func userDragsTheSidebar() async throws {
        let browser = WindowFrame(x: 400, y: 100, width: 1100, height: 800)
        try await withDock(frame: browser) { rig in
            #expect(await eventually { rig.follower.writes.count == 1 })
            let attached = try #require(rig.follower.window(1)?.frame)
            #expect(await eventually { rig.isAttached(to: attached, side: .dockedLeft) })
            let start = rig.panel.frame.origin
            rig.controller.beginSidebarDrag(startsDisplayLink: false)
            // Browser reports while the sidebar is dragged do not pull the sidebar back.
            for step in 1...10 {
                rig.controller.sidebarMoved(to: NSPoint(x: start.x + Double(step) * 20, y: start.y - Double(step) * 5))
                rig.controller.handle(.moved(rig.follower.window(1)!.frame))
            }
            #expect(rig.follower.moveCount == 10)
            let moved = try #require(rig.follower.window(1)?.frame)
            #expect(moved == WindowFrame(x: attached.x + 200, y: attached.y + 50, width: attached.width, height: attached.height))
            rig.controller.endSidebarDrag(placing: true)
            #expect(rig.isAttached(to: moved, side: .dockedLeft))
            #expect(rig.follower.writes.count == 1, "moved, not resized again")
        }
    }

    @Test("undocking gives the window back its room; one the user moved since is left where it is")
    func restoresOnUndock() async throws {
        let browser = WindowFrame(x: 300, y: 90, width: 1120, height: 780)
        try await withDock(frame: browser) { rig in
            #expect(await eventually { rig.follower.writes.count == 1 })
            try rig.model.setSidebarMode(.floating)
            #expect(await eventually { rig.follower.window(1)?.frame == browser })
            #expect(rig.controller.attachedWindows.isEmpty)

            // Docked again (room made again), then the user moves the window: undocking leaves it.
            try rig.model.setSidebarMode(.dockedRight)
            #expect(await eventually { rig.follower.writes.count == 3 })
            rig.clock.time += 5
            let userPlace = WindowFrame(x: 200, y: 120, width: 860, height: 780)
            rig.follower.setWindow(1, .init(frame: userPlace))
            rig.controller.handle(.settled(userPlace))
            let writes = rig.follower.writes.count
            try rig.model.updateSettings { $0.sidebarAttach = false }
            #expect(await eventually { rig.controller.attachedWindows.isEmpty })
            #expect(rig.follower.writes.count == writes)
            #expect(rig.follower.window(1)?.frame == userPlace)
        }
    }

    @Test("a size the browser refuses is taken as it is, once: no second write, no oscillation")
    func rejectedSize() async throws {
        let browser = WindowFrame(x: 300, y: 90, width: 1120, height: 780)
        try await withDock(frame: browser, minimumWidth: 1000) { rig in
            #expect(await eventually { rig.follower.writes.count == 1 })
            let result = try #require(rig.follower.writes.first?.result)
            #expect(result.width == 1000)
            #expect(await eventually { rig.isAttached(to: result, side: .dockedLeft) })
            // The browser's echoes, and later reports at the same frame, change nothing.
            for _ in 0..<5 {
                rig.clock.time += 2
                rig.controller.handle(.settled(result))
                rig.controller.handle(.resized(result))
            }
            try await Task.sleep(nanoseconds: 50_000_000)
            #expect(rig.follower.writes.count == 1)
        }
    }

    @Test("the browser settling a little off the frame it was given is adopted once, not fought")
    func browserAdjustmentAdopted() async throws {
        let browser = WindowFrame(x: 300, y: 90, width: 1120, height: 780)
        try await withDock(frame: browser, echoes: false) { rig in
            #expect(await eventually { rig.follower.writes.count == 1 })
            var adjusted = try #require(rig.follower.writes.first?.result)
            adjusted.x += 2
            adjusted.width -= 4
            rig.clock.time += 0.3
            rig.controller.handle(.settled(adjusted))
            rig.clock.time += 5
            rig.controller.handle(.settled(adjusted))
            #expect(rig.follower.writes.count == 1)
            #expect(rig.controller.attachedWindows[1]?.userMoved == false)
        }
    }

    @Test("full-screen windows, popups and app-mode windows, and windows the drivers do not know (Private, Incognito) are never moved")
    func windowsThatAreNeverMoved() async throws {
        let browser = WindowFrame(x: 300, y: 90, width: 1120, height: 780)
        try await withDock(frame: browser, traits: WindowTraits(isStandard: true, isFullScreen: true)) { rig in
            #expect(await eventually { rig.isAttached(to: browser, side: .dockedLeft) })
            rig.controller.handle(.settled(browser))
            #expect(rig.follower.writes.isEmpty)
            // Out of full screen: attached then.
            rig.follower.setWindow(1, .init(frame: browser))
            rig.controller.handle(.restored(browser))
            #expect(rig.follower.writes.count == 1)
        }
        try await withDock(frame: browser, traits: WindowTraits(isStandard: false, isFullScreen: false)) { rig in
            #expect(await eventually { rig.isAttached(to: browser, side: .dockedLeft) })
            rig.controller.handle(.settled(browser))
            #expect(rig.follower.writes.isEmpty)
        }
        try await withDock(frame: browser, ordinary: false) { rig in
            #expect(await eventually { rig.isAttached(to: browser, side: .dockedLeft) })
            rig.controller.handle(.settled(browser))
            #expect(rig.follower.writes.isEmpty)
        }
    }

    @Test("switching between icons only and the full sidebar refits the attached window, also after full screen",
          arguments: [SidebarMode.dockedLeft, .dockedRight])
    func iconsOnlyRefitsTheWindow(mode: SidebarMode) async throws {
        let visible = ThreeDisplays.main.visibleFrame
        let browser = WindowFrame(x: 0, y: ThreeDisplays.mainTop, width: Double(visible.width), height: Double(visible.height))
        try await withDock(mode: mode, frame: browser) { rig in
            let compact = Double(CompactSidebarBody.width)
            /// The window and the sidebar fill the display exactly, the sidebar `width` wide.
            @MainActor func fillsDisplay(sidebar width: Double) -> Bool {
                guard let window = rig.follower.window(1)?.frame else { return false }
                return abs(window.width + width - browser.width) < 0.5
                    && rig.isAttached(to: window, side: mode)
                    && abs(Double(rig.panel.frame.width) - width) < 0.5
            }
            // The full sidebar's width as docking gave it (the width the model holds, within its limits).
            #expect(await eventually { rig.follower.writes.count == 1 })
            let full = Double(rig.panel.frame.width)
            #expect(full > compact + 50)
            #expect(await eventually { fillsDisplay(sidebar: full) }, "never attached at full width")

            try rig.model.updateSettings { $0.compactSidebar = true }
            #expect(await eventually { fillsDisplay(sidebar: compact) }, "the window kept the full sidebar's room")

            // Full screen and back: macOS puts the window back where it was (the icons-only fit).
            let fitted = try #require(rig.follower.window(1)?.frame)
            rig.follower.setWindow(1, .init(frame: browser, traits: WindowTraits(isStandard: true, isFullScreen: true)))
            rig.controller.handle(.resized(browser))
            rig.follower.setWindow(1, .init(frame: fitted))
            rig.controller.handle(.restored(fitted))

            try rig.model.updateSettings { $0.compactSidebar = false }
            #expect(await eventually { fillsDisplay(sidebar: full) },
                    "stuck at the icons-only fit: window \(String(describing: rig.follower.window(1)?.frame)), sidebar \(rig.panel.frame.width), writes \(rig.follower.writes.map { "\($0.asked.x)/\($0.asked.width)" })")
        }
    }

    @Test("docked, the sidebar is on the browser window's layer and hides with the browser; floating, it floats")
    func stacksWithTheBrowser() async throws {
        let browser = WindowFrame(x: 300, y: 90, width: 1120, height: 780)
        try await withDock(frame: browser) { rig in
            #expect(await eventually { rig.isAttached(to: rig.follower.window(1)?.frame ?? browser, side: .dockedLeft) })
            #expect(rig.panel.level == .normal, "a docked sidebar must not float above other apps' windows")
            // The browser is hidden (Command-H): the sidebar goes with it, and comes back with it.
            var hidden = true
            rig.controller.isProcessHidden = { _ in hidden }
            rig.controller.stackWithBrowser()
            #expect(!rig.panel.isVisible)
            hidden = false
            rig.controller.stackWithBrowser()
            #expect(rig.panel.isVisible)
            // Floating again: above other windows, as a floating panel is.
            try rig.model.setSidebarMode(.floating)
            #expect(await eventually { rig.panel.level == .floating })
        }
    }

    @Test("a small window taking the focus (a sign-in popup, a download prompt) leaves the sidebar where it is")
    func passingWindowsAreNotFollowed() async throws {
        let browser = WindowFrame(x: 300, y: 90, width: 1120, height: 780)
        try await withDock(attach: false, frame: browser) { rig in
            #expect(await eventually { rig.isAttached(to: browser, side: .dockedLeft) })
            let before = rig.panel.frame
            let popup = WindowFrame(x: 700, y: 300, width: 480, height: 600)
            rig.controller.handle(.focusedWindowChanged(popup, isFollowedWindow: true))
            rig.controller.handle(.moved(WindowFrame(x: 720, y: 300, width: 480, height: 600)))
            #expect(rig.panel.frame == before, "the sidebar went to the popup")
            #expect(rig.panel.isVisible)
            // Back in the browser window: the sidebar follows it again.
            let moved = WindowFrame(x: 400, y: 90, width: 1120, height: 780)
            rig.controller.handle(.focusedWindowChanged(moved, isFollowedWindow: true))
            #expect(await eventually { rig.isAttached(to: moved, side: .dockedLeft) })
        }
    }

    @Test("with making room switched off the window is never moved")
    func attachOff() async throws {
        let browser = WindowFrame(x: 300, y: 90, width: 1120, height: 780)
        try await withDock(attach: false, frame: browser) { rig in
            #expect(await eventually { rig.isAttached(to: browser, side: .dockedLeft) })
            rig.controller.handle(.settled(browser))
            #expect(rig.follower.writes.isEmpty)
        }
    }
}
