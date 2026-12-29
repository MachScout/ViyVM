import Foundation
import Security
import ViyProtocol
@preconcurrency import XPC

/// The daemon's side: listens where only root can, for one connection of the runner for one part, and only while that part waits for it.
public final class LinkDoor: @unchecked Sendable {
    public static let service = "com.machscout.viyvm.guest-link"
    private let role: PeerRole
    private let lock = NSLock()
    private var source: (any DispatchSourceRead)?
    private var deliver: @Sendable (Int32) -> Void = { Darwin.close($0) }

    public init(_ role: PeerRole) { self.role = role }

    /// The inbox of the daemon's own link.
    public func inbox() -> LinkInbox {
        let box = LinkInbox(onOpen: { [weak self] in self?.open() }, onShut: { [weak self] in self?.shut() })
        deliver = { [weak box] fd in if let box { box.put(fd) } else { Darwin.close(fd) } }
        return box
    }

    /// The port to dial. After a while the door closes by itself.
    func open(seconds: Double = 8) -> UInt32? {
        shut()
        guard let (s, port) = Self.listen() else { log("nobody can dial the daemon: \(String(cString: strerror(errno)))"); return nil }
        let new = DispatchSource.makeReadSource(fileDescriptor: s, queue: .global())
        new.setEventHandler { [weak self, weak new] in
            guard let fd = Self.accept(s) else { return }
            Thread.detachNewThread { if self?.take(fd) == true, let new { self?.shut(new) } }
        }
        new.setCancelHandler { Darwin.close(s) }
        lock.lock(); source = new; lock.unlock()
        new.activate()
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self, weak new] in if let new { self?.shut(new) } }
        return port
    }

    func shut() { lock.lock(); let old = source; source = nil; lock.unlock(); old?.cancel() }
    private func shut(_ one: any DispatchSourceRead) { lock.lock(); if source === one { source = nil }; lock.unlock(); one.cancel() }

    private static func listen() -> (Int32, UInt32)? {
        for port in DialedLink.ports.shuffled() {
            let s = socket(AF_VSOCK, SOCK_STREAM, 0)
            guard s >= 0 else { return nil }
            _ = fcntl(s, F_SETFD, FD_CLOEXEC); _ = fcntl(s, F_SETFL, O_NONBLOCK)
            var a = sockaddr_vm()
            a.svm_len = UInt8(MemoryLayout<sockaddr_vm>.size); a.svm_family = sa_family_t(AF_VSOCK); a.svm_port = port; a.svm_cid = UInt32.max // VMADDR_CID_ANY
            let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(s, $0, socklen_t(MemoryLayout<sockaddr_vm>.size)) } }
            if r == 0, Darwin.listen(s, 8) == 0 { return (s, port) }
            let e = errno; Darwin.close(s); errno = e
            if e != EADDRINUSE { return nil }
        }
        return nil
    }

    private static func accept(_ s: Int32) -> Int32? {
        var a = sockaddr_vm(), n = socklen_t(MemoryLayout<sockaddr_vm>.size)
        let fd = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(s, $0, &n) } }
        guard fd >= 0 else { return nil }
        // Whoever is on the other end can run commands as root. That may only be the host, never a program in this VM: macOS 27 lets those dial too.
        if isHost(a, n) { return fd }
        log("a connection from inside of the VM was refused")
        Darwin.close(fd)
        return nil
    }
    static func isHost(_ a: sockaddr_vm, _ length: socklen_t) -> Bool { length >= socklen_t(MemoryLayout<sockaddr_vm>.size) && a.svm_family == sa_family_t(AF_VSOCK) && a.svm_cid == 2 }

    /// False when it was not for this part: then the right one may still come.
    @discardableResult func take(_ fd: Int32) -> Bool {
        let s = FrameSocket(fd: fd)
        s.setReceiveTimeout(seconds: 5)
        guard DialedLink.asked((try? s.receiveMessage()) ?? nil) == role, let fd = s.giveUp() else { return false }
        deliver(fd)
        return true
    }

    func onLink(_ f: @escaping @Sendable (Int32) -> Void) { deliver = f }
}

/// Passes connections to ViyGuestTools.app. It asks for one in a message to launchd's service, gets the port at once and the connection as the
/// reply. macOS vouches for the signature of the sender of each message. A socket would not do: a program could open one, keep a copy of it, and become ViyGuestTools afterwards.
public final class SessionDesk: @unchecked Sendable {
    static let app = "/Applications/ViyGuestTools.app"
    private let queue = DispatchQueue(label: "com.machscout.viyvm.guest-link")
    private var listener: xpc_connection_t?
    private var waiting: [(peer: xpc_connection_t, ask: xpc_object_t)] = []
    private let door = LinkDoor(.session)

    public init() {}

    public func start() {
        door.onLink { [self] in give($0) }
        let l = xpc_connection_create_mach_service(LinkDoor.service, queue, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        listener = l
        xpc_connection_set_event_handler(l) { [self] peer in
            guard xpc_get_type(peer) == XPC_TYPE_CONNECTION else { return }
            guard let wanted = Self.requirement(), xpc_connection_set_peer_code_signing_requirement(peer, wanted) == 0 else {
                log("the signature of ViyGuestTools can't be checked"); xpc_connection_cancel(peer); return
            }
            xpc_connection_set_target_queue(peer, queue)
            xpc_connection_set_event_handler(peer) { [self] m in
                waiting.removeAll { $0.peer === peer }
                if xpc_get_type(m) == XPC_TYPE_DICTIONARY {
                    guard xpc_dictionary_get_bool(m, "waits") else { return door.shut() }
                    waiting.append((peer, m))
                    let port = xpc_dictionary_create(nil, nil, 0)
                    xpc_dictionary_set_uint64(port, "port", UInt64(door.open() ?? 0))
                    xpc_connection_send_message(peer, port)
                } else if #available(macOS 15, *), m === XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT { log("a program that is not ViyGuestTools asked for its link") }
            }
            xpc_connection_activate(peer)
        }
        xpc_connection_activate(l)
    }

    /// Takes over the descriptor. It is for the user at the screen, whoever else has ViyGuestTools running.
    private func give(_ fd: Int32) {
        defer { Darwin.close(fd) }
        let user = ConsoleSession.current()?.uid
        queue.sync {
            guard let i = waiting.lastIndex(where: { xpc_connection_get_euid($0.peer) == user }) else { return }
            let w = waiting.remove(at: i)
            guard let answer = xpc_dictionary_create_reply(w.ask) else { return }
            xpc_dictionary_set_fd(answer, "link", fd)
            xpc_connection_send_message(w.peer, answer)
        }
    }

    /// The same developer as this daemon. A build without a certificate has nobody to name: there it is exactly the application that lies in
    /// its place, if nobody but root could have put it there.
    static func requirement() -> String? {
        if let team = PackageCheck.ownTeam() { return PackageCheck.requirement(team) }
        for path in [app, app + "/Contents/MacOS/ViyGuestTools"] {
            var s = stat()
            guard lstat(path, &s) == 0, s.st_uid == 0, s.st_mode & 0o022 == 0, s.st_mode & S_IFMT != S_IFLNK else { return nil }
        }
        var code: SecStaticCode?, own: SecRequirement?, text: CFString?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: app) as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &own) == errSecSuccess, let own, SecRequirementCopyString(own, [], &text) == errSecSuccess else { return nil }
        return text as String?
    }
}

/// The side of ViyGuestTools.app: asks the daemon for a connection.
public final class SessionAsk: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.machscout.viyvm.guest-link")
    private var connection: xpc_connection_t?
    private var tellPort: (UInt32) -> Void = { _ in }
    private var put: @Sendable (Int32) -> Void = { _ in }

    public init() {}

    public func inbox() -> LinkInbox {
        let box = LinkInbox(onOpen: { [self] in ask() }, onShut: { [self] in done() })
        put = { [weak box] fd in if let box { box.put(fd) } else { Darwin.close(fd) } }
        return box
    }

    /// On `queue`.
    private func reach() -> xpc_connection_t {
        if let connection { return connection }
        // PRIVILEGED: only the service of the system, not one that a program of the user registered under this name.
        let c = xpc_connection_create_mach_service(LinkDoor.service, queue, UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
        xpc_connection_set_event_handler(c) { [self] e in
            if xpc_get_type(e) == XPC_TYPE_DICTIONARY { tellPort(UInt32(clamping: xpc_dictionary_get_uint64(e, "port"))) } else if e === XPC_ERROR_CONNECTION_INVALID { connection = nil }
        }
        xpc_connection_activate(c)
        connection = c
        return c
    }

    private final class Port: @unchecked Sendable { var number: UInt32 = 0; let came = DispatchSemaphore(value: 0) }

    private func ask() -> UInt32? {
        let port = Port()
        queue.sync {
            tellPort = { port.number = $0; port.came.signal() }
            let m = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_bool(m, "waits", true)
            xpc_connection_send_message_with_reply(reach(), m, queue) { [self] r in
                guard xpc_get_type(r) == XPC_TYPE_DICTIONARY else { return }
                let fd = xpc_dictionary_dup_fd(r, "link")
                if fd >= 0 { put(fd) }
            }
        }
        // The daemon may not be there yet, or be older than this application for a moment.
        guard port.came.wait(timeout: .now() + 2) == .success, DialedLink.ports.contains(port.number) else { return nil }
        return port.number
    }

    /// The link is there or is given up: nobody has to listen any more.
    private func done() { queue.async { [self] in xpc_connection_send_message(reach(), xpc_dictionary_create(nil, nil, 0)) } }
}
