import Foundation
import ViyCore
import ViyProtocol

/// The journal of a running VM: what clients asked for, and when a person took control.
@MainActor final class RunnerJournal {
    private let file: Journal, home: Home?
    init(_ file: Journal, home: Home? = nil) { self.file = file; self.home = home }

    convenience init(_ vm: VMBundle, home: Home) { self.init(Journal(JournalHead(.vm, viy: viyVersion, vm: vm.name, image: vm.meta.origin, os: vm.meta.os), home: home), home: home) }

    /// Asked several times a second by clients that only want to know whether something is new.
    private static let polled: Set = ["vm.state", "vm.ip", "vm.events", "vm.changes", "vm.net", "vm.net_log", "vm.show", "vm.hide", "vm.show_events", "vm.journal"]

    /// Tests look at the screen up to ten times a second, so of them only what they do and wait for is kept.
    static func keeps(_ r: Request, client: String) -> Bool {
        if Control.acts(r) || ["vm.stop", "vm.wait_for", "vm.copy"].contains(r.method) { return true }
        return !polled.contains(r.method) && !r.method.hasPrefix("debug.") && !client.hasPrefix("test-")
    }

    /// `params` and the answer have to be cleaned of known values before.
    func add(_ r: Request, params: JSONValue, client: String, since began: Date, result: JSONValue? = nil, error: (any Error)? = nil, hits: HitLog? = nil) {
        guard Self.keeps(r, client: client) else { return }
        var p = InputAction.told(params)
        if case .object(var o) = p {
            o["person"] = nil
            if r.method == "vm.exec_secret" { o["command"] = .array(DebugRun.told(try? o["command"]?.decode()).map(JSONValue.string)); o["shell"] = nil }
            p = .object(o)
        }
        let e = error.map { $0 as? ViyError ?? ViyError($0 is DecodingError ? .badRequest : .internalError, "\($0)") }
        file.add(JournalEntry(time: began.timeIntervalSince1970, seconds: Date().timeIntervalSince(began), client: r.params["person"]?.bool == true ? "person" : client,
                              action: r.method, params: p.shortened(text: 4000, items: 200), result: result?.shortened(text: 500, items: 50), error: e,
                              hits: hits.flatMap { $0.hits.isEmpty ? nil : $0.hits }, done: e != nil && r.method == "vm.input" ? hits?.done : nil))
    }

    func add(_ entry: JournalEntry) { file.add(entry) }

    func person(_ action: String) { file.add(JournalEntry(time: Date().timeIntervalSince1970, client: "person", action: action)) }

    /// Everything in this run but what tests did.
    func page(for client: String) throws -> JournalPage {
        guard let f = try file.read() else { throw ViyError(.badRequest, "Nothing was done in this VM since its start.") }
        return JournalPage(head: f.head, entries: try f.entries().filter { !$0.client.hasPrefix("test-") }, you: client, earlier: home?.runs(before: f))
    }

    /// Before the process ends.
    func end(_ error: ViyError?) { file.add(JournalEntry(time: Date().timeIntervalSince1970, client: "viy", action: "end", error: error)); file.flush() }
}
