import Foundation

// The few things the model needs from macOS that cannot be had without AppKit, behind protocols
// with a fake each. The app layer supplies the real ones through `LifeboatEnvironment`.

// MARK: - Clipboard

/// Where "copy the address" puts its text.
public protocol PasteboardWriter: Sendable {
    /// Replaces the clipboard's contents with `text`. Returns false when the clipboard refused it.
    @discardableResult
    func write(_ text: String) -> Bool
}

/// A clipboard held in memory, for tests and previews.
public final class InMemoryPasteboard: PasteboardWriter, @unchecked Sendable {
    private let lock = NSLock()
    private var contents: String?
    private var history: [String] = []
    private var refuses = false

    public init() {}

    @discardableResult
    public func write(_ text: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !refuses else { return false }
        contents = text
        history.append(text)
        return true
    }

    /// What the clipboard holds now.
    public var string: String? {
        lock.lock()
        defer { lock.unlock() }
        return contents
    }

    /// Everything written, oldest first.
    public var writes: [String] {
        lock.lock()
        defer { lock.unlock() }
        return history
    }

    /// Makes every write fail, to test what the user is told then.
    public func setRefusesWrites(_ value: Bool) {
        lock.lock()
        refuses = value
        lock.unlock()
    }
}

/// The system clipboard without AppKit, through `/usr/bin/pbcopy`. The app layer may replace it
/// with one built on NSPasteboard; the result is the same.
public struct SystemPasteboard: PasteboardWriter {
    public init() {}

    @discardableResult
    public func write(_ text: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pbcopy")
        // pbcopy reads its input in the encoding the locale names; say UTF-8 whatever the app inherited.
        var environment = ProcessInfo.processInfo.environment
        environment["LC_CTYPE"] = "UTF-8"
        process.environment = environment
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: Data(text.utf8))
            try input.fileHandleForWriting.close()
        } catch {
            if process.isRunning { process.terminate() }
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

// MARK: - Default browser

/// Whether links clicked in other apps reach Lifeboat.
public enum DefaultBrowserStatus: Equatable, Sendable {
    case isDefault
    /// Another browser is the default. Its name, when macOS says.
    case notDefault(currentName: String?)
    /// Nothing in this process can tell (no provider was supplied).
    case unknown
}

/// Asks macOS which app opens web links, and asks it to make that Lifeboat. The real one needs
/// NSWorkspace, so it lives in the app layer.
public protocol DefaultBrowserProvider: Sendable {
    func status() async -> DefaultBrowserStatus
    /// Asks macOS to make Lifeboat the default browser. macOS shows its own confirmation, and the
    /// user may refuse; read `status()` again to learn the outcome.
    func makeDefault() async throws
}

/// The provider of a process that has none: it knows nothing and can change nothing.
public struct NoDefaultBrowserProvider: DefaultBrowserProvider {
    public init() {}
    public func status() async -> DefaultBrowserStatus { .unknown }
    public func makeDefault() async throws { throw LifeboatError.defaultBrowserUnavailable }
}

/// A default-browser setting held in memory, for tests and previews.
public final class FakeDefaultBrowser: DefaultBrowserProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var current: DefaultBrowserStatus
    private var answer: DefaultBrowserStatus
    private var requests = 0

    /// - Parameter answerWhenAsked: what the status becomes after `makeDefault()`, as if the user
    ///   had answered macOS's confirmation.
    public init(_ status: DefaultBrowserStatus = .notDefault(currentName: "Safari"), answerWhenAsked: DefaultBrowserStatus = .isDefault) {
        current = status
        answer = answerWhenAsked
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    public func status() async -> DefaultBrowserStatus {
        withLock { current }
    }

    public func makeDefault() async throws {
        withLock {
            requests += 1
            current = answer
        }
    }

    public func set(_ status: DefaultBrowserStatus) {
        withLock { current = status }
    }

    /// How many times Lifeboat asked to become the default.
    public var makeDefaultRequests: Int {
        withLock { requests }
    }
}

// MARK: - Pairing socket

/// Where the app listens for its extensions.
public enum PairingSocketLocation: Equatable, Sendable {
    /// `pairing.sock` in the data directory. With the default data directory that is the
    /// documented `~/Library/Application Support/Lifeboat/pairing.sock`.
    case inDataDirectory
    case path(String)
    /// Do not listen at all.
    case disabled
}
