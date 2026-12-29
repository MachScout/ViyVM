import Foundation
import ViyProtocol

/// One thing that a request needs, to be held against the rules.
public struct Need: Equatable, Sendable {
    public var kind: PolicyKind
    /// All names of the account.
    public var accounts: [String]?
    /// For an account that the agent has typed: where. Nil for the password of the VM's user that ViyVM types itself in System Settings.
    public var place: Place?
    public var file: FileUse?
    public enum Place: Equatable, Sendable {
        /// As `AccountPlace.key` tells it.
        case at(String)
        /// Nobody has looked yet, or it can't be told. No answer of before is about it.
        case unknown
    }
    public init(_ kind: PolicyKind, accounts: [String]? = nil, place: Place? = nil, file: FileUse? = nil) { self.kind = kind; self.accounts = accounts; self.place = place; self.file = file }
    public static func file(_ path: String, writes: Bool, replaces: Bool = false) -> Need { Need(.files, file: FileUse(path, writes: writes, replaces: replaces)) }
}

/// Which rules a request falls under. Every method of the runner has its place here; a test finds those that have none.
public enum Sorting {
    /// They only look, or end something that was only looking. A film without a path goes into the folder of ViyVM, under a name of its own.
    public static let looks: Set = ["vm.state", "vm.changes", "vm.events", "vm.ip", "vm.wait_for", "vm.elements", "vm.screenshot", "vm.net", "vm.net_log", "vm.show", "vm.hide", "vm.show_events", "vm.record_stop", "vm.net_capture_stop",
                                    "vm.journal", "vm.conditions", "vm.system_mark", "vm.system_marks", "vm.system_changes", "vm.update_status", "vm.update_progress"]

    static let acts: [String: @Sendable (JSONValue) -> [Need]] = [
        "vm.input": { _ in [Need(.input)] }, "vm.element_action": { _ in [Need(.input)] },
        "vm.exec": command, "vm.exec_start": command, "vm.exec_secret": command, "vm.exec_root": command,
        "vm.exec_look": { $0["stop"]?.bool == true ? [Need(.commands)] : [] },
        "vm.copy": { p in
            guard let r: CopyRequest = try? p.decode() else { return [Need(.files)] }
            return [.file(r.hostPath, writes: r.direction == .fromVM, replaces: r.replace == true)]
        },
        "vm.record_start": { written($0) },
        HostFileRequest.method: { p in p["path"]?.string.map { [.file($0, writes: true)] } ?? [Need(.files)] },
        "vm.type_credential": { [Need(.accounts, accounts: [$0["account"]?.string ?? ""], place: .unknown)] },
        "vm.net_set": { _ in [Need(.network)] },
        "vm.net_capture_start": { [Need(.network)] + written($0) },
        "vm.permission": { _ in [Need(.permissions)] + password }, "vm.request_accessibility": { _ in [Need(.permissions)] },
        "vm.apply_settings": { _ in [Need(.system)] }, "vm.conditions_set": { _ in [Need(.system)] }, "vm.update_channel": { _ in [Need(.system)] }, "vm.update_install": { _ in [Need(.system)] + password },
        "vm.update_tools": { p in [Need(.system)] + (p["path"]?.string.map { [.file($0, writes: false)] } ?? []) },
        "vm.stop": { _ in [Need(.power)] }, "vm.pause": { _ in [Need(.power)] }, "vm.resume": { _ in [Need(.power)] },
    ]

    /// The request says itself for whom the command runs: an older or a made-up client may use any of the three methods.
    private static func command(_ p: JSONValue) -> [Need] { [Need(p["root"]?.bool == true ? .root : .commands)] }
    /// macOS asks for the password of its user there, and ViyVM types it. A rule about that account holds however it comes to be typed.
    private static let password = [Need(.accounts, accounts: ["macos"])]
    private static func written(_ p: JSONValue) -> [Need] { p["path"]?.string.map { [.file($0, writes: true, replaces: true)] } ?? [] }

    public static func knows(_ method: String) -> Bool { looks.contains(method) || acts[method] != nil }

    /// What nobody sorted may do anything, so it counts as a change of the system.
    public static func needs(_ method: String, _ params: JSONValue) -> [Need] {
        if looks.contains(method) { return [] }
        return acts[method]?(params) ?? [Need(.system)]
    }
}

/// Who asks. The name comes from the client itself: this keeps agents and people apart, and is no protection against a program that lies.
public enum Asker {
    private static let people = ["cli-", "test-", "app", "driver", "viy"]
    /// Whether the rules hold for this client. Who is not known counts as an agent.
    public static func isJudged(_ client: String) -> Bool { !people.contains { $0.hasSuffix("-") ? client.hasPrefix($0) : client == $0 || client.hasPrefix($0 + "-") } }
}
