import AppKit
import BrowserDriverKit
import Foundation
import LifeboatCore
import Testing
@testable import LifeboatUI

/// F5, the mini window for links from other apps, through the link receiver, the mini window's
/// controls and the empty mini window's search field.
@MainActor
@Suite("F5 acceptance: mini window", .serialized)
struct AcceptanceF5Tests {
    static func openTabCounts(_ stage: SnapshotStage) -> [SpaceID: Int] {
        Dictionary(uniqueKeysWithValues: stage.model.spaces.map { ($0.id, stage.model.session.tabs(in: $0.id).count) })
    }

    /// Given Lifeboat is the default browser and no rule matches, when the user clicks a link in
    /// Slack, then a mini window shows the page within 1 second and no Space gains a tab.
    @Test("a link from Slack opens in a mini window within 1 second and no Space gains a tab")
    func linkOpensMiniWindow() async throws {
        // No rules at all, so nothing but the fallback can decide.
        try await withStage(.bare) { stage in
            #expect(stage.model.defaultBrowser.status == .isDefault)
            #expect(stage.model.rules.isEmpty)
            let before = Self.openTabCounts(stage)
            let address = "https://news.example/article/42"
            let start = Date()
            stage.controller.links.receive(LinkReceiver.Arrival(
                address: address, source: SourceApp(identifier: "com.tinyspeck.slackmacgap", displayName: "Slack")))
            let shown = await eventually(timeout: 1) { stage.model.miniWindows.contains { $0.url == address } }
            #expect(shown, "the mini window shows the page")
            #expect(Date().timeIntervalSince(start) < 1)
            await stage.settle()
            #expect(Self.openTabCounts(stage) == before, "no Space gains a tab")

            // Its controls appear on it while its browser is in front.
            let mini = try #require(stage.model.miniWindows.first { $0.url == address })
            let bundle = try #require(stage.world.driver(for: mini.browser)?.descriptor.bundleIdentifier)
            stage.controller.noteFrontmost(bundleIdentifier: bundle, isLifeboat: false)
            #expect(await eventually { stage.controller.miniWindowBar.panel != nil })
            await stage.settle()
            let bar = try #require(stage.controller.miniWindowBar.panel)
            #expect(speaks(bar, "news.example"))
            #expect(speaks(bar, "Open in Space"))
        }
    }

    /// Given a mini window showing an article, when the user chooses Open in Space and picks Work,
    /// then the page appears as an open tab in Work and the mini window closes.
    @Test("Open in Space, Work: the page becomes an open tab in Work and the mini window closes")
    func openInSpace() async throws {
        try await withStage(.snapshot) { stage in
            let address = "https://news.example/article/7"
            _ = try await stage.model.linkArrived(address, from: SourceApp(identifier: "com.apple.mail", displayName: "Mail"))
            await stage.settle()
            let mini = try #require(stage.model.miniWindows.first { $0.url == address })
            stage.controller.noteFrontmost(bundleIdentifier: stage.world.driver(for: mini.browser)?.descriptor.bundleIdentifier,
                                           isLifeboat: false)
            #expect(await eventually { stage.controller.miniWindowBar.showing == mini.window })

            // The bar's Open in Space and the command both lead to the same choice.
            try await stage.model.perform(CommandCatalog.ID.miniWindowOpenInSpace)
            #expect(stage.model.panel == .spacePicker(.openMiniWindow(mini.window)))
            #expect(await eventually { stage.panelWindow != nil })
            await stage.settle()
            #expect(speaks(try #require(stage.panelWindow), "Open in Space"))
            let work = try #require(stage.world.space(named: "Work"))
            try await stage.model.chooseSpace(work.id)
            await stage.settle()

            #expect(stage.model.session.tabs(in: work.id).contains { $0.url == address }, "an open tab in Work")
            #expect(!stage.model.miniWindows.contains { $0.window == mini.window }, "the mini window closed")
            #expect(await eventually { stage.controller.miniWindowBar.showing != mini.window })
        }
    }

    /// Given a mini window left untouched for 6 hours, when the period ends, then it closes and
    /// its page is in the archive.
    @Test("a mini window untouched for 6 hours closes and its page is in the archive")
    func idleMiniWindowArchived() async throws {
        try await withStage(.snapshot) { stage in
            let address = "https://news.example/article/99"
            _ = try await stage.model.linkArrived(address, from: SourceApp(identifier: "com.apple.mail", displayName: "Mail"))
            await stage.settle()
            #expect(stage.model.miniWindowSettings.idleHours == 6)
            stage.world.clock.advance(by: 6 * 3600 - 60)
            await stage.model.runHousekeeping()
            #expect(stage.model.miniWindows.contains { $0.url == address }, "not before the period ends")
            stage.world.clock.advance(by: 120)
            await stage.model.runHousekeeping()
            await stage.settle()
            #expect(!stage.model.miniWindows.contains { $0.url == address })
            let entries = try await stage.model.archive.allEntries()
            #expect(entries.contains { $0.url == address && $0.reason == .miniWindow })
            #expect(stage.controller.miniWindowBar.panel == nil)
        }
    }

    @Test("the mini window shortcut opens an empty mini window with a search field")
    func emptyMiniWindow() async throws {
        try await withStage(.snapshot) { stage in
            let keys = try #require(stage.controller.services.hotKeys as? FakeHotKeyCenter)
            let shortcut = try #require(stage.model.shortcuts.binding(for: CommandCatalog.ID.miniWindowNew)?.shortcut)
            #expect(keys.press(shortcut), "the shortcut works whatever app is in front")
            #expect(await eventually { stage.model.panel == .miniWindowSearch && stage.panelWindow != nil })
            await stage.settle()
            #expect(speaks(try #require(stage.panelWindow), "Search or type an address"))
            _ = try await stage.model.submitMiniWindowSearch("tide tables")
            await stage.settle()
            #expect(stage.model.miniWindows.contains { $0.url.contains("tide") })
        }
    }

    @Test("Close on the bar closes the mini window and archives its page")
    func barClose() async throws {
        try await withStage(.snapshot) { stage in
            let address = "https://news.example/article/3"
            _ = try await stage.model.linkArrived(address, from: SourceApp(identifier: "com.apple.mail", displayName: "Mail"))
            await stage.settle()
            let mini = try #require(stage.model.miniWindows.first { $0.url == address })
            stage.controller.noteFrontmost(bundleIdentifier: nil, isLifeboat: true)
            #expect(await eventually { stage.controller.miniWindowBar.showing == mini.window })
            try await stage.model.closeMiniWindow(mini.window)
            await stage.settle()
            #expect(stage.model.miniWindows.isEmpty || !stage.model.miniWindows.contains { $0.window == mini.window })
            #expect(await eventually { stage.controller.miniWindowBar.panel == nil })
            let entries = try await stage.model.archive.allEntries()
            #expect(entries.contains { $0.url == address })
        }
    }

    @Test("with mini windows switched off, outside links open in the active Space")
    func miniWindowsOff() async throws {
        try await withStage(.snapshot) { stage in
            try stage.model.setMiniWindowEnabled(false)
            let active = try #require(stage.model.activeSpaceID)
            let address = "https://news.example/article/off"
            _ = try await stage.model.linkArrived(address, from: SourceApp(identifier: "com.apple.mail", displayName: "Mail"))
            await stage.settle()
            #expect(stage.model.miniWindows.isEmpty)
            #expect(stage.model.session.tabs(in: active).contains { $0.url == address })
        }
    }
}
