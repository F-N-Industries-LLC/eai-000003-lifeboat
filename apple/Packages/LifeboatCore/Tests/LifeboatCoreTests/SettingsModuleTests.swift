import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

@MainActor
@Suite("Settings, feature switches and shortcuts through the facade")
struct SettingsModuleTests {
    func ready() async throws -> (harness: Harness, work: Space, window: WindowSnapshot) {
        let harness = try Harness()
        let work = try harness.model.createSpace(name: "Work", homeBrowser: .chrome)
        try await harness.connectBoth()
        let window = harness.chrome.simOpenWindow(tabs: [("Board", "https://tracker.example.com/board"), ("Docs", "https://docs.example.com/")])
        await harness.settle()
        return (harness, work, window)
    }

    @Test("Every feature has a switch, and all of them start switched on")
    func everyFeatureHasASwitch() async throws {
        let (harness, _, _) = try await ready()
        let model = harness.model
        #expect(model.modules.map(\.module) == FeatureModule.allCases)
        #expect(model.modules.allSatisfy { $0.isEnabled })
        for module in FeatureModule.allCases {
            try model.setModule(module, enabled: false)
            #expect(!model.isEnabled(module))
            #expect(model.modules.first { $0.module == module }?.isEnabled == false)
            #expect(model.modules.filter { !$0.isEnabled }.count == 1, "switching \(module.title) off switches nothing else off")
            try model.setModule(module, enabled: true)
        }
        #expect(model.modules.allSatisfy { $0.isEnabled })
        #expect(!FeatureModule.allCases.contains { $0.title.isEmpty })
    }

    @Test("With every feature switched off, Lifeboat still starts, still follows the browsers and loses nothing")
    func everythingOff() async throws {
        let (harness, work, window) = try await ready()
        var model = harness.model
        let mail = try model.addPinnedItem(url: "https://mail.example.com/", title: "Mail")
        try model.addRule(RuleDraft(matchType: .hostIs, matchValue: "zoom.us", destination: .space(work.id)))
        for module in FeatureModule.allCases { try model.setModule(module, enabled: false) }

        // Each feature refuses its own intents with an error that names it.
        #expect(throws: LifeboatError.moduleDisabled(.spaces)) { try model.createSpace(name: "Home", homeBrowser: .safari) }
        #expect(throws: LifeboatError.moduleDisabled(.sidebar)) { try model.pinTab(window.tabs[1].ref) }
        #expect(throws: LifeboatError.moduleDisabled(.routing)) { try model.deleteRule(model.rules[0].id) }
        await #expect(throws: LifeboatError.moduleDisabled(.backup)) { _ = try await model.exportBackup() }
        #expect(LifeboatError.moduleDisabled(.sidebar).message == "Sidebar is switched off in settings.")
        #expect(model.sidebar == .empty)
        #expect(model.dockedSidebarFrame == nil)
        // No shortcut of a feature that is off fires; the ones that belong to no feature still do.
        #expect(model.command(for: try unwrap(Shortcut("Ctrl+Cmd+]"))) == nil)
        #expect(model.command(for: try unwrap(Shortcut("Ctrl+Cmd+Z")))?.id == CommandCatalog.ID.editUndo)
        #expect(model.shortcuts.bindings.filter { $0.isActive }.allSatisfy { $0.command.module == nil })

        // The browsers are still followed, links still open, and hand-closed tabs are still archived.
        #expect(model.openTabsByBrowser.first { $0.id == .chrome }?.tabs.count == 2)
        let outcome = try await model.openLink("https://zoom.us/j/1")
        await harness.settle()
        #expect(outcome.decision.isFallback)
        #expect(outcome.place == .space(work.id))
        harness.chrome.simCloseTab(window.tabs[1].ref)
        await harness.settle()
        #expect(await harness.entries().map(\.url) == ["https://docs.example.com/"])

        // A restart with everything off works, and the data of every feature is still there.
        try await harness.relaunch()
        model = harness.model
        #expect(model.modules.allSatisfy { !$0.isEnabled })
        #expect(model.spaces.map(\.name) == ["Work"])
        #expect(model.store.document.item(mail.id) != nil)
        #expect(model.rules.count == 1)
        for module in FeatureModule.allCases { try model.setModule(module, enabled: true) }
        try await harness.connectBoth()
        await harness.settle()
        #expect(harness.pinnedTitles == ["Mail"])
        #expect(model.testRoute("https://zoom.us/j/1").decision.destination == .space(work.id))
    }

    @Test("Settings are typed, start at their defaults, are stored only once changed and survive a restart")
    func settings() async throws {
        let (harness, _, _) = try await ready()
        var model = harness.model
        #expect(model.settings.appearance == .system)
        #expect(model.settings.sidebarMode == .floating)
        #expect(!model.settings.compactSidebar)
        #expect(!model.settings.hasChanged(.appearance))
        let undoBefore = model.undoOffer

        try model.setAppearance(.dark)
        try model.setCompactSidebar(true)
        try model.setSidebarMode(.dockedRight)
        try model.setMiniWindowBrowser(.safari)
        try model.setSearchEngine(" https://search.example.com/?q=%s ")
        try model.updateSettings { $0.miniWindowIdleHours = 2 }
        #expect(throws: LifeboatError.self) { try model.setSearchEngine("https://search.example.com/") }
        #expect(throws: LifeboatError.self) { try model.setSearchEngine("not an address %s") }
        #expect(model.settings.searchURL(for: "life boats")?.absoluteString == "https://search.example.com/?q=life%20boats")
        // A setting is not a destructive action, so it leaves nothing on the undo stack.
        #expect(model.undoOffer == undoBefore)

        model.setSidebarWidth(10_000)
        #expect(model.sidebarWidth == SidebarDocking.maximumWidth)
        model.setSidebarWidth(1)
        #expect(model.sidebarWidth == SidebarDocking.minimumWidth)
        model.setSidebarWidth(300)

        try await harness.relaunch()
        model = harness.model
        #expect(model.settings.appearance == .dark)
        #expect(model.settings.compactSidebar)
        #expect(model.settings.sidebarMode == .dockedRight)
        #expect(model.settings.miniWindowBrowser == .safari)
        #expect(model.settings.miniWindowIdleHours == 2)
        #expect(model.sidebarWidth == 300)
        // The docked sidebar needs Accessibility, and Lifeboat says so before asking.
        #expect(model.optionalAccessInUse.contains(.accessibilityForDockedSidebar))

        try model.resetSetting(.appearance)
        try model.setMiniWindowBrowser(nil)
        #expect(model.settings.appearance == .system)
        #expect(!model.settings.hasChanged(.appearance))
        #expect(!model.settings.hasChanged(.miniWindowBrowser))
        // The sidebar width is this Mac's own business and stays out of the backup file.
        let exported = String(decoding: try await model.exportBackup(), as: UTF8.self)
        #expect(!exported.contains("sidebarWidth"))
    }

    @Test("A shortcut can be changed, a clash is refused or resolved on request, and defaults can be restored")
    func shortcuts() async throws {
        let (harness, _, _) = try await ready()
        var model = harness.model
        typealias ID = CommandCatalog.ID
        let bar = try unwrap(Shortcut("Ctrl+Alt+Space"))
        #expect(model.command(for: bar)?.id == ID.commandBarOpen)
        #expect(model.shortcuts.conflicts.isEmpty)
        #expect(model.shortcuts.binding(for: ID.commandBarOpen)?.isDefault == true)

        // A free shortcut.
        try model.setShortcut(string: "ctrl + shift + k", for: ID.spaceNew)
        let chosen = try unwrap(Shortcut("Ctrl+Shift+K"))
        #expect(model.command(for: chosen)?.id == ID.spaceNew)
        #expect(model.shortcuts.binding(for: ID.spaceNew)?.isDefault == false)

        // One that another command uses: refused, and the message names that command.
        #expect(model.commandsUsing(bar, except: ID.spaceNew).map(\.id) == [ID.commandBarOpen])
        #expect(throws: LifeboatError.shortcutInUse(["Open the command bar"])) { try model.setShortcut(bar, for: ID.spaceNew) }
        #expect(LifeboatError.shortcutInUse(["Open the command bar"]).message.contains("Open the command bar"))
        #expect(model.command(for: chosen)?.id == ID.spaceNew, "a refused change changes nothing")
        // On request the other command gives the shortcut up.
        try model.setShortcut(bar, for: ID.spaceNew, replacingConflicts: true)
        #expect(model.command(for: bar)?.id == ID.spaceNew)
        #expect(model.shortcuts.binding(for: ID.commandBarOpen)?.shortcut == nil)
        #expect(model.shortcuts.conflicts.isEmpty)

        // Unbinding, and what is not a shortcut or not a command.
        try model.setShortcut(nil, for: ID.editUndo)
        #expect(model.command(for: try unwrap(Shortcut("Ctrl+Cmd+Z"))) == nil)
        #expect(throws: LifeboatError.invalidShortcut("Ctrl+")) { try model.setShortcut(string: "Ctrl+", for: ID.spaceNew) }
        #expect(throws: LifeboatError.invalidShortcut("no.such.command")) { try model.setShortcut(chosen, for: "no.such.command") }

        // Shortcuts survive a restart.
        try await harness.relaunch()
        model = harness.model
        #expect(model.command(for: bar)?.id == ID.spaceNew)

        try model.resetShortcut(for: ID.editUndo)
        #expect(model.command(for: try unwrap(Shortcut("Ctrl+Cmd+Z")))?.id == ID.editUndo)
        try model.resetAllShortcuts()
        #expect(model.command(for: bar)?.id == ID.commandBarOpen)
        #expect(model.shortcuts.binding(for: ID.spaceNew)?.shortcut == nil)
        #expect(model.shortcuts.bindings.allSatisfy { $0.isDefault })
    }

    @Test("A feature added later registers its commands and gets shortcuts, conflicts and reset for free")
    func laterFeaturesRegisterCommands() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var catalog = CommandCatalog.standard
        catalog.register(CommandDescriptor(id: "peek.open", title: "Peek at the link", category: "Peek", defaultShortcut: "Ctrl+Cmd+P", module: .peek))
        let model = LifeboatModel(store: try DocumentStore(directory: directory), drivers: [FakeBrowserDriver.chrome()], catalog: catalog)
        let shortcut = try unwrap(Shortcut("Ctrl+Cmd+P"))
        #expect(model.command(for: shortcut)?.id == "peek.open")
        try model.setModule(.peek, enabled: false)
        #expect(model.command(for: shortcut) == nil)
    }

    @Test("Spaces switched off: the Spaces stay, but they can no longer be changed or switched by shortcut")
    func spacesOff() async throws {
        let (harness, work, _) = try await ready()
        let model = harness.model
        let home = try model.createSpace(name: "Home", homeBrowser: .safari)
        try model.setModule(.spaces, enabled: false)
        #expect(model.spaces.map(\.id) == [work.id, home.id])
        #expect(throws: LifeboatError.moduleDisabled(.spaces)) { try model.renameSpace(home.id, to: "House") }
        await #expect(throws: LifeboatError.moduleDisabled(.spaces)) { try await model.deleteSpace(home.id) }
        #expect(model.command(for: try unwrap(Shortcut("Ctrl+2"))) == nil)
        // The sidebar still works on the Space that is active.
        try model.addPinnedItem(url: "https://mail.example.com/", title: "Mail")
        #expect(harness.pinnedTitles == ["Mail"])
    }
}
