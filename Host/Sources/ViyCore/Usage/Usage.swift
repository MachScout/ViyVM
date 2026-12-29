import Foundation
import ViyProtocol

/// What a run of an agent cost, and where that went.
public struct Usage: Codable, Equatable, Sendable {
    public struct VM: Codable, Equatable, Sendable {
        public var name: String
        public var image, os: String?
        /// Its journal is there. Without it nobody knows what was asked in it: waits, pauses and repeated calls are not counted.
        public var known: Bool
    }
    public struct Moment: Codable, Equatable, Sendable { public var time, seconds: Double }
    /// Seconds. The first three are together `all`.
    public struct Time: Codable, Equatable, Sendable {
        public var all, tools: Double
        /// Asked for: `wait` in `vm_input`, `vm_wait_for`, and `sleep` in a command.
        public var waiting: Double
        /// No tool was running: the model or a person, and other tools of the agent. The journal can't tell them apart.
        public var between: Double
        public var longest: Moment?
    }
    public struct Tool: Codable, Equatable, Sendable {
        public var name: String
        public var calls, failed: Int
        public var seconds: Double
        /// Of the arguments and the answers together, an estimate.
        public var tokens, pictures: Int
    }
    /// All of it an estimate, see `TokenEstimate`.
    public struct Tokens: Codable, Equatable, Sendable {
        /// Arguments of the calls, and answers with their pictures.
        public var written, answers: Int
        /// Of the answers.
        public var pictures: Int
        /// Both stay in the context: how much of them all later requests read again, if nothing was compacted.
        public var readAgain: Int
    }
    public struct Clicks: Codable, Equatable, Sendable { public var byElement, byCoordinates: Int }
    public struct Call: Codable, Equatable, Sendable {
        public var time, seconds: Double
        public var vm: String?
        public var tool, words: String
        public var tokens: Int
        /// In how many later requests it was read again.
        public var again: Int
    }
    public struct Finding: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            case failed
            /// A wait whose time ran out.
            case vain
            /// `wait` with `ms`.
            case pauses
            /// `sleep` in a command.
            case sleeps
            /// The state of a command was asked again and again.
            case polled
            /// The same call as the one before it.
            case repeated
            /// After a look came only another look.
            case looks
        }
        public var kind: Kind
        public var count: Int
        public var seconds: Double?
        public var tokens: Int?
        public var text: String
        /// Only where it is certain.
        public var advice: String?
    }

    /// The name of the run, and the program that spoke for the agent.
    public var run: String
    public var program: String?
    /// Version of ViyVM.
    public var viy: String
    public var vms: [VM]
    /// Seconds since 1970, from the first call to the end of the last one.
    public var began, ended: Double
    public var time: Time
    /// Requests to the model that had calls, told from the pauses between them.
    public var requests: Int
    public var calls, failed, pictures: Int
    public var clicks: Clicks
    /// The biggest first.
    public var tools: [Tool]
    public var estimate: Tokens
    public var largest, longest: [Call]
    public var findings: [Finding]
    /// Only with a transcript.
    public var real: RealUsage?
}

extension Usage {
    /// `home` has the journals of the VMs, which know what was asked for.
    public init(_ run: AgentRun, home: Home) { self.init(run, vms: Dictionary(grouping: home.journals().filter { $0.head.kind == .vm }) { $0.head.vm ?? "" }) }

    init(_ run: AgentRun, vms journals: [String: [JournalFile]]) {
        let entries = run.entries, began = run.began, ended = run.ended
        var heads: [String: JournalHead] = [:], asked: [String: [JournalEntry]] = [:]
        for vm in run.vms {
            // A journal that began after the run has nothing of it, and what no client asked in this time neither.
            for f in (journals[vm] ?? []).sorted(by: { $0.head.began < $1.head.began }) where f.head.began <= ended {
                let mine = ((try? f.entries()) ?? []).filter { $0.client == run.file.head.client && $0.end >= began && $0.time <= ended }
                if !mine.isEmpty { heads[vm] = f.head; asked[vm, default: []] += mine }
            }
        }
        let calls = Self.join(entries, asked), request = TokenEstimate.requests(entries), last = request.last ?? 0
        self.run = run.name; program = run.file.head.program; viy = run.file.head.viy; self.began = began; self.ended = ended
        vms = run.vms.map { .init(name: $0, image: heads[$0]?.image, os: heads[$0]?.os, known: heads[$0] != nil) }
        requests = Set(request).count; self.calls = entries.count; failed = entries.count { $0.error != nil }

        // Parallel calls count once: the time in tools is when at least one was running.
        var busy = 0.0, end = began, gap: Moment?
        for e in entries {
            if e.time - end > (gap?.seconds ?? 0) { gap = .init(time: end, seconds: e.time - end) }
            busy += max(0, e.end - max(end, e.time)); end = max(end, e.end)
        }
        let waiting = min(busy, calls.reduce(0) { $0 + $1.waited })
        time = .init(all: ended - began, tools: busy - waiting, waiting: waiting, between: max(0, ended - began - busy), longest: gap)

        pictures = entries.reduce(0) { $0 + ($1.size?.pictures?.count ?? 0) }
        clicks = .init(byElement: calls.reduce(0) { $0 + $1.clicksByElement }, byCoordinates: calls.reduce(0) { $0 + $1.clicksByCoordinates })
        tools = Dictionary(grouping: entries, by: \.action).map { name, of in
            Tool(name: name, calls: of.count, failed: of.count { $0.error != nil }, seconds: of.reduce(0) { $0 + $1.seconds }, tokens: of.reduce(0) { $0 + TokenEstimate.written($1.size) + TokenEstimate.answer($1.size) },
                 pictures: of.reduce(0) { $0 + ($1.size?.pictures?.count ?? 0) })
        }.sorted { ($0.tokens, $0.name) > ($1.tokens, $1.name) }
        estimate = .init(written: entries.reduce(0) { $0 + TokenEstimate.written($1.size) }, answers: entries.reduce(0) { $0 + TokenEstimate.answer($1.size) }, pictures: entries.reduce(0) { $0 + TokenEstimate.pictures($1.size) },
                         readAgain: zip(entries, request).reduce(0) { $0 + (TokenEstimate.written($1.0.size) + TokenEstimate.answer($1.0.size)) * (last - $1.1) })

        let costs = zip(calls, request).map { c, n in
            Call(time: c.entry.time, seconds: c.entry.seconds, vm: c.entry.workedOn, tool: c.entry.action, words: c.words, tokens: TokenEstimate.written(c.entry.size) + TokenEstimate.answer(c.entry.size), again: last - n)
        }
        largest = Array(costs.sorted { ($0.tokens, $1.time) > ($1.tokens, $0.time) }.prefix(5))
        longest = Array(costs.filter { $0.seconds >= 1 }.sorted { ($0.seconds, $1.time) > ($1.seconds, $0.time) }.prefix(5))
        findings = Self.findings(calls)
    }

    // MARK: Calls with what was asked

    /// A call of a tool, and what the runner of its VM wrote about it.
    struct Asked {
        var entry: JournalEntry, inVM: JournalEntry?
        /// Seconds that were asked for as waiting, and how much of that by a fixed time.
        var waited = 0.0, paused = 0.0, slept = 0.0, longestPause = 0.0
        var pauses = 0, clicksByElement = 0, clicksByCoordinates = 0
        /// Seconds of waits whose time ran out.
        var vain: [Double] = []

        var params: JSONValue? { inVM?.params ?? entry.params }
        var words: String { (inVM ?? entry).words.split(whereSeparator: \.isNewline).joined(separator: " ") }
        /// The question for a command in the background.
        var command: String? { entry.action == "vm_exec" && params?["stop"]?.bool != true ? params?["id"]?.string : nil }
        /// A look at the screen for the model. A picture that goes into a file is for somebody else.
        var looks: Bool { ["vm_elements", "vm_state", "vm_changes"].contains(entry.action) || isPicture }
        var isPicture: Bool { entry.action == "vm_screenshot" && entry.size?.pictures != nil }
        /// Neither a look nor something that changes the VM.
        var isAside: Bool { entry.action == "vm_screenshot" || ["vm_list", "vm_events", "vm_credentials", "vm_network_log", "vm_record"].contains(entry.action) }

        init(_ entry: JournalEntry, _ inVM: JournalEntry?) {
            self.entry = entry; self.inVM = inVM
            switch entry.action {
            case "vm_wait_for":
                waited = entry.seconds
                if inVM?.result?["satisfied"]?.bool == false || entry.error?.code == .timeout { vain = [entry.seconds] }
            case "vm_input": input()
            case "vm_exec":
                guard params?["background"]?.bool != true, params?["id"] == nil, let line = params?["shell"]?.string else { break }
                // As it is written, once for a loop, and never more than the command took: with & nobody waited.
                slept = min(entry.seconds, line.matches(of: #/\bsleep +(\d+(?:\.\d+)?)/#).reduce(0) { $0 + (Double($1.1) ?? 0) }); waited = slept
            default: break
            }
        }

        private mutating func input() {
            guard case .array(let list)? = params?["actions"] else { return }
            // A list that was cut ends with a text, which is no action.
            let actions = list.map { try? $0.decode(InputAction.self) }
            let failedAt = entry.error.map { e in e.message.firstMatch(of: /^Action (\d+) of \d+ failed/).flatMap { Int($0.1) }.map { $0 - 1 } ?? 0 }
            for case let a? in actions.prefix(failedAt ?? actions.count) {
                switch a {
                case .wait(let ms): let s = Double(ms) / 1000; pauses += 1; paused += s; longestPause = max(longestPause, s)
                case .click: clicksByCoordinates += 1
                case .clickElement: clicksByElement += 1
                default: break
                }
            }
            waited = paused
            // Waits before one that failed are not told, so there they count as time in the tool.
            if case .array(let steps)? = inVM?.result?["steps"] {
                for s in steps {
                    guard let n = s["action"]?.int, actions.indices.contains(n - 1), case .waitFor? = actions[n - 1], let seconds = s["seconds"]?.number else { continue }
                    waited += seconds
                    if s["still"]?.bool == false { vain.append(seconds) }
                }
            }
            if let e = entry.error, e.code == .timeout, let m = e.message.firstMatch(of: #/Waited ([\d.]+) s in vain for: /#), let s = Double(m.1) { waited += s; vain.append(s) }
            waited = min(waited, entry.seconds)
        }
    }

    /// Each call with the request of the same client that ran in its time. What the runner does not write stays without one.
    static func join(_ entries: [JournalEntry], _ asked: [String: [JournalEntry]]) -> [Asked] {
        var rest = asked
        return entries.map { e in
            guard let vm = e.vm, let all = rest[vm] else { return Asked(e, nil) }
            // Two processes, one clock; the runner is called a little later and answers a little earlier.
            let slack = 0.05
            let fits = all.indices.filter { all[$0].isOf(e.action) && all[$0].time >= e.time - slack && all[$0].end <= e.end + slack }
            func distance(_ i: Int) -> Double { all[i].time - e.time + abs(all[i].seconds - e.seconds) }
            guard let i = fits.min(by: { distance($0) < distance($1) }) else { return Asked(e, nil) }
            return Asked(e, rest[vm]!.remove(at: i))
        }
    }

    // MARK: Findings

    static func findings(_ calls: [Asked]) -> [Finding] {
        var out: [Finding] = []
        func seconds(_ c: [Asked]) -> Double { c.reduce(0) { $0 + $1.entry.seconds } }
        func tokens(_ c: [Asked]) -> Int { c.reduce(0) { $0 + TokenEstimate.written($1.entry.size) + TokenEstimate.answer($1.entry.size) } }
        func times(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

        let failed = calls.filter { $0.entry.error != nil }
        if !failed.isEmpty {
            let codes = Dictionary(grouping: failed) { $0.entry.error!.code.rawValue }.map { ($0, $1.count) }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }
            out.append(.init(kind: .failed, count: failed.count, seconds: seconds(failed), tokens: tokens(failed), text: "\(times(failed.count, "call", "calls")) failed: " + codes.map { "\($0.1) \($0.0)" }.joined(separator: ", ")))
        }
        let vain = calls.flatMap(\.vain)
        if !vain.isEmpty { out.append(.init(kind: .vain, count: vain.count, seconds: vain.reduce(0, +), text: times(vain.count, "wait", "waits") + " went on until the time ran out")) }

        let pauses = calls.reduce(0) { $0 + $1.pauses }
        if pauses > 0 {
            // Below a second a wait for a still screen is not faster.
            let long = calls.contains { $0.longestPause >= 1 }
            out.append(.init(kind: .pauses, count: pauses, seconds: calls.reduce(0) { $0 + $1.paused }, text: times(pauses, "pause", "pauses") + " of a fixed time",
                             advice: long ? #"{"action":"wait","for":{"kind":"still"}} goes on as soon as the screen is at rest."# : nil))
        }
        let slept = calls.filter { $0.slept > 0 }
        if !slept.isEmpty { out.append(.init(kind: .sleeps, count: slept.count, seconds: slept.reduce(0) { $0 + $1.slept }, text: times(slept.count, "command", "commands") + " with sleep")) }

        var polled: [Asked] = [], repeated: [Asked] = [], looks: [Asked] = []
        for (_, of) in Dictionary(grouping: calls.filter { !$0.isAside || $0.isPicture }, by: { $0.entry.workedOn ?? "" }) {
            for (a, b) in zip(of, of.dropFirst()) where a.looks && b.looks && a.entry.error == nil { looks.append(a) }
            let done = of.filter { !$0.looks }
            for (a, b) in zip(done, done.dropFirst()) where a.entry.action == b.entry.action && a.params != nil && a.params == b.params {
                if b.command != nil { polled.append(b) } else { repeated.append(b) }
            }
        }
        if !polled.isEmpty {
            out.append(.init(kind: .polled, count: polled.count, tokens: tokens(polled), text: "\(times(polled.count, "time", "times")) the state of a command was asked again, with nothing done in between",
                             advice: #"vm_wait_for with {"kind":"command","id":"…"} waits for its end in one call."#))
        }
        if !repeated.isEmpty {
            let most = Dictionary(grouping: repeated, by: \.words).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }!
            out.append(.init(kind: .repeated, count: repeated.count, seconds: seconds(repeated), tokens: tokens(repeated), text: "\(times(repeated.count, "call", "calls")) the same as the one before, most of all: \(most.key.cut(60))"))
        }
        if !looks.isEmpty { out.append(.init(kind: .looks, count: looks.count, tokens: tokens(looks), text: times(looks.count, "look", "looks") + " after which came only another look")) }
        return out
    }
}

extension JournalEntry {
    /// Whether the method of a runner is what a tool asks for: `vm.record_start` belongs to `vm_record`.
    func isOf(_ tool: String) -> Bool {
        let name = action.replacing(".", with: "_").replacing(/^vm_net(?=_|$)/, with: "vm_network")
        return name == tool || name.hasPrefix(tool + "_")
    }
}

extension JSONValue {
    var number: Double? { switch self { case .int(let n): Double(n); case .double(let n): n; default: nil } }
}

extension String {
    func cut(_ n: Int) -> String { count > n ? prefix(n - 1) + "…" : self }
}
