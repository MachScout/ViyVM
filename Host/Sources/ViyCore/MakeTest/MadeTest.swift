import Foundation
import ViyProtocol

/// A test made from a journal, for the command line and for agents.
public struct MadeTest: Sendable {
    public let draft: TestDraft
    public let remarks: [String]
    public var text: String { SwiftTest.text(draft) }

    /// `client` is the beginning of a name; without it whoever worked in the VM last. Without `call` the expectations are taken as they are.
    public init(_ page: JournalPage, client: String? = nil, name: String, expect: [TestExpectation], _ call: ExpectationCheck.Call?) throws {
        guard let client = client ?? TestMaker.client(in: page.entries) else { throw ViyError(.badRequest, "Nobody did anything in this VM in its last run that a test could repeat.", hint: "See what there is: viy journal \(page.head.vm ?? "")") }
        guard page.entries.contains(where: { $0.client.hasPrefix(client) }) else {
            throw ViyError(.badRequest, "The journal has nothing of \(client).", hint: "It has: \(Set(page.entries.map(\.client)).subtracting(["viy"]).sorted().joined(separator: ", "))")
        }
        let steps = try ExpectationCheck.steps(expect, call)
        let maker = TestMaker(page.head, page.entries, client: client, name: name, expect: steps, commands: expect.compactMap(\.command))
        draft = maker.draft
        var remarks = maker.remarks
        if call == nil, !expect.isEmpty { remarks.append("The VM is off, so nobody checked whether what has to be so is so.") }
        if let n = page.earlier, n > 0 { remarks.append("The VM had been started before, and only its last run is in the test. What was done earlier has to be added: see viy journal \(page.head.vm ?? "") --all.") }
        self.remarks = remarks
        guard !draft.steps.isEmpty else { throw ViyError(.badRequest, "Nothing was done that a test could repeat.", hint: remarks.dropFirst().joined(separator: " ")) }
    }

    /// The file has to be a new one: somebody may have worked on an older test.
    public func write(to path: String) throws -> URL {
        let url = URL(filePath: (path as NSString).expandingTildeInPath)
        guard url.pathExtension == "swift" else { throw ViyError(.badRequest, "The file of a test ends in .swift: \(url.path)") }
        do { try Data(text.utf8).write(to: url, options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists { throw ViyError(.badRequest, "\(url.path) is already there.", hint: "Take another name, or move the old file away.") } catch {
            throw ViyError(.badRequest, "Can't write \(url.path): \(error.localizedDescription)")
        }
        return url
    }

    /// In short what is in the test, and what a person has to know about it.
    public var lines: [String] {
        let n = draft.steps.count { $0.act != nil } - draft.expectations, e = draft.expectations
        return ["\(n) step\(n == 1 ? "" : "s"), \(e) expectation\(e == 1 ? "" : "s")."] + remarks
    }

    /// Journals on this Mac, also of a VM that is off or deleted.
    public static func page(_ f: JournalFile, home: Home, you: String) throws -> JournalPage {
        guard f.head.kind == .vm else { throw ViyError(.badRequest, "\(f.url.path) is the journal of an agent.", hint: "Tests are made from the journal of a VM: viy journal lists them.") }
        return JournalPage(head: f.head, entries: try f.entries().filter { !$0.client.hasPrefix("test-") }, you: you, earlier: home.runs(before: f))
    }

    /// The journal of the last run of a VM: from its runner, or from its file when it is off or deleted; then there is nobody to check expectations.
    public static func source(_ vm: String, home: Home, you: String, _ call: @escaping ExpectationCheck.Call) throws -> (page: JournalPage, call: ExpectationCheck.Call?) {
        do { return (try call("vm.journal", .object([:]), 30).decode(), call) } catch let e as ViyError where [.vmNotRunning, .vmNotFound].contains(e.code) {
            guard let f = home.journals(of: vm).first(where: { $0.head.kind == .vm }) else { throw e }
            return (try page(f, home: home, you: you), nil)
        }
    }
}
