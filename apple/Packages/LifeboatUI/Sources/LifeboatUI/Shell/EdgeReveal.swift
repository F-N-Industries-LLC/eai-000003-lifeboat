import AppKit
import LifeboatCore

/// Shows the sidebar when the pointer rests on the edge of the screen (build document X5 item 8),
/// as an option that is off until the user turns it on. Following the pointer while another app
/// is in front needs Accessibility access; nothing is watched until it is given. The sidebar it
/// showed hides again when the pointer moves well away from it.
@MainActor
public final class EdgeRevealController {
    /// How long the pointer must rest on the edge.
    public var restDelay: TimeInterval = 0.3
    /// How close to the edge counts as on it, in points.
    public var edgeWidth: CGFloat = 2
    /// How far the pointer may stray from a sidebar the edge showed before it hides again.
    public var leaveMargin: CGFloat = 48

    /// True while the edge, not the user, is what shows the sidebar.
    public private(set) var isRevealed = false
    /// True while the pointer is being followed.
    public var isWatching: Bool { monitors.isEmpty == false || isWatchingForTests }

    private let model: LifeboatModel
    private let sidebar: SidebarPanelController
    private let trust: any AccessibilityTrust
    private let screens: ScreenGeometry
    private var loop: ObservationLoop?
    private var monitors: [Any] = []
    private var rest: Task<Void, Never>?
    private var trustPoll: Task<Void, Never>?
    private var isWatchingForTests = false
    private var lastPoint: NSPoint?
    /// False for the tests: the decision is driven through `pointerMoved(to:)` instead.
    private let installsMonitors: Bool

    public init(model: LifeboatModel, sidebar: SidebarPanelController, trust: any AccessibilityTrust,
                screens: ScreenGeometry = .system, installsMonitors: Bool = true) {
        self.model = model
        self.sidebar = sidebar
        self.trust = trust
        self.screens = screens
        self.installsMonitors = installsMonitors
    }

    public func start() {
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        trustPoll?.cancel()
        trustPoll = nil
        unwatch()
    }

    /// The option is on, the sidebar feature is on, and access is there.
    public var isWanted: Bool {
        model.sidebarComfort.edgeReveal && model.isEnabled(.sidebar)
    }

    func sync() {
        guard isWanted else {
            trustPoll?.cancel()
            trustPoll = nil
            unwatch()
            return
        }
        guard trust.isTrusted else {
            unwatch()
            // Access is given in System Settings, outside Lifeboat: look now and then until it is.
            if trustPoll == nil {
                trustPoll = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard let self, !Task.isCancelled else { return }
                        if self.trust.isTrusted {
                            self.trustPoll = nil
                            self.sync()
                            return
                        }
                    }
                }
            }
            return
        }
        trustPoll?.cancel()
        trustPoll = nil
        watch()
    }

    private func watch() {
        guard !isWatching else { return }
        guard installsMonitors else {
            isWatchingForTests = true
            return
        }
        let handler: (NSEvent) -> Void = { [weak self] _ in
            let point = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.pointerMoved(to: point) }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { event in
            handler(event)
            return event
        }) {
            monitors.append(local)
        }
    }

    private func unwatch() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        isWatchingForTests = false
        rest?.cancel()
        rest = nil
    }

    /// Which edge reveals the sidebar: the right one for a sidebar docked on the right, else the left.
    private var revealsOnRight: Bool { model.settings.sidebarMode == .dockedRight }

    /// The pointer is at `point`, in AppKit screen coordinates.
    public func pointerMoved(to point: NSPoint) {
        guard isWatching else { return }
        lastPoint = point
        if isRevealed {
            if !model.isSidebarVisible {
                isRevealed = false
            } else if !sidebar.panel.frame.insetBy(dx: -leaveMargin, dy: -leaveMargin).contains(point), !isOnEdge(point) {
                isRevealed = false
                model.setSidebarVisible(false)
            }
            return
        }
        guard !model.isSidebarVisible else {
            rest?.cancel()
            rest = nil
            return
        }
        if isOnEdge(point) {
            guard rest == nil else { return }
            rest = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((self?.restDelay ?? 0.3) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.rest = nil
                guard self.isOnEdge(self.lastPoint ?? point), !self.model.isSidebarVisible else { return }
                self.isRevealed = true
                self.model.setSidebarVisible(true)
            }
        } else {
            rest?.cancel()
            rest = nil
        }
    }

    private func isOnEdge(_ point: NSPoint) -> Bool {
        let frames = screens.visibleFrames()
        guard let screen = frames.first(where: { $0.insetBy(dx: -1, dy: -1).contains(point) }) else { return false }
        return revealsOnRight ? point.x >= screen.maxX - edgeWidth : point.x <= screen.minX + edgeWidth
    }
}
