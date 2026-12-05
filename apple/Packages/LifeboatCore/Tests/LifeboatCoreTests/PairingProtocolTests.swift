import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// The pairing protocol's pieces on their own: envelopes, framing, chunking, the records on the
/// wire, the socket, and the native-messaging host manifest.
@Suite("Pairing protocol")
struct PairingProtocolTests {
    // MARK: Constants the two sides must agree on

    @Test("The names and numbers are the ones shared/schema/pairing-protocol.md gives")
    func constants() throws {
        #expect(PairingProtocol.version == 1)
        #expect(PairingProtocol.hostName == "com.lifeboat.host")
        #expect(PairingProtocol.chunkThreshold == 900_000)
        #expect(PairingProtocol.maximumFrameLength == 64 * 1024 * 1024)
        #expect(PairingProtocol.pingInterval == 20)
        #expect(PairingProtocol.defaultSocketPath.hasSuffix("/Library/Application Support/Lifeboat/pairing.sock"))
        // The extension id is the one the extension's engineer published.
        let published = Fixtures.root.deletingLastPathComponent().appendingPathComponent("schema/extension-id.json")
        let ids = try unwrap(JSONValue.parse(Data(contentsOf: published)).objectValue)
        #expect(PairingProtocol.extensionIDs == [try unwrap(ids["chrome"]?.stringValue)])

        #expect([PairingMessageType.hostHello, PairingMessageType.hostAppNotRunning, PairingMessageType.hello, PairingMessageType.tabsSnapshot,
                 PairingMessageType.mediaState, PairingMessageType.dataChanged, PairingMessageType.archiveAdded, PairingMessageType.linkRouted,
                 PairingMessageType.result, PairingMessageType.pong, PairingMessageType.welcome, PairingMessageType.pairConfirmed,
                 PairingMessageType.pairDeclined, PairingMessageType.dataReplace, PairingMessageType.command,
                 PairingMessageType.snapshotRequest, PairingMessageType.ping, PairingMessageType.dataChunk]
            == ["host.hello", "host.appNotRunning", "hello", "tabs.snapshot", "media.state", "data.changed", "archive.added", "link.routed",
                "result", "pong", "welcome", "pair.confirmed", "pair.declined", "data.replace", "command", "snapshot.request", "ping",
                "data.chunk"])
        #expect([PairingCommand.tabsOpen, PairingCommand.tabsFocus, PairingCommand.tabsClose, PairingCommand.tabsNavigate,
                 PairingCommand.tabsMove, PairingCommand.windowsFocus, PairingCommand.windowsSetFrame, PairingCommand.spacesActivate,
                 PairingCommand.mediaControl, PairingCommand.peekOpen, PairingCommand.splitCreate, PairingCommand.splitRemove,
                 PairingCommand.splitSwap, PairingCommand.boostsSetEnabled, PairingCommand.boostsSetAllEnabled]
            == ["tabs.open", "tabs.focus", "tabs.close", "tabs.navigate", "tabs.move", "windows.focus", "windows.setFrame", "spaces.activate",
                "media.control", "peek.open", "split.create", "split.remove", "split.swap", "boosts.setEnabled", "boosts.setAllEnabled"])
        #expect(MediaAction.allCases.map(\.rawValue) == ["play", "pause", "toggle", "mute", "unmute", "next", "previous", "pictureInPicture"])
    }

    // MARK: Envelope

    @Test("An envelope is written and read as the document shows it")
    func envelope() throws {
        let envelope = PairingEnvelope(type: "command", id: "abc", payload: ["name": "tabs.focus", "args": ["tabId": 34]])
        let object = try unwrap(JSONSerialization.jsonObject(with: envelope.encoded()) as? [String: Any])
        #expect(object["v"] as? Int == 1)
        #expect(object["type"] as? String == "command")
        #expect(object["id"] as? String == "abc")
        #expect(object["replyTo"] == nil)
        #expect((object["payload"] as? [String: Any])?["name"] as? String == "tabs.focus")
        #expect(PairingEnvelope(data: envelope.encoded()) == envelope)

        // What an extension sends, with its keys in any order and fields this version does not know.
        let text = #"{"payload":{"ok":false,"error":"unsupported"},"replyTo":"abc","type":"result","v":1,"sentAt":"now"}"#
        let read = try unwrap(PairingEnvelope(data: Data(text.utf8)))
        #expect(read.type == "result")
        #expect(read.replyTo == "abc")
        #expect(read.id == nil)
        #expect(read.payload["error"]?.stringValue == "unsupported")
        // A payload may be left out; a type may not.
        #expect(PairingEnvelope(data: Data(#"{"v":1,"type":"host.appNotRunning"}"#.utf8))?.payload.isEmpty == true)
        #expect(PairingEnvelope(data: Data(#"{"v":1,"payload":{}}"#.utf8)) == nil)
        #expect(PairingEnvelope(data: Data("not json".utf8)) == nil)
        #expect(PairingEnvelope(data: Data("[1,2,3]".utf8)) == nil)
        // A newer version is still read, so that it can be answered.
        #expect(PairingEnvelope(data: Data(#"{"v":7,"type":"hello","payload":{}}"#.utf8))?.version == 7)
    }

    // MARK: Framing

    @Test("A frame is a 32-bit little-endian length followed by the bytes")
    func framing() throws {
        let body = Data("{\"v\":1}".utf8)
        let frame = PairingFraming.frame(body)
        #expect(Array(frame.prefix(4)) == [7, 0, 0, 0])
        #expect(frame.dropFirst(4) == body)
        let long = Data(repeating: 0x20, count: 0x01_02_03)
        #expect(Array(PairingFraming.frame(long).prefix(4)) == [0x03, 0x02, 0x01, 0x00])
        #expect(PairingFraming.frame(Data()) == Data([0, 0, 0, 0]))
    }

    @Test("Frames are read back whole however the bytes arrive")
    func decoder() throws {
        let bodies = [Data("first".utf8), Data(), Data("the third one is longer".utf8), Data(repeating: 0x41, count: 70_000)]
        var stream = Data()
        for body in bodies { stream.append(PairingFraming.frame(body)) }

        // All at once.
        var all = PairingFrameDecoder()
        #expect(try all.append(stream) == bodies)
        #expect(all.pendingByteCount == 0)

        // One byte at a time.
        var slow = PairingFrameDecoder()
        var read: [Data] = []
        for byte in stream { read += try slow.append(Data([byte])) }
        #expect(read == bodies)

        // In uneven pieces that cut lengths and bodies in half.
        var uneven = PairingFrameDecoder()
        read = []
        var offset = 0
        var size = 1
        while offset < stream.count {
            let end = min(stream.count, offset + size)
            read += try uneven.append(stream.subdata(in: offset..<end))
            offset = end
            size = size * 3 + 1
        }
        #expect(read == bodies)

        // Half a frame waits.
        var waiting = PairingFrameDecoder()
        #expect(try waiting.append(PairingFraming.frame(Data("abcdef".utf8)).prefix(7)).isEmpty)
        #expect(waiting.pendingByteCount == 7)
    }

    @Test("A frame that claims to be longer than any reader accepts ends the stream")
    func frameTooLong() {
        var decoder = PairingFrameDecoder(maximumLength: 1000)
        #expect(throws: PairingFramingError.frameTooLong(1001)) { try decoder.append(Data([0xE9, 0x03, 0, 0])) }
        var standard = PairingFrameDecoder()
        #expect(throws: PairingFramingError.frameTooLong(Int(UInt32.max))) { try standard.append(Data([0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3])) }
    }

    // MARK: Chunking

    @Test("A message under the limit travels as it is")
    func smallMessagesAreNotChunked() {
        let envelope = PairingEnvelope(type: "data.replace", payload: ["document": ["note": "small"]])
        #expect(PairingChunking.bodies(for: envelope) == [envelope.encoded()])
    }

    @Test("A message over 900 kB travels as data.chunk messages that each stay under the limit, and is put back together exactly")
    func largeMessagesAreChunked() throws {
        // Quotes, backslashes, control characters, and characters of two, three and four bytes:
        // everything that costs more inside a chunk than it does in the original.
        let awkward = "say \"hi\" \\ back\ttab\nline é ü 東京 𠀋𝄞 "
        let text = String(repeating: awkward, count: 60_000)
        let envelope = PairingEnvelope(type: "data.replace", id: "big", payload: ["document": ["text": .string(text)]])
        #expect(envelope.encoded().count > 2_000_000)

        let bodies = PairingChunking.bodies(for: envelope, transfer: "transfer-1")
        #expect(bodies.count >= 3)
        var assembler = PairingChunkAssembler()
        var whole: Data?
        for (index, body) in bodies.enumerated() {
            #expect(body.count <= PairingProtocol.chunkThreshold, "chunk \(index) is \(body.count) bytes")
            let chunk = try unwrap(PairingEnvelope(data: body))
            #expect(chunk.type == "data.chunk")
            #expect(chunk.payload["transfer"]?.stringValue == "transfer-1")
            #expect(chunk.payload["index"]?.integerValue == Int64(index))
            #expect(chunk.payload["count"]?.integerValue == Int64(bodies.count))
            #expect(whole == nil)
            whole = assembler.add(frame: body)
        }
        #expect(assembler.openTransferCount == 0)
        #expect(PairingEnvelope(data: try unwrap(whole)) == envelope)
    }

    @Test("Slices arrive in any order, twice, or mixed with another transfer, and still give the original")
    func chunksOutOfOrder() throws {
        let first = PairingEnvelope(type: "data.changed", payload: ["document": ["text": .string(String(repeating: "abc ", count: 500))]])
        let second = PairingEnvelope(type: "data.changed", payload: ["document": ["text": .string(String(repeating: "xyz ", count: 400))]])
        let a = PairingChunking.bodies(for: first, threshold: 600, transfer: "a")
        let b = PairingChunking.bodies(for: second, threshold: 600, transfer: "b")
        #expect(a.count > 3 && b.count > 3)
        var assembler = PairingChunkAssembler()
        var results: [PairingEnvelope] = []
        var mixed: [Data] = []
        for index in 0..<max(a.count, b.count) {
            if index < b.count { mixed.append(b[b.count - 1 - index]) }
            if index < a.count {
                mixed.append(a[a.count - 1 - index])
                // The same slice again does no harm.
                mixed.append(a[a.count - 1 - index])
            }
        }
        for body in mixed {
            if let whole = assembler.add(frame: body), let envelope = PairingEnvelope(data: whole) { results.append(envelope) }
        }
        #expect(Set(results.map(\.payload)) == [first.payload, second.payload])
        #expect(assembler.openTransferCount <= 1)
    }

    @Test("A slice cut in the middle of a character pair, as a JavaScript sender cuts, is joined with its other half")
    func surrogatePairSplitAcrossChunks() throws {
        let original = PairingEnvelope(type: "data.changed", payload: ["document": ["title": "Notes 𠀋 and 𝄞 end"]])
        let units = Array(String(decoding: original.encoded(), as: UTF8.self).utf16)
        // Cut right after the first half of 𠀋.
        let cut = try unwrap(units.firstIndex { (0xD800...0xDBFF).contains($0) }) + 1
        let slices = [Array(units[..<cut]), Array(units[cut...])]
        var assembler = PairingChunkAssembler()
        var whole: Data?
        for (index, slice) in slices.enumerated() {
            let body = "{\"v\":1,\"type\":\"data.chunk\",\"payload\":{\"transfer\":\"t\",\"index\":\(index),\"count\":2,"
                + "\"data\":\(FakeExtension.javaScriptStringLiteral(slice))}}"
            // A strict JSON reader refuses half a pair; the chunk reader must not.
            #expect(body.contains("\\ud840") || body.contains("\\udc0b"))
            #expect(LenientChunkReader.looksLikeChunk(Data(body.utf8)))
            whole = assembler.add(frame: Data(body.utf8))
        }
        #expect(PairingEnvelope(data: try unwrap(whole)) == original)
    }

    @Test("Chunks that make no sense are dropped without harm")
    func badChunks() {
        var assembler = PairingChunkAssembler(maximumSize: 100)
        func chunk(_ transfer: String, _ index: Int, _ count: Int, _ data: String) -> Data {
            PairingEnvelope(type: "data.chunk", payload: ["transfer": .string(transfer), "index": .int(Int64(index)),
                                                          "count": .int(Int64(count)), "data": .string(data)]).encoded()
        }
        #expect(assembler.add(frame: Data("nonsense".utf8)) == nil)
        #expect(assembler.add(frame: chunk("a", 5, 2, "x")) == nil)
        #expect(assembler.add(frame: chunk("a", -1, 2, "x")) == nil)
        #expect(assembler.add(frame: chunk("a", 0, 0, "x")) == nil)
        #expect(assembler.openTransferCount == 0)
        // The count changes halfway: the transfer is abandoned.
        #expect(assembler.add(frame: chunk("b", 0, 3, "x")) == nil)
        #expect(assembler.add(frame: chunk("b", 1, 4, "y")) == nil)
        #expect(assembler.openTransferCount == 0)
        // More than the reader accepts: abandoned.
        #expect(assembler.add(frame: chunk("c", 0, 2, String(repeating: "z", count: 80))) == nil)
        #expect(assembler.add(frame: chunk("c", 1, 2, String(repeating: "z", count: 80))) == nil)
        #expect(assembler.openTransferCount == 0)
        // An ordinary message is not a chunk.
        #expect(assembler.add(frame: PairingEnvelope(type: "ping").encoded()) == nil)
    }

    // MARK: Records on the wire

    @Test("hello, Window, Tab, Group and Player are read from the JSON the document shows")
    func wireRecords() throws {
        func object(_ text: String) throws -> JSONObject { try unwrap(JSONValue.parse(Data(text.utf8)).objectValue) }

        let hello = try unwrap(ExtensionHello(json: object(
            #"{"extensionVersion":"1.0.0","browser":"chrome","capabilities":{"sidePanel":true,"tabGroups":true,"splitView":true,"userScripts":false,"tabsMove":true},"token":null,"profileHint":"me@example.com"}"#)))
        #expect(hello.extensionVersion == "1.0.0")
        #expect(hello.browser == .chrome)
        #expect(hello.capabilities == ExtensionCapabilities(sidePanel: true, tabGroups: true, splitView: true, userScripts: false, tabsMove: true))
        #expect(hello.token == nil)
        #expect(hello.profileHint == "me@example.com")
        #expect(ExtensionHello(json: hello.json) == hello)
        // Capabilities a build does not mention are off.
        #expect(try unwrap(ExtensionHello(json: object(#"{"extensionVersion":"0.9","browser":"safari","token":"abc"}"#))).capabilities == ExtensionCapabilities())
        #expect(ExtensionHello(json: [:]) == nil)

        let window = try unwrap(WireWindow(json: object(
            #"{"id":12,"focused":true,"type":"normal","state":"normal","frame":{"x":0,"y":0,"width":1280,"height":800},"tabs":[{"id":34,"index":0,"title":"Inbox","url":"https://mail.example.com/","active":true,"loading":false,"pinned":false,"audible":false,"muted":false,"groupId":-1,"splitWith":null,"spaceId":"space-1","itemId":null,"boosted":false,"lastViewed":"2026-12-04T10:15:00.000Z"}]}"#)))
        #expect(window.id == 12)
        #expect(window.focused)
        #expect(window.type == "normal")
        #expect(window.frame == WindowFrame(x: 0, y: 0, width: 1280, height: 800))
        let tab = try unwrap(window.tabs.first)
        #expect(tab.id == 34)
        #expect(tab.title == "Inbox")
        #expect(tab.active)
        #expect(tab.groupId == -1)
        #expect(tab.splitWith == nil)
        #expect(tab.spaceId == "space-1")
        #expect(tab.itemId == nil)
        #expect(tab.lastViewed == LifeboatTime.parse("2026-12-04T10:15:00.000Z"))
        #expect(WireWindow(json: window.json) == window)
        // A tab without the optional fields, as an older build might send it.
        let bare = try unwrap(WireTab(json: object(#"{"id":1,"index":0,"title":"","url":"about:blank","active":false}"#)))
        #expect(!bare.pinned && !bare.audible && !bare.boosted && bare.groupId == -1 && bare.lastViewed == nil)
        #expect(WireTab(json: ["title": "no id"]) == nil)

        let group = try unwrap(WireGroup(json: object(#"{"id":5,"windowId":12,"title":"Work","color":"blue","collapsed":false,"spaceId":null}"#)))
        #expect(group == WireGroup(id: 5, windowId: 12, title: "Work", color: "blue"))
        #expect(WireGroup(json: group.json) == group)

        let player = try unwrap(WirePlayer(json: object(
            #"{"tabId":34,"title":"Song","artist":null,"playing":true,"muted":false,"hasNext":false,"hasPrevious":false,"canPictureInPicture":true,"inPictureInPicture":false}"#)))
        #expect(player == WirePlayer(tabId: 34, title: "Song", playing: true, canPictureInPicture: true))
        #expect(WirePlayer(json: player.json) == player)

        let snapshot = WireSnapshot(json: ["windows": [.object(window.json)], "groups": [.object(group.json), "not a group"]])
        #expect(snapshot == WireSnapshot(windows: [window], groups: [group]))
        #expect(WireSnapshot(json: snapshot?.json ?? [:]) == snapshot)
        #expect(WireSnapshot(json: ["windows": []]) == WireSnapshot(windows: []))
        // A snapshot that cannot be read whole is not read at all: a window left out would look closed.
        #expect(WireSnapshot(json: ["windows": [.object(window.json), "not a window"]]) == nil)
        #expect(WireSnapshot(json: ["windows": "not a list"]) == nil)
        #expect(WireSnapshot(json: [:]) == nil)
    }

    // MARK: The socket

    @Test("The socket is private to this user, replaces one left behind by a crash, and refuses to run twice")
    func socketServer() async throws {
        let path = socketDirectory().appendingPathComponent("p.sock").path
        // A socket left behind by a Lifeboat that did not shut down: bound, and nobody listening.
        let stale = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(stale, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(bound == 0)
        close(stale)
        #expect(FileManager.default.fileExists(atPath: path))
        let server = try PairingSocketServer(path: path)
        let mode = try unwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        #expect(mode & 0o777 == 0o600)

        // Both ends: frames go each way, in order, including one larger than a socket buffer.
        let client = try PairingConnection.connect(to: path)
        var accepted = server.connections.makeAsyncIterator()
        let serverSide = try unwrap(await accepted.next())
        let big = Data((0..<400_000).map { UInt8(truncatingIfNeeded: $0) })
        client.send(Data("one".utf8))
        client.send(big)
        client.send(PairingEnvelope(type: "ping"))
        var incoming = serverSide.frames.makeAsyncIterator()
        #expect(await incoming.next() == Data("one".utf8))
        #expect(await incoming.next() == big)
        #expect(PairingEnvelope(data: try unwrap(await incoming.next()))?.type == "ping")
        serverSide.send(Data("back".utf8))
        var replies = client.frames.makeAsyncIterator()
        #expect(await replies.next() == Data("back".utf8))

        // One end closes; the other end's stream finishes.
        client.close()
        #expect(await incoming.next() == nil)
        #expect(client.isClosed)

        // A second Lifeboat finds the first one listening and leaves its socket alone.
        #expect(throws: PairingSocketError.alreadyInUse(path)) { try PairingSocketServer(path: path) }
        #expect(FileManager.default.fileExists(atPath: path))

        // Stopping removes the socket file, and the path can be used again.
        server.stop()
        #expect(await eventually { !FileManager.default.fileExists(atPath: path) })
        let again = try PairingSocketServer(path: path)
        again.stop()
        #expect(await eventually { !FileManager.default.fileExists(atPath: path) })

        // A file of another kind at the path is not Lifeboat's to remove.
        try Data("keep me".utf8).write(to: URL(fileURLWithPath: path))
        #expect(throws: PairingSocketError.notASocket(path)) { try PairingSocketServer(path: path) }
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == Data("keep me".utf8))
        try FileManager.default.removeItem(atPath: path)

        #expect(throws: PairingSocketError.pathTooLong(String(repeating: "x", count: 200))) {
            try PairingSocketServer(path: String(repeating: "x", count: 200))
        }
        #expect(throws: PairingSocketError.self) { try PairingConnection.connect(to: path) }
    }

    @Test("A sender of a frame too long to be real is disconnected")
    func oversizedFrameClosesTheConnection() async throws {
        let path = socketDirectory().appendingPathComponent("p.sock").path
        let server = try PairingSocketServer(path: path)
        defer { server.stop() }
        let client = try WireClient(path: path)
        var accepted = server.connections.makeAsyncIterator()
        let serverSide = try unwrap(await accepted.next())
        client.sendRaw(Data([0xFF, 0xFF, 0xFF, 0x7F, 1, 2, 3]))
        var incoming = serverSide.frames.makeAsyncIterator()
        #expect(await incoming.next() == nil)
        #expect(client.receive() == nil)
    }

    // MARK: Host manifest

    @Test("The host manifest is written for the browsers that are in use, with the contents the document gives")
    func hostManifest() throws {
        let home = temporaryDirectory()
        let support = home.appendingPathComponent("Library/Application Support")
        // Chrome and Brave have been used on this Mac; the others have not.
        try FileManager.default.createDirectory(at: support.appendingPathComponent("Google/Chrome"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support.appendingPathComponent("BraveSoftware/Brave-Browser"), withIntermediateDirectories: true)
        let host = "/Applications/Lifeboat.app/Contents/MacOS/lifeboat-host"

        let written = NativeHostManifest.install(hostPath: host, home: home)
        #expect(written.map(\.path) == [
            support.appendingPathComponent("Google/Chrome/NativeMessagingHosts/com.lifeboat.host.json").path,
            support.appendingPathComponent("BraveSoftware/Brave-Browser/NativeMessagingHosts/com.lifeboat.host.json").path,
        ])
        #expect(!FileManager.default.fileExists(atPath: support.appendingPathComponent("Microsoft Edge").path))
        let manifest = try unwrap(JSONSerialization.jsonObject(with: Data(contentsOf: written[0])) as? [String: Any])
        #expect(manifest["name"] as? String == "com.lifeboat.host")
        #expect(manifest["description"] as? String == "Lifeboat pairing host")
        #expect(manifest["path"] as? String == host)
        #expect(manifest["type"] as? String == "stdio")
        #expect(manifest["allowed_origins"] as? [String] == ["chrome-extension://efcphpecpdebelncgmhnidioodogjocl/"])
        #expect(manifest.count == 5)

        // Writing again changes nothing; only the browsers asked for are written when some are named.
        #expect(NativeHostManifest.install(hostPath: host, for: [.brave, .edge], home: home).count == 1)
        #expect(NativeHostManifest.url(for: .safari, home: home) == nil)
        #expect(NativeHostManifest.browserDirectories.map(\.directory) == ["Google/Chrome", "Google/Chrome Beta", "Google/Chrome Dev",
                                                                         "Google/Chrome Canary", "Chromium", "BraveSoftware/Brave-Browser",
                                                                         "Microsoft Edge", "Vivaldi"])
        #expect(NativeHostManifest.uninstall(home: home).count == 2)
        #expect(!FileManager.default.fileExists(atPath: written[0].path))
        // The browsers' own folders are left as they were.
        #expect(FileManager.default.fileExists(atPath: support.appendingPathComponent("Google/Chrome").path))
    }

    // MARK: Tokens

    @Test("A pairing token is 32 random bytes in base64url, and only its hash is kept")
    func tokens() async {
        let tokens = await MainActor.run { (0..<50).map { _ in PairingService.makeToken() } }
        #expect(Set(tokens).count == 50)
        for token in tokens {
            #expect(token.count == 43)
            #expect(token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        }
        let key = await MainActor.run { PairingService.key(forToken: "abc") }
        #expect(key == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
