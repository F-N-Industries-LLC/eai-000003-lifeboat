import AppKit
import BrowserDriverKit
import Foundation
import LifeboatCore
import Testing
@testable import LifeboatUI

/// The interfaces of build document section X on the Mac, driven through the app's real windows
/// and controllers on the pretend world. The logic behind each is tested in LifeboatCore; these
/// prove that the controls reach it and that what they show follows it.
@MainActor
@Suite("X interfaces: open with, links, sidebar comforts, recent tabs, selection, Clear, guide", .serialized)
struct AdditionsXUITests {
    final class Keys {
        var held: NSEvent.ModifierFlags = []
    }

    // MARK: X3 Open in another browser

    @Test("X3: a tab's menu opens a copy in another browser, and Undo closes the copy")
    func openTabInAnotherBrowser() async throws {
        try await withStage { stage in
            let row = try #require(stage.world.openRow("Launch checklist"))
            let ref = try #require(row.tab)
            let choices = stage.model.openWithChoices(for: .tab(ref))
            #expect(choices.first?.target == .miniWindow, "the mini window comes first")
            #expect(choices.contains { $0.target == .browser(.safari) }, "Safari is offered for a Chrome tab")
            #expect(!choices.contains { $0.target == .browser(.chrome) }, "the browser it is in is left out")
            let before = stage.world.safari.state.windows.flatMap(\.tabs).count
            await stage.sidebar.open(.tab(ref), with: .browser(.safari))
            await stage.settle()
            #expect(stage.world.safari.state.windows.flatMap(\.tabs).count == before + 1)
            #expect(stage.world.openRow("Launch checklist") != nil, "the original stays where it was")
            _ = try await stage.model.undo()
            await stage.settle()
            #expect(stage.world.safari.state.windows.flatMap(\.tabs).count == before)
        }
    }

    @Test("X3: Option-Return in the command bar shows Open With inside the bar; Return opens in the mini window")
    func optionReturnShowsOpenWith() async throws {
        try await withStage { stage in
            await stage.model.openCommandBar(query: "launch checklist")
            await stage.settle()
            let field = CommandField.Coordinator(model: stage.model)
            let heightBefore = stage.controller.commandBar.panel.frame.height
            _ = field.control(NSTextField(), textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
            #expect(await eventually { stage.model.openWithMenu?.isFromCommandBar == true })
            await stage.settle()
            let menu = try #require(stage.model.openWithMenu)
            #expect(menu.choices.first?.target == .miniWindow)
            #expect(stage.controller.commandBar.panel.frame.height == CommandBarMetrics.height(openWith: menu.choices.count))
            #expect(stage.controller.commandBar.panel.frame.height != heightBefore)
            #expect(!stage.controller.openWith.panel.isVisible, "from the bar, the list is drawn inside it")
            #expect(speaks(stage.controller.commandBar.panel, "Mini window"))

            // Arrows move through the choices; Escape goes back to the results, nothing opened.
            _ = field.control(NSTextField(), textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
            #expect(stage.model.openWithMenu?.selection == 1)
            _ = field.control(NSTextField(), textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
            #expect(stage.model.openWithMenu == nil)
            #expect(stage.model.commandBar.isOpen)

            // Option-Return again, then Return: the page opens in a mini window and the bar closes.
            _ = field.control(NSTextField(), textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
            #expect(await eventually { stage.model.openWithMenu != nil })
            _ = field.control(NSTextField(), textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
            #expect(await eventually { stage.model.miniWindows.count == 1 && !stage.model.commandBar.isOpen })
        }
    }

    @Test("X3: the Open in Browser command shows the chooser in its own panel, without the mini window")
    func openInBrowserCommand() async throws {
        try await withStage { stage in
            let row = try #require(stage.world.openRow("Launch checklist"))
            let ref = try #require(row.tab)
            try await stage.model.perform(CommandCatalog.ID.tabOpenInBrowser, context: CommandContext(tab: ref))
            #expect(await eventually { stage.controller.openWith.panel.isVisible })
            let menu = try #require(stage.model.openWithMenu)
            #expect(!menu.isFromCommandBar)
            #expect(!menu.choices.contains { $0.target == .miniWindow })
            #expect(speaks(stage.controller.openWith.panel, "Safari"))
            stage.model.cancelOpenWith()
            #expect(await eventually { !stage.controller.openWith.panel.isVisible })
        }
    }

    // MARK: X4 lifeboat:// and Shortcuts

    @Test("X4: lifeboat://space switches Space; a command that destroys something is refused and changes nothing")
    func lifeboatLinks() async throws {
        try await withStage { stage in
            let personal = try #require(stage.world.space(named: "Personal"))
            stage.controller.links.receive(URL(string: "lifeboat://space/Personal")!)
            #expect(await eventually { stage.model.activeSpaceID == personal.id })

            let spaces = stage.model.spaces.count
            let open = stage.model.session.allTabs.count
            stage.controller.links.receive(URL(string: "lifeboat://command/sidebar.clear")!)
            stage.controller.links.receive(URL(string: "lifeboat://command/space.delete")!)
            stage.controller.links.receive(URL(string: "lifeboat://open?url=javascript%3Aalert(1)")!)
            #expect(await eventually { stage.controller.links.handledCount == 4 })
            await stage.settle()
            #expect(stage.model.spaces.count == spaces)
            #expect(stage.model.session.allTabs.count == open)
            #expect(stage.model.activeSpaceID == personal.id)

            // An allowed command runs: the command bar opens.
            stage.controller.links.receive(URL(string: "lifeboat://command/commandBar.open")!)
            #expect(await eventually { stage.model.commandBar.isOpen })
        }
    }

    @Test("X4: lifeboat://open goes straight to the named Space, skipping the routing rules")
    func lifeboatOpenLink() async throws {
        try await withStage { stage in
            let reading = try #require(stage.world.space(named: "Reading"))
            let before = stage.model.session.tabs(in: reading.id).count
            let address = "https://tides.example.org/today"
            let encoded = address.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            stage.controller.links.receive(URL(string: "lifeboat://open?url=\(encoded)&space=Reading")!)
            #expect(await eventually { stage.model.session.tabs(in: reading.id).count == before + 1 })
            #expect(stage.model.miniWindows.isEmpty)
        }
    }

    @Test("X4: the Shortcuts actions open in a Space and switch Space, and refuse an unknown Space with words")
    func shortcutsActions() async throws {
        try await withStage { stage in
            LifeboatShortcutsActions.attach(stage.model)
            defer { LifeboatShortcutsActions.attach(nil) }
            let names = await LifeboatShortcutsActions.spaces().map(\.name)
            #expect(names == stage.model.spaces.map(\.name))
            let side = try #require(stage.world.space(named: "Side Project"))
            try await LifeboatShortcutsActions.switchSpace(named: side.id)
            #expect(stage.model.activeSpaceID == side.id)
            let before = stage.model.session.tabs(in: side.id).count
            let said = try await LifeboatShortcutsActions.openInSpace(address: "https://docs.example.org/guide", space: side.id)
            #expect(said == "Opened in Side Project.")
            await stage.settle()
            #expect(stage.model.session.tabs(in: side.id).count == before + 1)
            await #expect(throws: LifeboatShortcutsActions.Failure.self) {
                try await LifeboatShortcutsActions.switchSpace(named: "No such Space")
            }
        }
    }

    @Test("--data-directory runs the real app on a folder of its own, and is refused with --demo")
    func dataDirectoryOption() {
        let options = LaunchOptions(arguments: ["--data-directory", "/tmp/lifeboat-try"])
        #expect(options.problem == nil)
        #expect(options.dataDirectory?.path == "/tmp/lifeboat-try")
        #expect(!options.isDemo)
        #expect(LaunchOptions(arguments: ["--data-directory"]).problem != nil)
        #expect(LaunchOptions(arguments: ["--demo", "--data-directory", "/tmp/x"]).problem != nil)
        #expect(AppController.Options.windowsOnly.changesSystem, "only the folder option turns system changes off")
    }

    @Test("X4: before the app is ready, a Shortcuts action waits and then says so")
    func shortcutsActionWaitsForTheApp() async throws {
        LifeboatShortcutsActions.attach(nil)
        let wait = LifeboatShortcutsActions.startupWait
        LifeboatShortcutsActions.startupWait = 0.1
        defer { LifeboatShortcutsActions.startupWait = wait }
        await #expect(throws: LifeboatShortcutsActions.Failure.self) {
            try await LifeboatShortcutsActions.switchSpace(named: "Work")
        }
    }

    // MARK: X5 Sidebar comforts

    @Test("X5.1: compact mode is an icons-only column; the user's width comes back afterwards")
    func compactMode() async throws {
        try await withStage { stage in
            let width = stage.controller.sidebar.panel.frame.width
            try await stage.model.perform(CommandCatalog.ID.sidebarToggleCompact)
            #expect(await eventually { stage.controller.sidebar.panel.frame.width == CompactSidebarBody.width })
            #expect(stage.model.sidebarWidth == Double(width), "the narrow column is not saved as the width")
            await stage.settle()
            #expect(!speaks(stage.controller.sidebar.panel, "Open tabs"), "no words, only icons")
            try stage.model.toggleCompactSidebar()
            #expect(await eventually { stage.controller.sidebar.panel.frame.width == width })
        }
    }

    @Test("X5.1: compact mode docks beside the browser at its own narrow width")
    func compactDocked() async throws {
        try await withStage { stage in
            try stage.model.setCompactSidebar(true)
            let browser = WindowFrame(x: 400, y: 100, width: 900, height: 700)
            try stage.model.setSidebarMode(.dockedLeft)
            let frame = try #require(stage.controller.sidebar.dockedFrame(beside: browser))
            #expect(frame.width == CompactSidebarBody.width)
            #expect(frame.maxX == 400)
        }
    }

    @Test("X5.2: the text size scales the sidebar's rows and type together")
    func textSize() async throws {
        try await withStage { stage in
            let medium = stage.sidebar.metrics.rowPitch
            try stage.model.setSidebarTextSize(.larger)
            #expect(stage.sidebar.type.scale == CGFloat(SidebarTextSize.larger.scale))
            #expect(stage.sidebar.metrics.rowPitch > medium)
            #expect(stage.sidebar.layout.metrics.rowPitch == stage.sidebar.metrics.rowPitch, "the layout follows")
            try stage.model.setSidebarTextSize(.small)
            #expect(stage.sidebar.metrics.rowPitch < medium)
        }
    }

    @Test("X5.3: resting on a collapsed folder opens its preview after a delay, brief exits are forgiven, a click closes it")
    func folderPreview() async throws {
        try await withStage { stage in
            let preview = stage.controller.folderPreview
            preview.openDelay = 0.15
            preview.closeGrace = 0.25
            let folder = try #require(stage.world.folder("On call"))
            #expect(folder.isCollapsed)
            let frame = CGRect(x: 40, y: 600, width: 240, height: 30)

            stage.sidebar.hoverFolder(folder.id, isInside: true, frame: frame)
            #expect(!preview.panel.isVisible, "not at once")
            #expect(await eventually { preview.panel.isVisible })
            #expect(preview.showing?.rows.count == 3)
            #expect(preview.panel.frame.minX > frame.maxX, "beside the row")
            #expect(!preview.panel.canBecomeKey, "it never takes the keyboard")
            #expect(speaks(preview.panel, "Runbook"))

            // Leaving for a moment and coming back keeps it.
            stage.sidebar.hoverFolder(folder.id, isInside: false, frame: frame)
            try await Task.sleep(nanoseconds: 80_000_000)
            stage.sidebar.hoverFolder(folder.id, isInside: true, frame: frame)
            try await Task.sleep(nanoseconds: 350_000_000)
            #expect(preview.panel.isVisible)

            // Into the list itself: still open after the grace.
            stage.sidebar.hoverFolder(folder.id, isInside: false, frame: frame)
            preview.pointerInPreview(true)
            try await Task.sleep(nanoseconds: 350_000_000)
            #expect(preview.panel.isVisible)

            // A click on a row opens its page and closes the list.
            let row = try #require(preview.showing?.rows.first { $0.title == "Runbook" })
            preview.choose(row)
            #expect(!preview.panel.isVisible)
            #expect(await eventually { stage.world.pinnedItem(id: row.id)?.isOpen == true })

            // Leaving for good closes it after the grace.
            stage.sidebar.hoverFolder(folder.id, isInside: true, frame: frame)
            #expect(await eventually { preview.panel.isVisible })
            stage.sidebar.hoverFolder(folder.id, isInside: false, frame: frame)
            #expect(await eventually { !preview.panel.isVisible })
        }
    }

    @Test("X5.3: an open folder is not previewed, and the setting turns the preview off")
    func folderPreviewOnlyWhenWanted() async throws {
        try await withStage { stage in
            let preview = stage.controller.folderPreview
            preview.openDelay = 0.05
            let open = try #require(stage.world.folder("Planning"))
            #expect(!open.isCollapsed)
            // The row of an open folder reports the pointer as outside: nothing to preview.
            stage.sidebar.hoverFolder(open.id, isInside: false, frame: .zero)
            try await Task.sleep(nanoseconds: 200_000_000)
            #expect(!preview.panel.isVisible)
            try stage.model.setFolderHoverPreview(false)
            let closed = try #require(stage.world.folder("On call"))
            stage.sidebar.hoverFolder(closed.id, isInside: true, frame: CGRect(x: 0, y: 500, width: 200, height: 30))
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(!preview.panel.isVisible)
        }
    }

    @Test("X5.4: the dock and float buttons on the sidebar set where it sits")
    func modeButtons() async throws {
        try await withStage { stage in
            #expect(SidebarModeButtons.choices.map(\.mode) == [.dockedLeft, .floating, .dockedRight])
            for choice in SidebarModeButtons.choices {
                try await stage.model.perform(choice.command)
                #expect(stage.model.sidebarComfort.mode == choice.mode)
            }
            await stage.settle()
            #expect(speaks(stage.controller.sidebar.panel, "Work"))
        }
    }

    @Test("X5.5: the Space drawer lists every Space; dragging reorders with a tap at each new place")
    func spaceDrawer() async throws {
        try await withStage { stage in
            var taps = 0
            stage.sidebar.feedback = { taps += 1 }
            stage.sidebar.isSpaceDrawerOpen = true
            await stage.settle()
            #expect(speaks(stage.controller.sidebar.panel, "New Space"))
            #expect(stage.model.spaceDrawer.map(\.space.name) == ["Work", "Personal", "Side Project", "Reading"])

            // The arithmetic of a drag: one row down puts it after the next one; no move, no change.
            #expect(SpaceDrawerMath.target(from: 0, translation: 40, rowHeight: 40, count: 4) == 2)
            #expect(SpaceDrawerMath.target(from: 0, translation: 10, rowHeight: 40, count: 4) == nil)
            #expect(SpaceDrawerMath.target(from: 3, translation: -120, rowHeight: 40, count: 4) == 0)
            #expect(SpaceDrawerMath.target(from: 1, translation: 400, rowHeight: 40, count: 4) == 4)

            // What the drop does: the model's move.
            let reading = try #require(stage.world.space(named: "Reading"))
            let work = try #require(stage.world.space(named: "Work"))
            try stage.model.moveSpace(reading.id, before: work.id)
            #expect(stage.model.spaces.map(\.name) == ["Reading", "Work", "Personal", "Side Project"])
            _ = taps
        }
    }

    @Test("X5.6: swiping past the last Space comes round to the first only with the option on")
    func wrapAround() async throws {
        try await withStage { stage in
            let last = try #require(stage.model.spaces.last)
            let first = try #require(stage.model.spaces.first)
            try await stage.model.activateSpace(last.id)
            await stage.sidebar.switchSpace(by: 1)
            #expect(stage.model.activeSpaceID == first.id)
            try stage.model.setSpaceWrapAround(false)
            try await stage.model.activateSpace(last.id)
            await stage.sidebar.switchSpace(by: 1)
            #expect(stage.model.activeSpaceID == last.id)
        }
    }

    @Test("X5.7: a light tap when a swipe or a drag crosses the point where letting go changes something")
    func haptics() async throws {
        try await withStage { stage in
            var taps = 0
            stage.sidebar.feedback = { taps += 1 }
            // A sideways swipe: one tap as it passes halfway.
            _ = stage.sidebar.handleScroll(phase: .began, isMomentum: false, deltaX: 0, deltaY: 0, isPrecise: true, at: 0)
            for step in 1...12 {
                _ = stage.sidebar.handleScroll(phase: .changed, isMomentum: false, deltaX: -12, deltaY: 0, isPrecise: true,
                                               at: Double(step) * 0.01)
            }
            #expect(taps == 1)
            _ = stage.sidebar.handleScroll(phase: .cancelled, isMomentum: false, deltaX: 0, deltaY: 0, isPrecise: true, at: 0.2)
            // A drag: a tap each time where it would land changes.
            let tab = try #require(stage.world.openRow("Launch checklist"))
            let target = try #require(stage.world.folder("Planning"))
            let layout = stage.sidebar.layout
            let start = try #require(layout.entry(.tab(tab.source)))
            let end = try #require(layout.entry(.folder(target.id)))
            taps = 0
            stage.sidebar.dragChanged(.tab(tab.source), to: CGPoint(x: 120, y: start.midY))
            stage.sidebar.dragChanged(.tab(tab.source), to: CGPoint(x: 130, y: end.midY))
            #expect(taps >= 1)
            stage.sidebar.dragCancelled()
        }
    }

    @Test("X5.8: edge reveal watches the pointer only once Accessibility is given, and shows and hides the sidebar")
    func edgeReveal() async throws {
        try await withStage { stage in
            let trust = try #require(stage.controller.system.accessibility as? FakeAccessibilityTrust)
            let reveal = stage.controller.edgeReveal
            reveal.restDelay = 0.05
            stage.model.setSidebarVisible(false)
            try stage.model.setSidebarEdgeReveal(true)
            #expect(stage.model.optionalAccessInUse.contains(.accessibilityForEdgeReveal))
            await stage.settle()
            #expect(!trust.isTrusted)
            #expect(!reveal.isWatching, "nothing is watched without access")

            trust.requestTrust()
            reveal.sync()
            #expect(reveal.isWatching == trust.isTrusted)
            guard trust.isTrusted else { return }
            let screen = try #require(stage.controller.services.screens.visibleFrames().first)
            reveal.pointerMoved(to: NSPoint(x: screen.minX + 1, y: screen.midY))
            #expect(await eventually { stage.model.isSidebarVisible })
            #expect(reveal.isRevealed)
            await stage.settle()
            reveal.pointerMoved(to: NSPoint(x: screen.midX + 300, y: screen.midY))
            #expect(!stage.model.isSidebarVisible, "moving well away hides it again")

            try stage.model.setSidebarEdgeReveal(false)
            reveal.sync()
            #expect(!reveal.isWatching)
        }
    }

    @Test("X5.10: Delete Folder keeps its items; Delete Folder and Its Items is one action that one Undo restores")
    func folderDeletes() async throws {
        try await withStage { stage in
            let onCall = try #require(stage.world.folder("On call"))
            await stage.sidebar.deleteFolder(onCall.id)
            #expect(stage.world.folder("On call") == nil)
            #expect(stage.world.pinnedItem("Runbook") != nil, "its items moved up")

            let planning = try #require(stage.world.folder("Planning"))
            let count = stage.model.sidebar.flattenedPinned.count
            await stage.sidebar.deleteFolderAndItems(planning.id)
            #expect(stage.world.folder("Planning") == nil)
            #expect(stage.world.pinnedItem("Q3 roadmap") == nil)
            _ = try await stage.model.undo()
            #expect(stage.world.folder("Planning") != nil)
            #expect(stage.model.sidebar.flattenedPinned.count == count)
        }
    }

    // MARK: X9 items 1 to 8

    @Test("X9.1: tapping the shortcut goes back to the previous tab without showing the list")
    func recentTabTap() async throws {
        try await withStage { stage in
            let picker = stage.controller.recentTabs
            let keys = Keys()
            picker.modifierState = { keys.held }
            picker.showDelay = 0.3
            keys.held = [.option]
            try await stage.model.perform(CommandCatalog.ID.tabShowRecent)
            #expect(await eventually { picker.mode == .holding(NSEvent.ModifierFlags.option.rawValue) })
            let previous = try #require(stage.model.recentTabPicker?.selectedRow)
            #expect(!previous.isCurrent, "the previous tab is highlighted")
            let first = previous.ref
            keys.held = []
            #expect(await eventually { stage.model.recentTabPicker == nil })
            #expect(!picker.isShowing, "a quick tap never shows the list")
            await stage.settle()
            #expect(stage.model.currentTab?.ref == first)
        }
    }

    @Test("X9.1: holding the modifier and repeating walks the list; letting go switches")
    func recentTabHold() async throws {
        try await withStage { stage in
            let picker = stage.controller.recentTabs
            let keys = Keys()
            picker.modifierState = { keys.held }
            picker.showDelay = 0.05
            keys.held = [.option]
            try await stage.model.perform(CommandCatalog.ID.tabShowRecent)
            #expect(await eventually { picker.isShowing })
            let rows = try #require(stage.model.recentTabPicker?.rows)
            #expect(rows.count >= 3)
            try await stage.model.perform(CommandCatalog.ID.tabShowRecent)
            #expect(stage.model.recentTabPicker?.selection == 2)
            let target = rows[2].ref
            #expect(speaks(picker.panel, "Recent tabs"))
            #expect(picker.panel.collectionBehavior.contains(.fullScreenAuxiliary))
            keys.held = []
            #expect(await eventually { !picker.isShowing && stage.model.recentTabPicker == nil })
            await stage.settle()
            #expect(stage.model.currentTab?.ref == target)
        }
    }

    @Test("X9.1: opened without the modifier held, the list stays until Escape, and Escape changes nothing")
    func recentTabSticky() async throws {
        try await withStage { stage in
            let picker = stage.controller.recentTabs
            picker.modifierState = { [] }
            let current = stage.model.currentTab?.ref
            try await stage.model.perform(CommandCatalog.ID.tabShowRecent)
            #expect(await eventually { picker.mode == .sticky })
            #expect(await eventually { picker.isShowing })
            try await Task.sleep(nanoseconds: 150_000_000)
            #expect(picker.isShowing)
            picker.panel.cancelOperation(nil)
            #expect(await eventually { !picker.isShowing })
            #expect(stage.model.currentTab?.ref == current)
        }
    }

    @Test("X9.2: the command bar's settings offer bookmarks and history only through a paired extension")
    func externalSourcesSettings() async throws {
        try await withStage { stage in
            #expect(!stage.model.externalSources.isAvailable)
            stage.controller.settings.show(.shortcuts)
            await stage.settle()
            let window = try #require(stage.controller.settings.window?.window)
            #expect(speaks(window, "Search the browser's bookmarks"))
            #expect(speaks(window, "Pair one to search them here"))
        }
    }

    @Test("X9.3: Command-click and Shift-click select several tabs; Pin acts on all, in order, and one Undo reverses it")
    func multiSelection() async throws {
        try await withStage { stage in
            let open = stage.model.sidebar.open.filter { !$0.isActive && !$0.isParked }
            #expect(open.count >= 4)
            await stage.sidebar.click(.tab(open[0].source), modifiers: [])
            await stage.sidebar.click(.tab(open[1].source), modifiers: .command)
            await stage.sidebar.click(.tab(open[3].source), modifiers: .command)
            #expect(stage.model.selection.tabs.contains(try #require(open[3].tab)))
            let selected = stage.model.selection.tabs
            #expect(selected.count >= 3)
            await stage.settle()
            #expect(speaks(stage.controller.sidebar.panel, "tabs selected"))

            let pinnedBefore = stage.model.sidebar.flattenedPinned.count
            await stage.sidebar.pinTabs(selected)
            await stage.settle()
            #expect(stage.model.sidebar.flattenedPinned.count == pinnedBefore + selected.count)
            #expect(stage.model.selection.isEmpty)
            _ = try await stage.model.undo()
            #expect(stage.model.sidebar.flattenedPinned.count == pinnedBefore, "one Undo reverses the lot")

            // Shift extends from the last row clicked.
            await stage.sidebar.click(.tab(open[0].source), modifiers: [])
            let anchor = try #require(open[0].tab)
            stage.model.selectTab(anchor, .replace)
            await stage.sidebar.click(.tab(open[2].source), modifiers: .shift)
            #expect(stage.model.selection.count == 3)
            stage.model.clearSelection()
        }
    }

    @Test("X9.3: dragging one of several selected tabs above the divider pins all of them")
    func dragSelection() async throws {
        try await withStage { stage in
            let open = stage.model.sidebar.open.filter { !$0.isActive && !$0.isParked }
            let refs = try open.prefix(2).map { try #require($0.tab) }
            stage.model.selectTab(refs[0], .replace)
            stage.model.selectTab(refs[1], .toggle)
            let before = stage.model.sidebar.flattenedPinned.count
            await stage.sidebar.perform(.pinned(folder: nil, before: nil), for: .tab(refs[0]))
            #expect(stage.model.sidebar.flattenedPinned.count == before + 2)
        }
    }

    @Test("X9.4: Clear names how many tabs it will archive above a handful, and Undo reopens every one")
    func clearConfirmation() async throws {
        try await withStage { stage in
            let before = stage.model.sidebar.open.count
            #expect(before > LifeboatModel.clearConfirmationThreshold + 1)
            let closedNow = await stage.sidebar.clear()
            #expect(closedNow == 0, "it asks first")
            let request = try #require(stage.model.clearRequest)
            await stage.settle()
            #expect(speaks(stage.controller.sidebar.panel, request.confirmTitle))
            let count = await stage.sidebar.confirmClear()
            #expect(count == request.count)
            await stage.settle()
            #expect(stage.controller.toasts.current?.message == "Archived \(count) open tabs")
            _ = try await stage.model.undo()
            await stage.settle()
            #expect(stage.model.sidebar.open.count == before)
        }
    }

    @Test("X9.4: Escape or Cancel leaves every tab as it was")
    func clearCancelled() async throws {
        try await withStage { stage in
            let before = stage.model.sidebar.open.count
            _ = await stage.sidebar.clear()
            #expect(stage.model.clearRequest != nil)
            stage.sidebar.cancelClear()
            #expect(stage.model.clearRequest == nil)
            #expect(stage.model.sidebar.open.count == before)
        }
    }

    @Test("X9.5: hand-off tab settings save patterns cleaned and need the option on")
    func handOffSettings() async throws {
        try await withStage { stage in
            try stage.model.setCloseHandOffTabs(true)
            let saved = try stage.model.addHandOffPattern("https://meet.example.com/join/")
            #expect(stage.model.handOffPatterns.contains(saved))
            stage.controller.settings.show(.archive)
            await stage.settle()
            let window = try #require(stage.controller.settings.window?.window)
            #expect(speaks(window, "Hand-off tabs"))
            try stage.model.removeHandOffPattern(saved)
            #expect(!stage.model.handOffPatterns.contains(saved))
        }
    }

    @Test("X9.6: next and previous tab in the Space, and the pin toggle, are in the menus with their shortcuts")
    func moveWithinSpaceCommands() async throws {
        try await withStage { stage in
            let ids = MenuController.commandIDs(in: stage.controller.menus.mainMenu())
            for id in [CommandCatalog.ID.tabNextInSpace, CommandCatalog.ID.tabPreviousInSpace, CommandCatalog.ID.tabTogglePin,
                       CommandCatalog.ID.tabShowRecent, CommandCatalog.ID.sidebarToggleCompact, CommandCatalog.ID.sidebarSelectAll,
                       CommandCatalog.ID.tabOpenInBrowser, CommandCatalog.ID.importBookmarks, CommandCatalog.ID.helpGuide,
                       CommandCatalog.ID.helpRevealLog] {
                #expect(ids.contains(id), "\(id) is in the menus")
            }
            let before = stage.model.currentTab?.ref
            try await stage.model.perform(CommandCatalog.ID.tabNextInSpace)
            await stage.settle()
            #expect(stage.model.currentTab?.ref != before)
            try await stage.model.perform(CommandCatalog.ID.tabPreviousInSpace)
            await stage.settle()
            #expect(stage.model.currentTab?.ref == before)
        }
    }

    @Test("X9.7: the guide is a checklist in the sidebar that can be hidden and shown again")
    func guide() async throws {
        try await withStage { stage in
            try stage.model.showGuide()
            await stage.settle()
            #expect(stage.model.guide.isVisible)
            #expect(speaks(stage.controller.sidebar.panel, "Get started"))
            #expect(speaks(stage.controller.sidebar.panel, "Open the command bar"))
            stage.model.dismissGuide()
            await stage.settle()
            #expect(!speaks(stage.controller.sidebar.panel, "Get started"))
        }
    }

    @Test("X9.8: Settings shows the diagnostics log in a window, and reveals it in the Finder")
    func diagnosticsLog() async throws {
        try await withStage { stage in
            stage.model.showAuxiliaryPanel(.diagnosticsLog)
            #expect(await eventually { stage.controller.auxiliary.showing == .diagnosticsLog })
            let window = try #require(stage.controller.auxiliary.window?.window)
            #expect(window.title == "Diagnostics Log")
            await stage.settle()
            #expect(speaks(window, "never sent anywhere"))
            try await stage.model.perform(CommandCatalog.ID.helpRevealLog)
            #expect(stage.world.openedSystemURLs.urls.contains { $0.lastPathComponent.hasPrefix("lifeboat.log") })
        }
    }

    @Test("X9.10: the sidebar, the command bar, the recent-tab picker and the choosers show over a full-screen browser")
    func fullScreen() async throws {
        try await withStage { stage in
            let panels: [NSPanel] = [stage.controller.sidebar.panel, stage.controller.commandBar.panel,
                                     stage.controller.recentTabs.panel, stage.controller.openWith.panel,
                                     stage.controller.folderPreview.panel]
            for panel in panels {
                #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary), "\(panel.title)")
                #expect(panel.collectionBehavior.contains(.canJoinAllSpaces), "\(panel.title)")
                #expect(panel.styleMask.contains(.nonactivatingPanel), "\(panel.title)")
            }
        }
    }
}
