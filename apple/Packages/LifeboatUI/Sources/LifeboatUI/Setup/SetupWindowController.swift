import AppKit
import LifeboatCore

/// Shows the setup window while setup has never been finished, and closes it when it is.
/// Closing the window by hand before finishing quits nothing and loses nothing: the window comes
/// back at the next launch, and the menu bar item reopens it now.
@MainActor
public final class SetupWindowController {
    public private(set) var flow: SetupFlow?
    public private(set) var window: ManagedWindow?
    /// False keeps the window from taking the keyboard (the snapshot harness and the tests).
    public var activates = true

    private let model: LifeboatModel
    private let system: SystemServices
    private let screens: ScreenGeometry
    private var loop: ObservationLoop?

    public init(model: LifeboatModel, system: SystemServices, screens: ScreenGeometry) {
        self.model = model
        self.system = system
        self.screens = screens
    }

    public func start() {
        loop = ObservationLoop { [weak self] in
            guard let self else { return }
            if self.model.setup.isCompleted { self.close() } else if self.window == nil { self.show() }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        close()
    }

    /// Opens the window (again), at the step where the user left it.
    public func show() {
        guard !model.setup.isCompleted else { return }
        if let window {
            window.show(activates: activates)
            return
        }
        let flow = self.flow ?? SetupFlow(model: model, loginItem: system.loginItem)
        flow.onFinish = { [weak self] in self?.close() }
        self.flow = flow
        let made = ManagedWindow(title: "Set Up Lifeboat", size: SetupView.size, screens: screens) {
            SetupView(flow: flow, model: self.model)
        }
        made.onUserClose = { [weak self] in self?.window = nil }
        window = made
        made.show(activates: activates)
    }

    public func close() {
        window?.close()
        window = nil
    }
}
