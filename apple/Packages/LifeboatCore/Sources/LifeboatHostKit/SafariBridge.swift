import Foundation

/// The Safari half of shared/schema/pairing-protocol.md ("Transport", Safari): Safari has no stdio
/// host, so the extension's messages arrive one at a time at `SafariWebExtensionHandler` inside
/// the app bundle. The handler hands each one to this bridge, which forwards it over the app's
/// socket with the same framing and the same messages as the native host, and returns whatever
/// the app has queued for the extension as the reply: `{"messages":[ ... ]}`.
///
/// The handler is then a few lines:
///
/// ```swift
/// final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
///     func beginRequest(with context: NSExtensionContext) {
///         let request = context.inputItems.first as? NSExtensionItem
///         let message = request?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]
///         let reply = NSExtensionItem()
///         reply.userInfo = [SFExtensionMessageKey: SafariBridge.shared.exchange(message)]
///         context.completeRequest(returningItems: [reply])
///     }
/// }
/// ```
///
/// What the bridge adds of its own is what the host adds: `host.hello` to the app when it
/// connects, and `host.appNotRunning` to the extension when the app cannot be reached or the
/// connection to it has been lost. `{"type":"poll"}` is the extension asking for what is queued;
/// it is answered and never forwarded.
///
/// The connection to the app outlives one request but not the handler's process. So that a new
/// connection never leaves the app talking to an extension it has not been introduced to, the
/// bridge keeps the extension's last `hello` and repeats it after `host.hello`; when it has none
/// (a new process) it answers `host.appNotRunning`, which makes the extension greet again.
public final class SafariBridge: @unchecked Sendable {
    public struct Configuration: Sendable {
        /// The app's socket.
        public var socketPath: String
        /// The browser id of the data file: "safari" or "safari-technology-preview".
        public var browser: String
        /// The extension's origin, when the handler knows it. Informational.
        public var origin: String
        /// How long a message that expects an answer (`hello`, or anything with an `id`) waits for
        /// the app's first reply, so that it travels back in the same exchange.
        public var replyWait: TimeInterval
        /// How long a `poll` waits for something to arrive when nothing is queued.
        public var pollWait: TimeInterval
        /// The most one reply carries. What does not fit waits for the next exchange.
        public var maximumReplyBytes: Int
        /// How much is held for an extension that is not asking. The oldest messages go first:
        /// every state message carries full state.
        public var maximumQueuedBytes: Int

        public init(socketPath: String = NativeHost.defaultSocketPath, browser: String = "safari", origin: String = "",
                    replyWait: TimeInterval = 0.25, pollWait: TimeInterval = 0.5, maximumReplyBytes: Int = 900_000,
                    maximumQueuedBytes: Int = NativeHost.maximumBufferedBytes) {
            self.socketPath = socketPath
            self.browser = browser
            self.origin = origin
            self.replyWait = replyWait
            self.pollWait = pollWait
            self.maximumReplyBytes = maximumReplyBytes
            self.maximumQueuedBytes = maximumQueuedBytes
        }
    }

    /// The bridge of the handler's process, on the app's usual socket.
    public static let shared = SafariBridge()

    public let configuration: Configuration

    private let state = NSCondition()
    private var socket: Int32 = -1
    /// Goes up with every connection made or dropped, so a reader knows when it has been replaced.
    private var generation = 0
    /// True once the app has been sent a `hello` on the current connection.
    private var greeted = false
    private var lastHello: Data?
    private var queue: [Data] = []
    private var queuedBytes = 0

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        // A closed socket is reported by the write that hits it, not by a signal.
        signal(SIGPIPE, SIG_IGN)
    }

    deinit {
        close()
    }

    /// True while a connection to the app is open.
    public var isConnected: Bool {
        state.lock()
        defer { state.unlock() }
        return socket >= 0
    }

    /// How many messages from the app are waiting for the extension to ask.
    public var queuedMessageCount: Int {
        state.lock()
        defer { state.unlock() }
        return queue.count
    }

    /// One message from the extension as Safari hands it to the handler; returns the reply to give
    /// back. Something that cannot be written as JSON is answered with what is queued.
    public func exchange(_ message: [String: Any]) -> [String: Any] {
        var body = Data()
        if JSONSerialization.isValidJSONObject(message), let data = try? JSONSerialization.data(withJSONObject: message) {
            body = data
        }
        let reply = exchange(body)
        return ((try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]) ?? ["messages": [Any]()]
    }

    /// One message from the extension as UTF-8 JSON; returns the reply as UTF-8 JSON:
    /// `{"messages":[ ... ]}` with the app's messages in the order the app sent them.
    public func exchange(_ message: Data) -> Data {
        let parsed = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any]
        let type = parsed?["type"] as? String

        state.lock()
        defer { state.unlock() }
        guard let type else {
            // Not a message. Nothing is forwarded; the extension still gets what is waiting.
            return drainLocked()
        }
        if type == "hello" { lastHello = message }

        if socket < 0 {
            // Connecting can take a moment; the lock is not held meanwhile.
            state.unlock()
            let descriptor = HostIO.connect(toSocketAt: configuration.socketPath)
            state.lock()
            if socket < 0, descriptor >= 0 {
                adoptLocked(descriptor)
            } else if descriptor >= 0 {
                // Another request connected first.
                Darwin.close(descriptor)
            }
        }
        guard socket >= 0 else {
            // The app is not running. The greeting is kept and repeated when it is.
            return notRunningLocked()
        }

        if !greeted, type != "hello" {
            if let lastHello {
                guard sendLocked(lastHello) else { return notRunningLocked() }
                greeted = true
            } else {
                // The app has not been told who this is, and there is no greeting to repeat.
                return notRunningLocked()
            }
        }

        var wait: TimeInterval = 0
        if type == "poll" {
            wait = configuration.pollWait
        } else {
            guard sendLocked(message) else { return notRunningLocked() }
            if type == "hello" { greeted = true }
            if type == "hello" || parsed?["id"] is String { wait = configuration.replyWait }
        }
        if queue.isEmpty, wait > 0 {
            let deadline = Date().addingTimeInterval(wait)
            while queue.isEmpty, socket >= 0, Date() < deadline { state.wait(until: deadline) }
        }
        return drainLocked()
    }

    /// Closes the connection to the app. The next exchange opens a new one.
    public func close() {
        state.lock()
        dropLocked()
        state.unlock()
    }

    // MARK: Internals (all called with `state` held)

    private func adoptLocked(_ descriptor: Int32) {
        generation += 1
        greeted = false
        guard HostIO.writeAll(descriptor, NativeHost.socketFrame(NativeHost.hostHello(browser: configuration.browser,
                                                                                      origin: configuration.origin))) else {
            Darwin.close(descriptor)
            return
        }
        socket = descriptor
        // Something left over from an earlier connection would only mislead: the app starts over.
        queue.removeAll()
        queuedBytes = 0
        let mine = generation
        // The reader holds the bridge only while it hands a message over, so a bridge nobody
        // uses any more is released, and closes the connection as it goes.
        let reader = Thread { [weak self] in SafariBridge.read(descriptor, generation: mine) { self } }
        reader.stackSize = 1 << 20
        reader.name = "app.lifeboat.safari-bridge"
        reader.start()
    }

    private func sendLocked(_ body: Data) -> Bool {
        guard socket >= 0 else { return false }
        if HostIO.writeAll(socket, NativeHost.socketFrame(body)) { return true }
        dropLocked()
        return false
    }

    /// Lets the connection go. Its reader wakes, sees that it has been replaced and closes the descriptor.
    private func dropLocked() {
        guard socket >= 0 else { return }
        generation += 1
        shutdown(socket, SHUT_RDWR)
        socket = -1
        greeted = false
        state.broadcast()
    }

    private func enqueueLocked(_ body: Data) {
        queue.append(body)
        queuedBytes += body.count
        while queuedBytes > configuration.maximumQueuedBytes, queue.count > 1 {
            queuedBytes -= queue.removeFirst().count
        }
        state.broadcast()
    }

    /// The reply for an app that cannot be reached: whatever was queued, ending in `host.appNotRunning`.
    private func notRunningLocked() -> Data {
        if queue.last != NativeHost.appNotRunning { enqueueLocked(NativeHost.appNotRunning) }
        return drainLocked()
    }

    private func drainLocked() -> Data {
        var taken: [Data] = []
        var size = 0
        while let next = queue.first, taken.isEmpty || size + next.count <= configuration.maximumReplyBytes {
            taken.append(next)
            size += next.count
            queue.removeFirst()
        }
        queuedBytes -= size
        var reply = Data(#"{"messages":["#.utf8)
        for (index, body) in taken.enumerated() {
            if index > 0 { reply.append(UInt8(ascii: ",")) }
            reply.append(body)
        }
        reply.append(contentsOf: Array("]}".utf8))
        return reply
    }

    /// The app's side of one connection: every message is queued for the extension's next exchange.
    private static func read(_ descriptor: Int32, generation: Int, owner: () -> SafariBridge?) {
        while true {
            guard let header = HostIO.readExactly(descriptor, 4) else { break }
            let length = Int(UInt32(littleEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
            guard length <= NativeHost.maximumMessageLength, let body = HostIO.readExactly(descriptor, length) else { break }
            // Only a JSON object can go into the reply; anything else would spoil the whole of it.
            guard body.first == UInt8(ascii: "{"), (try? JSONSerialization.jsonObject(with: body)) is [String: Any] else { continue }
            guard let bridge = owner() else { break }
            bridge.state.lock()
            let current = bridge.generation == generation
            if current { bridge.enqueueLocked(body) }
            bridge.state.unlock()
            if !current { break }
        }
        if let bridge = owner() {
            bridge.state.lock()
            if bridge.generation == generation, bridge.socket == descriptor {
                // The app closed the connection (it quit): the extension is told at its next exchange.
                bridge.generation += 1
                bridge.socket = -1
                bridge.greeted = false
                bridge.enqueueLocked(NativeHost.appNotRunning)
            }
            bridge.state.unlock()
        }
        Darwin.close(descriptor)
    }
}
