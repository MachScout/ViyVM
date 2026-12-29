import Foundation
import ViyProtocol

/// `run.json`: what the runner last said about itself. A runner that crashed leaves a state that the lock disproves.
public struct RunRecord: Codable, Sendable, Equatable {
    public var pid: Int32
    public var state: VMState
    public var error: ViyError?
    public init(pid: Int32 = getpid(), state: VMState, error: ViyError? = nil) { self.pid = pid; self.state = state; self.error = error }

    static func url(_ vm: URL) -> URL { vm.appending(path: "run.json") }
    public static func read(_ vm: URL) -> RunRecord? {
        (try? Data(contentsOf: url(vm))).flatMap { try? JSONDecoder().decode(RunRecord.self, from: $0) }
    }
    public func write(_ vm: URL) { try? JSONEncoder().encode(self).write(to: Self.url(vm), options: .atomic) }

    /// For a VM whose disk went away and may be back soon. Not into a VM that was made or started anew meanwhile: `folder` is what
    /// `folder(_:)` said before.
    public func write(_ vm: URL, whenBack folder: UInt64?, within limit: Duration = .seconds(30)) async {
        let end = ContinuousClock.now + limit
        while ContinuousClock.now < end {
            if let now = Self.folder(vm) {
                if now == folder, let lock = try? VMLock(vm, .exclusive) { write(vm); lock.release() }
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }
    /// The number of a folder on its disk. It stays the same when the disk is connected again.
    public static func folder(_ vm: URL) -> UInt64? {
        var s = stat()
        return stat(vm.path, &s) == 0 ? s.st_ino : nil
    }
}

extension Home {
    /// State of a VM and, for a failed one, why.
    public func state(_ name: String) -> (state: VMState, error: ViyError?) {
        guard let vm = try? bundleURL(.vms, name) else { return (.stopped, nil) }
        let off: VMState = FileManager.default.fileExists(atPath: vm.appending(path: "state.vzvmsave").path) ? .saved : .stopped
        guard let record = RunRecord.read(vm) else { return (off, nil) }
        if VMLock.isHeld(vm) { return (record.state, nil) }
        switch record.state {
        case .stopped, .saved: return (off, nil)
        case .failed: return (.failed, record.error)
        default:
            let lines = (try? String(contentsOf: vm.appending(path: "run.log"), encoding: .utf8))?.split(separator: "\n") ?? []
            // An uncaught exception gives its reason first and a long stack after it.
            let reason = lines.first { $0.contains("uncaught exception") && $0.contains("reason:") }
            let tail = reason.map(String.init) ?? lines.suffix(5).joined(separator: "\n")
            return (.failed, ViyError(.vmFailed, "The runner of \"\(name)\" ended unexpectedly." + (tail.isEmpty ? "" : " Last log lines:\n\(tail)")))
        }
    }

    /// Takes the VM for running. Two running VMs may share an ECID only with the old hardware model, and a network address never.
    public func lockForRunning(_ vm: VMBundle) throws -> VMLock {
        let run = url.appending(path: "run")
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // One check at a time, or two starts could miss each other.
        let gate = Darwin.open(run.appending(path: "start.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard gate >= 0, flock(gate, LOCK_EX) == 0 else { throw ViyError(.internalError, "Can't lock \(run.path).") }
        defer { close(gate) }
        let lock = try VMLock(vm.url, .exclusive)
        let old = MachineIdentity.modelVersion(vm.config.hardwareModel) == 1
        for other in names(.vms) where other != vm.name {
            guard let b = try? open(.vms, other), VMLock.isHeld(b.url), let r = RunRecord.read(b.url), !r.state.isOff else { continue }
            if b.config.macAddress.lowercased() == vm.config.macAddress.lowercased() {
                lock.release()
                throw ViyError(.identityInUse, "\"\(other)\" is running with the same network address, as a copy with the saved state has.",
                               hint: "Stop it, or make the copy without the state: viy clone --no-state")
            }
            guard !old, b.config.hardwareModel == vm.config.hardwareModel, b.config.machineIdentifier == vm.config.machineIdentifier else { continue }
            lock.release()
            throw ViyError(.identityInUse, "\"\(other)\" is running with the same ECID, which new hardware models don't allow.",
                           hint: "Stop it, or make the clone with --new-identity.")
        }
        RunRecord(state: .starting).write(vm.url)
        return lock
    }
}
