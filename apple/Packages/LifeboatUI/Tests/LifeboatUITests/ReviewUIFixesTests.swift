import AppKit
import BrowserDriverKit
import BrowserDrivers
import Foundation
import LifeboatCore
import SwiftUI
import Testing
@testable import LifeboatUI

/// Fixes from the review of the Mac app's windows and panels.
@MainActor
@Suite("Review fixes: panels and menus")
struct ReviewUIFixesTests {
    // MARK: Finding 5: X3 from an archive entry's menu

    @Test("X3: an archive entry's menu offers every connected browser and opens the entry's page there")
    func archiveEntryOpenIn() async throws {
        try await withStage { stage in
            let model = stage.model
            let entry = ArchiveEntry(title: "Q3 notes", url: "https://notes.example.com/q3", spaceId: nil, spaceName: nil,
                                     browser: .chrome, closedAt: Date(), reason: .manual)
            try await model.archiveStore.add([entry])
            let choices = ArchiveRowActions.choices(entry, model: model)
            #expect(choices.contains { $0.target == .browser(.chrome) })
            #expect(choices.contains { $0.target == .browser(.safari) })
            #expect(choices.allSatisfy { !$0.accessibilityLabel.isEmpty })
            let before = stage.world.safari.state.windows.flatMap(\.tabs).count
            await ArchiveRowActions.open(entry, with: .browser(.safari), model: model)
            await stage.settle()
            #expect(stage.world.safari.state.windows.flatMap(\.tabs).contains { $0.url == entry.url })
            #expect(stage.world.safari.state.windows.flatMap(\.tabs).count == before + 1)
            // With X3 switched off the menu offers nothing.
            try model.setModule(.openInBrowser, enabled: false)
            #expect(ArchiveRowActions.choices(entry, model: model).isEmpty)
        }
    }

    // MARK: Finding 16: the mini window's bar follows its window

    @Test("F5: the mini window's control bar follows the window when the user moves or resizes it")
    func miniWindowBarFollows() async throws {
        try await withStage(.snapshot) { stage in
            let address = "https://news.example/article/7"
            _ = try await stage.model.linkArrived(address, from: SourceApp(identifier: "com.apple.mail", displayName: "Mail"))
            await stage.settle()
            let mini = try #require(stage.model.miniWindows.first { $0.url == address })
            let driver = try #require(mini.browser == .chrome ? stage.world.chrome : stage.world.safari)
            stage.controller.noteFrontmost(bundleIdentifier: driver.descriptor.bundleIdentifier, isLifeboat: false)
            #expect(await eventually { stage.controller.miniWindowBar.panel != nil })
            let first = try #require(stage.controller.miniWindowBar.panel?.frame)
            let screens = stage.controller.services.screens

            // Moved.
            let moved = WindowFrame(x: 600, y: 320, width: 520, height: 720)
            driver.simSetFrame(moved, of: mini.window)
            let target = screens.appKitRect(from: moved)
            #expect(await eventually { abs((stage.controller.miniWindowBar.panel?.frame.midX ?? 0) - target.midX) <= 1 })
            #expect(stage.controller.miniWindowBar.panel?.frame != first)

            // Resized narrower and wider: the bar's width stays between 240 and 380.
            driver.simSetFrame(WindowFrame(x: 600, y: 320, width: 200, height: 500), of: mini.window)
            #expect(await eventually { stage.controller.miniWindowBar.panel?.frame.width == 240 })
            driver.simSetFrame(WindowFrame(x: 300, y: 200, width: 1000, height: 700), of: mini.window)
            #expect(await eventually { stage.controller.miniWindowBar.panel?.frame.width == 380 })
            #expect(stage.model.miniWindows.first { $0.window == mini.window }?.frame?.width == 1000)
        }
    }

    // MARK: Finding 18: recording a shortcut Lifeboat already holds

    @Test("While settings record a shortcut no hot key is held, so a combination Lifeboat uses can be recorded; every way out brings them back")
    func recordingSuspendsHotKeys() async throws {
        try await withStage(.bare) { stage in
            let keys = try #require(stage.controller.services.hotKeys as? FakeHotKeyCenter)
            let hotKeys = stage.controller.shortcuts
            let state = stage.controller.settings.context.shortcuts
            stage.controller.noteFrontmost(bundleIdentifier: nil, isLifeboat: true)
            hotKeys.sync()
            let toggle = try #require(stage.model.shortcuts.binding(for: CommandCatalog.ID.sidebarToggle)?.shortcut)
            #expect(keys.registered.contains(toggle))
            let all = keys.registered

            // Recording: nothing is held, and pressing the sidebar's keys runs nothing.
            state.startRecording(CommandCatalog.ID.commandBarOpen)
            #expect(hotKeys.isSuspended)
            #expect(keys.registered.isEmpty)
            #expect(!keys.press(toggle))
            // The combination reaches the recorder, which finds the clash and asks.
            state.record(toggle, for: CommandCatalog.ID.commandBarOpen)
            #expect(state.conflict?.shortcut == toggle)
            #expect(!hotKeys.isSuspended)
            #expect(keys.registered == all)
            state.cancelConflict()

            // Escape (or the recorder losing focus) and clearing bring them back too.
            state.startRecording(CommandCatalog.ID.commandBarOpen)
            #expect(keys.registered.isEmpty)
            state.stopRecording()
            #expect(keys.registered == all)
            state.startRecording(CommandCatalog.ID.archiveOpen)
            state.clear(CommandCatalog.ID.archiveOpen)
            #expect(!hotKeys.isSuspended)
            #expect(!keys.registered.isEmpty)

            // Closing settings mid-recording does as well.
            stage.controller.settings.show(.shortcuts)
            state.startRecording(CommandCatalog.ID.commandBarOpen)
            #expect(keys.registered.isEmpty)
            stage.controller.settings.close()
            #expect(!hotKeys.isSuspended)
            #expect(!keys.registered.isEmpty)
        }
    }

    // MARK: Finding 17: panels stay on the display they opened on

    /// Two displays, B stacked above A, and a pointer the test moves between them.
    final class Pointer: @unchecked Sendable {
        static let a = NSRect(x: 0, y: 0, width: 1728, height: 1079)
        static let b = NSRect(x: 400, y: 1117, width: 2560, height: 1400)
        var on = Pointer.a
        var geometry: ScreenGeometry {
            ScreenGeometry(primary: { Pointer.a }, visibleFrames: { [Pointer.a, Pointer.b] }, underPointer: { self.on })
        }
    }

    @Test("With two displays the command bar stays on the display it opened on while the user types and the pointer moves")
    func commandBarStaysOnItsDisplay() async throws {
        try await withWorld(.snapshot) { world in
            let pointer = Pointer()
            let controller = CommandBarPanelController(model: world.model, screens: pointer.geometry)
            controller.takesKeyboard = false
            defer { controller.stop() }
            await world.model.openCommandBar()
            controller.sync()
            #expect(Pointer.a.contains(controller.panel.frame))
            pointer.on = Pointer.b
            world.model.setCommandBarQuery("w")
            controller.sync()
            #expect(Pointer.a.contains(controller.panel.frame), "\(controller.panel.frame)")
            world.model.setCommandBarQuery("")
            controller.sync()
            #expect(Pointer.a.contains(controller.panel.frame))
            // Closed and opened again with the pointer on B, it opens on B.
            world.model.closeCommandBar()
            controller.sync()
            await world.model.openCommandBar()
            controller.sync()
            #expect(Pointer.b.contains(controller.panel.frame))
        }
    }

    @Test("With two displays the recent-tab picker and the Open With chooser stay where they opened while the highlight moves")
    func pickersStayOnTheirDisplay() async throws {
        try await withWorld(.snapshot) { world in
            let pointer = Pointer()
            let picker = RecentTabPickerController(model: world.model, screens: pointer.geometry)
            picker.takesKeyboard = false
            picker.modifierState = { [] }
            defer { picker.stop() }
            try world.model.beginRecentTabPicker()
            picker.sync()
            #expect(picker.panel.isVisible)
            let first = picker.panel.frame
            #expect(Pointer.a.contains(first))
            pointer.on = Pointer.b
            world.model.advanceRecentTabPicker()
            picker.sync()
            #expect(picker.panel.frame.midX == first.midX)
            #expect(Pointer.a.contains(picker.panel.frame))
            world.model.cancelRecentTabPicker()
            picker.sync()
            #expect(!picker.panel.isVisible)

            pointer.on = Pointer.a
            let chooser = OpenWithChooserController(model: world.model, screens: pointer.geometry)
            chooser.takesKeyboard = false
            defer { chooser.stop() }
            let tab = try #require(world.model.session.allTabs.first { !$0.isInMiniWindow })
            try world.model.beginOpenWith(.tab(tab.ref))
            #expect(world.model.openWithMenu != nil)
            chooser.sync()
            let opened = chooser.panel.frame
            #expect(Pointer.a.contains(opened))
            pointer.on = Pointer.b
            world.model.moveOpenWithSelection(by: 1)
            chooser.sync()
            #expect(chooser.panel.frame == opened)
            world.model.cancelOpenWith()
            chooser.sync()
        }
    }
}

/// E6 requirement 4: with a paired extension the app's sidebar gains the browser's tab groups,
/// Peek and the switch of each Boost; Split View is in the tab's menu too.
@MainActor
@Suite("E6 requirement 4: what a paired extension adds to the sidebar", .serialized)
struct ExtensionSidebarTests {
    @Test("Tab groups appear in the Open zone and fold; Peek and Split reach the extension; a Boost switch toggles and is saved")
    func pairedSidebar() async throws {
        let directory = extensionSocketDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var options = DemoWorld.Options.snapshot
        options.pairingSocketPath = directory.appendingPathComponent("p.sock").path
        try await withStage(options) { stage in
            let model = stage.model
            let state = stage.sidebar
            #expect(await eventually { model.pairing.isListening })
            if let chromeSpace = model.spaces.first(where: { $0.homeBrowser == .chrome }), model.activeSpaceID != chromeSpace.id {
                try await model.activateSpace(chromeSpace.id)
                await stage.settle()
            }

            // Pair a pretend extension in Chrome.
            let ext = FakeExtension(browser: stage.world.chrome)
            ext.document = try wireDocument(LifeboatDocument(), now: Date())
            try ext.connect(to: options.pairingSocketPath ?? "")
            defer { ext.disconnect() }
            #expect(await eventually { model.pairing.requests.count == 1 })
            let request = try #require(model.pairing.requests.first)
            try model.confirmPairing(request.id)
            #expect(await eventually(timeout: 5) { model.isPaired(.chrome) && model.pairing.extensions.contains { $0.isLive } })
            #expect(await eventually {
                model.sidebar.open.filter { $0.browser == .chrome && $0.tab.map { Int($0.id) != nil } == true }.count >= 2
            })
            let open = model.sidebar.open.filter { $0.browser == .chrome && $0.tab != nil }
            let first = try #require(open[0].tab)
            let second = try #require(open[1].tab)
            #expect(first.window == second.window)

            // Without groups, no headings.
            #expect(!state.layout.entries.contains { if case .tabGroup = $0.kind { return true } else { return false } })

            // The browser groups the two tabs: one coloured, labelled heading with both under it.
            ext.setGroups([["id": 5, "windowId": Int(first.windowID) ?? -1, "title": "Research", "color": "blue",
                            "collapsed": false, "spaceId": NSNull()]])
            ext.setExtra(first, "groupId", 5)
            ext.setExtra(second, "groupId", 5)
            ext.sendSnapshot()
            #expect(await eventually { model.tabGroups.count == 1 })
            #expect(await eventually { state.tabGroupRows.first?.title == "Research" })
            let layout = state.layout
            let header = try #require(layout.entries.firstIndex { if case .tabGroup = $0.kind { return true } else { return false } })
            guard case .tabGroup(let group) = layout.entries[header].kind else { throw TestFailure("no group") }
            #expect(group.count == 2 && group.color == "blue" && !group.isCollapsed)
            #expect(group.accessibilityLabel == "Tab group Research, 2 tabs, expanded")
            let under = layout.entries[(header + 1)...].prefix(2)
            #expect(Set(under.compactMap { entry -> TabRef? in if case .tab(let row) = entry.kind { return row.tab } else { return nil } })
                    == [first, second])
            #expect(under.allSatisfy { $0.depth == 1 })
            await stage.settle()
            #expect(speaks(stage.controller.sidebar.panel, "Research"))

            // Folding it hides the tabs that are not in front; unfolding brings them back.
            await state.activate(.tabGroup(group.id))
            #expect(state.tabGroupRows.first?.isCollapsed == true)
            let folded = state.layout.entries.filter { entry in
                if case .tab(let row) = entry.kind, let ref = row.tab { return ref == first || ref == second }
                return false
            }
            #expect(folded.allSatisfy { if case .tab(let row) = $0.kind { return row.isActive } else { return false } })
            state.toggleTabGroup(group.id)
            #expect(state.tabGroupRows.first?.isCollapsed == false)

            // Peek, from the tab's menu.
            #expect(state.canPeek(over: first))
            state.askForPeekAddress = { _ in "https://example.org/preview" }
            await state.peekLink(over: first)
            #expect(await ext.waitForCommand("peek.open"))
            #expect(ext.commands(named: "peek.open").first?["url"] as? String == "https://example.org/preview")
            // With Peek switched off it is not offered.
            try model.setModule(.peek, enabled: false)
            #expect(!state.canPeek(over: first))
            try model.setModule(.peek, enabled: true)

            // Split View, from the tab's menu, the way the command does it.
            #expect(state.canRunSplit(CommandCatalog.ID.splitWith, on: first))
            #expect(!state.canRunSplit(CommandCatalog.ID.splitRemove, on: first))
            await state.runSplit(CommandCatalog.ID.splitWith, on: first)
            #expect(model.panel == .tabPicker(.splitWith(first)))
            model.dismissPanel()

            // The tab's site has a Boost: its switch is in the menu, and it toggles and is saved.
            let address = try #require(model.session.tab(first)?.url)
            let site = try #require(AddressNormalizer.site(of: address))
            try model.store.transact("Add Boosts") { draft in
                draft.boosts = [Boost(site: site), Boost(site: "elsewhere.example")]
            }
            let boosts = state.boosts(for: first)
            #expect(boosts.map(\.site) == [site])
            let boost = try #require(boosts.first)
            await state.setBoost(boost.id, enabled: !boost.enabled)
            #expect(model.boosts.first { $0.id == boost.id }?.enabled == !boost.enabled)
            #expect(await ext.waitForCommand("boosts.setEnabled"))
            #expect(ext.commands(named: "boosts.setEnabled").first?["id"] as? String == boost.id)
            let saved = try Data(contentsOf: stage.world.directory.appendingPathComponent(DocumentStore.documentFileName))
            #expect(String(decoding: saved, as: UTF8.self).contains(site))
            #expect(model.store.document.boosts.first { $0.id == boost.id }?.enabled == !boost.enabled)

            // Settings list every Boost with its own switch (the Features pane, drawn tall enough
            // to show its end).
            let pane = NSHostingView(rootView: FeaturesPane(context: stage.controller.settings.context)
                .frame(width: 640, height: 2400))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 2400), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = pane
            defer { window.close() }
            await stage.settle()
            #expect(speaks(window, "elsewhere.example"))
        }
    }
}

/// Finding 19: the docked sidebar stays beside the Space's window when a mini window of the same
/// browser takes the focus.
@MainActor
@Suite("Review fixes: docking and mini windows", .serialized)
struct ReviewDockingFixesTests {
    @Test("a mini window taking the focus leaves the docked sidebar where it is; an ordinary window still takes it along")
    func miniWindowFocusIsIgnored() async throws {
        let space = WindowFrame(x: 400, y: 100, width: 1100, height: 800)
        try await withWorld(.bare) { world in
            let follower = FakeWindowFollower(initialFrame: space)
            follower.setWindow(1, .init(frame: space, traits: WindowTraits(), minimumWidth: 0))
            follower.setFocusedWindow(1)
            let screens = ScreenGeometry.fixed()
            let controller = SidebarPanelController(model: world.model, follower: follower, screens: screens,
                                                    processIdentifier: { DemoWorld.processIdentifier(of: $0) },
                                                    isOrdinaryWindow: { _, _ in true }, now: { 1_000 })
            try world.model.updateSettings { $0.sidebarAttach = false }
            controller.start(monitorsScrolling: false)
            defer { controller.stop() }
            try world.model.setSidebarMode(.dockedLeft)
            // Beside the whole suite the main actor is busy, so this may take a while.
            #expect(await eventually(timeout: 20) { controller.docking == .docked })
            let window = screens.appKitRect(from: space)
            #expect(await eventually(timeout: 20) { abs(controller.panel.frame.maxX - window.minX) < 0.5 })
            let docked = controller.panel.frame

            // A link opens a 520 by 720 mini window, which takes the focus; it is then moved and closed.
            let mini = WindowFrame(x: 900, y: 200, width: 520, height: 720)
            controller.handle(.focusedWindowChanged(mini, isFollowedWindow: true))
            #expect(controller.panel.frame == docked)
            controller.handle(.moved(WindowFrame(x: 950, y: 260, width: 520, height: 720)))
            controller.handle(.closed)
            #expect(controller.panel.frame == docked)
            #expect(controller.panel.isVisible)
            #expect(controller.docking == .docked)

            // The focus goes back to an ordinary window, here moved meanwhile: the sidebar follows it.
            let moved = WindowFrame(x: 500, y: 120, width: 1100, height: 800)
            controller.handle(.focusedWindowChanged(moved, isFollowedWindow: true))
            #expect(abs(controller.panel.frame.maxX - screens.appKitRect(from: moved).minX) < 0.5)
            #expect(controller.isMiniWindow(mini))
            #expect(!controller.isMiniWindow(moved))
        }
    }
}
