import BrowserDriverKit
import Foundation

// The messages of shared/schema/pairing-protocol.md, version 1, and how they travel:
// a 32-bit little-endian length, then that many bytes of UTF-8 JSON.

public enum PairingProtocol {
    public static let version = 1
    public static let hostName = "com.lifeboat.host"
    public static let socketFileName = "pairing.sock"
    /// Senders keep every message under this many bytes and split anything larger.
    public static let chunkThreshold = 900_000
    /// The largest frame a reader accepts (64 MiB, the browser's own limit from the extension).
    public static let maximumFrameLength = 64 * 1024 * 1024
    /// How often the app pings a paired extension, which also keeps its service worker alive.
    public static let pingInterval: TimeInterval = 20

    /// The id of the published extension, the same for every Chromium-family browser.
    public static let extensionIDs = ["efcphpecpdebelncgmhnidioodogjocl"]

    /// `~/Library/Application Support/Lifeboat/pairing.sock`.
    public static var defaultSocketPath: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Lifeboat", isDirectory: true).appendingPathComponent(socketFileName).path
    }
}

/// The names of the messages.
public enum PairingMessageType {
    // Host
    public static let hostHello = "host.hello"
    public static let hostAppNotRunning = "host.appNotRunning"
    // Extension to app
    public static let hello = "hello"
    public static let tabsSnapshot = "tabs.snapshot"
    public static let mediaState = "media.state"
    public static let dataChanged = "data.changed"
    public static let archiveAdded = "archive.added"
    public static let linkRouted = "link.routed"
    public static let result = "result"
    public static let pong = "pong"
    // App to extension
    public static let welcome = "welcome"
    public static let pairConfirmed = "pair.confirmed"
    public static let pairDeclined = "pair.declined"
    public static let dataReplace = "data.replace"
    public static let command = "command"
    public static let snapshotRequest = "snapshot.request"
    public static let ping = "ping"
    // Both ways
    public static let dataChunk = "data.chunk"
}

/// The commands the app sends a paired extension.
public enum PairingCommand {
    public static let tabsOpen = "tabs.open"
    public static let tabsFocus = "tabs.focus"
    public static let tabsClose = "tabs.close"
    public static let tabsNavigate = "tabs.navigate"
    public static let tabsMove = "tabs.move"
    public static let windowsFocus = "windows.focus"
    public static let windowsSetFrame = "windows.setFrame"
    public static let spacesActivate = "spaces.activate"
    public static let mediaControl = "media.control"
    public static let peekOpen = "peek.open"
    public static let splitCreate = "split.create"
    public static let splitRemove = "split.remove"
    public static let splitSwap = "split.swap"
    public static let boostsSetEnabled = "boosts.setEnabled"
    public static let boostsSetAllEnabled = "boosts.setAllEnabled"
    public static let bookmarksSearch = "bookmarks.search"
    public static let historySearch = "history.search"

    /// Commands an extension answers `unsupported` only for now: the user has not turned the
    /// source on there yet. They are asked again, where every other `unsupported` is remembered.
    static let askedAgain: Set<String> = [bookmarksSearch, historySearch]
}

/// The error strings of a `result` that a receiver may rely on (pairing protocol, "Loose ends, decided").
public enum PairingErrorCode {
    /// The browser cannot carry the command out.
    public static let unsupported = "unsupported"
    /// The message type or the command is not one this side knows.
    public static let unknown = "unknown"
    /// The message is from a newer protocol.
    public static let version = "version"
    /// The tab, window, Space or Boost named does not exist.
    public static let notFound = "notFound"
    /// The browser or the user refused.
    public static let denied = "denied"
    /// Anything else. A human-readable `detail` may accompany it.
    public static let failed = "failed"
}

/// One message: `{ "v": 1, "type": "...", "id": "...", "replyTo": "...", "payload": {} }`.
public struct PairingEnvelope: Equatable, Sendable {
    public var version: Int
    public var type: String
    /// Set on a message that expects a `result`.
    public var id: String?
    /// Set on a `result`: the id of the message it answers.
    public var replyTo: String?
    public var payload: JSONObject

    public init(type: String, id: String? = nil, replyTo: String? = nil, payload: JSONObject = [:],
                version: Int = PairingProtocol.version) {
        self.version = version
        self.type = type
        self.id = id
        self.replyTo = replyTo
        self.payload = payload
    }

    public var json: JSONObject {
        var object: JSONObject = ["v": .int(Int64(version)), "type": .string(type)]
        if let id { object["id"] = .string(id) }
        if let replyTo { object["replyTo"] = .string(replyTo) }
        if !payload.isEmpty || Self.alwaysCarriesPayload(type) { object["payload"] = .object(payload) }
        return object
    }

    private static func alwaysCarriesPayload(_ type: String) -> Bool {
        type != PairingMessageType.hostAppNotRunning
    }

    /// The message as compact UTF-8 JSON.
    public func encoded() -> Data {
        JSONValue.object(json).serialized(pretty: false)
    }

    /// Reads a message. Nil when the bytes are not a JSON object with a `type`. A missing `v` is read as 1.
    public init?(data: Data) {
        guard let value = try? JSONValue.parse(data), let object = value.objectValue else { return nil }
        self.init(json: object)
    }

    public init?(json object: JSONObject) {
        guard let type = object["type"]?.stringValue else { return nil }
        self.type = type
        version = object["v"]?.integerValue.map { Int($0) } ?? 1
        id = object["id"]?.stringValue
        replyTo = object["replyTo"]?.stringValue
        payload = object["payload"]?.objectValue ?? [:]
    }
}

// MARK: - Framing

/// Length-prefixed frames: a 32-bit little-endian byte count, then the bytes.
public enum PairingFraming {
    public static func frame(_ body: Data) -> Data {
        var length = UInt32(body.count).littleEndian
        var data = Data(bytes: &length, count: 4)
        data.append(body)
        return data
    }
}

public enum PairingFramingError: Error, Equatable, Sendable {
    /// A frame claimed to be longer than any reader accepts. The stream cannot be trusted after that.
    case frameTooLong(Int)
}

/// Turns the bytes read from a socket back into frames, however the reads happened to split them.
public struct PairingFrameDecoder: Sendable {
    private var buffer = Data()
    private let maximumLength: Int

    public init(maximumLength: Int = PairingProtocol.maximumFrameLength) {
        self.maximumLength = maximumLength
    }

    /// Adds bytes and returns every frame that is now complete, in order.
    public mutating func append(_ bytes: Data) throws(PairingFramingError) -> [Data] {
        buffer.append(bytes)
        var frames: [Data] = []
        var offset = buffer.startIndex
        while buffer.endIndex - offset >= 4 {
            let length = Int(buffer[offset]) | Int(buffer[offset + 1]) << 8 | Int(buffer[offset + 2]) << 16
                | Int(buffer[offset + 3]) << 24
            guard length <= maximumLength else { throw PairingFramingError.frameTooLong(length) }
            guard buffer.endIndex - offset - 4 >= length else { break }
            let start = offset + 4
            frames.append(Data(buffer[start..<(start + length)]))
            offset = start + length
        }
        if offset != buffer.startIndex { buffer = Data(buffer[offset...]) }
        return frames
    }

    /// Bytes of a frame that has not arrived whole yet.
    public var pendingByteCount: Int { buffer.count }
}

// MARK: - Chunking

/// Splits a message whose JSON is over the limit into `data.chunk` messages, and puts such
/// messages back together.
public enum PairingChunking {
    /// The frames' bodies to send for one message: the message itself when it is small enough,
    /// otherwise `data.chunk` messages that each stay under the limit.
    public static func bodies(for envelope: PairingEnvelope, threshold: Int = PairingProtocol.chunkThreshold,
                              transfer: String = LifeboatID.make()) -> [Data] {
        let whole = envelope.encoded()
        guard whole.count > threshold else { return [whole] }
        // Each slice is cut at a character boundary and sized by what it costs once it is quoted
        // inside the chunk message: a quote or a backslash costs two bytes there.
        let room = max(64, threshold - 256)
        var slices: [String] = []
        var current = String.UnicodeScalarView()
        var cost = 0
        for scalar in String(decoding: whole, as: UTF8.self).unicodeScalars {
            let size: Int
            switch scalar.value {
            case 0x22, 0x5C: size = 2
            case 0..<0x20: size = 6
            case 0x20..<0x80: size = 1
            case 0x80..<0x800: size = 2
            case 0x800..<0x10000: size = 3
            default: size = 4
            }
            if cost + size > room, !current.isEmpty {
                slices.append(String(current))
                current = String.UnicodeScalarView()
                cost = 0
            }
            current.append(scalar)
            cost += size
        }
        if !current.isEmpty { slices.append(String(current)) }
        return slices.enumerated().map { index, slice in
            PairingEnvelope(type: PairingMessageType.dataChunk, payload: [
                "transfer": .string(transfer), "index": .int(Int64(index)), "count": .int(Int64(slices.count)),
                "data": .string(slice),
            ]).encoded()
        }
    }
}

/// Collects the slices of chunked messages. One assembler per connection. It never holds more
/// than `maximumTransfers` unfinished transfers (a new one pushes out the oldest, as on Windows),
/// nor more than `maximumSize` UTF-16 units across all of them, so a client that keeps starting
/// transfers it never finishes cannot make the app hold more than one message's worth of memory.
public struct PairingChunkAssembler: Sendable {
    private struct Transfer: Sendable {
        var count: Int
        var slices: [Int: [UInt16]] = [:]
        var size = 0
    }

    private var transfers: [String: Transfer] = [:]
    /// Unfinished transfers, oldest first.
    private var order: [String] = []
    private let maximumSize: Int
    private let maximumTransfers: Int

    public init(maximumSize: Int = PairingProtocol.maximumFrameLength, maximumTransfers: Int = 4) {
        self.maximumSize = maximumSize
        self.maximumTransfers = max(1, maximumTransfers)
    }

    /// UTF-16 units held across every unfinished transfer.
    public var bufferedUnits: Int { transfers.values.reduce(0) { $0 + $1.size } }

    private mutating func drop(_ id: String) {
        transfers[id] = nil
        order.removeAll { $0 == id }
    }

    /// Takes the raw bytes of one `data.chunk` frame. Returns the original message's bytes once
    /// every slice has arrived, nil until then. A slice may end in the middle of a character pair
    /// (a sender that cuts by UTF-16 unit), so slices are joined as UTF-16 before decoding.
    public mutating func add(frame: Data) -> Data? {
        guard let chunk = LenientChunkReader.read(frame) else { return nil }
        guard chunk.count > 0, chunk.index >= 0, chunk.index < chunk.count else { return nil }
        if transfers[chunk.transfer] == nil {
            // A new transfer: the oldest unfinished one makes room for it.
            while order.count >= maximumTransfers, let oldest = order.first { drop(oldest) }
            transfers[chunk.transfer] = Transfer(count: chunk.count)
            order.append(chunk.transfer)
        }
        guard var transfer = transfers[chunk.transfer], transfer.count == chunk.count else {
            drop(chunk.transfer)
            return nil
        }
        if transfer.slices[chunk.index] == nil {
            transfer.size += chunk.data.count
            transfer.slices[chunk.index] = chunk.data
        }
        guard transfer.size <= maximumSize else {
            drop(chunk.transfer)
            return nil
        }
        // Across all transfers too: the oldest others go first, then this one if it alone is too big.
        transfers[chunk.transfer] = transfer
        while bufferedUnits > maximumSize, let oldest = order.first(where: { $0 != chunk.transfer }) { drop(oldest) }
        guard transfer.slices.count == transfer.count else { return nil }
        drop(chunk.transfer)
        var units: [UInt16] = []
        units.reserveCapacity(transfer.size)
        for index in 0..<transfer.count { units.append(contentsOf: transfer.slices[index] ?? []) }
        return Data(String(decoding: units, as: UTF16.self).utf8)
    }

    /// Transfers that have begun and not finished.
    public var openTransferCount: Int { transfers.count }
}

/// Reads the four fields of a `data.chunk` message straight from its bytes, keeping `data` as
/// UTF-16 units. A general JSON reader refuses half of a surrogate pair at the end of a string;
/// this one keeps it, because the other half is at the start of the next slice.
enum LenientChunkReader {
    struct Chunk {
        var transfer: String
        var index: Int
        var count: Int
        var data: [UInt16]
    }

    static func read(_ frame: Data) -> Chunk? {
        var scanner = Scanner(bytes: [UInt8](frame))
        guard let root = scanner.value(), case .object(let object) = root, scanner.atEnd,
              case .string(let type)? = object["type"], String(decoding: type, as: UTF16.self) == PairingMessageType.dataChunk,
              case .object(let payload)? = object["payload"],
              case .string(let transfer)? = payload["transfer"], case .number(let index)? = payload["index"],
              case .number(let count)? = payload["count"], case .string(let data)? = payload["data"],
              index.isFinite, count.isFinite, abs(index) < 1e9, abs(count) < 1e9 else { return nil }
        return Chunk(transfer: String(decoding: transfer, as: UTF16.self), index: Int(index), count: Int(count), data: data)
    }

    /// True when the bytes are a JSON object whose `type` is `data.chunk`, without reading it all.
    static func looksLikeChunk(_ frame: Data) -> Bool {
        // The type name appears near the start of a chunk message whichever order the keys are in,
        // except when `data` comes first; the full read settles those.
        frame.prefix(4096).range(of: Data("\"data.chunk\"".utf8)) != nil
            || frame.suffix(4096).range(of: Data("\"data.chunk\"".utf8)) != nil
    }

    private indirect enum Value {
        case object([String: Value])
        case array([Value])
        case string([UInt16])
        case number(Double)
        case literal
    }

    private struct Scanner {
        let bytes: [UInt8]
        var position = 0
        var depth = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        var atEnd: Bool {
            mutating get {
                skipSpace()
                return position == bytes.count
            }
        }

        mutating func skipSpace() {
            while position < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[position]) { position += 1 }
        }

        mutating func value() -> Value? {
            skipSpace()
            guard position < bytes.count, depth < 64 else { return nil }
            switch bytes[position] {
            case UInt8(ascii: "{"):
                position += 1
                depth += 1
                defer { depth -= 1 }
                var object: [String: Value] = [:]
                skipSpace()
                if position < bytes.count, bytes[position] == UInt8(ascii: "}") {
                    position += 1
                    return .object(object)
                }
                while true {
                    skipSpace()
                    guard let key = string() else { return nil }
                    skipSpace()
                    guard position < bytes.count, bytes[position] == UInt8(ascii: ":") else { return nil }
                    position += 1
                    guard let inner = value() else { return nil }
                    object[String(decoding: key, as: UTF16.self)] = inner
                    skipSpace()
                    guard position < bytes.count else { return nil }
                    if bytes[position] == UInt8(ascii: ",") {
                        position += 1
                    } else if bytes[position] == UInt8(ascii: "}") {
                        position += 1
                        return .object(object)
                    } else {
                        return nil
                    }
                }
            case UInt8(ascii: "["):
                position += 1
                depth += 1
                defer { depth -= 1 }
                var array: [Value] = []
                skipSpace()
                if position < bytes.count, bytes[position] == UInt8(ascii: "]") {
                    position += 1
                    return .array(array)
                }
                while true {
                    guard let inner = value() else { return nil }
                    array.append(inner)
                    skipSpace()
                    guard position < bytes.count else { return nil }
                    if bytes[position] == UInt8(ascii: ",") {
                        position += 1
                    } else if bytes[position] == UInt8(ascii: "]") {
                        position += 1
                        return .array(array)
                    } else {
                        return nil
                    }
                }
            case UInt8(ascii: "\""):
                return string().map(Value.string)
            case UInt8(ascii: "t"): return literal("true")
            case UInt8(ascii: "f"): return literal("false")
            case UInt8(ascii: "n"): return literal("null")
            default:
                let start = position
                while position < bytes.count, "+-0123456789.eE".utf8.contains(bytes[position]) { position += 1 }
                guard position > start, let number = Double(String(decoding: bytes[start..<position], as: UTF8.self)) else { return nil }
                return .number(number)
            }
        }

        mutating func literal(_ word: String) -> Value? {
            let wanted = Array(word.utf8)
            guard position + wanted.count <= bytes.count, Array(bytes[position..<(position + wanted.count)]) == wanted else { return nil }
            position += wanted.count
            return .literal
        }

        mutating func string() -> [UInt16]? {
            guard position < bytes.count, bytes[position] == UInt8(ascii: "\"") else { return nil }
            position += 1
            var units: [UInt16] = []
            var run = position
            func flush(_ scanner: Scanner, upTo end: Int, into units: inout [UInt16]) {
                if end > run { units.append(contentsOf: String(decoding: scanner.bytes[run..<end], as: UTF8.self).utf16) }
            }
            while position < bytes.count {
                let byte = bytes[position]
                if byte == UInt8(ascii: "\"") {
                    flush(self, upTo: position, into: &units)
                    position += 1
                    return units
                }
                if byte == UInt8(ascii: "\\") {
                    flush(self, upTo: position, into: &units)
                    guard position + 1 < bytes.count else { return nil }
                    let escape = bytes[position + 1]
                    position += 2
                    switch escape {
                    case UInt8(ascii: "\""): units.append(0x22)
                    case UInt8(ascii: "\\"): units.append(0x5C)
                    case UInt8(ascii: "/"): units.append(0x2F)
                    case UInt8(ascii: "b"): units.append(0x08)
                    case UInt8(ascii: "f"): units.append(0x0C)
                    case UInt8(ascii: "n"): units.append(0x0A)
                    case UInt8(ascii: "r"): units.append(0x0D)
                    case UInt8(ascii: "t"): units.append(0x09)
                    case UInt8(ascii: "u"):
                        guard position + 4 <= bytes.count,
                              let unit = UInt16(String(decoding: bytes[position..<(position + 4)], as: UTF8.self), radix: 16)
                        else { return nil }
                        units.append(unit)
                        position += 4
                    default: return nil
                    }
                    run = position
                } else {
                    position += 1
                }
            }
            return nil
        }
    }
}

// MARK: - Wire records

/// What the extension says it can do in its browser (`hello.capabilities`).
public struct ExtensionCapabilities: Equatable, Sendable {
    public var sidePanel: Bool
    public var tabGroups: Bool
    public var splitView: Bool
    public var userScripts: Bool
    public var tabsMove: Bool

    public init(sidePanel: Bool = false, tabGroups: Bool = false, splitView: Bool = false, userScripts: Bool = false,
                tabsMove: Bool = false) {
        self.sidePanel = sidePanel
        self.tabGroups = tabGroups
        self.splitView = splitView
        self.userScripts = userScripts
        self.tabsMove = tabsMove
    }

    public init(json: JSONObject) {
        self.init(sidePanel: json["sidePanel"]?.boolValue ?? false, tabGroups: json["tabGroups"]?.boolValue ?? false,
                  splitView: json["splitView"]?.boolValue ?? false, userScripts: json["userScripts"]?.boolValue ?? false,
                  tabsMove: json["tabsMove"]?.boolValue ?? false)
    }

    public var json: JSONObject {
        ["sidePanel": .bool(sidePanel), "tabGroups": .bool(tabGroups), "splitView": .bool(splitView),
         "userScripts": .bool(userScripts), "tabsMove": .bool(tabsMove)]
    }
}

/// The payload of `hello`.
public struct ExtensionHello: Equatable, Sendable {
    public var extensionVersion: String
    public var browser: BrowserID
    public var capabilities: ExtensionCapabilities
    public var token: String?
    public var profileHint: String?

    public init(extensionVersion: String, browser: BrowserID, capabilities: ExtensionCapabilities, token: String?,
                profileHint: String?) {
        self.extensionVersion = extensionVersion
        self.browser = browser
        self.capabilities = capabilities
        self.token = token
        self.profileHint = profileHint
    }

    public init?(json: JSONObject) {
        guard let browser = json["browser"]?.stringValue, !browser.isEmpty else { return nil }
        self.init(extensionVersion: json["extensionVersion"]?.stringValue ?? "", browser: BrowserID(browser),
                  capabilities: ExtensionCapabilities(json: json["capabilities"]?.objectValue ?? [:]),
                  token: json["token"]?.stringValue, profileHint: json["profileHint"]?.stringValue)
    }

    public var json: JSONObject {
        ["extensionVersion": .string(extensionVersion), "browser": .string(browser.rawValue),
         "capabilities": .object(capabilities.json), "token": token.map(JSONValue.string) ?? .null,
         "profileHint": profileHint.map(JSONValue.string) ?? .null]
    }
}

/// A tab as the extension reports it.
public struct WireTab: Equatable, Sendable {
    public var id: Int
    public var index: Int
    public var title: String
    public var url: String
    public var active: Bool
    public var loading: Bool
    public var pinned: Bool
    public var audible: Bool
    public var muted: Bool
    /// -1 when the tab is in no group.
    public var groupId: Int
    public var splitWith: Int?
    public var spaceId: SpaceID?
    public var itemId: ItemID?
    public var boosted: Bool
    public var lastViewed: Date?

    public init(id: Int, index: Int, title: String, url: String, active: Bool, loading: Bool = false, pinned: Bool = false,
                audible: Bool = false, muted: Bool = false, groupId: Int = -1, splitWith: Int? = nil,
                spaceId: SpaceID? = nil, itemId: ItemID? = nil, boosted: Bool = false, lastViewed: Date? = nil) {
        self.id = id
        self.index = index
        self.title = title
        self.url = url
        self.active = active
        self.loading = loading
        self.pinned = pinned
        self.audible = audible
        self.muted = muted
        self.groupId = groupId
        self.splitWith = splitWith
        self.spaceId = spaceId
        self.itemId = itemId
        self.boosted = boosted
        self.lastViewed = lastViewed
    }

    public init?(json: JSONObject) {
        guard let id = json["id"]?.integerValue else { return nil }
        self.init(id: Int(id), index: json["index"]?.integerValue.map { Int($0) } ?? 0,
                  title: json["title"]?.stringValue ?? "", url: json["url"]?.stringValue ?? "",
                  active: json["active"]?.boolValue ?? false, loading: json["loading"]?.boolValue ?? false,
                  pinned: json["pinned"]?.boolValue ?? false, audible: json["audible"]?.boolValue ?? false,
                  muted: json["muted"]?.boolValue ?? false, groupId: json["groupId"]?.integerValue.map { Int($0) } ?? -1,
                  splitWith: json["splitWith"]?.integerValue.map { Int($0) }, spaceId: json["spaceId"]?.stringValue,
                  itemId: json["itemId"]?.stringValue, boosted: json["boosted"]?.boolValue ?? false,
                  lastViewed: json["lastViewed"]?.stringValue.flatMap(LifeboatTime.parse))
    }

    public var json: JSONObject {
        ["id": .int(Int64(id)), "index": .int(Int64(index)), "title": .string(title), "url": .string(url),
         "active": .bool(active), "loading": .bool(loading), "pinned": .bool(pinned), "audible": .bool(audible),
         "muted": .bool(muted), "groupId": .int(Int64(groupId)),
         "splitWith": splitWith.map { .int(Int64($0)) } ?? .null, "spaceId": spaceId.map(JSONValue.string) ?? .null,
         "itemId": itemId.map(JSONValue.string) ?? .null, "boosted": .bool(boosted),
         "lastViewed": lastViewed.map { .string(LifeboatTime.format($0)) } ?? .null]
    }
}

/// A window as the extension reports it. Incognito and private windows are never sent.
public struct WireWindow: Equatable, Sendable {
    public var id: Int
    public var focused: Bool
    /// `normal`, `popup` or `app`.
    public var type: String
    /// `normal`, `minimized`, `maximized` or `fullscreen`.
    public var state: String
    public var frame: WindowFrame?
    public var tabs: [WireTab]

    public init(id: Int, focused: Bool = false, type: String = "normal", state: String = "normal",
                frame: WindowFrame? = nil, tabs: [WireTab]) {
        self.id = id
        self.focused = focused
        self.type = type
        self.state = state
        self.frame = frame
        self.tabs = tabs
    }

    public init?(json: JSONObject) {
        guard let id = json["id"]?.integerValue else { return nil }
        var frame: WindowFrame?
        if let object = json["frame"]?.objectValue, let x = object["x"]?.numberValue, let y = object["y"]?.numberValue,
           let width = object["width"]?.numberValue, let height = object["height"]?.numberValue {
            frame = WindowFrame(x: x, y: y, width: width, height: height)
        }
        self.init(id: Int(id), focused: json["focused"]?.boolValue ?? false, type: json["type"]?.stringValue ?? "normal",
                  state: json["state"]?.stringValue ?? "normal", frame: frame,
                  tabs: (json["tabs"]?.arrayValue ?? []).compactMap { $0.objectValue.flatMap(WireTab.init(json:)) })
    }

    public var json: JSONObject {
        var object: JSONObject = ["id": .int(Int64(id)), "focused": .bool(focused), "type": .string(type),
                                  "state": .string(state), "tabs": .array(tabs.map { .object($0.json) })]
        if let frame { object["frame"] = .object(Self.json(frame)) }
        return object
    }

    public static func json(_ frame: WindowFrame) -> JSONObject {
        ["x": .double(frame.x), "y": .double(frame.y), "width": .double(frame.width), "height": .double(frame.height)]
    }
}

/// A tab group as the extension reports it.
public struct WireGroup: Equatable, Sendable {
    public var id: Int
    public var windowId: Int
    public var title: String
    public var color: String
    public var collapsed: Bool
    public var spaceId: SpaceID?

    public init(id: Int, windowId: Int, title: String, color: String, collapsed: Bool = false, spaceId: SpaceID? = nil) {
        self.id = id
        self.windowId = windowId
        self.title = title
        self.color = color
        self.collapsed = collapsed
        self.spaceId = spaceId
    }

    public init?(json: JSONObject) {
        guard let id = json["id"]?.integerValue, let windowId = json["windowId"]?.integerValue else { return nil }
        self.init(id: Int(id), windowId: Int(windowId), title: json["title"]?.stringValue ?? "",
                  color: json["color"]?.stringValue ?? "grey", collapsed: json["collapsed"]?.boolValue ?? false,
                  spaceId: json["spaceId"]?.stringValue)
    }

    public var json: JSONObject {
        ["id": .int(Int64(id)), "windowId": .int(Int64(windowId)), "title": .string(title), "color": .string(color),
         "collapsed": .bool(collapsed), "spaceId": spaceId.map(JSONValue.string) ?? .null]
    }
}

/// Something playing in a tab, as the extension reports it.
public struct WirePlayer: Equatable, Sendable {
    public var tabId: Int
    public var title: String
    public var artist: String?
    public var playing: Bool
    public var muted: Bool
    public var hasNext: Bool
    public var hasPrevious: Bool
    public var canPictureInPicture: Bool
    public var inPictureInPicture: Bool

    public init(tabId: Int, title: String, artist: String? = nil, playing: Bool, muted: Bool = false, hasNext: Bool = false,
                hasPrevious: Bool = false, canPictureInPicture: Bool = false, inPictureInPicture: Bool = false) {
        self.tabId = tabId
        self.title = title
        self.artist = artist
        self.playing = playing
        self.muted = muted
        self.hasNext = hasNext
        self.hasPrevious = hasPrevious
        self.canPictureInPicture = canPictureInPicture
        self.inPictureInPicture = inPictureInPicture
    }

    public init?(json: JSONObject) {
        guard let tabId = json["tabId"]?.integerValue else { return nil }
        self.init(tabId: Int(tabId), title: json["title"]?.stringValue ?? "", artist: json["artist"]?.stringValue,
                  playing: json["playing"]?.boolValue ?? false, muted: json["muted"]?.boolValue ?? false,
                  hasNext: json["hasNext"]?.boolValue ?? false, hasPrevious: json["hasPrevious"]?.boolValue ?? false,
                  canPictureInPicture: json["canPictureInPicture"]?.boolValue ?? false,
                  inPictureInPicture: json["inPictureInPicture"]?.boolValue ?? false)
    }

    public var json: JSONObject {
        ["tabId": .int(Int64(tabId)), "title": .string(title), "artist": artist.map(JSONValue.string) ?? .null,
         "playing": .bool(playing), "muted": .bool(muted), "hasNext": .bool(hasNext), "hasPrevious": .bool(hasPrevious),
         "canPictureInPicture": .bool(canPictureInPicture), "inPictureInPicture": .bool(inPictureInPicture)]
    }
}

/// The payload of `tabs.snapshot`.
public struct WireSnapshot: Equatable, Sendable {
    public var windows: [WireWindow]
    public var groups: [WireGroup]

    public init(windows: [WireWindow], groups: [WireGroup] = []) {
        self.windows = windows
        self.groups = groups
    }

    /// Nil unless `windows` is a list in which every entry is a window. A snapshot is the whole
    /// truth about a browser's tabs, so one that can only be read in part is not acted on: a
    /// window left out would look like a window the user closed.
    public init?(json: JSONObject) {
        guard let entries = json["windows"]?.arrayValue else { return nil }
        var windows: [WireWindow] = []
        for entry in entries {
            guard let window = entry.objectValue.flatMap(WireWindow.init(json:)) else { return nil }
            windows.append(window)
        }
        self.windows = windows
        groups = (json["groups"]?.arrayValue ?? []).compactMap { $0.objectValue.flatMap(WireGroup.init(json:)) }
    }

    public var json: JSONObject {
        ["windows": .array(windows.map { .object($0.json) }), "groups": .array(groups.map { .object($0.json) })]
    }
}

/// What the app can ask a playing tab to do (`media.control`).
public enum MediaAction: String, Sendable, CaseIterable {
    case play, pause, toggle, mute, unmute, next, previous, pictureInPicture
}
