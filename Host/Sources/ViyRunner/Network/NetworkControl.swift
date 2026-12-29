import Foundation
import Virtualization
import ViyCore
import ViyNetwork
import ViyProtocol

/// The network of a VM that was started with network control.
@MainActor final class NetworkControl {
    private let relay: Relay
    private(set) var rules: NetworkRules
    private let guest: GuestHub
    var attachment: VZNetworkDeviceAttachment { relay.attachment }
    private var asking = 0
    /// Connections from before the guest tools were there.
    private var early: [(id: Int, port: PortOwner.Port)] = []

    static let off = ViyError(.networkControlOff, "This VM runs without network control.", hint: "Stop it and start it with: viy start <vm> --net")

    init(rules: NetworkRules, guest: GuestHub) throws {
        self.rules = rules; self.guest = guest
        // Set before any frame comes: the VM does not run yet.
        let box = Box()
        relay = try Relay(rules: rules) { Task { @MainActor in box.control?.nameApplications() } }
        box.control = self
    }
    @MainActor private final class Box { weak var control: NetworkControl?; nonisolated init() {} }

    func status() -> NetworkStatus {
        var s = relay.ask { $0.status(now: $1) }
        if let root = guest.parts[.root], !root.hello.capabilities.contains(.ports) { s.oldTools = true }
        return s
    }
    func set(_ c: NetworkChange) throws -> NetworkStatus {
        rules = try rules.applying(c)
        relay.ask { [rules] e, _ in e.set(rules) }
        return status()
    }
    func log(_ r: NetworkLogRequest) throws -> NetworkLogPage { try relay.ask { try $0.page(r, now: $1) } }
    var cursor: String { relay.ask { e, _ in e.cursor } }
    func find(_ c: WaitCondition, since: String) throws -> WaitFound? {
        try relay.ask { e, _ in
            if c.kind == .lookup { return try e.lookup(to: c.host!, since: since).map { WaitFound(condition: 0, lookup: $0) } }
            return try e.connection(to: c.host!, since: since) { r in c.app.map { Waiter.same(r.app, $0) } ?? true }.map { WaitFound(condition: 0, connection: $0) }
        }
    }

    func startCapture(_ path: String?, vm: VMBundle) throws -> NetworkCapture {
        let url: URL
        if let path {
            guard path.hasPrefix("/") else { throw ViyError(.badRequest, "path must be a whole path on this Mac.") }
            url = URL(filePath: path)
            guard url.pathExtension.lowercased() == "pcap" else { throw ViyError(.badRequest, "The file has to end in .pcap.") }
        } else {
            let folder = vm.url.deletingLastPathComponent().deletingLastPathComponent().appending(path: "recordings"), f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            url = folder.appending(path: "\(vm.name) \(f.string(from: Date())).pcap")
        }
        return try relay.ask { e, _ in try e.startCapture(url) }
    }
    func stopCapture() throws -> NetworkCapture { try relay.ask { e, _ in try e.stopCapture() } }
    func close() { relay.close() }

    /// Asks the guest while the connections still exist. One question at a time; what comes meanwhile goes into the next.
    func nameApplications() {
        // A few at once: a short connection is over before the answer about the ones before it has come.
        guard asking < 4 else { return }
        guard let root = guest.parts[.root] else { early = (early + relay.ask { e, _ in e.takeUnowned() }).suffix(1000); return }
        guard root.hello.capabilities.contains(.ports) else { _ = relay.ask { e, _ in e.takeUnowned() }; early = []; return }
        let new = relay.ask { e, _ in e.takeUnowned() }, old = early
        early = []
        for batch in [new, old] where !batch.isEmpty {
            asking += 1
            Task {
                if let a: [PortOwner] = try? await root.call("net.owners", JSONValue(encoding: PortOwnersRequest(ports: batch.map(\.port))), timeout: 3).decode() {
                    let owners = Dictionary(a.map { ($0.port, $0.app) }, uniquingKeysWith: { x, _ in x })
                    relay.ask { e, _ in for n in batch { if let app = owners[n.port] { e.own(n.id, app) } } }
                }
                asking -= 1
                // Those that came while four were being asked about.
                nameApplications()
            }
        }
    }
}

struct CaptureRequest: Codable { var path: String? }
