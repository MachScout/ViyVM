import Foundation
import ViyProtocol

/// Which programs have which ports. Only root sees the sockets of all users.
public enum PortOwners {
    /// `nettop` answers with what that program prints: applications on Apple's newer network code have no sockets, and it
    /// knows them too. It is asked only about what is missing, because it takes longer.
    public static func find(_ ports: [PortOwner.Port], nettop: () -> String) -> [PortOwner] {
        let known = sockets(ports), rest = Set(ports).subtracting(known.map(\.port))
        return rest.isEmpty ? known : known + parse(nettop()).filter { rest.contains($0.key) }.map { PortOwner(port: $0.key, app: application($0.value)) }
    }
    public static let nettopArguments = ["/usr/bin/nettop", "-L", "1", "-n", "-x", "-J", "state"]

    /// `Safari.630,,` and under it `tcp4 192.168.64.22:61705<->17.253.39.146:443,Established,`; with IPv6 the port follows a dot.
    static func parse(_ text: String) -> [PortOwner.Port: pid_t] {
        var out: [PortOwner.Port: pid_t] = [:], pid: pid_t?
        for line in text.split(separator: "\n") {
            let word = line.prefix { $0 != "," }
            // tcp4, udp6, and quic4 for HTTP/3, which is UDP.
            guard let ends = word.range(of: "<->"), let kind = word.firstIndex(where: \.isNumber), word[..<kind].allSatisfy(\.isLetter) else { pid = word.split(separator: ".").last.flatMap { pid_t($0) }; continue }
            let own = word[..<ends.lowerBound], v6 = word[kind] == "6"
            if let pid, let port = own.split(separator: v6 ? "." : ":").last.flatMap({ Int($0) }) { out[.init(proto: word.hasPrefix("tcp") ? "tcp" : "udp", port: port)] = pid }
        }
        return out
    }

    private static func sockets(_ ports: [PortOwner.Port]) -> [PortOwner] {
        var wanted = Set(ports), out: [PortOwner] = []
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        // The newest first: a new connection is most likely theirs.
        for pid in pids.prefix(max(0, n)).sorted(by: >) where pid > 0 {
            if wanted.isEmpty { break }
            let found = self.ports(of: pid).intersection(wanted)
            guard !found.isEmpty else { continue }
            let app = application(pid)
            out += found.map { PortOwner(port: $0, app: app) }
            wanted.subtract(found)
        }
        return out
    }

    static func ports(of pid: pid_t) -> Set<PortOwner.Port> {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / MemoryLayout<proc_fdinfo>.stride + 8)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        var out: Set<PortOwner.Port> = []
        for f in fds.prefix(Int(max(0, got)) / MemoryLayout<proc_fdinfo>.stride) where f.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo()
            guard proc_pidfdinfo(pid, f.proc_fd, PROC_PIDFDSOCKETINFO, &s, Int32(MemoryLayout<socket_fdinfo>.size)) > 0 else { continue }
            switch Int(s.psi.soi_kind) {
            case Int(SOCKINFO_TCP): out.insert(.init(proto: "tcp", port: port(s.psi.soi_proto.pri_tcp.tcpsi_ini)))
            case Int(SOCKINFO_IN) where s.psi.soi_protocol == IPPROTO_UDP: out.insert(.init(proto: "udp", port: port(s.psi.soi_proto.pri_in)))
            default: break
            }
        }
        return out
    }
    /// The kernel gives it in the order of the network.
    private static func port(_ i: in_sockinfo) -> Int { Int(UInt16(truncatingIfNeeded: i.insi_lport).byteSwapped) }

    /// Safari and others leave the network to a service of the system: then the application behind it is meant.
    static func application(_ pid: pid_t) -> AppInfo {
        let own = SecureInput.owner(pid), path = SecureInput.path(pid)
        guard path.contains(".xpc/"), let real = responsible?(pid), real > 0, real != pid else { return own }
        return SecureInput.owner(real)
    }
    private static let responsible: (@convention(c) (pid_t) -> pid_t)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }
}
