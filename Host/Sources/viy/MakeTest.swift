import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct MakeTestCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "make-test", abstract: "Make a ViyTest test from what an agent did in a VM.",
        discussion: """
        The test runs without an agent: see docs/guide/make-test.md. Without a file it prints the test.
          viy make-test vm Tests/SavesANote.swift --name "saves a note" --expect '{"element":{"id":"status"},"value":"saved"}'
        An expectation has one of element, window, app, text, file and command, and may have value, output or gone:
          {"window":"Settings","gone":true}   {"file":"~/note.txt"}   {"command":"cat ~/note.txt","output":"Hello"}
        They are checked in the VM first, so make the test while it runs. Of a VM that is off or deleted the journal still tells what was done.
        """)
    @Argument(help: "A VM, or the path of its journal: see viy journal.") var vm: String
    @Argument(help: "New file that ends in .swift.") var file: String?
    @Option(help: "What the test shows, in a few English words.") var name = "works"
    @Option(help: ArgumentHelp("What has to be so at the end, as JSON; may be given several times.", valueName: "json")) var expect: [String] = []
    @Option(help: "Whose work it is; the beginning is enough: mcp, cli. Without it the last agent, or else the command line.") var client: String?
    @OptionGroup var common: Common

    func expectations() throws -> [TestExpectation] {
        try expect.map { text in
            struct Known: Decodable { init(from d: any Decoder) throws { for k in try d.container(keyedBy: AnyKey.self).allKeys where !known.contains(k.stringValue) { throw ViyError(.badRequest, "An expectation has no \"\(k.stringValue)\".", hint: "It takes: \(known.sorted().joined(separator: ", ")).") } } }
            do { _ = try JSONDecoder().decode(Known.self, from: Data(text.utf8)); return try JSONDecoder().decode(TestExpectation.self, from: Data(text.utf8)) } catch let e as ViyError { throw e } catch {
                throw ViyError(.badRequest, "This expectation can't be read: \(text)", hint: #"It is JSON, such as {"file":"~/note.txt"}"#)
            }
        }
    }

    func run() throws {
        let expect = try expectations()
        let made: MadeTest
        if vm.contains("/") {
            made = try MadeTest(MadeTest.page(JournalFile(URL(fileURLWithPath: (vm as NSString).expandingTildeInPath)), home: common.home, you: "cli"), client: client, name: name, expect: expect, nil)
        } else {
            let from = try MadeTest.source(vm, home: common.home, you: "cli") { try VMClient(home: common.home, vm: vm).call($0, $1, timeout: $2).result }
            made = try MadeTest(from.page, client: client, name: name, expect: expect, from.call)
        }
        let url = try file.map(made.write)
        if common.json {
            struct Made: Encodable { var file, test: String?; var steps, expectations: Int; var remarks: [String] }
            return Output.json(Made(file: url?.path, test: url == nil ? made.text : nil, steps: made.draft.steps.count - made.draft.expectations, expectations: made.draft.expectations, remarks: made.remarks))
        }
        // The test alone on standard output, so that it can go into a file or a pipe.
        if let url { print((["Wrote \(url.path)."] + made.lines).joined(separator: "\n")) } else {
            print(made.text, terminator: "")
            FileHandle.standardError.write(Data(made.lines.map { "viy: \($0)\n" }.joined().utf8))
        }
    }
}

private let known: Set = ["element", "value", "window", "app", "text", "file", "command", "output", "gone"]
private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
