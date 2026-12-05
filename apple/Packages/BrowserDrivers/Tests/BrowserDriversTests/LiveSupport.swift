import AppKit
import CoreGraphics
import Darwin
import Foundation
import Network
import Testing
import BrowserDriverKit
@testable import BrowserDrivers

// Support for the opt-in live suite (LiveBrowserTests.swift), which drives the real browsers on
// the Mac that runs it. Those browsers hold their owner's real windows and tabs, so everything
// here is built around four rules:
//
// 1. A live test acts only on windows it opened itself, at example.com, example.org and example.net
//    addresses that carry a token unique to the run.
// 2. Every window it opened is closed again, whatever happened in between (`LiveSession.finish`).
// 3. Nothing about any other window is ever printed, recorded in an expectation or written
//    anywhere: no title, no address. Only counts and timings. A failed `#expect` prints every
//    value it was made of, so an expectation is only ever written over this run's own windows
//    (`LiveSession.wait` and `look` return those and nothing else) or over a Bool or a count
//    worked out beforehand, and a session prints as its name.
// 4. Nothing asks for consent. Without Automation consent a test fails saying so and sends nothing.

let liveEnabled = ProcessInfo.processInfo.environment["LIFEBOAT_LIVE"] == "1"
/// The two-minute measurements are a second switch, so that the live suite stays quick.
let liveMeasurementsEnabled = liveEnabled && ProcessInfo.processInfo.environment["LIFEBOAT_LIVE_MEASURE"] == "1"

func liveNote(_ name: String, _ text: String) {
    print("LIVE \(name): \(text)")
}

enum LiveFailure: Error, CustomStringConvertible {
    case timedOut(String)
    case noLocalPages(String)

    var description: String {
        switch self {
        case .timedOut(let what): return "timed out waiting until \(what)"
        case .noLocalPages(let why): return "could not serve pages on this Mac: \(why)"
        }
    }
}

/// The real script runner, keeping a record of what goes through it. Lets a test say "nothing was
/// sent", and lets every live test prove at its end that none of its requests named a window or
/// tab that was open before it started.
final class CountingRunner: ScriptRunner, @unchecked Sendable {
    private let inner: AppleScriptRunner
    private let lock = NSLock()
    private var sent: [BrowserScript] = []

    init(threadName: String) {
        inner = AppleScriptRunner(threadName: threadName)
    }

    func run(_ script: BrowserScript) async throws -> ScriptValue {
        note(script)
        return try await inner.run(script)
    }

    private func note(_ script: BrowserScript) {
        lock.lock()
        sent.append(script)
        lock.unlock()
    }

    var scripts: [BrowserScript] {
        lock.lock()
        defer { lock.unlock() }
        return sent
    }

    var total: Int { scripts.count }

    func count(_ label: String) -> Int { scripts.filter { $0.label == label }.count }
}

/// One live test's dealings with one browser: what was there before, what the test opened, and the
/// clean-up at the end.
final class LiveSession: @unchecked Sendable {
    let name: String
    let driver: any BrowserDriver
    let runner: CountingRunner
    /// For the few things a test does behind the driver's back, on its own windows only.
    let raw = CountingRunner(threadName: "app.lifeboat.live.raw")
    /// Part of every address this run opens.
    let token: String
    /// The browser as it was before the test touched it. Never printed.
    let baseline: BrowserSnapshot
    let firstSnapshotSeconds: TimeInterval
    private let frontmostBefore: NSRunningApplication?
    private let lock = NSLock()
    private var tracked: Set<String> = []
    private var audited: [CountingRunner] = []
    private var protected: Set<String> = []

    private init(name: String, driver: any BrowserDriver, runner: CountingRunner, baseline: BrowserSnapshot,
                 firstSnapshotSeconds: TimeInterval) {
        self.name = name
        self.driver = driver
        self.runner = runner
        self.baseline = baseline
        self.firstSnapshotSeconds = firstSnapshotSeconds
        self.token = "lb" + UUID().uuidString.prefix(8).lowercased()
        self.frontmostBefore = NSWorkspace.shared.frontmostApplication
        self.audited = [runner, raw]
        // Chromium reports real window and tab ids. Safari reports real window ids only (its tab
        // ids are the driver's own and never appear in a script).
        self.protected = Set(baseline.windows.map(\.ref.id))
        if driver.descriptor.family == .chromium { protected.formUnion(baseline.allTabs.map(\.ref.id)) }
    }

    /// Nil when there is nothing to test against (not installed, not running: a live test never
    /// starts a browser) or no consent (recorded as a failure; nothing is sent).
    static func start(name: String, driver: any BrowserDriver, runner: CountingRunner) async throws -> LiveSession? {
        guard await driver.isInstalled() else {
            liveNote(name, "not installed; nothing verified")
            return nil
        }
        guard await driver.isRunning() else {
            liveNote(name, "installed but not running; nothing sent (a live test never starts a browser)")
            let saysNotRunning = try await driver.snapshot() == .notRunning(driver.descriptor.id)
            #expect(saysNotRunning)
            return nil
        }
        // Reads the consent database. Never shows the prompt.
        let status = await driver.accessStatus()
        guard status == .granted else {
            Issue.record("No Automation consent for \(name) in this session (\(status.rawValue)). Nothing was sent to it and nothing was verified.")
            return nil
        }
        let started = Date()
        let baseline = try await driver.snapshot()
        let seconds = Date().timeIntervalSince(started)
        return LiveSession(name: name, driver: driver, runner: runner, baseline: baseline, firstSnapshotSeconds: seconds)
    }

    var bundleIdentifier: String { driver.descriptor.bundleIdentifier }

    var browserProcess: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first { !$0.isTerminated }
    }

    var browserIsFrontmost: Bool { browserProcess?.isActive ?? false }

    // MARK: Addresses

    /// An address only this run uses. The hosts are the ones reserved for documentation and tests.
    func address(_ host: String, _ label: String) -> URL {
        precondition(["example.com", "example.org", "example.net"].contains(host))
        return URL(string: "https://\(host)/?lifeboat-live=\(token)-\(label)")!
    }

    static func isTestAddress(_ address: String) -> Bool {
        guard let host = URLComponents(string: address)?.host?.lowercased() else { return false }
        return ["example.com", "example.org", "example.net", "localhost", "127.0.0.1"].contains(host)
    }

    // MARK: Whose window is it

    func track(_ window: BrowserDriverKit.WindowRef?) {
        guard let window else { return }
        lock.lock()
        tracked.insert(window.id)
        lock.unlock()
    }

    private func isTracked(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return tracked.contains(id)
    }

    func wasThereBefore(_ window: BrowserDriverKit.WindowRef) -> Bool {
        baseline.window(window) != nil
    }

    /// A window this run opened: it was not there before, and every tab in it shows a test address.
    func isMine(_ window: WindowSnapshot) -> Bool {
        guard !wasThereBefore(window.ref), !window.tabs.isEmpty else { return false }
        guard window.tabs.allSatisfy({ Self.isTestAddress($0.url) }) else { return false }
        return isTracked(window.ref.id) || window.tabs.contains { $0.url.contains(token) }
    }

    /// Only ever about windows this run opened, so it may be printed.
    func describeMine(_ snapshot: BrowserSnapshot) -> String {
        let mine = snapshot.windows.filter(isMine)
        if mine.isEmpty { return "no test window listed" }
        return mine.map { window in
            let tabs = window.tabs.map { "\($0.ref.id)\($0.isActive ? "*" : "") \($0.url)" }.joined(separator: ", ")
            let frame = window.frame.map { "\(Int($0.x)),\(Int($0.y)) \(Int($0.width))x\(Int($0.height))" } ?? "no frame"
            return "window \(window.ref.id) [\(window.kind.rawValue)\(window.isFrontmost ? ", front" : "")\(window.isMinimized ? ", minimised" : ""), \(frame)]: \(tabs)"
        }.joined(separator: "; ")
    }

    // MARK: Proof of good behaviour

    /// Another runner whose scripts count as this test's (a second driver for the same browser).
    func audit(_ runner: CountingRunner) {
        lock.lock()
        audited.append(runner)
        lock.unlock()
    }

    /// Ids that were not in the first snapshot but are not ours either (Incognito windows).
    func protect(_ ids: Set<String>) {
        lock.lock()
        protected.formUnion(ids)
        lock.unlock()
    }

    /// Every script this test sent, and how many of them named a window or tab that was there
    /// before the test. The second number must be 0: the scripts address windows and tabs by id
    /// (`window id "123"`, `tab id "456"`), so a script that does not contain an id cannot touch it.
    func scriptAudit() -> (sent: Int, naming: Int) {
        lock.lock()
        let runners = audited
        let ids = protected
        lock.unlock()
        let scripts = runners.flatMap(\.scripts)
        var naming = 0
        for script in scripts {
            let source = script.source
            let named = ids.contains { id in
                guard let expression = try? NSRegularExpression(
                    pattern: "\\bid \"?" + NSRegularExpression.escapedPattern(for: id) + "\"?(?![0-9A-Za-z])") else { return true }
                return expression.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) != nil
            }
            if named { naming += 1 }
        }
        return (scripts.count, naming)
    }

    // MARK: Looking

    /// The part of a snapshot that is this run's own: the windows it opened, and nothing else.
    /// Everything a test puts in an expectation comes through here, because a failed expectation
    /// prints the values it was made of.
    func own(_ snapshot: BrowserSnapshot) -> BrowserSnapshot {
        BrowserSnapshot(browser: snapshot.browser, isRunning: snapshot.isRunning, windows: snapshot.windows.filter(isMine))
    }

    /// One look at the browser, reduced to this run's own windows.
    func look() async throws -> BrowserSnapshot {
        own(try await driver.snapshot())
    }

    /// Takes snapshots until one satisfies `condition`, and returns this run's own windows from it.
    /// A browser needs a moment to act on a request, and a page a moment to load, so nothing here
    /// asserts on the very first look. `condition` sees the whole snapshot; it is a closure, so
    /// nothing it looks at is printed.
    @discardableResult
    func wait(_ what: String, timeout: TimeInterval = 10, _ condition: (BrowserSnapshot) -> Bool) async throws -> BrowserSnapshot {
        let deadline = Date().addingTimeInterval(timeout)
        var last = try await driver.snapshot()
        while !condition(last) {
            guard Date() < deadline else {
                Issue.record("\(name): timed out waiting until \(what). Test windows: \(describeMine(last))")
                throw LiveFailure.timedOut(what)
            }
            try await Task.sleep(for: .milliseconds(150))
            last = try await driver.snapshot()
        }
        return own(last)
    }

    /// Like `wait`, without recording anything when the time runs out: for the few things a real
    /// browser is known not to do every time.
    func reached(timeout: TimeInterval, _ condition: (BrowserSnapshot) -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if condition(try await driver.snapshot()) { return true }
            guard Date() < deadline else { return false }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    /// True when two frames lie on different displays (by their horizontal middle).
    func onDifferentDisplays(_ first: WindowFrame?, _ second: WindowFrame?) -> Bool {
        func display(_ frame: WindowFrame?) -> Int? {
            guard let frame else { return nil }
            let middle = frame.x + frame.width / 2
            return NSScreen.screens.firstIndex { $0.frame.minX <= middle && middle < $0.frame.maxX }
        }
        guard let a = display(first), let b = display(second) else { return false }
        return a != b
    }

    /// Checks that a window the driver was asked to focus became the browser's front window.
    ///
    /// Found by this suite on a Mac with three displays, with both Chrome 158 and Safari 27: the
    /// browser does not always put a window in front of one that is on another display, although
    /// it is asked the same way (`set index of window to 1`, then `activate`). When that is what
    /// happened it is printed as a known limit, not recorded as a failure; on one display, or with
    /// the window in front on the same display, a window that stays behind is a failure.
    @discardableResult
    func cameToFront(_ window: BrowserDriverKit.WindowRef, after what: String) async throws -> Bool {
        if try await reached(timeout: 5, { $0.window(window)?.isFrontmost == true }) { return true }
        let snapshot = try await driver.snapshot()
        let target = snapshot.window(window)?.frame
        let inFront = snapshot.windows.first(where: \.isFrontmost)?.frame
        let acrossDisplays = NSScreen.screens.count > 1 && (inFront == nil || onDifferentDisplays(target, inFront))
        if acrossDisplays {
            liveNote(name, "KNOWN LIMIT: after \(what) the window did not become the browser's front window; the window in front of it is on another display (\(NSScreen.screens.count) displays)")
        } else {
            Issue.record("\(name): after \(what) the window did not become the browser's front window. Test windows: \(describeMine(snapshot))")
        }
        return false
    }

    /// Runs AppleScript behind the driver's back. Only for the test's own windows.
    func rawScript(_ label: String, _ lines: [String]) async throws -> ScriptValue {
        let body = (["with timeout of 5 seconds", "\ttell application id \"\(bundleIdentifier)\""]
            + lines.map { "\t\t" + $0 } + ["\tend tell", "end timeout"]).joined(separator: "\n")
        return try await raw.run(BrowserScript(label: label, source: body, timeout: 5))
    }

    /// The frames of the browser's on-screen windows as the window server reports them, in the same
    /// top-left coordinates as `WindowFrame`. An independent witness for what the scripts report.
    /// Reading frames needs no Screen Recording permission (reading window titles would).
    func windowServerFrames() -> [WindowFrame] {
        guard let pid = browserProcess?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return list.compactMap { entry in
            guard (entry[kCGWindowOwnerPID as String] as? Int32) == pid, (entry[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double, let y = bounds["Y"] as? Double,
                  let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double else { return nil }
            return WindowFrame(x: x, y: y, width: width, height: height)
        }
    }

    // MARK: The end

    /// Closes every window this run opened, checks that the windows that were there before are
    /// still as they were, and hands the keyboard back to the application that had it.
    func finish() async {
        var leftovers = 0
        for _ in 0..<4 {
            guard let snapshot = try? await driver.snapshot() else { break }
            let mine = snapshot.windows.filter(isMine)
            // A tab of this run that ended up in a window that is not ours (it never should).
            let strays = snapshot.windows.filter { !isMine($0) }.flatMap(\.tabs).filter { $0.url.contains(token) }
            leftovers = mine.count + strays.count
            if mine.isEmpty && strays.isEmpty { break }
            if !strays.isEmpty { Issue.record("\(name): \(strays.count) test tab(s) were opened in a window that is not the test's own") }
            for tab in strays { try? await driver.close(tab: tab.ref) }
            for window in mine {
                // Opera 141 asks "Close this window?" before closing a window of several tabs (its own
                // setting, on by default), and keeps the window until somebody answers. A window of one
                // tab closes without asking, so the other tabs go first.
                for tab in window.tabs.dropFirst() { try? await driver.close(tab: tab.ref) }
                try? await driver.close(window: window.ref)
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        var missing = 0
        var changed = 0
        if let after = try? await driver.snapshot() {
            leftovers = after.windows.filter(isMine).count
            for window in baseline.windows {
                guard let now = after.window(window.ref) else {
                    missing += 1
                    continue
                }
                if now.frame != window.frame || now.isMinimized != window.isMinimized || now.tabs.count != window.tabs.count {
                    changed += 1
                }
            }
            liveNote(name, "before the test \(baseline.windows.count) windows and \(baseline.allTabs.count) tabs, after it \(after.windows.count) and \(after.allTabs.count)")
        }
        // The proof that this test left other windows alone is in what it sent.
        let audit = scriptAudit()
        #expect(audit.naming == 0, "\(name): a request of this test named a window or tab that was open before it started")
        liveNote(name, "\(audit.sent) scripts sent, \(audit.naming) naming a window or tab that was open before the test")
        if missing + changed > 0 {
            // Not this test's doing (see the audit): somebody is using the browser.
            liveNote(name, "\(missing) window(s) that were open before the test are no longer listed and \(changed) changed frame, minimised state or number of tabs while it ran; no request of this test named them")
        }
        #expect(leftovers == 0, "\(name): test windows could not be closed")

        if let frontmostBefore, !frontmostBefore.isTerminated, frontmostBefore.bundleIdentifier != bundleIdentifier,
           browserIsFrontmost {
            frontmostBefore.activate()
        }
    }
}

// A failed expectation prints every value it was made of, with everything inside. A session holds
// the browser as it was before the test, so it shows as its name and nothing more.
extension LiveSession: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "LiveSession(\(name))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>(), displayStyle: .class) }
}

/// Runs `body` against a browser and always cleans up after it.
func withLiveSession(name: String, driver: any BrowserDriver, runner: CountingRunner,
                     _ body: (LiveSession) async throws -> Void) async throws {
    guard let session = try await LiveSession.start(name: name, driver: driver, runner: runner) else { return }
    do {
        try await body(session)
    } catch {
        await session.finish()
        throw error
    }
    await session.finish()
}

// MARK: - Watching whether a browser is running

/// Asks, a few thousand times a second on a thread of its own, whether a browser is running: once
/// the way the system lists running applications, once the way the drivers ask. Sends nothing.
final class PresenceWatch: @unchecked Sendable {
    struct Result {
        var looks = 0
        /// Looks in which the system's list of running applications did not have the browser.
        var unlisted = 0
        /// Looks in which the drivers' own check said the browser was not running.
        var calledGone = 0
    }

    private let bundleIdentifier: String
    private let lock = NSLock()
    private var result = Result()
    private var stopped = false
    private let finished = DispatchSemaphore(value: 0)

    init(bundleIdentifier: String) {
        self.bundleIdentifier = bundleIdentifier
    }

    func start() {
        let thread = Thread { [self] in
            let workspace = SystemBrowserWorkspace()
            while true {
                let unlisted = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
                let gone = workspace.runningProcess(forBundleIdentifier: bundleIdentifier) == nil
                lock.lock()
                result.looks += 1
                if unlisted { result.unlisted += 1 }
                if gone { result.calledGone += 1 }
                let stop = stopped
                lock.unlock()
                if stop { break }
                usleep(150)
            }
            finished.signal()
        }
        thread.name = "app.lifeboat.live.presence"
        thread.start()
    }

    func stop() -> Result {
        lock.lock()
        stopped = true
        lock.unlock()
        _ = finished.wait(timeout: .now() + 2)
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

// MARK: - Pages of our own

/// A web server on this Mac only (127.0.0.1, a port the system picks), for the one thing the
/// example hosts cannot give a test: a page whose title the test chooses. It answers every request
/// with a small page and nothing else, and is gone when the test ends.
final class LocalPages: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.lifeboat.live.pages")
    private let titles: [String: String]
    private(set) var port: UInt16 = 0

    /// `titles` maps a path ("/marked") to the title of the page served there.
    static func start(titles: [String: String]) async throws -> LocalPages {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let pages = LocalPages(listener: try NWListener(using: parameters), titles: titles)
        try await pages.open()
        return pages
    }

    private init(listener: NWListener, titles: [String: String]) {
        self.listener = listener
        self.titles = titles
    }

    /// Resumes a continuation the first time it is asked to and never again.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?

        init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }

        func finish(_ result: Result<Void, Error>) {
            lock.lock()
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(with: result)
        }
    }

    private func open() async throws {
        let listener = self.listener
        let queue = self.queue
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.finish(.success(()))
                case .failed(let error): once.finish(.failure(LiveFailure.noLocalPages(String(describing: error))))
                case .cancelled: once.finish(.failure(LiveFailure.noLocalPages("cancelled")))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
        }
        guard let port = listener.port?.rawValue, port != 0 else { throw LiveFailure.noLocalPages("no port") }
        self.port = port
    }

    func stop() {
        listener.cancel()
    }

    /// An address of this server that carries the run's token like every other test address.
    func address(_ path: String, token: String, label: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)?lifeboat-live=\(token)-\(label)")!
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [titles] data, _, _, _ in
            // "GET /path?query HTTP/1.1"
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
            let title = (titles[path] ?? "Lifeboat live test")
                .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            let page = "<!doctype html><html><head><meta charset=\"utf-8\"><title>\(title)</title></head><body><p>A page of the Lifeboat live tests. It can be closed.</p></body></html>"
            let body = Data(page.utf8)
            let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

// MARK: - Measuring

enum LiveMeasure {
    /// Processor time this process has used so far, in seconds (user and system).
    static func ownProcessorSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// Processor time another process has used so far, in seconds, or nil when the system will not say.
    static func processorSeconds(ofProcess pid: Int32) -> Double? {
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard status == 0 else { return nil }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = Double(info.ri_user_time + info.ri_system_time)
        return ticks * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    static func milliseconds(_ seconds: Double) -> String {
        String(format: "%.0f ms", seconds * 1000)
    }
}
