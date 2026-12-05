import Foundation

public enum PairingSocketError: Error, Equatable, Sendable, CustomStringConvertible {
    /// A Unix socket path holds at most 103 bytes.
    case pathTooLong(String)
    /// Another Lifeboat is already listening at this path.
    case alreadyInUse(String)
    /// A file that is not a socket is at this path. It is not Lifeboat's to remove.
    case notASocket(String)
    case system(String, Int32)

    public var description: String {
        switch self {
        case .pathTooLong(let path): return "The pairing socket path is too long: \(path)"
        case .alreadyInUse(let path): return "Another copy of Lifeboat is already listening at \(path)."
        case .notASocket(let path): return "A file that is not Lifeboat's pairing socket is in the way at \(path)."
        case .system(let call, let code): return "\(call) failed: \(String(cString: strerror(code)))"
        }
    }
}

enum UnixSocket {
    /// Calls `body` with the address of a Unix domain socket at `path`.
    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw PairingSocketError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            buffer.copyBytes(from: bytes)
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        return try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, length) }
        }
    }

    static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PairingSocketError.system("socket", errno) }
        configure(fd)
        return fd
    }

    /// No signal when the other end has gone, and never inherited by a process Lifeboat starts.
    static func configure(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }

    /// True when something accepts connections at `path` right now.
    static func isListening(at path: String) -> Bool {
        guard let fd = try? makeSocket() else { return false }
        defer { close(fd) }
        let result = try? withAddress(path) { address, length in connect(fd, address, length) }
        return result == 0
    }
}

/// One end of a pairing connection: frames in as an ordered stream, frames out through `send`.
///
/// All reading, writing and closing happens on one serial queue, so the descriptor is never used
/// after it is closed.
public final class PairingConnection: @unchecked Sendable {
    public let id = UUID()
    /// The bodies of the frames received, in order. Ends when the connection closes.
    public let frames: AsyncStream<Data>

    private let fd: Int32
    private let queue: DispatchQueue
    private let source: DispatchSourceRead
    private let continuation: AsyncStream<Data>.Continuation
    private var decoder = PairingFrameDecoder()
    private let lock = NSLock()
    private var closed = false
    private var started = false

    init(fd: Int32) {
        self.fd = fd
        UnixSocket.configure(fd)
        UnixSocket.setNonBlocking(fd)
        queue = DispatchQueue(label: "app.lifeboat.pairing.connection")
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        (frames, continuation) = AsyncStream<Data>.makeStream()
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { [fd, continuation] in
            Darwin.close(fd)
            continuation.finish()
        }
    }

    deinit {
        if !started {
            // A source that was never resumed must be resumed before it can be released.
            source.resume()
        }
        source.cancel()
    }

    /// Connects to a listening socket, as the native host and the Safari handler do.
    public static func connect(to path: String) throws -> PairingConnection {
        let fd = try UnixSocket.makeSocket()
        do {
            let result = try UnixSocket.withAddress(path) { address, length in Darwin.connect(fd, address, length) }
            guard result == 0 else { throw PairingSocketError.system("connect", errno) }
        } catch {
            Darwin.close(fd)
            throw error
        }
        let connection = PairingConnection(fd: fd)
        connection.start()
        return connection
    }

    func start() {
        lock.lock()
        let shouldStart = !started
        started = true
        lock.unlock()
        if shouldStart { source.resume() }
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    /// Sends one frame. Frames are written whole and in the order `send` was called.
    public func send(_ body: Data) {
        let frame = PairingFraming.frame(body)
        queue.async { [weak self] in self?.write(frame) }
    }

    /// Sends one message, split into `data.chunk` messages when it is over the size limit.
    public func send(_ envelope: PairingEnvelope) {
        for body in PairingChunking.bodies(for: envelope) { send(body) }
    }

    /// Closes the connection once everything already handed to `send` has been written.
    public func close() {
        queue.async { [weak self] in self?.shutDown() }
    }

    private func shutDown() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        guard !wasClosed else { return }
        start()
        source.cancel()
    }

    private func readAvailable() {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                do {
                    for frame in try decoder.append(Data(buffer[0..<count])) { continuation.yield(frame) }
                } catch {
                    shutDown()
                    return
                }
            } else if count == 0 {
                shutDown()
                return
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                return
            } else {
                shutDown()
                return
            }
        }
    }

    private func write(_ data: Data) {
        guard !isClosed else { return }
        var offset = 0
        var waited = 0
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            while offset < bytes.count {
                let count = Darwin.write(fd, base + offset, bytes.count - offset)
                if count > 0 {
                    offset += count
                    waited = 0
                } else if count < 0, errno == EINTR {
                    continue
                } else if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                    // The other end is not reading fast enough. Wait for room, but not for ever.
                    var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&descriptor, 1, 250)
                    waited += 250
                    if waited >= 30_000 {
                        shutDown()
                        return
                    }
                } else {
                    shutDown()
                    return
                }
            }
        }
    }
}

/// The app's end of pairing: a Unix domain socket that only this user can reach. Each native host
/// (one per browser profile with the extension) and the Safari handler connect to it.
public final class PairingSocketServer: @unchecked Sendable {
    public let path: String
    /// Each connection as it is accepted. Ends when the server stops.
    public let connections: AsyncStream<PairingConnection>

    private let fd: Int32
    private let queue = DispatchQueue(label: "app.lifeboat.pairing.server")
    private let source: DispatchSourceRead
    private let continuation: AsyncStream<PairingConnection>.Continuation
    private let lock = NSLock()
    private var stopped = false

    /// Binds and listens at `path` (mode 0600). A socket file left behind by a Lifeboat that is no
    /// longer running is replaced; one that is still being listened on is an error, and so is any
    /// other kind of file at that path, which is left alone.
    public init(path: String) throws {
        self.path = path
        var info = stat()
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw PairingSocketError.notASocket(path) }
            guard !UnixSocket.isListening(at: path) else { throw PairingSocketError.alreadyInUse(path) }
            unlink(path)
        }
        let fd = try UnixSocket.makeSocket()
        do {
            let bound = try UnixSocket.withAddress(path) { address, length in bind(fd, address, length) }
            guard bound == 0 else { throw PairingSocketError.system("bind", errno) }
            // Nobody can connect before `listen`, so the mode is in place before the first connection.
            guard chmod(path, 0o600) == 0 else { throw PairingSocketError.system("chmod", errno) }
            guard listen(fd, 16) == 0 else { throw PairingSocketError.system("listen", errno) }
        } catch {
            Darwin.close(fd)
            unlink(path)
            throw error
        }
        UnixSocket.setNonBlocking(fd)
        self.fd = fd
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let (stream, continuation) = AsyncStream<PairingConnection>.makeStream()
        connections = stream
        self.continuation = continuation
        source.setEventHandler { [weak self] in self?.acceptAvailable() }
        source.setCancelHandler { [fd, continuation, path] in
            Darwin.close(fd)
            unlink(path)
            continuation.finish()
        }
        source.resume()
    }

    deinit {
        source.cancel()
    }

    /// Stops accepting and removes the socket file. Connections already made stay open until they are closed.
    public func stop() {
        lock.lock()
        let wasStopped = stopped
        stopped = true
        lock.unlock()
        if !wasStopped { source.cancel() }
    }

    private func acceptAvailable() {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            // The socket file is already private to this user; refuse anyone else all the same.
            var user: uid_t = 0
            var group: gid_t = 0
            guard getpeereid(client, &user, &group) == 0, user == geteuid() else {
                Darwin.close(client)
                continue
            }
            let connection = PairingConnection(fd: client)
            connection.start()
            continuation.yield(connection)
        }
    }
}
