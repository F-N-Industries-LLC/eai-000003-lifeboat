import AppKit
import BrowserDriverKit
import LifeboatCore

extension SnapshotScenes {
    /// Opens settings at a section and returns its window, with a sheet if one is up.
    static func settings(_ section: SettingsSection, in stage: SnapshotStage) async throws -> SnapshotSubject {
        stage.controller.settings.show(section)
        await stage.settle()
        guard let window = stage.controller.settings.window?.window else { throw SceneError.missing("settings window") }
        if let sheet = window.attachedSheet { return .windows([window, sheet]) }
        return .window(window)
    }

    static func settingsScene(_ name: String, _ section: SettingsSection,
                              options: DemoWorld.Options = .snapshot,
                              prepare: @escaping @MainActor @Sendable (SnapshotStage) async throws -> Void = { _ in }) -> SnapshotScene {
        SnapshotScene(name, options: options) { stage in
            try await prepare(stage)
            return try await settings(section, in: stage)
        }
    }

    static var settings: [SnapshotScene] {
        [
            settingsScene("settings-general", .general),
            settingsScene("settings-browsers", .browsers) { stage in
                // Chrome refused access: the row names it and offers the one fix.
                stage.world.chrome.simSetAccess(.denied)
                await stage.model.refreshBrowsers()
            },
            settingsScene("settings-spaces", .spaces) { stage in
                stage.controller.settings.context.selectedSpace = try space("Work", in: stage).id
            },
            settingsScene("settings-sidebar", .sidebar) { stage in
                try stage.model.setSidebarMode(.dockedRight)
                stage.world.follower.setAccess(.notTrusted, afterRequest: .trusted)
                await stage.settle()
            },
            settingsScene("settings-mini-window", .miniWindow) { stage in
                try stage.model.setMiniWindowBrowser(.safari)
            },
            settingsScene("settings-routing", .routing) { stage in
                stage.controller.settings.context.rules.testAddress = "https://github.com/acme/app/pull/12"
            },
            settingsScene("settings-routing-editor", .routing) { stage in
                let rules = stage.controller.settings.context.rules
                rules.begin()
                rules.update {
                    $0.matchType = .hostIs
                    $0.matchValue = "https://www.Zoom.us/j/123"
                    $0.sourceApp = "Calendar"
                }
            },
            settingsScene("settings-shortcuts", .shortcuts) { stage in
                try stage.model.setCommandBarReplacesNewTab(true)
                await stage.settle()
            },
            settingsScene("settings-shortcuts-conflict", .shortcuts) { stage in
                let state = stage.controller.settings.context.shortcuts
                if let shortcut = Shortcut("Ctrl+Cmd+S") { state.record(shortcut, for: CommandCatalog.ID.archiveOpen) }
            },
            settingsScene("settings-archive", .archive) { stage in
                await stage.controller.settings.context.requestClearArchive()
            },
            settingsScene("settings-backup", .backup) { stage in
                _ = try? stage.model.runDailyBackupIfDue()
            },
            settingsScene("settings-pairing", .pairing) { stage in
                stage.controller.system.nativeHost.install()
            },
            settingsScene("settings-features", .features) { stage in
                try stage.model.setModule(.boosts, enabled: false)
            },
            settingsScene("settings-about", .about),
        ]
    }
}
