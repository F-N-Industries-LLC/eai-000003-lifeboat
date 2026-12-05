import AppKit
import BrowserDrivers
import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// Where docking stands, observable.
@MainActor
@Observable
public final class DockingStatus {
    public internal(set) var docking: SidebarPanelController.Docking = .floating
}

/// The sidebar's window. It floats where the user put it, or docks to the left or right edge of
/// the browser window and follows it as it moves, resizes, is minimised and comes back. It shows
/// and hides with the model's `isSidebarVisible`, remembers its size and position per mode, and
/// asks for Accessibility access only when docking is turned on, after one sentence saying why.
@MainActor
public final class SidebarPanelController: NSObject, NSWindowDelegate {
    /// Where docking stands.
    public enum Docking: Equatable, Sendable {
        case floating
        /// Docking was chosen and Accessibility access has not been given: the sidebar floats and
        /// shows the sentence that explains the request. `asked` is true once macOS has been asked.
        case needsAccess(asked: Bool)
        /// Docked and following a browser window.
        case docked
        /// Docked, but the browser has no window to sit beside right now; the sidebar is hidden.
        case waitingForWindow
    }

    public let panel: LifeboatPanel
    public let state: SidebarViewState
    public private(set) var docking: Docking = .floating
    /// `docking`, for views that redraw when it changes (the settings window).
    public let dockingStatus = DockingStatus()
    /// Called when `docking` changes.
    public var onDockingChange: (@MainActor (Docking) -> Void)?

    private let model: LifeboatModel
    private let follower: any WindowFollower
    private let frames: PanelFrameStore
    private let screens: ScreenGeometry
    /// The process of a browser, when it is running.
    private let processIdentifier: @MainActor (BrowserID) -> Int32?
    private var loop: ObservationLoop?
    private var followTask: Task<Void, Never>?
    private var followedBrowser: BrowserID?
    private var accessPoll: Task<Void, Never>?
    private var scrollMonitor: Any?
    private var hosting: PanelHostingView<SidebarView>?
    private var isApplyingFrame = false
    private var lastBrowserFrame: WindowFrame?
    private var increasedContrast: Bool?

    public static let accessExplanation =
        "To dock beside your browser window and follow it, Lifeboat needs Accessibility access. It only reads where the window is."
    public static let accessWaiting =
        "Switch Lifeboat on under Accessibility in System Settings. The sidebar docks as soon as you do."
    static let floatingFrameKey = "sidebar.floating"

    public init(model: LifeboatModel, follower: any WindowFollower, screens: ScreenGeometry = .system,
                state: SidebarViewState? = nil,
                processIdentifier: @escaping @MainActor (BrowserID) -> Int32? = SidebarPanelController.runningProcess) {
        self.model = model
        self.follower = follower
        self.screens = screens
        self.frames = PanelFrameStore(store: model.store)
        self.state = state ?? SidebarViewState(model: model)
        self.processIdentifier = processIdentifier
        panel = LifeboatPanel(kind: .sidebar, contentRect: NSRect(x: 0, y: 0, width: model.sidebarWidth, height: 720))
        super.init()
        panel.delegate = self
        panel.title = "Lifeboat"
        panel.setAccessibilityTitle("Lifeboat sidebar")
        installContent()
    }

    /// The process of an installed browser, looked up by its bundle identifier.
    public static let runningProcess: @MainActor (BrowserID) -> Int32? = { browser in
        guard let entry = BrowserCatalogEntry.entry(for: browser) else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: entry.bundleIdentifier).first?.processIdentifier
    }

    // MARK: Starting and stopping

    /// Starts following the model: visibility, mode, width, and the active Space's browser.
    /// - Parameter monitorsScrolling: false leaves out the scroll monitor that turns a two-finger
    ///   swipe into a Space switch (the snapshot harness has no events to monitor).
    public func start(monitorsScrolling: Bool = true) {
        if monitorsScrolling, scrollMonitor == nil {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.panel else { return event }
                return self.handleScroll(event) ? nil : event
            }
        }
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        stopFollowing()
        accessPoll?.cancel()
        accessPoll = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        panel.orderOut(nil)
    }

    /// Forces the increased-contrast look (for the snapshot harness); nil follows the system.
    public func setIncreasedContrast(_ value: Bool?) {
        increasedContrast = value
        installContent()
    }

    // MARK: Following the model

    /// Brings the window in line with the model. Runs by itself whenever something it reads changes.
    public func sync() {
        let mode = model.settings.sidebarMode
        let enabled = model.isEnabled(.sidebar)
        let visible = model.isSidebarVisible && enabled
        let width = effectiveWidth
        applyWidthLimits()
        let browser = model.activeSpace?.homeBrowser
        let isRunning = browser.flatMap { id in model.connections.first { $0.id == id } }?.isRunning ?? false

        guard visible else {
            stopFollowing()
            accessPoll?.cancel()
            panel.orderOut(nil)
            return
        }

        switch mode {
        case .floating:
            stopFollowing()
            accessPoll?.cancel()
            setDocking(.floating)
            applyFloatingFrame(width: width)
            show()
        case .dockedLeft, .dockedRight:
            guard follower.accessibilityStatus() == .trusted else {
                stopFollowing()
                if case .needsAccess = docking {} else { setDocking(.needsAccess(asked: false)) }
                applyFloatingFrame(width: width)
                show()
                return
            }
            accessPoll?.cancel()
            guard let browser, isRunning, let pid = processIdentifier(browser) else {
                stopFollowing()
                setDocking(.waitingForWindow)
                panel.orderOut(nil)
                return
            }
            if followedBrowser != browser || followTask == nil {
                follow(browser: browser, pid: pid)
            } else if let frame = lastBrowserFrame {
                place(beside: frame)
            }
        }
    }

    /// The sidebar's width now: the user's, or the narrow column of the icons-only sidebar.
    public var effectiveWidth: CGFloat {
        model.sidebarComfort.isCompact ? CompactSidebarBody.width : CGFloat(model.sidebarWidth)
    }

    /// The icons-only sidebar has one width; the full one can be resized between its limits.
    private func applyWidthLimits() {
        let compact = model.sidebarComfort.isCompact
        let minimum = compact ? CompactSidebarBody.width : CGFloat(SidebarDocking.minimumWidth)
        let maximum = compact ? CompactSidebarBody.width : CGFloat(SidebarDocking.maximumWidth)
        if panel.minSize.width != minimum { panel.minSize = NSSize(width: minimum, height: 320) }
        if panel.maxSize.width != maximum { panel.maxSize = NSSize(width: maximum, height: 10_000) }
    }

    /// The docked frame beside a browser window, in the drivers' coordinates, for the width in use.
    private func dockedWindowFrame(beside window: WindowFrame) -> WindowFrame? {
        guard model.sidebarComfort.isCompact else {
            return SidebarDocking.frame(beside: window, mode: model.settings.sidebarMode, width: model.sidebarWidth)
        }
        let width = Double(CompactSidebarBody.width)
        switch model.settings.sidebarMode {
        case .floating: return nil
        case .dockedLeft: return WindowFrame(x: window.x - width, y: window.y, width: width, height: window.height)
        case .dockedRight: return WindowFrame(x: window.x + window.width, y: window.y, width: width, height: window.height)
        }
    }

    private func setDocking(_ value: Docking) {
        guard docking != value else { return }
        docking = value
        dockingStatus.docking = value
        installContent()
        onDockingChange?(value)
    }

    private func show() {
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    // MARK: Content

    private func installContent() {
        var chrome = SidebarChrome()
        chrome.increasedContrast = increasedContrast
        switch docking {
        case .needsAccess(let asked):
            chrome.notice = SidebarChrome.Notice(
                message: asked ? Self.accessWaiting : Self.accessExplanation,
                actionTitle: asked ? "Open System Settings" : "Continue",
                declineTitle: "Keep Floating")
            chrome.onNoticeAction = { [weak self] in self?.continueWithAccess() }
            chrome.onNoticeDecline = { [weak self] in self?.declineAccess() }
        default:
            break
        }
        let view = SidebarView(state: state, chrome: chrome, shape: .panel)
        if let hosting {
            hosting.rootView = view
        } else {
            let hosting = PanelHostingView(rootView: view)
            hosting.autoresizingMask = [.width, .height]
            panel.contentView = hosting
            self.hosting = hosting
        }
    }

    // MARK: Accessibility access, asked only when docking is turned on

    /// The user read the sentence and chose to go on: macOS is asked now. If access is there at
    /// once the sidebar docks; if not, the notice points at System Settings and the sidebar docks
    /// by itself when the switch is turned on.
    public func continueWithAccess() {
        guard case .needsAccess(let asked) = docking else { return }
        if asked {
            model.environment.openSystemURL(SystemSettingsPane.accessibility.url)
        } else if follower.requestAccessibility() == .trusted {
            sync()
            return
        } else {
            setDocking(.needsAccess(asked: true))
        }
        accessPoll?.cancel()
        accessPoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.follower.accessibilityStatus() == .trusted {
                    self.sync()
                    return
                }
            }
        }
    }

    /// The user would rather not: the sidebar goes back to floating and nothing is asked.
    public func declineAccess() {
        accessPoll?.cancel()
        Task { await model.run { try self.model.setSidebarMode(.floating) } }
    }

    // MARK: Docking

    private func follow(browser: BrowserID, pid: Int32) {
        stopFollowing()
        followedBrowser = browser
        let stream = follower.follow(processIdentifier: pid, target: .focusedWindow)
        followTask = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { return }
                self.handle(event)
            }
        }
    }

    private func stopFollowing() {
        followTask?.cancel()
        followTask = nil
        followedBrowser = nil
        lastBrowserFrame = nil
    }

    /// One report from the window follower.
    func handle(_ event: WindowFollowEvent) {
        switch event {
        case .attached(let frame), .moved(let frame), .resized(let frame), .restored(let frame):
            place(beside: frame)
        case .focusedWindowChanged(let frame, _):
            if let frame { place(beside: frame) } else { hideWhileDocked() }
        case .minimized, .closed:
            hideWhileDocked()
        case .stopped(let reason):
            followTask = nil
            lastBrowserFrame = nil
            switch reason {
            case .notTrusted:
                setDocking(.needsAccess(asked: false))
                sync()
            case .processGone, .windowNotFound:
                hideWhileDocked()
            }
        }
    }

    private func hideWhileDocked() {
        lastBrowserFrame = nil
        setDocking(.waitingForWindow)
        panel.orderOut(nil)
    }

    /// Puts the sidebar against the browser window's edge.
    private func place(beside browserFrame: WindowFrame) {
        lastBrowserFrame = browserFrame
        guard let docked = dockedWindowFrame(beside: browserFrame) else { return }
        var rect = screens.appKitRect(from: docked)
        // With no room beside the window (it touches the screen's edge), the sidebar sits over
        // the window's own edge rather than off the screen.
        let visible = screens.visibleFrames()
        if let screen = visible.first(where: { $0.intersects(screens.appKitRect(from: browserFrame)) }) ?? visible.first {
            if rect.minX < screen.minX { rect.origin.x = screen.minX }
            if rect.maxX > screen.maxX { rect.origin.x = screen.maxX - rect.width }
        }
        setDocking(.docked)
        isApplyingFrame = true
        panel.styleMask.remove(.resizable)
        panel.setFrame(rect, display: true)
        isApplyingFrame = false
        if model.isSidebarVisible { show() }
    }

    /// The docked sidebar's frame for a browser frame, for tests and the snapshot harness.
    public func dockedFrame(beside browserFrame: WindowFrame) -> NSRect? {
        dockedWindowFrame(beside: browserFrame).map(screens.appKitRect(from:))
    }

    // MARK: Floating

    private func applyFloatingFrame(width: CGFloat) {
        panel.styleMask.insert(.resizable)
        let visible = screens.visibleFrames()
        var frame = frames.frame(for: Self.floatingFrameKey, fittingIn: visible) ?? defaultFloatingFrame(width: width)
        frame.size.width = width
        guard frame != panel.frame else { return }
        isApplyingFrame = true
        panel.setFrame(frame, display: true)
        isApplyingFrame = false
    }

    private func defaultFloatingFrame(width: CGFloat) -> NSRect {
        let screen = screens.visibleFrames().first ?? NSRect(x: 0, y: 0, width: 1440, height: 860)
        let height = min(760, screen.height - 80)
        return NSRect(x: screen.minX + 24, y: screen.maxY - height - 40, width: width, height: height)
    }

    public func windowDidMove(_ notification: Notification) {
        rememberFloatingFrame()
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        rememberFloatingFrame()
    }

    public func windowDidResize(_ notification: Notification) {
        guard !isApplyingFrame, model.settings.sidebarMode == .floating, !panel.inLiveResize else { return }
        rememberFloatingFrame()
    }

    /// A floating sidebar that the user moved or resized is remembered, and its width becomes the
    /// sidebar's width for every mode.
    private func rememberFloatingFrame() {
        guard !isApplyingFrame, docking != .docked, model.settings.sidebarMode == .floating || docking != .floating else { return }
        frames.save(panel.frame, for: Self.floatingFrameKey)
        // The narrow column of the icons-only sidebar is not the user's chosen width.
        guard !model.sidebarComfort.isCompact else { return }
        let width = Double(panel.frame.width)
        if abs(width - model.sidebarWidth) >= 1 { model.setSidebarWidth(width) }
    }

    // MARK: Swiping between Spaces

    private func handleScroll(_ event: NSEvent) -> Bool {
        let phase: SpaceSwipeRecognizer.Phase?
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            phase = .began
        } else if event.phase.contains(.changed) {
            phase = .changed
        } else if event.phase.contains(.ended) {
            phase = .ended
        } else if event.phase.contains(.cancelled) {
            phase = .cancelled
        } else {
            phase = nil
        }
        return state.handleScroll(phase: phase, isMomentum: !event.momentumPhase.isEmpty,
                                  deltaX: Double(event.scrollingDeltaX), deltaY: Double(event.scrollingDeltaY),
                                  isPrecise: event.hasPreciseScrollingDeltas, at: event.timestamp)
    }
}
