import AppKit
import Foundation
import Synchronization
import Testing
import ViyProtocol
@testable import ViyCore
@testable import ViyRunner

@Suite @MainActor struct PolicyDeskTests {
    /// A desk without a VM and without a window.
    @MainActor private final class Room {
        let home: Home, vm: URL
        var shown: [Question] = [], journal: [JournalEntry] = []
        private(set) var desk: PolicyDesk!
        init(patience: Double = 20, _ rules: (inout Policy) -> Void = { _ in }) throws {
            home = Home(url: FileManager.default.temporaryDirectory.appending(path: "viy-desk-\(UUID().uuidString.prefix(8))")); vm = home.folder(.vms).appending(path: "a")
            try Home.changePolicy(in: vm, rules)
            let home = home
            desk = PolicyDesk(vm: "a", folder: vm, box: QuestionBox(home), protected: { try home.protectedPlaces(support: home.url.appending(path: "support"), programs: []) }, names: { $0 == "macos" ? ["macos", "macos:img"] : [$0] }, patience: patience) { [weak self] in self?.journal.append($0) }
            desk.show = { [weak self] in self?.shown = $0 }
        }
        deinit { try? FileManager.default.removeItem(at: home.url) }

        func ask(_ m: String, _ p: [String: JSONValue] = [:], client: String = "mcp-1") -> Task<ViyError.Code?, Never> {
            Task { do { _ = try await desk.pass(Request(id: 1, method: m, params: .object(p)), client: client); return nil } catch { return (error as? ViyError)?.code ?? .internalError } }
        }
        func run(_ s: String, client: String = "mcp-1") -> Task<ViyError.Code?, Never> { ask("vm.exec", ["shell": .string(s)], client: client) }
        /// Waits until so many questions are open.
        func questions(_ n: Int = 1) async throws -> [Question] {
            for _ in 0..<500 { if shown.count == n { return shown }; try await Task.sleep(for: .milliseconds(10)) }
            Issue.record("\(shown.count) questions, not \(n)"); throw CancellationError()
        }
        var answers: [String] { journal.filter { $0.action == "policy" }.compactMap { $0.params?["answer"]?.string } }
    }

    @Test func withoutRulesNothingIsAsked() async throws {
        let r = try Room()
        #expect(await r.run("id").value == nil); #expect(await r.ask("vm.stop").value == nil); #expect(await r.ask("vm.copy", ["direction": .string("to_vm"), "hostPath": .string("/etc/hosts"), "vmPath": .string("/tmp")]).value == nil)
        #expect(r.journal.isEmpty)
    }

    @Test func whatIsForbiddenIsRefusedAtOnce() async throws {
        let r = try Room { $0 = Policy(.looking) }
        for m in ["vm.input", "vm.exec", "vm.stop", "vm.net_set", "vm.permission", "vm.type_credential", "vm.brand_new", "vm.record_start"] { #expect(await r.ask(m, m == "vm.record_start" ? ["path": .string("/tmp/x.mov")] : [:]).value == .notAllowed, "\(m)") }
        for m in ["vm.state", "vm.screenshot", "vm.elements", "vm.wait_for", "vm.record_start"] { #expect(await r.ask(m).value == nil, "\(m)") }
        // People, tests and the terminal have no rules.
        for c in ["cli-1", "app", "test-1"] { #expect(await r.run("id", client: c).value == nil, "\(c)") }
        #expect(r.shown.isEmpty && r.answers.allSatisfy { $0 == "deny" } && r.journal.first?.action == "policy.rules")
    }

    @Test func onceIsOnce() async throws {
        let r = try Room { $0[.commands] = .ask }, first = r.run("id"), q = try await r.questions()[0]
        #expect(q.details == "id" && q.vm == "a" && q.client == "mcp-1" && q.kind == .commands && q.shown && QuestionBox(r.home).open().map(\.id) == [q.id])
        r.desk.answer(q.id, .once)
        #expect(await first.value == nil); #expect(r.shown.isEmpty); #expect(QuestionBox(r.home).open().isEmpty)
        let second = r.run("id"); r.desk.answer(try await r.questions()[0].id, .no)
        #expect(await second.value == .notApproved); #expect(r.answers == ["once", "no"])
    }

    @Test func untilItStopsAndAlways() async throws {
        let r = try Room { $0[.commands] = .ask; $0[.root] = .ask }
        let a = r.run("one"); r.desk.answer(try await r.questions()[0].id, .run)
        #expect(await a.value == nil); #expect(await r.run("two").value == nil)
        #expect(try Home.policy(in: r.vm).always.isEmpty)
        #expect(try Home.policy(in: r.vm).untilStop == [Grant(.commands)])
        // Commands as the user are not commands as root.
        let b = r.ask("vm.exec", ["shell": .string("id"), "root": .bool(true)]); r.desk.answer(try await r.questions()[0].id, .always)
        #expect(await b.value == nil)
        #expect(try Home.policy(in: r.vm).always == [Grant(.root)])
        #expect(await r.ask("vm.exec_root", ["shell": .string("ls"), "root": .bool(true)]).value == nil)
    }

    /// Otherwise a person who has thought better of it could only stop the VM.
    @Test func whatWasAnsweredCanBeTakenBack() async throws {
        let r = try Room { $0[.commands] = .ask }
        func answer(_ a: Question.Answer) async throws { let t = r.run("rm x"); r.desk.answer(try await r.questions()[0].id, a); #expect(await t.value == (a == .no ? .notApproved : nil)) }
        try await answer(.run); #expect(await r.run("ls").value == nil)
        try Home.changePolicy(in: r.vm) { $0.set(.commands, .ask) }
        try await answer(.no); #expect(await r.run("rm x").value == .notApproved)
        // After a change of the rules also a "no" is no longer the last word.
        try Home.changePolicy(in: r.vm) { $0[.network] = .deny }
        try await answer(.run)
        try Home.changePolicy(in: r.vm) { $0.untilStop = [] }
        try await answer(.once)
        #expect(r.answers.filter { $0 == "no" }.count == 2)
    }

    @Test func answersEndWithTheRun() async throws {
        let r = try Room { $0[.commands] = .ask }, a = r.run("one"); r.desk.answer(try await r.questions()[0].id, .run); _ = await a.value
        r.desk.set(closed: true)
        #expect(try Home.policy(in: r.vm).untilStop.isEmpty)
        // Of a run that ended without a word they are still there.
        let next = try Room { $0[.commands] = .ask; $0.untilStop = [Grant(.commands)] }
        #expect(try Home.policy(in: next.vm).untilStop.isEmpty)
    }

    @Test func aNoIsNotAskedAgain() async throws {
        let r = try Room { $0[.commands] = .ask }, a = r.run("rm x")
        r.desk.answer(try await r.questions()[0].id, .no)
        #expect(await a.value == .notApproved); #expect(await r.run("rm x").value == .notApproved); #expect(r.shown.isEmpty)
        let other = r.run("ls"); _ = try await r.questions(); other.cancel(); _ = await other.value
        #expect(r.shown.isEmpty)
    }

    @Test func nobodyAnswers() async throws {
        let r = try Room(patience: 0.4) { $0[.commands] = .ask }
        #expect(await r.run("id").value == .notApproved); #expect(r.answers == ["nobody"]); #expect(r.shown.isEmpty); #expect(QuestionBox(r.home).open().isEmpty)
    }

    @Test func anAnswerFromTheApplicationCounts() async throws {
        let r = try Room { $0[.commands] = .ask }, a = r.run("id"), q = try await r.questions()[0]
        #expect(QuestionBox(r.home).answer(q.id, .once))
        #expect(await a.value == nil)
    }

    @Test func severalWaitInTheirOrder() async throws {
        let r = try Room { $0[.commands] = .ask; $0[.network] = .ask }
        let a = r.run("one"); _ = try await r.questions(1)
        let b = r.run("two", client: "mcp-2"); _ = try await r.questions(2)
        let c = r.ask("vm.net_set"); let all = try await r.questions(3)
        #expect(all.map(\.client) == ["mcp-1", "mcp-2", "mcp-1"])
        // One answer settles all that it is about, and leaves the rest open.
        r.desk.answer(all[0].id, .run)
        #expect(await a.value == nil); #expect(await b.value == nil)
        #expect(try await r.questions(1)[0].kind == .network)
        r.desk.answer(all[2].id, .no); #expect(await c.value == .notApproved)
    }

    @Test func aChangeOfTheRulesSettlesAQuestion() async throws {
        let r = try Room { $0[.commands] = .ask; $0[.network] = .ask }, a = r.run("id"); _ = try await r.questions(1)
        let b = r.ask("vm.net_set"); _ = try await r.questions(2)
        try Home.changePolicy(in: r.vm) { $0[.commands] = .allow; $0[.network] = .deny }
        #expect(await a.value == nil); #expect(await b.value == .notAllowed); #expect(r.shown.isEmpty)
    }

    @Test func whenItIsSwitchedOffNobodyIsAsked() async throws {
        let r = try Room { $0[.commands] = .ask }, a = r.run("id"); _ = try await r.questions()
        r.desk.set(closed: true)
        #expect(await a.value == .notApproved); #expect(await r.run("ls").value == .notApproved); #expect(r.shown.isEmpty); #expect(r.answers.first == "ending")
    }

    @Test func theWaitingAgentIsKeptAndAGoneOneIsNot() async throws {
        let r = try Room { $0[.commands] = .ask }, pings = Mutex(0)
        let code = await ClientServer.$ping.withValue({ pings.withLock { $0 += 1; return $0 < 2 } }) { await r.run("id").value }
        #expect(code == .notApproved && pings.withLock { $0 } == 2 && r.answers == ["gone"])
    }

    @Test func rulesThatCanNotBeReadAllowOnlyLooking() async throws {
        let r = try Room()
        try Data("{".utf8).write(to: r.vm.appending(path: "policy.json"))
        #expect(await r.run("id").value == .notAllowed); #expect(await r.ask("vm.screenshot").value == nil); #expect(await r.run("id", client: "cli-1").value == nil)
    }

    @Test func aRuleForOneNameOfTheUserHoldsForAll() async throws {
        let r = try Room { $0.accounts = ["macos:img": .deny] }
        #expect(await r.ask("vm.type_credential", ["account": .string("macos"), "field": .string("password")]).value == .notAllowed)
        #expect(await r.ask("vm.type_credential", ["account": .string("mail"), "field": .string("password")]).value == nil)
    }

    private let page = AccountPlace(app: AppInfo(pid: 5, name: "Safari", bundleID: "com.apple.Safari"), page: "https://good.example", field: "the password field \"P\"")
    private func type(_ r: Room, _ look: @escaping @MainActor () throws -> AccountPlace) -> Task<Result<AccountPlace?, ViyError>, Never> {
        let desk = r.desk!
        return Task { do { return .success(try await desk.pass(Request(id: 1, method: "vm.type_credential", params: .object(["account": .string("mail"), "field": .string("password")])), client: "mcp-1", look: { try look() }).place) } catch { return .failure(error as! ViyError) } }
    }

    @Test func nobodyIsAskedForWhatCanNotBeTyped() async throws {
        let r = try Room { $0[.accounts] = .ask }
        #expect(await type(r) { throw ViyError(.notSecureField, "x") }.value == .failure(ViyError(.notSecureField, "x")))
        #expect(r.shown.isEmpty && r.answers.isEmpty)
        // What a rule decides alone needs no look, and nothing in the VM is touched.
        for (d, c) in [(Decision.deny, ViyError.Code.notAllowed), (.allow, nil)] as [(Decision, ViyError.Code?)] {
            try Home.changePolicy(in: r.vm) { $0[.accounts] = d }
            let got = await type(r) { Issue.record("looked"); return AccountPlace() }.value
            if case .failure(let e) = got { #expect(e.code == c) } else { #expect(c == nil) }
        }
    }

    @Test func alwaysMeansThisPlace() async throws {
        let r = try Room { $0[.accounts] = .ask }, page = page
        let a = type(r) { page }, q = try await r.questions()[0]
        #expect(q.details.contains("application: Safari (com.apple.Safari)") && q.details.contains("page from: https://good.example") && q.details.contains("the password field \"P\"") && q.choices.contains(.always))
        r.desk.answer(q.id, .always)
        #expect(await a.value == .success(page))
        #expect(try Home.policy(in: r.vm).always == [Grant(account: "mail", at: "com.apple.Safari / https://good.example")])
        #expect(await type(r) { page }.value == .success(page)); #expect(r.shown.isEmpty)
        var evil = page; evil.page = "https://evil.example"
        let b = type(r) { [evil] in evil }; r.desk.answer(try await r.questions()[0].id, .no)
        guard case .failure(let e) = await b.value else { Issue.record("typed on another page"); return }
        #expect(e.code == .notApproved)
        #expect(r.journal.contains { $0.params?["place"]?.string == "com.apple.Safari / https://evil.example" })
    }

    /// A page that was given a login can show it as the name of a field.
    @Test func whatTheGuestSaysIsCleanedForTheQuestion() async throws {
        let r = try Room { $0[.accounts] = .ask }, desk = r.desk!; var place = page; place.field = "the ordinary field \"me@example.com\""
        let a = Task { [place] in _ = try? await desk.pass(Request(id: 1, method: "vm.type_credential", params: .object(["account": .string("mail"), "field": .string("password")])), client: "mcp-1", look: { place }, clean: { $0.replacing("me@example.com", with: "‹mail.login›") }) }
        let q = try await r.questions()[0]
        #expect(q.details.contains("‹mail.login›") && !q.details.contains("me@example") && QuestionBox(r.home).open().allSatisfy { !$0.details.contains("me@example") })
        desk.answer(q.id, .no); await a.value
    }

    /// Also an answer that ViyVM 0.1.0 kept, which named no place.
    @Test func whereNobodyCanTellItIsAskedEachTime() async throws {
        let r = try Room { $0[.accounts] = .ask; $0.always = [Grant(.accounts, "mail")] }, page = page
        var blind = page; blind.page = nil
        for place in [blind, AccountPlace()] {
            let a = type(r) { place }, q = try await r.questions()[0]
            #expect(q.choices == [.once, .no]); r.desk.answer(q.id, .once); #expect(await a.value == .success(place))
        }
        let a = type(r) { page }; r.desk.answer(try await r.questions()[0].id, .once); #expect(await a.value == .success(page))
        // Its own steps in System Settings are still allowed by it.
        try Home.changePolicy(in: r.vm) { $0[.permissions] = .allow; $0.always = [Grant(.accounts, "macos")] }
        #expect(await r.ask("vm.permission").value == nil)
    }

    @Test func anAgentCanNotSpeakForAPerson() {
        let r = Request(id: 1, method: "vm.stop", params: .object(["person": .bool(true), "force": .bool(true)]))
        #expect(PolicyDesk.honest(r, "mcp-1").params == .object(["force": .bool(true)]) && PolicyDesk.honest(r, "app").params == r.params)
    }

    @Test func whatChangedDuringTheQuestionIsNotDone() async throws {
        let r = try Room { $0[.files] = .ask }, t = r.home.url.appending(path: "t"), files = FileManager.default
        try files.createDirectory(at: t.appending(path: "good"), withIntermediateDirectories: true); try files.createDirectory(at: t.appending(path: "bad"), withIntermediateDirectories: true)
        for d in ["good", "bad"] { try Data(d.utf8).write(to: t.appending(path: "\(d)/f")) }
        let p: [String: JSONValue] = ["direction": .string("to_vm"), "hostPath": .string(t.path + "/good/f"), "vmPath": .string("/tmp/")]
        func swap() throws { try files.removeItem(at: t.appending(path: "good")); try files.createSymbolicLink(at: t.appending(path: "good"), withDestinationURL: t.appending(path: "bad")) }

        // After it was allowed, and before the file is opened.
        let desk = r.desk!, passed = Task { try await desk.pass(Request(id: 1, method: "vm.copy", params: .object(p)), client: "mcp-1") }
        desk.answer(try await r.questions()[0].id, .once)
        let still = try await passed.value.still
        try still()
        // While the question is open.
        let a = r.ask("vm.copy", p), q = try await r.questions()[0]
        try swap()
        #expect(throws: ViyError.self) { try still() }
        desk.answer(q.id, .once)
        #expect(await a.value == .notAllowed)
    }

    /// Every method of a file of its own has a rule too.
    @Test func methodsWithAFileAreSorted() {
        for f in Methods.files { for m in f.acts.keys { #expect(Sorting.knows(m), "\(m)") } }
        for (m, acts) in Methods.files.flatMap({ $0.acts }) where acts { #expect(!Sorting.looks.contains(m), "\(m)") }
    }

    /// The client's own patience is shorter than that of a question.
    @Test func aClientWaitsForThePerson() async throws {
        let r = try Room(patience: 30) { $0[.commands] = .ask }, desk = r.desk!, home = r.home
        try VMBundle(url: r.vm, config: VMConfig(hardwareModel: MachineIdentity.v1Model(), machineIdentifier: MachineIdentity.identifier(ecid: 5), macAddress: MachineIdentity.randomMAC(), cpuCount: 4, cpuCountMin: 2, memorySize: 1 << 33, memorySizeMin: 1 << 32), meta: VMMeta()).save()
        let server = try ClientServer(path: home.socketURL("a").path) { request, client in _ = try await desk.pass(request, client: client.clientId ?? ""); return Reply(.int(7)) }
        defer { server.close() }
        let call = Task.detached { try VMClient(home: home, vm: "a", clientId: "mcp-1").call("vm.exec", .object(["shell": .string("id")]), timeout: 5).result }
        let q = try await r.questions()[0]
        try await Task.sleep(for: .seconds(7))
        desk.answer(q.id, .once)
        #expect(try await call.value == .int(7))
    }
}

@Suite @MainActor struct QuestionPanelTests {
    /// What matters may stand below what the window shows.
    @Test func aLongTextIsReadToItsEndFirst() async throws {
        let p = QuestionPanel(), q = Question(vm: "a", client: "mcp-1", kind: .root, details: (1...80).map { "line \($0)" }.joined(separator: "\n"), choices: [.once, .no])
        var got: [Question.Answer] = []; p.onAnswer = { got.append($1) }
        p.update([q]); defer { p.update([]) }
        try await Task.sleep(for: .seconds(1.2))
        #expect(!p.press(.once) && got.isEmpty)
        func scroll(_ v: NSView) -> NSScrollView? { v as? NSScrollView ?? v.subviews.lazy.compactMap(scroll).first }
        let s = try #require(scroll(p.view)), text = try #require(s.documentView)
        p.view.layoutSubtreeIfNeeded()
        s.contentView.scroll(to: NSPoint(x: 0, y: text.frame.maxY - s.contentView.bounds.height))
        // With other tests at the same time the moment in which nothing can be pressed may take longer.
        for _ in 0..<300 where got.isEmpty { p.press(.once); try await Task.sleep(for: .milliseconds(10)) }
        #expect(got == [.once])
    }

    @Test func itShowsOneAndListensOnlyAfterAMoment() async throws {
        let p = QuestionPanel()
        var got: [(UUID, Question.Answer)] = []
        p.onAnswer = { got.append(($0, $1)) }
        let a = Question(vm: "a", client: "mcp-1", kind: .root, details: "id"), b = Question(vm: "a", client: "mcp-1", kind: .delete, details: "x", choices: [.once, .no])
        p.update([a, b]); defer { p.update([]) }
        #expect(p.question == a && p.isShown)
        #expect(!p.press(.once) && got.isEmpty, "a click that was meant for something else")
        for _ in 0..<300 where got.isEmpty { p.press(.run); try await Task.sleep(for: .milliseconds(10)) }
        #expect(got.count == 1 && got[0].0 == a.id && got[0].1 == .run)
        p.update([b])
        #expect(p.question == b && !p.press(.no))
        try await Task.sleep(for: .seconds(1.2))
        // A press that lets the main run loop go on inside of it may end the whole test process, and nobody would see it.
        var ran = false
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { ran = true }
        #expect(!p.press(.always) && p.press(.no) && !ran)
        p.update([]); #expect(!p.isShown && p.question == nil)
    }
}
