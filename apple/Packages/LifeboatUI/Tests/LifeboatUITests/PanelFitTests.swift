import AppKit
import BrowserDriverKit
@testable import LifeboatCore
import SwiftUI
import Testing
@testable import LifeboatUI

/// The windows with a fixed size keep their margins. When a view inside one asks for more room
/// than the window has (a control held at an ideal width by `.fixedSize()`, say), SwiftUI lays
/// the content out wider than the window and centres it, and the padding is what disappears off
/// both edges. That is how the Space editor lost its 24 pt margins. Each window's real content is
/// offered the window's size here, and must not ask for more.
@Suite("Windows fit their content")
@MainActor
struct PanelFitTests {
    /// The size `content` takes when offered `size`. Larger than `size` means it overflows.
    static func needed(_ content: some View, in size: NSSize) -> CGSize {
        NSHostingController(rootView: content).sizeThatFits(in: size)
    }

    static func expectFits(_ content: some View, in size: NSSize, _ what: String,
                           sourceLocation: SourceLocation = #_sourceLocation) {
        let needed = needed(content, in: size)
        #expect(needed.width <= size.width + 0.5 && needed.height <= size.height + 0.5,
                "\(what) needs \(Int(needed.width.rounded())) x \(Int(needed.height.rounded())) pt but its window is \(Int(size.width)) x \(Int(size.height))",
                sourceLocation: sourceLocation)
    }

    /// The scenes that show a panel or one of the fixed windows beside the panels.
    static let scenePrefixes = ["space-editor", "space-picker", "mini-window-search", "mini-window-open-in-space", "archive",
                                "import-", "backup-", "setup-", "settings-", "diagnostics-log"]

    @Test("every panel the router shows, and setup, settings and the import windows, fit their size in every state the snapshots show")
    func everyWindowFits() async throws {
        var panelsSeen = Set<PanelKind>()
        var windowsSeen = Set<String>()
        let scenes = SnapshotScenes.all.filter { scene in Self.scenePrefixes.contains { scene.name.hasPrefix($0) } }
        #expect(scenes.count >= 30)
        for scene in scenes {
            try await withStage(scene.options) { stage in
                _ = try await scene.prepare(stage)
                await stage.settle()
                let controller = stage.controller
                let model = stage.model

                if let panel = controller.panels.showing, let presentation = controller.panels.presentation(for: panel) {
                    panelsSeen.insert(PanelKind(panel))
                    Self.expectFits(presentation.content, in: presentation.size, "\(scene.name): the \(PanelKind(panel)) panel")
                }
                if let flow = controller.setupWindow.flow, controller.setupWindow.window?.isVisible == true {
                    windowsSeen.insert("setup")
                    Self.expectFits(SetupView(flow: flow, model: model), in: SetupView.size, "\(scene.name): setup")
                }
                if controller.settings.window?.isVisible == true {
                    windowsSeen.insert("settings")
                    let view = SettingsView(context: controller.settings.context)
                    Self.expectFits(view, in: SettingsView.size, "\(scene.name): settings")
                    Self.expectFits(view, in: SettingsView.minimumSize, "\(scene.name): settings at its smallest")
                }
                switch controller.auxiliary.showing {
                case .bookmarksImport?, .searchSpacesImport?:
                    windowsSeen.insert("sidebar import")
                    let kind: SidebarImportKind = controller.auxiliary.showing == .bookmarksImport ? .bookmarks : .searchSpaces
                    Self.expectFits(SidebarImportView(model: model, imports: controller.imports, kind: kind),
                                    in: SidebarImportView.size, "\(scene.name): import")
                case .diagnosticsLog?:
                    windowsSeen.insert("diagnostics log")
                    Self.expectFits(DiagnosticsLogView(model: model), in: DiagnosticsLogView.size, "\(scene.name): diagnostics log")
                case nil:
                    break
                }
            }
        }

        // The pickers and the mini window's search field have no scene of their own in some
        // states; they are measured straight from the router.
        try await withStage(.snapshot) { stage in
            let router = stage.controller.panels
            let model = stage.model
            let space = try #require(model.spaces.first)
            var tab: TabRef?
            for row in model.sidebar.open { if case .live(let ref) = row.source { tab = ref; break } }
            let ref = try #require(tab)
            let panels: [Panel] = [.archive, .spaceEditor(space.id), .spacePicker(.moveTab(ref)), .tabPicker(.splitWith(ref)),
                                   .miniWindowSearch, .arcImport, .backupExport, .backupImport]
            for panel in panels {
                let presentation = try #require(router.presentation(for: panel), "\(PanelKind(panel)) is not registered")
                panelsSeen.insert(PanelKind(panel))
                Self.expectFits(presentation.content, in: presentation.size, "the \(PanelKind(panel)) panel")
            }
        }

        // Every kind of panel the router can show was measured.
        #expect(panelsSeen == Set(PanelKind.allCases).subtracting([.settings]))
        #expect(windowsSeen == ["setup", "settings", "sidebar import", "diagnostics log"])
    }

    @Test("the pairing question fits its window, with the longest browser name and a profile")
    func pairingPromptFits() async throws {
        try await withWorld(.bare) { world in
            let request = PairingRequest(id: UUID(), browser: .chromeCanary, browserName: "Google Chrome Canary",
                                         profileHint: "someone.with.a.long.name@example.com", extensionVersion: "1.0.0",
                                         question: "Pair Lifeboat with its extension in Google Chrome Canary?")
            Self.expectFits(PairingPromptView(request: request, model: world.model), in: PairingPromptView.size, "the pairing question")
        }
    }

    @Test("the check catches content held wider than its window")
    func catchesOverflow() {
        let sentence = "A sentence long enough that, held on one line at its ideal width, it is wider than the window."
        let held = VStack(alignment: .leading) { Text(sentence).fixedSize() }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        #expect(Self.needed(held, in: NSSize(width: 400, height: 300)).width > 400)

        let given = VStack(alignment: .leading) { Text(sentence).frame(maxWidth: .infinity, alignment: .leading) }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        #expect(Self.needed(given, in: NSSize(width: 400, height: 300)) == CGSize(width: 400, height: 300))
    }
}
