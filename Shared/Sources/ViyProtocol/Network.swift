import Foundation

/// What is done to the network of a VM that was started with network control.
public struct NetworkRules: Codable, Equatable, Sendable {
    /// The cable is out.
    public var offline = false
    /// Milliseconds added each way.
    public var delay = 0.0
    /// Percent of the packets lost each way.
    public var loss = 0.0
    /// Kilobits a second; nil is no limit.
    public var down, up: Int?
    /// Milliseconds added to every answer of DNS, and percent of its questions lost.
    public var dnsDelay = 0.0, dnsLoss = 0.0
    /// Close the known ways to encrypted DNS, so that names are asked for in the open.
    public var forcePlainDNS = false
    public var block: [BlockRule] = []
    public var dns: [DNSRule] = []
    public init() {}
    public var isEmpty: Bool { self == NetworkRules() }

    /// One line, for people and models.
    public var summary: String {
        if isEmpty { return "no rules" }
        func n(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : "\(v)" }
        var out: [String] = []
        if offline { out.append("offline") }
        if delay > 0 { out.append("delay \(n(delay)) ms") }
        if loss > 0 { out.append("loss \(n(loss)) %") }
        if let down { out.append("down \(down) kbit/s") }
        if let up { out.append("up \(up) kbit/s") }
        if dnsDelay > 0 { out.append("DNS delay \(n(dnsDelay)) ms") }
        if dnsLoss > 0 { out.append("DNS loss \(n(dnsLoss)) %") }
        if forcePlainDNS { out.append("plain DNS only") }
        if !block.isEmpty { out.append("blocked servers: \(block.count)") }
        if !dns.isEmpty { out.append("DNS rules: \(dns.count)") }
        return out.joined(separator: ", ")
    }
}

public struct BlockRule: Codable, Equatable, Sendable {
    public enum How: String, Codable, Sendable, CaseIterable { case drop, refuse }
    /// `api.example.com`, `*.example.com`, an address, or a network such as 10.0.0.0/8.
    public var host: String
    public var port: Int?
    /// `refuse` without it: the application learns at once. `drop` lets it wait.
    public var how: How?
    public init(host: String, port: Int? = nil, how: How? = nil) { self.host = host; self.port = port; self.how = how }
}

public struct DNSRule: Codable, Equatable, Sendable {
    public enum Answer: String, Codable, Sendable, CaseIterable { case notFound = "not_found", refused, none, addresses }
    /// `api.example.com` or `*.example.com`.
    public var name: String
    public var answer: Answer
    public var addresses: [String]?
    public init(name: String, answer: Answer, addresses: [String]? = nil) { self.name = name; self.answer = answer; self.addresses = addresses }
}

public enum NetworkPreset: String, Codable, Sendable, CaseIterable {
    case threeG = "3g", edge, badWifi = "bad-wifi", slow
    public var delay: Double { switch self { case .threeG: 100; case .edge: 400; case .badWifi: 40; case .slow: 50 } }
    public var loss: Double { self == .badWifi ? 8 : 0 }
    public var down: Int? { switch self { case .threeG: 780; case .edge: 240; case .badWifi: nil; case .slow: 1000 } }
    public var up: Int? { switch self { case .threeG: 330; case .edge: 200; case .badWifi: nil; case .slow: 500 } }
}

/// A change of the rules; what is nil stays as it is.
public struct NetworkChange: Codable, Equatable, Sendable {
    /// Forget all rules first.
    public var reset: Bool?
    /// Sets delay, loss, down and up.
    public var preset: NetworkPreset?
    public var offline: Bool?
    public var delay, loss: Double?
    /// 0 takes the limit away.
    public var down, up: Int?
    public var dnsDelay, dnsLoss: Double?
    public var forcePlainDNS: Bool?
    /// Added; a rule for the same host and port is replaced.
    public var block: [BlockRule]?
    /// Added; a rule for the same name is replaced.
    public var dns: [DNSRule]?
    /// Hosts and names whose rules go away.
    public var remove: [String]?
    public init() {}
}

/// A date that is text in JSON, as in events.
@propertyWrapper public struct ISODate: Codable, Equatable, Sendable {
    public var wrappedValue: Date
    public init(wrappedValue: Date) { self.wrappedValue = wrappedValue }
    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    public init(from decoder: any Decoder) throws { wrappedValue = try Date(decoder.singleValueContainer().decode(String.self), strategy: Self.format) }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(wrappedValue.formatted(Self.format)) }
}

/// One connection of the VM, or a conversation over UDP.
public struct NetworkConnection: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case connecting, open, closed, refused, reset, noAnswer = "no_answer", blocked }
    public var id: Int
    public var proto: String
    /// Name of the server when it is known: from TLS or HTTP, else from the DNS answer with this address.
    public var host: String?
    public var address: String
    public var port: Int
    /// Nil when the guest tools could not tell in time.
    public var app: AppInfo?
    @ISODate public var began: Date
    /// Seconds: until now, or until it ended.
    public var seconds: Double
    /// Milliseconds until the server answered.
    public var connect: Double?
    public var state: State
    /// Bytes of content sent and received.
    public var sent, received: Int
    public init(id: Int, proto: String, host: String? = nil, address: String, port: Int, app: AppInfo? = nil, began: Date, seconds: Double = 0, connect: Double? = nil, state: State, sent: Int = 0, received: Int = 0) {
        self.id = id; self.proto = proto; self.host = host; self.address = address; self.port = port; self.app = app; self.began = began
        self.seconds = seconds; self.connect = connect; self.state = state; self.sent = sent; self.received = received
    }
}

/// One question to DNS.
public struct NetworkLookup: Codable, Equatable, Sendable {
    public var id: Int
    public var name, type: String
    @ISODate public var began: Date
    /// Milliseconds until the answer.
    public var took: Double?
    /// `ok`, `not_found`, `refused`, `failed`, `no_answer`, `waiting`.
    public var result: String
    public var answers: [String]
    /// A rule answered or stopped it, not the server.
    public var byRule: Bool
    public init(id: Int, name: String, type: String, began: Date, took: Double? = nil, result: String = "waiting", answers: [String] = [], byRule: Bool = false) {
        self.id = id; self.name = name; self.type = type; self.began = began; self.took = took; self.result = result; self.answers = answers; self.byRule = byRule
    }
}

public struct NetworkLogRequest: Codable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case connections, lookups }
    /// Cursor of an earlier answer: only what is new or changed since. Without it the latest.
    public var since: String?
    /// Both without it.
    public var kind: Kind?
    /// A name, `*.name` or an address.
    public var host: String?
    public var limit: Int?
    public init(since: String? = nil, kind: Kind? = nil, host: String? = nil, limit: Int? = nil) { self.since = since; self.kind = kind; self.host = host; self.limit = limit }
}

public struct NetworkLogPage: Codable, Sendable {
    public var connections: [NetworkConnection]
    public var lookups: [NetworkLookup]
    public var cursor: String
    /// More after this page.
    public var remaining: Int
    /// Something between the cursor and this page is gone from the log.
    public var gap: Bool?
    public init(connections: [NetworkConnection], lookups: [NetworkLookup], cursor: String, remaining: Int, gap: Bool? = nil) { self.connections = connections; self.lookups = lookups; self.cursor = cursor; self.remaining = remaining; self.gap = gap }
}

public struct NetworkCapture: Codable, Equatable, Sendable {
    public var path: String
    public var packets, bytes: Int
    /// The file has reached its limit.
    public var full: Bool?
    public init(path: String, packets: Int = 0, bytes: Int = 0, full: Bool? = nil) { self.path = path; self.packets = packets; self.bytes = bytes; self.full = full }
}

/// Answer of `vm.net` and `vm.net_set`.
public struct NetworkStatus: Codable, Equatable, Sendable {
    public var rules: NetworkRules
    /// Connections open now, and lookups since the start.
    public var open, lookups: Int
    public var capture: NetworkCapture?
    /// Packets that this Mac could not take in time; they were not lost by a rule.
    public var overflow: Int
    /// The guest tools are too old to name applications.
    public var oldTools: Bool?
    public init(rules: NetworkRules, open: Int, lookups: Int, capture: NetworkCapture? = nil, overflow: Int = 0) { self.rules = rules; self.open = open; self.lookups = lookups; self.capture = capture; self.overflow = overflow }
}

/// `net.owners` of the daemon: which program has a port of the VM.
public struct PortOwnersRequest: Codable, Sendable {
    public var ports: [PortOwner.Port]
    public init(ports: [PortOwner.Port]) { self.ports = ports }
}
public struct PortOwner: Codable, Equatable, Sendable {
    public struct Port: Codable, Hashable, Sendable { public var proto: String; public var port: Int; public init(proto: String, port: Int) { self.proto = proto; self.port = port } }
    public var port: Port
    public var app: AppInfo
    public init(port: Port, app: AppInfo) { self.port = port; self.app = app }
}

extension ViyError.Code { public static let networkControlOff = Self(rawValue: "network_control_off") }
extension Capability { public static let ports = Capability(rawValue: "net.owners.v1") }
