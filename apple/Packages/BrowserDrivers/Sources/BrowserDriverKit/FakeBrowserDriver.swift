import Foundation

/// An in-memory browser for tests, previews and demo mode. It behaves like a real browser as seen
/// through `BrowserDriver`: windows hold tabs, exactly one tab per window is active, opening an
/// address starts the browser, and every change is pushed to `events()` at once.
///
/// Tests reach in through the `sim…` methods to play the part of the user acting inside the browser.
public final class FakeBrowserDriver: BrowserDriver, @unchecked Sendable {
    public let descriptor: BrowserDescriptor

    private let lock = NSLock()
    private var installed: Bool
    private var running: Bool
    private var access: AccessStatus
    /// What `requestAccess()` turns `.notDetermined` into.
    private var accessAnswer: AccessStatus
    private var profileList: [BrowserProfile]
    private var windows: [WindowSnapshot] = []
    private var nextWindowNumber = 1
    private var nextTabNumber = 1
    private var continuations: [UUID: AsyncStream<BrowserEvent>.Continuation] = [:]
    private var failures: [Operation: DriverError] = [:]
    private var log: [Call] = []
    /// Profile each window was opened with, for assertions about profile targeting.
    private var windowProfiles: [String: String] = [:]

    public enum Operation: Hashable, Sendable {
        case snapshot, open, focusTab, focusWindow, closeTab, closeWindow, navigate, setFrame, launch
    }

    /// One call made through the driver interface, in order, for assertions.
    public enum Call: Equatable, Sendable {
        case requestAccess
        case launch
        case open(OpenRequest)
        case focusTab(TabRef)
        case focusWindow(WindowRef)
        case closeTab(TabRef)
        case closeWindow(WindowRef)
        case navigate(TabRef, URL)
        case setFrame(WindowFrame, WindowRef)
    }

    public init(
        descriptor: BrowserDescriptor,
        installed: Bool = true,
        running: Bool = true,
        access: AccessStatus = .granted,
        accessAnswer: AccessStatus = .granted,
        profiles: [BrowserProfile] = []
    ) {
        self.descriptor = descriptor
        self.installed = installed
        self.running = running
        self.access = access
        self.accessAnswer = accessAnswer
        self.profileList = profiles
    }

    /// A fake Chrome: profiles and a chromeless mini window.
    public static func chrome(running: Bool = true, access: AccessStatus = .granted) -> FakeBrowserDriver {
        FakeBrowserDriver(
            descriptor: BrowserDescriptor(
                id: .chrome, displayName: "Google Chrome", family: .chromium,
                bundleIdentifier: "com.google.Chrome",
                downloadURL: URL(string: "https://www.google.com/chrome/"),
                capabilities: BrowserCapabilities(profiles: true, chromelessMiniWindow: true)
            ),
            running: running, access: access,
            profiles: [BrowserProfile(directory: "Default", name: "Personal"),
                       BrowserProfile(directory: "Profile 1", name: "Company")]
        )
    }

    /// A fake Safari: no profile targeting, and a mini window that keeps its toolbar.
    public static func safari(running: Bool = true, access: AccessStatus = .granted) -> FakeBrowserDriver {
        FakeBrowserDriver(
            descriptor: BrowserDescriptor(
                id: .safari, displayName: "Safari", family: .safari,
                bundleIdentifier: "com.apple.Safari",
                capabilities: BrowserCapabilities(profiles: false, chromelessMiniWindow: false)
            ),
            running: running, access: access
        )
    }

    // MARK: BrowserDriver

    public func isInstalled() async -> Bool { withLock { installed } }
    public func isRunning() async -> Bool { withLock { installed && running } }

    public func accessStatus() async -> AccessStatus {
        withLock {
            if !installed { return .notInstalled }
            if access == .notDetermined && !running { return .browserNotRunning }
            return access
        }
    }

    public func requestAccess() async -> AccessStatus {
        let (status, changed): (AccessStatus, Bool) = withLock {
            log.append(.requestAccess)
            if !installed { return (.notInstalled, false) }
            if !running { return (access == .notDetermined ? .browserNotRunning : access, false) }
            if access == .notDetermined {
                access = accessAnswer
                return (access, true)
            }
            return (access, false)
        }
        if changed { emit(.accessChanged(descriptor.id, status)) }
        return status
    }

    public func profiles() async -> [BrowserProfile] {
        withLock { descriptor.capabilities.profiles ? profileList : [] }
    }

    public func snapshot() async throws -> BrowserSnapshot {
        try withLock {
            try checkLocked(.snapshot, needsRunning: false)
            return snapshotLocked()
        }
    }

    public func launch() async throws {
        let started: Bool = try withLock {
            log.append(.launch)
            if let error = failures[.launch] { throw error }
            guard installed else { throw DriverError.notInstalled }
            if running { return false }
            running = true
            return true
        }
        if started {
            emit(.launched(descriptor.id))
            emitSnapshot()
        }
    }

    @discardableResult
    public func open(_ request: OpenRequest) async throws -> OpenResult {
        var didLaunch = false
        let result: OpenResult = try withLock {
            log.append(.open(request))
            if let error = failures[.open] { throw error }
            guard installed else { throw DriverError.notInstalled }
            if !running {
                running = true
                didLaunch = true
            }
            try checkAccessLocked()

            let profile = descriptor.capabilities.profiles ? request.profile : nil
            let windowIndex: Int
            switch request.placement {
            case .newWindow:
                windowIndex = addWindowLocked(kind: .normal, frame: nil, profile: profile)
            case .miniWindow(let frame):
                let kind: WindowKind = descriptor.capabilities.chromelessMiniWindow ? .app : .normal
                windowIndex = addWindowLocked(
                    kind: kind, frame: frame ?? WindowFrame(x: 200, y: 120, width: 520, height: 720), profile: profile)
            case .tab(let target):
                if let target, let index = windows.firstIndex(where: { $0.ref == target }) {
                    windowIndex = index
                } else if let index = windows.firstIndex(where: {
                    $0.kind == .normal && (profile == nil || windowProfiles[$0.ref.id] == profile) && $0.isFrontmost
                }) ?? windows.firstIndex(where: {
                    $0.kind == .normal && (profile == nil || windowProfiles[$0.ref.id] == profile)
                }) {
                    windowIndex = index
                } else {
                    windowIndex = addWindowLocked(kind: .normal, frame: nil, profile: profile)
                }
            }

            let tabRef = TabRef(browser: descriptor.id, windowID: windows[windowIndex].ref.id, id: "t\(nextTabNumber)")
            nextTabNumber += 1
            let makeActive = request.activate || windows[windowIndex].tabs.isEmpty
            if makeActive {
                for i in windows[windowIndex].tabs.indices { windows[windowIndex].tabs[i].isActive = false }
            }
            windows[windowIndex].tabs.append(TabSnapshot(
                ref: tabRef, index: windows[windowIndex].tabs.count,
                title: Self.title(for: request.url), url: request.url.absoluteString, isActive: makeActive))
            if request.activate { bringToFrontLocked(windowIndex) }
            return OpenResult(tab: tabRef, window: windows[windowIndex].ref)
        }
        if didLaunch { emit(.launched(descriptor.id)) }
        emitSnapshot()
        return result
    }

    public func focus(tab: TabRef) async throws {
        try withLock {
            log.append(.focusTab(tab))
            try checkLocked(.focusTab)
            guard let (w, t) = locateLocked(tab) else { throw DriverError.tabNotFound }
            for i in windows[w].tabs.indices { windows[w].tabs[i].isActive = (i == t) }
            windows[w].isMinimized = false
            bringToFrontLocked(w)
        }
        emitSnapshot()
    }

    public func focus(window: WindowRef) async throws {
        try withLock {
            log.append(.focusWindow(window))
            try checkLocked(.focusWindow)
            guard let w = windows.firstIndex(where: { $0.ref == window }) else { throw DriverError.windowNotFound }
            windows[w].isMinimized = false
            bringToFrontLocked(w)
        }
        emitSnapshot()
    }

    public func close(tab: TabRef) async throws {
        try withLock {
            log.append(.closeTab(tab))
            try checkLocked(.closeTab)
            guard let (w, t) = locateLocked(tab) else { throw DriverError.tabNotFound }
            removeTabLocked(window: w, tab: t)
        }
        emitSnapshot()
    }

    public func close(window: WindowRef) async throws {
        try withLock {
            log.append(.closeWindow(window))
            try checkLocked(.closeWindow)
            guard let w = windows.firstIndex(where: { $0.ref == window }) else { throw DriverError.windowNotFound }
            removeWindowLocked(w)
        }
        emitSnapshot()
    }

    public func navigate(tab: TabRef, to url: URL) async throws {
        try withLock {
            log.append(.navigate(tab, url))
            try checkLocked(.navigate)
            guard let (w, t) = locateLocked(tab) else { throw DriverError.tabNotFound }
            windows[w].tabs[t].url = url.absoluteString
            windows[w].tabs[t].title = Self.title(for: url)
        }
        emitSnapshot()
    }

    public func setFrame(_ frame: WindowFrame, of window: WindowRef) async throws {
        try withLock {
            log.append(.setFrame(frame, window))
            try checkLocked(.setFrame)
            guard let w = windows.firstIndex(where: { $0.ref == window }) else { throw DriverError.windowNotFound }
            windows[w].frame = frame
        }
        emitSnapshot()
    }

    public func events() -> AsyncStream<BrowserEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            self.withLock { self.continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.withLock { self?.continuations[id] = nil }
            }
        }
    }

    // MARK: Simulation: the user acting inside the browser

    /// Open a window with tabs, as if the user had. The first tab is active unless `active` says otherwise.
    @discardableResult
    public func simOpenWindow(
        tabs: [(title: String, url: String)], active: Int = 0, kind: WindowKind = .normal,
        frame: WindowFrame? = nil, profile: String? = nil
    ) -> WindowSnapshot {
        let window: WindowSnapshot = withLock {
            running = true
            let w = addWindowLocked(kind: kind, frame: frame, profile: profile)
            for (i, tab) in tabs.enumerated() {
                let ref = TabRef(browser: descriptor.id, windowID: windows[w].ref.id, id: "t\(nextTabNumber)")
                nextTabNumber += 1
                windows[w].tabs.append(TabSnapshot(ref: ref, index: i, title: tab.title, url: tab.url, isActive: i == active))
            }
            bringToFrontLocked(w)
            return windows[w]
        }
        emitSnapshot()
        return window
    }

    /// Open one tab in an existing window, as if the user pressed Cmd+T and went somewhere.
    @discardableResult
    public func simOpenTab(in window: WindowRef, title: String, url: String, activate: Bool = true) -> TabRef? {
        let ref: TabRef? = withLock {
            guard let w = windows.firstIndex(where: { $0.ref == window }) else { return nil }
            let ref = TabRef(browser: descriptor.id, windowID: window.id, id: "t\(nextTabNumber)")
            nextTabNumber += 1
            if activate { for i in windows[w].tabs.indices { windows[w].tabs[i].isActive = false } }
            windows[w].tabs.append(TabSnapshot(
                ref: ref, index: windows[w].tabs.count, title: title, url: url,
                isActive: activate || windows[w].tabs.isEmpty))
            return ref
        }
        if ref != nil { emitSnapshot() }
        return ref
    }

    /// The user closes a tab by hand.
    public func simCloseTab(_ tab: TabRef) {
        let found: Bool = withLock {
            guard let (w, t) = locateLocked(tab) else { return false }
            removeTabLocked(window: w, tab: t)
            return true
        }
        if found { emitSnapshot() }
    }

    /// The user clicks another tab.
    public func simActivateTab(_ tab: TabRef) {
        let found: Bool = withLock {
            guard let (w, t) = locateLocked(tab) else { return false }
            for i in windows[w].tabs.indices { windows[w].tabs[i].isActive = (i == t) }
            bringToFrontLocked(w)
            return true
        }
        if found { emitSnapshot() }
    }

    /// The page in a tab goes somewhere else, or its title changes.
    public func simNavigate(_ tab: TabRef, title: String? = nil, url: String? = nil) {
        let found: Bool = withLock {
            guard let (w, t) = locateLocked(tab) else { return false }
            if let url { windows[w].tabs[t].url = url }
            if let title { windows[w].tabs[t].title = title }
            return true
        }
        if found { emitSnapshot() }
    }

    /// The user moves or resizes a window.
    public func simSetFrame(_ frame: WindowFrame, of window: WindowRef) {
        withLock {
            if let w = windows.firstIndex(where: { $0.ref == window }) { windows[w].frame = frame }
        }
        emitSnapshot()
    }

    /// The browser quits. Its windows are gone.
    public func simQuit() {
        withLock {
            running = false
            windows.removeAll()
            windowProfiles.removeAll()
        }
        emit(.quit(descriptor.id))
        emitSnapshot()
    }

    /// The browser starts again with no windows (use `simOpenWindow` to restore some).
    public func simLaunch() {
        withLock { running = true }
        emit(.launched(descriptor.id))
        emitSnapshot()
    }

    public func simSetInstalled(_ value: Bool) {
        withLock {
            installed = value
            if !value {
                running = false
                windows.removeAll()
            }
        }
    }

    /// Change access as System Settings would.
    public func simSetAccess(_ status: AccessStatus, answerWhenAsked: AccessStatus? = nil) {
        withLock {
            access = status
            if let answerWhenAsked { accessAnswer = answerWhenAsked }
        }
        emit(.accessChanged(descriptor.id, status))
    }

    public func simSetProfiles(_ profiles: [BrowserProfile]) {
        withLock { profileList = profiles }
    }

    /// Make an operation fail until cleared with nil.
    public func simFail(_ operation: Operation, with error: DriverError?) {
        withLock { failures[operation] = error }
    }

    /// Every call made through the driver interface so far.
    public var calls: [Call] { withLock { log } }
    public func resetCalls() { withLock { log.removeAll() } }

    /// The profile a window was opened with, if any.
    public func profile(of window: WindowRef) -> String? { withLock { windowProfiles[window.id] } }

    /// Current state without going through the access check, for assertions.
    public var state: BrowserSnapshot { withLock { snapshotLocked(ignoringAccess: true) } }

    // MARK: Internals

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func snapshotLocked(ignoringAccess: Bool = false) -> BrowserSnapshot {
        guard installed, running else { return .notRunning(descriptor.id) }
        return BrowserSnapshot(browser: descriptor.id, isRunning: true, windows: windows)
    }

    private func checkAccessLocked() throws {
        switch access {
        case .granted: return
        case .denied: throw DriverError.accessDenied
        case .notDetermined, .browserNotRunning: throw DriverError.accessNotDetermined
        case .notInstalled: throw DriverError.notInstalled
        }
    }

    private func checkLocked(_ operation: Operation, needsRunning: Bool = true) throws {
        if let error = failures[operation] { throw error }
        guard installed else { throw DriverError.notInstalled }
        guard running else {
            if needsRunning { throw DriverError.notRunning }
            return
        }
        try checkAccessLocked()
    }

    private func addWindowLocked(kind: WindowKind, frame: WindowFrame?, profile: String?) -> Int {
        let ref = WindowRef(browser: descriptor.id, id: "w\(nextWindowNumber)")
        nextWindowNumber += 1
        windows.append(WindowSnapshot(
            ref: ref, kind: kind, tabs: [],
            frame: frame ?? WindowFrame(x: 80, y: 60, width: 1280, height: 800)))
        if let profile { windowProfiles[ref.id] = profile }
        return windows.count - 1
    }

    private func bringToFrontLocked(_ index: Int) {
        for i in windows.indices { windows[i].isFrontmost = (i == index) }
    }

    private func locateLocked(_ tab: TabRef) -> (Int, Int)? {
        guard tab.browser == descriptor.id,
              let w = windows.firstIndex(where: { $0.ref.id == tab.windowID }),
              let t = windows[w].tabs.firstIndex(where: { $0.ref == tab }) else { return nil }
        return (w, t)
    }

    private func removeTabLocked(window w: Int, tab t: Int) {
        let wasActive = windows[w].tabs[t].isActive
        windows[w].tabs.remove(at: t)
        if windows[w].tabs.isEmpty {
            removeWindowLocked(w)
            return
        }
        for i in windows[w].tabs.indices { windows[w].tabs[i].index = i }
        if wasActive {
            let next = min(t, windows[w].tabs.count - 1)
            windows[w].tabs[next].isActive = true
        }
    }

    private func removeWindowLocked(_ w: Int) {
        let wasFront = windows[w].isFrontmost
        windowProfiles[windows[w].ref.id] = nil
        windows.remove(at: w)
        if wasFront, !windows.isEmpty { windows[windows.count - 1].isFrontmost = true }
    }

    private func emitSnapshot() {
        emit(.snapshot(withLock { snapshotLocked(ignoringAccess: true) }))
    }

    private func emit(_ event: BrowserEvent) {
        let targets = withLock { Array(continuations.values) }
        for continuation in targets { continuation.yield(event) }
    }

    private static func title(for url: URL) -> String {
        url.host ?? url.absoluteString
    }
}
