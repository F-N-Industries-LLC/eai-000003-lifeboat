import Foundation

/// How a driver knows which windows are private, so the limit can be stated in settings (constitution 5).
public enum PrivateWindowDetection: String, Sendable {
    /// The browser's scripting dictionary reports it (`mode` of a Chromium window).
    case reportedByBrowser
    /// The dictionary does not report it. Private windows are recognised by the marker the browser
    /// puts in their window title (Safari).
    case windowTitleMarker
}

/// The driver for every Chromium-family browser: Google Chrome and its Beta, Dev and Canary channels,
/// Chromium, Brave, Microsoft Edge, Vivaldi and Opera. One class; the catalogue entry says which.
///
/// - Reading and changing windows and tabs goes through Apple Events (see `ChromiumScripts`).
/// - Opening in a named profile and opening the chromeless mini window go through the browser's
///   command line (`--profile-directory`, `--app`), which reaches a running browser too. Opening this
///   way needs no Automation consent, so a link can be opened even before the user has allowed
///   anything; only finding the new tab afterwards does.
/// - Incognito windows are never listed and never acted on.
public final class ChromiumDriver: BrowserDriver, @unchecked Sendable {
    public let entry: BrowserCatalogEntry
    public let descriptor: BrowserDescriptor
    /// The browser's "Local State" file, from which `profiles()` reads. Never written.
    public let localStateURL: URL
    public let privateWindowDetection = PrivateWindowDetection.reportedByBrowser

    private let core: DriverCore
    private let scripts: ChromiumScripts
    private let session = Locked(Session())
    private let gate = AsyncGate()

    /// What is remembered about the running browser. Void when it quits: window and tab ids start over.
    private struct Session {
        var idsAreNumeric = false
        var appWindowIDs: Set<String> = []
        var windowProfiles: [String: String] = [:]
        var pending: [PendingOpen] = []
    }

    /// Something asked of the browser through its command line, whose tab or window has not been seen yet.
    private struct PendingOpen {
        enum Kind { case tab, newWindow, appWindow }
        let token = UUID()
        var url: String
        var kind: Kind
        var frame: WindowFrame?
        var profile: String?
        /// Windows and tabs that existed just before. Nil when the browser was not running, or could not be asked.
        var knownWindowIDs: Set<String>?
        var knownTabIDs: Set<String>?
        var expires: Date
        var result: OpenResult?
    }

    /// - Parameters:
    ///   - entry: a Chromium-family row of `BrowserCatalogEntry.all`.
    ///   - environment: the system, or test doubles.
    ///   - localStateURL: where to read profiles from. Defaults to
    ///     `<Application Support>/<entry.applicationSupportPath>/Local State`.
    public init(entry: BrowserCatalogEntry, environment: DriverEnvironment = .system, localStateURL: URL? = nil) {
        precondition(entry.family == .chromium, "ChromiumDriver needs a Chromium-family catalogue entry")
        self.entry = entry
        self.descriptor = entry.descriptor
        self.localStateURL = localStateURL ?? environment.applicationSupportDirectory
            .appendingPathComponent(entry.applicationSupportPath ?? entry.displayName, isDirectory: true)
            .appendingPathComponent("Local State", isDirectory: false)
        self.core = DriverCore(entry: entry, environment: environment)
        self.scripts = ChromiumScripts(bundleIdentifier: entry.bundleIdentifier, timeout: environment.timing.scriptTimeout)
        core.onSessionChange { [weak self] in self?.resetSession() }
        core.hub.setHandlers(PollingEventHub.Handlers(
            accessStatus: { [weak self] in await self?.accessStatus() ?? .notInstalled },
            snapshot: { [weak self] in
                guard let self else { throw DriverError.notRunning }
                return try await self.snapshot()
            },
            browserDidQuit: { [weak self] in self?.core.noteSession(nil) }))
    }

    /// The driver for one of the Chromium-family ids, or nil for any other id.
    public convenience init?(browser: BrowserID, environment: DriverEnvironment = .system) {
        guard let entry = BrowserCatalogEntry.entry(for: browser), entry.family == .chromium else { return nil }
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

    public func profiles() async -> [BrowserProfile] {
        guard entry.capabilities.profiles else { return [] }
        return ChromiumProfileReader.profiles(localStateURL: localStateURL)
    }

    // MARK: What the driver remembers about windows

    /// Windows this driver opened as chromeless mini windows and that are still open. The scripting
    /// dictionary cannot tell an app-mode window from an ordinary one, so the driver remembers.
    public var appWindowIDs: Set<String> { session.withLock { $0.appWindowIDs } }

    /// Tells the driver about mini windows opened before Lifeboat last quit, so they are reported as
    /// `.app` again. Ids of windows that no longer exist are forgotten at the next snapshot.
    public func adoptAppWindows(_ ids: Set<String>) {
        session.withLock { $0.appWindowIDs.formUnion(ids) }
    }

    /// The profile a window was opened with through this driver, if it was. Nothing outside the
    /// browser reports which profile a window belongs to (build document, section 12).
    public func profile(of window: WindowRef) -> String? {
        guard window.browser == entry.id else { return nil }
        return session.withLock { $0.windowProfiles[window.id] }
    }

    private func resetSession() {
        session.withLock { session in
            session.idsAreNumeric = false
            session.appWindowIDs.removeAll()
            session.windowProfiles.removeAll()
            // Requests made of the browser that just went away. One made while no browser was
            // running is still waiting for the browser that is starting.
            session.pending.removeAll { $0.knownWindowIDs != nil }
        }
    }

    // MARK: Snapshot

    public func snapshot() async throws -> BrowserSnapshot {
        guard core.isInstalled else { throw DriverError.notInstalled }
        guard core.process() != nil else { return .notRunning(entry.id) }
        try DriverCore.requireAccess(await core.accessStatus())
        return try await gate.run { try await self.takeSnapshot() }
    }

    private func takeSnapshot() async throws -> BrowserSnapshot {
        var parsed: ChromiumSnapshotParser.Result?
        for attempt in 0..<2 {
            let reply = try await core.run(scripts.snapshot)
            do {
                parsed = try ChromiumSnapshotParser.parse(reply, browser: entry.id, appWindowIDs: appWindowIDs)
                break
            } catch SnapshotParseError.inconsistent(let detail) {
                // A window or tab changed between two of the script's events. Once more, at once.
                if attempt == 1 { throw DriverError.failed("The browser's answer kept changing: \(detail).") }
            } catch {
                throw DriverError.failed("The browser's answer was not understood: \(error).")
            }
        }
        guard var result = parsed else { throw DriverError.failed("No answer.") }
        guard result.snapshot.isRunning else { return result.snapshot }

        let framesToApply = ingest(&result)
        for (frame, window) in framesToApply {
            // A mini window that has just been recognised gets the size it was asked for.
            _ = try? await core.run(scripts.setFrame(frame, of: objectID(window.id)), target: .window)
        }
        core.hub.offer(result.snapshot)
        if !framesToApply.isEmpty { core.hub.pollSoon() }
        return result.snapshot
    }

    /// Folds a fresh snapshot into what the driver remembers: forgets closed windows, and recognises
    /// windows and tabs that were asked for through the command line.
    private func ingest(_ result: inout ChromiumSnapshotParser.Result) -> [(WindowFrame, WindowRef)] {
        let now = core.environment.now()
        let snapshot = result.snapshot
        let idsAreNumeric = result.idsAreNumeric
        let (appWindows, frames): (Set<String>, [(WindowFrame, WindowRef)]) = session.withLock { session in
            session.idsAreNumeric = idsAreNumeric
            let present = Set(snapshot.windows.map(\.ref.id))
            session.appWindowIDs.formIntersection(present)
            session.windowProfiles = session.windowProfiles.filter { present.contains($0.key) }
            session.pending.removeAll { $0.result == nil && $0.expires < now }

            var frames: [(WindowFrame, WindowRef)] = []
            for position in session.pending.indices where session.pending[position].result == nil {
                let pending = session.pending[position]
                guard let found = Self.match(pending, in: snapshot, appWindowIDs: session.appWindowIDs),
                      let window = found.window else { continue }
                session.pending[position].result = found
                if pending.kind == .appWindow { session.appWindowIDs.insert(window.id) }
                if let profile = pending.profile { session.windowProfiles[window.id] = profile }
                if let frame = pending.frame { frames.append((frame, window)) }
            }
            // Keep answers only for callers that may still collect them.
            session.pending.removeAll { $0.result != nil && $0.expires < now }
            return (session.appWindowIDs, frames)
        }
        for position in result.snapshot.windows.indices where appWindows.contains(result.snapshot.windows[position].ref.id) {
            result.snapshot.windows[position].kind = .app
        }
        return frames
    }

    private static func match(_ pending: PendingOpen, in snapshot: BrowserSnapshot, appWindowIDs: Set<String>) -> OpenResult? {
        switch pending.kind {
        case .appWindow:
            let candidates = snapshot.windows.filter { window in
                window.tabs.count == 1 && !appWindowIDs.contains(window.ref.id)
                    && !(pending.knownWindowIDs?.contains(window.ref.id) ?? false)
            }
            if let exact = candidates.first(where: { AddressMatch.same($0.tabs[0].url, pending.url) }) {
                return OpenResult(tab: exact.tabs[0].ref, window: exact.ref)
            }
            // The page may have redirected before the first look. With a known "before", a single
            // new one-tab window showing a page of the same kind is taken to be the one that was
            // asked for. A window the user opens at that very moment shows the browser's own
            // new-tab page, and must never be mistaken for a mini window (and resized).
            if pending.knownWindowIDs != nil, candidates.count == 1,
               AddressMatch.couldBeRedirect(from: pending.url, to: candidates[0].tabs[0].url) {
                return OpenResult(tab: candidates[0].tabs[0].ref, window: candidates[0].ref)
            }
            return nil
        case .tab, .newWindow:
            let candidates = snapshot.windows.flatMap { window -> [TabSnapshot] in
                if window.kind == .app || appWindowIDs.contains(window.ref.id) { return [] }
                if pending.kind == .newWindow, pending.knownWindowIDs?.contains(window.ref.id) ?? false { return [] }
                return window.tabs.filter { !(pending.knownTabIDs?.contains($0.ref.id) ?? false) }
            }
            if let exact = candidates.first(where: { AddressMatch.same($0.url, pending.url) }) {
                return OpenResult(tab: exact.ref, window: exact.ref.window)
            }
            if pending.knownTabIDs != nil, candidates.count == 1,
               AddressMatch.couldBeRedirect(from: pending.url, to: candidates[0].url) {
                return OpenResult(tab: candidates[0].ref, window: candidates[0].ref.window)
            }
            return nil
        }
    }

    // MARK: Opening

    @discardableResult
    public func open(_ request: OpenRequest) async throws -> OpenResult {
        guard let applicationURL = core.applicationURL else { throw DriverError.notInstalled }
        // The address becomes a command-line argument or an AppleScript string. It must be a full
        // address, so that it can never be read as a command-line switch.
        guard let scheme = request.url.scheme, !scheme.isEmpty else {
            throw DriverError.failed("The address has no scheme.")
        }
        let url = request.url.absoluteString
        let profile: String? = {
            guard entry.capabilities.profiles, let wanted = request.profile,
                  ChromiumProfileReader.isSafeDirectoryName(wanted) else { return nil }
            return wanted
        }()

        let wasRunning = core.process() != nil
        let scriptable: Bool
        if wasRunning {
            scriptable = await core.accessStatus() == .granted
        } else {
            scriptable = false
        }

        if scriptable, let result = try await openThroughAppleEvents(request, url: url, profile: profile) {
            core.hub.pollSoon()
            return result
        }
        return try await openThroughCommandLine(
            request, url: url, profile: profile, applicationURL: applicationURL,
            wasRunning: wasRunning, scriptable: scriptable)
    }

    /// The exact way: the browser itself reports the ids of what it made. Returns nil for what Apple
    /// Events cannot do (pick a profile, make a chromeless window).
    private func openThroughAppleEvents(_ request: OpenRequest, url: String, profile: String?) async throws -> OpenResult? {
        switch request.placement {
        case .tab(let target):
            // If the browser cannot even be asked what is open, nothing has been changed yet and the
            // command line can still open the link.
            guard let snapshot = try? await snapshot() else {
                try Task.checkCancellation()
                return nil
            }
            if let window = Self.chooseWindow(target: target, profile: profile, in: snapshot, profiles: session.withLock { $0.windowProfiles }) {
                let reply = try await core.run(
                    scripts.openTab(in: objectID(window.id), url: url, activate: request.activate), target: .window)
                let (status, rest) = ScriptReply.parse(reply)
                if status == ScriptReply.ok, let result = openResult(from: rest) { return result }
                if status == ScriptReply.notRunning { return nil }
                if status != ScriptReply.noWindow { throw DriverError.failed("Unexpected answer to opening a tab.") }
            }
            // No ordinary window to put a tab in: the address gets a window of its own.
            if profile != nil { return nil }
            return try await openWindowThroughAppleEvents(url: url, frame: nil, activate: request.activate)
        case .newWindow:
            if profile != nil { return nil }
            return try await openWindowThroughAppleEvents(url: url, frame: nil, activate: request.activate)
        case .miniWindow(let frame):
            if entry.capabilities.chromelessMiniWindow || profile != nil { return nil }
            // A browser without a chromeless window gets a small ordinary one.
            return try await openWindowThroughAppleEvents(
                url: url, frame: frame ?? core.defaultMiniWindowFrame(), activate: request.activate)
        }
    }

    private func openWindowThroughAppleEvents(url: String, frame: WindowFrame?, activate: Bool) async throws -> OpenResult? {
        let reply = try await core.run(scripts.openWindow(url: url, frame: frame, activate: activate), target: .window)
        let (status, rest) = ScriptReply.parse(reply)
        if status == ScriptReply.notRunning { return nil }
        guard status == ScriptReply.ok, let result = openResult(from: rest) else {
            throw DriverError.failed("Unexpected answer to opening a window.")
        }
        return result
    }

    private func openResult(from values: [ScriptValue]) -> OpenResult? {
        guard values.count >= 2, let windowID = values[0].textValue, let tabID = values[1].textValue,
              !windowID.isEmpty, !tabID.isEmpty else { return nil }
        return OpenResult(tab: TabRef(browser: entry.id, windowID: windowID, id: tabID),
                          window: WindowRef(browser: entry.id, id: windowID))
    }

    /// The window a new tab goes into: the one asked for if it is an ordinary window that still
    /// exists, otherwise the frontmost ordinary window (of the wanted profile, when one is wanted).
    private static func chooseWindow(target: WindowRef?, profile: String?, in snapshot: BrowserSnapshot,
                                     profiles: [String: String]) -> WindowRef? {
        let ordinary = snapshot.windows.filter { $0.kind == .normal }
        if let target, let named = ordinary.first(where: { $0.ref == target }) { return named.ref }
        let eligible = profile == nil ? ordinary : ordinary.filter { profiles[$0.ref.id] == profile }
        // Windows are listed front to back.
        return (eligible.first(where: \.isFrontmost) ?? eligible.first)?.ref
    }

    /// The command-line way: works for profiles, for the chromeless window, for a browser that is
    /// not running and for one Lifeboat may not control. The new tab is then looked for.
    private func openThroughCommandLine(_ request: OpenRequest, url: String, profile: String?, applicationURL: URL,
                                        wasRunning: Bool, scriptable: Bool) async throws -> OpenResult {
        var arguments: [String] = []
        if let profile { arguments.append("--profile-directory=\(profile)") }
        var kind = PendingOpen.Kind.tab
        var frame: WindowFrame?
        switch request.placement {
        case .tab:
            arguments.append(url)
        case .newWindow:
            kind = .newWindow
            arguments += ["--new-window", url]
        case .miniWindow(let wanted):
            let target = wanted ?? core.defaultMiniWindowFrame()
            frame = target
            if entry.capabilities.chromelessMiniWindow {
                kind = .appWindow
                arguments.append("--app=\(url)")
            } else {
                kind = .newWindow
                arguments += ["--new-window", url]
            }
            if !wasRunning {
                // Only a browser that is just starting honours these. A running one is sized
                // through Apple Events once its new window has been found.
                arguments.append("--window-size=\(AppleScriptLiteral.whole(target.width)),\(AppleScriptLiteral.whole(target.height))")
                arguments.append("--window-position=\(AppleScriptLiteral.whole(target.x)),\(AppleScriptLiteral.whole(target.y))")
            }
        }

        // What exists now, so that what appears next can be told apart.
        let before: BrowserSnapshot? = scriptable ? try? await snapshot() : nil
        let pending = PendingOpen(
            url: url, kind: kind, frame: frame, profile: profile,
            knownWindowIDs: before.map { Set($0.windows.map(\.ref.id)) },
            knownTabIDs: before.map { Set($0.allTabs.map(\.ref.id)) },
            expires: core.environment.now().addingTimeInterval(core.timing.pendingOpenLifetime))
        session.withLock { session in
            session.pending.append(pending)
            if session.pending.count > 16 { session.pending.removeFirst(session.pending.count - 16) }
        }

        do {
            if wasRunning, core.process() != nil {
                guard let executable = core.environment.workspace.executableURL(forApplicationAt: applicationURL) else {
                    throw DriverError.failed("The browser's program was not found inside its application.")
                }
                try core.environment.workspace.runExecutable(at: executable, arguments: arguments)
            } else {
                try await core.environment.workspace.launchApplication(
                    at: applicationURL, arguments: arguments, activate: request.activate)
            }
        } catch {
            session.withLock { session in session.pending.removeAll { $0.token == pending.token } }
            throw DriverError(underlying: error)
        }
        core.hub.pollSoon()

        // Without consent there is nothing to look with. The link is open; that is all that can be said.
        if wasRunning && !scriptable { return OpenResult(tab: nil, window: nil) }

        let patience = wasRunning ? core.timing.resolveTimeout : core.timing.coldResolveTimeout
        let attempts = max(1, Int((patience / max(0.01, core.timing.resolveInterval)).rounded(.up)))
        for _ in 0..<attempts {
            try await core.environment.clock.sleep(seconds: core.timing.resolveInterval)
            guard let process = core.process(), process.hasFinishedLaunching else { continue }
            let status = await core.accessStatus()
            if status == .denied || status == .notDetermined { break }
            guard status == .granted else { continue }
            _ = try? await snapshot()
            if let result = collect(pending.token) { return result }
        }
        // Not seen yet: the browser is still starting. A later snapshot will still recognise the
        // window (and size a mini window) for as long as the request is remembered.
        return OpenResult(tab: nil, window: nil)
    }

    private func collect(_ token: UUID) -> OpenResult? {
        session.withLock { session in
            guard let position = session.pending.firstIndex(where: { $0.token == token }),
                  let result = session.pending[position].result else { return nil }
            session.pending.remove(at: position)
            return result
        }
    }

    // MARK: Acting on windows and tabs

    public func focus(tab: TabRef) async throws {
        try await onTab(tab) { self.scripts.focusTab(window: $0, tab: $1) }
    }

    public func close(tab: TabRef) async throws {
        try await onTab(tab) { self.scripts.closeTab(window: $0, tab: $1) }
    }

    public func navigate(tab: TabRef, to url: URL) async throws {
        guard let scheme = url.scheme, !scheme.isEmpty else { throw DriverError.failed("The address has no scheme.") }
        try await onTab(tab) { self.scripts.navigate(window: $0, tab: $1, url: url.absoluteString) }
    }

    public func focus(window: WindowRef) async throws {
        try await onWindow(window) { self.scripts.focusWindow($0) }
    }

    public func close(window: WindowRef) async throws {
        try await onWindow(window) { self.scripts.closeWindow($0) }
    }

    public func setFrame(_ frame: WindowFrame, of window: WindowRef) async throws {
        try await onWindow(window) { self.scripts.setFrame(frame, of: $0) }
    }

    private func objectID(_ text: String) -> ChromiumObjectID {
        ChromiumObjectID(text, numeric: session.withLock { $0.idsAreNumeric })
    }

    private func onWindow(_ window: WindowRef, _ make: (ChromiumObjectID) -> BrowserScript) async throws {
        guard window.browser == entry.id else { throw DriverError.windowNotFound }
        try await core.requireReady()
        let reply = try await core.run(make(objectID(window.id)), target: .window)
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

    private func onTab(_ tab: TabRef, _ make: (ChromiumObjectID, ChromiumObjectID) -> BrowserScript) async throws {
        guard tab.browser == entry.id else { throw DriverError.tabNotFound }
        try await core.requireReady()
        var windowID = tab.windowID
        for attempt in 0..<2 {
            let reply = try await core.run(make(objectID(windowID), objectID(tab.id)), target: .tab)
            switch ScriptReply.parse(reply).status {
            case ScriptReply.ok:
                core.hub.pollSoon()
                return
            case ScriptReply.notRunning:
                throw DriverError.notRunning
            case ScriptReply.noWindow, ScriptReply.noTab:
                guard attempt == 0 else { throw DriverError.tabNotFound }
                // A tab keeps its id when it is dragged to another window. Look for it there.
                let snapshot = try await snapshot()
                guard let moved = snapshot.allTabs.first(where: { $0.ref.id == tab.id }),
                      moved.ref.windowID != windowID else { throw DriverError.tabNotFound }
                windowID = moved.ref.windowID
            default:
                throw DriverError.failed("Unexpected answer from the browser.")
            }
        }
        throw DriverError.tabNotFound
    }
}
