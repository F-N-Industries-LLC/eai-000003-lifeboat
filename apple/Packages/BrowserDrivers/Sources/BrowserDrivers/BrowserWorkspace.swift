import AppKit
import Foundation

/// A browser process as the system reports it.
public struct BrowserProcess: Equatable, Sendable {
    public var processIdentifier: Int32
    /// True while the browser is the frontmost application.
    public var isFrontmost: Bool
    /// False for the first moments after launch, while the browser cannot answer yet.
    public var hasFinishedLaunching: Bool

    public init(processIdentifier: Int32, isFrontmost: Bool = false, hasFinishedLaunching: Bool = true) {
        self.processIdentifier = processIdentifier
        self.isFrontmost = isFrontmost
        self.hasFinishedLaunching = hasFinishedLaunching
    }
}

public enum BrowserProcessEvent: Equatable, Sendable {
    case launched
    case terminated
    /// The browser became the frontmost application.
    case activated
    case deactivated
}

/// Everything the drivers ask of macOS apart from Apple Events: where an application is, whether it
/// is running, when that changes, and how to start it. Behind a protocol so the drivers can be
/// tested without starting or even having a browser.
public protocol BrowserWorkspace: Sendable {
    /// Where the application with this bundle identifier is installed, or nil.
    func applicationURL(forBundleIdentifier bundleIdentifier: String) -> URL?
    /// The program inside an application bundle (what receives command-line arguments).
    func executableURL(forApplicationAt applicationURL: URL) -> URL?
    func runningProcess(forBundleIdentifier bundleIdentifier: String) -> BrowserProcess?
    /// Launches, quits and frontmost changes of one application, pushed by the system. Costs nothing between events.
    func processEvents(forBundleIdentifier bundleIdentifier: String) -> AsyncStream<BrowserProcessEvent>
    /// Starts an application through Launch Services. Arguments reach it only when this starts a new process.
    func launchApplication(at applicationURL: URL, arguments: [String], activate: Bool) async throws
    /// Hands addresses to an application, starting it if needed. The application decides tab or window.
    func open(_ urls: [URL], withApplicationAt applicationURL: URL, activate: Bool) async throws
    /// Runs a program with arguments and does not wait for it. Used to pass a command line to a
    /// Chromium browser that is already running: the second process forwards it and exits at once.
    func runExecutable(at executableURL: URL, arguments: [String]) throws
    /// The main display, origin top left, for placing a window nobody gave a frame for.
    func mainDisplayFrame() -> WindowFrame?
}

/// Whether an application is running, for a system whose list of running applications is not
/// always right.
///
/// Measured with Safari 27: at the moment its last window closes, the list of running applications
/// leaves Safari out for a little under a millisecond, although it keeps running (same process,
/// before and after). A driver that looked in that moment would call the browser gone, forget what
/// it knows about its tabs and say so to everybody listening. So an application that was listed
/// before and is not listed now is still taken to be running while the kernel has the same process
/// running the same program, for at most `grace` seconds from the first look that missed it. A
/// browser that really quit is gone from the kernel too, or will be within that time.
final class ProcessPresence: Sendable {
    /// Far longer than the gap that was measured, far shorter than anybody would notice.
    static let grace: TimeInterval = 0.5

    private struct Seen {
        var process: BrowserProcess
        var executable: String
        var unlistedSince: Date?
    }

    private let listed: @Sendable (String) -> BrowserProcess?
    private let executablePath: @Sendable (Int32) -> String?
    private let now: @Sendable () -> Date
    private let seen = Locked<[String: Seen]>([:])

    /// - Parameters:
    ///   - listed: the process the system lists for a bundle identifier, or nil.
    ///   - executablePath: the program a process is running, from the kernel, or nil when there is no such process.
    init(listed: @escaping @Sendable (String) -> BrowserProcess?,
         executablePath: @escaping @Sendable (Int32) -> String?,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.listed = listed
        self.executablePath = executablePath
        self.now = now
    }

    func runningProcess(forBundleIdentifier bundleIdentifier: String) -> BrowserProcess? {
        if let process = listed(bundleIdentifier) {
            seen.withLock { seen in
                if let known = seen[bundleIdentifier], known.process.processIdentifier == process.processIdentifier {
                    seen[bundleIdentifier] = Seen(process: process, executable: known.executable, unlistedSince: nil)
                } else if let executable = executablePath(process.processIdentifier) {
                    seen[bundleIdentifier] = Seen(process: process, executable: executable, unlistedSince: nil)
                } else {
                    seen[bundleIdentifier] = nil
                }
            }
            return process
        }
        return seen.withLock { seen in
            guard var last = seen[bundleIdentifier] else { return nil }
            let time = now()
            let since = last.unlistedSince ?? time
            guard time.timeIntervalSince(since) <= Self.grace,
                  executablePath(last.process.processIdentifier) == last.executable else {
                seen[bundleIdentifier] = nil
                return nil
            }
            last.unlistedSince = since
            seen[bundleIdentifier] = last
            return last.process
        }
    }
}

/// `NSWorkspace`, `NSRunningApplication` and `Process`.
public struct SystemBrowserWorkspace: BrowserWorkspace {
    public init() {}

    public func applicationURL(forBundleIdentifier bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    public func executableURL(forApplicationAt applicationURL: URL) -> URL? {
        Bundle(url: applicationURL)?.executableURL
    }

    public func runningProcess(forBundleIdentifier bundleIdentifier: String) -> BrowserProcess? {
        Self.presence.runningProcess(forBundleIdentifier: bundleIdentifier)
    }

    /// One memory for the whole process: the workspace is a value and is created in several places.
    private static let presence = ProcessPresence(
        listed: { bundleIdentifier in
            guard let application = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
                .first(where: { !$0.isTerminated }) else { return nil }
            return BrowserProcess(
                processIdentifier: application.processIdentifier,
                isFrontmost: application.isActive,
                hasFinishedLaunching: application.isFinishedLaunching)
        },
        executablePath: { processIdentifier in
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = proc_pidpath(processIdentifier, &buffer, UInt32(buffer.count))
            guard length > 0 else { return nil }
            return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        })

    public func processEvents(forBundleIdentifier bundleIdentifier: String) -> AsyncStream<BrowserProcessEvent> {
        AsyncStream { continuation in
            let center = NSWorkspace.shared.notificationCenter
            let watched: [(Notification.Name, BrowserProcessEvent)] = [
                (NSWorkspace.didLaunchApplicationNotification, .launched),
                (NSWorkspace.didTerminateApplicationNotification, .terminated),
                (NSWorkspace.didActivateApplicationNotification, .activated),
                (NSWorkspace.didDeactivateApplicationNotification, .deactivated),
            ]
            let tokens = ObserverTokens()
            for (name, event) in watched {
                let token = center.addObserver(forName: name, object: nil, queue: nil) { notification in
                    let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    if application?.bundleIdentifier == bundleIdentifier { continuation.yield(event) }
                }
                tokens.add(token)
            }
            continuation.onTermination = { _ in tokens.removeAll(from: center) }
        }
    }

    public func launchApplication(at applicationURL: URL, arguments: [String], activate: Bool) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        configuration.activates = activate
        configuration.addsToRecentItems = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration) { _, error in
                if let error {
                    continuation.resume(throwing: DriverError.failed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    public func open(_ urls: [URL], withApplicationAt applicationURL: URL, activate: Bool) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        configuration.addsToRecentItems = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.open(urls, withApplicationAt: applicationURL, configuration: configuration) { _, error in
                if let error {
                    continuation.resume(throwing: DriverError.failed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    public func runExecutable(at executableURL: URL, arguments: [String]) throws {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw DriverError.failed(error.localizedDescription)
        }
    }

    public func mainDisplayFrame() -> WindowFrame? {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        return WindowFrame(x: bounds.origin.x, y: bounds.origin.y, width: bounds.width, height: bounds.height)
    }

    private final class ObserverTokens: @unchecked Sendable {
        private let lock = NSLock()
        private var tokens: [any NSObjectProtocol] = []

        func add(_ token: any NSObjectProtocol) {
            lock.lock()
            tokens.append(token)
            lock.unlock()
        }

        func removeAll(from center: NotificationCenter) {
            lock.lock()
            let all = tokens
            tokens.removeAll()
            lock.unlock()
            for token in all { center.removeObserver(token) }
        }
    }
}

/// How the drivers wait. Injected so tests can run the polling loop without real time passing.
public protocol PollClock: Sendable {
    /// Suspends for `seconds`. Throws `CancellationError` when the waiting task is cancelled.
    func sleep(seconds: TimeInterval) async throws
}

public struct SystemPollClock: PollClock {
    public init() {}

    public func sleep(seconds: TimeInterval) async throws {
        // A tenth of slack lets the system line this wake-up up with others (idle cost, constitution 11).
        try await Task.sleep(for: .seconds(seconds), tolerance: .seconds(seconds / 10))
    }
}
