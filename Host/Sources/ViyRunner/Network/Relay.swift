import Foundation
import Virtualization
import ViyNetwork
import ViyProtocol
import vmnet

/// Carries frames between the VM and a shared network of macOS, past the engine. Everything runs on one queue.
final class Relay: @unchecked Sendable {
    let attachment: VZFileHandleNetworkDeviceAttachment
    private let engine = NetworkEngine()
    private let queue = DispatchQueue(label: "viy.network", qos: .userInteractive)
    private let fd: Int32
    private var interface: interface_ref?
    private var source: DispatchSourceRead?
    private let timer: DispatchSourceTimer
    private var timerAt = Double.infinity
    private var newFlows: @Sendable () -> Void = {}
    private var told = 0

    private static let batch = 64, size = 2048
    private let buffers = UnsafeMutableRawPointer.allocate(byteCount: batch * size, alignment: 16)
    private let vectors = UnsafeMutablePointer<iovec>.allocate(capacity: batch), packets = UnsafeMutablePointer<vmpktdesc>.allocate(capacity: batch)

    /// `newFlows` is told when connections wait for the name of their application.
    init(rules: NetworkRules, newFlows: @escaping @Sendable () -> Void) throws {
        // Older hosts may refuse a program without root; that was never tried.
        guard #available(macOS 26, *) else { throw ViyError(.badRequest, "Network control needs macOS 26 or later on this Mac.", hint: "Start the VM without it.") }
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &ends) == 0 else { throw Self.failed("no socket: \(String(cString: strerror(errno)))") }
        for e in ends {
            var send: Int32 = 1 << 20, receive: Int32 = 4 << 20
            setsockopt(e, SOL_SOCKET, SO_SNDBUF, &send, 4); setsockopt(e, SOL_SOCKET, SO_RCVBUF, &receive, 4)
            _ = fcntl(e, F_SETFD, FD_CLOEXEC)
        }
        fd = ends[1]
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        attachment = VZFileHandleNetworkDeviceAttachment(fileHandle: FileHandle(fileDescriptor: ends[0], closeOnDealloc: true))
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        self.newFlows = newFlows
        engine.set(rules)
        engine.send = { [unowned self] way, f in way == .out ? toNetwork(f) : toGuest(f) }
        timer.setEventHandler { [unowned self] in timerAt = .infinity; settle() }
        timer.schedule(deadline: .distantFuture); timer.activate()
        try connect()

        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler { [unowned self] in fromGuest() }
        s.activate(); source = s
    }

    private static func failed(_ why: String) -> ViyError { ViyError(.vmFailed, "Network control did not start: \(why).", hint: "Start the VM without it.") }

    private func connect() throws {
        let wish = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(wish, vmnet_operation_mode_key, UInt64(operating_modes_t.VMNET_SHARED_MODE.rawValue))
        let done = DispatchSemaphore(value: 0)
        final class Answer: @unchecked Sendable { var status = vmnet_return_t.VMNET_FAILURE, router: String? }
        let answer = Answer()
        // Not on our queue: this thread waits.
        let i = vmnet_start_interface(wish, .global(qos: .userInitiated)) { status, about in
            answer.status = status
            answer.router = about.flatMap { xpc_dictionary_get_string($0, vmnet_start_address_key) }.map { String(cString: $0) }
            done.signal()
        }
        guard done.wait(timeout: .now() + 15) == .success, answer.status == .VMNET_SUCCESS, let i else { throw Self.failed("vmnet answered \(answer.status.rawValue)") }
        interface = i
        engine.router = answer.router.flatMap(IPAddress.init)
        vmnet_interface_set_event_callback(i, .VMNET_INTERFACE_PACKETS_AVAILABLE, queue) { [unowned self] _, _ in fromNetwork() }
    }

    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func fromGuest() {
        // Not all at once, so that the other way has its turn.
        for _ in 0..<256 {
            let n = recv(fd, buffers, Self.size, 0)
            guard n > 0 else { break }
            engine.take(.out, UnsafeRawBufferPointer(start: buffers, count: n), now: Self.now)
        }
        settle()
    }

    private func fromNetwork() {
        guard let interface else { return }
        for _ in 0..<8 {
            for i in 0..<Self.batch {
                vectors[i] = iovec(iov_base: buffers + i * Self.size, iov_len: Self.size)
                packets[i] = vmpktdesc(vm_pkt_size: Self.size, vm_pkt_iov: vectors + i, vm_pkt_iovcnt: 1, vm_flags: 0)
            }
            var count = Int32(Self.batch)
            guard vmnet_read(interface, packets, &count) == .VMNET_SUCCESS, count > 0 else { break }
            let now = Self.now
            for i in 0..<Int(count) { engine.take(.back, UnsafeRawBufferPointer(start: buffers + i * Self.size, count: packets[i].vm_pkt_size), now: now) }
            if count < Self.batch { settle(); return }
            settle()
        }
        // More is there, and no new event would tell.
        queue.async { [weak self] in self?.fromNetwork() }
    }

    private func toGuest(_ f: UnsafeRawBufferPointer) { if send(fd, f.baseAddress, f.count, 0) != f.count { engine.lost() } }
    private func toNetwork(_ f: UnsafeRawBufferPointer) {
        guard let interface else { return }
        var v = iovec(iov_base: UnsafeMutableRawPointer(mutating: f.baseAddress), iov_len: f.count), count: Int32 = 1
        let status = withUnsafeMutablePointer(to: &v) { v in
            var p = vmpktdesc(vm_pkt_size: f.count, vm_pkt_iov: v, vm_pkt_iovcnt: 1, vm_flags: 0)
            return vmnet_write(interface, &p, &count)
        }
        if status != .VMNET_SUCCESS || count != 1 { engine.lost() }
    }

    /// After every look at the engine: sends what is due, and sets the clock for the rest.
    private func settle() {
        let next = engine.run(now: Self.now) ?? .infinity
        if next != timerAt {
            timerAt = next
            timer.schedule(deadline: next == .infinity ? .distantFuture : DispatchTime(uptimeNanoseconds: UInt64(next * 1e9)), leeway: .microseconds(200))
        }
        // Once for each new one, not with every packet until somebody has asked.
        if let id = engine.unowned.last?.id, id != told { told = id; newFlows() }
    }

    func ask<T>(_ job: (NetworkEngine, Double) throws -> T) rethrows -> T { try queue.sync { defer { settle() }; return try job(engine, Self.now) } }

    /// The end of the VM.
    func close() {
        queue.sync {
            source?.cancel(); source = nil; timer.cancel()
            _ = try? engine.stopCapture()
            guard let i = interface else { return }
            interface = nil
            vmnet_interface_set_event_callback(i, .VMNET_INTERFACE_PACKETS_AVAILABLE, nil, nil)
            vmnet_stop_interface(i, .global()) { _ in }
        }
    }
}
