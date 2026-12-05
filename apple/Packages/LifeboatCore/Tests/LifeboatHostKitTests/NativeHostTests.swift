import BrowserDriverKit
import Foundation
import LifeboatCore
import LifeboatHostKit
import Testing

// The native-messaging host, run as the library function it is: a pair of pipes stands in for the
// browser's port, and a Unix socket in a temporary folder for the app. Nothing here touches the
// real standard input, the real socket in Application Support, or a real browser.

// MARK: Support (shared with SafariBridgeTests.swift)

/// A short-named temporary folder (a socket path may be at most 103 bytes).
func shortDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lbh-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Runs blocking work off the caller's thread, so a test on the main actor never blocks the model.
func offThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(returning: work()) }
    }
}

enum Wire {
    /// Reads exactly `count` bytes, or nil at the end of the stream or when `deadline` passes.
    static func read(_ descriptor: Int32, _ count: Int, until deadline: Date) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return nil }
            var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&entry, 1, Int32(min(remaining * 1000, 200).rounded(.up)))
            if ready == 0 { continue }
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            let got = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + offset, count - offset) }
            if got > 0 {
                offset += got
            } else if got < 0, errno == EINTR || errno == EAGAIN {
                continue
            } else {
                return nil
            }
        }
        return data
    }

    @discardableResult
    static func write(_ descriptor: Int32, _ data: Data) -> Bool {
        var offset = 0
        while offset < data.count {
            let sent = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress! + offset, data.count - offset) }
            if sent > 0 {
                offset += sent
            } else if sent < 0, errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }

    /// True when the other side has closed and nothing is left to read.
    static func isAtEnd(_ descriptor: Int32, within timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&entry, 1, 50) > 0 else { continue }
            var byte: UInt8 = 0
            let got = Darwin.read(descriptor, &byte, 1)
            if got == 0 { return true }
            if got > 0 { return false }
            if errno != EINTR && errno != EAGAIN { return true }
        }
        return false
    }

    static func object(_ data: Data?) -> [String: Any]? {
        data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }

    static func body(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }
}

/// The browser's end of the host's port: what the extension writes is the host's input, and the
/// host's output is what the extension reads. Lengths are in native byte order, as browsers send them.
final class ExtensionEnd: @unchecked Sendable {
    /// The descriptor the host reads from (its standard input).
    let hostInput: Int32
    /// The descriptor the host writes to (its standard output).
    let hostOutput: Int32
    private let toHost: Int32
    private let fromHost: Int32
    private let lock = NSLock()
    private var portIsOpen = true

    init() {
        // A write to a closed pipe must be an error here, not the end of the test process.
        signal(SIGPIPE, SIG_IGN)
        var down: [Int32] = [0, 0]
        var up: [Int32] = [0, 0]
        precondition(pipe(&down) == 0 && pipe(&up) == 0, "pipe() failed")
        hostInput = down[0]
        toHost = down[1]
        fromHost = up[0]
        hostOutput = up[1]
    }

    private func nativeLength(_ count: Int) -> Data {
        var length = UInt32(count)
        return Data(bytes: &length, count: 4)
    }

    @discardableResult
    func send(_ body: Data) -> Bool {
        Wire.write(toHost, nativeLength(body.count) + body)
    }

    @discardableResult
    func send(_ object: [String: Any]) -> Bool {
        send(Wire.body(object))
    }

    @discardableResult
    func sendRaw(_ data: Data) -> Bool {
        Wire.write(toHost, data)
    }

    func receiveBody(timeout: TimeInterval = 5) async -> Data? {
        let descriptor = fromHost
        return await offThread {
            let deadline = Date().addingTimeInterval(timeout)
            guard let header = Wire.read(descriptor, 4, until: deadline) else { return nil }
            let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            return length == 0 ? Data() : Wire.read(descriptor, length, until: deadline)
        }
    }

    func receive(timeout: TimeInterval = 5) async -> [String: Any]? {
        Wire.object(await receiveBody(timeout: timeout))
    }

    /// The browser closes the port: the extension was removed, reloaded, or its browser quit.
    func closePort() {
        lock.lock()
        defer { lock.unlock() }
        guard portIsOpen else { return }
        portIsOpen = false
        close(toHost)
    }

    /// Closes everything. The host's reader sees the end of its input first and stops, so no
    /// thread is left reading a descriptor that is about to be closed.
    func tearDown() {
        closePort()
        usleep(30_000)
        close(hostInput)
        close(hostOutput)
        close(fromHost)
    }
}

/// A bare listening socket standing in for the app: it frames with little-endian lengths and
/// otherwise does nothing, so every byte it sees is the host's doing.
final class AppEnd: @unchecked Sendable {
    let path: String
    private let listener: Int32
    private let lock = NSLock()
    private var connection: Int32 = -1

    struct CannotListen: Error {}

    init(path: String) throws {
        self.path = path
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw CannotListen() }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw CannotListen() }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            buffer.copyBytes(from: bytes)
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        unlink(path)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) }
        }
        guard bound == 0, listen(listener, 4) == 0 else {
            close(listener)
            throw CannotListen()
        }
    }

    private var descriptor: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return connection
    }

    /// Waits for the host to connect.
    func accept(timeout: TimeInterval = 5) async -> Bool {
        let listener = self.listener
        let accepted: Int32 = await offThread {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                var entry = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                guard poll(&entry, 1, 50) > 0 else { continue }
                let descriptor = Darwin.accept(listener, nil, nil)
                if descriptor >= 0 {
                    var on: Int32 = 1
                    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                    return descriptor
                }
            }
            return -1
        }
        guard accepted >= 0 else { return false }
        adopt(accepted)
        return true
    }

    private func adopt(_ descriptor: Int32) {
        lock.lock()
        connection = descriptor
        lock.unlock()
    }

    func receiveBody(timeout: TimeInterval = 5) async -> Data? {
        let descriptor = self.descriptor
        guard descriptor >= 0 else { return nil }
        return await offThread {
            let deadline = Date().addingTimeInterval(timeout)
            guard let header = Wire.read(descriptor, 4, until: deadline) else { return nil }
            let length = Int(UInt32(littleEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
            return length == 0 ? Data() : Wire.read(descriptor, length, until: deadline)
        }
    }

    func receive(timeout: TimeInterval = 5) async -> [String: Any]? {
        Wire.object(await receiveBody(timeout: timeout))
    }

    @discardableResult
    func send(_ body: Data) -> Bool {
        var length = UInt32(body.count).littleEndian
        return Wire.write(descriptor, Data(bytes: &length, count: 4) + body)
    }

    @discardableResult
    func send(_ object: [String: Any]) -> Bool {
        send(Wire.body(object))
    }

    @discardableResult
    func sendRaw(_ data: Data) -> Bool {
        Wire.write(descriptor, data)
    }

    /// True once the host has closed its end.
    func hostHasGone(within timeout: TimeInterval = 5) async -> Bool {
        let descriptor = self.descriptor
        guard descriptor >= 0 else { return false }
        return await offThread { Wire.isAtEnd(descriptor, within: timeout) }
    }

    /// The app quits: its end of the connection closes.
    func closeConnection() {
        lock.lock()
        defer { lock.unlock() }
        guard connection >= 0 else { return }
        close(connection)
        connection = -1
    }

    func tearDown() {
        closeConnection()
        close(listener)
        unlink(path)
        try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
    }
}

/// One run of the host on a thread of its own, as the process would run it.
final class HostRun: @unchecked Sendable {
    private let lock = NSLock()
    private var reason: NativeHost.ExitReason?

    init(_ configuration: NativeHost.Configuration) {
        let thread = Thread { [self] in
            let reason = NativeHost.run(configuration)
            lock.lock()
            self.reason = reason
            lock.unlock()
        }
        thread.stackSize = 1 << 20
        thread.start()
    }

    var exitReason: NativeHost.ExitReason? {
        lock.lock()
        defer { lock.unlock() }
        return reason
    }

    /// Why the host stopped, or nil when it is still running after `timeout`.
    func exit(within timeout: TimeInterval = 5) async -> NativeHost.ExitReason? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let reason = exitReason { return reason }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return exitReason
    }
}

@MainActor
func eventually(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return condition()
}

struct Missing: Error {}

func unwrap<T>(_ value: T?) throws -> T {
    guard let value else { throw Missing() }
    return value
}

// MARK: Tests

@Suite("Native-messaging host")
struct NativeHostTests {
    static let origin = "chrome-extension://kbmfpngjjgdllneeigpgjifpgocmfgmb/"

    private func setUp(listening: Bool = true, browser: String = "brave", retryInterval: TimeInterval = 0.05)
        throws -> (ext: ExtensionEnd, app: AppEnd?, path: String, configuration: NativeHost.Configuration) {
        let path = shortDirectory().appendingPathComponent("p.sock").path
        let ext = ExtensionEnd()
        let app = listening ? try AppEnd(path: path) : nil
        let configuration = NativeHost.Configuration(socketPath: path, browser: browser, origin: Self.origin, retryInterval: retryInterval,
                                                     input: ext.hostInput, output: ext.hostOutput)
        return (ext, app, path, configuration)
    }

    private func cleanUp(_ path: String) {
        try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
    }

    @Test("Framing: native byte order towards the browser, little-endian towards the app")
    func framing() {
        let body = Data(#"{"v":1,"type":"ping","payload":{}}"#.utf8)
        var native = UInt32(body.count)
        #expect(NativeHost.nativeFrame(body) == Data(bytes: &native, count: 4) + body)
        #expect(NativeHost.socketFrame(body) == Data([UInt8(body.count), 0, 0, 0]) + body)
        #expect(NativeHost.socketFrame(Data(count: 0x0102_03)).prefix(4) == Data([0x03, 0x02, 0x01, 0x00]))
        #expect(NativeHost.nativeFrame(Data()) == Data([0, 0, 0, 0]))
        #expect(NativeHost.protocolVersion == 1)
        #expect(NativeHost.maximumMessageLength == 64 * 1024 * 1024)
        #expect(NativeHost.defaultSocketPath.hasSuffix("/Library/Application Support/Lifeboat/pairing.sock"))
    }

    @Test("The browser is told from the app bundle of the process that started the host")
    func browserNames() throws {
        let expected: [(String, String)] = [
            ("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "chrome"),
            ("/Applications/Google Chrome Beta.app/Contents/MacOS/Google Chrome Beta", "chrome-beta"),
            ("/Applications/Google Chrome Dev.app/Contents/MacOS/Google Chrome Dev", "chrome-dev"),
            ("/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary", "chrome-canary"),
            ("/Applications/Chromium.app/Contents/MacOS/Chromium", "chromium"),
            ("/Applications/Brave Browser.app/Contents/MacOS/Brave Browser", "brave"),
            ("/Users/someone/Applications/Brave Browser Nightly.app/Contents/MacOS/Brave Browser Nightly", "brave"),
            ("/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge", "edge"),
            ("/Applications/Microsoft Edge Dev.app/Contents/MacOS/Microsoft Edge Dev", "edge"),
            ("/Applications/Vivaldi.app/Contents/MacOS/Vivaldi", "vivaldi"),
            ("/Applications/Opera.app/Contents/MacOS/Opera", "opera"),
            // A helper inside the browser's bundle: the outermost bundle is the browser.
            ("/Applications/Brave Browser.app/Contents/Frameworks/Brave Browser Framework.framework/Versions/138.1/Helpers/Brave Browser Helper.app/Contents/MacOS/Brave Browser Helper",
             "brave"),
            // When it cannot be told, the protocol says "chrome", and the app goes by what the extension says.
            ("/Applications/Some Other Browser.app/Contents/MacOS/Some Other Browser", "chrome"),
            ("/usr/bin/env", "chrome"),
            ("", "chrome"),
        ]
        for (path, browser) in expected {
            #expect(NativeHost.browserID(forProcessPath: path) == browser, "\(path)")
        }
        #expect(NativeHost.browserID(forProcessPath: nil) == "chrome")
        // This test process has a parent, and its path can be read.
        let parent = try unwrap(NativeHost.parentProcessPath())
        #expect(parent.hasPrefix("/"))
        #expect(FileManager.default.fileExists(atPath: parent))
    }

    @Test("main: the origin is the first argument, the socket is the app's, and only a broken stream is a failure")
    func mainConfiguration() {
        let configuration = NativeHost.configuration(
            arguments: ["/Applications/Lifeboat.app/Contents/MacOS/lifeboat-host", Self.origin, "--parent-window=0"],
            parentProcessPath: "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge")
        #expect(configuration.origin == Self.origin)
        #expect(configuration.browser == "edge")
        #expect(configuration.socketPath == NativeHost.defaultSocketPath)
        #expect(configuration.input == STDIN_FILENO)
        #expect(configuration.output == STDOUT_FILENO)
        #expect(configuration.retryInterval == 2)
        // Started by hand, with no arguments and no browser above it.
        let bare = NativeHost.configuration(arguments: ["lifeboat-host"], parentProcessPath: nil)
        #expect(bare.origin == "")
        #expect(bare.browser == "chrome")
        #expect(NativeHost.exitCode(for: .extensionClosed) == 0)
        #expect(NativeHost.exitCode(for: .appClosed) == 0)
        #expect(NativeHost.exitCode(for: .brokenStream) == 1)
    }

    @Test("LIFEBOAT_PAIRING_SOCKET points the host at another socket; empty or missing keeps the app's")
    func socketFromEnvironment() {
        let arguments = ["lifeboat-host", Self.origin]
        let moved = NativeHost.configuration(arguments: arguments, parentProcessPath: nil,
                                             environment: ["LIFEBOAT_PAIRING_SOCKET": "/tmp/elsewhere/pairing.sock"])
        #expect(moved.socketPath == "/tmp/elsewhere/pairing.sock")
        #expect(NativeHost.configuration(arguments: arguments, parentProcessPath: nil, environment: ["LIFEBOAT_PAIRING_SOCKET": ""]).socketPath
            == NativeHost.defaultSocketPath)
        #expect(NativeHost.configuration(arguments: arguments, parentProcessPath: nil, environment: [:]).socketPath == NativeHost.defaultSocketPath)
    }

    @Test("The host says host.hello first, then relays every message both ways unchanged, and exits when the browser closes the port")
    func relaysBothWays() async throws {
        let (ext, appEnd, path, configuration) = try setUp()
        let app = try unwrap(appEnd)
        defer {
            ext.tearDown()
            app.tearDown()
            cleanUp(path)
        }
        let host = HostRun(configuration)
        #expect(await app.accept())

        // The host's own line comes first.
        let hello = try unwrap(await app.receive())
        #expect(hello["v"] as? Int == 1)
        #expect(hello["type"] as? String == "host.hello")
        #expect((hello["payload"] as? [String: Any])?["browser"] as? String == "brave")
        #expect((hello["payload"] as? [String: Any])?["origin"] as? String == Self.origin)
        #expect(hello.count == 3)

        // Extension to app: the bytes are not touched, whatever they are.
        let fromExtension = Data(#"{"v":1,"type":"hello","payload":{"browser":"chrome","profileHint":"Zoë 𠀋","token":null}}"#.utf8)
        ext.send(fromExtension)
        #expect(await app.receiveBody() == fromExtension)
        let notJSON = Data("not JSON at all, and not the host's business".utf8)
        ext.send(notJSON)
        #expect(await app.receiveBody() == notJSON)
        ext.send(Data())
        #expect(await app.receiveBody() == Data())

        // App to extension.
        let fromApp = Data(#"{"payload":{"appVersion":"1.0.0","needsConfirmation":true,"paired":false,"product":"mac"},"type":"welcome","v":1}"#.utf8)
        app.send(fromApp)
        #expect(await ext.receiveBody() == fromApp)

        // Large messages, in both directions at once, and several in a row keep their order.
        var pattern = Data(count: 3 * 1024 * 1024)
        for index in stride(from: 0, to: pattern.count, by: 4093) { pattern[index] = UInt8(truncatingIfNeeded: index) }
        let large = pattern
        let reversed = Data(large.reversed())
        async let atApp = app.receiveBody(timeout: 20)
        async let atExtension = ext.receiveBody(timeout: 20)
        let (sender, backSender) = (ext, app)
        async let sent = offThread { sender.send(large) }
        async let sentBack = offThread { backSender.send(reversed) }
        #expect(await sent)
        #expect(await sentBack)
        #expect(await atApp == large)
        #expect(await atExtension == reversed)
        for index in 0..<50 { ext.send(["v": 1, "type": "tabs.snapshot", "payload": ["sequence": index]]) }
        for index in 0..<50 {
            #expect((try unwrap(await app.receive())["payload"] as? [String: Any])?["sequence"] as? Int == index)
        }
        // The extension was told nothing by the host itself: the next thing it reads is the app's.
        app.send(["v": 1, "type": "ping", "payload": [:] as [String: Any]])
        #expect(try unwrap(await ext.receive())["type"] as? String == "ping")
        #expect(host.exitReason == nil)

        // The browser closes the port: the host exits, and the app sees the connection close.
        ext.closePort()
        #expect(await host.exit() == .extensionClosed)
        #expect(await app.hostHasGone())
    }

    @Test("The host exits when the app closes the socket")
    func appQuits() async throws {
        let (ext, appEnd, path, configuration) = try setUp()
        let app = try unwrap(appEnd)
        defer {
            ext.tearDown()
            app.tearDown()
            cleanUp(path)
        }
        let host = HostRun(configuration)
        #expect(await app.accept())
        #expect(try unwrap(await app.receive())["type"] as? String == "host.hello")
        ext.send(["v": 1, "type": "hello", "payload": [:] as [String: Any]])
        #expect(try unwrap(await app.receive())["type"] as? String == "hello")
        #expect(host.exitReason == nil)
        app.closeConnection()
        #expect(await host.exit() == .appClosed)
        // It never told the extension the app was not running: the app was.
        #expect(await ext.receiveBody(timeout: 0.1) == nil)
    }

    @Test("While the app is not running the extension is told once, the socket is retried, and what the extension said is delivered after host.hello")
    func appNotRunning() async throws {
        let (ext, _, path, configuration) = try setUp(listening: false, browser: "chrome", retryInterval: 0.03)
        defer {
            ext.tearDown()
            cleanUp(path)
        }
        let host = HostRun(configuration)

        // Exactly this message, with nothing but the version and the type.
        let notice = try unwrap(await ext.receiveBody())
        #expect(notice == Data(#"{"type":"host.appNotRunning","v":1}"#.utf8))
        // The extension goes on talking; the host keeps trying (several times in this wait) and says it only once.
        ext.send(["v": 1, "type": "hello", "payload": ["browser": "chrome"]])
        ext.send(["v": 1, "type": "tabs.snapshot", "payload": ["windows": [] as [Any], "groups": [] as [Any]]])
        #expect(await ext.receiveBody(timeout: 0.25) == nil)
        #expect(host.exitReason == nil)

        // The app starts.
        let app = try AppEnd(path: path)
        defer { app.tearDown() }
        #expect(await app.accept())
        #expect(try unwrap(await app.receive())["type"] as? String == "host.hello")
        #expect(try unwrap(await app.receive())["type"] as? String == "hello")
        #expect(try unwrap(await app.receive())["type"] as? String == "tabs.snapshot")
        // From here on it is an ordinary relay.
        app.send(["v": 1, "type": "welcome", "payload": ["paired": false]])
        #expect(try unwrap(await ext.receive())["type"] as? String == "welcome")
        ext.send(["v": 1, "type": "media.state", "payload": ["players": [] as [Any]]])
        #expect(try unwrap(await app.receive())["type"] as? String == "media.state")
        ext.closePort()
        #expect(await host.exit() == .extensionClosed)
    }

    @Test("A host waiting for the app exits at once when the browser closes the port")
    func extensionGoesWhileWaiting() async throws {
        // The next retry is half a minute away: only the closed port can end this in time.
        let (ext, _, path, configuration) = try setUp(listening: false, retryInterval: 30)
        defer {
            ext.tearDown()
            cleanUp(path)
        }
        let host = HostRun(configuration)
        #expect(try unwrap(await ext.receive())["type"] as? String == "host.appNotRunning")
        ext.closePort()
        #expect(await host.exit(within: 3) == .extensionClosed)
    }

    @Test("What the host holds for an app that is not running is bounded: the oldest messages go first")
    func heldMessagesAreBounded() async throws {
        let (ext, _, path, configuration) = try setUp(listening: false, retryInterval: 0.03)
        defer {
            ext.tearDown()
            cleanUp(path)
        }
        let host = HostRun(configuration)
        #expect(try unwrap(await ext.receive())["type"] as? String == "host.appNotRunning")
        // Four messages of 5 MiB: 20 MiB, more than the 16 MiB the host holds.
        let size = 5 * 1024 * 1024
        let sender = ext
        let delivered = await offThread {
            (1...4).allSatisfy { sender.send(Data(repeating: UInt8($0), count: size)) } && sender.send(Data("last".utf8))
        }
        #expect(delivered)
        try await Task.sleep(for: .milliseconds(200))

        let app = try AppEnd(path: path)
        defer { app.tearDown() }
        #expect(await app.accept())
        #expect(try unwrap(await app.receive(timeout: 20))["type"] as? String == "host.hello")
        // The first went; the rest arrive whole and in order.
        for marker in 2...4 {
            let body = try unwrap(await app.receiveBody(timeout: 20))
            #expect(body.count == size)
            #expect(body.first == UInt8(marker) && body.last == UInt8(marker))
        }
        #expect(await app.receiveBody() == Data("last".utf8))
        ext.closePort()
        #expect(await host.exit() == .extensionClosed)
    }

    @Test("A length no browser would send, from either side, ends the host as a broken stream")
    func brokenStreams() async throws {
        // From the extension.
        do {
            let (ext, appEnd, path, configuration) = try setUp()
            let app = try unwrap(appEnd)
            defer {
                ext.tearDown()
                app.tearDown()
                cleanUp(path)
            }
            let host = HostRun(configuration)
            #expect(await app.accept())
            #expect(try unwrap(await app.receive())["type"] as? String == "host.hello")
            ext.sendRaw(Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("garbage".utf8))
            #expect(await host.exit() == .brokenStream)
            #expect(await app.hostHasGone())
        }
        // From the app.
        do {
            let (ext, appEnd, path, configuration) = try setUp()
            let app = try unwrap(appEnd)
            defer {
                ext.tearDown()
                app.tearDown()
                cleanUp(path)
            }
            let host = HostRun(configuration)
            #expect(await app.accept())
            #expect(try unwrap(await app.receive())["type"] as? String == "host.hello")
            app.sendRaw(Data([0xFF, 0xFF, 0xFF, 0xFF]))
            #expect(await host.exit() == .brokenStream)
            // Nothing of it reached the extension.
            #expect(await ext.receiveBody(timeout: 0.1) == nil)
        }
        // A message cut short by the port closing is the port closing, not a broken stream.
        do {
            let (ext, appEnd, path, configuration) = try setUp()
            let app = try unwrap(appEnd)
            defer {
                ext.tearDown()
                app.tearDown()
                cleanUp(path)
            }
            let host = HostRun(configuration)
            #expect(await app.accept())
            #expect(try unwrap(await app.receive())["type"] as? String == "host.hello")
            ext.sendRaw(Data([200, 0, 0, 0]) + Data("only the beginning".utf8))
            ext.closePort()
            #expect(await host.exit() == .extensionClosed)
            #expect(await app.receiveBody(timeout: 0.1) == nil)
        }
    }

    @Test("A socket path too long to be a socket is an app that is not running, not a crash")
    func unusablePath() async throws {
        let ext = ExtensionEnd()
        defer { ext.tearDown() }
        let path = "/tmp/" + String(repeating: "x", count: 150) + "/p.sock"
        let host = HostRun(NativeHost.Configuration(socketPath: path, origin: Self.origin, retryInterval: 0.03,
                                                    input: ext.hostInput, output: ext.hostOutput))
        #expect(try unwrap(await ext.receive())["type"] as? String == "host.appNotRunning")
        #expect(host.exitReason == nil)
        ext.closePort()
        #expect(await host.exit() == .extensionClosed)
    }
}

/// The host between a browser's port and the real app model: the whole path an extension's first
/// message travels, with only the browser itself replaced.
@MainActor
@Suite("Native-messaging host with the app")
struct NativeHostWithAppTests {
    private func makeModel(listeningAt path: String) throws -> (model: LifeboatModel, directory: URL) {
        let directory = shortDirectory()
        let environment = LifeboatEnvironment(
            arcSidebarURL: directory.appendingPathComponent("no-arc/StorableSidebar.json"),
            isArcRunning: { false },
            openSystemURL: { _ in },
            pasteboard: InMemoryPasteboard(),
            defaultBrowser: FakeDefaultBrowser(.isDefault),
            pairingSocket: .path(path),
            housekeepingInterval: nil)
        let model = try LifeboatModel(directory: directory, drivers: [FakeBrowserDriver.chrome()], archive: InMemoryArchive(),
                                      environment: environment)
        return (model, directory)
    }

    private func hello(token: String? = nil) -> [String: Any] {
        ["v": 1, "type": "hello", "payload": [
            "extensionVersion": "1.0.0", "browser": "chrome", "token": token ?? NSNull(), "profileHint": "Personal",
            "capabilities": ["sidePanel": true, "tabGroups": true, "splitView": false, "userScripts": false, "tabsMove": true],
        ] as [String: Any]]
    }

    private let snapshot: [String: Any] = ["v": 1, "type": "tabs.snapshot", "payload": [
        "windows": [[
            "id": 7, "focused": true, "type": "normal", "state": "normal",
            "tabs": [[
                "id": 21, "index": 0, "title": "Inbox", "url": "https://mail.example.com/inbox", "active": true, "loading": false,
                "pinned": false, "audible": false, "muted": false, "groupId": -1, "splitWith": NSNull(), "spaceId": NSNull(),
                "itemId": NSNull(), "boosted": false,
            ] as [String: Any]],
        ] as [String: Any]],
        "groups": [] as [Any],
    ] as [String: Any]]

    @Test("An extension pairs with the app through the host, and the host exits when the app quits")
    func pairsThroughTheHost() async throws {
        let path = shortDirectory().appendingPathComponent("p.sock").path
        let (model, directory) = try makeModel(listeningAt: path)
        let ext = ExtensionEnd()
        defer {
            ext.tearDown()
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
        }
        let work = try model.createSpace(name: "Work", homeBrowser: .brave)
        await model.start()
        #expect(model.pairing.isListening)

        // Brave starts the host for its copy of the extension, which calls itself "chrome".
        let host = HostRun(NativeHost.Configuration(socketPath: path, browser: "brave", origin: NativeHostTests.origin,
                                                    input: ext.hostInput, output: ext.hostOutput))
        ext.send(hello())
        let welcome = try unwrap(await ext.receive())
        #expect(welcome["type"] as? String == "welcome")
        #expect((welcome["payload"] as? [String: Any])?["needsConfirmation"] as? Bool == true)
        #expect((welcome["payload"] as? [String: Any])?["product"] as? String == "mac")

        // The app asks about Brave, because the host said so.
        #expect(await eventually { model.pairing.requests.count == 1 })
        let request = try unwrap(model.pairing.requests.first)
        #expect(request.browser == .brave)
        #expect(request.question == "Pair Lifeboat with its extension in Brave?")
        #expect(request.profileHint == "Personal")
        try model.confirmPairing(request.id)

        let confirmed = try unwrap(await ext.receive())
        #expect(confirmed["type"] as? String == "pair.confirmed")
        let token = try unwrap((confirmed["payload"] as? [String: Any])?["token"] as? String)
        #expect(token.count == 43)
        #expect(try unwrap(await ext.receive())["type"] as? String == "snapshot.request")

        // Its tabs arrive through the host and are in the sidebar's Space.
        ext.send(snapshot)
        #expect(await eventually { model.isPaired(.brave) && model.session.tabs(in: work.id).map(\.url) == ["https://mail.example.com/inbox"] })
        #expect(model.pairing.extensions.first?.isLive == true)
        #expect(model.extensionFeatures[.brave]?.tabGroups == true)
        #expect(model.extensionFeatures[.brave]?.splitView == false)

        // The app quits: the host has nothing left to relay and exits.
        await model.shutDown()
        #expect(await host.exit() == .appClosed)
        #expect(NativeHost.exitCode(for: .appClosed) == 0)
    }

    @Test("A host started before the app waits for it, and the extension's hello is not lost")
    func hostStartedFirst() async throws {
        let path = shortDirectory().appendingPathComponent("p.sock").path
        let (model, directory) = try makeModel(listeningAt: path)
        let ext = ExtensionEnd()
        defer {
            ext.tearDown()
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
        }
        let host = HostRun(NativeHost.Configuration(socketPath: path, browser: "chrome", origin: NativeHostTests.origin, retryInterval: 0.03,
                                                    input: ext.hostInput, output: ext.hostOutput))
        #expect(try unwrap(await ext.receive())["type"] as? String == "host.appNotRunning")
        ext.send(hello())
        try await Task.sleep(for: .milliseconds(80))

        // Lifeboat is started.
        await model.start()
        #expect(try unwrap(await ext.receive())["type"] as? String == "welcome")
        #expect(await eventually { model.pairing.requests.count == 1 })
        #expect(model.pairing.requests.first?.browser == .chrome)
        // The user says no; the extension hears it through the host.
        try model.declinePairing(try unwrap(model.pairing.requests.first).id)
        #expect(try unwrap(await ext.receive())["type"] as? String == "pair.declined")
        #expect(!model.isPaired(.chrome))

        ext.closePort()
        #expect(await host.exit() == .extensionClosed)
        await model.shutDown()
    }
}
