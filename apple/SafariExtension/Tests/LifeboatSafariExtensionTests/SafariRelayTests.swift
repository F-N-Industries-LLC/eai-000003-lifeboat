import Foundation
import Testing
@testable import LifeboatSafariExtension

/// The Lifeboat app as far as the handler can tell: a listener on a Unix socket that speaks the
/// pairing protocol's framing (32-bit little-endian length, then UTF-8 JSON).
final class FakeApp: @unchecked Sendable {
    let path: String
    private let listener: Int32
    private let lock = NSCondition()
    private var connections: [Int32] = []
    private var received: [[String: Any]] = []
    /// Sent back on every connection when a message of this type arrives.
    private var answers: [String: [String: Any]] = [:]

    init() throws {
        // Short, because a socket path may be at most 103 bytes.
        path = NSTemporaryDirectory() + "lb-" + String(UUID().uuidString.prefix(8)) + ".sock"
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        precondition(bytes.count < MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            buffer.copyBytes(from: bytes)
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) } }
        guard bound == 0, listen(listener, 8) == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        chmod(path, 0o600)
        let accepting = Thread { [weak self, listener] in
            while true {
                let descriptor = accept(listener, nil, nil)
                guard descriptor >= 0, let app = self else { return }
                app.adopt(descriptor)
            }
        }
        accepting.start()
    }

    deinit { quit() }

    /// The app is quit: every connection closes and nothing listens any more.
    func quit() {
        lock.lock()
        let open = connections
        connections = []
        lock.unlock()
        for descriptor in open { shutdown(descriptor, SHUT_RDWR) }
        shutdown(listener, SHUT_RDWR)
        close(listener)
        unlink(path)
    }

    func answer(_ type: String, with message: [String: Any]) {
        lock.lock()
        answers[type] = message
        lock.unlock()
    }

    /// The app sends a message on every open connection.
    func send(_ message: [String: Any]) {
        lock.lock()
        let open = connections
        lock.unlock()
        for descriptor in open { FakeApp.write(descriptor, message) }
    }

    var connectionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return connections.count
    }

    /// Everything received so far, once at least `count` messages have arrived (or two seconds have passed).
    func messages(atLeast count: Int) -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        let deadline = Date().addingTimeInterval(2)
        while received.count < count, Date() < deadline { lock.wait(until: deadline) }
        return received
    }

    private func adopt(_ descriptor: Int32) {
        lock.lock()
        connections.append(descriptor)
        lock.unlock()
        let reader = Thread { [weak self] in
            while let header = FakeApp.read(descriptor, 4) {
                let length = Int(UInt32(littleEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
                guard let body = FakeApp.read(descriptor, length), let app = self else { break }
                let message = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]
                app.lock.lock()
                app.received.append(message)
                let reply = (message["type"] as? String).flatMap { app.answers[$0] }
                app.lock.broadcast()
                app.lock.unlock()
                if let reply { FakeApp.write(descriptor, reply) }
            }
            close(descriptor)
        }
        reader.start()
    }

    private static func read(_ descriptor: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let got = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + offset, count - offset) }
            if got <= 0 { return nil }
            offset += got
        }
        return data
    }

    private static func write(_ descriptor: Int32, _ message: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: message)) ?? Data()
        var frame = withUnsafeBytes(of: UInt32(body.count).littleEndian) { Data($0) }
        frame.append(body)
        _ = frame.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress!, frame.count) }
    }
}

private func json(_ object: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

private func messages(in reply: Data) -> [[String: Any]] {
    (SafariRelay.decode(reply)["messages"] as? [[String: Any]]) ?? []
}

private func types(_ list: [[String: Any]]) -> [String] {
    list.map { $0["type"] as? String ?? "" }
}

private var hello: [String: Any] {
    [
        "v": 1, "type": "hello",
        "payload": ["extensionVersion": "1.0.0", "browser": "safari", "token": NSNull(), "profileHint": NSNull(),
                    "capabilities": ["sidePanel": false, "tabGroups": false, "splitView": false, "userScripts": false, "tabsMove": true]],
    ]
}

private var welcome: [String: Any] {
    ["v": 1, "type": "welcome", "payload": ["appVersion": "1.0.0", "product": "mac", "paired": true, "needsConfirmation": false]]
}

@Suite("The Safari handler's relay to the app")
struct SafariRelayTests {
    @Test("the extension's hello reaches the app after the host's own greeting, and the app's welcome comes back in the same reply")
    func handshake() throws {
        let app = try FakeApp()
        app.answer("hello", with: welcome)
        let relay = SafariRelay(socketPath: app.path)

        let reply = relay.reply(to: json(hello), profile: nil)
        let seen = app.messages(atLeast: 2)
        #expect(types(seen) == ["host.hello", "hello"])
        let host = seen[0]["payload"] as? [String: Any]
        #expect(host?["browser"] as? String == "safari")
        #expect(seen[1]["payload"] as? NSDictionary == hello["payload"] as? NSDictionary)
        #expect(types(messages(in: reply)) == ["welcome"])
    }

    @Test("a poll is answered with what the app has queued, in order, and is never forwarded")
    func poll() throws {
        let app = try FakeApp()
        app.answer("hello", with: welcome)
        let relay = SafariRelay(socketPath: app.path)
        _ = relay.reply(to: json(hello), profile: nil)

        app.send(["v": 1, "type": "command", "id": "c1", "payload": ["name": "tabs.focus", "args": ["tabId": 7]]])
        app.send(["v": 1, "type": "ping", "payload": [String: Any]()])
        var got: [[String: Any]] = []
        for _ in 0 ..< 10 where got.count < 2 {
            got += messages(in: relay.reply(to: json(["type": "poll"]), profile: nil))
        }
        #expect(types(got) == ["command", "ping"])
        #expect(got.first?["id"] as? String == "c1")

        // The extension's answer travels to the app like any other message.
        _ = relay.reply(to: json(["v": 1, "type": "result", "replyTo": "c1", "payload": ["ok": true, "data": [String: Any]()]]), profile: nil)
        let seen = app.messages(atLeast: 3)
        #expect(types(seen) == ["host.hello", "hello", "result"])
        // An empty poll is an empty list, not an error.
        #expect(messages(in: relay.reply(to: json(["type": "poll"]), profile: nil)).isEmpty)
    }

    @Test("with the app not running the extension is told so, on its greeting and on every poll")
    func appNotRunning() throws {
        let app = try FakeApp()
        let path = app.path
        app.quit()
        let relay = SafariRelay(socketPath: path)
        #expect(types(messages(in: relay.reply(to: json(hello), profile: nil))) == ["host.appNotRunning"])
        #expect(types(messages(in: relay.reply(to: json(["type": "poll"]), profile: nil))).allSatisfy { $0 == "host.appNotRunning" })
    }

    @Test("when the app quits, the next exchange says so instead of failing")
    func appQuits() throws {
        let app = try FakeApp()
        app.answer("hello", with: welcome)
        let relay = SafariRelay(socketPath: app.path)
        _ = relay.reply(to: json(hello), profile: nil)
        app.quit()
        var got: [String] = []
        for _ in 0 ..< 10 where !got.contains("host.appNotRunning") {
            got += types(messages(in: relay.reply(to: json(["type": "poll"]), profile: nil)))
        }
        #expect(got.contains("host.appNotRunning"))
    }

    @Test("each Safari profile has its own connection to the app, introduced with its own origin")
    func profiles() throws {
        let app = try FakeApp()
        app.answer("hello", with: welcome)
        let relay = SafariRelay(socketPath: app.path)
        let work = UUID()
        _ = relay.reply(to: json(hello), profile: nil)
        _ = relay.reply(to: json(hello), profile: work)
        _ = relay.reply(to: json(["type": "poll"]), profile: work)

        let seen = app.messages(atLeast: 4)
        #expect(app.connectionCount == 2)
        let origins = seen.filter { $0["type"] as? String == "host.hello" }.compactMap { ($0["payload"] as? [String: Any])?["origin"] as? String }
        #expect(origins.count == 2)
        #expect(origins.contains { $0.contains("profile=\(work.uuidString)") })
        #expect(origins.contains { !$0.contains("profile=") })
        #expect(seen.filter { $0["type"] as? String == "hello" }.count == 2)
    }

    @Test("what Safari hands over that is not a message is answered with an empty reply and forwarded nowhere")
    func notAMessage() throws {
        let app = try FakeApp()
        let relay = SafariRelay(socketPath: app.path)
        #expect(SafariRelay.encode(nil) == Data("{}".utf8))
        #expect(SafariRelay.encode("text") == Data("{}".utf8))
        #expect(SafariRelay.encode(["type": "poll"]) == Data(#"{"type":"poll"}"#.utf8))
        #expect(messages(in: relay.reply(to: SafariRelay.encode(nil), profile: nil)).isEmpty)
        #expect(app.messages(atLeast: 0).isEmpty)
        #expect((SafariRelay.decode(Data("not json".utf8))["messages"] as? [Any])?.isEmpty == true)
    }

    @Test("the app's socket is looked for in the user's real home folder, at the protocol's path")
    func socketPath() {
        let path = SafariRelay.appSocketPath
        #expect(path.hasSuffix("/Library/Application Support/Lifeboat/pairing.sock"))
        // A sandboxed process's own home is its container; the app's socket is not in there.
        #expect(!path.contains("/Library/Containers/"))
        #expect(path.utf8.count < 104)
    }

    @Test("the entitlements allow exactly the app's socket, and the Info.plist names the handler")
    func bundlePieces() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let entitlements = try #require(NSDictionary(contentsOf: folder.appendingPathComponent("LifeboatSafariExtension.entitlements")) as? [String: Any])
        #expect(entitlements["com.apple.security.app-sandbox"] as? Bool == true)
        // No network entitlement of any kind (constitution 6): only the one local socket.
        #expect(entitlements.keys.filter { $0.contains("network") }.isEmpty)
        let rules = try #require(entitlements["com.apple.security.temporary-exception.sbpl"] as? [String])
        #expect(rules == [#"(allow network-outbound (remote unix-socket (regex #"/Library/Application Support/Lifeboat/pairing\.sock$")))"#])
        let pattern = try NSRegularExpression(pattern: #"/Library/Application Support/Lifeboat/pairing\.sock$"#)
        let path = SafariRelay.appSocketPath
        #expect(pattern.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil)

        let info = try #require(NSDictionary(contentsOf: folder.appendingPathComponent("Info.plist")) as? [String: Any])
        let point = try #require(info["NSExtension"] as? [String: Any])
        #expect(point["NSExtensionPointIdentifier"] as? String == "com.apple.Safari.web-extension")
        #expect(point["NSExtensionPrincipalClass"] as? String == "$(PRODUCT_MODULE_NAME).SafariWebExtensionHandler")
    }
}
