import ArgumentParser
import Testing
import ViyProtocol
@testable import viy

@Suite struct MakeTestTests {
    private func expectations(_ words: String...) throws -> [TestExpectation] { try #require(try Viy.parseAsRoot(["make-test", "vm"] + words) as? MakeTestCommand).expectations() }

    @Test func jsonBecomesExpectations() throws {
        #expect(try expectations("a.swift", "--expect", #"{"element":{"id":"status"},"value":"saved"}"#, "--expect", #"{"file":"~/a","gone":true}"#) == [.init(element: ElementTarget(id: "status"), value: .string("saved")), .init(file: "~/a", gone: true)])
        #expect(try expectations().isEmpty && Viy.helpMessage().contains("make-test "))
    }

    @Test func wrongWordsAreNamed() {
        let e = #expect(throws: ViyError.self) { try expectations("--expect", #"{"windows":"a"}"#) }
        #expect(e?.message.contains("windows") == true && e?.hint?.contains("window") == true)
        #expect(throws: ViyError.self) { try expectations("--expect", "window=a") }
    }
}
