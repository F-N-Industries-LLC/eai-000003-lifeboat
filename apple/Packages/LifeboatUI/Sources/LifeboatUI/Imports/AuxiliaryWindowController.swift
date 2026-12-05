import AppKit
import LifeboatCore

/// Shows the windows the model asks for through `auxiliaryPanel`: the bookmarks and
/// search-spaces imports (build document X2) and the diagnostics log (X9 item 8). They sit
/// beside whatever `panel` shows.
@MainActor
public final class AuxiliaryWindowController {
    public private(set) var window: ManagedWindow?
    public private(set) var showing: AuxiliaryPanel?
    public var activates = true

    private let model: LifeboatModel
    private let imports: ImportCoordinator
    private let screens: ScreenGeometry
    private var loop: ObservationLoop?

    public init(model: LifeboatModel, imports: ImportCoordinator, screens: ScreenGeometry) {
        self.model = model
        self.imports = imports
        self.screens = screens
    }

    public func start() {
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        close()
    }

    /// The panels this controller draws: all of them.
    static func handles(_ panel: AuxiliaryPanel) -> Bool {
        switch panel {
        case .bookmarksImport, .searchSpacesImport, .diagnosticsLog: return true
        }
    }

    func sync() {
        let wanted = model.auxiliaryPanel.flatMap { Self.handles($0) ? $0 : nil }
        guard wanted != showing else { return }
        close()
        guard let wanted else { return }
        if wanted == .diagnosticsLog {
            showDiagnostics()
            return
        }
        let kind: SidebarImportKind = wanted == .bookmarksImport ? .bookmarks : .searchSpaces
        let title = kind == .bookmarks ? "Import Bookmarks" : "Import Spaces from Search"
        let model = self.model
        let imports = self.imports
        let made = ManagedWindow(title: title, size: SidebarImportView.size, screens: screens) {
            SidebarImportView(model: model, imports: imports, kind: kind)
        }
        made.onUserClose = { [weak self] in
            self?.window = nil
            self?.showing = nil
            imports.closeSidebarImport()
        }
        window = made
        showing = wanted
        made.show(activates: activates)
    }

    private func showDiagnostics() {
        let model = self.model
        let made = ManagedWindow(title: "Diagnostics Log", size: DiagnosticsLogView.size, resizable: true,
                                 minimumSize: NSSize(width: 520, height: 320), frameKey: "diagnosticsLog",
                                 frames: PanelFrameStore(store: model.store), screens: screens) {
            DiagnosticsLogView(model: model)
        }
        made.onUserClose = { [weak self] in
            self?.window = nil
            self?.showing = nil
            model.dismissAuxiliaryPanel()
        }
        window = made
        showing = .diagnosticsLog
        made.show(activates: activates)
    }

    private func close() {
        window?.close()
        window = nil
        showing = nil
    }
}
