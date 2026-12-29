import Foundation
import ViyCore
import ViyProtocol

/// Holds the rules for agents in a running VM, and asks the person at the Mac where a rule says so.
@MainActor final class PolicyDesk {
    private let vm: String, folder: URL, box: QuestionBox
    private let protected: @Sendable () throws -> [HostPath]
    private let program: @Sendable (String) -> String?
    /// All names of the account that a request calls so.
    private let names: @MainActor (String) -> [String]
    private let record: (JournalEntry) -> Void
    let patience: Double
    /// Shows the open questions, the oldest first; called when they change.
    var show: ([Question]) -> Void = { _ in }

    /// Answers "until the machine stops" that could not be written into the file of the rules.
    private var run: Set<Grant> = []
    private var refused: Set<String> = []
    private var open: [Question] = [], answers: [UUID: Question.Answer] = [:]
    /// The VM is being switched off: nobody is asked any more.
    private var closed = false
    private var known: Policy?

    init(vm: String, folder: URL, box: QuestionBox, protected: @escaping @Sendable () throws -> [HostPath], program: @escaping @Sendable (String) -> String? = { _ in nil },
         names: @escaping @MainActor (String) -> [String] = { [$0] }, patience: Double = Question.patience, record: @escaping (JournalEntry) -> Void = { _ in }) {
        self.vm = vm; self.folder = folder; self.box = box; self.protected = protected; self.program = program; self.names = names; self.patience = patience; self.record = record
        // The last time it may have ended without a word.
        endAnswers()
    }

    private func endAnswers() {
        do { if try !Home.policy(in: folder).untilStop.isEmpty { known = try Home.changePolicy(in: folder) { $0.untilStop = [] } } } catch { log("the answers \"until the machine stops\" were not taken away: \(error)") }
    }

    convenience init(_ bundle: VMBundle, home: Home, names: @escaping @MainActor (String) -> [String], record: @escaping (JournalEntry) -> Void) {
        self.init(vm: bundle.name, folder: bundle.url, box: QuestionBox(home), protected: { try home.protectedPlaces() }, program: { home.program(of: $0) }, names: names, record: record)
    }

    /// Proves right before a file is opened that its path still leads where it led when it was allowed: a program in the VM could have put a link in the way.
    typealias Still = @Sendable () throws -> Void
    @TaskLocal static var still: Still = {}

    /// A client that is an agent can't speak for a person.
    nonisolated static func honest(_ r: Request, _ client: String) -> Request {
        guard Asker.isJudged(client), case .object(var o) = r.params, o.removeValue(forKey: "person") != nil else { return r }
        var r = r; r.params = .object(o); return r
    }

    struct Passed: Sendable {
        var still: Still = {}
        /// Where an account may be typed now, if a person has decided that, now or before.
        var place: AccountPlace?
    }

    /// Returns when the request may be done, or throws why not. `details` is what a person reads, cleaned of secrets.
    /// `clean` takes values out of what the guest says; a page can name its field after a login that it was given.
    /// `look` tells where an account would go, and throws when it could not be typed there anyway: nobody is asked in vain.
    @discardableResult
    func pass(_ r: Request, client: String, details: JSONValue? = nil, look: (() async throws -> AccountPlace)? = nil, clean: @escaping (String) -> String = { $0 }) async throws -> Passed {
        guard Asker.isJudged(client) else { return Passed() }
        if r.method.hasPrefix("debug.") { throw PolicyErrors.denied(.system, vm: vm, r.method) }
        let needs = Sorting.needs(r.method, r.params)
        guard !needs.isEmpty else { return Passed() }
        var text = Question.details(r.method, details ?? r.params), places: [(String, HostPath)] = [], out = Passed()
        for var n in needs.map(named) {
            if n.place == .unknown, let look, case .ask = try judge(n).verdict {
                let place = try await look()
                out.place = place; text = ([text] + place.lines.map(clean)).joined(separator: "\n")
                if let key = place.key { n.place = .at(key) }
            }
            if let p = try await pass(n, r.method, text, client), let f = n.file { places.append((f.path, p)) }
        }
        out.still = { [places] in for (path, place) in places { guard try HostPath(path) == place else { throw PolicyErrors.moved(path) } } }
        return out
    }

    private func named(_ n: Need) -> Need { var n = n; n.accounts = n.accounts?.flatMap(names); return n }

    private func judge(_ n: Need) throws -> (verdict: Judge.Verdict, place: HostPath?, policy: Policy) {
        let policy = try rules(), v = try Judge(policy, run: run.union(policy.untilStop), protected: n.file?.writes == true ? protected() : []).judge(n)
        return (v.verdict, v.place, policy)
    }

    /// Read anew each time: the person may change them while the VM runs. The journal has them whenever they are others.
    private func rules() throws -> Policy {
        let p = try Home.policy(in: folder)
        if p != known {
            if !(known == nil && p.isEmpty) { record(entry("viy", "policy.rules", try? JSONValue(encoding: p))) }
            // Who changes the rules may think differently now about what they have refused.
            if p.changed != known?.changed { run = []; refused = [] }
            known = p
        }
        return p
    }
    private func keep(_ grant: Grant, _ which: WritableKeyPath<Policy, Set<Grant>>) {
        // It was allowed, even if it can't be written down: then it holds until the VM stops.
        do { known = try Home.changePolicy(in: folder) { $0[keyPath: which].insert(grant) } } catch { log("the answer was not kept: \(error)"); run.insert(grant) }
    }

    private func pass(_ n: Need, _ method: String, _ text: String, _ client: String) async throws -> HostPath? {
        let (verdict, place, policy) = try judge(n)
        switch verdict {
        case .allow: return place
        case .deny: decided("deny", by: "viy", n, client); throw PolicyErrors.denied(n.kind, vm: vm, text, folders: policy.folders)
        case .ownFiles: decided("deny", by: "viy", n, client); throw PolicyErrors.ownFiles(n.file?.path ?? "")
        case .ask(let grant):
            // The same words as before get the same answer. An agent that repeats itself must not wear a person down.
            let same = "\(grant.kind.rawValue) \(grant.what ?? "") \(text)"
            if refused.contains(same) { decided("no", by: "viy", n, client); throw PolicyErrors.notApproved(.refusedBefore, text) }
            // Stopping ends what "until it stops" would mean.
            let q = Question(vm: vm, client: client, program: program(client), kind: n.kind, file: n.file, details: text, choices: n.kind == .power ? [.once, .always, .no] : n.place == .unknown ? [.once, .no] : [.once, .run, .always, .no], shown: true, patience: patience)
            guard let answer = try await ask(q, n, text, client) else { break }
            decided(answer.rawValue, by: "person", n, client)
            switch answer {
            case .no: refused.insert(same); throw PolicyErrors.notApproved(.refused, text)
            case .once: break
            case .run: keep(grant, \.untilStop)
            case .always: keep(grant, \.always)
            }
        }
        // The question may have been open for two minutes: only what the person has read about is allowed.
        guard let place, let f = n.file else { return nil }
        guard try HostPath(f.path) == place else { throw PolicyErrors.moved(f.path) }
        return place
    }

    /// Nil when nobody has to answer any more, because the rules allow it now.
    private func ask(_ q: Question, _ n: Need, _ text: String, _ client: String) async throws -> Question.Answer? {
        guard !closed else { throw PolicyErrors.notApproved(.ending, text) }
        do { try box.post(q) } catch { log("the question can't be shown in ViyVM.app: \(error)") }
        open.append(q); show(open)
        log("asking the person: \(q.kind.rawValue) for \(client)")
        defer { open.removeAll { $0.id == q.id }; answers[q.id] = nil; box.remove(q.id); show(open) }
        let ping = ClientServer.ping, end = ContinuousClock.now + .seconds(patience)
        var pinged = ContinuousClock.now
        while true {
            if let a = answers[q.id] ?? box.reply(q.id) { _ = ping(); return a }
            // An answer to another question, or a rule changed meanwhile, may have settled this one too.
            let now = try judge(n)
            switch now.verdict {
            case .allow: _ = ping(); return nil
            case .deny, .ownFiles: decided("deny", by: "viy", n, client); throw PolicyErrors.denied(n.kind, vm: vm, text, folders: now.policy.folders)
            case .ask: break
            }
            if closed { decided("ending", by: "viy", n, client); throw PolicyErrors.notApproved(.ending, text) }
            if .now >= end { decided("nobody", by: "viy", n, client); throw PolicyErrors.notApproved(.nobody(patience), text) }
            if pinged.duration(to: .now) > .seconds(1) {
                // Nobody would get the answer.
                guard ping() else { decided("gone", by: "viy", n, client); throw PolicyErrors.notApproved(.nobody(patience), text) }
                pinged = .now
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    /// The person has answered in the window of the VM.
    func answer(_ id: UUID, _ a: Question.Answer) { if open.contains(where: { $0.id == id }) { answers[id] = a } }

    func set(closed: Bool) { if closed, !self.closed { run = []; endAnswers() }; self.closed = closed }

    // MARK: Journal

    private func decided(_ how: String, by who: String, _ n: Need, _ client: String) {
        var p: [String: JSONValue] = ["rule": .string(n.kind.rawValue), "answer": .string(how), "for": .string(client)]
        if let f = n.file { p["path"] = .string(f.path) }
        if let a = n.accounts?.first { p["account"] = .string(a) }
        if case .at(let place) = n.place { p["place"] = .string(place) }
        record(entry(who, "policy", .object(p)))
    }
    private func entry(_ who: String, _ action: String, _ params: JSONValue?) -> JournalEntry { JournalEntry(time: Date().timeIntervalSince1970, client: who, action: action, params: params) }
}
