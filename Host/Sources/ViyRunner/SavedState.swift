import Foundation
import Virtualization
import ViyCore
import ViyProtocol

/// The file with the memory of a VM that is off. It belongs to one moment of the disk: once the VM runs again, the disk
/// goes on without it, and resuming it a second time would break the guest's file system. So the file leaves its place
/// before the guest does anything, and comes back only if the guest never ran.
@MainActor struct SavedState {
    private let file, writing, used: URL
    private let disk: [URL]
    private var files: FileManager { .default }

    init(_ bundle: VMBundle) {
        file = bundle.savedState; disk = [bundle.disk, bundle.nvram]
        writing = file.appendingPathExtension("partial"); used = file.appendingPathExtension("used")
    }

    var exists: Bool { files.fileExists(atPath: file.path) }

    /// What an interrupted save or start left.
    func clean() { for f in [writing, used] { try? files.removeItem(at: f) } }

    /// Leaves the VM paused.
    func write(_ vm: VZVirtualMachine) async throws {
        clean()
        try await vm.pause()
        do {
            try await vm.saveMachineStateTo(url: writing)
            for f in disk + [writing] { try Self.flush(f) }
            try Self.move(writing, file)
        } catch { try? files.removeItem(at: writing); throw error }
    }

    func resume(_ vm: VZVirtualMachine) async throws {
        Self.readAhead(file)
        do { try await vm.restoreMachineStateFrom(url: file) } catch let e as VZError where e.code == .virtualMachineLimitExceeded { throw e } catch {
            // macOS gives out the key of the file only while the screen is unlocked: the same file failed before and resumed after.
            if MacScreen.isLocked {
                throw ViyError(.vmFailed, "The saved state can't be resumed while the screen of this Mac is locked: \(error.localizedDescription)",
                               hint: "The state is kept. Unlock the Mac and start the VM again")
            }
            throw ViyError(.vmFailed, "The saved state can't be resumed: \(error.localizedDescription)",
                           hint: "It only works on the Mac that saved it, and may stop working after an update of macOS. To forget it and boot: viy start --fresh")
        }
        try await forget { try await vm.resume() }
    }

    /// Runs the guest without the file.
    func forget(_ run: () async throws -> Void) async throws {
        guard exists else { return try await run() }
        try Self.move(file, used)
        do { try await run() } catch { try? Self.move(used, file); throw error }
        try? files.removeItem(at: used)
    }

    /// macOS reads the file in small pieces, which is slow from an external disk: 11 to 14 seconds for 2.2 GB, and 6 when somebody else had read all of
    /// it into memory first, these 2.6 seconds included. So it is read while macOS is at it. What is in memory then is cache and goes away by itself.
    private static func readAhead(_ f: URL) {
        Thread.detachNewThread {
            let fd = open(f.path, O_RDONLY), size = 8 << 20
            guard fd >= 0 else { return }
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
            while read(fd, buffer, size) > 0 {}
            buffer.deallocate(); close(fd)
        }
    }

    private static func move(_ a: URL, _ b: URL) throws {
        guard rename(a.path, b.path) == 0 else { throw ViyError(.internalError, "Can't rename \(a.lastPathComponent): \(String(cString: strerror(errno))).") }
    }
    private static func flush(_ f: URL) throws {
        let fd = open(f.path, O_RDONLY)
        guard fd >= 0 else { throw ViyError(.internalError, "Can't open \(f.lastPathComponent): \(String(cString: strerror(errno))).") }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw ViyError(.internalError, "Can't write \(f.lastPathComponent): \(String(cString: strerror(errno))).") }
    }
}
