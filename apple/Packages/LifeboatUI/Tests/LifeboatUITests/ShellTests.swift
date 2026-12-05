import AppKit
import BrowserDriverKit
import BrowserDrivers
import LifeboatCore
import Testing
@testable import LifeboatUI

@Suite("App shell")
@MainActor
struct ShellTests {
    // MARK: Menus

    @Test("the main menu holds every command in the registry exactly once, with its shortcut")
    func mainMenu() async throws {
        try await withWorld(.snapshot) { world in
            let menus = MenuController(model: world.model)
            let menu = menus.mainMenu()
            let ids = MenuController.commandIDs(in: menu)
            let registry = world.model.commandRows.map(\.id)
            #expect(Set(ids) == Set(registry))
            #expect(ids.count == registry.count, "no command is listed twice")

            // The first menu is the app's, the second is Edit with Lifeboat's Undo, and Window is last.
            #expect(menu.items.first?.submenu?.title == "Lifeboat")
            #expect(menu.items[1].submenu?.title == "Edit")
            #expect(menu.items[1].submenu?.items.first?.representedObject as? String == CommandCatalog.ID.editUndo)
            #expect(menu.items.last?.submenu?.title == "Window")
            #expect(menu.items.first?.submenu?.items.contains { $0.title == "Quit Lifeboat" } == true)

            // A command's item shows the shortcut in force.
            func item(_ id: String, in menu: NSMenu) -> NSMenuItem? {
                for entry in menu.items {
                    if entry.representedObject as? String == id { return entry }
                    if let found = entry.submenu.flatMap({ item(id, in: $0) }) { return found }
                }
                return nil
            }
            for row in world.model.commandRows {
                let entry = try #require(item(row.id, in: menu))
                if let shortcut = row.shortcut {
                    let expected = HotKeyCode.menuEquivalent(for: shortcut)
                    #expect(entry.keyEquivalent == expected.key, "\(row.id)")
                    #expect(entry.keyEquivalentModifierMask == expected.modifiers, "\(row.id)")
                } else {
                    #expect(entry.keyEquivalent.isEmpty)
                }
                #expect(!entry.title.isEmpty)
            }

            // "Switch to Space 2" is named after the Space it goes to.
            #expect(item("space.switch2", in: menu)?.title == "Switch to Personal")
            // What cannot run now is dimmed: nothing to undo yet.
            let undo = try #require(item(CommandCatalog.ID.editUndo, in: menu))
            #expect(!menus.validateMenuItem(undo))
            let archive = try #require(item(CommandCatalog.ID.archiveOpen, in: menu))
            #expect(menus.validateMenuItem(archive))
        }
    }

    @Test("small groups of commands share the Tools menu, large ones get a menu each")
    func menuGroups() async throws {
        try await withWorld(.snapshot) { world in
            // The registry's own rows: `CommandRow` is made only by the core.
            let rows = world.model.commandRows
            let counts = Dictionary(grouping: rows, by: \.category).mapValues(\.count)
            let groups = MenuController.groups(rows)
            #expect(!groups.own.isEmpty)
            for group in groups.own {
                #expect(group.rows.count >= 3, "“\(group.category)” has a menu of its own with \(group.rows.count) commands")
                #expect(group.rows.count == counts[group.category])
            }
            for group in groups.shared {
                #expect(group.rows.count < 3, "“\(group.category)” shares Tools")
                #expect(group.rows.count == counts[group.category])
            }
            // The app's own commands live in the app menu and Edit, not in a menu named Lifeboat.
            let listed = (groups.own + groups.shared).map(\.category)
            #expect(!listed.contains("Lifeboat"))
            #expect(Set(listed).count == listed.count)
            #expect(Set(listed).union(["Lifeboat"]) == Set(counts.keys))
            #expect(MenuController.menuTitle(for: "Quick keys") == "Quick Keys")
            #expect(MenuController.spaceNumber(of: "space.switch7") == 7)
            #expect(MenuController.spaceNumber(of: "space.new") == nil)
        }
    }

    @Test("the menu bar item's menu: the everyday commands, the Spaces, what is wrong, and everything else")
    func statusMenu() async throws {
        try await withWorld(.snapshot) { world in
            let menus = MenuController(model: world.model)
            var menu = menus.statusItemMenu()
            #expect(menu.items.first?.title == "Hide Sidebar")
            #expect(Set(MenuController.commandIDs(in: menu)) == Set(world.model.commandRows.map(\.id)), "All Commands holds the whole registry")
            let spaces = menu.items.filter { $0.state == .on || world.model.spaces.map(\.name).contains($0.title) }
            #expect(spaces.map(\.title) == ["Work", "Personal", "Side Project", "Reading"])
            #expect(spaces.first { $0.state == .on }?.title == "Work")
            #expect(menu.items.last?.title == "Quit Lifeboat")

            // Choosing a Space switches to it.
            let personal = try #require(spaces.first { $0.title == "Personal" })
            _ = personal.target?.perform(personal.action, with: personal)
            #expect(await eventually { world.model.activeSpace?.name == "Personal" })

            // Hidden sidebar: the item offers to show it. A refused browser: its message and its fix.
            world.model.setSidebarVisible(false)
            world.chrome.simSetAccess(.denied)
            await world.model.refreshBrowsers()
            menu = menus.statusItemMenu()
            #expect(menu.items.first?.title == "Show Sidebar")
            let problem = try #require(world.model.connectionProblems.first)
            #expect(menu.items.contains { $0.title == problem.message && !$0.isEnabled })
            let fix = try #require(menu.items.first { $0.title == problem.fix?.title })
            _ = fix.target?.perform(fix.action, with: fix)
            #expect(await eventually { !world.openedSystemURLs.urls.isEmpty }, "the fix opens System Settings")
        }
    }

    // MARK: Links from other apps

    /// A "get URL" event as another app's link arrives. Only macOS can fill in the sender's
    /// process, so an event built here carries this process as its sender.
    private func getURLEvent(_ address: String) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
                                           targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: address), forKeyword: AEKeyword(keyDirectObject))
        return event
    }

    @Test("a link's address is read from the Apple Event, and its sender's process is turned into the sending app")
    func linkEvent() {
        let slack = SourceApp(identifier: "com.tinyspeck.slackmacgap", displayName: "Slack")
        let receiver = LinkReceiver(lookup: { pid in pid == 4242 ? slack : nil }, ownProcess: 999)
        let arrival = receiver.arrival(from: getURLEvent("https://github.com/harbor-labs/lifeboat/pull/9"))
        #expect(arrival?.address == "https://github.com/harbor-labs/lifeboat/pull/9")
        #expect(receiver.arrival(from: getURLEvent("   ")) == nil)
        #expect(receiver.source(ofProcess: 4242) == slack)
        // No sender, a sender that has quit, and Lifeboat itself: no source, never a guess.
        #expect(receiver.source(ofProcess: nil) == nil)
        #expect(receiver.source(ofProcess: 0) == nil)
        #expect(receiver.source(ofProcess: 77) == nil)
        #expect(receiver.source(ofProcess: 999) == nil)
        // An event this process made for itself names this process, so it has no source.
        let own = LinkReceiver(lookup: { _ in slack }, ownProcess: ProcessInfo.processInfo.processIdentifier)
        #expect(own.arrival(from: getURLEvent("https://example.org/"))?.source == nil)
    }

    @Test("a link goes to the model with its sender, so a rule about the sending app applies; links that arrive early wait")
    func linkDelivery() async throws {
        try await withWorld(.snapshot) { world in
            let slack = SourceApp(identifier: "com.tinyspeck.slackmacgap", displayName: "Slack")
            let receiver = LinkReceiver(lookup: { _ in nil }, ownProcess: ProcessInfo.processInfo.processIdentifier)
            var outcomes: [(LinkReceiver.Arrival, LinkOutcome?)] = []
            receiver.onOutcome = { arrival, outcome in outcomes.append((arrival, outcome)) }

            // Before the model exists the links wait: one from an event, one handed over with its sender.
            receiver.handleGetURL(getURLEvent("https://meet.example/retro"), withReplyEvent: NSAppleEventDescriptor.null())
            receiver.receive(URL(string: "https://meet.example/standup")!, from: slack)
            #expect(receiver.handledCount == 0)
            world.chrome.resetCalls()
            world.safari.resetCalls()
            receiver.attach(world.model)
            #expect(receiver.handledCount == 2)
            #expect(await eventually { outcomes.count == 2 })
            await world.settle()
            print("link outcomes:", outcomes.map { "\($0.0.address) from \($0.0.source?.displayName ?? "nobody") -> \(String(describing: $0.1?.place))" })

            // Each link reached the model with what was known about its sender.
            let retro = try #require(outcomes.first { $0.0.address == "https://meet.example/retro" })
            let standup = try #require(outcomes.first { $0.0.address == "https://meet.example/standup" })
            #expect(retro.0.source == nil)
            #expect(standup.0.source == slack)
            #expect(retro.1 != nil && standup.1 != nil, "the model placed both")
            // And each was opened by a browser, once.
            let opened = (world.chrome.calls + world.safari.calls).compactMap { call -> String? in
                if case .open(let request) = call { return request.url.absoluteString } else { return nil }
            }
            #expect(opened.filter { $0 == "https://meet.example/retro" }.count == 1)
            #expect(opened.filter { $0 == "https://meet.example/standup" }.count == 1)
        }
    }

    // MARK: Composition

    @Test("launch arguments: the app, the demo, and the snapshot run")
    func launchOptions() {
        #expect(LaunchOptions(arguments: []) == LaunchOptions())
        #expect(LaunchOptions(arguments: ["--demo"]).isDemo)
        let snapshot = LaunchOptions(arguments: ["--demo", "--snapshot", "/tmp/out"])
        #expect(snapshot.isDemo && snapshot.snapshotDirectory?.path == "/tmp/out" && snapshot.problem == nil)
        #expect(LaunchOptions(arguments: ["--snapshot", "/tmp/out", "--demo"]).problem == nil)
        #expect(LaunchOptions(arguments: ["--snapshot", "/tmp/out"]).problem != nil, "snapshots draw the demo, never the user's data")
        #expect(LaunchOptions(arguments: ["--demo", "--snapshot"]).problem != nil)
        #expect(LaunchOptions(arguments: ["--demo", "--snapshot", "--demo"]).problem != nil)
        #expect(LaunchOptions(arguments: ["-ApplePersistenceIgnoreState", "YES"]) == LaunchOptions())
    }

    @Test("the clipboard writer goes through NSPasteboard")
    func pasteboard() {
        let name = NSPasteboard.Name("app.lifeboat.tests.\(UUID().uuidString)")
        let writer = AppKitPasteboard(name: name)
        #expect(writer.write("https://example.org/tides"))
        let board = NSPasteboard(name: name)
        #expect(board.string(forType: .string) == "https://example.org/tides")
        #expect(writer.write("[Tides](https://example.org/tides)"))
        #expect(board.string(forType: .string) == "[Tides](https://example.org/tides)")
        board.releaseGlobally()
    }

    private final class StubDefaultBrowser: DefaultBrowserService, @unchecked Sendable {
        var current: String?
        var requests: [URL] = []
        init(_ current: String?) { self.current = current }
        func defaultBrowserBundleIdentifier() -> String? { current }
        func setDefaultBrowser(applicationAt applicationURL: URL) async throws {
            requests.append(applicationURL)
            current = "app.lifeboat.Lifeboat"
        }
    }

    @Test("whether Lifeboat is the default browser is read through the drivers' catalog, and asking goes to macOS")
    func defaultBrowser() async throws {
        let service = StubDefaultBrowser("com.apple.Safari")
        let catalog = BrowserDrivers.BrowserCatalog(defaultBrowser: service)
        let app = URL(fileURLWithPath: "/Applications/Lifeboat.app")
        let provider = CatalogDefaultBrowser(catalog: catalog, bundleIdentifier: "app.lifeboat.Lifeboat", applicationURL: app)
        #expect(await provider.status() == .notDefault(currentName: "Safari"))
        try await provider.makeDefault()
        #expect(service.requests == [app])
        #expect(await provider.status() == .isDefault)
        service.current = nil
        #expect(await provider.status() == .unknown)
    }

    @Test("the real composition: every catalogued browser has a driver, the archive is SQLite in the data folder, nothing is started")
    func liveComposition() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Built, never started: starting would ask real browsers where they stand.
        let services = try CompositionRoot.live(directory: directory)
        #expect(services.demo == nil)
        #expect(services.follower is AXWindowFollower)
        #expect(services.hotKeys is CarbonHotKeyCenter)
        #expect(services.model.environment.pasteboard is AppKitPasteboard)
        #expect(services.model.environment.defaultBrowser is CatalogDefaultBrowser)
        #expect(services.model.archive is SQLiteArchive)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("archive.sqlite").path))
        let catalogued = Set(BrowserCatalogEntry.all.map(\.id))
        #expect(Set(services.model.connections.map(\.id)) == catalogued)
        #expect(services.model.connections.allSatisfy { $0.hasDriver })
        #expect(services.hotKeys.registered.isEmpty)
        await services.model.store.flush()
    }

    // MARK: The running app

    @Test("the app follows the browser in front: its Space becomes the active one")
    func frontmostBrowser() async throws {
        try await withStage { stage in
            #expect(stage.model.activeSpace?.name == "Work")
            // Safari comes forward. Its Space was never entered in this session, so the first of
            // its Spaces becomes active.
            stage.controller.noteFrontmost(bundleIdentifier: stage.world.safari.descriptor.bundleIdentifier, isLifeboat: false)
            #expect(await eventually { stage.model.activeSpace?.homeBrowser == .safari })
            #expect(stage.controller.frontmost.bundleIdentifier == stage.world.safari.descriptor.bundleIdentifier)
            // An app Lifeboat does not manage changes nothing.
            let before = stage.model.activeSpaceID
            stage.controller.noteFrontmost(bundleIdentifier: "com.apple.finder", isLifeboat: false)
            #expect(stage.model.activeSpaceID == before)
            // Lifeboat's own windows coming forward do not forget which browser was in front.
            stage.controller.noteFrontmost(bundleIdentifier: nil, isLifeboat: true)
            #expect(stage.controller.frontmost.isLifeboat)
            #expect(stage.controller.frontmost.bundleIdentifier == "com.apple.finder")
        }
    }

    @Test("demo mode is the real app on pretend browsers: invented data, a temporary folder, nothing real touched")
    func demoWorld() async throws {
        try await withWorld(.demo) { world in
            #expect(world.directory.path.hasPrefix(FileManager.default.temporaryDirectory.path))
            #expect(world.model.spaces.map(\.name) == ["Work", "Personal", "Side Project", "Reading"])
            #expect(world.model.sidebar.favorites.count == 8)
            #expect(world.model.sidebar.open.count == 11)
            #expect(world.model.archivePanel.totalCount == 21)
            #expect(world.model.connections.filter(\.isConnected).map(\.id).sorted { $0.rawValue < $1.rawValue } == [.chrome, .safari])
            #expect(world.model.connectionProblems.isEmpty)
            #expect(world.model.environment.pairingSocket == .disabled)
            #expect(world.openedSystemURLs.urls.isEmpty)
            #expect(world.pasteboard.writes.isEmpty)
            #expect(world.model.undoOffer == nil)
            // Folders three deep.
            let planning = try #require(world.folder("Planning"))
            #expect(planning.levels == 3)
        }
    }
}
