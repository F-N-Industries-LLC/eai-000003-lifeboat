import AppKit
import BrowserDriverKit
import Carbon.HIToolbox
import Foundation
import LifeboatCore
import Testing
@testable import LifeboatUI

/// The settings window: every section opens and draws, and the settings that F1, F5 and the
/// constitution ask for do what they say.
@MainActor
@Suite("Settings window", .serialized)
struct SettingsTests {
    @Test("every section opens from its command and shows its title")
    func everySectionShows() async throws {
        try await withStage(.snapshot) { stage in
            try await stage.model.perform(CommandCatalog.ID.settingsOpen)
            #expect(await eventually { stage.settingsWindow != nil })
            #expect(stage.model.panel == nil, "the window stands beside the panels")
            for section in SettingsSection.allCases {
                stage.settingsContext.section = section
                await stage.settle()
                let window = try #require(stage.settingsWindow)
                let shown = spokenText(in: window)
                let heading = section == .about ? "Lifeboat" : section.title
                #expect(shown.contains { normalisedForReading($0).contains(normalisedForReading(heading)) }, "\(section) shows \(heading)")
            }
            for (command, section) in [(CommandCatalog.ID.browsersOpen, SettingsSection.browsers),
                                       (CommandCatalog.ID.routingOpen, .routing), (CommandCatalog.ID.shortcutsOpen, .shortcuts),
                                       (CommandCatalog.ID.pairingOpen, .pairing)] {
                try await stage.model.perform(command)
                #expect(await eventually { stage.settingsContext.section == section })
            }
        }
    }

    @Test("General: the Dock icon, starting at login and the update check follow their switches")
    func general() async throws {
        try await withStage(.snapshot) { stage in
            let login = try #require(stage.controller.system.loginItem as? FakeLoginItem)
            stage.settingsContext.setStartsAtLogin(true)
            #expect(login.status == .enabled)
            #expect(stage.settingsContext.startsAtLogin)
            stage.settingsContext.setStartsAtLogin(false)
            #expect(login.changes == [true, false])

            stage.model.setHidesDockIcon(true)
            #expect(stage.model.setup.hidesDockIcon)
            stage.model.setHidesDockIcon(false)

            try stage.model.updateSettings { $0.checkForUpdates = false }
            #expect(!stage.model.settings.checkForUpdates)

            login.refuses = true
            stage.settingsContext.setStartsAtLogin(true)
            #expect(stage.settingsContext.problem?.contains("did not let Lifeboat") == true)
        }
    }

    /// F1 requirement 8: a browser can be connected or disconnected later without losing data.
    @Test("Browsers: disconnecting keeps everything, connecting again brings it back with no prompt")
    func disconnectAndReconnect() async throws {
        try await withStage(.snapshot) { stage in
            stage.controller.settings.show(.browsers)
            let spaces = stage.model.spaces.map(\.name)
            let items = stage.model.store.document.items.count
            let chromeTabs = stage.model.openTabsByBrowser.first { $0.id == .chrome }?.tabs.count ?? 0
            #expect(chromeTabs > 0)
            stage.world.chrome.resetCalls()

            try stage.model.disconnectBrowser(.chrome)
            await stage.settle()
            #expect(stage.model.openTabsByBrowser.first { $0.id == .chrome }?.tabs.isEmpty ?? true, "its tabs leave the sidebar")
            #expect(stage.model.spaces.map(\.name) == spaces)
            #expect(stage.model.store.document.items.count == items)
            #expect(speaks(try #require(stage.settingsWindow), "Not connected"))

            try await stage.model.connectBrowser(.chrome)
            await stage.settle()
            #expect(await eventually { (stage.model.openTabsByBrowser.first { $0.id == .chrome }?.tabs.count ?? 0) == chromeTabs })
            #expect(!stage.world.chrome.calls.contains(.requestAccess), "the permission was left as it was")
            #expect(!stage.world.chrome.calls.contains(.launch), "Lifeboat never starts a browser after setup")
        }
    }

    @Test("Browsers: each browser's limits are stated in plain sight")
    func limitsStated() async throws {
        try await withStage(.snapshot) { stage in
            let safari = try #require(stage.model.setup.browsers.first { $0.id == .safari }).browser
            let chrome = try #require(stage.model.setup.browsers.first { $0.id == .chrome }).browser
            let safariLines = BrowserLimits.lines(for: safari, isPaired: false)
            #expect(safariLines.contains { $0.contains("Profiles cannot be chosen") })
            #expect(safariLines.contains { $0.contains("keeps its toolbar") })
            #expect(safariLines.contains { $0.contains("Split View is not available") })
            let chromeLines = BrowserLimits.lines(for: chrome, isPaired: true)
            #expect(!chromeLines.contains { $0.contains("Profiles cannot") })
            #expect(chromeLines.contains { $0.contains("changes arrive at once") })
            stage.controller.settings.show(.browsers)
            await stage.settle()
            #expect(speaks(try #require(stage.settingsWindow), "Profiles cannot be chosen"))
        }
    }

    @Test("Sidebar: docking shows the Accessibility sentence first and asks only after Continue")
    func dockingAsksFirst() async throws {
        try await withStage(.snapshot) { stage in
            stage.world.follower.setAccess(.notTrusted, afterRequest: .trusted)
            stage.controller.settings.show(.sidebar)
            try stage.model.setSidebarMode(.dockedLeft)
            #expect(await eventually { stage.controller.sidebar.docking == .needsAccess(asked: false) })
            #expect(stage.world.follower.accessRequestCount == 0)
            await stage.settle()
            let window = try #require(stage.settingsWindow)
            #expect(speaks(window, "needs Accessibility access"), "\(spokenText(in: window))")
            stage.controller.sidebar.continueWithAccess()
            #expect(stage.world.follower.accessRequestCount == 1)
        }
    }

    @Test("Mini window: the browser, the idle period, the Safari note and Make Default")
    func miniWindowSettings() async throws {
        try await withStage(.snapshot) { stage in
            let provider = try #require(stage.model.environment.defaultBrowser as? FakeDefaultBrowser)
            provider.set(.notDefault(currentName: "Safari"))
            await stage.model.refreshDefaultBrowser()
            stage.controller.settings.show(.miniWindow)
            try stage.model.setMiniWindowBrowser(.safari)
            try stage.model.setMiniWindowIdleHours(3)
            #expect(stage.model.miniWindowSettings.idleHours == 3)
            #expect(!stage.model.miniWindowSettings.isChromeless)
            await stage.settle()
            let window = try #require(stage.settingsWindow)
            #expect(speaks(window, "toolbar"), "settings say a Safari mini window keeps its toolbar")
            #expect(speaks(window, "Make Lifeboat the Default Browser"))
            #expect(stage.model.defaultBrowser.offersMakeDefault)
            try await stage.model.makeDefaultBrowser()
            #expect(provider.makeDefaultRequests == 1)

            try stage.model.setMiniWindowEnabled(false)
            await stage.settle()
            #expect(speaks(try #require(stage.settingsWindow), "open as a tab in the active Space"))
        }
    }

    @Test("Shortcuts: a shortcut in use asks before it is taken; reset puts the default back")
    func shortcutConflicts() async throws {
        try await withStage(.snapshot) { stage in
            let state = stage.settingsContext.shortcuts
            let sidebarKey = try #require(stage.model.shortcuts.binding(for: CommandCatalog.ID.sidebarToggle)?.shortcut)
            state.startRecording(CommandCatalog.ID.archiveOpen)
            #expect(state.recording == CommandCatalog.ID.archiveOpen)
            state.record(sidebarKey, for: CommandCatalog.ID.archiveOpen)
            let conflict = try #require(state.conflict)
            #expect(!conflict.others.isEmpty)
            #expect(stage.model.shortcuts.binding(for: CommandCatalog.ID.archiveOpen)?.shortcut != sidebarKey, "not taken silently")
            stage.controller.settings.show(.shortcuts)
            await stage.settle()
            #expect(speaks(try #require(stage.settingsWindow), "Use it here instead"))
            state.replaceConflict()
            #expect(stage.model.shortcuts.binding(for: CommandCatalog.ID.archiveOpen)?.shortcut == sidebarKey)
            #expect(stage.model.shortcuts.binding(for: CommandCatalog.ID.sidebarToggle)?.shortcut == nil)
            #expect(state.isCustomised(CommandCatalog.ID.archiveOpen))

            state.resetAll()
            #expect(stage.model.shortcuts.binding(for: CommandCatalog.ID.sidebarToggle)?.shortcut == sidebarKey)

            // A free shortcut is taken at once; Delete clears one.
            let free = try #require(Shortcut("Ctrl+Alt+Cmd+F12"))
            state.record(free, for: CommandCatalog.ID.archiveOpen)
            #expect(state.conflict == nil)
            #expect(stage.model.shortcuts.binding(for: CommandCatalog.ID.archiveOpen)?.shortcut == free)
            state.clear(CommandCatalog.ID.archiveOpen)
            #expect(stage.model.shortcuts.binding(for: CommandCatalog.ID.archiveOpen)?.shortcut == nil)
            state.reset(CommandCatalog.ID.archiveOpen)
            #expect(!state.isCustomised(CommandCatalog.ID.archiveOpen))
        }
    }

    @Test("Shortcuts: every command in the registry has a row with a recorder")
    func everyCommandListed() async throws {
        try await withStage(.snapshot) { stage in
            let listed = Set(stage.settingsContext.shortcuts.groups.flatMap(\.rows).map(\.id))
            #expect(listed == Set(stage.model.commandRows.map(\.id)))
            #expect(listed.count == stage.model.commands.catalog.commands.count)
        }
    }

    @Test("the recorder reads key presses into shortcuts and refuses plain letters")
    func recorderReadsKeys() {
        #expect(ShortcutsPaneState.shortcut(keyCode: UInt16(kVK_ANSI_K), modifierFlags: [.command, .shift])
                == Shortcut("Shift+Cmd+K"))
        #expect(ShortcutsPaneState.shortcut(keyCode: UInt16(kVK_ANSI_K), modifierFlags: []) == nil)
        #expect(ShortcutsPaneState.shortcut(keyCode: UInt16(kVK_ANSI_K), modifierFlags: [.shift]) == nil)
        #expect(ShortcutsPaneState.shortcut(keyCode: UInt16(kVK_F5), modifierFlags: []) == Shortcut("F5"))
        #expect(ShortcutsPaneState.shortcut(keyCode: UInt16(kVK_Space), modifierFlags: [.control, .option]) == Shortcut("Ctrl+Alt+Space"))
    }

    @Test("Archive: clearing asks first and can be cancelled")
    func archiveClear() async throws {
        try await withStage(.snapshot) { stage in
            stage.controller.settings.show(.archive)
            let total = try await stage.model.archive.allEntries().count
            #expect(total > 0)
            await stage.settingsContext.requestClearArchive()
            let request = try #require(stage.settingsContext.archiveClear)
            #expect(request.count == total)
            await stage.settle()
            #expect(speaks(try #require(stage.settingsWindow), request.confirmTitle))
            stage.settingsContext.cancelClearArchive()
            let afterCancel = try await stage.model.archive.allEntries().count
            #expect(afterCancel == total)
            await stage.settingsContext.requestClearArchive()
            await stage.settingsContext.confirmClearArchive()
            let afterClear = try await stage.model.archive.allEntries().count
            #expect(afterClear == 0)

            try stage.model.setArchiveRetention(.forever)
            #expect(ArchivePane.days(stage.model.settings.archiveRetention) == -1)
            #expect(ArchivePane.title(of: .days(90)) == "90 days")
        }
    }

    /// Constitution principle 13: every feature can be switched off in settings.
    @Test("Features: every module switches off and on, and its commands follow")
    func everyModuleSwitches() async throws {
        try await withStage(.snapshot) { stage in
            stage.controller.settings.show(.features)
            #expect(Set(stage.model.modules.map(\.module)) == Set(FeatureModule.allCases))
            for module in FeatureModule.allCases {
                #expect(!FeaturesPane.detail(of: module).isEmpty)
                stage.settingsContext.attempt { try stage.model.setModule(module, enabled: false) }
                #expect(!stage.model.isEnabled(module), "\(module) switches off")
                let rows = stage.model.commandRows.filter { $0.module == module }
                #expect(rows.allSatisfy { !$0.isEnabled }, "\(module)'s commands are off")
            }
            await stage.settle()
            #expect(stage.settingsContext.problem == nil)
            for module in FeatureModule.allCases {
                try stage.model.setModule(module, enabled: true)
            }
            #expect(stage.model.modules.allSatisfy { $0.isEnabled })
        }
    }

    @Test("Backup: the daily backups are listed and can be imported from settings")
    func backupPane() async throws {
        try await withStage(.snapshot) { stage in
            _ = try stage.model.runDailyBackupIfDue()
            let backups = stage.model.dailyBackups
            #expect(!backups.isEmpty)
            stage.controller.settings.show(.backup)
            await stage.settle()
            #expect(speaks(try #require(stage.settingsWindow), backups[0].lastPathComponent))
            stage.controller.imports.openBackup(backups[0])
            #expect(stage.model.panel == .backupImport)
            if case .preview = stage.model.backupImport {} else { Issue.record("the daily backup must preview") }
        }
    }

    @Test("Pairing: the pairing files are listed per browser and can be removed and installed")
    func pairingPane() async throws {
        try await withStage(.snapshot) { stage in
            let installer = stage.controller.system.nativeHost
            installer.install()
            #expect(installer.rows.first { $0.browser == .chrome }?.status == .installed)
            stage.controller.settings.show(.pairing)
            await stage.settle()
            let window = try #require(stage.settingsWindow)
            // Text recognition reads the small green "pair" as "palr" now and then.
            #expect(speaks(window, "Ready to pa"), "\(spokenText(in: window))")
            installer.remove()
            #expect(installer.rows.first { $0.browser == .chrome }?.status == .notInstalled)
        }
    }
}

/// The one-time pairing question, asked when an extension greets the app over the pairing socket.
@MainActor
@Suite("Pairing question", .serialized)
struct PairingPromptTests {
    static func socketPath() -> String {
        let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent("lbui-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("p.sock").path
    }

    @Test("an extension's greeting asks once; Pair confirms and the window closes")
    func asksOnce() async throws {
        let path = Self.socketPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        var options = DemoWorld.Options.bare
        options.pairingSocketPath = path
        try await withStage(options) { stage in
            #expect(await eventually { stage.model.pairing.isListening })
            let client = try SocketClient(path: path)
            defer { client.close() }
            client.send(#"{"v":1,"type":"host.hello","payload":{"browser":"chrome","origin":"chrome-extension://efcphpecpdebelncgmhnidioodogjocl/"}}"#)
            client.send(#"{"v":1,"type":"hello","id":"a1","payload":{"extensionVersion":"1.0.0","browser":"chrome","capabilities":{"sidePanel":true,"tabGroups":true,"splitView":true,"userScripts":false,"tabsMove":true},"token":null,"profileHint":null}}"#)
            #expect(await eventually(timeout: 5) { !stage.model.pairing.requests.isEmpty })
            #expect(await eventually { stage.controller.pairingPrompt.window != nil })
            let request = try #require(stage.model.pairing.requests.first)
            await stage.settle()
            let window = try #require(stage.controller.pairingPrompt.window?.window)
            #expect(speaks(window, request.question))
            #expect(speaks(window, "Don't Pair"))
            try stage.model.confirmPairing(request.id)
            #expect(await eventually { stage.controller.pairingPrompt.window == nil })
            #expect(await eventually { !stage.model.pairing.knownPairs.isEmpty })
        }
    }
}

/// A Unix-socket client that speaks the pairing framing: a 32-bit little-endian length, then JSON.
final class SocketClient: @unchecked Sendable {
    private let fd: Int32

    init(path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
        }
        guard result == 0 else { throw TestFailure("no listener at \(path)") }
    }

    func send(_ text: String) {
        let body = Data(text.utf8)
        var frame = Data([UInt8(body.count & 0xFF), UInt8((body.count >> 8) & 0xFF), UInt8((body.count >> 16) & 0xFF),
                          UInt8((body.count >> 24) & 0xFF)])
        frame.append(body)
        _ = frame.withUnsafeBytes { write(fd, $0.baseAddress!, frame.count) }
    }

    func close() {
        Darwin.close(fd)
    }
}

/// Small pieces of the shell this layer added.
@MainActor
@Suite("Shell additions", .serialized)
struct ShellAdditionTests {
    @Test("while setup is unfinished the menu bar item offers to continue it")
    func continueSetupItem() async throws {
        try await withStage(SnapshotScenes.firstLaunch) { stage in
            stage.controller.setupWindow.close()
            let menu = stage.controller.menus.statusItemMenu()
            let item = try #require(menu.items.first { $0.title == "Continue Setup…" })
            #expect(menu.items.first === item)
            _ = item.target?.perform(item.action, with: item)
            #expect(stage.controller.setupWindow.window != nil)
        }
        try await withStage(.bare) { stage in
            #expect(!stage.controller.menus.statusItemMenu().items.contains { $0.title == "Continue Setup…" })
        }
    }

    @Test("a backup file opened from the Finder goes to the import window, other files to the browser")
    func backupFilesAreImported() {
        #expect(LifeboatAppDelegate.isBackupFile(URL(fileURLWithPath: "/tmp/Lifeboat-2026-12-05.lifeboat.json")))
        #expect(!LifeboatAppDelegate.isBackupFile(URL(fileURLWithPath: "/tmp/page.html")))
        #expect(!LifeboatAppDelegate.isBackupFile(URL(string: "https://example.com/x.lifeboat.json")!))
    }
}
