import Foundation

/// What the Chromium and Safari drivers have in common: finding the application, knowing whether it
/// runs, Automation consent, running scripts with errors mapped onto the driver contract, starting
/// the browser, and the polling event stream.
final class DriverCore: @unchecked Sendable {
    private struct State {
        /// The last definite answer about Automation consent, kept while the browser is not running
        /// (the system only answers for a running browser).
        var knownAccess: AccessStatus?
        /// Consent was confirmed for this process. Trusted until a script is refused, so a poll
        /// does not ask the consent database every second.
        var grantedPID: Int32?
        /// The browser process seen last, to notice a quit or a restart.
        var sessionPID: Int32?
        var sessionDidChange: (@Sendable () -> Void)?
    }

    let entry: BrowserCatalogEntry
    let environment: DriverEnvironment
    let runner: any ScriptRunner
    let hub: PollingEventHub
    private let state = Locked(State())

    init(entry: BrowserCatalogEntry, environment: DriverEnvironment) {
        self.entry = entry
        self.environment = environment
        self.runner = environment.makeScriptRunner(entry)
        self.hub = PollingEventHub(
            browser: entry.id, bundleIdentifier: entry.bundleIdentifier, workspace: environment.workspace,
            clock: environment.clock, timing: environment.timing, now: environment.now)
    }

    var timing: DriverTiming { environment.timing }

    /// Called whenever the browser process turns out not to be the one seen before: its window ids,
    /// tab ids and anything remembered about them are void.
    func onSessionChange(_ handler: @escaping @Sendable () -> Void) {
        state.withLock { $0.sessionDidChange = handler }
    }

    // MARK: Presence

    var applicationURL: URL? {
        environment.workspace.applicationURL(forBundleIdentifier: entry.bundleIdentifier)
    }

    var isInstalled: Bool { applicationURL != nil }

    /// The running browser, or nil. Notices a changed process on the way.
    func process() -> BrowserProcess? {
        let process = isInstalled ? environment.workspace.runningProcess(forBundleIdentifier: entry.bundleIdentifier) : nil
        noteSession(process?.processIdentifier)
        return process
    }

    func noteSession(_ pid: Int32?) {
        let handler: (@Sendable () -> Void)? = state.withLock { state in
            guard state.sessionPID != pid else { return nil }
            let hadSession = state.sessionPID != nil
            state.sessionPID = pid
            state.grantedPID = nil
            return hadSession ? state.sessionDidChange : nil
        }
        handler?()
    }

    // MARK: Automation consent

    func accessStatus() async -> AccessStatus {
        guard isInstalled else { return .notInstalled }
        guard let process = process() else { return rememberedAccess() ?? .browserNotRunning }
        if state.withLock({ $0.grantedPID == process.processIdentifier }) { return .granted }
        var consent = await environment.automation.consent(
            forBundleIdentifier: entry.bundleIdentifier, askUserIfNeeded: false)
        if consent == .targetNotRunning {
            // The system says there is nothing to ask about, yet the browser is running. Seen with
            // Chrome 158 on a driver's first question, moments after Chrome had been handed a
            // command line. The question shows nothing and changes nothing, so it is put once
            // more a moment later before the browser is called not running.
            try? await environment.clock.sleep(seconds: timing.resolveInterval)
            guard self.process()?.processIdentifier == process.processIdentifier else {
                return rememberedAccess() ?? .browserNotRunning
            }
            consent = await environment.automation.consent(
                forBundleIdentifier: entry.bundleIdentifier, askUserIfNeeded: false)
        }
        return record(consent, pid: process.processIdentifier)
    }

    func requestAccess() async -> AccessStatus {
        guard isInstalled else { return .notInstalled }
        guard let process = process() else { return rememberedAccess() ?? .browserNotRunning }
        let before = state.withLock { $0.knownAccess }
        let consent = await environment.automation.consent(
            forBundleIdentifier: entry.bundleIdentifier, askUserIfNeeded: true)
        let status = record(consent, pid: process.processIdentifier)
        if status != before { hub.noteAccess(status, announce: true) }
        if status == .granted { hub.pollSoon() }
        return status
    }

    /// A definite earlier answer (granted or denied), which still stands while the browser is closed.
    private func rememberedAccess() -> AccessStatus? {
        let known = state.withLock { $0.knownAccess }
        return (known == .granted || known == .denied) ? known : nil
    }

    private func record(_ consent: AutomationConsent, pid: Int32) -> AccessStatus {
        let status = consent.accessStatus
        switch status {
        case .granted:
            state.withLock {
                $0.knownAccess = .granted
                $0.grantedPID = pid
            }
            return .granted
        case .denied, .notDetermined:
            // `.unknown` codes land on `.notDetermined` too; they must not erase a definite answer.
            if case .unknown = consent { return rememberedAccess() ?? .notDetermined }
            state.withLock {
                $0.knownAccess = status
                $0.grantedPID = nil
            }
            return status
        case .browserNotRunning, .notInstalled:
            // The browser is still starting, or just quit.
            return rememberedAccess() ?? .browserNotRunning
        }
    }

    static func requireAccess(_ status: AccessStatus) throws {
        switch status {
        case .granted: return
        case .denied: throw DriverError.accessDenied
        case .notDetermined: throw DriverError.accessNotDetermined
        case .browserNotRunning: throw DriverError.notRunning
        case .notInstalled: throw DriverError.notInstalled
        }
    }

    /// The checks every request that needs a running, consenting browser starts with.
    /// Nothing is ever sent to a browser that has not been allowed, so no request can bring up
    /// the consent prompt by accident; only `requestAccess()` does.
    func requireReady() async throws {
        guard isInstalled else { throw DriverError.notInstalled }
        guard process() != nil else { throw DriverError.notRunning }
        try Self.requireAccess(await accessStatus())
    }

    // MARK: Scripts

    func run(_ script: BrowserScript, target: ScriptTarget = .browser) async throws -> ScriptValue {
        do {
            return try await runner.run(script)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let mapped = DriverError(underlying: error, target: target)
            if mapped == .accessDenied || mapped == .accessNotDetermined {
                // Consent was withdrawn in System Settings while the browser kept running.
                let status: AccessStatus = mapped == .accessDenied ? .denied : .notDetermined
                state.withLock {
                    $0.knownAccess = status
                    $0.grantedPID = nil
                }
                hub.noteAccess(status)
            }
            throw mapped
        }
    }

    // MARK: Starting

    func launch() async throws {
        guard let applicationURL else { throw DriverError.notInstalled }
        if let process = process(), process.hasFinishedLaunching { return }
        if process() == nil {
            try await environment.workspace.launchApplication(at: applicationURL, arguments: [], activate: false)
        }
        try await waitUntilLaunched()
        hub.pollSoon()
    }

    /// Returns once the browser has finished starting and can be sent a request.
    func waitUntilLaunched() async throws {
        let attempts = max(1, Int((timing.launchTimeout / max(0.01, timing.resolveInterval)).rounded(.up)))
        for _ in 0..<attempts {
            if let process = process(), process.hasFinishedLaunching { return }
            try await environment.clock.sleep(seconds: timing.resolveInterval)
        }
        if let process = process(), process.hasFinishedLaunching { return }
        throw DriverError.timedOut
    }

    // MARK: Windows nobody gave a frame for

    static let miniWindowSize = (width: 520.0, height: 720.0)

    /// A mini window centred on the main display.
    func defaultMiniWindowFrame() -> WindowFrame {
        let size = Self.miniWindowSize
        guard let display = environment.workspace.mainDisplayFrame() else {
            return WindowFrame(x: 200, y: 120, width: size.width, height: size.height)
        }
        let width = min(size.width, display.width)
        let height = min(size.height, max(200, display.height - 80))
        return WindowFrame(
            x: (display.x + (display.width - width) / 2).rounded(),
            y: (display.y + max(40, (display.height - height) / 2)).rounded(),
            width: width, height: height)
    }
}

/// Reading the short replies the action scripts give: a list whose first item names the outcome.
enum ScriptReply {
    static let ok = "ok"
    static let notRunning = "not-running"
    static let noWindow = "no-window"
    static let noTab = "no-tab"
    /// The tab at the expected position is no longer the expected one (Safari).
    static let stale = "stale"

    static func parse(_ value: ScriptValue) -> (status: String, rest: [ScriptValue]) {
        switch value {
        case .list(let items):
            guard let first = items.first?.textValue else { return ("", []) }
            return (first, Array(items.dropFirst()))
        case .text(let text):
            return (text, [])
        default:
            return ("", [])
        }
    }
}

/// Comparing an address that was asked for with the address a tab reports, to recognise a tab that
/// was opened through the command line. Used for matching only, never for storage.
enum AddressMatch {
    /// Scheme and host lowercased, a leading `www.` dropped, no fragment, no trailing slash
    /// (the normalisation of shared/schema/README.md).
    static func key(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed), let scheme = components.scheme else {
            return trimmed
        }
        components.scheme = scheme.lowercased()
        components.fragment = nil
        if let host = components.host {
            var lowered = host.lowercased()
            if lowered.hasPrefix("www.") { lowered.removeFirst(4) }
            components.host = lowered
        }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path
        return components.string ?? trimmed
    }

    /// True when a tab at `reported` is where a request for `requested` would have landed.
    /// A browser may have upgraded `http` to `https` on the way.
    static func same(_ reported: String, _ requested: String) -> Bool {
        let reportedKey = key(reported)
        guard !reportedKey.isEmpty else { return false }
        let requestedKey = key(requested)
        if reportedKey == requestedKey { return true }
        if requestedKey.hasPrefix("http://") {
            return reportedKey == "https://" + requestedKey.dropFirst("http://".count)
        }
        return false
    }

    /// True when a tab at `reported` may be where a request for `requested` ended up after the site
    /// sent the browser on: both are web pages, or both have the same scheme. A page of the
    /// browser's own (a new-tab page, settings, an extension page, an empty tab) never is.
    static func couldBeRedirect(from requested: String, to reported: String) -> Bool {
        func scheme(_ address: String) -> String? {
            URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased()
        }
        guard let wanted = scheme(requested), let shown = scheme(reported) else { return false }
        let web: Set<String> = ["http", "https"]
        if web.contains(wanted) { return web.contains(shown) }
        return wanted == shown
    }
}
