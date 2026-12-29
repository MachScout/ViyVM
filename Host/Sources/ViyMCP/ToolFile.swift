import MCP
import ViyProtocol

/// Tools with a file of their own.
protocol ToolFile: SendableMetatype {
    static var all: [Tool] { get }
    /// What the instructions of the server say about them; nil when the descriptions of the tools are enough. Every agent reads it in every session.
    static var hint: String? { get }
    /// Nil for a tool that is not from here. `call` asks the runner of the VM: method, parameters, seconds.
    static func answer(_ name: String, _ a: ToolCalls.Arguments, _ call: (String, JSONValue, Double) throws -> JSONValue) throws -> [Tool.Content]?
}

extension ToolFile { static var hint: String? { nil } }

extension ToolList {
    static let files: [any ToolFile.Type] = [PermissionTools.self, UpdateTools.self, SystemTools.self, ConditionTools.self, TestTools.self, DebugTools.self]
}
