import Foundation
import Testing
@testable import BrowserDrivers

// Test doubles for everything outside the drivers: the script runner (canned replies instead of a
// browser), the workspace (no application is ever started), Automation consent and time.

// MARK: - Script runner with canned replies

final class ScriptedRunner: ScriptRunner, @unchecked Sendable {
    typealias Handler = @Sendable (BrowserScript) throws -> ScriptValue

    private let lock = NSLock()
    private var handlers: [String: [Handler]] = [:]
    private var log: [BrowserScript] = []

    /// Answers scripts with this label. Several handlers for one label are used in turn; the last one stays.
    func on(_ label: String, _ handler: @escaping Handler) {
        lock.lock()
        handlers[label, default: []].append(handler)
        lock.unlock()
    }

    func reply(_ label: String, _ values: ScriptValue...) {
        for value in values { on(label) { _ in value } }
    }

    func fail(_ label: String, number: Int, message: String = "") {
        on(label) { _ in throw ScriptError(number: number, message: message) }
    }

    /// Forget the replies for a label, to set new ones.
    func clear(_ label: String) {
        lock.lock()
        handlers[label] = nil
        lock.unlock()
    }

    private func take(_ script: BrowserScript) -> Handler? {
        lock.lock()
        defer { lock.unlock() }
        log.append(script)
        guard var queue = handlers[script.label], !queue.isEmpty else { return nil }
        guard queue.count > 1 else { return queue[0] }
        let handler = queue.removeFirst()
        handlers[script.label] = queue
        return handler
    }

    func run(_ script: BrowserScript) async throws -> ScriptValue {
        guard let handler = take(script) else {
            throw ScriptError(number: -1708, message: "No canned reply for \(script.label)")
        }
        return try handler(script)
    }

    var scripts: [BrowserScript] {
        lock.lock()
        defer { lock.unlock() }
        return log
    }

    var labels: [String] { scripts.map(\.label) }

    func count(_ label: String) -> Int { scripts.filter { $0.label == label }.count }

    func last(_ label: String) -> BrowserScript? { scripts.last { $0.label == label } }

    func resetLog() {
        lock.lock()
        log.removeAll()
        lock.unlock()
    }
}

// MARK: - Workspace

final class FakeWorkspace: BrowserWorkspace, @unchecked Sendable {
    struct Launch: Equatable {
        var application: URL
        var arguments: [String]
        var activate: Bool
    }

    struct Execution: Equatable {
        var executable: URL
        var arguments: [String]
    }

    struct Opened: Equatable {
        var urls: [URL]
        var application: URL
        var activate: Bool
    }

    private let lock = NSLock()
    private var installed: [String: URL] = [:]
    private var running: [String: BrowserProcess] = [:]
    private var watchers: [String: [UUID: AsyncStream<BrowserProcessEvent>.Continuation]] = [:]
    private var nextPID: Int32 = 500
    private var launchLog: [Launch] = []
    private var executionLog: [Execution] = []
    private var openLog: [Opened] = []
    /// When true (the default), launching or opening with an application makes it a running process.
    var launchStartsProcess = true
    var display: WindowFrame? = WindowFrame(x: 0, y: 0, width: 1440, height: 900)

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    static func applicationURL(_ bundleIdentifier: String) -> URL {
        URL(fileURLWithPath: "/Applications/\(bundleIdentifier).app")
    }

    func install(_ bundleIdentifier: String) {
        withLock { installed[bundleIdentifier] = Self.applicationURL(bundleIdentifier) }
    }

    func uninstall(_ bundleIdentifier: String) {
        withLock {
            installed[bundleIdentifier] = nil
            running[bundleIdentifier] = nil
        }
    }

    /// The browser starts. Sends `.launched` to anyone watching unless `announce` is false.
    @discardableResult
    func start(_ bundleIdentifier: String, frontmost: Bool = false, finishedLaunching: Bool = true, announce: Bool = true) -> Int32 {
        let (pid, targets): (Int32, [AsyncStream<BrowserProcessEvent>.Continuation]) = withLock {
            nextPID += 1
            running[bundleIdentifier] = BrowserProcess(
                processIdentifier: nextPID, isFrontmost: frontmost, hasFinishedLaunching: finishedLaunching)
            return (nextPID, Array((watchers[bundleIdentifier] ?? [:]).values))
        }
        if announce { for target in targets { target.yield(.launched) } }
        return pid
    }

    func quit(_ bundleIdentifier: String, announce: Bool = true) {
        let targets: [AsyncStream<BrowserProcessEvent>.Continuation] = withLock {
            running[bundleIdentifier] = nil
            return Array((watchers[bundleIdentifier] ?? [:]).values)
        }
        if announce { for target in targets { target.yield(.terminated) } }
    }

    func setFrontmost(_ bundleIdentifier: String, _ frontmost: Bool) {
        let targets: [AsyncStream<BrowserProcessEvent>.Continuation] = withLock {
            running[bundleIdentifier]?.isFrontmost = frontmost
            return Array((watchers[bundleIdentifier] ?? [:]).values)
        }
        for target in targets { target.yield(frontmost ? .activated : .deactivated) }
    }

    func finishLaunching(_ bundleIdentifier: String) {
        withLock { running[bundleIdentifier]?.hasFinishedLaunching = true }
    }

    var launches: [Launch] { withLock { launchLog } }
    var executions: [Execution] { withLock { executionLog } }
    var opened: [Opened] { withLock { openLog } }
    func watcherCount(_ bundleIdentifier: String) -> Int { withLock { watchers[bundleIdentifier]?.count ?? 0 } }

    // BrowserWorkspace

    func applicationURL(forBundleIdentifier bundleIdentifier: String) -> URL? {
        withLock { installed[bundleIdentifier] }
    }

    func executableURL(forApplicationAt applicationURL: URL) -> URL? {
        applicationURL.appendingPathComponent("Contents/MacOS/browser")
    }

    func runningProcess(forBundleIdentifier bundleIdentifier: String) -> BrowserProcess? {
        withLock { running[bundleIdentifier] }
    }

    func processEvents(forBundleIdentifier bundleIdentifier: String) -> AsyncStream<BrowserProcessEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            self.withLock { self.watchers[bundleIdentifier, default: [:]][id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.withLock { self?.watchers[bundleIdentifier]?[id] = nil }
            }
        }
    }

    private func bundleIdentifier(for applicationURL: URL) -> String? {
        withLock { installed.first { $0.value == applicationURL }?.key }
    }

    func launchApplication(at applicationURL: URL, arguments: [String], activate: Bool) async throws {
        withLock { launchLog.append(Launch(application: applicationURL, arguments: arguments, activate: activate)) }
        if launchStartsProcess, let bundle = bundleIdentifier(for: applicationURL), runningProcess(forBundleIdentifier: bundle) == nil {
            start(bundle, frontmost: activate)
        }
    }

    func open(_ urls: [URL], withApplicationAt applicationURL: URL, activate: Bool) async throws {
        withLock { openLog.append(Opened(urls: urls, application: applicationURL, activate: activate)) }
        if launchStartsProcess, let bundle = bundleIdentifier(for: applicationURL), runningProcess(forBundleIdentifier: bundle) == nil {
            start(bundle, frontmost: activate)
        }
    }

    func runExecutable(at executableURL: URL, arguments: [String]) throws {
        withLock { executionLog.append(Execution(executable: executableURL, arguments: arguments)) }
    }

    func mainDisplayFrame() -> WindowFrame? { display }
}

// MARK: - Automation consent

final class FakeAutomation: AutomationPermissionChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: AutomationConsent] = [:]
    private var answersWhenAsked: [String: AutomationConsent] = [:]
    private var answersFirst: [String: [AutomationConsent]] = [:]
    private var silentReads = 0
    private var prompts = 0

    func set(_ bundleIdentifier: String, _ consent: AutomationConsent, whenAsked: AutomationConsent? = nil) {
        lock.lock()
        answers[bundleIdentifier] = consent
        if let whenAsked { answersWhenAsked[bundleIdentifier] = whenAsked }
        lock.unlock()
    }

    /// Answers the next silent reads get, in order, before the answer given with `set` applies.
    func answerFirst(_ bundleIdentifier: String, _ consents: [AutomationConsent]) {
        lock.lock()
        answersFirst[bundleIdentifier] = consents
        lock.unlock()
    }

    /// Times the status was read without a prompt.
    var silentReadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return silentReads
    }

    /// Times the user would have been asked.
    var promptCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return prompts
    }

    func consent(forBundleIdentifier bundleIdentifier: String, askUserIfNeeded: Bool) async -> AutomationConsent {
        answer(bundleIdentifier, askUserIfNeeded: askUserIfNeeded)
    }

    private func answer(_ bundleIdentifier: String, askUserIfNeeded: Bool) -> AutomationConsent {
        lock.lock()
        defer { lock.unlock() }
        let current = answers[bundleIdentifier] ?? .notDetermined
        guard askUserIfNeeded else {
            silentReads += 1
            if var first = answersFirst[bundleIdentifier], !first.isEmpty {
                let answer = first.removeFirst()
                answersFirst[bundleIdentifier] = first
                return answer
            }
            return current
        }
        prompts += 1
        if current == .notDetermined, let answer = answersWhenAsked[bundleIdentifier] {
            answers[bundleIdentifier] = answer
            return answer
        }
        return current
    }
}

// MARK: - Time

/// Sleeps return at once. For code that waits in a loop for something the test has already arranged.
final class ImmediateClock: PollClock, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [TimeInterval] = []
    /// Called on every sleep, so a test can make something happen "while the driver waits".
    var onSleep: (@Sendable (Int) -> Void)?

    var sleeps: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return log
    }

    private func record(_ seconds: TimeInterval) -> Int {
        lock.lock()
        defer { lock.unlock() }
        log.append(seconds)
        return log.count
    }

    func sleep(seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        let count = record(seconds)
        onSleep?(count)
        await Task.yield()
    }
}

/// Sleeps last until the test says so. Each sleep is announced, so a test can read the interval the
/// polling loop chose and then let it elapse.
final class ManualClock: PollClock, @unchecked Sendable {
    private let lock = NSLock()
    private var sleepers: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var announced: [TimeInterval] = []
    private var listener: CheckedContinuation<TimeInterval, Never>?

    func sleep(seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                sleepers[id] = continuation
                if let listener {
                    self.listener = nil
                    lock.unlock()
                    listener.resume(returning: seconds)
                } else {
                    announced.append(seconds)
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            let sleeper = sleepers.removeValue(forKey: id)
            lock.unlock()
            sleeper?.resume(throwing: CancellationError())
        }
    }

    /// The length of the next sleep the code under test starts (or has started and nobody has read yet).
    func nextSleep() async -> TimeInterval {
        await withCheckedContinuation { (continuation: CheckedContinuation<TimeInterval, Never>) in
            lock.lock()
            if !announced.isEmpty {
                let seconds = announced.removeFirst()
                lock.unlock()
                continuation.resume(returning: seconds)
            } else {
                listener = continuation
                lock.unlock()
            }
        }
    }

    /// Lets every current sleep end, as if its time had passed.
    func elapse() {
        lock.lock()
        let all = sleepers
        sleepers.removeAll()
        lock.unlock()
        for sleeper in all.values { sleeper.resume() }
    }

    var sleeperCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return sleepers.count
    }
}

// MARK: - Collecting events

/// Listens to a stream in the background and lets a test wait for what it expects, with a real-time
/// limit so a missing event fails the test instead of hanging it.
final class EventLog<Event: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [Event] = []
    private var ended = false
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<Event>) {
        task = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                self.append(event)
            }
            self?.markEnded()
        }
    }

    private func append(_ event: Event) {
        lock.lock()
        collected.append(event)
        lock.unlock()
    }

    private func markEnded() {
        lock.lock()
        ended = true
        lock.unlock()
    }

    deinit { task?.cancel() }

    var events: [Event] {
        lock.lock()
        defer { lock.unlock() }
        return collected
    }

    var hasEnded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ended
    }

    /// Stop listening, as a consumer that goes away.
    func cancel() {
        task?.cancel()
        task = nil
    }

    /// Waits until `condition` holds for the events so far. False after `timeout` seconds.
    @discardableResult
    func wait(timeout: TimeInterval = 3, isolation: isolated (any Actor)? = #isolation,
              until condition: ([Event]) -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(events) { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return condition(events)
    }
}

/// Waits for a condition on anything, with a real-time limit.
@discardableResult
func eventually(timeout: TimeInterval = 3, isolation: isolated (any Actor)? = #isolation,
                _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return condition()
}

/// Gives background tasks a moment, then confirms that something did NOT happen.
func settle(_ milliseconds: Int = 40) async {
    try? await Task.sleep(for: .milliseconds(milliseconds))
}

// MARK: - A test bench: one driver with all its doubles

struct Bench {
    let workspace = FakeWorkspace()
    let automation = FakeAutomation()
    let runner = ScriptedRunner()
    let immediate = ImmediateClock()
    var timing = DriverTiming(scriptTimeout: 2, launchTimeout: 1, resolveInterval: 0.1, resolveTimeout: 0.5, coldResolveTimeout: 1)

    func environment(clock: (any PollClock)? = nil, supportDirectory: URL? = nil, now: (@Sendable () -> Date)? = nil) -> DriverEnvironment {
        let runner = runner
        return DriverEnvironment(
            workspace: workspace, automation: automation, makeScriptRunner: { _ in runner },
            clock: clock ?? immediate, timing: timing,
            applicationSupportDirectory: supportDirectory ?? URL(fileURLWithPath: "/nonexistent/Application Support"),
            now: now ?? { Date() })
    }

    static let chromeEntry = BrowserCatalogEntry.entry(for: .chrome)!
    static let safariEntry = BrowserCatalogEntry.entry(for: .safari)!
    static let chromeBundle = "com.google.Chrome"
    static let safariBundle = "com.apple.Safari"

    /// Chrome installed, running and allowed.
    func readyChrome(clock: (any PollClock)? = nil) -> ChromiumDriver {
        workspace.install(Self.chromeBundle)
        workspace.start(Self.chromeBundle, announce: false)
        automation.set(Self.chromeBundle, .granted)
        return ChromiumDriver(entry: Self.chromeEntry, environment: environment(clock: clock))
    }

    /// Safari installed, running and allowed, recognising private windows by the built-in markers.
    func readySafari(clock: (any PollClock)? = nil) -> SafariDriver {
        workspace.install(Self.safariBundle)
        workspace.start(Self.safariBundle, announce: false)
        automation.set(Self.safariBundle, .granted)
        return SafariDriver(entry: Self.safariEntry, environment: environment(clock: clock), privateWindowMarkers: .builtIn)
    }
}

// MARK: - Canned Chromium replies

struct ChromeTab {
    var id: String
    var title: String
    var url: String
    var loading = false
}

struct ChromeWindow {
    var id: String
    var index: Int
    var mode = "normal"
    var bounds: [Int] = [0, 25, 1280, 825]
    var minimized = false
    /// From 1, as the browser counts.
    var activeTab = 1
    var tabs: [ChromeTab]
}

/// What `ChromiumScripts.snapshot` returns for these windows: content only of the ordinary ones.
func chromiumReply(_ windows: [ChromeWindow], numericIDs: Bool = false) -> ScriptValue {
    func id(_ text: String) -> ScriptValue { numericIDs ? .integer(Int(text) ?? 0) : .text(text) }
    let allModes = ScriptValue.list(windows.map { .text($0.mode) })
    let allIndexes = ScriptValue.list(windows.map { .integer($0.index) })
    let ordinary = windows.filter { $0.mode == "normal" }
    guard !ordinary.isEmpty else { return .list([.text(ChromiumScripts.snapshotMarker), allModes, allIndexes]) }
    return .list([
        .text(ChromiumScripts.snapshotMarker), allModes, allIndexes,
        .list(ordinary.map { id($0.id) }),
        .list(ordinary.map { .integer($0.index) }),
        .list(ordinary.map { .text($0.mode) }),
        .list(ordinary.map { .list($0.bounds.map { .integer($0) }) }),
        .list(ordinary.map { .bool($0.minimized) }),
        .list(ordinary.map { .integer($0.activeTab) }),
        .list(ordinary.map { .list($0.tabs.map { id($0.id) }) }),
        .list(ordinary.map { .list($0.tabs.map { .text($0.title) }) }),
        .list(ordinary.map { .list($0.tabs.map { .text($0.url) }) }),
        .list(ordinary.map { .list($0.tabs.map { .bool($0.loading) }) }),
    ])
}

// MARK: - Canned Safari replies

struct SafariTab {
    var url: String?
    var title: String
}

struct SafariWindow {
    var id: Int
    var name: String
    var bounds: [Int] = [0, 25, 1280, 825]
    var minimized = false
    /// From 1.
    var currentTab = 1
    var tabs: [SafariTab]
}

/// What `SafariScripts.snapshot` returns for these windows, in front-to-back order. Like the script,
/// it leaves out windows the markers recognise as private, unless `filtering` is false (to test the
/// driver's own second check).
func safariReply(_ windows: [SafariWindow], markers: SafariPrivateWindowMarkers = .builtIn, filtering: Bool = true) -> ScriptValue {
    var rows: [ScriptValue] = []
    var position = 0
    for window in windows where !window.tabs.isEmpty {
        position += 1
        if filtering, markers.matches(window.name) { continue }
        rows.append(.list([
            .integer(window.id), .integer(position), .text(window.name),
            .list(window.bounds.map { .integer($0) }), .bool(window.minimized), .integer(window.currentTab),
            .list(window.tabs.map { $0.url.map { .text($0) } ?? .null }),
            .list(window.tabs.map { .text($0.title) }),
        ]))
    }
    return .list([.text(SafariScripts.snapshotMarker), .list(rows)])
}
