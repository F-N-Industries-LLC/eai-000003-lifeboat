import Foundation

/// The driver for Safari and Safari Technology Preview.
///
/// - Everything goes through Apple Events (see `SafariScripts`). No JavaScript is ever sent and the
///   user is never asked to allow any (constitution 12).
/// - Safari gives a tab no id. `SafariTabTracker` derives ids that survive reordering, navigation in
///   place and moving a tab to another window; its documentation lists where that stops.
/// - Safari's dictionary does not say which windows are private. They are recognised by the marker
///   Safari puts in their window title and are left out (see `SafariPrivateWindowMarkers`). A window
///   that is not listed is never acted on either.
/// - No profile can be chosen (`capabilities.profiles` is false; a profile in a request is ignored),
///   and the mini window is a small ordinary window that keeps its toolbar.
public final class SafariDriver: BrowserDriver, @unchecked Sendable {
    public let entry: BrowserCatalogEntry
    public let descriptor: BrowserDescriptor
    public let privateWindowDetection = PrivateWindowDetection.windowTitleMarker

    private let core: DriverCore
    private let scripts: SafariScripts
    private let session: Locked<Session>
    private let gate = AsyncGate()

    private struct Session {
        var tracker = SafariTabTracker()
        var markers: SafariPrivateWindowMarkers?
        var snapshotScript: BrowserScript?
    }

    /// - Parameters:
    ///   - entry: a Safari-family row of `BrowserCatalogEntry.all`.
    ///   - environment: the system, or test doubles.
    ///   - privateWindowMarkers: how private windows are recognised. Nil reads them from the installed
    ///     Safari the first time a snapshot is taken (`SafariPrivateWindowMarkers.installed`).
    public init(entry: BrowserCatalogEntry, environment: DriverEnvironment = .system,
                privateWindowMarkers: SafariPrivateWindowMarkers? = nil) {
        precondition(entry.family == .safari, "SafariDriver needs a Safari-family catalogue entry")
        self.entry = entry
        self.descriptor = entry.descriptor
        self.core = DriverCore(entry: entry, environment: environment)
        self.scripts = SafariScripts(bundleIdentifier: entry.bundleIdentifier, timeout: environment.timing.scriptTimeout)
        self.session = Locked(Session(markers: privateWindowMarkers))
        core.onSessionChange { [weak self] in self?.resetSession() }
        core.hub.setHandlers(PollingEventHub.Handlers(
            accessStatus: { [weak self] in await self?.accessStatus() ?? .notInstalled },
            snapshot: { [weak self] in
                guard let self else { throw DriverError.notRunning }
                return try await self.snapshot()
            },
            browserDidQuit: { [weak self] in self?.core.noteSession(nil) }))
    }

    /// The driver for `.safari` (the default) or `.safariTechnologyPreview`, or nil for any other id.
    public convenience init?(browser: BrowserID = .safari, environment: DriverEnvironment = .system) {
        guard let entry = BrowserCatalogEntry.entry(for: browser), entry.family == .safari else { return nil }
        self.init(entry: entry, environment: environment)
    }

    deinit { core.hub.shutdown() }

    // MARK: Presence and access

    public func isInstalled() async -> Bool { core.isInstalled }
    public func isRunning() async -> Bool { core.process() != nil }
    public func accessStatus() async -> AccessStatus { await core.accessStatus() }
    public func requestAccess() async -> AccessStatus { await core.requestAccess() }
    public func launch() async throws { try await core.launch() }
    public func events() -> AsyncStream<BrowserEvent> { core.hub.subscribe() }

    /// Always empty: Safari offers no way to open a link in a chosen profile.
    public func profiles() async -> [BrowserProfile] { [] }

    private func resetSession() {
        session.withLock { $0.tracker.reset() }
    }

    // MARK: Snapshot

    public func snapshot() async throws -> BrowserSnapshot {
        guard core.isInstalled else { throw DriverError.notInstalled }
        guard core.process() != nil else { return .notRunning(entry.id) }
        try DriverCore.requireAccess(await core.accessStatus())
        return try await gate.run { try await self.takeSnapshot() }
    }

    private func takeSnapshot() async throws -> BrowserSnapshot {
        let (script, markers) = snapshotScript()
        var parsed: [SafariRawWindow]??
        for attempt in 0..<2 {
            let reply = try await core.run(script)
            do {
                parsed = .some(try SafariSnapshotParser.parse(reply, markers: markers))
                break
            } catch SnapshotParseError.inconsistent(let detail) {
                // A tab opened or closed between two of the script's events. Once more, at once.
                if attempt == 1 { throw DriverError.failed("The browser's answer kept changing: \(detail).") }
            } catch {
                throw DriverError.failed("The browser's answer was not understood: \(error).")
            }
        }
        guard let answered = parsed else { throw DriverError.failed("No answer.") }
        guard let windows = answered else { return .notRunning(entry.id) }

        let ids = session.withLock { $0.tracker.assign(windows) }
        let browser = entry.id
        let snapshot = BrowserSnapshot(browser: browser, isRunning: true, windows: windows.enumerated().map { w, window in
            WindowSnapshot(
                ref: WindowRef(browser: browser, id: window.id),
                kind: .normal,
                tabs: window.tabs.enumerated().map { t, tab in
                    TabSnapshot(
                        ref: TabRef(browser: browser, windowID: window.id, id: ids[w][t]),
                        index: t, title: tab.title, url: tab.url,
                        isActive: t + 1 == window.currentTabIndex,
                        // Safari's dictionary has no "loading" property.
                        isLoading: false)
                },
                frame: window.frame,
                isFrontmost: window.position == 1,
                isMinimized: window.isMinimized)
        })
        core.hub.offer(snapshot)
        return snapshot
    }

    private func snapshotScript() -> (BrowserScript, SafariPrivateWindowMarkers) {
        let applicationURL = core.applicationURL
        return session.withLock { session in
            if let script = session.snapshotScript, let markers = session.markers { return (script, markers) }
            let markers = session.markers ?? SafariPrivateWindowMarkers.installed(safariAt: applicationURL)
            let script = scripts.snapshot(markers: markers)
            session.markers = markers
            session.snapshotScript = script
            return (script, markers)
        }
    }

    // MARK: Opening

    @discardableResult
    public func open(_ request: OpenRequest) async throws -> OpenResult {
        guard let applicationURL = core.applicationURL else { throw DriverError.notInstalled }
        guard let scheme = request.url.scheme, !scheme.isEmpty else {
            throw DriverError.failed("The address has no scheme.")
        }
        let url = request.url.absoluteString

        if core.process() == nil, await core.accessStatus() == .granted {
            // Consent is known from earlier. Start Safari first, so the page can be placed exactly.
            try await core.launch()
        }
        if core.process() != nil, await core.accessStatus() == .granted,
           let result = try await openThroughAppleEvents(request, url: url) {
            core.hub.pollSoon()
            return result
        }

        // Not allowed to control Safari (yet): Safari opens the address itself, in a tab or a window
        // as it is set up to. No consent is needed for that, and nothing can be said about the tab.
        do {
            try await core.environment.workspace.open([request.url], withApplicationAt: applicationURL, activate: request.activate)
        } catch {
            throw DriverError(underlying: error)
        }
        core.hub.pollSoon()
        return OpenResult(tab: nil, window: nil)
    }

    /// Nil means "nothing was changed and this way is closed": the caller lets Safari open the address itself.
    private func openThroughAppleEvents(_ request: OpenRequest, url: String) async throws -> OpenResult? {
        switch request.placement {
        case .tab(let target):
            guard let snapshot = try? await snapshot() else {
                try Task.checkCancellation()
                return nil
            }
            let window = target.flatMap { wanted in snapshot.windows.first { $0.ref == wanted } }
                ?? snapshot.windows.first(where: \.isFrontmost) ?? snapshot.windows.first
            if let window, let windowID = Int(window.ref.id) {
                let reply = try await core.run(
                    scripts.openTab(inWindow: windowID, url: url, activate: request.activate), target: .window)
                let (status, rest) = ScriptReply.parse(reply)
                if status == ScriptReply.ok, rest.count >= 2, let index = rest[1].intValue {
                    return await located(windowID: windowID, tabIndex: index)
                }
                if status == ScriptReply.notRunning { return nil }
                if status != ScriptReply.noWindow { throw DriverError.failed("Unexpected answer to opening a tab.") }
            }
            // No ordinary window to put a tab in: the address gets a window of its own.
            return try await openWindow(url: url, frame: nil, activate: request.activate)
        case .newWindow:
            return try await openWindow(url: url, frame: nil, activate: request.activate)
        case .miniWindow(let frame):
            return try await openWindow(url: url, frame: frame ?? core.defaultMiniWindowFrame(), activate: request.activate)
        }
    }

    private func openWindow(url: String, frame: WindowFrame?, activate: Bool) async throws -> OpenResult? {
        let reply = try await core.run(scripts.openWindow(url: url, frame: frame, activate: activate), target: .window)
        let (status, rest) = ScriptReply.parse(reply)
        switch status {
        case ScriptReply.ok:
            guard let windowID = rest.first?.intValue else { return OpenResult(tab: nil, window: nil) }
            return await located(windowID: windowID, tabIndex: 1)
        case "opened":
            return OpenResult(tab: nil, window: nil)
        case ScriptReply.notRunning:
            return nil
        default:
            throw DriverError.failed("Unexpected answer to opening a window.")
        }
    }

    /// The refs of a tab Safari has just reported by window id and position.
    private func located(windowID: Int, tabIndex: Int) async -> OpenResult {
        let ref = WindowRef(browser: entry.id, id: String(windowID))
        guard let window = (try? await snapshot())?.window(ref) else { return OpenResult(tab: nil, window: nil) }
        let tab = window.tabs.indices.contains(tabIndex - 1) ? window.tabs[tabIndex - 1].ref : nil
        return OpenResult(tab: tab, window: ref)
    }

    // MARK: Acting on windows and tabs

    public func focus(tab: TabRef) async throws {
        try await onTab(tab) { self.scripts.focusTab(windowID: $0, index: $1, expectedURL: $2) }
    }

    public func close(tab: TabRef) async throws {
        try await onTab(tab) { self.scripts.closeTab(windowID: $0, index: $1, expectedURL: $2) }
    }

    public func navigate(tab: TabRef, to url: URL) async throws {
        guard let scheme = url.scheme, !scheme.isEmpty else { throw DriverError.failed("The address has no scheme.") }
        try await onTab(tab) { self.scripts.navigate(windowID: $0, index: $1, expectedURL: $2, to: url.absoluteString) }
    }

    public func focus(window: WindowRef) async throws {
        try await onWindow(window) { self.scripts.focusWindow($0) }
    }

    public func close(window: WindowRef) async throws {
        try await onWindow(window) { self.scripts.closeWindow($0) }
    }

    public func setFrame(_ frame: WindowFrame, of window: WindowRef) async throws {
        try await onWindow(window) { self.scripts.setFrame(frame, ofWindow: $0) }
    }

    private func onWindow(_ window: WindowRef, _ make: (Int) -> BrowserScript) async throws {
        guard window.browser == entry.id, let windowID = Int(window.id) else { throw DriverError.windowNotFound }
        try await core.requireReady()
        // Only a window this driver lists can be acted on. A private window is never listed, so it
        // cannot be moved, focused or closed even by a caller that guessed its id. A window that is
        // not known from the last look gets one fresh look before it is given up.
        if !isListed(window.id) {
            guard try await snapshot().isRunning else { throw DriverError.notRunning }
            guard isListed(window.id) else { throw DriverError.windowNotFound }
        }
        let reply = try await core.run(make(windowID), target: .window)
        switch ScriptReply.parse(reply).status {
        case ScriptReply.ok:
            core.hub.pollSoon()
        case ScriptReply.notRunning:
            throw DriverError.notRunning
        case ScriptReply.noWindow:
            throw DriverError.windowNotFound
        default:
            throw DriverError.failed("Unexpected answer from the browser.")
        }
    }

    private func isListed(_ windowID: String) -> Bool {
        session.withLock { $0.tracker.lists(window: windowID) }
    }

    /// Finds where the tab is now, then acts on that position, guarded by the address it shows.
    /// If the tab strip changed in the instant between the two, looks again once.
    private func onTab(_ tab: TabRef, _ make: (Int, Int, String) -> BrowserScript) async throws {
        guard tab.browser == entry.id else { throw DriverError.tabNotFound }
        try await core.requireReady()
        for _ in 0..<2 {
            guard try await snapshot().isRunning else { throw DriverError.notRunning }
            guard let location = session.withLock({ $0.tracker.location(of: tab.id) }),
                  let windowID = Int(location.windowID) else { throw DriverError.tabNotFound }
            let reply = try await core.run(make(windowID, location.index, location.url), target: .tab)
            switch ScriptReply.parse(reply).status {
            case ScriptReply.ok:
                core.hub.pollSoon()
                return
            case ScriptReply.notRunning:
                throw DriverError.notRunning
            case ScriptReply.noWindow, ScriptReply.stale:
                continue
            default:
                throw DriverError.failed("Unexpected answer from the browser.")
            }
        }
        throw DriverError.tabNotFound
    }
}
