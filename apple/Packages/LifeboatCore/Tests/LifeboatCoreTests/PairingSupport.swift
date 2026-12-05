import BrowserDriverKit
import Foundation
import Testing
@testable import LifeboatCore

/// A folder short enough to hold a Unix socket, whose path is limited to 103 bytes.
func socketDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lb-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    TemporaryFolders.shared.add(url)
    return url
}

/// A blocking Unix-socket client written against shared/schema/pairing-protocol.md alone: it shares
/// no code with the app's side, so the two only understand each other if both follow the document.
final class WireClient: @unchecked Sendable {
    private let fd: Int32
    private let writeLock = NSLock()

    init(path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TestFailure.missing("socket") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw TestFailure.missing("a short socket path") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
        }
        guard result == 0 else {
            close(fd)
            throw TestFailure.missing("a listener at \(path) (errno \(errno))")
        }
    }

    /// One frame: a 32-bit little-endian length, then the bytes.
    func send(_ body: Data) {
        var frame = Data([UInt8(body.count & 0xFF), UInt8((body.count >> 8) & 0xFF), UInt8((body.count >> 16) & 0xFF),
                          UInt8((body.count >> 24) & 0xFF)])
        frame.append(body)
        sendRaw(frame)
    }

    /// Bytes as they are, for tests that send frames in pieces or frames that are wrong.
    func sendRaw(_ bytes: Data) {
        writeLock.lock()
        defer { writeLock.unlock() }
        var offset = 0
        while offset < bytes.count {
            let sent = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + offset, bytes.count - offset) }
            if sent > 0 { offset += sent } else if sent < 0, errno == EINTR { continue } else { return }
        }
    }

    /// The next frame's body, or nil when the other end has closed.
    func receive() -> Data? {
        guard let header = readExactly(4) else { return nil }
        let length = Int(header[0]) | Int(header[1]) << 8 | Int(header[2]) << 16 | Int(header[3]) << 24
        return readExactly(length)
    }

    private func readExactly(_ count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let got = data.withUnsafeMutableBytes { read(fd, $0.baseAddress! + offset, count - offset) }
            if got > 0 { offset += got } else if got < 0, errno == EINTR { continue } else { return nil }
        }
        return data
    }

    func shutDown() {
        shutdown(fd, SHUT_RDWR)
    }

    deinit {
        close(fd)
    }
}

/// An in-process stand-in for the Lifeboat extension in one browser profile. It speaks the wire
/// protocol over a real socket, keeps what an extension keeps (its token and its copy of the
/// data), reports the tabs of the fake browser it lives in, and carries out the app's commands in
/// that browser.
final class FakeExtension: @unchecked Sendable {
    typealias Message = [String: Any]

    /// The browser this extension is installed in.
    let browser: FakeBrowserDriver
    private let lock = NSLock()
    private var client: WireClient?
    private var connectionNumber = 0

    // What the extension keeps in storage.local.
    private var storedToken: String?
    private var storedDocument: Message?
    private var isDeclined = false

    // How it behaves.
    private var wireBrowser = "chrome"
    private var hostBrowser: String? = "chrome"
    private var capabilityFlags: [String: Bool] = ["sidePanel": true, "tabGroups": true, "splitView": true, "userScripts": false, "tabsMove": true]
    private var hint: String?
    private var protocolVersion = 1
    private var unsupported: Set<String> = []
    private var failures: [String: String] = [:]
    private var unanswered: Set<String> = []
    private var chunkUnits = 900_000
    private var hiddenWindowIDs: Set<Int> = []

    // What it knows about tabs that the browser itself does not say.
    private var tabExtras: [Int: Message] = [:]
    private var groupList: [Message] = []
    private var playerList: [Message] = []
    /// What `bookmarks.search` and `history.search` search, by command name.
    private var searchable: [String: [Message]] = [:]

    // What it has seen.
    private var inbox: [Message] = []
    private var commandLog: [(name: String, args: Message)] = []
    private var chunks: [String: [Int: String]] = [:]
    private var connected = false

    init(browser: FakeBrowserDriver, as wireBrowser: String = "chrome", host: String? = "chrome") {
        self.browser = browser
        self.wireBrowser = wireBrowser
        self.hostBrowser = host
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: Settings a test changes

    var token: String? {
        get { locked { storedToken } }
        set { locked { storedToken = newValue } }
    }

    /// The extension's whole copy of the data, as a backup-file object.
    var document: Message? {
        get { locked { storedDocument } }
        set { locked { storedDocument = newValue } }
    }

    var profileHint: String? {
        get { locked { hint } }
        set { locked { hint = newValue } }
    }

    var version: Int {
        get { locked { protocolVersion } }
        set { locked { protocolVersion = newValue } }
    }

    /// How many UTF-16 units of JSON go in one message before it is split, as the extension counts them.
    var chunkSize: Int {
        get { locked { chunkUnits } }
        set { locked { chunkUnits = newValue } }
    }

    func setCapability(_ name: String, _ value: Bool) { locked { capabilityFlags[name] = value } }
    func setUnsupported(_ commands: Set<String>) { locked { unsupported = commands } }
    func setFailure(_ command: String, _ message: String?) { locked { failures[command] = message } }
    func setUnanswered(_ commands: Set<String>) { locked { unanswered = commands } }
    /// Windows of another profile, which this profile's extension never sees.
    func hide(_ window: WindowRef) { locked { _ = hiddenWindowIDs.insert(Self.number(window.id)) } }
    func setExtra(_ tab: TabRef, _ key: String, _ value: Any?) { locked { tabExtras[Self.number(tab.id), default: [:]][key] = value } }
    func setGroups(_ groups: [Message]) { locked { groupList = groups } }
    /// The browser's bookmarks or history, as `bookmarks.search` or `history.search` answers from.
    func setSearchable(_ command: String, _ items: [Message]) { locked { searchable[command] = items } }

    // MARK: What a test reads

    var isConnected: Bool { locked { connected } }
    var wasDeclined: Bool { locked { isDeclined } }
    var received: [Message] { locked { inbox } }
    var commands: [(name: String, args: Message)] { locked { commandLog } }
    func received(_ type: String) -> [Message] { received.filter { $0["type"] as? String == type } }
    func commands(named name: String) -> [Message] { commands.filter { $0.name == name }.map(\.args) }
    func clearLogs() {
        locked {
            inbox.removeAll()
            commandLog.removeAll()
        }
    }

    /// Waits until the app has sent `count` messages of a type.
    @discardableResult
    func waitFor(_ type: String, count: Int = 1, timeout: TimeInterval = 5) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if received(type).count >= count { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return received(type).count >= count
    }

    @discardableResult
    func waitForCommand(_ name: String, count: Int = 1, timeout: TimeInterval = 5) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if commands(named: name).count >= count { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return commands(named: name).count >= count
    }

    @discardableResult
    func waitUntilDisconnected(timeout: TimeInterval = 5) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !isConnected { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return !isConnected
    }

    // MARK: Connecting

    /// Connects as the native host does for this extension: the host's own line first, then `hello`.
    func connect(to path: String, sendingHello: Bool = true) throws {
        let client = try WireClient(path: path)
        let number: Int = locked {
            self.client = client
            connected = true
            connectionNumber += 1
            return connectionNumber
        }
        let thread = Thread { [weak self] in
            while let frame = client.receive() {
                self?.handle(frame, connection: number)
            }
            self?.locked {
                if self?.connectionNumber == number { self?.connected = false }
            }
        }
        thread.start()
        if let hostBrowser {
            send("host.hello", ["browser": hostBrowser, "origin": "chrome-extension://efcphpecpdebelncgmhnidioodogjocl/"], version: 1)
        }
        if sendingHello { sendHello() }
    }

    /// The extension is removed, or its browser quits: the socket closes.
    func disconnect() {
        let client: WireClient? = locked {
            let current = self.client
            self.client = nil
            connected = false
            connectionNumber += 1
            return current
        }
        client?.shutDown()
    }

    func sendHello() {
        let payload: Message = locked {
            ["extensionVersion": "1.0.0", "browser": wireBrowser, "capabilities": capabilityFlags,
             "token": storedToken ?? NSNull(), "profileHint": hint ?? NSNull()]
        }
        send("hello", payload)
    }

    // MARK: Sending

    func send(_ type: String, _ payload: Message = [:], id: String? = nil, replyTo: String? = nil, version: Int? = nil) {
        var envelope: Message = ["v": version ?? self.version, "type": type, "payload": payload]
        if let id { envelope["id"] = id }
        if let replyTo { envelope["replyTo"] = replyTo }
        guard let data = try? JSONSerialization.data(withJSONObject: envelope) else { return }
        let text = Array(String(decoding: data, as: UTF8.self).utf16)
        let limit = chunkSize
        guard text.count > limit else {
            sendBody(data)
            return
        }
        // Too long for one message: slices of the JSON text, cut wherever the limit falls, as
        // JavaScript's String.prototype.slice does (that is, by UTF-16 unit).
        let transfer = UUID().uuidString.lowercased()
        let count = (text.count + limit - 1) / limit
        for index in 0..<count {
            let slice = Array(text[(index * limit)..<min(text.count, (index + 1) * limit)])
            let body = "{\"v\":\(self.version),\"type\":\"data.chunk\",\"payload\":{\"transfer\":\"\(transfer)\",\"index\":\(index),"
                + "\"count\":\(count),\"data\":\(Self.javaScriptStringLiteral(slice))}}"
            sendBody(Data(body.utf8))
        }
    }

    func sendBody(_ body: Data) {
        locked { client }?.send(body)
    }

    func sendRaw(_ bytes: Data) {
        locked { client }?.sendRaw(bytes)
    }

    /// What `JSON.stringify` writes for a string: half of a surrogate pair on its own becomes a
    /// `\uXXXX` escape, everything else is written as it is.
    static func javaScriptStringLiteral(_ units: [UInt16]) -> String {
        var result = "\""
        var index = 0
        while index < units.count {
            let unit = units[index]
            switch unit {
            case 0x22: result += "\\\""
            case 0x5C: result += "\\\\"
            case 0x0A: result += "\\n"
            case 0x0D: result += "\\r"
            case 0x09: result += "\\t"
            case 0..<0x20: result += String(format: "\\u%04x", unit)
            case 0xD800...0xDBFF:
                if index + 1 < units.count, (0xDC00...0xDFFF).contains(units[index + 1]) {
                    result += String(decoding: [unit, units[index + 1]], as: UTF16.self)
                    index += 1
                } else {
                    result += String(format: "\\u%04x", unit)
                }
            case 0xDC00...0xDFFF: result += String(format: "\\u%04x", unit)
            default: result += String(decoding: [unit], as: UTF16.self)
            }
            index += 1
        }
        return result + "\""
    }

    /// The browser's tabs as this extension sees them, with what only it knows added.
    func sendSnapshot() {
        send("tabs.snapshot", snapshotPayload())
    }

    func snapshotPayload() -> Message {
        let state = browser.state
        let (hidden, extras, groups) = locked { (hiddenWindowIDs, tabExtras, groupList) }
        var windows: [Message] = []
        for window in state.windows where !hidden.contains(Self.number(window.ref.id)) {
            var tabs: [Message] = []
            for tab in window.tabs {
                var entry: Message = [
                    "id": Self.number(tab.ref.id), "index": tab.index, "title": tab.title, "url": tab.url, "active": tab.isActive,
                    "loading": tab.isLoading, "pinned": false, "audible": false, "muted": false, "groupId": -1, "splitWith": NSNull(),
                    "spaceId": NSNull(), "itemId": NSNull(), "boosted": false,
                ]
                for (key, value) in extras[Self.number(tab.ref.id)] ?? [:] { entry[key] = value }
                tabs.append(entry)
            }
            var entry: Message = [
                "id": Self.number(window.ref.id), "focused": window.isFrontmost, "type": window.kind == .normal ? "normal" : "popup",
                "state": window.isMinimized ? "minimized" : "normal", "tabs": tabs,
            ]
            if let frame = window.frame {
                entry["frame"] = ["x": frame.x, "y": frame.y, "width": frame.width, "height": frame.height]
            }
            windows.append(entry)
        }
        return ["windows": windows, "groups": groups]
    }

    func sendMedia(_ players: [Message]) {
        locked { playerList = players }
        send("media.state", ["players": players])
    }

    /// The extension's copy changed (or it has just paired): the app gets all of it.
    func sendDataChanged() {
        guard let document else { return }
        send("data.changed", ["document": document])
    }

    // MARK: Things the user does in the browser, which the extension reports within 50 ms

    @discardableResult
    func userOpensTab(in window: WindowRef, title: String, url: String, activate: Bool = true) -> TabRef? {
        let ref = browser.simOpenTab(in: window, title: title, url: url, activate: activate)
        sendSnapshot()
        return ref
    }

    func userClosesTab(_ tab: TabRef) {
        browser.simCloseTab(tab)
        sendSnapshot()
    }

    func userActivatesTab(_ tab: TabRef) {
        browser.simActivateTab(tab)
        sendSnapshot()
    }

    func userNavigates(_ tab: TabRef, title: String, url: String) {
        browser.simNavigate(tab, title: title, url: url)
        sendSnapshot()
    }

    // MARK: Receiving

    static func number(_ id: String) -> Int {
        Int(id.drop { !$0.isNumber }) ?? -1
    }

    private func tab(_ number: Int) -> TabRef? {
        browser.state.allTabs.first { Self.number($0.ref.id) == number }?.ref
    }

    private func window(_ number: Int) -> WindowRef? {
        browser.state.windows.first { Self.number($0.ref.id) == number }?.ref
    }

    private func handle(_ frame: Data, connection: Int) {
        guard locked({ connectionNumber == connection }),
              let message = (try? JSONSerialization.jsonObject(with: frame)) as? Message, let type = message["type"] as? String else { return }
        let payload = message["payload"] as? Message ?? [:]
        if type == "data.chunk" {
            guard let transfer = payload["transfer"] as? String, let index = payload["index"] as? Int, let count = payload["count"] as? Int,
                  let data = payload["data"] as? String else { return }
            let whole: String? = locked {
                inbox.append(message)
                chunks[transfer, default: [:]][index] = data
                guard let slices = chunks[transfer], slices.count == count else { return nil }
                chunks[transfer] = nil
                return (0..<count).map { slices[$0] ?? "" }.joined()
            }
            if let whole { handle(Data(whole.utf8), connection: connection) }
            return
        }
        locked {
            // Stored in the same step as it is logged, so whoever waited for the message sees its effect.
            if type == "data.replace", let document = payload["document"] as? Message { storedDocument = document }
            inbox.append(message)
        }
        switch type {
        case "welcome":
            if payload["paired"] as? Bool == true { sendDataChanged() }
        case "pair.confirmed":
            locked {
                storedToken = payload["token"] as? String
                isDeclined = false
            }
            sendDataChanged()
        case "pair.declined":
            locked {
                isDeclined = true
                storedToken = nil
            }
        case "snapshot.request":
            sendSnapshot()
        case "ping":
            send("pong")
        case "command":
            guard let id = message["id"] as? String, let name = payload["name"] as? String else { return }
            let args = payload["args"] as? Message ?? [:]
            let (isUnsupported, failure, isUnanswered): (Bool, String?, Bool) = locked {
                commandLog.append((name, args))
                return (unsupported.contains(name), failures[name], unanswered.contains(name))
            }
            if isUnanswered { return }
            if isUnsupported {
                send("result", ["ok": false, "error": "unsupported"], replyTo: id)
            } else if let failure {
                send("result", ["ok": false, "error": failure], replyTo: id)
            } else {
                switch carryOut(name, args) {
                case .success(let data): send("result", ["ok": true, "data": data], replyTo: id)
                case .failure(let error): send("result", ["ok": false, "error": error.message], replyTo: id)
                }
                sendSnapshot()
            }
        default:
            break
        }
    }

    struct CommandError: Error {
        var message: String
    }

    private func carryOut(_ name: String, _ args: Message) -> Result<Message, CommandError> {
        switch name {
        case "tabs.open":
            guard let url = args["url"] as? String else { return .failure(CommandError(message: "Missing url.")) }
            let title = URL(string: url)?.host ?? url
            let state = browser.state
            var target: WindowRef?
            if args["newWindow"] as? Bool != true {
                if let id = args["windowId"] as? Int {
                    guard let named = window(id) else { return .failure(CommandError(message: "No window with id: \(id).")) }
                    target = named
                } else {
                    target = (state.windows.first { $0.isFrontmost && $0.kind == .normal } ?? state.windows.first { $0.kind == .normal })?.ref
                }
            }
            let opened: TabRef?
            if let target {
                opened = browser.simOpenTab(in: target, title: title, url: url, activate: args["active"] as? Bool ?? true)
            } else {
                opened = browser.simOpenWindow(tabs: [(title, url)]).tabs.first?.ref
            }
            guard let opened else { return .failure(CommandError(message: "The tab could not be opened.")) }
            locked {
                var extra: Message = [:]
                if let space = args["spaceId"] as? String { extra["spaceId"] = space }
                if let item = args["itemId"] as? String { extra["itemId"] = item }
                if !extra.isEmpty { tabExtras[Self.number(opened.id)] = extra }
            }
            return .success(["tabId": Self.number(opened.id), "windowId": Self.number(opened.windowID)])
        case "tabs.focus":
            guard let id = args["tabId"] as? Int, let ref = tab(id) else {
                return .failure(CommandError(message: "No tab with id: \(args["tabId"] ?? "?")."))
            }
            browser.simActivateTab(ref)
            return .success([:])
        case "tabs.close":
            for id in args["tabIds"] as? [Int] ?? [] {
                guard let ref = tab(id) else { return .failure(CommandError(message: "No tab with id: \(id).")) }
                browser.simCloseTab(ref)
            }
            return .success([:])
        case "tabs.navigate":
            guard let id = args["tabId"] as? Int, let ref = tab(id), let url = args["url"] as? String else {
                return .failure(CommandError(message: "No tab with id: \(args["tabId"] ?? "?")."))
            }
            browser.simNavigate(ref, title: URL(string: url)?.host ?? url, url: url)
            return .success([:])
        case "tabs.move":
            guard let id = args["tabId"] as? Int, tab(id) != nil else {
                return .failure(CommandError(message: "No tab with id: \(args["tabId"] ?? "?")."))
            }
            locked { tabExtras[id, default: [:]]["spaceId"] = args["spaceId"] as? String }
            return .success([:])
        case "split.create":
            guard let id = args["tabId"] as? Int, let other = args["withTabId"] as? Int else { return .failure(CommandError(message: "Missing tab.")) }
            locked {
                tabExtras[id, default: [:]]["splitWith"] = other
                tabExtras[other, default: [:]]["splitWith"] = id
            }
            return .success([:])
        case "split.remove":
            guard let id = args["tabId"] as? Int else { return .failure(CommandError(message: "Missing tab.")) }
            locked {
                if let other = tabExtras[id]?["splitWith"] as? Int { tabExtras[other]?["splitWith"] = nil }
                tabExtras[id]?["splitWith"] = nil
            }
            return .success([:])
        case "media.control":
            guard let id = args["tabId"] as? Int, let action = args["action"] as? String else { return .failure(CommandError(message: "Missing tab.")) }
            let players: [Message] = locked {
                playerList = playerList.map { player in
                    guard player["tabId"] as? Int == id else { return player }
                    var next = player
                    switch action {
                    case "play": next["playing"] = true
                    case "pause": next["playing"] = false
                    case "toggle": next["playing"] = !(player["playing"] as? Bool ?? false)
                    case "mute": next["muted"] = true
                    case "unmute": next["muted"] = false
                    case "pictureInPicture": next["inPictureInPicture"] = !(player["inPictureInPicture"] as? Bool ?? false)
                    default: break
                    }
                    return next
                }
                return playerList
            }
            send("media.state", ["players": players])
            return .success([:])
        case "bookmarks.search", "history.search":
            // Every word of the query in the title or the address, ignoring case, as the browser's own search does.
            let words = ((args["query"] as? String) ?? "").lowercased().split(separator: " ")
            let limit = args["limit"] as? Int ?? 20
            let items = (locked { searchable[name] } ?? []).filter { item in
                let text = ((item["title"] as? String ?? "") + " " + (item["url"] as? String ?? "")).lowercased()
                return words.allSatisfy { text.contains($0) }
            }
            return .success(["items": Array(items.prefix(limit))])
        default:
            // windows.focus, windows.setFrame, spaces.activate, peek.open, split.swap, boosts.*: noted, nothing to simulate.
            return .success([:])
        }
    }
}

extension Dictionary where Key == String, Value == Any {
    /// The object under a key, for reading messages in tests.
    func object(_ key: String) -> [String: Any] { self[key] as? [String: Any] ?? [:] }
    func list(_ key: String) -> [[String: Any]] { self[key] as? [[String: Any]] ?? [] }
}

/// A backup-file object (as it travels in `data.changed` and `data.replace`) from a document.
func wireDocument(_ document: LifeboatDocument, now: Date) throws -> [String: Any] {
    let data = BackupExporter.data(from: document, archive: nil, now: now, appVersion: "1.0.0")
    return try unwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

/// The document a backup-file object holds.
func document(fromWire object: [String: Any]) throws -> LifeboatDocument {
    let data = try JSONSerialization.data(withJSONObject: object)
    return try BackupCodec().decode(data)
}

/// Polls until a condition that has to wait for something itself holds.
@MainActor
func eventuallyAsync(timeout: TimeInterval = 5, _ condition: @MainActor () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}
