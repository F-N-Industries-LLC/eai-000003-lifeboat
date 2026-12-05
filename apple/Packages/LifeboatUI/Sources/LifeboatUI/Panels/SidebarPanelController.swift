import AppKit
import BrowserDrivers
import BrowserDriverKit
import LifeboatCore
import os
import QuartzCore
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
///
/// Docked, it follows the window frame by frame: the follower samples the window at the display's
/// rate while it moves and calls back on the main thread, and each frame costs one
/// `setFrameOrigin` (no layout) unless the size changed. It sits on the display that shows most of
/// the browser window, inside that display's usable area. With "make room" on (the default) it
/// attaches: the browser window is moved and narrowed by the sidebar's width so the two fill the
/// space the browser had, and it gets its room back when the sidebar undocks.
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
    private var following: (any WindowFollowing)?
    private var followedBrowser: BrowserID?
    private var accessPoll: Task<Void, Never>?
    private var scrollMonitor: Any?
    private var hosting: PanelHostingView<SidebarView>?
    private var isApplyingFrame = false
    private var lastBrowserFrame: WindowFrame?
    /// True while the focus is on a mini window of the docked browser: the follower then reports
    /// that window, and the sidebar stays beside the Space's window instead of going after it.
    private var followsMiniWindow = false
    private var increasedContrast: Bool?
    /// Browser windows this sidebar moved to make room, by the follower's window number. Memory only.
    private var attachments: [Int: Attachment] = [:]
    /// The side the attachments were made for.
    private var attachedMode: SidebarMode?
    /// While the user drags the docked sidebar: the browser window goes with it.
    private var sidebarDrag: SidebarDrag?
    private var terminationObserver: (any NSObjectProtocol)?
    /// Other apps coming forward, hiding and showing: the docked sidebar stacks with its browser.
    private var workspaceObservers: [any NSObjectProtocol] = []
    /// The frontmost app's process, and whether an app is hidden; replaceable for the tests.
    var frontmostProcess: @MainActor () -> Int32? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var isProcessHidden: @MainActor (Int32) -> Bool = { pid in NSRunningApplication(processIdentifier: pid)?.isHidden ?? false }
    private var trace = DockTrace()

    /// Whether a browser window is ordinary (not Private or Incognito, which the drivers never
    /// report): true only when the browser's last snapshot has a window at that frame.
    private let isOrdinaryWindow: @MainActor (BrowserID, WindowFrame) -> Bool
    /// Seconds, monotonic.
    private let now: @MainActor () -> Double

    /// Space between the sidebar and an attached browser window, in points (0 to 12).
    var attachGap: Double = 0
    /// The narrowest an attached browser window is made; with less room the sidebar overlaps it.
    static let minimumBrowserWidth = 600.0
    /// After moving a window, how long a different frame from it is taken as the browser's own
    /// adjustment (a minimum width, a rounding) rather than the user's: adopted once, not fought.
    static let adjustmentWindow = 1.0

    public static let accessExplanation =
        "To dock beside your browser window and follow it, Lifeboat needs Accessibility access. It reads where the window is and, to make room for the sidebar, moves and resizes it."
    /// The sentence under the "make room" switch.
    public static let attachExplanation =
        "The browser window is narrowed by the sidebar's width so the two sit side by side, and gets its room back when the sidebar undocks."
    public static let accessWaiting =
        "Switch Lifeboat on under Accessibility in System Settings. The sidebar docks as soon as you do."
    static let floatingFrameKey = "sidebar.floating"

    public init(model: LifeboatModel, follower: any WindowFollower, screens: ScreenGeometry = .system,
                state: SidebarViewState? = nil,
                processIdentifier: @escaping @MainActor (BrowserID) -> Int32? = SidebarPanelController.runningProcess,
                isOrdinaryWindow: (@MainActor (BrowserID, WindowFrame) -> Bool)? = nil,
                now: @escaping @MainActor () -> Double = { CACurrentMediaTime() }) {
        self.model = model
        self.follower = follower
        self.screens = screens
        self.frames = PanelFrameStore(store: model.store)
        self.state = state ?? SidebarViewState(model: model)
        self.processIdentifier = processIdentifier
        self.isOrdinaryWindow = isOrdinaryWindow ?? { [weak model] browser, frame in
            guard let windows = model?.session.lastSnapshot(of: browser)?.windows else { return false }
            return windows.contains { window in
                guard let known = window.frame else { return false }
                return SidebarPanelController.isNear(known, frame, tolerance: 6)
            }
        }
        self.now = now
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
        if workspaceObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                         NSWorkspace.didUnhideApplicationNotification] {
                workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stackWithBrowser() }
                })
            }
        }
        if terminationObserver == nil {
            // Quitting gives the browser windows back their room, whichever way the app ends.
            terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stopFollowing() }
                }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        terminationObserver = nil
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        workspaceObservers.removeAll()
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
            // Read so this runs again when they change: making room is switched on or off, and the
            // drivers' frame of the window showing the Space (a new snapshot may show the window is
            // an ordinary one, which may then be attached).
            let attaches = model.settings.sidebarAttach
            _ = model.dockedSidebarFrame
            if !attaches || attachedMode != mode { restoreAttachedWindows() }
            if followedBrowser != browser || following == nil {
                follow(browser: browser, pid: pid)
            } else if let frame = lastBrowserFrame ?? currentFollowedFrame() {
                place(beside: frame, settled: true)
            } else {
                // No frame to place against (for example the browser window is in full screen and
                // reports none). Still honour a width change, such as leaving the icons-only
                // sidebar, keeping the edge that touches the browser where it is.
                resizeInPlace(to: width, mode: mode)
            }
        }
    }

    /// The followed window's frame read now, for when no event has delivered one.
    private func currentFollowedFrame() -> WindowFrame? {
        guard let following, let number = following.windowNumber else { return nil }
        return following.frame(ofWindow: number)
    }

    /// Changes the docked panel's width without a browser frame to place it against.
    private func resizeInPlace(to width: CGFloat, mode: SidebarMode) {
        var frame = panel.frame
        guard abs(frame.width - width) >= 0.5, panel.isVisible || docking == .docked else { return }
        // Docked left, the sidebar's right edge touches the browser; docked right, its left edge.
        if mode == .dockedLeft { frame.origin.x = frame.maxX - width }
        frame.size.width = width
        isApplyingFrame = true
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
        isApplyingFrame = false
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

    /// The sidebar's width in use, in points.
    private var widthInUse: Double {
        model.sidebarComfort.isCompact ? Double(CompactSidebarBody.width) : SidebarDocking.clampedWidth(model.sidebarWidth)
    }

    private func setDocking(_ value: Docking) {
        guard docking != value else { return }
        docking = value
        dockingStatus.docking = value
        installContent()
        onDockingChange?(value)
    }

    private func show() {
        if docking == .docked {
            stackWithBrowser()
        } else {
            if panel.level != .floating { panel.level = .floating }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    /// The pid of the browser the docked sidebar follows.
    private var followedProcess: Int32? { followedBrowser.flatMap { processIdentifier($0) } }

    /// A docked sidebar belongs to its browser window's layer, as if it were part of that window:
    /// it sits right above the window, goes behind other apps' windows when they come forward, and
    /// hides with the browser (Hide, or the window going away). A floating sidebar floats.
    func stackWithBrowser() {
        guard docking == .docked, model.isSidebarVisible else { return }
        if panel.level != .normal { panel.level = .normal }
        if let pid = followedProcess, isProcessHidden(pid) {
            panel.orderOut(nil)
            return
        }
        if let number = following?.windowNumber {
            panel.order(.above, relativeTo: number)
        } else if !panel.isVisible || frontmostProcess() == followedProcess {
            // The window server's number of the browser window is not known yet (it is learnt while
            // the window is at rest): shown at the normal level, which other apps' windows cover.
            panel.orderFrontRegardless()
        }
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
        following = follower.startFollowing(processIdentifier: pid, target: .focusedWindow) { [weak self] event in
            self?.handle(event)
        }
    }

    private func stopFollowing() {
        restoreAttachedWindows()
        endSidebarDrag(placing: false)
        following?.cancel()
        following = nil
        followedBrowser = nil
        lastBrowserFrame = nil
        followsMiniWindow = false
    }

    /// One report from the window follower, on the main thread as it happens.
    func handle(_ event: WindowFollowEvent) {
        if followsMiniWindow {
            switch event {
            case .moved, .resized, .attached, .restored, .settled, .minimized, .closed:
                // What the mini window does is not the Space's window's business: the sidebar
                // stays where it is until the focus goes back to an ordinary window.
                return
            case .focusedWindowChanged, .stopped:
                break
            }
        }
        switch event {
        case .moved(let frame), .resized(let frame):
            // Frame by frame while the window moves: only the sidebar moves.
            place(beside: frame, settled: false)
            traceSample()
        case .attached(let frame), .restored(let frame), .settled(let frame):
            place(beside: frame, settled: true)
            stackWithBrowser()
            traceSettled()
        case .focusedWindowChanged(let frame, _):
            // A mini window Lifeboat opened in the same browser takes the focus when it opens: the
            // sidebar stays docked beside the Space's window and keeps its place.
            if let frame, isMiniWindow(frame) || Self.isPassingWindow(frame) {
                followsMiniWindow = true
                return
            }
            followsMiniWindow = false
            // Another window of the browser, perhaps on another display: the sidebar goes there.
            if let frame {
                place(beside: frame, settled: true)
                stackWithBrowser()
            } else {
                hideWhileDocked()
            }
        case .minimized, .closed:
            hideWhileDocked()
        case .stopped(let reason):
            following = nil
            lastBrowserFrame = nil
            attachments.removeAll()
            switch reason {
            case .notTrusted:
                setDocking(.needsAccess(asked: false))
                sync()
            case .processGone, .windowNotFound:
                hideWhileDocked()
            }
        }
    }

    /// True for a frame that is one of Lifeboat's mini windows: one the drivers report, the frame
    /// the next one opens at, or the mini window's own size, within a few points.
    func isMiniWindow(_ frame: WindowFrame) -> Bool {
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 4 }
        func same(_ other: WindowFrame) -> Bool {
            near(frame.x, other.x) && near(frame.y, other.y) && near(frame.width, other.width) && near(frame.height, other.height)
        }
        if model.miniWindows.contains(where: { $0.frame.map(same) ?? false }) { return true }
        if same(model.nextMiniWindowFrame) { return true }
        let size = LifeboatModel.defaultMiniWindowFrame
        return near(frame.width, size.width) && near(frame.height, size.height)
    }

    private func hideWhileDocked() {
        lastBrowserFrame = nil
        setDocking(.waitingForWindow)
        panel.orderOut(nil)
    }

    /// Puts the sidebar against the browser window's edge, on the display that shows the window.
    /// - Parameter settled: the window is at rest (docking, a focus change, the end of a drag):
    ///   the moment to make room in it. Never done frame by frame.
    private func place(beside browserFrame: WindowFrame, settled: Bool) {
        lastBrowserFrame = browserFrame
        // The user is dragging the sidebar, and the browser window follows it, not the other way.
        guard sidebarDrag == nil else { return }
        var browser = browserFrame
        if settled, let attached = attachIfWanted(browser) {
            browser = attached
            lastBrowserFrame = attached
        }
        guard let rect = dockedRect(beside: browser) else { return }
        apply(rect)
    }

    /// The docked sidebar's frame (AppKit coordinates) beside a browser window. Right against the
    /// window when that is wholly inside one display's usable area (which may be the next display's,
    /// for a window at the edge of its own). Otherwise it would hang off the displays or straddle
    /// two (and with "Displays have separate Spaces" only one of them would show it): it is kept
    /// inside the usable area of the display with the largest part of the window, over the window's
    /// own edge if need be.
    func dockedRect(beside browserFrame: WindowFrame) -> NSRect? {
        guard let docked = dockedWindowFrame(beside: browserFrame) else { return nil }
        var rect = screens.appKitRect(from: docked)
        let displays = screens.displays()
        if displays.contains(where: { $0.visibleFrame.contains(rect) }) { return rect }
        if let screen = ScreenGeometry.display(for: screens.appKitRect(from: browserFrame), among: displays)?.visibleFrame {
            if rect.height > screen.height { rect.size.height = screen.height }
            if rect.minX < screen.minX { rect.origin.x = screen.minX }
            if rect.maxX > screen.maxX { rect.origin.x = screen.maxX - rect.width }
            if rect.minY < screen.minY { rect.origin.y = screen.minY }
            if rect.maxY > screen.maxY { rect.origin.y = screen.maxY - rect.height }
        }
        return rect
    }

    /// Moves the panel. Moving alone is one `setFrameOrigin`, which lays nothing out; the size is
    /// set only when it changed. Docking state, the content and the window order change only when
    /// docking starts, never per frame.
    private func apply(_ rect: NSRect) {
        if docking != .docked { setDocking(.docked) }
        if panel.styleMask.contains(.resizable) { panel.styleMask.remove(.resizable) }
        let current = panel.frame
        isApplyingFrame = true
        if rect.size == current.size {
            if rect.origin != current.origin { panel.setFrameOrigin(rect.origin) }
        } else {
            // A new size is drawn at once, with its shadow and rounded edge recomputed: leaving it to
            // the next redraw showed a stale, mis-sized sidebar (most visibly the narrow icons-only one).
            panel.setFrame(rect, display: true)
            panel.invalidateShadow()
        }
        isApplyingFrame = false
        if model.isSidebarVisible, !panel.isVisible || panel.level != .normal { show() }
    }

    /// The docked sidebar's frame for a browser frame, for tests and the snapshot harness.
    public func dockedFrame(beside browserFrame: WindowFrame) -> NSRect? {
        dockedWindowFrame(beside: browserFrame).map(screens.appKitRect(from:))
    }

    // MARK: Making room in the browser window

    /// A browser window this sidebar moved.
    struct Attachment: Equatable {
        /// Where it was before.
        var original: WindowFrame
        /// Where it was put (or settled, when the browser adjusted the frame it was given).
        var applied: WindowFrame
        var wroteAt: Double
        /// The user has moved or resized it since: it is left where it is on undocking.
        var userMoved = false
        /// The room it was given, in points: the sidebar's width in use then, plus the gap. When the
        /// sidebar changes width (icons only and back), the window is fitted to the new width.
        var need: Double = 0
    }

    /// Makes room for the sidebar in the browser window at rest, if it should: the frame the window
    /// is at afterwards, nil when it was left alone.
    private func attachIfWanted(_ browser: WindowFrame) -> WindowFrame? {
        let mode = model.settings.sidebarMode
        guard mode != .floating, model.settings.sidebarAttach, let following, let number = following.windowNumber else { return nil }
        let need = widthInUse + attachGap
        // Already where it was put, for the width in use: nothing to ask the browser (this runs on
        // every model change).
        if let record = attachments[number], Self.isNear(browser, record.applied, tolerance: 1),
           abs(record.need - need) < 0.5 { return nil }
        guard let traits = following.traits(ofWindow: number), traits.isStandard, !traits.isFullScreen,
              let display = screens.display(for: screens.appKitRect(from: browser)) else { return nil }
        let visible = display.visibleFrame
        // x is the same number in AppKit's coordinates and the drivers'.
        let room = (minX: Double(visible.minX), maxX: Double(visible.maxX))
        let side = DockPlanner.Side(mode)

        if var record = attachments[number] {
            if Self.isNear(browser, record.applied, tolerance: 1) {
                // Still where it was put, but the sidebar's width changed (icons only and back, or a
                // new width): the pair keeps the room it had and the window takes the rest.
                let pair = DockPlanner.pair(of: browser, side: side, need: record.need)
                guard let planned = DockPlanner.plan(browser: pair, side: side, need: need,
                                                     minimumBrowserWidth: Self.minimumBrowserWidth, room: room),
                      let result = following.setFrame(planned, ofWindow: number) else { return nil }
                record.applied = result
                record.need = need
                record.wroteAt = now()
                attachments[number] = record
                return result
            }
            if now() - record.wroteAt < Self.adjustmentWindow {
                // Just after a write. A frame a little different from the one asked for is the
                // browser settling (its minimum width, its own rounding): taken as it is, once, so
                // nothing oscillates. A frame far from it is a report from before the write that
                // arrived late: it changes nothing, or the next fit would start from a stale width.
                if Self.isNear(browser, record.applied, tolerance: Self.settlingTolerance) {
                    record.applied = browser
                    attachments[number] = record
                }
                return nil
            }
            record.userMoved = true
            attachments[number] = record
            // Moved or resized by the user: left alone while the sidebar still fits beside it.
            guard !DockPlanner.fits(browser: browser, side: side, need: need, room: room) else { return nil }
        } else {
            // The first time: only an ordinary window the drivers report (never a Private or
            // Incognito one), and it gives up the sidebar's width from its own space.
            guard let browserID = followedBrowser, isOrdinaryWindow(browserID, browser) else { return nil }
        }
        guard let planned = DockPlanner.plan(browser: browser, side: side, need: need,
                                             minimumBrowserWidth: Self.minimumBrowserWidth, room: room),
              !Self.isNear(planned, browser, tolerance: 0.5) else { return nil }
        guard let result = following.setFrame(planned, ofWindow: number) else { return nil }
        var record = attachments[number] ?? Attachment(original: browser, applied: result, wroteAt: 0)
        record.applied = result
        record.need = need
        record.wroteAt = now()
        attachments[number] = record
        attachedMode = mode
        return result
    }

    /// Gives every browser window this sidebar moved its room back, unless the user has moved it since.
    private func restoreAttachedWindows() {
        defer {
            attachments.removeAll()
            attachedMode = nil
        }
        guard let following, !attachments.isEmpty else { return }
        for (number, record) in attachments where !record.userMoved {
            guard let current = following.frame(ofWindow: number), Self.isNear(current, record.applied, tolerance: 1) else { continue }
            let restored = following.setFrame(record.original, ofWindow: number)
            if number == following.windowNumber, let restored { lastBrowserFrame = restored }
        }
    }

    /// The browser windows this sidebar has moved, for the tests.
    var attachedWindows: [Int: Attachment] { attachments }

    /// A window too small to be one the user browses in: a sign-in popup, a download or permission
    /// prompt, an extension's popup. The sidebar stays with the window it was beside, as it does for
    /// the mini window, until the focus goes back to an ordinary window.
    static func isPassingWindow(_ frame: WindowFrame) -> Bool {
        frame.width < passingWindowSize.width || frame.height < passingWindowSize.height
    }
    static let passingWindowSize = (width: 640.0, height: 420.0)

    /// How far a browser may settle from the frame it was given and still be taken as settling.
    static let settlingTolerance = 40.0

    static func isNear(_ a: WindowFrame, _ b: WindowFrame, tolerance: Double) -> Bool {
        max(abs(a.x - b.x), abs(a.y - b.y), abs(a.width - b.width), abs(a.height - b.height)) <= tolerance
    }

    // MARK: Dragging the docked sidebar moves the browser window with it

    private struct SidebarDrag {
        var window: Int
        var startPanel: NSPoint
        var startBrowser: WindowFrame
        var lastPanel: NSPoint
        var lastChange: Double
        var link: CADisplayLink?
    }

    public func windowWillMove(_ notification: Notification) {
        beginSidebarDrag()
    }

    /// The user started dragging the docked sidebar.
    /// - Parameter startsDisplayLink: false for the tests, which call `sidebarMoved(to:)` themselves.
    func beginSidebarDrag(startsDisplayLink: Bool = true) {
        guard sidebarDrag == nil, !isApplyingFrame, docking == .docked, model.settings.sidebarMode != .floating,
              let following, let number = following.windowNumber, let browser = lastBrowserFrame else { return }
        let origin = panel.frame.origin
        var drag = SidebarDrag(window: number, startPanel: origin, startBrowser: browser, lastPanel: origin,
                               lastChange: now(), link: nil)
        if model.settings.sidebarAttach, !startsDisplayLink {
            sidebarDrag = drag
            return
        }
        if model.settings.sidebarAttach, let screen = panel.screen ?? NSScreen.main {
            let link = screen.displayLink(target: self, selector: #selector(sidebarDragTick(_:)))
            link.add(to: .main, forMode: .common)
            drag.link = link
        }
        sidebarDrag = drag
        if drag.link == nil {
            // Not moving the browser: the sidebar goes back beside it once the user lets go.
            following.beginLiveTracking()
            sidebarDrag = nil
        }
    }

    @objc private func sidebarDragTick(_ link: CADisplayLink) {
        guard let drag = sidebarDrag else { return }
        // The window server's frame of the panel is live during a drag; AppKit's may lag a little.
        let origin = Self.liveOrigin(of: panel, screens: screens) ?? panel.frame.origin
        if origin != drag.lastPanel {
            sidebarMoved(to: origin)
            return
        }
        let still = now() - drag.lastChange
        guard still >= 0.25, NSEvent.pressedMouseButtons == 0 || still >= 1.5 else { return }
        endSidebarDrag(placing: true)
    }

    /// One frame of the drag: the sidebar is at `origin` (AppKit), and the browser window goes the same way.
    func sidebarMoved(to origin: NSPoint) {
        guard var drag = sidebarDrag, let following else { return endSidebarDrag(placing: false) }
        drag.lastPanel = origin
        drag.lastChange = now()
        sidebarDrag = drag
        var target = drag.startBrowser
        target.x += Double(origin.x - drag.startPanel.x)
        // AppKit's y grows upwards, the drivers' downwards.
        target.y -= Double(origin.y - drag.startPanel.y)
        following.moveWindow(drag.window, toX: target.x, y: target.y)
    }

    /// The drag is over (still for a moment, the button up): the sidebar goes against the window.
    func endSidebarDrag(placing: Bool) {
        guard let drag = sidebarDrag else { return }
        drag.link?.invalidate()
        sidebarDrag = nil
        guard placing, let following else { return }
        if var record = attachments[drag.window] {
            record.userMoved = true
            attachments[drag.window] = record
        }
        // The pair moved as one: the sidebar goes back exactly against the window where it now is.
        if let frame = following.frame(ofWindow: drag.window) {
            if var record = attachments[drag.window] {
                record.applied = frame
                attachments[drag.window] = record
            }
            place(beside: frame, settled: true)
        }
    }

    /// The panel's origin as the window server has it, in AppKit coordinates.
    private static func liveOrigin(of panel: NSWindow, screens: ScreenGeometry) -> NSPoint? {
        guard panel.windowNumber > 0,
              let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(panel.windowNumber)) as? [[String: Any]],
              let dictionary = list.first?[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dictionary) else { return nil }
        let rect = screens.appKitRect(from: WindowFrame(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height))
        return rect.origin
    }

    // MARK: Measuring the lag (LIFEBOAT_DOCK_TRACE=1)

    /// With `LIFEBOAT_DOCK_TRACE=1` in the environment, how long each live frame took from being
    /// read off the window server to the sidebar having moved. One line per movement goes to the
    /// diagnostics log; each frame goes to the unified log (subsystem `app.lifeboat.dock`). Only
    /// numbers: no title, no address.
    struct DockTrace {
        static let isEnabled = ProcessInfo.processInfo.environment["LIFEBOAT_DOCK_TRACE"] == "1"
        static let logger = Logger(subsystem: "app.lifeboat.dock", category: "trace")
        var frames = 0
        var slow = 0
        var total = 0.0
        var longest = 0.0
        var source: String?
    }

    private func traceSample() {
        guard DockTrace.isEnabled, let following, let sampled = following.lastSampleTime else { return }
        let delay = max(0, CACurrentMediaTime() - sampled)
        trace.frames += 1
        trace.total += delay
        trace.longest = max(trace.longest, delay)
        if delay > 1.0 / 60 { trace.slow += 1 }
        trace.source = following.lastSampleSource
        let micros = Int(delay * 1_000_000)
        let source = following.lastSampleSource ?? "-"
        DockTrace.logger.log("sample to move \(micros, privacy: .public) us via \(source, privacy: .public)")
    }

    private func traceSettled() {
        guard DockTrace.isEnabled, trace.frames > 0 else { return }
        let source: DiagnosticCode = trace.source == "cg" ? "cg" : "ax"
        let average = trace.total / Double(trace.frames)
        model.diagnostics.record(.commandRun,
                                 DiagnosticField(.kind, .code("dockTrace")),
                                 DiagnosticField(.count, .count(trace.frames)),
                                 DiagnosticField(.ms, .milliseconds(Int((trace.longest * 1000).rounded(.up)))),
                                 DiagnosticField(.part, .count(Int((average * 1_000_000).rounded()))),
                                 DiagnosticField(.skipped, .count(trace.slow)),
                                 DiagnosticField(.source, .code(source)))
        DockTrace.logger.log("settled after \(self.trace.frames, privacy: .public) frames, average \(Int(average * 1_000_000), privacy: .public) us, longest \(Int(self.trace.longest * 1_000_000), privacy: .public) us")
        trace = DockTrace()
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
        // However the size changed (the user dragging an edge, docking, icons only), the shadow
        // follows the new shape.
        panel.invalidateShadow()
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

/// Where an attached browser window goes so the sidebar fits beside it. Pure arithmetic on x,
/// which is the same number in AppKit's coordinates and the drivers'; y and height are left alone.
enum DockPlanner {
    enum Side {
        case left, right

        init(_ mode: SidebarMode) { self = mode == .dockedRight ? .right : .left }
    }

    /// True when a sidebar `need` points wide fits beside the window inside `room` (the usable
    /// part of the window's display).
    static func fits(browser: WindowFrame, side: Side, need: Double, room: (minX: Double, maxX: Double)) -> Bool {
        switch side {
        case .left: return browser.x - need >= room.minX - 0.5 && browser.x + browser.width <= room.maxX + 0.5
        case .right: return browser.x >= room.minX - 0.5 && browser.x + browser.width + need <= room.maxX + 0.5
        }
    }

    /// The browser frame that gives up `need` points on the sidebar's side, so window and sidebar
    /// together fill the space the window had, kept inside `room`. A window that would end up
    /// narrower than `minimumBrowserWidth` (or than it already is, if less) takes room beside it
    /// on the display instead. Nil when the display is too narrow for both: then the window is
    /// left alone and the sidebar overlaps its edge.
    /// The room a window and the sidebar beside it take together: the window widened by `need`
    /// on the sidebar's side.
    static func pair(of browser: WindowFrame, side: Side, need: Double) -> WindowFrame {
        var pair = browser
        pair.width += need
        if side == .left { pair.x -= need }
        return pair
    }

    static func plan(browser: WindowFrame, side: Side, need: Double, minimumBrowserWidth: Double,
                     room: (minX: Double, maxX: Double)) -> WindowFrame? {
        var low = max(browser.x, room.minX)
        var high = min(browser.x + browser.width, room.maxX)
        let wanted = need + min(minimumBrowserWidth, browser.width)
        if high - low < wanted {
            guard room.maxX - room.minX >= wanted else { return nil }
            switch side {
            case .left:
                // Widen towards the sidebar's side first, then the other way if the display ends.
                low = max(room.minX, high - wanted)
                high = min(room.maxX, low + wanted)
            case .right:
                high = min(room.maxX, low + wanted)
                low = max(room.minX, high - wanted)
            }
        }
        var result = browser
        switch side {
        case .left:
            result.x = low + need
            result.width = high - result.x
        case .right:
            result.x = low
            result.width = high - need - low
        }
        return result
    }
}
