import Foundation

/// The blocking socket calls the native host and the Safari bridge share.
enum HostIO {
    /// Connects to the Unix domain socket at `path`. Returns the descriptor, or -1 when nothing is
    /// listening there, the path is too long to be a socket, or the connection was refused.
    static func connect(toSocketAt path: String) -> Int32 {
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return -1 }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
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

    /// Reads exactly `count` bytes. Nil when the stream ends or fails first.
    static func readExactly(_ descriptor: Int32, _ count: Int) -> Data? {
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

    /// Writes all of `data`. False when the other end has gone.
    static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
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
