import ArgumentParser
import Testing
@testable import viy

@Suite struct UsageCommandTests {
    private func parse(_ words: String...) throws -> UsageCommand { try #require(try Viy.parseAsRoot(["usage"] + words) as? UsageCommand) }

    @Test func oneRunOrTwo() throws {
        #expect(try parse().names.isEmpty && parse("2", "1").names == ["2", "1"] && parse("--list", "test-1").list)
        #expect(try parse("a", "b", "--transcript", "x", "--transcript", "y", "--json").transcript == ["x", "y"] && parse("a", "b", "--transcript", "x").transcript.count == 1)
        #expect(throws: (any Error).self) { try parse("a", "b", "c") }
        #expect(throws: (any Error).self) { try parse("a", "--transcript", "x", "--transcript", "y") }
        #expect(throws: (any Error).self) { try parse("--list", "--transcript", "x") }
    }

    @Test func itIsInTheHelp() { #expect(Viy.helpMessage().contains("Show the time and the tokens that agents spent on VMs.")) }
}
