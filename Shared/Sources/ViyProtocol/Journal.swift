import Foundation

/// The first line of a journal: whose it is.
public struct JournalHead: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Written by the runner of a VM, from its start to its end: what every client asked for.
        case vm
        /// Written by an MCP server: every call of a tool by one agent.
        case agent
    }
    public var kind: Kind
    /// Seconds since 1970.
    public var began: Double
    /// Version of ViyVM.
    public var viy: String
    /// The VM, what it was made from, and its macOS if that is known.
    public var vm, image, os: String?
    /// The agent as the journals of VMs call it, and the program that speaks for it, such as `claude-code 2.1.0`.
    public var client, program: String?

    public init(_ kind: Kind, began: Double = Date().timeIntervalSince1970, viy: String, vm: String? = nil, image: String? = nil, os: String? = nil, client: String? = nil, program: String? = nil) {
        self.kind = kind; self.began = began; self.viy = viy; self.vm = vm; self.image = image; self.os = os; self.client = client; self.program = program
    }
}

/// Another line of a journal: one thing that a client asked for, and what came of it. It has no values of accounts.
/// Lines stand in the order in which things ended; `time` tells when they began.
public struct JournalEntry: Codable, Equatable, Sendable {
    /// When it began, in seconds since 1970, and how many seconds it took.
    public var time, seconds: Double
    /// `mcp-…` an agent, `cli-…` the command line, `test-…` ViyTest, `person` somebody at the window or in ViyVM.app.
    public var client: String
    /// Only in the journal of an agent: there each call may be for another VM.
    public var vm: String?
    /// A method of the runner, such as `vm.input`, or a tool of the MCP server, such as `vm_input`.
    public var action: String
    /// Long texts are cut in both.
    public var params, result: JSONValue?
    /// Nil when it was done.
    public var error: ViyError?
    public var size: JournalSize?
    /// The elements that clicks and other actions went to; nil when there were none, or nobody looked.
    public var hits: [JournalHit]?
    /// Of a list of actions that failed: how many were done.
    public var done: Int?

    public init(time: Double, seconds: Double = 0, client: String, vm: String? = nil, action: String, params: JSONValue? = nil, result: JSONValue? = nil, error: ViyError? = nil, size: JournalSize? = nil,
                hits: [JournalHit]? = nil, done: Int? = nil) {
        self.hits = hits; self.done = done
        // Milliseconds are enough, and the lines stay short.
        self.time = (time * 1000).rounded() / 1000; self.seconds = (seconds * 1000).rounded() / 1000; self.client = client; self.vm = vm; self.action = action; self.params = params; self.result = result; self.error = error; self.size = size
    }
}

/// What a call cost the agent to read and to write.
public struct JournalSize: Codable, Equatable, Sendable {
    public struct Picture: Codable, Equatable, Sendable {
        public var width, height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
    }
    /// Characters of the arguments and of the texts in the answer.
    public var asked, text: Int
    public var pictures: [Picture]?
    public init(asked: Int, text: Int, pictures: [Picture]? = nil) { self.asked = asked; self.text = text; self.pictures = pictures }
}

extension JSONValue {
    /// The same with long texts and lists cut, and a note of how much is gone.
    public func shortened(text: Int, items: Int) -> JSONValue {
        switch self {
        case .string(let s) where s.count > text: .string(s.prefix(text) + "… (\(s.count - text) more characters)")
        case .array(let a) where a.count > items: .array(a.prefix(items).map { $0.shortened(text: text, items: items) } + [.string("… (\(a.count - items) more)")])
        case .array(let a): .array(a.map { $0.shortened(text: text, items: items) })
        case .object(let o): .object(o.mapValues { $0.shortened(text: text, items: items) })
        default: self
        }
    }
}
