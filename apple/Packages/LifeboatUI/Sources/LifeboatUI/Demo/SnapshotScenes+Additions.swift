import AppKit
import BrowserDriverKit
import LifeboatCore

// The scenes of build document section X: compact mode, the folder preview, the Space drawer,
// the guide, several selected tabs, Clear asking first, a larger text size, Open With, the
// recent-tab picker and the diagnostics log.

extension SnapshotScenes {
    /// The sidebar panel's frame for a row of the list, on the screen, for placing what hangs off it.
    static func screenFrame(of id: SidebarRowID, in stage: SnapshotStage) throws -> CGRect {
        guard let entry = stage.sidebar.layout.entry(id) else { throw SceneError.missing("row \(id)") }
        let panel = stage.controller.sidebar.panel.frame
        // The list starts under the header; the scroll offset is 0 in a fresh scene.
        let top = panel.maxY - 46 - entry.y
        return CGRect(x: panel.minX, y: top - entry.height, width: panel.width, height: entry.height)
    }

    static var additions: [SnapshotScene] {
        [
            SnapshotScene("sidebar-compact") { stage in
                try stage.model.setCompactSidebar(true)
                await stage.settle()
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-folder-preview") { stage in
                let folder = try folder("On call", in: stage)
                let frame = try screenFrame(of: .folder(folder.id), in: stage)
                stage.controller.folderPreview.open(SidebarViewState.FolderHover(folder: folder.id, frame: frame))
                await stage.settle()
                return .windows([stage.controller.sidebar.panel, stage.controller.folderPreview.panel])
            },
            SnapshotScene("sidebar-space-drawer") { stage in
                stage.sidebar.isSpaceDrawerOpen = true
                await stage.settle()
                await SnapshotRunner.turnRunLoop(for: 0.4)
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-guide") { stage in
                try stage.model.showGuide()
                await stage.settle()
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-selection") { stage in
                let rows = stage.model.sidebar.open.filter { !$0.isActive && !$0.isParked }.compactMap(\.tab)
                guard rows.count >= 4 else { throw SceneError.missing("four open tabs") }
                stage.model.selectTab(rows[0], .replace)
                stage.model.selectTab(rows[1], .toggle)
                stage.model.selectTab(rows[3], .toggle)
                await stage.settle()
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-clear-asks-first") { stage in
                _ = await stage.sidebar.clear()
                await stage.settle()
                await SnapshotRunner.turnRunLoop(for: 0.4)
                return sidebarWindow(stage)
            },
            SnapshotScene("sidebar-larger-text") { stage in
                try stage.model.setSidebarTextSize(.larger)
                try await show("Personal", in: stage)
                return sidebarWindow(stage)
            },
            SnapshotScene("command-bar-open-with") { stage in
                await stage.model.openCommandBar(query: "launch checklist")
                _ = try stage.model.beginCommandBarOpenWith()
                await stage.settle()
                return .window(stage.controller.commandBar.panel)
            },
            SnapshotScene("command-bar-typo") { stage in
                // One letter wrong in a word of four or more still finds it.
                await stage.model.openCommandBar(query: "sprnit board")
                return .window(stage.controller.commandBar.panel)
            },
            SnapshotScene("open-with-chooser") { stage in
                guard let tab = try openTab(containing: "Launch checklist", in: stage).tab else {
                    throw SceneError.missing("a live tab")
                }
                try stage.model.beginOpenWith(.tab(tab), includingMiniWindow: false)
                await stage.settle()
                return .window(stage.controller.openWith.panel)
            },
            SnapshotScene("recent-tabs") { stage in
                stage.controller.recentTabs.modifierState = { [] }
                try stage.model.beginRecentTabPicker()
                stage.model.advanceRecentTabPicker(by: 1)
                await stage.settle()
                return .window(stage.controller.recentTabs.panel)
            },
            SnapshotScene("diagnostics-log") { stage in
                try await stage.model.perform(CommandCatalog.ID.archiveRunCheck)
                stage.model.diagnostics.flush()
                stage.model.showAuxiliaryPanel(.diagnosticsLog)
                await stage.settle()
                guard let window = stage.controller.auxiliary.window?.window else { throw SceneError.missing("diagnostics window") }
                return .window(window)
            },
            settingsScene("settings-command-bar-sources", .shortcuts),
            settingsScene("settings-hand-off", .archive) { stage in
                try stage.model.setCloseHandOffTabs(true)
                _ = try stage.model.addHandOffPattern("meet.example.com/join/")
            },
        ]
    }

    /// One line per scene, for the manifest written beside the pictures.
    static let descriptions: [String: String] = [
        "sidebar-work": "The sidebar in the Work Space: favorites, pinned tabs in folders three deep, open tabs and the Space switcher.",
        "sidebar-personal": "Switching Space recolours the sidebar: the Personal Space, which lives in Safari.",
        "sidebar-side-project": "The Side Project Space in its own colour and icon.",
        "sidebar-reading": "The Reading Space, with tabs parked until their browser comes back.",
        "sidebar-drag-into-folder": "Dragging an open tab onto a folder files it; the folder lights up.",
        "sidebar-drag-reorder": "Reordering pinned tabs by drag: a line shows where the row lands.",
        "sidebar-rename": "Renaming a pinned tab in place; the name survives page title changes.",
        "sidebar-keyboard-focus": "Full keyboard control: the focus ring moves through favorites, pins and tabs.",
        "sidebar-undo-toast": "Deleting a Space archives its tabs first and offers Undo for ten seconds.",
        "sidebar-cleared": "After Clear: the open tabs went to the archive, with Undo.",
        "sidebar-access-refused": "macOS refused access to Chrome: one sentence and the one button that fixes it.",
        "sidebar-no-browser": "No browser connected yet: what to do next.",
        "sidebar-docking-asks-first": "Docking needs Accessibility, so Lifeboat says why in one sentence before macOS asks.",
        "sidebar-increased-contrast": "The sidebar with Increase Contrast turned on in macOS.",
        "sidebar-docked": "Docked to the left of a browser window. The window is the demo's labelled stand-in, not a real browser.",
        "command-bar-empty": "The command bar, opened over any app with one shortcut.",
        "command-bar-search": "Fuzzy search across open tabs in every Space, pinned tabs, the archive and actions.",
        "command-bar-actions": "Every command is an action in the command bar, with its shortcut.",
        "command-bar-address": "Typing an address opens it in the current Space, or in a mini window with Option-Return.",
        "archive": "The archive: every tab closed by hand, by Clear or for being idle, newest first.",
        "archive-search": "Searching the archive.",
        "archive-space-filter": "The archive filtered to one Space.",
        "archive-clear-confirmation": "Clearing the archive asks first.",
        "space-editor": "Editing a Space: name, colour, icon, home browser, Chrome profile and archive period.",
        "space-editor-safari": "A Safari Space says plainly that Safari profiles cannot be targeted.",
        "space-picker": "Moving a tab to another Space, one key per Space.",
        "mini-window-search": "An empty mini window with a search field.",
        "setup-welcome": "First launch: setup in under two minutes.",
        "setup-browsers": "Setup lists the browsers it found and lets you choose which to connect.",
        "setup-browsers-chrome-missing": "Only Safari installed: Chrome is shown as not installed, and setup still completes.",
        "setup-permission": "One sentence before each macOS permission prompt.",
        "setup-permission-refused": "Access refused during setup: the problem named, with the fix.",
        "setup-finish": "The end of setup: starting at login is offered once.",
        "setup-finish-no-browser": "Setup can finish with no browser connected.",
        "settings-general": "Settings, General: appearance, the Dock icon, starting at login, updates, the guide and the diagnostics log.",
        "settings-browsers": "Settings, Browsers: connect and disconnect browsers and Chrome profiles without losing data.",
        "settings-spaces": "Settings, Spaces: reorder, edit and set each Space's browser and archive period.",
        "settings-sidebar": "Settings, Sidebar: position, text size, icons only, folder preview, wrap-around and edge reveal.",
        "settings-mini-window": "Settings, Mini Window: which browser, the idle period, and what Safari can and cannot do.",
        "settings-routing": "Link routing rules, with the test field showing which rule an address would trigger.",
        "settings-routing-editor": "Editing a routing rule: the host typed with its scheme is normalised.",
        "settings-shortcuts": "Every command has a rebindable shortcut; Cmd+T can open the command bar in a connected browser.",
        "settings-shortcuts-conflict": "A shortcut already in use: Lifeboat names the other command and asks.",
        "settings-archive": "Settings, Archive: how long pages are kept, and clearing with confirmation.",
        "settings-backup": "Settings, Backup: export, import, and the daily automatic copies.",
        "settings-pairing": "Settings, Extension Pairing: the Chrome extension and the app act as one.",
        "settings-features": "Every feature is a module that can be switched off.",
        "settings-about": "About Lifeboat: local-first, no account, no telemetry.",
        "mini-window-bar": "Controls on a live mini window: Open in Space and Close.",
        "mini-window-open-in-space": "Sending a mini window's page to a Space.",
        "import-arc-preview": "Arc import preview: Spaces, folders, pinned tabs and favorites, each Space with its home browser.",
        "import-arc-running": "Arc is running: quit it first, or import anyway with a copy a few seconds old.",
        "import-arc-summary": "After an Arc import: what came in and what could not.",
        "import-arc-failed": "A damaged Arc file: nothing changes, and the message names the part that failed.",
        "import-bookmarks-preview": "Importing a bookmarks file into a chosen Space as folders and pins.",
        "backup-export": "Exporting everything to one file, the archive included on request.",
        "backup-import-preview": "Importing a backup: Merge or Replace, previewed before anything changes.",
        "backup-import-refused": "A backup from a newer version is refused with a clear message.",
        "sidebar-compact": "Compact mode: the sidebar as a column of icons.",
        "sidebar-folder-preview": "Resting the pointer on a closed folder previews its items, most recently used first.",
        "sidebar-space-drawer": "The Space drawer: switch, drag to reorder, or add a Space.",
        "sidebar-guide": "The first-run checklist in the sidebar ticks itself off.",
        "sidebar-selection": "Several tabs selected with Command-click: pin, move, open elsewhere or close them together.",
        "sidebar-clear-asks-first": "Clear names how many tabs it will archive before it acts, and Undo brings them all back.",
        "sidebar-larger-text": "The sidebar at the largest text size.",
        "command-bar-open-with": "Option-Return in the command bar: open in a mini window, another browser or a Chrome profile.",
        "command-bar-typo": "A small typing mistake still finds the tab.",
        "open-with-chooser": "Open a tab in another connected browser or profile.",
        "recent-tabs": "The recent-tab picker: hold the modifier and repeat to walk back through recently used tabs.",
        "diagnostics-log": "The local diagnostics log: no addresses, no titles, never sent anywhere.",
        "settings-command-bar-sources": "Command bar options: typing mistakes, and bookmarks and history through a paired extension.",
        "settings-hand-off": "Hand-off tabs, such as Zoom join links, close themselves a minute after they open.",
    ]

    /// The manifest of a snapshot run: one line per picture.
    static func manifest(for scenes: [SnapshotScene], appearances: [SnapshotAppearance]) -> Data {
        var captures: [[String: String]] = []
        for scene in scenes {
            for appearance in appearances {
                captures.append([
                    "file": "\(scene.name)-\(appearance.rawValue).png",
                    "scene": scene.name,
                    "theme": appearance.rawValue,
                    "description": descriptions[scene.name] ?? scene.name,
                ])
            }
        }
        let manifest: [String: Any] = [
            "generatedBy": "Lifeboat --demo --snapshot (the app's own windows drawn on the demo's invented data)",
            "scale": Int(SnapshotRunner.scale),
            "captures": captures,
        ]
        return (try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }
}
