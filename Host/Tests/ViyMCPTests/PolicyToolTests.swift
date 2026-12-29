import Foundation
import MCP
import Synchronization
import Testing
import ViyProtocol
@testable import ViyCore
@testable import ViyMCP

@Suite struct PolicyToolTests {
    private final class Room: Sendable {
        let home: Home, desk: HomeDesk
        init(patience: Double = 20, window: Bool = true) throws {
            home = Home(url: FileManager.default.temporaryDirectory.appending(path: "viy-tools-\(UUID().uuidString.prefix(8))"))
            let entries = Entries()
            desk = HomeDesk(home, client: "mcp-1", patience: patience, window: { window }, record: { entries.add($0) })
            self.entries = entries
            for (kind, name) in [(Home.Kind.vms, "a"), (.images, "img")] {
                let url = home.folder(kind).appending(path: name)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                for f in ["disk.img", "nvram.bin"] { try Data("x".utf8).write(to: url.appending(path: f)) }
                try VMBundle(url: url, config: VMConfig(hardwareModel: MachineIdentity.v1Model(), machineIdentifier: MachineIdentity.identifier(ecid: 5), macAddress: MachineIdentity.randomMAC(), cpuCount: 4, cpuCountMin: 2, memorySize: 1 << 33, memorySizeMin: 1 << 32), meta: VMMeta()).save()
            }
        }
        let entries: Entries, asked = Mutex<[Question]>([])
        deinit { try? FileManager.default.removeItem(at: home.url) }
        var access: HomeAccess { HomeAccess(home, executable: URL(filePath: "/usr/bin/false"), desk: desk) }
        /// Answers the next question from another thread, as ViyVM.app does.
        func answer(_ a: Question.Answer) {
            Thread.detachNewThread { [self] in
                let box = QuestionBox(home)
                for _ in 0..<1000 { if let q = box.open().first { asked.withLock { $0.append(q) }; box.answer(q.id, a); return }; usleep(10_000) }
            }
        }
        func code(_ f: () throws -> Void) -> ViyError.Code? { do { try f(); return nil } catch { return (error as? ViyError)?.code ?? .internalError } }
        var isThere: Bool { (try? home.find("a")) != nil }
    }
    private final class Entries: Sendable {
        private let all = Mutex<[JournalEntry]>([])
        func add(_ e: JournalEntry) { all.withLock { $0.append(e) } }
        var answers: [String] { all.withLock { $0.compactMap { $0.params?["answer"]?.string } } }
        var vms: [String?] { all.withLock { $0.map(\.vm) } }
    }

    @Test func everyToolIsSorted() {
        #expect(ToolList.all.map(\.name).filter { !ToolPolicy.knows($0) } == [], "sort them in ToolPolicy.swift")
        for t in ToolList.files.flatMap({ $0.all }) where t.inputSchema.objectValue?["properties"]?.objectValue?["file"] != nil { #expect(ToolPolicy.writes[t.name] == "file", "\(t.name) writes a file on this Mac") }
        #expect(ToolList.all.filter { $0.inputSchema.objectValue?["properties"]?.objectValue?["project"] != nil }.map(\.name) == Array(ToolPolicy.builds.keys))
        #expect(ToolPolicy.throughRunner.isDisjoint(with: ToolPolicy.here))
    }

    @Test func aBuildIsAskedOnceForAProject() throws {
        let r = try Room(), p = r.home.url.appending(path: "My.xcodeproj").path
        try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        r.answer(.no); #expect(r.code { _ = try r.access.allowBuilding(p, vm: "a") } == .notApproved)
        r.asked.withLock { #expect($0.count == 1 && $0[0].kind == .builds && $0[0].details.hasSuffix("/My.xcodeproj")) }
        try r.home.changePolicy("a") { $0.set(.builds, .ask) }
        r.answer(.always); try r.access.allowBuilding(p, vm: "a")(); try r.access.allowBuilding(p, vm: "a")()
        #expect(r.code { _ = try r.access.allowBuilding(r.home.url.path + "/Other.xcodeproj", vm: "b") } != nil)
        try r.home.changePolicy("a") { $0.set(.builds, .deny) }; #expect(r.code { _ = try r.access.allowBuilding(p, vm: "a") } == .notAllowed)
        #expect(r.entries.answers == ["no", "always", "deny"])
        // What was built is not changed by an agent before it is copied.
        #expect(try r.home.protectedPlaces(support: r.home.url).contains(HostPath(r.home.url.path + "/xcode")))
    }

    @Test func untilTheMachineStopsEndsWithTheMachine() throws {
        let r = try Room(), p = r.home.url.appending(path: "My.xcodeproj").path
        try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        r.answer(.run); try r.access.allowBuilding(p, vm: "a")(); try r.access.allowBuilding(p, vm: "a")()
        #expect(try r.home.policy("a").untilStop == [Grant(.builds, HostPath(p).path)] && r.entries.answers == ["run"])
        // As the runner does when the VM stops and starts.
        try r.home.changePolicy("a") { $0.untilStop = [] }
        r.answer(.no); #expect(r.code { _ = try r.access.allowBuilding(p, vm: "a") } == .notApproved)
        // Nobody here sees when a VM on another Mac stops.
        r.answer(.once); _ = try r.desk.passBuild(p, vm: nil, far: "studio/v")
        #expect(r.asked.withLock { $0.last?.choices } == [.once, .always, .no])
    }

    @Test func withoutRulesAllGoesOn() throws {
        let r = try Room()
        try r.access.clone("img", to: "b", .automatic, state: true); try r.access.delete("a")
        #expect(!r.isThere && r.entries.answers.isEmpty)
    }

    @Test func forbiddenIsNotDone() throws {
        let r = try Room()
        try r.home.changePolicy("a") { $0 = Policy(.looking) }; try r.home.changePolicy(nil) { $0[.make] = .deny }
        #expect(r.code { try r.access.delete("a") } == .notAllowed && r.isThere)
        #expect(r.code { try r.access.start("a", wait: false, fresh: false, network: false, recovery: false) } == .notAllowed)
        #expect(r.code { try r.access.clone("img", to: "b", .automatic, state: true) } == .notAllowed && (try? r.home.find("b")) == nil)
        #expect(r.entries.answers == ["deny", "deny", "deny"])
    }

    @Test func deletingIsAskedEachTime() throws {
        let r = try Room()
        try r.home.changePolicy("a") { $0[.delete] = .ask }
        r.answer(.no); #expect(r.code { try r.access.delete("a") } == .notApproved && r.isThere)
        // Exactly the same is not asked again by this agent.
        #expect(r.code { try r.access.delete("a") } == .notApproved && r.entries.answers == ["no", "no"])
        let other = try Room(); try other.home.changePolicy("a") { $0[.delete] = .ask }
        other.answer(.once); try other.access.delete("a"); #expect(!other.isThere)
    }

    @Test func makingCanBeAllowedForLonger() throws {
        let r = try Room()
        try r.home.changePolicy(nil) { $0[.make] = .ask; $0[.root] = .deny }
        r.answer(.run); try r.access.clone("img", to: "b", .automatic, state: true); try r.access.clone("img", to: "c", .automatic, state: true)
        #expect(r.entries.answers == ["run"])
        #expect(try r.home.policy("b")[.root] == .deny && r.home.policy("b")[.make] == .allow)
        // What can't work is not asked.
        #expect(r.code { try r.access.clone("none", to: "d", .automatic, state: true) } == .vmNotFound)
    }

    /// Also one that says the same as before: the person wants to be asked again.
    @Test func aNewRuleEndsWhatWasAnswered() throws {
        let r = try Room(), pass = { try r.desk.pass([.power], vm: "a", "start") }
        try r.home.changePolicy("a") { $0[.power] = .ask }
        r.answer(.run); try pass(); try pass()
        // Another answer is no change of the rules.
        try r.home.changePolicy("a") { $0.untilStop = [Grant(.commands)] }; try pass()
        try r.home.changePolicy("a") { $0.set(.power, .ask) }
        r.answer(.no); #expect(r.code(pass) == .notApproved); #expect(r.code(pass) == .notApproved)
        try r.home.changePolicy("a") { $0.forget() }
        r.answer(.once); try pass()
        #expect(r.entries.answers == ["run", "no", "no", "once"])
    }

    @Test func alwaysIsKeptInTheRules() throws {
        let r = try Room()
        try r.home.changePolicy(nil) { $0[.make] = .ask }
        r.answer(.always); try r.desk.pass([.make], vm: nil, "x")
        #expect(try r.home.policy(nil).always == [Grant(.make)])
    }

    @Test func networkControlNeedsItsOwnRule() throws {
        let r = try Room()
        try r.home.changePolicy("a") { $0[.network] = .deny }
        #expect(r.code { try r.access.start("a", wait: false, fresh: false, network: true, recovery: false) } == .notAllowed)
    }

    @Test func nobodyIsThere() throws {
        let r = try Room(patience: 0.3), none = try Room(window: false)
        for x in [r, none] { try x.home.changePolicy("a") { $0[.delete] = .ask }; #expect(x.code { try x.access.delete("a") } == .notApproved && x.isThere && x.entries.answers == ["nobody"] && QuestionBox(x.home).open().isEmpty) }
    }

    @Test func picturesGoOnlyWhereTheyMay() throws {
        let r = try Room(), h = r.home.url.path, never: () throws -> Void = { Issue.record("no question is needed") }
        #expect(r.code { _ = try r.desk.passWriting("\(h)/vms/a/policy.png", vm: "a", ask: never) } == .notAllowed)
        let still = try r.desk.passWriting("\(h)/x.png", vm: "a", ask: never); try still()
        try FileManager.default.createSymbolicLink(atPath: "\(h)/x.png", withDestinationPath: "\(h)/vms/a/nvram.bin")
        #expect(r.code { try still() } == .notAllowed)
        try r.home.changePolicy("a") { $0[.files] = .deny }
        #expect(r.code { _ = try r.desk.passWriting("\(h)/y.png", vm: "a", ask: never) } == .notAllowed)
        try r.home.changePolicy("a") { $0[.files] = .ask }
        let asked = Mutex(0)
        _ = try r.desk.passWriting("\(h)/y.png", vm: "a") { asked.withLock { $0 += 1 } }
        #expect(asked.withLock { $0 } == 1)
    }
    /// It may be off a moment later, and then nobody has allowed it.
    @Test func whatRunsIsNotDoneWithoutAQuestion() throws {
        let r = try Room(), lock = try VMLock(r.home.folder(.vms).appending(path: "a"), .exclusive)
        for k in [PolicyKind.delete, .power] { try r.home.changePolicy("a") { $0[k] = .ask } }
        #expect(r.code { try r.access.delete("a") } == .vmInUse && r.code { try r.access.start("a", wait: false, fresh: false, network: false, recovery: false) } == .vmInUse)
        lock.release(); #expect(r.isThere && r.entries.answers.isEmpty)
    }

    @Test func aPathForAnotherMacIsLookedAtAgain() throws {
        let r = try Room(), h = r.home.url.path
        let still = try r.desk.passFiles([FileUse("\(h)/x.mov", writes: true)], far: "studio/t"); try still()
        try FileManager.default.createSymbolicLink(atPath: "\(h)/x.mov", withDestinationPath: "\(h)/vms/a/nvram.bin")
        #expect(r.code { try still() } == .notAllowed)
    }

    @Test func filesForAnotherMacAreJudgedHere() throws {
        let r = try Room(), h = r.home.url.path, film = FileUse("\(h)/x.mov", writes: true)
        try r.desk.passFiles([film], far: "studio/t")
        #expect(r.code { try r.desk.passFiles([FileUse("\(h)/vms/a/policy.json", writes: true)], far: "studio/t") } == .notAllowed)
        try r.home.changePolicy(nil) { $0[.files] = .ask }
        r.answer(.run); try r.desk.passFiles([film], far: "studio/t"); try r.desk.passFiles([film], far: "studio/t")
        // Yes to one file is not yes to another.
        r.answer(.no); #expect(r.code { try r.desk.passFiles([FileUse("\(h)/y.mov", writes: true)], far: "studio/t") } == .notApproved)
        try r.home.changePolicy(nil) { $0[.files] = .deny }
        #expect(r.code { try r.desk.passFiles([FileUse("/etc/hosts", writes: false)], far: "studio/t") } == .notAllowed)
        #expect(r.entries.answers == ["deny", "run", "no", "deny"])
    }

    /// The person decides by the first line: which machine it is, and which way a file goes.
    @Test func aQuestionAboutAVMOnAnotherMacNamesIt() throws {
        let r = try Room(), h = r.home.url.path, far = "studio/t"
        try r.home.changePolicy(nil) { $0[.files] = .ask; $0[.power] = .ask; $0[.delete] = .ask }
        r.answer(.once); try r.desk.passFiles([FileUse("\(h)/x.mov", writes: true)], far: far)
        r.answer(.once); try r.desk.passFiles([FileUse("\(h)/x.mov", writes: true, replaces: true)], far: far)
        r.answer(.once); try r.desk.passFiles([FileUse("\(h)/x.dmg", writes: false)], far: far)
        r.answer(.once); try r.desk.pass([.power], vm: nil, far: far, "stop \(far)")
        r.answer(.no); #expect(r.code { try r.desk.pass([.delete], vm: nil, far: far, "delete \(far)") } == .notApproved)
        let asked = r.asked.withLock { $0 }
        #expect(Speech.test(in: .en) { asked.map { $0.title.replacing("An agent (mcp-1) wants to ", with: "") } } == [
            "write to this Mac from “studio/t”", "write to this Mac from “studio/t”, and may replace what is there", "take a file of this Mac into “studio/t”",
            "start, pause, stop or save “studio/t”", "delete the machine “studio/t” or its saved state"])
        // The rules for new VMs are the ones that would change.
        #expect(Speech.test(in: .en) { asked[0].button(.always) } == "Always" && asked.allSatisfy { $0.vm == nil })
        #expect(r.entries.vms == Array(repeating: far, count: 5))
    }
}
