import BrowserDriverKit
import Foundation
import LifeboatCore
import LifeboatHostKit
import Testing

// The Safari bridge, run as the handler would run it: one `exchange` per message from the
// extension, against a Unix socket in a temporary folder standing in for the app, and then against
// the real app model. Nothing here touches Safari or the real socket in Application Support.

private func messages(_ reply: Data) -> [[String: Any]] {
    ((Wire.object(reply)?["messages"]) as? [[String: Any]]) ?? []
}

private func types(_ reply: Data) -> [String] {
    messages(reply).map { $0["type"] as? String ?? "?" }
}

private func safariHello() -> [String: Any] {
    ["v": 1, "type": "hello", "payload": [
        "extensionVersion": "1.0.0", "browser": "safari", "token": NSNull(), "profileHint": NSNull(),
        "capabilities": ["sidePanel": false, "tabGroups": false, "splitView": false, "userScripts": false, "tabsMove": false],
    ] as [String: Any]]
}

@Suite("Safari bridge")
struct SafariBridgeTests {
    private func setUp(listening: Bool = true, replyWait: TimeInterval = 3, pollWait: TimeInterval = 3,
                       maximumReplyBytes: Int = 900_000) throws -> (bridge: SafariBridge, app: AppEnd?, path: String) {
        let path = shortDirectory().appendingPathComponent("p.sock").path
        let app = listening ? try AppEnd(path: path) : nil
        let bridge = SafariBridge(configuration: SafariBridge.Configuration(
            socketPath: path, browser: "safari", origin: "safari-web-extension://example", replyWait: replyWait, pollWait: pollWait,
            maximumReplyBytes: maximumReplyBytes))
        return (bridge, app, path)
    }

    private func cleanUp(_ path: String) {
        try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
    }

    @Test("The bridge says host.hello first, forwards each message unchanged, and returns what the app queued as {\"messages\": [...]}")
    func relaysBothWays() async throws {
        let (bridge, listening, path) = try setUp()
        let app = try unwrap(listening)
        defer {
            bridge.close()
            app.tearDown()
            cleanUp(path)
        }
        #expect(bridge.configuration.browser == "safari")
        #expect(SafariBridge.Configuration().socketPath == NativeHost.defaultSocketPath)
        #expect(!bridge.isConnected)

        // The extension's first message. Its answer travels back in the same exchange.
        let hello = Wire.body(safariHello())
        async let first = offThread { bridge.exchange(hello) }
        #expect(await app.accept())
        let hostHello = try unwrap(await app.receive())
        #expect(hostHello["type"] as? String == "host.hello")
        #expect(hostHello["v"] as? Int == 1)
        #expect((hostHello["payload"] as? [String: Any])?["browser"] as? String == "safari")
        #expect((hostHello["payload"] as? [String: Any])?["origin"] as? String == "safari-web-extension://example")
        #expect(await app.receiveBody() == hello)
        app.send(["v": 1, "type": "welcome", "payload": ["appVersion": "1.0.0", "product": "mac", "paired": true, "needsConfirmation": false] as [String: Any]])
        let welcome = await first
        #expect(types(welcome) == ["welcome"])
        #expect((messages(welcome).first?["payload"] as? [String: Any])?["paired"] as? Bool == true)
        #expect(bridge.isConnected)

        // A state message expects no answer: it is forwarded byte for byte and the exchange returns at once.
        let snapshot = Data(#"{"payload":{"groups":[],"windows":[]},"type":"tabs.snapshot","v":1,"note":"snow ☃ é"}"#.utf8)
        let clock = ContinuousClock()
        let started = clock.now
        let empty = await offThread { bridge.exchange(snapshot) }
        #expect(clock.now - started < .seconds(1))
        #expect(String(decoding: empty, as: UTF8.self) == #"{"messages":[]}"#)
        #expect(await app.receiveBody() == snapshot)

        // What the app sends meanwhile waits, in order, for the extension to ask.
        app.send(["v": 1, "type": "snapshot.request", "payload": [String: Any]()])
        app.send(["v": 1, "type": "ping", "payload": [String: Any]()])
        var waited = 0
        while bridge.queuedMessageCount < 2, waited < 2000 {
            try await Task.sleep(for: .milliseconds(2))
            waited += 2
        }
        let polled = await offThread { bridge.exchange(Data(#"{"type":"poll"}"#.utf8)) }
        #expect(types(polled) == ["snapshot.request", "ping"])
        #expect(bridge.queuedMessageCount == 0)

        // A poll with nothing queued waits for the next message rather than returning empty-handed.
        async let waiting = offThread { bridge.exchange(Data(#"{"type":"poll"}"#.utf8)) }
        try await Task.sleep(for: .milliseconds(30))
        app.send(["v": 1, "type": "command", "id": "c-1", "payload": ["name": "tabs.focus", "args": ["tabId": 3]] as [String: Any]])
        #expect(types(await waiting) == ["command"])

        // The answer goes to the app; neither poll did. The handler's own form takes and gives dictionaries.
        let reply = bridge.exchange(["v": 1, "type": "result", "replyTo": "c-1", "payload": ["ok": true, "data": [String: Any]()] as [String: Any]])
        #expect((reply["messages"] as? [Any])?.isEmpty == true)
        let next = try unwrap(await app.receive())
        #expect(next["type"] as? String == "result")
        #expect(next["replyTo"] as? String == "c-1")

        // Something that is not a message is not forwarded, and does no harm.
        #expect(types(bridge.exchange(Data("not json".utf8))) == [])
        #expect(types(bridge.exchange(Data(#"["type","hello"]"#.utf8))) == [])
        let marker = Data(#"{"type":"pong","v":1}"#.utf8)
        _ = bridge.exchange(marker)
        #expect(await app.receiveBody() == marker)
    }

    @Test("While the app is not running the extension is told so, and its greeting is repeated once the app is there")
    func appNotRunning() async throws {
        let (bridge, _, path) = try setUp(listening: false, pollWait: 0.05)
        defer {
            bridge.close()
            cleanUp(path)
        }
        let hello = Wire.body(safariHello())
        let refused = bridge.exchange(hello)
        #expect(types(refused) == ["host.appNotRunning"])
        #expect(messages(refused).first?["v"] as? Int == 1)
        #expect(!bridge.isConnected)
        // Asked again, it says so again, once per exchange.
        #expect(types(bridge.exchange(Data(#"{"type":"poll"}"#.utf8))) == ["host.appNotRunning"])
        #expect(types(bridge.exchange(Data(#"{"type":"tabs.snapshot","v":1,"payload":{"windows":[],"groups":[]}}"#.utf8))) == ["host.appNotRunning"])

        // Lifeboat is started. The next poll connects, and the app hears the greeting it missed.
        let app = try AppEnd(path: path)
        defer { app.tearDown() }
        async let polled = offThread { bridge.exchange(Data(#"{"type":"poll"}"#.utf8)) }
        #expect(await app.accept())
        #expect(try unwrap(await app.receive())["type"] as? String == "host.hello")
        #expect(await app.receiveBody() == hello)
        app.send(["v": 1, "type": "welcome", "payload": ["paired": true, "needsConfirmation": false] as [String: Any]])
        // Nothing stale is handed over: only what this connection's app said.
        #expect(types(await polled) == ["welcome"])
        #expect(bridge.isConnected)
    }

    @Test("When the app quits the extension is told at its next exchange; a bridge with no greeting to repeat asks for one")
    func appQuits() async throws {
        let (bridge, listening, path) = try setUp(replyWait: 0.05, pollWait: 0.05)
        let app = try unwrap(listening)
        defer {
            bridge.close()
            app.tearDown()
            cleanUp(path)
        }
        let hello = Wire.body(safariHello())
        async let greeted = offThread { bridge.exchange(hello) }
        #expect(await app.accept())
        #expect(try unwrap(await app.receive())["type"] as? String == "host.hello")
        #expect(await app.receiveBody() == hello)
        _ = await greeted

        // The app quits.
        app.closeConnection()
        var waited = 0
        while bridge.isConnected, waited < 3000 {
            try await Task.sleep(for: .milliseconds(2))
            waited += 2
        }
        #expect(!bridge.isConnected)
        // The listener is still there in this test, so the poll that reports the loss also
        // reconnects and repeats the greeting: the session picks up where a new app would start.
        async let after = offThread { bridge.exchange(Data(#"{"type":"poll"}"#.utf8)) }
        #expect(await app.accept())
        #expect(try unwrap(await app.receive())["type"] as? String == "host.hello")
        #expect(await app.receiveBody() == hello)
        #expect(types(await after) == [])

        // A new handler process has no greeting to repeat. The app is not sent a state message
        // from an extension it has not met; the extension is asked to greet again instead.
        let fresh = SafariBridge(configuration: SafariBridge.Configuration(socketPath: path, replyWait: 0.05, pollWait: 0.05))
        defer { fresh.close() }
        let snapshot = Data(#"{"type":"tabs.snapshot","v":1,"payload":{"windows":[],"groups":[]}}"#.utf8)
        async let unintroduced = offThread { fresh.exchange(snapshot) }
        #expect(await app.accept())
        #expect(try unwrap(await app.receive())["type"] as? String == "host.hello")
        #expect(types(await unintroduced) == ["host.appNotRunning"])
        // Then it greets, and from there on everything is forwarded.
        async let again = offThread { fresh.exchange(hello) }
        #expect(await app.receiveBody() == hello)
        _ = await again
        _ = fresh.exchange(snapshot)
        #expect(await app.receiveBody() == snapshot)
    }

    @Test("A reply stays under the size limit, and what does not fit waits for the next exchange")
    func replySize() async throws {
        let (bridge, listening, path) = try setUp(replyWait: 2, pollWait: 0.05, maximumReplyBytes: 1000)
        let app = try unwrap(listening)
        defer {
            bridge.close()
            app.tearDown()
            cleanUp(path)
        }
        async let greeted = offThread { bridge.exchange(Wire.body(safariHello())) }
        #expect(await app.accept())
        _ = await app.receive()
        _ = await app.receive()
        let filler = String(repeating: "x", count: 400)
        for index in 0..<3 {
            app.send(["v": 1, "type": "data.chunk", "payload": ["transfer": "t", "index": index, "count": 3, "data": filler] as [String: Any]])
        }
        // Whichever of the three had arrived when the greeting's exchange returned, the rest follow in order.
        var indexes: [Int] = []
        var replies = [await greeted]
        var rounds = 0
        while indexes.count < 3, rounds < 200 {
            for reply in replies {
                #expect(reply.count <= 1000 + 20)
                indexes += messages(reply).compactMap { ($0["payload"] as? [String: Any])?["index"] as? Int }
            }
            replies = [await offThread { bridge.exchange(Data(#"{"type":"poll"}"#.utf8)) }]
            rounds += 1
        }
        #expect(indexes == [0, 1, 2])
        // A message larger than the limit still travels, alone.
        app.send(["v": 1, "type": "data.replace", "payload": ["document": String(repeating: "y", count: 3000)]])
        var big: [String] = []
        rounds = 0
        while big.isEmpty, rounds < 200 {
            big = types(await offThread { bridge.exchange(Data(#"{"type":"poll"}"#.utf8)) })
            rounds += 1
        }
        #expect(big == ["data.replace"])
    }
}

/// The bridge between Safari's handler and the real app model.
@MainActor
@Suite("Safari bridge with the app")
struct SafariBridgeWithAppTests {
    @Test("The Safari build pairs through the bridge without a question, its tabs arrive, and it is told when the app quits")
    func pairsWithoutAQuestion() async throws {
        let path = shortDirectory().appendingPathComponent("p.sock").path
        let directory = shortDirectory()
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
        }
        let environment = LifeboatEnvironment(
            arcSidebarURL: directory.appendingPathComponent("no-arc/StorableSidebar.json"), isArcRunning: { false }, openSystemURL: { _ in },
            pasteboard: InMemoryPasteboard(), defaultBrowser: FakeDefaultBrowser(.isDefault), pairingSocket: .path(path),
            housekeepingInterval: nil)
        let model = try LifeboatModel(directory: directory, drivers: [FakeBrowserDriver.safari()], archive: InMemoryArchive(),
                                      environment: environment)
        let home = try model.createSpace(name: "Home", homeBrowser: .safari)
        let bridge = SafariBridge(configuration: SafariBridge.Configuration(socketPath: path, replyWait: 3, pollWait: 0.2))
        defer { bridge.close() }

        // Safari can load the extension while the app is not running.
        #expect(types(await offThread { bridge.exchange(Wire.body(safariHello())) }) == ["host.appNotRunning"])

        await model.start()
        #expect(model.pairing.isListening)
        // The next poll reaches the app, which welcomes the Safari build as paired, with no question.
        var received: [String] = []
        var rounds = 0
        while !received.contains("snapshot.request"), rounds < 50 {
            received += types(await offThread { bridge.exchange(Data(#"{"type":"poll"}"#.utf8)) })
            rounds += 1
        }
        #expect(received.first == "welcome")
        #expect(received.contains("snapshot.request"))
        #expect(model.pairing.requests.isEmpty)
        #expect(await eventually { model.pairing.extensions.count == 1 })
        #expect(model.pairing.extensions.first?.browser == .safari)

        // Its tabs arrive through the bridge and are the Space's open tabs.
        let snapshot: [String: Any] = ["v": 1, "type": "tabs.snapshot", "payload": [
            "windows": [[
                "id": 4, "focused": true, "type": "normal", "state": "normal",
                "tabs": [[
                    "id": 9, "index": 0, "title": "Recipes", "url": "https://recipes.example.net/", "active": true, "loading": false,
                    "pinned": false, "audible": false, "muted": false, "groupId": -1, "splitWith": NSNull(), "spaceId": NSNull(),
                    "itemId": NSNull(), "boosted": false,
                ] as [String: Any]],
            ] as [String: Any]],
            "groups": [] as [Any],
        ] as [String: Any]]
        let snapshotBody = Wire.body(snapshot)
        _ = await offThread { bridge.exchange(snapshotBody) }
        #expect(await eventually { model.isPaired(.safari) && model.session.tabs(in: home.id).map(\.url) == ["https://recipes.example.net/"] })
        #expect(model.pairing.extensions.first?.isLive == true)
        #expect(model.session.capabilities(of: .safari)?.liveEvents == true)
        // Safari has no Split View and no tab groups, and the app says so.
        #expect(model.extensionFeatures[.safari]?.splitView == false)
        #expect(model.extensionFeatures[.safari]?.tabGroups == false)

        // A command for the extension waits in the bridge until the extension asks, and its answer goes back.
        let ref = try unwrap(model.session.tabs(in: home.id).first?.ref)
        async let focused: Void = model.session.focus(ref)
        var command: [String: Any]?
        rounds = 0
        while command == nil, rounds < 50 {
            let reply = await offThread { bridge.exchange(Data(#"{"type":"poll"}"#.utf8)) }
            command = messages(reply).first { $0["type"] as? String == "command" }
            rounds += 1
        }
        let sent = try unwrap(command)
        #expect((sent["payload"] as? [String: Any])?["name"] as? String == "tabs.focus")
        let id = try unwrap(sent["id"] as? String)
        let answer = Wire.body(["v": 1, "type": "result", "replyTo": id, "payload": ["ok": true, "data": [String: Any]()] as [String: Any]])
        _ = await offThread { bridge.exchange(answer) }
        try await focused

        // The app quits: the extension is told at its next exchange and carries on alone.
        await model.shutDown()
        var told = false
        rounds = 0
        while !told, rounds < 100 {
            told = types(await offThread { bridge.exchange(Data(#"{"type":"poll"}"#.utf8)) }).contains("host.appNotRunning")
            rounds += 1
        }
        #expect(told)
        #expect(!bridge.isConnected)
    }
}
