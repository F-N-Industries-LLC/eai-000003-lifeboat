import Foundation

/// The native-messaging host of shared/schema/pairing-protocol.md as a library function: a relay
/// between a browser extension (stdin and stdout, each message a 32-bit length in native byte
/// order followed by UTF-8 JSON) and the Lifeboat app (a Unix domain socket, each message a 32-bit
/// little-endian length followed by the same JSON).
///
/// The host never reads the messages it carries. It adds exactly two of its own: `host.hello` to
/// the app when it connects, and `host.appNotRunning` to the extension while the app cannot be
/// reached. The `lifeboat-host` executable is a three-line wrapper: `exit(NativeHost.main())`.
public enum NativeHost {
    public static let protocolVersion = 1
    /// The largest message a browser accepts from an extension (64 MiB). A longer one is a broken stream.
    public static let maximumMessageLength = 64 * 1024 * 1024
    /// How much the host holds for the app while the app is not running.
    public static let maximumBufferedBytes = 16 * 1024 * 1024

    public struct Configuration: Sendable {
        /// The app's socket.
        public var socketPath: String
        /// The browser that started the host, as a browser id of the data file ("chrome", "brave", ...).
        public var browser: String
        /// The calling extension's origin, which the browser passes as the first argument.
        public var origin: String
        /// How long to wait between attempts to reach an app that is not running.
        public var retryInterval: TimeInterval
        /// Where the extension's messages come from. Standard input in the real host.
        public var input: Int32
        /// Where messages for the extension go. Standard output in the real host.
        public var output: Int32

        public init(socketPath: String = NativeHost.defaultSocketPath, browser: String = "chrome", origin: String = "",
                    retryInterval: TimeInterval = 2, input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO) {
            self.socketPath = socketPath
            self.browser = browser
            self.origin = origin
            self.retryInterval = retryInterval
            self.input = input
            self.output = output
        }
    }

    /// Why the host stopped. Either way the process should exit.
    public enum ExitReason: Equatable, Sendable {
        /// The browser closed the port (the extension went away or its browser quit).
        case extensionClosed
        /// The app closed the socket (it quit).
        case appClosed
        /// One side sent something that is not a frame.
        case brokenStream
    }

    /// `~/Library/Application Support/Lifeboat/pairing.sock`
    public static var defaultSocketPath: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Lifeboat", isDirectory: true).appendingPathComponent("pairing.sock").path
    }

    /// The whole host: reads the extension's origin from the arguments, works out which browser
    /// started it, and relays until either end closes. Returns the process's exit code.
    public static func main(arguments: [String] = CommandLine.arguments) -> Int32 {
        exitCode(for: run(configuration(arguments: arguments, parentProcessPath: parentProcessPath())))
    }

    /// What `main` runs with: the app's usual socket, standard input and output, the origin the
    /// browser passed as the first argument, and the browser the parent process belongs to.
    public static func configuration(arguments: [String], parentProcessPath: String?) -> Configuration {
        Configuration(browser: browserID(forProcessPath: parentProcessPath), origin: arguments.count > 1 ? arguments[1] : "")
    }

    /// 0 when either end closed, which is how a host normally ends; 1 for a broken stream.
    public static func exitCode(for reason: ExitReason) -> Int32 {
        reason == .brokenStream ? 1 : 0
    }

    // MARK: Which browser

    /// The path of the process that started this one.
    public static func parentProcessPath() -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(getppid(), &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The browser id for the app a process belongs to, going by its bundle's name. "chrome" when
    /// it cannot be told, as the protocol says.
    public static func browserID(forProcessPath path: String?) -> String {
        guard let path else { return "chrome" }
        // The outermost bundle is the browser; a helper inside it has its own, deeper one.
        guard let bundle = path.split(separator: "/").first(where: { $0.hasSuffix(".app") }) else { return "chrome" }
        switch bundle.dropLast(4).lowercased() {
        case "google chrome": return "chrome"
        case "google chrome beta": return "chrome-beta"
        case "google chrome dev": return "chrome-dev"
        case "google chrome canary": return "chrome-canary"
        case "chromium": return "chromium"
        case "brave browser", "brave browser beta", "brave browser nightly": return "brave"
        case "microsoft edge", "microsoft edge beta", "microsoft edge dev", "microsoft edge canary": return "edge"
        case "vivaldi": return "vivaldi"
        case "opera": return "opera"
        default: return "chrome"
        }
    }

    // MARK: Framing

    /// A message as the browser frames it: length in native byte order, then the bytes.
    public static func nativeFrame(_ body: Data) -> Data {
        var length = UInt32(body.count)
        var data = Data(bytes: &length, count: 4)
        data.append(body)
        return data
    }

    /// A message as the app's socket frames it: little-endian length, then the bytes.
    public static func socketFrame(_ body: Data) -> Data {
        var length = UInt32(body.count).littleEndian
        var data = Data(bytes: &length, count: 4)
        data.append(body)
        return data
    }

    static func hostHello(browser: String, origin: String) -> Data {
        let object: [String: Any] = ["v": protocolVersion, "type": "host.hello", "payload": ["browser": browser, "origin": origin]]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    static let appNotRunning = Data(#"{"type":"host.appNotRunning","v":1}"#.utf8)

    // MARK: The relay

    /// Relays until either end closes. Blocks the calling thread.
    ///
    /// While the app cannot be reached the extension is told once (`host.appNotRunning`), the
    /// socket is tried again every `retryInterval`, and what the extension sends in the meantime
    /// is held and delivered after `host.hello` once the app answers, so its `hello` is not lost.
    @discardableResult
    public static func run(_ configuration: Configuration) -> ExitReason {
        // A closed pipe or socket is reported by the write that hits it, not by a signal.
        signal(SIGPIPE, SIG_IGN)
        let relay = Relay(configuration)
        return relay.run()
    }

    private final class Relay: @unchecked Sendable {
        let configuration: Configuration
        let state = NSCondition()
        var socket: Int32 = -1
        var held: [Data] = []
        var heldBytes = 0
        var ended: ExitReason?
        let outputLock = NSLock()

        init(_ configuration: Configuration) {
            self.configuration = configuration
        }

        func run() -> ExitReason {
            let reader = Thread { [self] in readExtension() }
            reader.stackSize = 1 << 20
            reader.start()

            var toldExtension = false
            while true {
                state.lock()
                if let ended {
                    state.unlock()
                    return ended
                }
                state.unlock()

                let descriptor = connect()
                if descriptor < 0 {
                    if !toldExtension {
                        toldExtension = true
                        if !writeToExtension(NativeHost.appNotRunning) { return finish(.extensionClosed) }
                    }
                    state.lock()
                    if ended == nil { state.wait(until: Date().addingTimeInterval(configuration.retryInterval)) }
                    state.unlock()
                    continue
                }

                // Connected: the host's own line first, then whatever the extension said while waiting.
                state.lock()
                var opening = [NativeHost.hostHello(browser: configuration.browser, origin: configuration.origin)]
                opening.append(contentsOf: held)
                held.removeAll()
                heldBytes = 0
                var delivered = true
                for body in opening where delivered { delivered = Self.writeAll(descriptor, NativeHost.socketFrame(body)) }
                // The extension may have gone while the socket was being opened; from here on the
                // reader wakes this loop by shutting the socket down, so it has to be known first.
                let alreadyEnded = ended
                if delivered, alreadyEnded == nil { socket = descriptor }
                state.unlock()
                if let alreadyEnded {
                    close(descriptor)
                    return alreadyEnded
                }
                guard delivered else {
                    close(descriptor)
                    return finish(.appClosed)
                }

                let reason = readApp(descriptor)
                state.lock()
                socket = -1
                state.unlock()
                close(descriptor)
                return finish(reason)
            }
        }

        private func finish(_ reason: ExitReason) -> ExitReason {
            state.lock()
            let final = ended ?? reason
            ended = final
            state.broadcast()
            state.unlock()
            return final
        }

        private func connect() -> Int32 {
            let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard descriptor >= 0 else { return -1 }
            var on: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(configuration.socketPath.utf8)
            guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
                close(descriptor)
                return -1
            }
            withUnsafeMutableBytes(of: &address.sun_path) { buffer in
                buffer.initializeMemory(as: UInt8.self, repeating: 0)
                buffer.copyBytes(from: bytes)
            }
            let length = socklen_t(MemoryLayout<sockaddr_un>.size)
            address.sun_len = UInt8(length)
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, length) }
            }
            guard result == 0 else {
                close(descriptor)
                return -1
            }
            return descriptor
        }

        /// The extension's side: every message goes to the app, or waits for it.
        private func readExtension() {
            while true {
                guard let header = Self.readExactly(configuration.input, 4) else { break }
                let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
                guard length <= NativeHost.maximumMessageLength else {
                    endFromReader(.brokenStream)
                    return
                }
                guard let body = Self.readExactly(configuration.input, length) else { break }
                state.lock()
                if socket >= 0 {
                    let delivered = Self.writeAll(socket, NativeHost.socketFrame(body))
                    state.unlock()
                    if !delivered {
                        endFromReader(.appClosed)
                        return
                    }
                } else {
                    held.append(body)
                    heldBytes += body.count
                    // Every state message carries full state, so the oldest are the ones to let go.
                    while heldBytes > NativeHost.maximumBufferedBytes, held.count > 1 {
                        heldBytes -= held.removeFirst().count
                    }
                    state.unlock()
                }
            }
            endFromReader(.extensionClosed)
        }

        private func endFromReader(_ reason: ExitReason) {
            state.lock()
            if ended == nil { ended = reason }
            // Wake the main loop whether it is waiting to retry or blocked reading the socket.
            if socket >= 0 { shutdown(socket, SHUT_RDWR) }
            state.broadcast()
            state.unlock()
        }

        /// The app's side: every message goes to the extension.
        private func readApp(_ descriptor: Int32) -> ExitReason {
            while true {
                guard let header = Self.readExactly(descriptor, 4) else { return .appClosed }
                let length = Int(UInt32(littleEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
                guard length <= NativeHost.maximumMessageLength else { return .brokenStream }
                guard let body = Self.readExactly(descriptor, length) else { return .appClosed }
                if !writeToExtension(body) { return .extensionClosed }
            }
        }

        private func writeToExtension(_ body: Data) -> Bool {
            outputLock.lock()
            defer { outputLock.unlock() }
            return Self.writeAll(configuration.output, NativeHost.nativeFrame(body))
        }

        private static func readExactly(_ descriptor: Int32, _ count: Int) -> Data? {
            guard count > 0 else { return Data() }
            var data = Data(count: count)
            var offset = 0
            while offset < count {
                let got = data.withUnsafeMutableBytes { buffer in
                    read(descriptor, buffer.baseAddress! + offset, count - offset)
                }
                if got > 0 {
                    offset += got
                } else if got < 0, errno == EINTR {
                    continue
                } else {
                    return nil
                }
            }
            return data
        }

        private static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
            var offset = 0
            let count = data.count
            while offset < count {
                let sent = data.withUnsafeBytes { buffer in
                    write(descriptor, buffer.baseAddress! + offset, count - offset)
                }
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
    }
}
