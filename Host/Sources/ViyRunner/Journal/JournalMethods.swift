import ViyCore
import ViyProtocol

/// `vm.journal`: what was done in the VM since its start, for a client that has no access to the file.
enum JournalMethods: MethodFile {
    static let acts = ["vm.journal": false]

    @MainActor static func answer(_ request: Request, _ host: VMHost, _ client: String) async throws -> Reply {
        guard let journal = host.journal else { throw ViyError(.internalError, "This VM has no journal.") }
        return Reply(try JSONValue(encoding: journal.page(for: client)))
    }
}
