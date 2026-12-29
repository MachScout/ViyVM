import Foundation
import ViyProtocol

/// The real numbers of a run, from the transcript of Claude Code.
public struct RealUsage: Codable, Equatable, Sendable {
    /// Tokens as they are billed: each kind has a price of its own, and each model too.
    public struct Model: Codable, Equatable, Sendable {
        public var model: String
        public var requests: Int
        /// New text that was not kept in the cache, new text that was, and what was read again from it.
        public var input, cacheWritten, cacheRead: Int
        /// Everything that the model wrote, its thinking too.
        public var output: Int
        public var thinking: Int
    }
    public var models: [Model]
    /// Those with calls of ViyVM and those without.
    public var requests: Int
    /// From the order of the person to the last word of the agent.
    public var seconds: Double
    /// Between the first call and the last one the agent was done and waited for a new order.
    public var person: Double
    /// Tokens of the first request, and of the largest.
    public var contextAtFirst, contextAtMost: Int
    public var compactions: Int
    public var compacting: Double
    /// Calls of tools in this time: of ViyVM, and others.
    public var calls, otherCalls: Int
    /// Agents that this one started; their numbers are in it.
    public var subagents: Int
}

/// A transcript of Claude Code. Only numbers, times and the names of tools are taken from it, and nothing else of it is ever shown.
public struct Transcript: Sendable {
    struct Request: Sendable { var id: String; var time, end: Double; var model: String; var usage: Line.Usage; var sub: Bool }
    var requests: [Request] = [], calls: [(tool: String, time: Double)] = []
    /// Orders, and for how long the agent had been waiting for each.
    var orders: [(time: Double, waited: Double)] = []
    var compactions: [(time: Double, seconds: Double)] = []
    var subagents: [(began: Double, ended: Double)] = []

    /// The agents that Claude Code starts write files of their own, in a folder beside the transcript.
    public init(_ url: URL) throws {
        try read(url, sub: false)
        guard !requests.isEmpty else { throw ViyError(.badRequest, "\(url.path) is not a transcript of Claude Code.", hint: "They are in ~/.claude/projects, one folder for each project, one file for each conversation.") }
        let folder = url.deletingPathExtension().appending(path: "subagents")
        for f in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap({ $0 as? URL }) ?? [] where f.pathExtension == "jsonl" {
            let n = requests.count
            try? read(f, sub: true)
            if requests.count > n { subagents.append((requests[n...].map(\.time).min()!, requests[n...].map(\.end).max()!)) }
        }
    }

    /// What is wanted of a line. Everything else in it is not even decoded.
    struct Line: Decodable {
        struct Usage: Decodable, Sendable {
            struct Details: Decodable, Sendable { var thinking_tokens: Int? }
            var input_tokens, cache_creation_input_tokens, cache_read_input_tokens, output_tokens: Int?
            var output_tokens_details: Details?
            /// Parts of one request, for example of another model that was asked for advice. The sum above has only those of the first model.
            var iterations: [Part]?
            var context: Int { (input_tokens ?? 0) + (cache_creation_input_tokens ?? 0) + (cache_read_input_tokens ?? 0) }
        }
        struct Part: Decodable, Sendable { var model: String?; var input_tokens, cache_creation_input_tokens, cache_read_input_tokens, output_tokens: Int? }
        struct Block: Decodable { var type: String; var name: String? }
        enum Content: Decodable {
            case text(isMark: Bool), blocks([Block])
            init(from d: any Decoder) throws {
                let c = try d.singleValueContainer()
                // Of a text only this: what begins with < was put there by the program.
                if let s = try? c.decode(String.self) { self = .text(isMark: s.hasPrefix("<")) } else { self = .blocks(try c.decode([Block].self)) }
            }
        }
        struct Message: Decodable { var id, model: String?; var usage: Usage?; var content: Content? }
        struct Origin: Decodable { var kind: String? }
        struct Compact: Decodable { var durationMs: Double? }
        var type: String
        var subtype, timestamp: String?
        var isMeta, isCompactSummary: Bool?
        var origin: Origin?
        var message: Message?
        var compactMetadata: Compact?
    }

    private mutating func read(_ url: URL, sub: Bool) throws {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw ViyError(.badRequest, "Can't read \(url.path): \(error.localizedDescription)") }
        let decoder = JSONDecoder(), format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var index: [String: Int] = [:], last = 0.0, waits = false
        for line in data.split(separator: 10) {
            guard let l = try? decoder.decode(Line.self, from: line), let t = l.timestamp.flatMap({ try? format.parse($0) })?.timeIntervalSince1970 else { continue }
            switch l.type {
            case "assistant":
                // A request is written in several lines, one for each block; the last one has the final numbers.
                guard let m = l.message, let id = m.id, let u = m.usage, let model = m.model, model != "<synthetic>" else { continue }
                if let i = index[id] { requests[i].usage = u; requests[i].end = t } else { index[id] = requests.count; requests.append(.init(id: id, time: t, end: t, model: model, usage: u, sub: sub)) }
                var tools: [String] = []
                if case .blocks(let b)? = m.content { tools = b.filter { $0.type == "tool_use" }.compactMap(\.name) }
                calls += tools.map { ($0, t) }
                waits = tools.isEmpty; last = t
            case "user" where !sub && l.isCompactSummary != true:
                switch l.message?.content {
                case .blocks(let b)? where b.contains { $0.type == "tool_result" }: waits = false; last = t
                case .text(let isMark)? where l.origin?.kind == nil && (isMark || l.isMeta == true): break
                case .blocks? where l.origin?.kind == nil && l.isMeta == true: break
                case nil: break
                default: orders.append((t, waits ? t - last : 0)); waits = false
                }
            case "system" where l.subtype == "compact_boundary": compactions.append((t, (l.compactMetadata?.durationMs ?? 0) / 1000))
            default: break
            }
        }
    }

    /// What belongs to a run: from the order that began it to the last word before the next order.
    public func usage(of run: AgentRun) throws -> RealUsage {
        let began = run.began, ended = run.ended
        var from = orders.last { $0.time <= began }?.time ?? -.infinity
        // Two runs without an order between them: what lies between belongs to the later one.
        if let after = run.after { from = max(from, after) }
        let next = orders.first { $0.time > ended }?.time ?? .infinity
        let mine = requests.filter { $0.time > from && $0.time < next && (run.isLast || next < .infinity || $0.time <= ended) }
        let called = calls.filter { $0.time > from && $0.time < next && (run.isLast || next < .infinity || $0.time <= ended) }
        let own = called.filter { $0.tool.contains(/__vm_[a-z_]+$/) }.count
        // An order may be hours old, so only calls while the run went on show that it is the right conversation. A call is written when the model has said all of it, a little before or after it began.
        let slack = 5.0
        guard let first = mine.first, called.contains(where: { $0.tool.contains(/__vm_[a-z_]+$/) && $0.time >= began - slack && $0.time <= ended + slack }) else {
            throw ViyError(.badRequest, "The transcript has no calls of ViyVM in the time of the run \(run.name).", hint: "Give the transcript of the conversation in which the agent worked.")
        }
        var models: [String: RealUsage.Model] = [:], order: [String] = []
        func add(_ model: String, _ i: Int?, _ w: Int?, _ r: Int?, _ o: Int?, thinking: Int = 0) {
            if models[model] == nil { order.append(model); models[model] = .init(model: model, requests: 0, input: 0, cacheWritten: 0, cacheRead: 0, output: 0, thinking: 0) }
            models[model]!.requests += 1; models[model]!.input += i ?? 0; models[model]!.cacheWritten += w ?? 0; models[model]!.cacheRead += r ?? 0; models[model]!.output += o ?? 0; models[model]!.thinking += thinking
        }
        for q in mine {
            let u = q.usage, thinking = u.output_tokens_details?.thinking_tokens ?? 0
            if let parts = u.iterations, !parts.isEmpty {
                for (n, p) in parts.enumerated() { add(p.model ?? q.model, p.input_tokens, p.cache_creation_input_tokens, p.cache_read_input_tokens, p.output_tokens, thinking: n == 0 ? thinking : 0) }
            } else { add(q.model, u.input_tokens, u.cache_creation_input_tokens, u.cache_read_input_tokens, u.output_tokens, thinking: thinking) }
        }
        let contexts = mine.filter { !$0.sub }.map(\.usage.context), end = max(ended, mine.map(\.end).max()!), start = from.isFinite ? min(from, first.time) : first.time
        let shorter = compactions.filter { $0.time > start && $0.time < end }
        return RealUsage(models: order.map { models[$0]! }, requests: mine.count, seconds: end - start, person: orders.filter { $0.time > began && $0.time < ended }.reduce(0) { $0 + $1.waited },
                         contextAtFirst: contexts.first ?? 0, contextAtMost: contexts.max() ?? 0, compactions: shorter.count, compacting: shorter.reduce(0) { $0 + $1.seconds },
                         calls: own, otherCalls: called.count - own, subagents: subagents.filter { $0.ended > start && $0.began < end }.count)
    }
}
