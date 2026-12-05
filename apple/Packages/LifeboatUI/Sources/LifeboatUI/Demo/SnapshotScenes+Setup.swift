import AppKit
import BrowserDriverKit
import LifeboatCore

extension SnapshotScenes {
    /// A first launch: nothing finished, nothing in the data, both pretend browsers running and
    /// not yet asked. Chrome has two profiles.
    static var firstLaunch: DemoWorld.Options {
        var options = DemoWorld.Options.snapshot
        options.completesSetup = false
        options.populates = false
        let chrome = FakeBrowserDriver.chrome(access: .notDetermined)
        chrome.simSetAccess(.notDetermined, answerWhenAsked: .granted)
        chrome.simSetProfiles([BrowserProfile(directory: "Default", name: "Personal"),
                               BrowserProfile(directory: "Profile 1", name: "Work")])
        let safari = FakeBrowserDriver.safari(access: .notDetermined)
        safari.simSetAccess(.notDetermined, answerWhenAsked: .granted)
        options.chrome = chrome
        options.safari = safari
        return options
    }

    /// A first launch on a Mac with Safari only.
    static var safariOnly: DemoWorld.Options {
        var options = firstLaunch
        let chrome = FakeBrowserDriver.chrome(running: false, access: .notInstalled)
        chrome.simSetInstalled(false)
        options.chrome = chrome
        return options
    }

    static func setupFlow(_ stage: SnapshotStage) async throws -> (SetupFlow, NSWindow) {
        await stage.model.refreshBrowsers()
        await stage.settle()
        guard let flow = stage.controller.setupWindow.flow, let window = stage.controller.setupWindow.window?.window else {
            throw SceneError.missing("setup window")
        }
        return (flow, window)
    }

    static var setup: [SnapshotScene] {
        [
            SnapshotScene("setup-welcome", options: firstLaunch) { stage in
                let (_, window) = try await setupFlow(stage)
                return .window(window)
            },
            SnapshotScene("setup-browsers", options: firstLaunch) { stage in
                let (flow, window) = try await setupFlow(stage)
                flow.begin()
                return .window(window)
            },
            SnapshotScene("setup-browsers-chrome-missing", options: safariOnly) { stage in
                let (flow, window) = try await setupFlow(stage)
                flow.begin()
                return .window(window)
            },
            SnapshotScene("setup-permission", options: firstLaunch) { stage in
                let (flow, window) = try await setupFlow(stage)
                flow.begin()
                flow.continueFromBrowsers()
                return .window(window)
            },
            SnapshotScene("setup-permission-refused", options: firstLaunch) { stage in
                stage.world.chrome.simSetAccess(.notDetermined, answerWhenAsked: .denied)
                let (flow, window) = try await setupFlow(stage)
                flow.begin()
                flow.continueFromBrowsers()
                await flow.allow(.chrome)
                return .window(window)
            },
            SnapshotScene("setup-finish", options: firstLaunch) { stage in
                try stage.world.placeArcSidebar()
                let (flow, window) = try await setupFlow(stage)
                flow.begin()
                flow.continueFromBrowsers()
                await flow.allow(.chrome)
                await flow.allow(.safari)
                return .window(window)
            },
            SnapshotScene("setup-finish-no-browser", options: firstLaunch) { stage in
                let (flow, window) = try await setupFlow(stage)
                flow.begin()
                flow.setChosen(.chrome, false)
                flow.setChosen(.safari, false)
                flow.continueFromBrowsers()
                return .window(window)
            },
        ]
    }
}
