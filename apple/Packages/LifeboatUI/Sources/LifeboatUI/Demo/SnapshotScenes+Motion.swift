import AppKit
import BrowserDriverKit
import LifeboatCore

// Motion sequences for the short marketing videos (marketing/video). Each sequence is a run of
// scenes named `motion-<sequence>-NN`; scene NN brings a fresh demo world through the first NN
// steps of the same user actions (typing one more letter, switching to the next Space, confirming
// the import), so the frames, played in order, are the app's own windows changing as a user
// drives them. Nothing is drawn by hand: every frame is what the views draw.
//
// These scenes are not in `SnapshotScenes.all`, so a plain `--snapshot` run and the marketing
// captures (marketing/captures/mac) are unchanged. Ask for them by prefix:
//
//   Lifeboat --demo --snapshot <directory> --only motion-

extension SnapshotScenes {
    /// Every motion frame, in sequence order. Selected only by an explicit `--only motion-…` filter.
    public static var motion: [SnapshotScene] {
        motionCommandBar + motionSpaces + motionArcImport + motionClear + motionAutoArchive
            + motionArchiveSearch + motionCompact + motionMiniWindow
    }

    /// `motion-<sequence>-01`, `-02`, …: one scene per step, numbered from 1.
    static func motionSequence(_ sequence: String, steps: Int, options: DemoWorld.Options = .snapshot,
                               _ prepare: @escaping @MainActor @Sendable (SnapshotStage, Int) async throws -> SnapshotSubject)
        -> [SnapshotScene] {
        (1...steps).map { step in
            SnapshotScene(String(format: "motion-%@-%02d", sequence, step), options: options) { stage in
                try await prepare(stage, step)
            }
        }
    }

    /// The command bar as a query is typed into it one keystroke at a time, through the same call
    /// a keystroke in the search field makes.
    static func typing(_ sequence: String, _ query: String, then extra: (@MainActor @Sendable (SnapshotStage) async throws -> Void)? = nil)
        -> [SnapshotScene] {
        let letters = Array(query)
        let steps = letters.count + 1 + (extra == nil ? 0 : 1)
        return motionSequence(sequence, steps: steps) { stage, step in
            await stage.model.openCommandBar()
            let typed = min(step - 1, letters.count)
            for count in stride(from: 1, through: typed, by: 1) {
                stage.model.setCommandBarQuery(String(letters.prefix(count)))
            }
            if step > letters.count + 1, let extra { try await extra(stage) }
            await stage.settle()
            return .window(stage.controller.commandBar.panel)
        }
    }

    static var motionCommandBar: [SnapshotScene] {
        // A pinned tab in a nested folder, then an archived draft of it.
        typing("command-q3", "q3 bud")
            // Open tabs in Safari and Chrome, a pinned folder in another Space, and the archive.
            + typing("command-lisbon", "lisbon")
            // Option-Return on the result: open it in another browser, profile or a mini window.
            + typing("command-open-with", "launch") { stage in
                _ = try stage.model.beginCommandBarOpenWith()
            }
            // One letter wrong still finds it.
            + typing("command-typo", "sprnit board")
    }

    /// Switching Space: Work, Personal, Side Project, Reading. The sidebar shows only that Space's
    /// tabs and takes its colour.
    static var motionSpaces: [SnapshotScene] {
        let order = ["Work", "Personal", "Side Project", "Reading"]
        return motionSequence("spaces", steps: order.count) { stage, step in
            for name in order.prefix(step).dropFirst() { try await show(name, in: stage) }
            return sidebarWindow(stage)
        }
    }

    /// An Arc user's first minutes: an empty sidebar, the import preview of their Arc sidebar file,
    /// the summary, then the sidebar holding the imported Spaces, one after the other.
    static var motionArcImport: [SnapshotScene] {
        let imported = ["Studio", "Home", "Research"]
        return motionSequence("arc-import", steps: 3 + imported.count, options: .bare) { stage, step in
            switch step {
            case 1:
                return sidebarWindow(stage)
            case 2, 3:
                try stage.world.placeArcSidebar()
                try await stage.model.perform(CommandCatalog.ID.arcImportStart)
                await stage.settle()
                if step == 3 { await stage.controller.imports.confirmArcImport() }
                await stage.settle()
                return try panelWindow(stage)
            default:
                try stage.world.placeArcSidebar()
                try await stage.model.perform(CommandCatalog.ID.arcImportStart)
                await stage.settle()
                await stage.controller.imports.confirmArcImport()
                await stage.settle()
                stage.controller.imports.closeArcImport()
                try await show(imported[step - 4], in: stage)
                return sidebarWindow(stage)
            }
        }
    }

    /// Clear: it names how many tabs it will archive, then archives them with Undo on offer.
    static var motionClear: [SnapshotScene] {
        motionSequence("clear", steps: 3) { stage, step in
            if step >= 2 { _ = await stage.sidebar.clear() }
            if step >= 3 { await stage.sidebar.confirmClear() }
            await stage.settle()
            await SnapshotRunner.turnRunLoop(for: 0.4)
            return sidebarWindow(stage)
        }
    }

    /// Auto-archive: thirteen hours pass (the Work Space archives after twelve), the check runs,
    /// the idle tabs leave the sidebar, and the archive has them.
    static var motionAutoArchive: [SnapshotScene] {
        motionSequence("auto-archive", steps: 3) { stage, step in
            if step >= 2 {
                stage.world.clock.advance(by: 13 * 3600)
                try await stage.model.perform(CommandCatalog.ID.archiveRunCheck)
                await stage.settle()
            }
            if step == 3 {
                stage.model.showPanel(.archive)
                await stage.model.reloadArchive()
                return try await routedWindow(stage)
            }
            return sidebarWindow(stage)
        }
    }

    /// The archive window as a search is typed into it.
    static var motionArchiveSearch: [SnapshotScene] {
        let query = Array("lisbon")
        return motionSequence("archive-search", steps: query.count + 1) { stage, step in
            stage.model.showPanel(.archive)
            await stage.model.reloadArchive()
            for count in stride(from: 1, through: step - 1, by: 1) {
                await stage.model.setArchiveSearch(text: String(query.prefix(count)))
            }
            return try await routedWindow(stage)
        }
    }

    /// The sidebar switching to icons only and back.
    static var motionCompact: [SnapshotScene] {
        motionSequence("compact", steps: 2) { stage, step in
            try stage.model.setCompactSidebar(step == 2)
            await stage.settle()
            return sidebarWindow(stage)
        }
    }

    /// A link from another app opens in a mini window; Open in Space sends it to Work, where it
    /// becomes an ordinary tab in the sidebar.
    static var motionMiniWindow: [SnapshotScene] {
        motionSequence("mini-window", steps: 4) { stage, step in
            if step == 1 { return sidebarWindow(stage) }
            _ = try await openDemoMiniWindow(stage)
            switch step {
            case 2:
                guard let bar = stage.controller.miniWindowBar.panel else { throw SceneError.missing("mini window bar") }
                return .window(bar)
            case 3:
                try await stage.model.perform(CommandCatalog.ID.miniWindowOpenInSpace)
                await stage.settle()
                return try panelWindow(stage)
            default:
                try await stage.model.openMiniWindowInSpace(space: try space("Work", in: stage).id)
                stage.model.dismissPanel()
                await stage.settle()
                return sidebarWindow(stage)
            }
        }
    }
}
