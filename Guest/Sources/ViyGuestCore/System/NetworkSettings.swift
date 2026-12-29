import Foundation
import ViyProtocol

enum NetworkSettings {
    /// What System Settings shows for each network service, from the file behind it. Names and passwords of accounts in it are not looked at.
    @Sendable static func services(_ s: SystemSource) throws -> [SystemItem] {
        guard let p = s.plist("/Library/Preferences/SystemConfiguration/preferences.plist"), let all = p["NetworkServices"] as? [String: [String: Any]] else { throw Unreadable("the network settings can't be read") }
        return all.sorted { $0.key < $1.key }.map { id, v in
            func part(_ k: String) -> [String: Any] { v[k] as? [String: Any] ?? [:] }
            func words(_ k: String, _ of: [String: Any]) -> String? { (of[k] as? [String]).flatMap { $0.isEmpty ? nil : $0.joined(separator: " ") } }
            let dns = part("DNS"), proxies = part("Proxies"), four = part("IPv4")
            func isOn(_ k: String) -> Bool { (proxies[k] as? NSNumber)?.intValue == 1 }
            let used = [("HTTP", "http"), ("HTTPS", "https"), ("SOCKS", "socks")].compactMap { k, word in isOn(k + "Enable") ? "\(word) \(proxies[k + "Proxy"] as? String ?? "?"):\((proxies[k + "Port"] as? NSNumber)?.intValue ?? 0)" : nil }
                + (isOn("ProxyAutoConfigEnable") ? ["script \(proxies["ProxyAutoConfigURLString"] as? String ?? "?")"] : []) + (isOn("ProxyAutoDiscoveryEnable") ? ["found by itself"] : [])
            return SystemItem(v["UserDefinedName"] as? String ?? id, ["interface": part("Interface")["DeviceName"] as? String ?? part("Interface")["Type"] as? String, "dns": words("ServerAddresses", dns), "search": words("SearchDomains", dns),
                                                                      "proxies": used.isEmpty ? nil : used.joined(separator: ", "), "address": four["ConfigMethod"] as? String == "Manual" ? words("Addresses", four) : (four["ConfigMethod"] as? String)?.lowercased(),
                                                                      "switched off": (v["__INACTIVE__"] as? NSNumber)?.boolValue == true ? "yes" : nil])
        }
    }

    /// Filters, VPNs and the like of applications. macOS has no command that shows them all; this is where it keeps them, seen on 27.4.
    @Sendable static func extensions(_ s: SystemSource) throws -> [SystemItem] {
        // Without any there is no file yet.
        guard let data = s.file("/Library/Preferences/com.apple.networkextension.plist") else { return [] }
        return try extensions(data)
    }

    /// One settings object; only what is asked for is ever read out of the file.
    @objc(ViyNEConfiguration) private final class Configuration: NSObject, NSCoding {
        var name: String?, app: String?, parts: [(kind: String, part: Part)] = []
        static let kinds = [("ContentFilter", "filter"), ("VPN", "vpn"), ("AppVPN", "vpn for applications"), ("DNSProxy", "dns proxy"), ("DNSSettings", "dns settings"), ("Relay", "relay"), ("URLFilter", "url filter")]
        init?(coder c: NSCoder) {
            name = c.decodeObject(forKey: "Name") as? String; app = c.decodeObject(forKey: "Application") as? String
            for (key, kind) in Self.kinds { if let p = c.decodeObject(forKey: key) as? Part { parts.append((kind, p)) } }
        }
        func encode(with coder: NSCoder) {}
    }
    @objc(ViyNEPart) private final class Part: NSObject, NSCoding {
        var enabled: Bool, provider: String?
        init?(coder c: NSCoder) {
            enabled = c.containsValue(forKey: "Enabled") && c.decodeBool(forKey: "Enabled")
            provider = (c.decodeObject(forKey: "Provider") as? Provider)?.id
        }
        func encode(with coder: NSCoder) {}
    }
    @objc(ViyNEProvider) private final class Provider: NSObject, NSCoding {
        var id: String?
        init?(coder c: NSCoder) { id = (c.decodeObject(forKey: "DataProviderBundleIdentifier") ?? c.decodeObject(forKey: "PacketProviderBundleIdentifier")) as? String }
        func encode(with coder: NSCoder) {}
    }

    static func extensions(_ data: Data) throws -> [SystemItem] {
        guard let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], let top = p["$top"] as? [String: Any], let r = try? NSKeyedUnarchiver(forReadingFrom: data) else { throw Unreadable("the settings of network extensions have an unknown form") }
        r.requiresSecureCoding = false
        r.decodingFailurePolicy = .setErrorAndReturn
        r.setClass(Configuration.self, forClassName: "NEConfiguration"); r.setClass(Provider.self, forClassName: "NEFilterProviderConfiguration")
        for c in ["NEContentFilter", "NEVPN", "NEVPNApp", "NEDNSProxy", "NEDNSSettingsBundle", "NERelay", "NERelayConfiguration", "NEURLFilter"] { r.setClass(Part.self, forClassName: c) }
        var out: [SystemItem] = []
        for key in top.keys.sorted() where UUID(uuidString: key) != nil {
            guard let c = r.decodeObject(forKey: key) as? Configuration else { continue }
            // Those of macOS: its firewall, and what System Settings allows applications in the network.
            if c.app?.hasPrefix("com.apple.") == true || c.name?.hasPrefix("com.apple.") == true { continue }
            for (kind, part) in c.parts {
                out.append(SystemItem("\(kind) \(c.app ?? c.name ?? key)" + (kind == "vpn" ? " \"\(c.name ?? "")\"" : ""), ["name": c.name, "extension": part.provider, "enabled": part.enabled ? "yes" : "no"]))
            }
        }
        return out
    }
}

/// TCP ports that somebody listens on, and UDP ports of software that is not from Apple: macOS opens those by dozens.
enum ListeningPorts {
    /// From here on macOS gives out numbers by itself, others each time.
    static let changing = 49152

    /// Of all programs, or of one process.
    static func read(of one: pid_t? = nil) -> [SystemItem] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64), out: [String: SystemItem] = [:]
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        for pid in one.map({ [$0] }) ?? pids.prefix(max(0, n)).sorted() where pid > 0 {
            for (proto, address, port) in sockets(pid) { if let i = item(proto, address, port, program: SecureInput.path(pid)) { out[i.id] = out[i.id] ?? i } }
        }
        return out.values.sorted { $0.id < $1.id }
    }

    static func item(_ proto: String, _ address: String, _ port: Int, program: String) -> SystemItem? {
        let own = isOfMacOS(program)
        // The printing system runs only while somebody asks for printers.
        if own, proto == "udp" || port >= changing || program == "/usr/sbin/cupsd" { return nil }
        // With a number that is another one after each start, only the program is worth telling; asking a DNS server also takes such a UDP port.
        if port >= changing { return proto == "udp" ? nil : SystemItem("tcp \(address):any \(program)", ["program": program]) }
        return SystemItem("\(proto) \(address):\(port)", ["program": program.isEmpty ? "?" : program])
    }

    private static func sockets(_ pid: pid_t) -> [(String, String, Int)] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / MemoryLayout<proc_fdinfo>.stride + 8), out: [(String, String, Int)] = []
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        for f in fds.prefix(Int(max(0, got)) / MemoryLayout<proc_fdinfo>.stride) where f.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo()
            guard proc_pidfdinfo(pid, f.proc_fd, PROC_PIDFDSOCKETINFO, &s, Int32(MemoryLayout<socket_fdinfo>.size)) > 0 else { continue }
            let i: in_sockinfo, proto: String
            switch Int(s.psi.soi_kind) {
            case Int(SOCKINFO_TCP) where Int(s.psi.soi_proto.pri_tcp.tcpsi_state) == Int(TSI_S_LISTEN): i = s.psi.soi_proto.pri_tcp.tcpsi_ini; proto = "tcp"
            // One that is connected belongs to a conversation and serves nobody.
            case Int(SOCKINFO_IN) where s.psi.soi_protocol == IPPROTO_UDP && s.psi.soi_proto.pri_in.insi_fport == 0: i = s.psi.soi_proto.pri_in; proto = "udp"
            default: continue
            }
            let port = Int(UInt16(truncatingIfNeeded: i.insi_lport).byteSwapped)
            if port > 0 { out.append((proto, address(i), port)) }
        }
        return out
    }
    /// `*` for all.
    private static func address(_ i: in_sockinfo) -> String {
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if Int32(i.insi_vflag) & Int32(INI_IPV4) != 0 {
            var a = i.insi_laddr.ina_46.i46a_addr4
            return a.s_addr == 0 ? "*" : String(cString: inet_ntop(AF_INET, &a, &text, socklen_t(text.count)))
        }
        var a = i.insi_laddr.ina_6
        let word = String(cString: inet_ntop(AF_INET6, &a, &text, socklen_t(text.count)))
        return word == "::" ? "*" : "[\(word)]"
    }
}
