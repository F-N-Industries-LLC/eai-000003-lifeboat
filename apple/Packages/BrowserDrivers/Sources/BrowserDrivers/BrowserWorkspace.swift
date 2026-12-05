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
        guard let application = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .first(where: { !$0.isTerminated }) else { return nil }
        return BrowserProcess(
            processIdentifier: application.processIdentifier,
            isFrontmost: application.isActive,
            hasFinishedLaunching: application.isFinishedLaunching)
    }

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
