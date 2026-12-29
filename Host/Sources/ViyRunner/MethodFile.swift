import ViyProtocol

/// Requests that have a file of their own. `acts` names each of them, and tells whether it changes something in the VM (see `Control.acts`).
protocol MethodFile: SendableMetatype {
    static var acts: [String: Bool] { get }
    @MainActor static func answer(_ request: Request, _ host: VMHost, _ client: String) async throws -> Reply
}

extension Methods {
    static let files: [any MethodFile.Type] = [UpdateMethods.self, SystemMethods.self, ConditionMethods.self, JournalMethods.self, PolicyMethods.self, AddressMethods.self]
    static func file(_ method: String) -> (any MethodFile.Type)? { files.first { $0.acts[method] != nil } }
}
