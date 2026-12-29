import Foundation
import Synchronization
import ViyProtocol

/// What `ViyTest` needs of a Mac besides the runner of its VM: done in its own process, or on another Mac.
///
/// There `viy macs desk` does it, for as long as the tests here run. It holds the lock of the tests on that Mac, and it is the owner of their VMs:
/// when the tests end, or the connection does, it ends too, and then its VMs switch themselves off, as they do when tests here are killed.
public enum DeskJob: Codable, Sendable {
    /// True when the lock of the tests is ours now.
    case lock
    case unlock
    case images
    /// Deletes VMs whose tests are gone; answers with what it did.
    case sweep
    case clone(image: String, name: String, base: String)
    case start(name: String, network: Bool)
    case running
    case remove(name: String)
    /// Saves a VM and leaves it to the person.
    case keep(name: String)
    case prepare(vm: String, image: String, mark: PreparedMark)
    case deleteImage(name: String)
}

/// Works on the Mac with the VMs.
public final class TestDesk {
    private let home: Home
    private let start: (_ name: String, _ network: Bool) throws -> Void
    private var lock: Int32 = -1

    public init(_ home: Home, start: @escaping (_ name: String, _ network: Bool) throws -> Void) { self.home = home; self.start = start }
    deinit { if lock >= 0 { close(lock) } }

    /// Answers until the other side is gone.
    public func serve(_ socket: FrameSocket) throws {
        while case .json(let question)? = try socket.receive() {
            var answer = DeskAnswer()
            do { answer.value = try perform(JSONDecoder().decode(DeskJob.self, from: question)) } catch { answer.error = error as? ViyError ?? ViyError(.internalError, "\(error)") }
            try socket.send([.json(JSONEncoder().encode(answer))])
        }
    }

    public func perform(_ job: DeskJob) throws -> JSONValue {
        switch job {
        case .lock: return .bool(try take())
        case .unlock: if lock >= 0 { close(lock); lock = -1 }
        case .images: return try JSONValue(encoding: home.names(.images).compactMap { try? TestImage(home.open(.images, $0)) })
        case .sweep: var said: [String] = []; home.sweepTestVMs { said.append($0) }; return try JSONValue(encoding: said)
        case .clone(let image, let name, let base):
            var copy = try home.clone(image, from: .images, to: name, state: false, testOwner: .current)
            if copy.meta.macAccount == nil { copy.meta.macAccount = "macos:\(base)"; try copy.save() }
        case .start(let name, let network): try start(name, network)
        case .running: return try JSONValue(encoding: home.names(.vms).filter { (try? home.bundleURL(.vms, $0)).map(VMLock.isHeld) ?? false })
        case .remove(let name): try own(name); try home.removeTestVM(name)
        case .keep(let name):
            try own(name)
            try home.stop(name, save: true)
            var b = try home.open(.vms, name)
            b.meta.testOwner = nil
            try b.save()
        case .prepare(let vm, let image, let mark):
            try own(vm)
            // Left half done by tests that were killed; nobody else makes it now, the lock is ours.
            if home.names(.images).contains(image + ".new") { try home.delete(.images, image + ".new") }
            try home.stop(vm)
            var made = try home.makeImage(vm, name: image + ".new", state: false)
            made.meta.prepared = mark; made.meta.origin = mark.image
            try made.save()
            // Under its own name only when it is whole.
            try FileManager.default.moveItem(at: made.url, to: home.bundleURL(.images, image))
        case .deleteImage(let name):
            // Images of the person are never deleted by tests.
            guard try home.open(.images, name).meta.prepared != nil else { throw ViyError(.badRequest, "\(name) was not made by tests.") }
            try home.delete(.images, name)
        }
        return .null
    }

    /// Only VMs that this desk made.
    private func own(_ name: String) throws {
        guard try home.open(.vms, name).meta.testOwner == .current else { throw ViyError(.badRequest, "\(name) is not a VM of these tests.") }
    }

    /// The same file that tests on that Mac lock.
    private func take() throws -> Bool {
        if lock >= 0 { return true }
        let folder = home.url.appending(path: "run")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(folder.appending(path: "tests.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ViyError(.internalError, "Can't open the lock of the tests: \(String(cString: strerror(errno))).") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return false }
        lock = fd
        return true
    }
}

private struct DeskAnswer: Codable { var value: JSONValue?; var error: ViyError? }

/// The side with the tests. Questions go one at a time and block.
public final class FarDesk: Sendable {
    public let mac: Mac
    private let link: SSHLink, socket: FrameSocket, gate = NSLock(), over = SSHLink.Flag()
    /// False when the connection is gone, and with it the VMs of this desk.
    public var isOpen: Bool { !over.isUp }

    public init(_ mac: Mac) throws { self.mac = mac; link = SSHLink(mac, client: "test-\(getpid())"); socket = try link.channel(["macs", "desk"]) }

    @discardableResult
    public func ask(_ job: DeskJob) throws -> JSONValue {
        gate.lock(); defer { gate.unlock() }
        guard isOpen else { throw link.lost() }
        do {
            try socket.send([.json(JSONEncoder().encode(job))])
            if case .json(let d)? = try socket.receive() {
                let a = try JSONDecoder().decode(DeskAnswer.self, from: d)
                if let e = a.error { throw e }
                return a.value ?? .null
            }
        } catch is FrameSocket.Failure {}
        over.raise()
        throw link.lost()
    }
}
