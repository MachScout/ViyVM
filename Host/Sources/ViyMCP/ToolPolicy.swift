import Foundation
import Synchronization
import ViyCore
import ViyProtocol

/// Where the rules for agents are held against a tool. A test finds the tools that have no place here.
enum ToolPolicy {
    /// All that they do is ask the runner of the VM, and it judges each request.
    static let throughRunner: Set = ["vm_state", "vm_screenshot", "vm_input", "vm_elements", "vm_element_action", "vm_changes", "vm_record", "vm_events", "vm_wait_for", "vm_network", "vm_network_log", "vm_network_capture",
                                     "vm_type_credential", "vm_exec", "vm_copy", "vm_permission", "vm_pause", "vm_stop", "vm_update", "vm_conditions", "vm_system_changes", "vm_make_test", "vm_debug_run", "vm_debug_wait"]
    /// Tools with a file of their own that write on this Mac by themselves: the argument with the path. It is judged before they begin.
    static let writes = ["vm_make_test": "file"]
    /// They do something by themselves, and ask `VMAccess.allow` before it.
    static let here: Set = ["vm_clone", "vm_start", "vm_delete"]
    /// Tools that build on this Mac: the argument with the project. The rest that they do is judged by the runner.
    static let builds = ["vm_debug_run": "project"]
    static let looks: Set = ["vm_list", "vm_credentials"]
    static func knows(_ tool: String) -> Bool { throughRunner.contains(tool) || here.contains(tool) || looks.contains(tool) }
}

/// Holds the rules for what no runner can judge, because the VM does not run yet or is not there. ViyVM.app asks the person.
final class HomeDesk: Sendable {
    private let home: Home, client: String, patience: Double
    private let record: @Sendable (JournalEntry) -> Void
    /// Brings up what shows the questions; false when there is nothing.
    private let window: @Sendable () -> Bool
    /// About one VM or about new ones. `run`: what was allowed until this server ends. A change of the rules ends both.
    private struct Memory { var run: Set<Grant> = [], refused: Set<String> = [], changed: Double? }
    private let memory = Mutex<[String: Memory]>([:])

    init(_ home: Home, client: String, patience: Double = Question.patience, window: @escaping @Sendable () -> Bool = HomeDesk.openApplication, record: @escaping @Sendable (JournalEntry) -> Void = { _ in }) {
        self.home = home; self.client = client; self.patience = patience; self.window = window; self.record = record
    }

    /// Without the focus: the person may be typing. An application that runs already stays as it is.
    @Sendable static func openApplication() -> Bool {
        guard let app = Programs.application else { return false }
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/open"); p.arguments = ["-g", app.path]
        // Standard output belongs to the MCP client.
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Returns when all of this is allowed. `vm` is nil for a new one, and for one on another Mac, called `far`: then the rules for new VMs hold.
    func pass(_ kinds: [PolicyKind], vm: String?, far: String? = nil, _ what: String) throws { for k in kinds { try pass(Need(k), vm, far, what) } }

    /// A project that is to be built here. The answer proves right before Xcode starts that the path still leads there.
    func passBuild(_ path: String, vm: String?, far: String? = nil) throws -> @Sendable () throws -> Void {
        let place = try HostPath(path)
        try pass(Need(.builds, file: FileUse(path, writes: false)), vm, far, "build \(place.path)")
        return { guard try HostPath(path) == place else { throw PolicyErrors.moved(path) } }
    }

    /// Files of this Mac that go to a VM on another one, or come from there: the runner over there only sees copies of them. The rules for new VMs hold.
    /// The answer proves right before a file is opened that its path still leads where it did.
    @discardableResult
    func passFiles(_ uses: [FileUse], far: String) throws -> @Sendable () throws -> Void {
        let places = try uses.map { f in
            // Before the question: a person may take two minutes, and what they saw is this place.
            let place = try HostPath(f.path)
            try pass(Need(.files, file: f), nil, far, "\(f.writes ? "write" : "read") \(f.path)")
            return (f.path, place)
        }
        return { for (path, place) in places { guard try HostPath(path) == place else { throw PolicyErrors.moved(path) } } }
    }

    private func judge(_ n: Need, _ vm: String?) throws -> Judge.Verdict {
        let p = try home.policy(vm), kept = memory.withLock {
            if let m = $0[vm ?? ""], m.changed == p.changed { return m.run }
            $0[vm ?? ""] = Memory(changed: p.changed); return []
        }
        return try Judge(p, run: n.kind == .builds ? p.untilStop : kept, protected: n.file == nil ? [] : home.protectedPlaces()).judge(n).verdict
    }

    private func pass(_ n: Need, _ vm: String?, _ far: String?, _ what: String) throws {
        let kind = n.kind, path = n.file?.path, at = vm ?? far, wanted: Grant
        switch try judge(n, vm) {
        case .allow: return
        case .deny: decided("deny", by: "viy", kind, at, path); throw PolicyErrors.denied(kind, vm: at, what, folders: path == nil ? [] : try home.policy(vm).folders)
        case .ownFiles: decided("deny", by: "viy", kind, at, path); throw PolicyErrors.ownFiles(path ?? what)
        case .ask(let g): wanted = g
        }
        let same = "\(kind.rawValue) \(what)"
        if memory.withLock({ $0[vm ?? ""]?.refused.contains(same) == true }) { decided("no", by: "viy", kind, at, path); throw PolicyErrors.notApproved(.refusedBefore, what) }
        // What is deleted is gone: there is nothing that an answer for longer could be about. When a VM on another Mac stops is not known here.
        let q = Question(vm: vm, far: far, client: client, program: home.program(of: client), kind: kind, file: n.file, details: what, choices: kind == .delete ? [.once, .no] : kind == .builds && vm == nil ? [.once, .always, .no] : [.once, .run, .always, .no], patience: patience)
        guard let answer = try ask(q, n, what) else { return }
        decided(answer.rawValue, by: "person", kind, at, path)
        switch answer {
        case .no: memory.withLock { _ = $0[vm ?? "", default: Memory()].refused.insert(same) }; throw PolicyErrors.notApproved(.refused, what)
        case .once: break
        case .always where (try? home.changePolicy(vm) { $0.always.insert(wanted) }) != nil: break
        // The VM runs, and its runner takes the answer away with its end.
        case .run where kind == .builds: _ = try home.changePolicy(vm) { $0.untilStop.insert(wanted) }
        case .run, .always: memory.withLock { _ = $0[vm ?? "", default: Memory()].run.insert(wanted) }
        }
    }

    /// Nil when the rules allow it meanwhile.
    private func ask(_ q: Question, _ n: Need, _ what: String) throws -> Question.Answer? {
        let box = QuestionBox(home), at = q.vm ?? q.far
        do { try box.post(q) } catch { throw PolicyErrors.notApproved(.noWindow, what) }
        defer { box.remove(q.id) }
        guard window() else { decided("nobody", by: "viy", q.kind, at); throw PolicyErrors.notApproved(.noWindow, what) }
        while Date().timeIntervalSince1970 < q.until {
            if let a = box.reply(q.id) { return a }
            switch try judge(n, q.vm) {
            case .allow: return nil
            case .deny, .ownFiles: decided("deny", by: "viy", q.kind, at); throw PolicyErrors.denied(q.kind, vm: at, what)
            case .ask: usleep(200_000)
            }
        }
        decided("nobody", by: "viy", q.kind, at)
        throw PolicyErrors.notApproved(.nobody(patience), what)
    }

    /// Returns when a file may be written here for this VM. Call the answer right before writing: it proves that the path still leads there.
    func passWriting(_ path: String, vm: String?, ask: () throws -> Void) throws -> () throws -> Void {
        let n = Need.file(path, writes: true), v = try Judge(home.policy(vm), protected: home.protectedPlaces()).judge(n)
        switch v.verdict {
        case .allow: break
        case .deny: decided("deny", by: "viy", .files, vm, path); throw PolicyErrors.denied(.files, vm: vm, path, folders: try home.policy(vm).folders)
        case .ownFiles: decided("deny", by: "viy", .files, vm, path); throw PolicyErrors.ownFiles(path)
        // The VM has a window for it, and remembers the answers.
        case .ask: try ask()
        }
        let place = try v.place ?? HostPath(path)
        return { guard try HostPath(path) == place else { throw PolicyErrors.moved(path) } }
    }

    private func decided(_ how: String, by who: String, _ kind: PolicyKind, _ vm: String?, _ path: String? = nil) {
        var p: [String: JSONValue] = ["rule": .string(kind.rawValue), "answer": .string(how), "for": .string(client)]
        if let path { p["path"] = .string(path) }
        record(JournalEntry(time: Date().timeIntervalSince1970, client: who, vm: vm, action: "policy", params: .object(p)))
    }
}
