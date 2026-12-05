import AppKit
import BrowserDriverKit
import Foundation
import LifeboatCore
import Testing
@testable import LifeboatUI

/// Fixes from the review of the app's delegate: what arrives while the app is starting, and the demo.
@MainActor
@Suite("Review fixes: the app delegate", .serialized)
struct ReviewShellFixesTests {
    static let backup = URL(fileURLWithPath: "/tmp/Lifeboat-2026-12-05.lifeboat.json")

    @Test("A backup file opened from the Finder at a cold launch waits for the import window, and never reaches a browser")
    func coldLaunchBackupFile() async throws {
        _ = NSApplication.shared
        let delegate = LifeboatAppDelegate(options: LaunchOptions())
        #expect(delegate.controller == nil)
        delegate.application(NSApp, open: [Self.backup])
        #expect(delegate.pendingBackups == [Self.backup])
        try await withStage(.snapshot) { stage in
            // The link receiver, once it has a model, has nothing to deliver.
            delegate.links.attach(stage.model)
            #expect(delegate.links.handledCount == 0)
            // When the controller exists the file goes to the backup import window.
            delegate.openPendingBackups(in: stage.controller)
            #expect(delegate.pendingBackups.isEmpty)
            #expect(stage.model.panel == .backupImport)
            stage.model.cancelBackupImport()
            stage.model.dismissPanel()
        }
    }

    @Test("The demo never takes the user's links: an address handed to it is dropped; a backup file still waits for import")
    func demoDropsLinks() async throws {
        _ = NSApplication.shared
        var options = LaunchOptions()
        options.isDemo = true
        let delegate = LifeboatAppDelegate(options: options)
        try await withWorld(.snapshot) { world in
            delegate.links.attach(world.model)
            world.chrome.resetCalls()
            world.safari.resetCalls()
            delegate.application(NSApp, open: [URL(string: "https://example.com/from-mail")!, URL(fileURLWithPath: "/tmp/page.html")])
            #expect(delegate.links.handledCount == 0)
            try await Task.sleep(for: .milliseconds(100))
            #expect(world.chrome.calls.isEmpty)
            #expect(world.safari.calls.isEmpty)
            delegate.application(NSApp, open: [Self.backup])
            #expect(delegate.pendingBackups == [Self.backup])
        }
    }

    @Test("Quitting while the app is still starting waits, shuts the model down and writes its data, then answers")
    func quitDuringLaunch() async throws {
        _ = NSApplication.shared
        let delegate = LifeboatAppDelegate(options: LaunchOptions())
        var answers: [Bool] = []
        delegate.answerTermination = { answers.append($0) }
        // Nothing launching: the quit goes ahead at once.
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)

        let world = try await DemoWorld.make(.bare)
        let directory = world.directory
        var reply: NSApplication.TerminateReply?
        let launching = Task { @MainActor in
            await delegate.launch {
                // The user quits while the model is starting.
                reply = delegate.applicationShouldTerminate(NSApp)
                // Something the start changed on this device, written only when the store is flushed.
                world.model.store.updateDevice { $0.activeSpaceId = "written-at-quit" }
                return AppServices(model: world.model, follower: world.follower, hotKeys: FakeHotKeyCenter(), demo: nil)
            }
        }
        await launching.value
        #expect(reply == .terminateLater)
        #expect(delegate.quitDuringLaunch)
        #expect(answers == [true])
        #expect(delegate.controller == nil)
        // The device state reached the disk before the quit was answered.
        let written = try String(contentsOf: directory.appendingPathComponent(DocumentStore.deviceFileName), encoding: .utf8)
        #expect(written.contains("written-at-quit"))
        // A second quit request while the first is under way does not start another.
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
        try? FileManager.default.removeItem(at: directory)
    }
}
