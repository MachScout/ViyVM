import Foundation
import ViyProtocol

/// What a person is asked. It lies in a file, so that every program of ViyVM can show it; each shows it in its own words.
public struct Question: Codable, Equatable, Identifiable, Sendable {
    public enum Answer: String, Codable, Sendable {
        case once
        /// Until the VM stops; for what is done before a VM runs, as long as this agent works.
        case run
        case always, no
    }
    public var id = UUID()
    /// Nil for a new VM, and for one on another Mac.
    public var vm: String?
    /// The name of one on another Mac, such as `studio/test-1`. The rules for new VMs hold for it.
    public var far: String?
    public var client: String
    /// How the agent calls itself.
    public var program: String?
    public var kind: PolicyKind
    /// For a file whether it is written, and whether what is there may be replaced.
    public var writes, replaces: Bool?
    /// All of what is asked for, as `Question.visible` makes it.
    public var details: String
    public var choices: [Answer]
    /// The asker has a window for it. ViyVM.app then shows it only in its own window, not in one that comes up.
    public var shown: Bool
    /// When this process is gone nobody waits for an answer.
    public var asker = ProcessMark.current
    public var asked = Date().timeIntervalSince1970
    public var until: Double

    /// Seconds until a question is given up. An agent that waits does nothing else meanwhile.
    public static let patience = 120.0

    public init(vm: String?, far: String? = nil, client: String, program: String? = nil, kind: PolicyKind, file: FileUse? = nil, details: String, choices: [Answer] = [.once, .run, .always, .no], shown: Bool = false, patience: Double = patience) {
        self.shown = shown; self.vm = vm; self.far = far; self.client = client; self.program = program; self.kind = kind; writes = file?.writes; replaces = file?.replaces; self.choices = choices
        self.details = Self.visible(details)
        until = Date().timeIntervalSince1970 + patience
    }

    /// The text comes from the agent, and a person decides by it. So nothing in it stays unseen: what has no picture gets a name, long gaps
    /// get their length, and what is left out says so.
    public static func visible(_ s: String, limit: Int = 4000) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .control where u == "\n", .control where u == "\t": out.unicodeScalars.append(u)
            // Letters and spaces that look like nothing.
            case .spaceSeparator where u != " ", _ where [0x115F, 0x1160, 0x2800, 0x3164, 0xFFA0].contains(u.value): out += "‹U+\(String(u.value, radix: 16, uppercase: true))›"
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: out += "‹U+\(String(u.value, radix: 16, uppercase: true))›"
            default: out.unicodeScalars.append(u)
            }
        }
        out = out.replacing(/\s{24,}/) { "‹\($0.output.count) spaces and empty lines›" }
        // The window shows some fourteen lines.
        out = out.replacing(/\n(?:[ \t]*\n){3,}/) { "\n‹\($0.output.count { $0 == "\n" } - 1) empty lines›\n" }
        guard out.count > limit else { return out }
        return out.prefix(limit * 3 / 4) + "\n‹\(out.count - limit) characters are not shown here›\n" + out.suffix(limit / 4)
    }

    /// Everything that a request asks for, not shortened as in the journal.
    public static func details(_ method: String, _ params: JSONValue) -> String {
        struct Input: Decodable { var actions: [InputAction] }
        if let r: ExecRequest = ExecRequest.methods.contains(method) ? try? params.decode() : nil {
            if let id = r.id { return "end the command \(id)" }
            // With quotes, so that it can be seen where one argument ends.
            return r.shell ?? (method == "vm.exec_secret" ? DebugRun.told(r.command) : r.command ?? []).map { $0.isEmpty || $0.contains(where: { !$0.isLetter && !$0.isNumber && !"/._-=:,+@%".contains($0) }) ? ShellWord.quoted($0) : $0 }.joined(separator: " ")
        }
        if method == "vm.input", let i: Input = try? params.decode() {
            return i.actions.map { a in switch a { case .type(let s): "type: \(s)"; case .paste(let s): "paste: \(s)"; default: a.words } }.joined(separator: "\n")
        }
        if ["vm.copy", "vm.type_credential", "vm.permission"].contains(method) { return JournalEntry(time: 0, client: "", action: method, params: params).words }
        if case .object(let o) = params, o.isEmpty { return method }
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return "\(method) \(String(decoding: (try? e.encode(params)) ?? Data(), as: UTF8.self))"
    }
}

/// The folder where questions wait for their answers.
public struct QuestionBox: Sendable {
    public struct Reply: Codable, Equatable, Sendable {
        public var answer: Question.Answer
        public init(_ a: Question.Answer) { answer = a }
    }
    let folder: URL
    public init(_ home: Home) { folder = home.url.appending(path: "run/questions") }
    private func file(_ id: UUID, _ kind: String) -> URL { folder.appending(path: "\(id.uuidString).\(kind)") }

    public func post(_ q: Question) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(q).write(to: file(q.id, "json"), options: .atomic)
    }

    /// The oldest first. Those whose asker is gone are cleared away.
    public func open(now: Double = Date().timeIntervalSince1970) -> [Question] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "json" }.compactMap { url -> Question? in
            guard let q = try? JSONDecoder().decode(Question.self, from: Data(contentsOf: url)) else { return nil }
            guard q.asker.isAlive else { remove(q.id); return nil }
            return q.until > now && !FileManager.default.fileExists(atPath: file(q.id, "answer").path) ? q : nil
        }.sorted { ($0.asked, $0.id.uuidString) < ($1.asked, $1.id.uuidString) }
    }

    /// The first answer counts. False when there is one already, or nobody waits any more.
    @discardableResult
    public func answer(_ id: UUID, _ a: Question.Answer) -> Bool {
        guard FileManager.default.fileExists(atPath: file(id, "json").path), let data = try? JSONEncoder().encode(Reply(a)) else { return false }
        return (try? data.write(to: file(id, "answer"), options: .withoutOverwriting)) != nil
    }

    public func reply(_ id: UUID) -> Question.Answer? { (try? JSONDecoder().decode(Reply.self, from: Data(contentsOf: file(id, "answer"))))?.answer }
    public func remove(_ id: UUID) { for k in ["json", "answer"] { try? FileManager.default.removeItem(at: file(id, k)) } }
}

extension Home {
    /// What an agent calls itself, from the head of its journal.
    public func program(of client: String) -> String? {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: journalFolder.path)) ?? []).filter { $0.hasSuffix("-\(client).jsonl") }
        // A process number comes back, so the newest.
        return names.max().flatMap { try? JournalFile(journalFolder.appending(path: $0)).head.program }
    }
}
