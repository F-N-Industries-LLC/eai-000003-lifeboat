import AppKit
import LifeboatCore

/// Shows the import windows the model asks for through `auxiliaryPanel` (build document X2):
/// a bookmarks file and a search-spaces file. They sit beside whatever `panel` shows.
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

    /// The panels this controller draws. The diagnostics log is left to its own window.
    static func handles(_ panel: AuxiliaryPanel) -> Bool {
        switch panel {
        case .bookmarksImport, .searchSpacesImport: return true
        case .diagnosticsLog: return false
        }
    }

    func sync() {
        let wanted = model.auxiliaryPanel.flatMap { Self.handles($0) ? $0 : nil }
        guard wanted != showing else { return }
        close()
        guard let wanted else { return }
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

    private func close() {
        window?.close()
        window = nil
        showing = nil
    }
}
