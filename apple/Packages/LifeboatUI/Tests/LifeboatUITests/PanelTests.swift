import AppKit
import BrowserDriverKit
import BrowserDrivers
import LifeboatCore
import Testing
@testable import LifeboatUI

@Suite("Panels and hot keys")
@MainActor
struct PanelTests {
    // MARK: Where windows were

    @Test("a window's frame is remembered per name, in the data folder, and brought back on screen")
    func frameStore() async throws {
        try await withWorld(.bare) { world in
            let frames = PanelFrameStore(store: world.model.store)
            #expect(frames.frame(for: "sidebar.floating") == nil)
            frames.save(NSRect(x: 40, y: 60, width: 300, height: 700), for: "sidebar.floating")
            frames.save(NSRect(x: 500, y: 200, width: 760, height: 560), for: "archive")
            #expect(frames.frame(for: "sidebar.floating") == NSRect(x: 40, y: 60, width: 300, height: 700))
            #expect(frames.frame(for: "archive") == NSRect(x: 500, y: 200, width: 760, height: 560))
            // Another store on the same folder reads the same frames: they are on disk, not in memory.
            await world.model.store.flush()
            let again = PanelFrameStore(store: try DocumentStore(directory: world.directory))
            #expect(again.frame(for: "archive") == NSRect(x: 500, y: 200, width: 760, height: 560))

            // A frame saved on a display that is gone comes back on the one that is left.
            frames.save(NSRect(x: 4_000, y: 300, width: 300, height: 700), for: "sidebar.floating")
            let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)
            let moved = try #require(frames.frame(for: "sidebar.floating", fittingIn: [screen]))
            #expect(screen.contains(moved))
            #expect(moved.size == NSSize(width: 300, height: 700))
        }
    }

    @Test("driver coordinates (origin top left) become AppKit's (origin bottom left)")
    func coordinates() {
        let screens = ScreenGeometry.fixed(width: 1728, height: 1117)
        let rect = screens.appKitRect(from: WindowFrame(x: 320, y: 90, width: 1180, height: 780))
        #expect(rect == NSRect(x: 320, y: 1117 - 90 - 780, width: 1180, height: 780))
    }

    // MARK: Hot keys

    @Test("every shortcut in the registry has a key code and the right modifier flags")
    func keyCodes() async throws {
        try await withWorld(.bare) { world in
            for binding in world.model.shortcuts.bindings {
                guard let shortcut = binding.shortcut else { continue }
                #expect(HotKeyCode.keyCode(for: shortcut) != nil, "no key code for \(shortcut) (\(binding.command.id))")
                let equivalent = HotKeyCode.menuEquivalent(for: shortcut)
                #expect(!equivalent.key.isEmpty)
                #expect(equivalent.modifiers.contains(.command) == shortcut.modifiers.contains(.command))
            }
        }
        let shortcut = try #require(Shortcut("Ctrl+Shift+Cmd+C"))
        #expect(HotKeyCode.keyCode(for: shortcut) == 8)
        #expect(HotKeyCode.carbonModifiers(for: shortcut) == UInt32(0x1000 | 0x0200 | 0x0100))
        #expect(HotKeyCode.keyCode(for: try #require(Shortcut("Cmd+Space"))) == 49)
        #expect(HotKeyCode.menuEquivalent(for: try #require(Shortcut("Opt+Cmd+T"))).key == "t")
    }

    @Test("global shortcuts come from the registry: a few work everywhere, the rest only while Lifeboat or a connected browser is in front")
    func shortcutScope() async throws {
        try await withWorld(.bare) { world in
            let keys = FakeHotKeyCenter()
            let frontmost = FrontmostApp(bundleIdentifier: "com.apple.finder")
            let controller = GlobalShortcutController(model: world.model, registrar: keys, frontmost: frontmost)
            controller.start()
            defer { controller.stop() }

            let bindings = world.model.shortcuts.bindings.filter { $0.isActive && $0.shortcut != nil }
            let everywhere = Set(bindings.filter { controller.everywhere.contains($0.command.id) }.compactMap(\.shortcut))
            #expect(!everywhere.isEmpty)
            #expect(keys.registered == everywhere, "in Finder only the everywhere shortcuts are taken")

            // Chrome comes forward: every bound command is now a hot key.
            frontmost.bundleIdentifier = world.chrome.descriptor.bundleIdentifier
            #expect(await eventually { keys.registered == Set(bindings.compactMap(\.shortcut)) })

            // An app Lifeboat does not manage: back to the few.
            frontmost.bundleIdentifier = "com.apple.TextEdit"
            #expect(await eventually { keys.registered == everywhere })

            // Lifeboat itself in front counts as in scope.
            frontmost.isLifeboat = true
            #expect(await eventually { keys.registered == Set(bindings.compactMap(\.shortcut)) })
        }
    }

    @Test("rebinding a command moves its hot key at once, and the hot key runs the command")
    func rebinding() async throws {
        try await withWorld(.bare) { world in
            let keys = FakeHotKeyCenter()
            let controller = GlobalShortcutController(model: world.model, registrar: keys, frontmost: FrontmostApp(bundleIdentifier: "com.apple.finder"))
            controller.start()
            defer { controller.stop() }
            let id = CommandCatalog.ID.commandBarOpen
            let old = try #require(world.model.shortcuts.binding(for: id)?.shortcut)
            #expect(keys.registered.contains(old))

            let new = try #require(Shortcut("Ctrl+Opt+Cmd+K"))
            try world.model.setShortcut(new, for: id)
            #expect(await eventually { keys.registered.contains(new) && !keys.registered.contains(old) })

            // The old key now belongs to whoever is in front; the new one opens the command bar.
            #expect(!keys.press(old))
            #expect(keys.press(new))
            #expect(await eventually { world.model.commandBar.isOpen })

            // Unbinding lets go of the key altogether.
            world.model.closeCommandBar()
            try world.model.setShortcut(nil, for: id)
            #expect(await eventually { !keys.registered.contains(new) })
        }
    }

    @Test("a shortcut the system refuses is reported, not lost")
    func refused() async throws {
        try await withWorld(.bare) { world in
            let keys = FakeHotKeyCenter()
            let id = CommandCatalog.ID.commandBarOpen
            let shortcut = try #require(world.model.shortcuts.binding(for: id)?.shortcut)
            keys.refused = [shortcut]
            let controller = GlobalShortcutController(model: world.model, registrar: keys, frontmost: FrontmostApp())
            controller.start()
            defer { controller.stop() }
            #expect(controller.refused[id] == shortcut)
            #expect(!keys.registered.contains(shortcut))
        }
    }

    // MARK: The sidebar's window

    @Test("the sidebar shows and hides with the model, and floats over full-screen windows on every desktop")
    func sidebarVisibility() async throws {
        try await withStage { stage in
            let panel = stage.controller.sidebar.panel
            #expect(panel.isVisible)
            #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
            #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
            #expect(panel.level == .floating)
            #expect(panel.styleMask.contains(.nonactivatingPanel), "clicking the sidebar does not take the browser's place in front")
            #expect(panel.frame.width == CGFloat(stage.model.sidebarWidth))

            // The show/hide shortcut runs the command; the window follows.
            try await stage.model.perform(CommandCatalog.ID.sidebarToggle)
            #expect(await eventually { !panel.isVisible })
            try await stage.model.perform(CommandCatalog.ID.sidebarToggle)
            #expect(await eventually { panel.isVisible })
        }
    }

    @Test("a floating sidebar remembers where it was put and how wide it was made")
    func floatingFrame() async throws {
        try await withStage { stage in
            let controller = stage.controller.sidebar
            let panel = controller.panel
            let moved = NSRect(x: 420, y: 180, width: 320, height: 640)
            panel.setFrame(moved, display: true)
            controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
            #expect(stage.model.sidebarWidth == 320)
            #expect(PanelFrameStore(store: stage.model.store).frame(for: "sidebar.floating") == moved)

            // Hidden and shown again, it comes back in the same place.
            stage.model.setSidebarVisible(false)
            #expect(await eventually { !panel.isVisible })
            stage.model.setSidebarVisible(true)
            #expect(await eventually { panel.isVisible })
            #expect(panel.frame == moved)
        }
    }

    @Test("Accessibility access is asked for only when docking is turned on, after one sentence, and never when declined")
    func accessibilityIsAskedLate() async throws {
        try await withStage { stage in
            let follower = stage.world.follower
            follower.setAccess(.notTrusted, afterRequest: .notTrusted)
            let controller = stage.controller.sidebar
            // Floating: nothing is asked and nothing is followed.
            #expect(controller.docking == .floating)
            #expect(follower.accessRequestCount == 0)
            #expect(follower.followRequests.isEmpty)

            // Docking is turned on: the sentence shows, and macOS has still not been asked.
            try stage.model.setSidebarMode(.dockedLeft)
            #expect(await eventually { controller.docking == .needsAccess(asked: false) })
            #expect(follower.accessRequestCount == 0)
            #expect(controller.panel.isVisible, "the sidebar keeps floating meanwhile")
            await stage.settle()
            #expect(speaks(controller.panel, "Accessibility access"))

            // "Keep Floating": back to floating, and macOS was never asked.
            controller.declineAccess()
            #expect(await eventually { stage.model.settings.sidebarMode == .floating && controller.docking == .floating })
            #expect(follower.accessRequestCount == 0)

            // Again, and this time "Continue": macOS is asked once.
            try stage.model.setSidebarMode(.dockedRight)
            #expect(await eventually { controller.docking == .needsAccess(asked: false) })
            controller.continueWithAccess()
            #expect(follower.accessRequestCount == 1)
            #expect(controller.docking == .needsAccess(asked: true))
            // The button now opens the Accessibility pane of System Settings.
            controller.continueWithAccess()
            #expect(stage.world.openedSystemURLs.urls.last == SystemSettingsPane.accessibility.url)
            #expect(follower.accessRequestCount == 1)

            // Once access is given the sidebar docks by itself.
            follower.setAccess(.trusted)
            #expect(await eventually(timeout: 5) { controller.docking == .docked })
        }
    }

    // MARK: The command bar's window

    @Test("the command bar is a centred panel above everything, sized by arithmetic, and Escape closes it with nothing else done")
    func commandBarPanel() async throws {
        try await withStage { stage in
            let panel = stage.controller.commandBar.panel
            #expect(!panel.isVisible)
            #expect(panel.level == .modalPanel)
            #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
            #expect(panel.styleMask.contains(.nonactivatingPanel))

            let callsBefore = stage.world.chrome.calls.count + stage.world.safari.calls.count
            let documentBefore = stage.model.store.document
            let activeBefore = stage.model.activeSpaceID

            await stage.model.openCommandBar()
            #expect(await eventually { panel.isVisible })
            let screen = stage.controller.services.screens.underPointer()
            #expect(abs(panel.frame.midX - screen.midX) <= 1, "centred")
            #expect(panel.frame.width == CommandBarMetrics.width)
            #expect(panel.frame.height == CommandBarMetrics.height(for: stage.model.commandBar))
            let top = panel.frame.maxY

            // Typing changes the list and the height; the field stays where it is.
            stage.model.setCommandBarQuery("zzzz no such thing qqqq")
            #expect(await eventually { panel.frame.height == CommandBarMetrics.height(for: stage.model.commandBar) })
            #expect(panel.frame.maxY == top)

            // Escape.
            panel.cancelOperation(nil)
            #expect(await eventually { !panel.isVisible })
            #expect(!stage.model.commandBar.isOpen)
            #expect(stage.world.chrome.calls.count + stage.world.safari.calls.count == callsBefore)
            #expect(stage.model.store.document == documentBefore)
            #expect(stage.model.activeSpaceID == activeBefore)
            #expect(stage.model.undoOffer == nil)
        }
    }

    @Test("the command bar's rows are the engine's results in the engine's order")
    func commandBarRows() async throws {
        try await withStage { stage in
            await stage.model.openCommandBar(query: "li")
            await stage.settle()
            let state = stage.model.commandBar
            #expect(!state.results.isEmpty)
            let spoken = spokenText(in: stage.controller.commandBar.panel)
            // Each visible result is drawn, in the same order as the engine gave them.
            let labels = state.results.prefix(6).map { normalisedForReading(String($0.title.prefix(18))) }
            var cursor = spoken.startIndex
            for label in labels {
                guard let found = spoken[cursor...].firstIndex(where: { normalisedForReading($0).contains(label) }) else {
                    Issue.record("“\(label)” is missing or out of order")
                    return
                }
                cursor = spoken.index(after: found)
            }
            // The arithmetic that places rows agrees with the sections.
            #expect(CommandBarMetrics.offset(ofResultAt: 0, in: state) == CommandBarMetrics.listPadding + CommandBarMetrics.sectionHeight)
            #expect(CommandBarMetrics.listContentHeight(for: state)
                    == CGFloat(state.results.count) * CommandBarMetrics.rowHeight
                    + CGFloat(state.sections.count) * CommandBarMetrics.sectionHeight + 2 * CommandBarMetrics.listPadding)
        }
    }

    // MARK: Windows the model asks for

    @Test("the window that matches the model's panel is shown, and closed when the model moves on")
    func router() async throws {
        try await withStage { stage in
            let router = stage.controller.panels
            #expect(router.window == nil)
            stage.model.showPanel(.archive)
            #expect(await eventually { router.window?.title == "Archive" })
            #expect(router.showing == .archive)
            #expect(router.window?.styleMask.contains(.resizable) == true)

            let work = try #require(stage.world.space(named: "Work"))
            stage.model.showPanel(.spaceEditor(work.id))
            #expect(await eventually { router.window?.title == "Edit Space" })

            stage.model.dismissPanel()
            #expect(await eventually { router.window == nil })

            // Closing the window by hand tells the model.
            stage.model.showPanel(.archive)
            #expect(await eventually { router.window != nil })
            router.window?.close()
            #expect(await eventually { stage.model.panel == nil })
        }
    }

    @Test("a panel nobody has registered is dismissed, and registering one shows it")
    func routerRegistration() async throws {
        try await withStage { stage in
            // A router of its own, with only the built-in panels: the app's router has every
            // window registered by now.
            #expect(stage.controller.panels.isRegistered(.settings))
            stage.controller.panels.stop()
            let router = PanelRouter(model: stage.model, screens: stage.controller.services.screens)
            router.activates = false
            router.start()
            defer { router.stop() }
            #expect(!router.isRegistered(.settings))
            var unhandled: [Panel] = []
            let model = stage.model
            router.unhandled = { panel in
                unhandled.append(panel)
                model.dismissPanel()
            }
            stage.model.showPanel(.settings(nil))
            #expect(await eventually { unhandled == [.settings(nil)] && stage.model.panel == nil })
            #expect(router.window == nil)

            // The engineer who builds settings registers it; nothing else changes.
            router.register(.settings) { _, _ in
                PanelPresentation(title: "Settings", size: NSSize(width: 500, height: 400), style: .window(resizable: false, frameKey: nil)) {
                    EmptyState(systemName: "gearshape", title: "Settings", message: "A stand-in for the test.")
                }
            }
            stage.model.showPanel(.settings(nil))
            #expect(await eventually { router.window?.title == "Settings" })
        }
    }

    @Test("the Space picker moves the current tab to the Space that is chosen")
    func spacePicker() async throws {
        try await withStage { stage in
            let tab = try #require(stage.model.currentTab)
            let side = try #require(stage.world.space(named: "Side Project"))
            try await stage.model.perform(CommandCatalog.ID.tabMoveToSpace)
            let router = stage.controller.panels
            #expect(await eventually { router.window != nil })
            await stage.settle()
            let window = try #require(router.window)
            #expect(window is LifeboatPanel)
            for name in ["Work", "Personal", "Side Project", "Reading"] { #expect(speaks(window, name)) }

            try await stage.model.chooseSpace(side.id)
            await stage.settle()
            #expect(stage.model.panel == nil)
            #expect(router.window == nil)
            #expect(stage.model.session.tabs(in: side.id).contains { $0.title == tab.title })
        }
    }
}
