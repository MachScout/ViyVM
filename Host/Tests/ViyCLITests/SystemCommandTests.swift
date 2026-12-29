import ArgumentParser
import Testing
import ViyProtocol
@testable import viy

@Suite struct SystemCommandTests {
    private func request(_ words: String...) throws -> SystemChangesRequest { try #require(try Viy.parseAsRoot(["system", "changes", "vm"] + words) as? SystemCommand.Changes).request() }

    @Test func wordsBecomeARequest() throws {
        #expect(try request() == SystemChangesRequest(mark: SystemMarkRequest.usual))
        #expect(try request("--since", "clean", "--all") == SystemChangesRequest(mark: "clean", all: true))
        // A program gets everything.
        #expect(try request("--json").all == true)
        #expect(try request("--inside", "/opt").inside == "/opt")
        #expect(try #require(try Viy.parseAsRoot(["system", "mark", "vm", "--name", "x"]) as? SystemCommand.Mark).name == "x")
        #expect(Viy.helpMessage().contains("system "))
    }
}
