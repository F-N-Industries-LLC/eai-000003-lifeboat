import AppKit
import BrowserDriverKit
import LifeboatCore

/// The scripted states the snapshot harness draws. Each drives the model and the view state the
/// way a user would and names the window to draw. The engineers who add setup, settings and the
/// later features add their scenes to `all`.
@MainActor
public enum SnapshotScenes {
    public static var all: [SnapshotScene] {
        sidebar + commandBar + archive + panels + setup + imports + settings + miniWindow + additions
    }

    enum SceneError: Error, CustomStringConvertible {
        case missing(String)
        var description: String {
            switch self {
            case .missing(let what): return "The demo data has no \(what)."
            }
        }
    }

    // MARK: Helpers

    static func space(_ name: String, in stage: SnapshotStage) throws -> Space {
        guard let space = stage.world.space(named: name) else { throw SceneError.missing("Space named \(name)") }
        return space
    }

    static func show(_ name: String, in stage: SnapshotStage) async throws {
        try await stage.model.activateSpace(try space(name, in: stage).id)
        await stage.settle()
    }

    static func item(_ title: String, in stage: SnapshotStage) throws -> SidebarItemRow {
        let tree = stage.model.sidebar
        let pinned = tree.flattenedPinned.compactMap { node -> SidebarItemRow? in
            if case .item(let row) = node { return row }
            return nil
        }
        guard let row = (tree.favorites + pinned).first(where: { $0.title == title }) else {
            throw SceneError.missing("item named \(title)")
        }
        return row
    }

    static func folder(_ title: String, in stage: SnapshotStage) throws -> SidebarFolderRow {
        for node in stage.model.sidebar.flattenedPinned {
            if case .folder(let row) = node, row.title == title { return row }
        }
        throw SceneError.missing("folder named \(title)")
    }

    static func openTab(containing text: String, in stage: SnapshotStage) throws -> SidebarTabRow {
        guard let row = stage.model.sidebar.open.first(where: { $0.title.contains(text) }) else {
            throw SceneError.missing("open tab containing \(text)")
        }
        return row
    }

    static func sidebarWindow(_ stage: SnapshotStage) -> SnapshotSubject { .window(stage.controller.sidebar.panel) }

    static func routedWindow(_ stage: SnapshotStage) async throws -> SnapshotSubject {
        await stage.settle()
        guard let window = stage.controller.panels.window else { throw SceneError.missing("window for the panel \(String(describing: stage.model.panel))") }
        return .window(window)
    }

    // MARK: Sidebar

    static var sidebar: [SnapshotScene] {
        [
            SnapshotScene("sidebar-work") { stage in sidebarWindow(stage) },
            SnapshotScene("sidebar-personal") { stage in
                try await show("Personal", in: stage)
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-side-project") { stage in
                try await show("Side Project", in: stage)
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-reading") { stage in
                try await show("Reading", in: stage)
                return sidebarWindow(stage)
            },
            // A tab being carried onto a folder: the folder lights up and the carried row follows.
            SnapshotScene("sidebar-drag-into-folder") { stage in
                let tab = try openTab(containing: "Launch checklist", in: stage)
                let target = try folder("Planning", in: stage)
                let layout = stage.sidebar.layout
                guard let start = layout.entry(.tab(tab.source)), let end = layout.entry(.folder(target.id)) else {
                    throw SceneError.missing("rows to drag between")
                }
                stage.sidebar.dragChanged(.tab(tab.source), to: CGPoint(x: 120, y: start.midY))
                stage.sidebar.dragChanged(.tab(tab.source), to: CGPoint(x: 132, y: end.midY))
                return sidebarWindow(stage)
            },
            // A pinned item being carried between two others: a line shows where it lands.
            SnapshotScene("sidebar-drag-reorder") { stage in
                let moving = try item("Team wiki", in: stage)
                let before = try item("Pull requests", in: stage)
                let layout = stage.sidebar.layout
                guard let start = layout.entry(.item(moving.id)), let end = layout.entry(.item(before.id)) else {
                    throw SceneError.missing("rows to drag between")
                }
                stage.sidebar.dragChanged(.item(moving.id), to: CGPoint(x: 120, y: start.midY))
                stage.sidebar.dragChanged(.item(moving.id), to: CGPoint(x: 126, y: end.y + 4))
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-rename") { stage in
                let row = try item("Pull requests", in: stage)
                stage.sidebar.beginRename(.item(row.id))
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-keyboard-focus") { stage in
                let row = try item("Sprint board", in: stage)
                stage.sidebar.focus = .item(row.id)
                stage.sidebar.showsFocusRing = true
                return sidebarWindow(stage)
            },
            // Deleting a Space leaves ten seconds to take it back.
            SnapshotScene("sidebar-undo-toast") { stage in
                try await stage.model.deleteSpace(try space("Reading", in: stage).id)
                await stage.settle()
                await SnapshotRunner.turnRunLoop(for: 0.4)
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-cleared") { stage in
                if await stage.sidebar.clear() == 0 { await stage.sidebar.confirmClear() }
                await stage.settle()
                await SnapshotRunner.turnRunLoop(for: 0.4)
                return sidebarWindow(stage)
            },
            // macOS refused access to Chrome: one message, one button.
            SnapshotScene("sidebar-access-refused") { stage in
                stage.world.chrome.simSetAccess(.denied)
                await stage.model.refreshBrowsers()
                await stage.settle()
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-no-browser") { stage in
                try stage.model.disconnectBrowser(.chrome)
                try stage.model.disconnectBrowser(.safari)
                await stage.settle()
                return sidebarWindow(stage)
            },
            // Docking was chosen and Accessibility access is not there yet: one sentence first.
            SnapshotScene("sidebar-docking-asks-first") { stage in
                stage.world.follower.setAccess(.notTrusted, afterRequest: .notTrusted)
                try stage.model.setSidebarMode(.dockedLeft)
                await stage.settle()
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-increased-contrast") { stage in
                stage.controller.sidebar.setIncreasedContrast(true)
                return sidebarWindow(stage)
            },
            // Docked to the left of the browser window, which the demo stands in for.
            SnapshotScene("sidebar-docked") { stage in
                let browser = stage.showDemoBrowser()
                try stage.model.setSidebarMode(.dockedLeft)
                await stage.settle()
                stage.world.follower.send(.moved(browser.frame))
                await stage.settle()
                return .windows([browser.window, stage.controller.sidebar.panel])
            },
        ]
    }

    // MARK: Command bar

    static var commandBar: [SnapshotScene] {
        [
            SnapshotScene("command-bar-empty") { stage in
                await stage.model.openCommandBar()
                return .window(stage.controller.commandBar.panel)
            },
            SnapshotScene("command-bar-search") { stage in
                await stage.model.openCommandBar(query: "li")
                stage.model.moveCommandBarSelection(by: 1)
                return .window(stage.controller.commandBar.panel)
            },
            SnapshotScene("command-bar-actions") { stage in
                await stage.model.openCommandBar(query: "dock the sidebar")
                return .window(stage.controller.commandBar.panel)
            },
            SnapshotScene("command-bar-address") { stage in
                await stage.model.openCommandBar(query: "example.org/tides")
                return .window(stage.controller.commandBar.panel)
            },
        ]
    }

    // MARK: Archive

    static var archive: [SnapshotScene] {
        [
            SnapshotScene("archive") { stage in
                stage.model.showPanel(.archive)
                await stage.model.reloadArchive()
                return try await routedWindow(stage)
            },
            SnapshotScene("archive-search") { stage in
                stage.model.showPanel(.archive)
                await stage.model.setArchiveSearch(text: "lisbon")
                return try await routedWindow(stage)
            },
            SnapshotScene("archive-space-filter") { stage in
                stage.model.showPanel(.archive)
                await stage.model.setArchiveSearch(space: .space(try space("Work", in: stage).id))
                return try await routedWindow(stage)
            },
            SnapshotScene("archive-clear-confirmation") { stage in
                stage.model.showPanel(.archive)
                await stage.model.reloadArchive()
                _ = try await stage.model.requestClearArchive()
                return try await routedWindow(stage)
            },
        ]
    }

    // MARK: Other panels

    static var panels: [SnapshotScene] {
        [
            SnapshotScene("space-editor") { stage in
                stage.model.showPanel(.spaceEditor(try space("Work", in: stage).id))
                return try await routedWindow(stage)
            },
            // A Space that lives in Safari says that Safari profiles cannot be targeted.
            SnapshotScene("space-editor-safari") { stage in
                try await show("Personal", in: stage)
                stage.model.showPanel(.spaceEditor(try space("Personal", in: stage).id))
                return try await routedWindow(stage)
            },
            SnapshotScene("space-picker") { stage in
                try await stage.model.perform(CommandCatalog.ID.tabMoveToSpace)
                return try await routedWindow(stage)
            },
            SnapshotScene("mini-window-search") { stage in
                stage.model.showPanel(.miniWindowSearch)
                return try await routedWindow(stage)
            },
        ]
    }
}
