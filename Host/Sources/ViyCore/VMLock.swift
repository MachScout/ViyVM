import Foundation
import Synchronization
import ViyProtocol

/// Holds the `lock` file of a VM or image until released or the process ends.
/// `flock` and not `fcntl`: closing another descriptor of the file does not drop it.
public final class VMLock: Sendable {
    public enum Mode: Sendable {
        /// The VM runs or changes.
        case exclusive
        /// Its files are read, for a clone.
        case shared
    }

    private let descriptor: Mutex<Int32>

    public init(_ folder: URL, _ mode: Mode) throws {
        let path = folder.appending(path: "lock").path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ViyError(.badVM, "Can't open \(path): \(String(cString: strerror(errno))).") }
        // `isHeld` takes the lock for a moment, and ViyVM.app asks it every second: a lock that is gone at once is no owner.
        var taken = flock(fd, (mode == .exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0
        for _ in 0..<10 where !taken { usleep(20_000); taken = flock(fd, (mode == .exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 }
        guard taken else {
            close(fd)
            throw ViyError(.vmInUse, "\"\(folder.lastPathComponent)\" is running or being copied.", hint: "Stop it first: viy stop \(folder.lastPathComponent)")
        }
        // Set last: a throw after this would run deinit too and close the number twice.
        descriptor = Mutex(fd)
    }

    deinit { release() }

    public func release() {
        descriptor.withLock { fd in
            if fd >= 0 { close(fd) }
            fd = -1
        }
    }

    public static func isHeld(_ folder: URL) -> Bool {
        let fd = open(folder.appending(path: "lock").path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0
    }
}
