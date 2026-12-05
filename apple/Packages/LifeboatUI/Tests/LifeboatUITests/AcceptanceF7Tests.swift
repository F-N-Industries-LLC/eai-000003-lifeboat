import AppKit
import BrowserDriverKit
import LifeboatCore
import Testing
@testable import LifeboatUI

/// F7, the command bar and the quick keys: every acceptance scenario, driven through the hot
/// keys and the command bar's real field on the pretend browsers.
@Suite("F7 acceptance: command bar and quick keys")
@MainActor
struct AcceptanceF7Tests {
    /// The command bar's text field, found in its real window.
    private func field(in stage: SnapshotStage) throws -> CommandTextField {
        func find(_ view: NSView) -> CommandTextField? {
            if let field = view as? CommandTextField { return field }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        let content = try #require(stage.controller.commandBar.panel.contentView)
        content.layoutSubtreeIfNeeded()
        return try #require(find(content), "the command bar has no text field")
    }

    /// Types into the field the way AppKit reports typing: the text changes, the delegate is told.
    private func type(_ text: String, into field: CommandTextField) throws {
        let delegate = try #require(field.delegate)
        var typed = ""
        for character in text {
            typed.append(character)
            field.stringValue = typed
            delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
    }

    /// Presses a key the field editor turns into a command (Return, Escape, the arrows).
    @discardableResult
    private func press(_ selector: Selector, in field: CommandTextField) throws -> Bool {
        let delegate = try #require(field.delegate)
        return delegate.control?(field, textView: NSTextView(), doCommandBy: selector) ?? false
    }

    private func hotKeys(_ stage: SnapshotStage) throws -> FakeHotKeyCenter {
        try #require(stage.controller.services.hotKeys as? FakeHotKeyCenter)
    }

    /// Given a tab titled "Q3 budget" open in another Space, when the user opens the command bar,
    /// types "q3 bud" and presses Return, then that Space becomes active and the tab is focused.
    @Test("typing “q3 bud” and pressing Return switches to the tab's Space and focuses the tab")
    func findATabInAnotherSpace() async throws {
        try await withStage(.bare) { stage in
            let world = stage.world
            let here = try world.model.createSpace(name: "Here", homeBrowser: .chrome)
            let finance = try world.model.createSpace(name: "Finance", homeBrowser: .safari)
            _ = try await world.openTab("Lunch menu", "https://food.example/menu", in: here.id)
            let budget = try #require(try await world.openTab("Q3 budget", "https://sheets.example/q3-budget", in: finance.id))
            _ = try await world.openTab("Q4 forecast", "https://sheets.example/q4", in: finance.id, activate: true)
            try await world.model.activateSpace(here.id)
            await stage.settle()
            #expect(world.model.activeSpaceID == here.id)
            world.safari.resetCalls()

            // The global shortcut, from whatever app is in front.
            stage.controller.noteFrontmost(bundleIdentifier: "com.apple.finder", isLifeboat: false)
            let shortcut = try #require(world.model.shortcuts.binding(for: CommandCatalog.ID.commandBarOpen)?.shortcut)
            #expect(await eventually { (try? hotKeys(stage).registered.contains(shortcut)) == true })
            #expect(try hotKeys(stage).press(shortcut))
            #expect(await eventually { stage.controller.commandBar.panel.isVisible })

            let field = try field(in: stage)
            try type("q3 bud", into: field)
            #expect(world.model.commandBar.query == "q3 bud")
            let first = try #require(world.model.commandBar.selectedResult)
            #expect(first.title == "Q3 budget")
            #expect(first.target == .tab(budget))

            #expect(try press(#selector(NSResponder.insertNewline(_:)), in: field))
            #expect(await eventually { world.model.activeSpaceID == finance.id })
            await stage.settle()
            #expect(world.safari.calls.contains(.focusTab(budget)), "Safari was asked to show the tab: \(world.safari.calls)")
            #expect(world.safari.state.windows.flatMap(\.tabs).first { $0.ref == budget }?.isActive == true)
            #expect(!world.model.commandBar.isOpen)
            #expect(await eventually { !stage.controller.commandBar.panel.isVisible })
            // And the sidebar now lists Finance's tabs, with that one marked.
            #expect(world.openRow("Q3 budget")?.isActive == true)
        }
    }

    /// Given the Cmd+T option is on and Chrome is frontmost, when the user presses Cmd+T, then the
    /// command bar opens and Chrome opens no new tab. The takeover is an event tap that exists only
    /// while the option is on, after Accessibility access was asked for with one sentence first.
    @Test("with the Cmd+T option on and Chrome in front, Cmd+T opens the command bar and Chrome opens no tab")
    func commandTReplacement() async throws {
        try await withStage { stage in
            let world = stage.world
            let taps = try #require(stage.controller.system.keyTaps as? FakeKeyTaps)
            let trust = try #require(stage.controller.system.accessibility as? FakeAccessibilityTrust)
            let chrome = world.chrome.descriptor.bundleIdentifier
            let commandT = TappedKey.commandT(to: 0)
            // This scenario is about what Cmd+T does, not about how quickly: on a machine loaded by
            // parallel builds the main thread can take longer than the real 0.25 s to answer, and
            // the key would then (correctly) go to Chrome. The fail-safe has its own test.
            stage.controller.newTab.answerWindow = 3

            // Option off: there is no tap at all, so the key is Chrome's.
            stage.controller.noteFrontmost(bundleIdentifier: chrome, isLifeboat: false)
            await stage.settle()
            #expect(taps.live == nil)
            #expect(await taps.press(commandT) == .pass)

            // Turning the option on shows the sentence first; macOS is not asked by itself.
            try world.model.setCommandBarReplacesNewTab(true)
            #expect(await eventually { stage.controller.newTab.state == .needsAccess })
            #expect(trust.requestCount == 0)
            #expect(taps.live == nil)
            stage.controller.newTab.requestAccess()
            #expect(trust.requestCount == 1)
            #expect(stage.controller.newTab.state == .active)

            let tabsBefore = world.chrome.state.windows.flatMap(\.tabs).count
            world.chrome.resetCalls()
            #expect(await taps.press(commandT) == .consume, "Lifeboat takes the key, so Chrome never sees it")
            #expect(await eventually { world.model.commandBar.isOpen && stage.controller.commandBar.panel.isVisible })
            await stage.settle()
            #expect(!world.chrome.calls.contains { if case .open = $0 { return true } else { return false } })
            #expect(world.chrome.state.windows.flatMap(\.tabs).count == tabsBefore, "Chrome opened no new tab")
            world.model.closeCommandBar()

            // Another app in front: the key is that app's.
            stage.controller.noteFrontmost(bundleIdentifier: "com.apple.TextEdit", isLifeboat: false)
            #expect(await taps.press(commandT) == .pass)
            // A browser that is not connected keeps its Cmd+T too.
            try world.model.disconnectBrowser(.safari)
            stage.controller.noteFrontmost(bundleIdentifier: world.safari.descriptor.bundleIdentifier, isLifeboat: false)
            await stage.settle()
            #expect(await taps.press(commandT) == .pass)
            #expect(!world.model.commandBar.isOpen)

            // Option off again: the tap is taken down.
            try world.model.setCommandBarReplacesNewTab(false)
            #expect(await eventually { taps.live == nil && stage.controller.newTab.state == .off })
        }
    }

    /// Given Safari is frontmost on any page, when the user presses the copy-address key, then the
    /// clipboard holds that page's address.
    @Test("with Safari in front, the copy-address key puts the page's address on the clipboard")
    func copyAddress() async throws {
        try await withStage { stage in
            let world = stage.world
            let keys = try hotKeys(stage)
            // Safari is in front, on a page of the Personal Space.
            let personal = try #require(world.space(named: "Personal"))
            try await world.model.activateSpace(personal.id)
            await stage.settle()
            let row = try #require(world.openRow("Tram 28 timetable"))
            await stage.sidebar.activate(.tab(row.source))
            stage.controller.noteFrontmost(bundleIdentifier: world.safari.descriptor.bundleIdentifier, isLifeboat: false)
            await stage.settle()
            #expect(world.model.currentTab?.url == "https://transit.example/lisbon/28")
            #expect(world.pasteboard.writes.isEmpty)

            let copy = try #require(world.model.shortcuts.binding(for: CommandCatalog.ID.tabCopyURL)?.shortcut)
            #expect(await eventually { keys.registered.contains(copy) })
            #expect(keys.press(copy))
            #expect(await eventually { world.pasteboard.string == "https://transit.example/lisbon/28" })

            // The Markdown key copies a link, and both keys can be rebound.
            let markdown = try #require(world.model.shortcuts.binding(for: CommandCatalog.ID.tabCopyMarkdownLink)?.shortcut)
            #expect(keys.press(markdown))
            #expect(await eventually { world.pasteboard.string == "[Tram 28 timetable](https://transit.example/lisbon/28)" })
            let rebound = try #require(Shortcut("Ctrl+Opt+Cmd+U"))
            try world.model.setShortcut(rebound, for: CommandCatalog.ID.tabCopyURL)
            #expect(await eventually { keys.registered.contains(rebound) && !keys.registered.contains(copy) })
        }
    }

    // MARK: The other requirements of F7, at the same level

    @Test("the arrows move the highlight, Option-Return opens the address in a mini window, Escape does nothing else")
    func keysInTheField() async throws {
        try await withStage { stage in
            let world = stage.world
            await world.model.openCommandBar()
            #expect(await eventually { stage.controller.commandBar.panel.isVisible })
            let field = try field(in: stage)
            try type("lighthouses", into: field)
            let state = world.model.commandBar
            #expect(state.results.first?.title == "How lighthouses were built at sea")
            #expect(state.selection == 0)

            try press(#selector(NSResponder.moveDown(_:)), in: field)
            #expect(world.model.commandBar.selection == min(1, state.results.count - 1))
            try press(#selector(NSResponder.moveUp(_:)), in: field)
            try press(#selector(NSResponder.moveUp(_:)), in: field)
            #expect(world.model.commandBar.selection == 0, "the highlight stops at the top")

            // Escape: the panel closes and nothing else has happened.
            let calls = world.chrome.calls.count + world.safari.calls.count
            let active = world.model.activeSpaceID
            #expect(try press(#selector(NSResponder.cancelOperation(_:)), in: field))
            #expect(!world.model.commandBar.isOpen)
            #expect(world.chrome.calls.count + world.safari.calls.count == calls)
            #expect(world.model.activeSpaceID == active)

            // Reopened, the field is empty again.
            await world.model.openCommandBar()
            await stage.settle()
            #expect(field.stringValue.isEmpty)

            // Option-Return on an address opens it in a mini window.
            try type("example.org/tides", into: field)
            #expect(world.model.commandBar.selectedResult?.target == .openAddress(URL(string: "https://example.org/tides")!))
            world.chrome.resetCalls()
            world.safari.resetCalls()
            // Option-Return shows where to open it, the mini window first (X3); Return opens there.
            #expect(try press(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), in: field))
            #expect(await eventually { world.model.openWithMenu?.selectedChoice?.target == .miniWindow })
            #expect(try press(#selector(NSResponder.insertNewline(_:)), in: field))
            #expect(await eventually {
                (world.chrome.calls + world.safari.calls).contains { call in
                    if case .open(let request) = call, request.url.absoluteString == "https://example.org/tides" {
                        if case .tab = request.placement { return false }
                        return true
                    }
                    return false
                }
            }, "the address opened in a window of its own")
        }
    }

    @Test("every command in the registry is an action in the command bar, and Return runs it")
    func actions() async throws {
        try await withStage { stage in
            let world = stage.world
            await world.model.openCommandBar()
            let field = try field(in: stage)
            // Each command can be found by its own title.
            // (Opening the command bar, and Space 1 to 9, which the bar lists as Spaces, stay out.)
            for row in world.model.commandRows where row.isEnabled && world.model.commands.command(row.id)?.showsInCommandBar == true {
                world.model.setCommandBarQuery(row.title)
                #expect(world.model.commandBar.results.contains { $0.target == .command(row.id) }, "“\(row.title)” is not offered")
            }
            // Return on "Open the archive" opens the archive window.
            world.model.setCommandBarQuery("")
            try type("open the archive", into: field)
            let archive = try #require(world.model.commandBar.results.firstIndex { $0.target == .command(CommandCatalog.ID.archiveOpen) })
            for _ in 0..<archive { try press(#selector(NSResponder.moveDown(_:)), in: field) }
            #expect(try press(#selector(NSResponder.insertNewline(_:)), in: field))
            #expect(await eventually { stage.controller.panels.window?.title == "Archive" })
            #expect(!world.model.commandBar.isOpen)
        }
    }

    @Test("typing stays instant with 500 open tabs: each keystroke is answered well inside 50 ms")
    func noTypingLag() async throws {
        try await withStage { stage in
            let world = stage.world
            let work = try #require(world.space(named: "Work"))
            let window = try await world.window(of: work)
            for index in 0..<500 {
                _ = world.chrome.simOpenTab(in: window, title: "Quarterly report \(index) for the harbour board",
                                            url: "https://reports.example/harbour/\(index)", activate: false)
            }
            #expect(await world.settle(timeout: 20))
            await world.model.openCommandBar()
            #expect(await eventually { stage.controller.commandBar.panel.isVisible })
            let field = try field(in: stage)
            let delegate = try #require(field.delegate)
            var worst = Duration.zero
            var typed = ""
            for character in "harbour report 4" {
                typed.append(character)
                field.stringValue = typed
                let clock = ContinuousClock()
                // What happens on the main thread between the key and the new rows being known.
                let time = clock.measure {
                    delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
                }
                worst = max(worst, time)
            }
            print("command bar with \(world.model.sidebar.open.count) open tabs: slowest keystroke \(worst)")
            #expect(worst < .milliseconds(50), "a keystroke took \(worst)")
            #expect(world.model.commandBar.query == "harbour report 4")
            #expect(!world.model.commandBar.results.isEmpty)
        }
    }
}
