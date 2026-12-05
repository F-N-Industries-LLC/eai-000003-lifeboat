import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// The command registry (constitution principle 10): every command in the app is registered once,
/// and the command bar, the menus and the shortcut settings all read that one list.
@MainActor
@Suite("Command registry")
struct CommandRegistryTests {
    typealias ID = CommandCatalog.ID

    /// Work on Chrome (three tabs, the first showing) and Home on Safari; Chrome is in front.
    func workAndHome() async throws -> (harness: Harness, work: Space, home: Space, workWindow: WindowSnapshot, homeWindow: WindowSnapshot) {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        let home = try harness.model.createSpace(name: "Home", homeBrowser: .safari)
        try await harness.connectBoth()
        let workWindow = harness.chrome.simOpenWindow(tabs: [
            ("Inbox", "https://mail.example.com/inbox"),
            ("Q3 budget", "https://docs.example.com/spreadsheets/q3"),
            ("Board", "https://tracker.example.com/board"),
        ], active: 0)
        let homeWindow = harness.safari.simOpenWindow(tabs: [("Recipes", "https://recipes.example.net/")])
        await harness.settle()
        try await harness.model.activateSpace(work.id)
        harness.model.session.noteFrontmostBrowser(.chrome)
        await harness.settle()
        return (harness, work, home, workWindow, homeWindow)
    }

    @Test("Every command is registered once, with an id, a title and a handler")
    func everyCommandOnce() throws {
        let registry = CommandRegistry.standard
        let ids = registry.commands.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids == CommandCatalog.standard.commands.map(\.id))
        #expect(registry.catalog == CommandCatalog.standard)
        #expect(ids.count == 66)
        for command in registry.commands {
            #expect(command.handler != nil, "\(command.id) has no handler")
            #expect(!command.descriptor.title.isEmpty)
            #expect(!command.descriptor.category.isEmpty)
            #expect(command.id.contains("."))
        }
        // Titles are what the user reads in three places; no two commands share one.
        let titles = registry.commands.map(\.descriptor.title)
        #expect(Set(titles).count == titles.count)
        // No two default shortcuts collide.
        let defaults = registry.commands.compactMap(\.descriptor.defaultShortcut)
        #expect(Set(defaults).count == defaults.count)
        // The commands the build document names are all there.
        for id in [ID.spaceSwitch(1), ID.spaceNew, ID.tabPin, ID.tabUnpin, ID.sidebarClear, ID.sidebarToggle, ID.archiveOpen, ID.settingsOpen,
                   ID.tabCopyURL, ID.tabCopyMarkdownLink, ID.tabSwitchToPrevious, ID.miniWindowNew, ID.arcImportStart, ID.backupImport,
                   ID.backupExport, ID.commandBarOpen, ID.editUndo] {
            #expect(registry.command(id) != nil, "\(id) is not registered")
        }
        // Only the command bar's own command and the numbered Space switches stay out of the command bar.
        let hidden = registry.commands.filter { !$0.showsInCommandBar }.map(\.id)
        #expect(hidden == [ID.commandBarOpen] + (1...9).map { ID.spaceSwitch($0) })
    }

    @Test("The command ids are exactly the ones shared/schema/commands.json lists for the Mac app")
    func canonicalIDs() throws {
        let file = Fixtures.root.deletingLastPathComponent().appendingPathComponent("schema/commands.json")
        let listed = try unwrap(JSONValue.parse(try Data(contentsOf: file)).objectValue?["commands"]?.arrayValue)
        var forMac: Set<String> = []
        var everywhere: Set<String> = []
        for entry in listed {
            let object = try unwrap(entry.objectValue)
            let id = try unwrap(object["id"]?.stringValue)
            let products = (object["products"]?.arrayValue ?? []).compactMap(\.stringValue)
            // The file writes the nine Space switches as one row.
            let ids = id == "space.switch1" ? (1...9).map { "space.switch\($0)" } : [id]
            everywhere.formUnion(ids)
            if products.contains("mac") { forMac.formUnion(ids) }
        }
        #expect(forMac.count >= 50)
        let registered = Set(CommandRegistry.standard.commands.map(\.id))
        // Every command the Mac app is said to have is registered, under exactly that id ...
        #expect(forMac.subtracting(registered).isEmpty, "Missing: \(forMac.subtracting(registered).sorted())")
        // ... and the app registers nothing the shared list does not know for it.
        #expect(registered.subtracting(forMac).isEmpty, "Not in commands.json for mac: \(registered.subtracting(forMac).sorted())")
        // Commands that exist only in the extension have no handler here, so none is listed.
        for id in everywhere.subtracting(forMac) { #expect(CommandRegistry.standard.command(id) == nil, "\(id)") }
        // Shortcuts are stored under these ids, and a stored shortcut for an id this app does not
        // know (an extension-only command) is kept, not dropped.
        var settings = Settings()
        settings.raw["shortcuts"] = .object(["peek.close": "Ctrl+Alt+P", ID.archiveOpen: "Ctrl+Alt+A"])
        let table = ShortcutTable(catalog: .standard, settings: settings)
        #expect(table.binding(for: ID.archiveOpen)?.shortcut == Shortcut("Ctrl+Alt+A"))
        #expect(settings.json["shortcuts"]?.objectValue?["peek.close"]?.stringValue == "Ctrl+Alt+P")
    }

    @Test("The model's registry, catalog, shortcut table and command rows are one list")
    func oneList() async throws {
        let (harness, _, _, _, _) = try await workAndHome()
        let model = harness.model
        let ids = model.commands.commands.map(\.id)
        #expect(model.catalog.commands.map(\.id) == ids)
        #expect(model.shortcuts.bindings.map(\.command.id) == ids)
        #expect(model.commandRows.map(\.id) == ids)
        for row in model.commandRows {
            let command = try unwrap(model.commands.command(row.id))
            #expect(row.title == command.descriptor.title)
            #expect(row.category == command.descriptor.category)
            #expect(row.module == command.descriptor.module)
            #expect(row.shortcut == command.descriptor.defaultShortcut)
            #expect(row.isEnabled == model.canPerform(row.id))
        }
        // A rebound shortcut shows in the rows and in the command bar alike.
        try model.setShortcut(string: "Ctrl+Alt+A", for: ID.archiveOpen)
        #expect(model.commandRows.first { $0.id == ID.archiveOpen }?.shortcut == Shortcut("Ctrl+Alt+A"))
        await model.openCommandBar(query: "open the archive")
        #expect(model.commandBar.results.first { $0.target == .command(ID.archiveOpen) }?.shortcut == Shortcut("Ctrl+Alt+A"))
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Alt+A"))))
        #expect(model.panel == .archive)
    }

    @Test("A command that is unknown, switched off or has nothing to act on says which")
    func refusals() async throws {
        let (harness, _, _, _, _) = try await workAndHome()
        let model = harness.model
        await #expect(throws: LifeboatError.commandNotFound("no.such")) { try await model.perform("no.such") }
        #expect(!model.canPerform("no.such"))

        // Nothing to undo in a Lifeboat that has done nothing yet.
        let fresh = try Harness().model
        #expect(!fresh.canUndo)
        #expect(!fresh.canPerform(ID.editUndo))
        await #expect(throws: LifeboatError.commandUnavailable("Undo")) { try await fresh.perform(ID.editUndo) }
        #expect(fresh.commandRows.first { $0.id == ID.editUndo }?.isEnabled == false)
        // The key is still Lifeboat's: it is taken, and nothing happens.
        #expect(await fresh.handleShortcut(try unwrap(Shortcut("Ctrl+Cmd+Z"))))
        #expect(fresh.lastError == nil)
        #expect(model.canPerform(ID.editUndo))

        // Its feature is off.
        try model.setModule(.sidebar, enabled: false)
        await #expect(throws: LifeboatError.moduleDisabled(.sidebar)) { try await model.perform(ID.sidebarClear) }
        #expect(model.commandRows.filter { $0.module == .sidebar }.allSatisfy { !$0.isEnabled })
        // A switched-off command's shortcut is not Lifeboat's any more.
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Cmd+Delete"))) == false)
        #expect(harness.chrome.state.allTabs.count == 3)

        // A shortcut nothing is bound to.
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Alt+Shift+Cmd+F9"))) == false)
    }

    @Test("Space commands: switch by number, next and previous, new, edit and delete")
    func spaceCommands() async throws {
        let (harness, work, home, _, _) = try await workAndHome()
        let model = harness.model
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+2"))))
        #expect(model.activeSpaceID == home.id)
        try await model.perform(ID.spaceSwitch(1))
        #expect(model.activeSpaceID == work.id)
        // There is no third Space to switch to.
        #expect(!model.canPerform(ID.spaceSwitch(3)))
        try await model.perform(ID.spaceNext)
        #expect(model.activeSpaceID == home.id)
        try await model.perform(ID.spacePrevious)
        #expect(model.activeSpaceID == work.id)

        // New Space: made, switched to, and handed to the editor for its name.
        try await model.perform(ID.spaceNew)
        let created = try unwrap(model.spaces.last)
        #expect(created.name == "New Space")
        #expect(model.activeSpaceID == created.id)
        #expect(model.panel == .spaceEditor(created.id))
        try await model.perform(ID.spaceNew)
        #expect(model.spaces.last?.name == "New Space 2")
        try await model.perform(ID.spaceNew, context: CommandContext(text: "  Side project "))
        #expect(model.spaces.last?.name == "Side project")
        #expect(model.spaces.count == 5)
        #expect(model.canPerform(ID.spaceSwitch(5)))

        // Edit: the editor of the current Space, or of the one a menu was opened on.
        try await model.perform(ID.spaceEdit, context: CommandContext(space: home.id))
        #expect(model.panel == .spaceEditor(home.id))
        try await model.perform(ID.spaceEdit)
        #expect(model.panel == .spaceEditor(try unwrap(model.activeSpaceID)))

        // Delete, and Undo.
        try await model.perform(ID.spaceDelete, context: CommandContext(space: created.id))
        #expect(!model.spaces.contains { $0.id == created.id })
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Cmd+Z"))))
        #expect(model.spaces.contains { $0.id == created.id })
    }

    @Test("Tab commands act on the tab in front, or on the one a menu was opened on")
    func tabCommands() async throws {
        let (harness, work, home, workWindow, _) = try await workAndHome()
        let model = harness.model
        #expect(model.currentTab?.title == "Inbox")

        // Pin the tab in front.
        #expect(model.canPerform(ID.tabPin))
        #expect(!model.canPerform(ID.tabUnpin))
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Cmd+D"))))
        let pinned = try unwrap(model.document.items.first { $0.kind == .pin })
        #expect(model.session.tab(workWindow.tabs[0].ref)?.itemId == pinned.id)
        #expect(!model.canPerform(ID.tabPin))
        #expect(model.canPerform(ID.tabUnpin))

        // It wanders off; "return to its pinned address" brings it back.
        #expect(!model.canPerform(ID.tabReturnToPinnedAddress))
        harness.chrome.simNavigate(workWindow.tabs[0].ref, title: "Elsewhere", url: "https://elsewhere.example.com/")
        await harness.settle()
        #expect(model.canPerform(ID.tabReturnToPinnedAddress))
        try await model.perform(ID.tabReturnToPinnedAddress)
        await harness.settle()
        #expect(harness.chrome.state.tab(workWindow.tabs[0].ref)?.url == "https://mail.example.com/inbox")

        // Unpin it again.
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Shift+Cmd+D"))))
        #expect(model.document.items.allSatisfy { $0.kind != .pin })
        #expect(model.session.tab(workWindow.tabs[0].ref)?.itemId == nil)

        // A menu opened on another tab acts on that tab.
        let board = CommandContext(tab: workWindow.tabs[2].ref)
        #expect(model.commandRows(for: board).first { $0.id == ID.tabPin }?.isEnabled == true)
        try await model.perform(ID.tabAddToFavorites, context: board)
        let favorite = try unwrap(model.document.items.first { $0.kind == .favorite })
        #expect(favorite.url == "https://tracker.example.com/board")
        #expect(model.commandRows(for: board).first { $0.id == ID.tabAddToFavorites }?.isEnabled == false)
        // And one opened on an item acts on that item.
        try await model.perform(ID.tabUnpin, context: CommandContext(item: favorite.id))
        #expect(model.document.items.isEmpty)

        // Move to another Space: with the Space named, or through the picker.
        try await model.perform(ID.tabMoveToSpace, context: CommandContext(tab: workWindow.tabs[1].ref, space: home.id))
        await harness.settle()
        #expect(model.session.tabs(in: home.id).contains { $0.url == "https://docs.example.com/spreadsheets/q3" })
        try await model.perform(ID.tabMoveToSpace, context: board)
        #expect(model.panel == .spacePicker(.moveTab(workWindow.tabs[2].ref)))
        try await model.chooseSpace(home.id)
        await harness.settle()
        #expect(model.panel == nil)
        #expect(model.session.tabs(in: home.id).contains { $0.url == "https://tracker.example.com/board" })
        #expect(model.session.tabs(in: work.id).map(\.url) == ["https://mail.example.com/inbox"])

        // Close: archived first.
        try await model.activateSpace(work.id)
        model.session.noteFrontmostBrowser(.chrome)
        await harness.settle()
        try await model.perform(ID.tabClose)
        await harness.settle()
        #expect(model.session.tabs(in: work.id).isEmpty)
        #expect(await harness.entries().map(\.url) == ["https://mail.example.com/inbox"])
    }

    @Test("Sidebar commands: show or hide, dock, float, new folder, Clear")
    func sidebarCommands() async throws {
        let (harness, work, _, _, _) = try await workAndHome()
        let model = harness.model
        #expect(model.isSidebarVisible)
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Cmd+S"))))
        #expect(!model.isSidebarVisible)
        // Remembered on this Mac.
        try await harness.relaunch()
        #expect(!harness.model.isSidebarVisible)
        try await harness.model.perform(ID.sidebarToggle)
        #expect(harness.model.isSidebarVisible)
        let relaunched = harness.model
        try await relaunched.activateSpace(work.id)

        let start = relaunched.settings.sidebarMode
        #expect(!relaunched.canPerform(start == .dockedLeft ? ID.sidebarDockLeft : start == .dockedRight ? ID.sidebarDockRight : ID.sidebarFloat))
        try await relaunched.perform(ID.sidebarDockRight)
        #expect(relaunched.settings.sidebarMode == .dockedRight)
        #expect(!relaunched.canPerform(ID.sidebarDockRight))
        try await relaunched.perform(ID.sidebarFloat)
        #expect(relaunched.settings.sidebarMode == .floating)
        try await relaunched.perform(ID.sidebarDockLeft)
        #expect(relaunched.settings.sidebarMode == .dockedLeft)

        try await relaunched.perform(ID.sidebarNewFolder)
        try await relaunched.perform(ID.sidebarNewFolder, context: CommandContext(text: "Reading"))
        #expect(harness.pinnedTitles == ["New folder", "Reading"])

        // Clear keeps the tab in front and archives the rest.
        #expect(await relaunched.handleShortcut(try unwrap(Shortcut("Ctrl+Cmd+Delete"))))
        await harness.settle()
        #expect(harness.chrome.state.allTabs.map(\.title) == ["Inbox"])
        #expect(Set(await harness.entries().map(\.title)) == ["Q3 budget", "Board"])
    }

    @Test("Commands that only ask the UI for a panel")
    func panelCommands() async throws {
        let (harness, _, _, _, _) = try await workAndHome()
        let model = harness.model
        let expected: [(String, Panel)] = [
            (ID.settingsOpen, .settings(nil)), (ID.shortcutsOpen, .settings(.shortcuts)), (ID.browsersOpen, .settings(.browsers)),
            (ID.routingOpen, .settings(.routing)), (ID.pairingOpen, .settings(.pairing)), (ID.backupExport, .backupExport),
            (ID.backupImport, .backupImport), (ID.arcImportStart, .arcImport), (ID.archiveOpen, .archive),
            (ID.miniWindowNew, .miniWindowSearch),
        ]
        let document = model.document
        for (id, panel) in expected {
            model.dismissPanel()
            try await model.perform(id)
            #expect(model.panel == panel, "\(id)")
        }
        // Showing a panel changes nothing in the data.
        #expect(model.document == document)
        model.showPanel(.settings(.archive))
        #expect(model.panel == .settings(.archive))
        model.dismissPanel()
        #expect(model.panel == nil)
    }

    @Test("Archive commands: run the check now, and Clear only after confirmation")
    func archiveCommands() async throws {
        let (harness, _, _, _, _) = try await workAndHome()
        let model = harness.model
        harness.clock.advance(13 * 3600)
        try await model.perform(ID.archiveRunCheck)
        await harness.settle()
        #expect(harness.chrome.state.allTabs.map(\.title) == ["Inbox"])
        #expect(await harness.entries().count == 2)
        try await model.perform(ID.archiveClear)
        #expect(await harness.entries().count == 2)
        let request = try unwrap(model.archiveClearRequest)
        #expect(try await model.confirmClearArchive(request) == 2)
    }

    @Test("Boost switches: all on and all off, saved in the data")
    func boostCommands() async throws {
        let (harness, _, _, _, _) = try await workAndHome()
        let model = harness.model
        #expect(!model.canPerform(ID.boostsDisableAll))
        #expect(!model.canPerform(ID.boostsEnableAll))
        try model.store.transact("Add Boosts") { draft in
            draft.boosts = [Boost(site: "example.com", enabled: true, tint: "#3B82F6"),
                            Boost(site: "news.example.org", enabled: false, css: "body { font-size: 110% }")]
        }
        let second = try unwrap(model.boosts.last?.id)
        #expect(model.boosts.map(\.site) == ["example.com", "news.example.org"])
        #expect(model.canPerform(ID.boostsDisableAll) && model.canPerform(ID.boostsEnableAll))

        try await model.perform(ID.boostsDisableAll)
        #expect(model.boosts.map(\.enabled) == [false, false])
        #expect(!model.canPerform(ID.boostsDisableAll))
        #expect(model.undoOffer?.title == "Switch all Boosts off")
        try await model.perform(ID.boostsEnableAll)
        #expect(model.boosts.map(\.enabled) == [true, true])

        try await model.setBoostEnabled(second, false)
        #expect(model.boosts.map(\.enabled) == [true, false])
        #expect(model.undoOffer?.title == "Switch Boost off for news.example.org")
        await #expect(throws: LifeboatError.itemNotFound) { try await model.setBoostEnabled("no-such-boost", true) }
        // Kept across a restart: it is part of the data file.
        try await harness.relaunch()
        #expect(harness.model.boosts.map(\.enabled) == [true, false])

        try harness.model.setModule(.boosts, enabled: false)
        await #expect(throws: LifeboatError.moduleDisabled(.boosts)) { try await harness.model.setAllBoostsEnabled(true) }
    }

    @Test("What only a paired extension can do is refused with a reason while no extension is paired")
    func extensionOnlyCommands() async throws {
        let (harness, _, _, workWindow, _) = try await workAndHome()
        let model = harness.model
        for id in [ID.mediaPlayPause, ID.mediaNext, ID.mediaPrevious, ID.mediaMute, ID.mediaJump, ID.mediaPictureInPicture,
                   ID.splitWith, ID.splitRemove, ID.splitSwap] {
            #expect(!model.canPerform(id), "\(id)")
            #expect(model.commandRows.first { $0.id == id }?.isEnabled == false)
        }
        #expect(model.mediaPlayers.isEmpty && model.tabGroups.isEmpty && model.extensionFeatures.isEmpty)
        #expect(!model.isPaired(.chrome))
        let tab = workWindow.tabs[0].ref
        await #expect(throws: LifeboatError.notPaired(.chrome)) { try await model.openPeek("https://example.com/", over: tab) }
        await #expect(throws: LifeboatError.notPaired(.chrome)) { try await model.splitTabs(tab, with: workWindow.tabs[1].ref) }
        await #expect(throws: LifeboatError.notPaired(.chrome)) { try await model.removeSplit(tab) }
        await #expect(throws: LifeboatError.tabNotFound) { try await model.controlMedia("chrome/1", .pause) }
        await #expect(throws: LifeboatError.tabNotFound) { try await model.jumpToMedia("chrome/1") }
        #expect(model.splitCandidates(for: tab).isEmpty)
        #expect(LifeboatError.notPaired(.chrome).message.contains("extension"))
    }

    @Test("A later feature registers its command once, and it appears in the command bar, the menus and the shortcut settings")
    func laterFeature() async throws {
        let (harness, _, _, workWindow, _) = try await workAndHome()
        let model = harness.model
        let count = model.commands.commands.count

        // Described first (as a feature module does when it loads): listed, but dimmed.
        var catalog = model.catalog
        catalog.register(CommandDescriptor(id: "peek.open", title: "Peek at the link", category: "Peek", defaultShortcut: "Ctrl+Cmd+P", module: .peek))
        model.catalog = catalog
        #expect(model.commands.commands.count == count + 1)
        #expect(model.commandRows.last?.id == "peek.open")
        #expect(model.commandRows.last?.isEnabled == false)
        #expect(model.shortcuts.binding(for: "peek.open")?.shortcut == Shortcut("Ctrl+Cmd+P"))
        await #expect(throws: LifeboatError.commandUnavailable("Peek at the link")) { try await model.perform("peek.open") }
        // The standard commands kept their handlers.
        #expect(model.canPerform(ID.settingsOpen))

        // Then given its handler.
        let ran = Counter()
        #expect(model.commands.setHandler(for: "peek.open", isAvailable: { model, _ in model.currentTab != nil }) { _, context in
            ran.note(context.tab?.id ?? "current")
        })
        #expect(!model.commands.setHandler(for: "no.such") { _, _ in })
        #expect(model.commandRows.last?.isEnabled == true)
        await model.openCommandBar(query: "peek")
        let row = try unwrap(model.commandBar.results.first { $0.target == .command("peek.open") })
        #expect(row.section == .actions)
        #expect(row.shortcut == Shortcut("Ctrl+Cmd+P"))
        try await model.performCommandBarResult(row)
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Cmd+P"))))
        try await model.perform("peek.open", context: CommandContext(tab: workWindow.tabs[2].ref))
        #expect(ran.notes == ["current", "current", workWindow.tabs[2].ref.id])

        // Registered whole in one step, and replaced in place by registering again.
        model.commands.register(Command(CommandDescriptor(id: "notes.new", title: "New note", category: "Notes"), handler: { _, _ in ran.note("note") }))
        model.commands.register(Command(CommandDescriptor(id: "notes.new", title: "Write a note", category: "Notes"), handler: { _, _ in ran.note("written") }))
        #expect(model.commands.commands.count == count + 2)
        #expect(model.catalog.command("notes.new")?.title == "Write a note")
        try await model.perform("notes.new")
        #expect(ran.notes.last == "written")
        model.commands.remove("notes.new")
        #expect(model.commandRows.count == count + 1)

        // Its feature switched off: dimmed everywhere, and its shortcut released.
        try model.setModule(.peek, enabled: false)
        #expect(!model.canPerform("peek.open"))
        #expect(await model.handleShortcut(try unwrap(Shortcut("Ctrl+Cmd+P"))) == false)
    }
}

/// Something a handler can write to from the main actor.
@MainActor
final class Counter {
    private(set) var notes: [String] = []
    func note(_ text: String) { notes.append(text) }
}
