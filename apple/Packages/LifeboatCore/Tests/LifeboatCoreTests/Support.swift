import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// The shared fixtures, found from this file's place in the repository.
enum Fixtures {
    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/" {
            url.deleteLastPathComponent()
            let candidate = url.appendingPathComponent("shared/fixtures")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        fatalError("shared/fixtures was not found above \(#filePath)")
    }()

    static func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    static func data(_ path: String) throws -> Data { try Data(contentsOf: url(path)) }

    static func json(_ path: String) throws -> JSONValue { try JSONValue.parse(try data(path)) }

    static func names(in folder: String, suffix: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url(folder).path)) ?? [])
            .filter { $0.hasSuffix(suffix) }.sorted()
    }
}

/// A clock a test moves by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current += seconds
        lock.unlock()
    }
}

/// Records the addresses handed to macOS instead of opening them.
@MainActor
final class OpenedURLs {
    var urls: [URL] = []
}

/// Every folder a test made. Tests remove their own when they finish; whatever is left when the
/// test process ends (a store can still be writing its device file as its test ends) is removed then.
final class TemporaryFolders: @unchecked Sendable {
    static let shared = TemporaryFolders()
    private let lock = NSLock()
    private var paths: [String] = []

    private init() {
        atexit {
            for path in TemporaryFolders.shared.all() { try? FileManager.default.removeItem(atPath: path) }
        }
    }

    func add(_ url: URL) {
        lock.lock()
        paths.append(url.path)
        lock.unlock()
    }

    func all() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lifeboat-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    TemporaryFolders.shared.add(url)
    return url
}

enum TestFailure: Error {
    case missing(String)
}

func unwrap<T>(_ value: T?, _ what: String = "value") throws -> T {
    guard let value else { throw TestFailure.missing(what) }
    return value
}

/// A model on a temporary folder with a fake Chrome and a fake Safari.
@MainActor
final class Harness {
    let directory: URL
    let clock = TestClock()
    let chrome: FakeBrowserDriver
    let safari: FakeBrowserDriver
    /// The archive of a harness that was not asked for the SQLite one. Tests make it fail on purpose.
    let archive = InMemoryArchive()
    /// The archive the model really uses: `archive`, or the SQLite archive in the harness's folder.
    let archiveStore: any ArchiveStore
    let opened = OpenedURLs()
    let pasteboard = InMemoryPasteboard()
    let defaultBrowser = FakeDefaultBrowser(.isDefault)
    /// Where the model listens for extensions. Off unless a test asks for a socket.
    var pairingSocket: PairingSocketLocation = .disabled
    var arcIsRunning = false
    private(set) var model: LifeboatModel

    init(chrome: FakeBrowserDriver = .chrome(), safari: FakeBrowserDriver = .safari(), directory: URL? = nil,
         arcSidebar: URL? = nil, sqliteArchive: Bool = false, customArchive: (any ArchiveStore)? = nil,
         pairingSocket: PairingSocketLocation = .disabled) throws {
        self.directory = directory ?? temporaryDirectory()
        self.chrome = chrome
        self.safari = safari
        self.archiveStore = try customArchive ?? (sqliteArchive ? SQLiteArchive(directory: self.directory) : archive)
        self.pairingSocket = pairingSocket
        let clock = self.clock
        let store = try DocumentStore(directory: self.directory, clock: { clock.now })
        model = LifeboatModel(store: store, drivers: [chrome, safari], archive: archiveStore)
        configureEnvironment(arcSidebar: arcSidebar)
    }

    private func configureEnvironment(arcSidebar: URL?) {
        let opened = self.opened
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        model.environment = LifeboatEnvironment(
            arcSidebarURL: arcSidebar ?? directory.appendingPathComponent("no-arc/StorableSidebar.json"),
            isArcRunning: { [weak self] in await self?.arcIsRunning ?? false },
            openSystemURL: { opened.urls.append($0) },
            calendar: calendar,
            pasteboard: pasteboard,
            defaultBrowser: defaultBrowser,
            pairingSocket: pairingSocket,
            // Tests run the background check by hand, so that nothing happens behind their back.
            housekeepingInterval: nil)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    var session: BrowserSession { model.session }
    var store: DocumentStore { model.store }

    /// Quits and starts Lifeboat again on the same folder and the same browsers. `whileQuit` runs
    /// between the two, for what happens while Lifeboat is not running.
    func relaunch(whileQuit: (() -> Void)? = nil) async throws {
        let arc = model.environment.arcSidebarURL
        await model.shutDown()
        whileQuit?()
        let clock = self.clock
        let store = try DocumentStore(directory: directory, clock: { clock.now })
        model = LifeboatModel(store: store, drivers: [chrome, safari], archive: archiveStore)
        configureEnvironment(arcSidebar: arc)
        await model.start()
        await settle()
    }

    /// Waits until Lifeboat has caught up with everything the fake browsers have done.
    func settle(timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isSettled {
                // Let anything that was just queued run, then look again.
                for _ in 0..<5 { await Task.yield() }
                if isSettled { return }
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Lifeboat did not catch up with the browsers within \(timeout) seconds")
    }

    private var isSettled: Bool {
        guard session.isIdle else { return false }
        for driver in [chrome, safari] {
            guard let connection = session.connection(for: driver.id), connection.isConnected,
                  connection.access == .granted, connection.isInstalled else { continue }
            if session.lastSnapshot(of: driver.id) != driver.state { return false }
            if session.allTabs.contains(where: { $0.browser == driver.id && !$0.isConfirmed }) { return false }
        }
        return true
    }

    /// Connects both browsers, as the user does in setup, and finishes setup.
    func connectBoth() async throws {
        await model.start()
        try await model.connectBrowser(.chrome)
        try await model.connectBrowser(.safari)
        try model.finishSetup()
        await settle()
    }

    func connect(_ browser: BrowserID) async throws {
        await model.start()
        try await model.connectBrowser(browser)
        try model.finishSetup()
        await settle()
    }

    func entries() async -> [ArchiveEntry] {
        (try? await archiveStore.allEntries()) ?? []
    }

    /// The open rows of the sidebar by title.
    var openTitles: [String] { model.sidebar.open.map(\.title) }

    var pinnedTitles: [String] {
        model.sidebar.flattenedPinned.map { node in
            switch node {
            case .item(let row): return row.title
            case .folder(let row): return row.title
            }
        }
    }
}

/// Polls until `condition` holds.
@MainActor
func eventually(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return condition()
}
