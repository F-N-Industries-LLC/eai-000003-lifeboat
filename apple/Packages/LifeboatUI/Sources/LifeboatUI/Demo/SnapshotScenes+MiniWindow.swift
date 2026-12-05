import AppKit
import BrowserDriverKit
import LifeboatCore

extension SnapshotScenes {
    /// A link from Mail open in a mini window, with Chrome in front.
    static func openDemoMiniWindow(_ stage: SnapshotStage) async throws -> MiniWindowState {
        _ = try await stage.model.linkArrived("https://news.example/2026/12/harbour-tides-explained",
                                              from: SourceApp(identifier: "com.apple.mail", displayName: "Mail"))
        await stage.settle()
        guard let mini = stage.model.miniWindows.first else { throw SceneError.missing("mini window") }
        stage.controller.noteFrontmost(bundleIdentifier: stage.world.driver(for: mini.browser)?.descriptor.bundleIdentifier,
                                       isLifeboat: false)
        await stage.settle()
        return mini
    }

    static var miniWindow: [SnapshotScene] {
        [
            SnapshotScene("mini-window-bar") { stage in
                _ = try await openDemoMiniWindow(stage)
                guard let bar = stage.controller.miniWindowBar.panel else { throw SceneError.missing("mini window bar") }
                return .window(bar)
            },
            SnapshotScene("mini-window-open-in-space") { stage in
                _ = try await openDemoMiniWindow(stage)
                try await stage.model.perform(CommandCatalog.ID.miniWindowOpenInSpace)
                await stage.settle()
                return try panelWindow(stage)
            },
        ]
    }
}
