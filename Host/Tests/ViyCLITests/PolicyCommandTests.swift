import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import viy

@Suite struct PolicyCommandTests {
    private func rules(_ words: String..., from old: Policy = Policy()) throws -> Policy {
        let c = try #require(try Viy.parseAsRoot(["policy"] + words) as? PolicyCommand)
        var p = old; try c.apply(to: &p); return p
    }
    private let tmp = (try? Home.ruleFolder("/tmp")) ?? ""

    @Test func whatIsGivenReplacesItsRule() throws {
        let p = try rules("vm", "--commands", "ask", "--files", "/tmp", "--network", "deny")
        #expect(p[.commands] == .ask && p.folders == ["/private/tmp"] && p[.files] == .deny && p[.network] == .deny && p[.input] == .allow)
        let q = try rules("vm", "--files", "ask", from: p)
        #expect(q.folders == [] && q[.files] == .ask && q[.commands] == .ask)
        #expect(try rules("vm", "--files", "ask", "--files", "/tmp", from: p).folders == [tmp])
        #expect(try rules("vm", "--files", "allow", from: p)[.files] == .allow)
    }

    @Test func accounts() throws {
        let p = try rules("vm", "--accounts", "deny", "--accounts", "mail=ask", "--accounts", "a=b=allow")
        #expect(p[.accounts] == .deny && p.accounts == ["mail": .ask, "a=b": .allow])
        #expect(try rules("vm", "--accounts", "bank=deny", from: p).accounts == ["bank": .deny])
    }

    @Test func aPresetAndMore() throws {
        var old = Policy(); old.folders = [tmp]; old.always = [ViyCore.Grant(.root)]
        #expect(try rules("vm", "--preset", "careful", from: old) == Policy(.careful))
        let p = try rules("vm", "--preset", "careful", "--root", "deny"); #expect(p[.root] == .deny && p[.files] == .ask)
        #expect(try rules("vm", "--preset", "looking")[.make] == .allow && rules("--new-vms", "--preset", "looking")[.make] == .deny)
        old.untilStop = [ViyCore.Grant(.commands)]
        let q = try rules("vm", "--forget-answers", from: old); #expect(q.always.isEmpty && q.untilStop.isEmpty && q.folders == [tmp])
        #expect(try rules("vm", "--root", "ask", from: old).always.isEmpty && rules("vm", "--network", "ask", from: old).always == old.always)
        #expect(try rules("vm", "--commands", "ask", from: old).untilStop.isEmpty)
    }

    @Test(arguments: [["policy"], ["policy", "vm", "--new-vms"], ["policy", "vm", "--make", "deny"], ["policy", "vm", "--commands", "maybe"]])
    func wrongWords(words: [String]) { #expect(throws: (any Error).self) { try Viy.parseAsRoot(words) } }

    @Test func wrongRules() {
        for w in [["--files", "ask", "--files", "deny"], ["--files", "/no/such/folder"], ["--accounts", "mail"], ["--accounts", "=deny"], ["--accounts", "ask", "--accounts", "deny"]] {
            #expect(throws: ViyError.self) { var p = Policy(); try (Viy.parseAsRoot(["policy", "vm"] + w) as! PolicyCommand).apply(to: &p) }
        }
    }

    @Test func showingChangesNothing() throws { #expect(try (Viy.parseAsRoot(["policy", "vm", "--json"]) as? PolicyCommand)?.changes == false && Viy.helpMessage().contains("policy")) }
}
