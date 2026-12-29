import ArgumentParser
import Foundation
import Testing
import ViyProtocol
@testable import viy

/// What is left of an error after `| tail -1`.
@Suite struct FailureTests {
    private func last(_ text: String) -> String { String(text.split(separator: "\n").last ?? "") }

    @Test func reasonAndHintShareTheLastLine() {
        #expect(Failure.text(ViyError(.vmNotFound, "There is no VM \"a\".", hint: "See: viy list")) == "viy: There is no VM \"a\". See: viy list\n")
        #expect(Failure.text(ViyError(.badRequest, "No folder")) == "viy: No folder\n")
        #expect(Failure.text(ViyError(.badRequest, "No folder", hint: "Make\nit")) == "viy: No folder. Make it\n")
        #expect(Failure.text(ViyError(.vmLimit, "")) == "viy: vm_limit\n")
    }

    @Test func listsComeBeforeTheReason() {
        let several = Failure.text(ViyError(.elementAmbiguous, "2 elements fit Button \"a. b\", and none was clicked:\ne1 Button\ne2 Button", hint: "Add role."))
        #expect(several == "     e1 Button\n     e2 Button\nviy: 2 elements fit Button \"a. b\", and none was clicked. Add role.\n")
        let log = Failure.text(ViyError(.vmFailed, "The runner of \"v\" ended unexpectedly. Last log lines:\none\ntwo"))
        #expect(log == "     Last log lines:\n     one\n     two\nviy: The runner of \"v\" ended unexpectedly.\n")
    }

    @Test func theFailedActionIsADetail() {
        let text = Failure.text(ViyError(.elementNotFound, "Action 2 of 3 failed. Action 1 is done; what comes after it was not.\nButton \"Save\": there is no such element after 5 s.\nThere are: Button \"Open\"", hint: "Look elsewhere."))
        #expect(text == """
                 Action 2 of 3 failed. Action 1 is done; what comes after it was not.
                 There are: Button "Open"
            viy: Button "Save": there is no such element after 5 s. Look elsewhere.

            """)
    }

    @Test(arguments: [["stat", "vm"], ["stop"], ["stop", "vm", "--forse"], ["exec", "vm", "--timeout", "soon"], ["clone", "a", "b", "--new-identity", "--keep-identity"]])
    func wordsThatCantBeReadToo(words: [String]) throws {
        let e = try #require(throws: (any Error).self) { try Viy.parseAsRoot(words) }
        let text = try #require(Failure.badWords(e)), message = Viy.message(for: e)
        #expect(!message.isEmpty && last(text).hasPrefix("viy: \(message.split(separator: "\n")[0])"), "\(text)")
        #expect(!text.contains("Error:"))
    }

    @Test func otherEndsAreLeftAlone() throws {
        // `viy exec` hands on the code of the command in the VM.
        #expect(Failure.badWords(ExitCode(64)) == nil && Failure.badWords(ExitCode(3)) == nil)
        let help = try #require(throws: (any Error).self) { var c = try Viy.parseAsRoot(["input", "--help"]); try c.run() }
        #expect(Failure.badWords(help) == nil)
    }
}
