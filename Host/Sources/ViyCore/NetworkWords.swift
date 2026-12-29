import ViyProtocol

/// How ViyVM.app and the window of a VM name the state of its network.
extension NetworkPreset {
    public var words: String { switch self { case .threeG: "3G"; case .edge: "EDGE"; case .badWifi: tr("Bad Wi-Fi"); case .slow: tr("Slow network") } }
    public var help: String {
        [delay > 0 ? tr("delay of %1 ms each way", Int(delay)) : nil, loss > 0 ? tr("%1 % lost", Int(loss)) : nil, down.map { tr("up to %1 kbit/s", $0) }].compactMap { $0 }.joined(separator: ", ")
    }
    /// The one whose delay, loss and speed these rules have.
    public static func of(_ r: NetworkRules) -> NetworkPreset? { allCases.first { $0.delay == r.delay && $0.loss == r.loss && $0.down == r.down && $0.up == r.up } }
}

extension NetworkRules {
    public var hasUsualSpeed: Bool { delay == 0 && loss == 0 && down == nil && up == nil }
    /// Nil when nothing is done to the network.
    public var words: String? {
        if offline { return tr("No network") }
        var out: [String] = []
        if !hasUsualSpeed { out.append(NetworkPreset.of(self)?.words ?? tr("Changed speed")) }
        let n = block.count + dns.count + (forcePlainDNS ? 1 : 0) + (dnsDelay > 0 || dnsLoss > 0 ? 1 : 0)
        if n > 0 { out.append(tr("rules: %1", n)) }
        return out.isEmpty ? nil : out.joined(separator: " · ")
    }
}
