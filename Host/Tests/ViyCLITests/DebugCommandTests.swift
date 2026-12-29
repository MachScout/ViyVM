import Foundation
import Testing
@testable import viy

@Suite struct DebugCommandTests {
    private func command(_ words: String...) throws -> DebugCommand.Run { try #require(try Viy.parseAsRoot(["debug", "run", "vm"] + words + ["--scheme", "S"]) as? DebugCommand.Run) }

    @Test func aProjectInTheFolderWhereItIsCalled() throws {
        let here = FileManager.default.currentDirectoryPath
        #expect(throws: (any Error).self) { try command("no-such/My.xcodeproj").found() }
        do { _ = try command("no-such/My.xcodeproj").found() } catch { #expect("\(error)".contains(here)) }
    }

    @Test func variables() throws {
        #expect(try command(".", "--env", "A=b=c", "--env", "B=", "--env", "C=\u{301}x").environment() == ["A": "b=c", "B": "", "C": "\u{301}x"])
        #expect(throws: (any Error).self) { try command(".", "--env", "A").environment() }
    }
}
