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
        guard Self.take(fd, mode) else {
            close(fd)
            throw ViyError(.vmInUse, "\"\(folder.lastPathComponent)\" is running or being copied.", hint: "Stop it first: viy stop \(folder.lastPathComponent)")
        }
        // Set last: a throw after this would run deinit too and close the number twice.
        descriptor = Mutex(fd)
    }

    /// `isHeld` takes the lock for a moment, and ViyVM.app asks it every second: a lock that is gone at once is no owner.
    fileprivate static func take(_ fd: Int32, _ mode: Mode) -> Bool {
        for n in 0...10 {
            if n > 0 { usleep(20_000) }
            if flock(fd, (mode == .exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 { return true }
        }
        return false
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

/// Holds a VM that belongs to somebody else while it is copied, and leaves nothing in its folder: only files that are there already are locked,
/// and they are opened for reading, so that also works in a folder that nobody may write into.
///
/// Tart locks `config.json` of a VM that runs or changes, macOS the disk of every VM that runs, whoever started it. They use `fcntl` or `flock`,
/// and on macOS each of the two respects the other. While this holds, Tart says that the VM is running already, and macOS does not start it.
final class SourceLock {
    private var held: [Int32] = []
    private let own: URL, hadOwn: Bool

    init(_ vm: VMBundle) throws {
        own = vm.url.appending(path: "lock"); hadOwn = FileManager.default.fileExists(atPath: own.path)
        for f in [own, vm.configURL, vm.nvram, vm.disk] {
            let fd = open(f.path, O_RDONLY | O_CLOEXEC)
            // A `lock` is only there in a VM of ViyVM; other missing files are told by the copying.
            if fd < 0, errno == ENOENT { continue }
            guard fd >= 0 else { let why = errno; release(); throw Self.unsure(vm.name, f, why) }
            held.append(fd)
            guard VMLock.take(fd, .shared) else {
                let why = errno; release()
                throw why == EWOULDBLOCK || why == EAGAIN ? Self.inUse(vm.name) : Self.unsure(vm.name, f, why)
            }
        }
    }

    /// A VM of ViyVM that never ran has no `lock` yet. One that has come meanwhile means that the VM was started or changed.
    func check(_ vm: VMBundle) throws { if !hadOwn, FileManager.default.fileExists(atPath: own.path) { throw Self.inUse(vm.name) } }

    private static func unsure(_ name: String, _ file: URL, _ why: Int32) -> ViyError {
        ViyError(.badVM, "Nobody can tell whether \"\(name)\" runs: \(file.lastPathComponent) can't be locked (\(String(cString: strerror(why)))).",
                 hint: "Shut it down, copy its folder to a disk of this Mac, and import the copy.")
    }
    private static func inUse(_ name: String) -> ViyError {
        ViyError(.vmInUse, "\"\(name)\" is running or being changed, so a copy of it would be broken.", hint: "Shut it down in the program it belongs to, then try again.")
    }

    func release() { held.forEach { close($0) }; held = [] }
    deinit { release() }
}
