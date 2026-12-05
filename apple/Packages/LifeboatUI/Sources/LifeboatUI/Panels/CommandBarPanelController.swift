import AppKit
import LifeboatCore
import SwiftUI

/// The command bar's window: a centred panel that appears over whatever app is in front, takes
/// the keyboard without making Lifeboat the active app, and goes away on Escape or when the user
/// clicks elsewhere. It follows `model.commandBar.isOpen`; opening and closing are the model's.
@MainActor
public final class CommandBarPanelController: NSObject, NSWindowDelegate {
    public let panel: LifeboatPanel
    /// False keeps the panel from taking the keyboard when it shows (the snapshot harness).
    public var takesKeyboard = true

    private let model: LifeboatModel
    private let screens: ScreenGeometry
    private var loop: ObservationLoop?
    private var hosting: PanelHostingView<CommandBarView>?
    /// The display the panel opened on and the top edge it keeps there while its list grows and
    /// shrinks. Taken once when it opens: the panel never moves to another display while the user
    /// types, wherever the pointer goes.
    private var anchor: (screen: NSRect, top: CGFloat)?
    private var isClosing = false

    public init(model: LifeboatModel, screens: ScreenGeometry = .system) {
        self.model = model
        self.screens = screens
        panel = LifeboatPanel(kind: .transient,
                              contentRect: NSRect(x: 0, y: 0, width: CommandBarMetrics.width, height: CommandBarMetrics.fieldHeight))
        super.init()
        panel.delegate = self
        panel.title = "Lifeboat command bar"
        panel.onCancel = { [weak self] in self?.model.closeCommandBar() }
        installContent(increasedContrast: nil)
    }

    public func start() {
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        panel.orderOut(nil)
    }

    public func setIncreasedContrast(_ value: Bool?) {
        installContent(increasedContrast: value)
    }

    private func installContent(increasedContrast: Bool?) {
        let view = CommandBarView(model: model, increasedContrast: increasedContrast)
        if let hosting {
            hosting.rootView = view
        } else {
            let hosting = PanelHostingView(rootView: view)
            hosting.autoresizingMask = [.width, .height]
            panel.contentView = hosting
            self.hosting = hosting
        }
    }

    /// Shows, sizes or hides the panel. Runs by itself whenever the command bar's state changes.
    public func sync() {
        let state = model.commandBar
        guard state.isOpen else {
            anchor = nil
            if panel.isVisible {
                isClosing = true
                panel.orderOut(nil)
                isClosing = false
            }
            return
        }
        let height = CommandBarMetrics.height(for: model)
        let placement = anchor ?? {
            let screen = screens.underPointer()
            return (screen, screen.maxY - (screen.height * 0.2).rounded())
        }()
        anchor = placement
        let (screen, top) = placement
        let frame = NSRect(x: (screen.midX - CommandBarMetrics.width / 2).rounded(), y: top - height,
                           width: CommandBarMetrics.width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible {
            panel.takesKeyboard = takesKeyboard
            if takesKeyboard {
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
        }
    }

    /// Clicking anywhere else closes the command bar, with nothing else done.
    public func windowDidResignKey(_ notification: Notification) {
        guard !isClosing, takesKeyboard else { return }
        model.closeCommandBar()
    }
}
