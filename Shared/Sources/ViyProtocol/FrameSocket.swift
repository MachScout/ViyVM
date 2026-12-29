import Foundation

/// Frames over a connected stream socket, with blocking reads and writes.
/// One thread receives; any thread sends. The descriptor is closed when the last reference goes.
public final class FrameSocket: @unchecked Sendable {
    private var fd: Int32
    private let writeLock = NSLock()
    private let readLock = NSLock()
    private var decoder = FrameDecoder()
    private var ready: [Frame] = []
    /// Sees everything that is sent and received. Set it before the socket is used.
    public var tap: (@Sendable (_ data: Data, _ sent: Bool) -> Void)?

    public init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
    }

    deinit { if fd >= 0 { Darwin.close(fd) } }

    public struct Failure: Error, Equatable { public let errno: Int32; public var timedOut: Bool { errno == EAGAIN } }

    /// Zero waits forever.
    public func setReceiveTimeout(seconds: Double) {
        var t = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Sends the frames together: frames of other senders never land between them.
    public func send(_ frames: [Frame]) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        for frame in frames {
            let encoded = try frame.encoded()
            tap?(encoded, true)
            try encoded.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let n = Darwin.write(fd, bytes.baseAddress! + sent, bytes.count - sent)
                    if n > 0 { sent += n } else if errno != EINTR { throw Failure(errno: errno) }
                }
            }
        }
    }

    public func send(_ message: Message) throws { try send([message.frame()]) }

    /// Nil when the peer closed the connection.
    public func receive() throws -> Frame? {
        readLock.lock(); defer { readLock.unlock() }
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        while ready.isEmpty {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n == 0 { return nil }
            if n < 0 { if errno == EINTR { continue }; throw Failure(errno: errno) }
            let data = Data(chunk[0..<n])
            tap?(data, false)
            ready = try decoder.push(data)
        }
        return ready.removeFirst()
    }

    /// The next message; stream parts are not expected here.
    public func receiveMessage() throws -> Message? {
        guard let frame = try receive() else { return nil }
        guard case .json(let data) = frame else { throw ViyError(.badRequest, "Unexpected binary data.") }
        return try Message(json: data)
    }

    /// Ends both directions, which wakes a blocked reader.
    public func shutdown() { _ = Darwin.shutdown(fd, SHUT_RDWR) }

    /// The descriptor for somebody else, who closes it. Nil when something was read already that would be lost.
    public func giveUp() -> Int32? {
        writeLock.lock(); readLock.lock(); defer { readLock.unlock(); writeLock.unlock() }
        guard fd >= 0, ready.isEmpty, decoder.isEmpty else { return nil }
        defer { fd = -1 }
        return fd
    }

    /// Closes at once instead of with the last reference. Only this wakes a peer that is blocked in the middle of
    /// sending; `shutdown` does not. Not while another thread uses the socket.
    public func close() {
        writeLock.lock(); readLock.lock(); defer { readLock.unlock(); writeLock.unlock() }
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }
}

/// Unix-socket address helpers.
public enum UnixSocket {
    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: a.sun_path) else { throw ViyError(.internalError, "Socket path is too long: \(path)") }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }

    /// Nil when nobody listens there.
    public static func connect(_ path: String) throws -> FrameSocket? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw FrameSocket.Failure(errno: errno) }
        let s = FrameSocket(fd: fd)
        return try withAddress(path) { Darwin.connect(fd, $0, $1) } == 0 ? s : nil
    }

    /// Listens for the current user only: folder 0700, socket 0600.
    public static func listen(_ path: String) throws -> Int32 {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(folder, 0o700) == 0 else { throw FrameSocket.Failure(errno: errno) }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw FrameSocket.Failure(errno: errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        guard try withAddress(path, { Darwin.bind(fd, $0, $1) }) == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 16) == 0 else {
            let e = errno; Darwin.close(fd); throw FrameSocket.Failure(errno: e)
        }
        return fd
    }

    /// Waits for a client of the same user; others are turned away. Nil when the listener is closed.
    public static func accept(_ listener: Int32) -> FrameSocket? {
        while true {
            let fd = Darwin.accept(listener, nil, nil)
            if fd < 0 { if errno == EINTR || errno == ECONNABORTED { continue }; return nil }
            let s = FrameSocket(fd: fd)
            var uid = uid_t.max, gid = gid_t.max
            if getpeereid(fd, &uid, &gid) == 0, uid == getuid() { return s }
        }
    }
}
