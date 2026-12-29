import Foundation
import Testing
import ViyCore
import ViyNetwork
import ViyProtocol
@testable import ViyVMApp

private func tcp(_ id: Int, _ state: NetworkConnection.State = .open, host: String? = "api.example.com", address: String = "192.0.2.10", port: Int = 443, app: String? = "curl", received: Int = 0) -> NetworkConnection {
    NetworkConnection(id: id, proto: "tcp", host: host, address: address, port: port, app: app.map { AppInfo(pid: 5, name: $0) }, began: Date(timeIntervalSince1970: 1_798_000_000 + Double(id)), connect: 23.4, state: state, sent: 100, received: received)
}
private func dns(_ id: Int, _ name: String = "api.example.com", _ result: String = "ok", _ answers: [String] = ["edge.example.net", "192.0.2.10"], byRule: Bool = false) -> NetworkLookup {
    NetworkLookup(id: id, name: name, type: "A", began: Date(timeIntervalSince1970: 1_798_000_000 + Double(id)), took: 12, result: result, answers: answers, byRule: byRule)
}
private func page(_ cursor: String, _ c: [NetworkConnection] = [], _ l: [NetworkLookup] = [], remaining: Int = 0) -> NetworkLogPage { NetworkLogPage(connections: c, lookups: l, cursor: cursor, remaining: remaining) }

@Suite struct NetworkLineTests {
    @Test func linesSayWhatTheLogSays() {
        let c = NetworkLine(tcp(3)), l = NetworkLine(dns(4)), six = NetworkLine(tcp(5, .blocked, host: nil, address: "2001:db8::1", app: nil))
        #expect(c.type == "TCP" && c.place == "192.0.2.10:443" && c.app == "curl" && c.state == .open && c.target == "api.example.com" && c.took == 23.4)
        #expect(l.type == "DNS A" && l.address == "192.0.2.10" && l.app == nil && l.state == .found && l.sent == nil, "the names on the way say little")
        #expect(six.place == "[2001:db8::1]:443" && six.target == "2001:db8::1" && six.host == nil && six.state == .blocked && six.byRule && !c.byRule)
        for (result, state) in [("not_found", NetworkLine.State.notFound), ("refused", .refused), ("failed", .failed), ("no_answer", .noAnswer), ("waiting", .waiting), ("something new", .failed)] { #expect(NetworkLine(dns(1, "a", result, [])).state == state) }
    }

    @Test func pagesBecomeOneList() {
        var l = NetworkLines(page("r-5", [tcp(1), tcp(4, .connecting)], [dns(2)]))
        #expect(l.all.map(\.id) == [1, 2, 4] && l.cursor == "r-5")
        // What changed stays in its place, what is new comes after it.
        l.add(page("r-9", [tcp(1, .closed, received: 9)], [dns(6)]))
        #expect(l.all.map(\.id) == [1, 2, 4, 6] && l.all[0].state == .closed && l.all[0].received == 9)
        l.clear()
        #expect(l.all.isEmpty && l.cursor == "r-9", "goes on from the same place")
        l.add(page("r-10", [tcp(7)])); l.add(page("r-11", [tcp(4, .closed)]))
        #expect(l.all.map(\.id) == [4, 7])
        // After a restart of the VM the numbers begin anew.
        l.add(page("s-1", [tcp(1)]))
        #expect(l.all.map(\.id) == [1] && l.cursor == "s-1")
        l.add(page("t-0"))
        #expect(l.all.isEmpty)
    }

    @Test func onlyTheNewestAreKept() {
        var l = NetworkLines()
        for i in 0..<6 { l.add(page("r-\(i + 1)", (1...1000).map { tcp(i * 1000 + $0) })) }
        #expect(l.all.count == NetworkLines.most && l.all.first?.id == 1001 && l.all.last?.id == 6000)
        // A connection that has been open for long goes on. It would come in above what a person reads.
        l.add(page("r-7", [tcp(5, received: 9), tcp(1001, received: 9)]), most: 2 * NetworkLines.most)
        #expect(l.all.count == NetworkLines.most && l.all.first?.id == 1001 && l.all.first?.received == 9)
        l.add(page("s-1", [tcp(5)])); #expect(l.all.map(\.id) == [5], "another run")
    }

    @Test func theFilterLooksEverywhere() { Speech.test(in: .uk) {
        let all = [NetworkLine(tcp(1)), NetworkLine(tcp(2, .blocked, host: "ads.example.net", address: "192.0.2.77", app: "Safari")), NetworkLine(dns(3)), NetworkLine(dns(4, "Other.Example.org", "not_found", [], byRule: true))]
        func ids(_ text: String, _ kind: NetworkLogRequest.Kind? = nil) -> [Int] { NetworkLine.filter(all, kind, text).map(\.id) }
        #expect(ids("") == [1, 2, 3, 4] && ids("  ") == [1, 2, 3, 4])
        #expect(ids("safari") == [2] && ids("API.example") == [1, 3] && ids(".77:443") == [2] && ids("other.example") == [4] && ids("dns") == [3, 4] && ids("nothing like it") == [])
        #expect(ids(tr("Blocked")) == [2] && ids(tr("Not found").uppercased()) == [4] && ids("Blocked") == [], "the words that are shown")
        #expect(ids("", .connections) == [1, 2] && ids("", .lookups) == [3, 4] && ids("192.0.2.10", .lookups) == [3])
    } }

    @Test func theFilterIsFastEnough() {
        let all = (1...NetworkLines.most).map { NetworkLine(tcp($0, host: "host\($0).some-longer-name.example.com")) }
        let time = ContinuousClock().measure { #expect(NetworkLine.filter(all, nil, "host4999.").count == 1) }
        #expect(time < .milliseconds(500), "a program with debugging is about ten times slower than a released one")
        print("filter of \(all.count) lines: \(time)")
    }
}

@Suite @MainActor struct NetworkRuleTests {
    private func rules(_ block: [BlockRule], _ dns: [DNSRule] = []) -> NetworkRules { var r = NetworkRules(); r.block = block; r.dns = dns; r.delay = 5; return r }

    /// `remove` alone would also take the other port and the answer of DNS, and rules added again go to the end.
    @Test func oneRuleIsTakenBackAndTheOthersStay() throws {
        let b = [BlockRule(host: "a.com", port: 80), BlockRule(host: "b.com", port: 443, how: .drop), BlockRule(host: "*.b.com"), BlockRule(host: "b.com", port: 80), BlockRule(host: "c.com", how: .refuse)]
        let d = [DNSRule(name: "x.com", answer: .none), DNSRule(name: "b.com", answer: .addresses, addresses: ["10.0.0.1"]), DNSRule(name: "*.com", answer: .refused)]
        let r = rules(b, d)
        for x in b { let new = try r.applying(r.replacing(x)); #expect(new.block == b.filter { $0 != x } && new.dns == d && new.delay == 5, "\(x)") }
        for x in d { let new = try r.applying(r.replacing(x)); #expect(new.dns == d.filter { $0 != x } && new.block == b && new.delay == 5, "\(x)") }
        // Where the host has no other rule nothing is sent again.
        #expect(r.replacing(b[0]) == { var c = NetworkChange(); c.remove = ["a.com"]; return c }())
        #expect(r.replacing(BlockRule(host: "gone.com")) == NetworkChange() && r.replacing(DNSRule(name: "gone.com", answer: .none)) == NetworkChange(), "somebody else was faster")
    }

    @Test func aChangedRuleStaysInItsPlace() throws {
        let b = [BlockRule(host: "a.com"), BlockRule(host: "b.com", port: 443), BlockRule(host: "c.com")], d = [DNSRule(name: "x.com", answer: .none), DNSRule(name: "y.com", answer: .refused)]
        let r = rules(b, d)
        func block(_ old: BlockRule, _ new: BlockRule) throws -> [BlockRule] { try r.applying(r.replacing(old, with: new)).block }
        let slower = BlockRule(host: "a.com", how: .drop), wider = BlockRule(host: "*.b.com"), port = BlockRule(host: "b.com", port: 80)
        #expect(try block(b[0], slower) == [slower, b[1], b[2]] && block(b[1], wider) == [b[0], wider, b[2]] && block(b[1], port) == [b[0], port, b[2]])
        // The new one takes the place of a rule for the same host too.
        let other = BlockRule(host: "c.com", how: .drop)
        #expect(try block(b[0], other) == [other, b[1]])
        #expect(try block(BlockRule(host: "gone.com"), other) == [b[0], b[1], other], "the old one is gone meanwhile")
        let answer = DNSRule(name: "x.com", answer: .addresses, addresses: ["10.0.0.1", "10.0.0.2"])
        #expect(try r.applying(r.replacing(d[0], with: answer)).dns == [answer, d[1]])
        #expect(try r.applying(r.replacing(d[1], with: DNSRule(name: "x.com", answer: .refused))).dns == [DNSRule(name: "x.com", answer: .refused)])
        #expect(r.replacing(b[0], with: b[0]) == NetworkChange())
    }

    @Test func aLineKnowsItsRules() {
        let any = BlockRule(host: "*.example.com", port: 80), net = BlockRule(host: "192.0.2.0/24"), all = BlockRule(host: "*.example.com")
        let r = rules([any, net, all], [DNSRule(name: "*.example.com", answer: .none)])
        #expect(r.block(for: NetworkLine(tcp(1))) == net && r.block(for: NetworkLine(tcp(1, port: 80))) == any && r.block(for: NetworkLine(tcp(1, address: "198.51.100.1"))) == all)
        #expect(r.block(for: NetworkLine(tcp(1, host: nil, address: "198.51.100.1"))) == nil && r.answer(for: NetworkLine(tcp(1, host: nil))) == nil)
        #expect(r.block(for: NetworkLine(dns(1, "API.example.com"))) == any && r.answer(for: NetworkLine(dns(1, "API.example.com")))?.answer == DNSRule.Answer.none, "a question has no port")
        #expect(any.words == "*.example.com:80" && all.words == "*.example.com")
        // A new rule for a host must not silently take the place of the one that it has.
        #expect(r.blocking("*.Example.com") == .block(all, isNew: false) && r.blocking("api.example.com") == .block(BlockRule(host: "api.example.com"), isNew: true))
        #expect(r.answering("*.example.com") == .dns(DNSRule(name: "*.example.com", answer: .none), isNew: false) && r.answering("api.example.com") == .dns(DNSRule(name: "api.example.com", answer: .notFound), isNew: true))
    }

    @Test func whatIsTypedBecomesARule() throws {
        func change(_ e: NetworkWatch.Editing, _ host: String, port: String = "", how: BlockRule.How = .refuse, answer: DNSRule.Answer = .notFound, addresses: String = "", in r: NetworkRules = NetworkRules()) -> NetworkChange? {
            NetworkRuleSheet.change(e, host: host, port: port, how: how, answer: answer, addresses: addresses)?(r)
        }
        let new = NetworkWatch.Editing.block(BlockRule(host: ""), isNew: true), name = NetworkWatch.Editing.dns(DNSRule(name: "", answer: .none), isNew: true)
        #expect(change(new, " API.Example.com ", port: " 443", how: .drop)?.block == [BlockRule(host: "api.example.com", port: 443, how: .drop)] && change(new, "a.com")?.block == [BlockRule(host: "a.com", how: .refuse)])
        #expect(change(new, "a.com", port: "https") == nil && change(new, "a.com", port: "4 3") == nil)
        #expect(change(name, "a.com", answer: .addresses, addresses: "10.0.0.5, 10.0.0.6\n::1")?.dns == [DNSRule(name: "a.com", answer: .addresses, addresses: ["10.0.0.5", "10.0.0.6", "::1"])])
        #expect(change(name, "a.com", answer: .refused, addresses: "10.0.0.5")?.dns == [DNSRule(name: "a.com", answer: .refused)], "addresses typed before another answer was chosen")
        // An agent's rule has no word for how; saving it without a change is no change to the VM.
        let theirs = BlockRule(host: "a.com"), r = rules([theirs, BlockRule(host: "b.com")])
        #expect(try r.applying(#require(change(.block(theirs, isNew: false), "a.com", port: "80", in: r))).block == [BlockRule(host: "a.com", port: 80, how: .refuse), BlockRule(host: "b.com")])
    }

    @Test func numbersAreRead() { Speech.test(in: .uk) {
        #expect(NumberRow.number("250") == 250 && NumberRow.number(" 1 000 ") == 1000 && NumberRow.number("0,5") == 0.5 && NumberRow.number("0.5") == 0.5 && NumberRow.number("") == 0)
        #expect(NumberRow.number("fast") == nil && NumberRow.number("nan") == nil && NumberRow.number("99.6", isWhole: true) == 100)
        // Not a crash, and not nothing: the machine says what it takes.
        #expect(NumberRow.number("1e300", isWhole: true) == 1e12 && NumberRow.number("-7") == -1)
        #expect(NumberRow.words(0.5) == "0,5" && NumberRow.words(1000) == "1000" && NumberRow.words(nil) == "" && NumberRow.words(0) == "0")
    } }

    @Test func speedsHaveNames() {
        var r = NetworkRules(); #expect(Speed(r) == .usual)
        for p in NetworkPreset.allCases {
            var c = NetworkChange(); Speed.preset(p).apply(to: &c)
            r = try! NetworkRules().applying(c); #expect(Speed(r) == .preset(p))
        }
        r.delay = 1; #expect(Speed(r) == .own)
        var c = NetworkChange(); Speed.usual.apply(to: &c)
        #expect(try! r.applying(c).isEmpty)
    }
}

/// A runner that is made up: the rules and the log of a VM without the VM.
actor FakeRunner {
    var rules = NetworkRules(), pages: [String: NetworkLogPage] = [:], capture: NetworkCapture?, error: ViyError?, refusal: ViyError?, sent: [NetworkChange] = []
    /// Lets the next answer to a method wait until it is let go.
    private var held: String?, waiting: CheckedContinuation<Void, Never>?

    func set(_ f: @Sendable (isolated FakeRunner) -> Void) { f(self) }
    func hold(_ method: String) { held = method }
    var isWaiting: Bool { waiting != nil }
    func letGo() { waiting?.resume(); waiting = nil }

    func answer(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        if let error { throw error }
        let now = NetworkStatus(rules: rules, open: 1, lookups: 2, capture: capture)
        switch method {
        case "vm.net_log":
            let since = params["since"]?.string ?? ""
            return try JSONValue(encoding: pages[since] ?? NetworkLogPage(connections: [], lookups: [], cursor: since == "0-0" ? "r-0" : since, remaining: 0))
        case "vm.net_set":
            let c: NetworkChange = try params.decode()
            sent.append(c)
            if let refusal { await wait(method); throw refusal }
            rules = try rules.applying(c)
            let out = try JSONValue(encoding: NetworkStatus(rules: rules, open: 1, lookups: 2, capture: capture))
            await wait(method); return out
        case "vm.net_capture_start": capture = NetworkCapture(path: "/tmp/a.pcap"); return try JSONValue(encoding: capture!)
        case "vm.net_capture_stop": defer { capture = nil }; var c = capture!; c.packets = 7; return try JSONValue(encoding: c)
        default: let out = try JSONValue(encoding: now); await wait(method); return out
        }
    }
    private func wait(_ method: String) async { if held == method { held = nil; await withCheckedContinuation { waiting = $0 } } }
}

@Suite @MainActor struct NetworkWatchTests {
    private let runner = FakeRunner()
    private func watch(_ standing: NetworkWatch.Standing? = .init(mode: .control, runs: true)) -> NetworkWatch { NetworkWatch("test-a", ask: { [runner] in try await runner.answer($0, $1) }, standing: { standing }) }
    /// Without a VM everything comes at once, but not in the same moment.
    private func until(_ what: Comment, _ check: () async -> Bool) async throws { for _ in 0..<2000 { if await check() { return }; try await Task.sleep(for: .milliseconds(1)) }; Issue.record(what) }

    @Test func theWholeLogIsReadAndThenOnlyWhatIsNew() async {
        let first = page("r-1", [tcp(1)], remaining: 2), second = page("r-3", [tcp(2)], [dns(3)]), later = page("r-4", [tcp(1, .closed)])
        await runner.set { $0.pages = ["0-0": first, "r-1": second, "r-3": later] }
        let w = watch()
        await w.look()
        #expect(w.phase == .on && w.lines.all.map(\.id) == [1, 2, 3] && w.status?.open == 1 && w.status?.rules.isEmpty == true)
        await w.look()
        #expect(w.lines.all.map(\.state) == [.closed, .open, .found] && w.lines.cursor == "r-4")
        w.kind = .lookups; #expect(w.shown.map(\.id) == [3])
        w.kind = nil; w.text = "curl"; #expect(w.shown.map(\.id) == [1, 2])
    }

    @Test func nobodyLosesTheirPlace() async {
        let w = watch(), many = NetworkLines.most
        func come(_ n: Int) async { let last = w.lines.all.last?.id ?? 0, since = w.lines.cursor; await runner.set { $0.pages = [since: page("r-\(last + n)", (last + 1...last + n).map { tcp($0) })] }; await w.look() }
        await come(many); await come(3); #expect(w.lines.all.count == many && w.lines.all.first?.id == 4)
        w.isReading = true; await come(3); #expect(w.lines.all.count == many + 3 && w.lines.all.first?.id == 4, "what is read stays where it is")
        await come(many); #expect(w.lines.all.count == 2 * many, "but not without an end")
        w.isReading = false; w.isScrolling = true
        let cursor = w.lines.cursor; await come(1); #expect(w.lines.all.count == 2 * many && w.lines.cursor == cursor, "it waits")
        w.isScrolling = false; await w.look(); #expect(w.lines.all.count == many && w.lines.all.last?.id == 2 * many + 7, "and is not lost")
    }

    @Test func theWindowSaysWhyThereIsNothing() async {
        func phase(_ e: ViyError?, _ s: NetworkWatch.Standing?) async -> NetworkWatch { await runner.set { $0.error = e }; let w = watch(s); await w.look(); return w }
        let off = await phase(ViyError(.vmNotRunning, "off"), .init(mode: .control)), usual = await phase(ViyError(.vmNotRunning, "off"), .init()), open = await phase(ViyError(.networkControlOff, "no"), .init(runs: true)), gone = await phase(ViyError(.vmNotFound, "none"), nil), busy = await phase(ViyError(.timeout, "late"), .init(runs: true))
        #expect(off.phase == .off && off.mode == .control && usual.phase == .off && usual.mode == .usual && open.phase == .withoutControl && gone.phase == .gone)
        #expect(busy.phase == .loading && busy.trouble == "late")
        await runner.set { $0.error = nil }; await busy.look(); #expect(busy.phase == .on && busy.trouble == nil)
        Speech.test(in: .en) {
            let advice = { @MainActor (w: NetworkWatch, can: Bool) in NetworkWindow.advice(w.phase, w.mode, canControl: can) }
            #expect(advice(open, true).contains("Stop the machine") && !advice(usual, true).contains("Stop the machine") && advice(usual, true).contains("Under control") && !advice(off, true).contains("Under control"))
            #expect(advice(open, false).contains("macOS 26") && !advice(open, false).contains("Stop the machine"))
            #expect(NetworkWindow.title(.off, .usual, "a", seen: true) == "The machine is off" && !NetworkWindow.advice(.off, .usual, canControl: true, seen: true).contains("don't go"), "beside connections of an earlier run")
            #expect(NetworkWindow.title(.off, .control, "a") == "The machine is off" && NetworkWindow.title(.off, .usual, "a") == NetworkWindow.title(.withoutControl, .usual, "a") && NetworkWindow.title(.gone, .usual, "a").contains("“a”"))
        }
    }

    @Test func linesStayWhenTheMachineStops() async {
        let seen = page("r-1", [tcp(1)]), next = page("s-1", [tcp(1, host: "new.example.com")])
        await runner.set { $0.pages = ["0-0": seen, "r-1": next]; $0.capture = NetworkCapture(path: "/tmp/a.pcap", packets: 3) }
        let w = NetworkWatch("test-a", ask: { [runner] in try await runner.answer($0, $1) }, standing: { .init(mode: .control) })
        await w.look(); #expect(w.status?.capture?.packets == 3)
        await runner.set { $0.error = ViyError(.vmNotRunning, "off") }; await w.look()
        #expect(w.phase == .off && w.lines.all.count == 1 && w.status == nil && w.recorded?.path == "/tmp/a.pcap", "the file can still be found")
        await runner.set { $0.error = nil; $0.capture = nil }; await w.look()
        #expect(w.phase == .on && w.lines.all.map(\.host) == ["new.example.com"])
    }

    @Test func changesHoldAtOnceAndOneAfterAnother() async throws {
        await runner.set { $0.rules.block = ["a.com", "b.com", "c.com"].map { BlockRule(host: $0) } }
        let w = watch(); await w.look()
        // Two clicks while the first one still waits for macOS in the VM: the second must not bring back what the first has taken away.
        await runner.hold("vm.net_set")
        w.remove(BlockRule(host: "a.com")); w.remove(BlockRule(host: "b.com"))
        try await until("the first waits") { await runner.isWaiting }
        #expect(w.isChanging && w.status?.rules.block == ["b.com", "c.com"].map { BlockRule(host: $0) }, "shown before the answer")
        await runner.letGo()
        try await until("both are done") { !w.isChanging }
        #expect(w.status?.rules.block == [BlockRule(host: "c.com")])
        #expect(await w.apply { $0.delay = 100 } && w.status?.rules.delay == 100)
        let before = await runner.sent.count
        #expect(await w.apply { $0.delay = 100 }, "it is so already"); #expect(await runner.sent.count == before)
    }

    @Test func whatIsRefusedIsTold() async throws {
        let w = watch(); await w.look()
        #expect(await !w.apply { $0.delay = 70_000 } && w.problem?.text.contains("60000") == true && w.status?.rules.delay == 0)
        w.problem = nil
        let why = await w.change { _ in var c = NetworkChange(); c.block = [BlockRule(host: "https://a.com/x")]; return c }
        #expect(why?.contains("no server name") == true && why?.contains("*.example.com") == true && w.problem == nil, "the sheet says it")
        // What this application takes for right and the runner does not is shown for a moment only.
        await runner.set { $0.refusal = ViyError(.badRequest, "not today") }; await runner.hold("vm.net_set")
        let refused = Task { await w.change { _ in var c = NetworkChange(); c.offline = true; return c } }
        try await until("it is asked") { await runner.isWaiting }
        await w.look(); #expect(w.status?.rules.offline == true, "a look does not disturb it")
        await runner.letGo()
        #expect(await refused.value == "not today" && w.status?.rules.offline == false)
    }

    /// What was asked before a change would show the old rules for a second.
    @Test func anOldLookDoesNotComeLast() async throws {
        let w = watch(); await w.look()
        await runner.hold("vm.net")
        let look = Task { await w.look() }
        try await until("the look waits") { await runner.isWaiting }
        #expect(await w.apply { $0.offline = true } && w.status?.rules.offline == true)
        await runner.letGo(); await look.value
        #expect(w.status?.rules.offline == true)
        await w.look(); #expect(w.status?.rules.offline == true)
    }

    @Test func packetsAreRecorded() async throws {
        let w = watch(); await w.look()
        w.record(); try await until("it records") { w.status?.capture != nil }
        w.stopRecording(); try await until("it is over") { w.recorded != nil }
        #expect(w.status?.capture == nil && w.recorded?.packets == 7 && w.problem == nil)
        // One that an agent has begun and ended.
        await runner.set { $0.capture = NetworkCapture(path: "/tmp/b.pcap", packets: 2) }; await w.look()
        #expect(w.status?.capture?.path == "/tmp/b.pcap")
        await runner.set { $0.capture = nil }; await w.look()
        #expect(w.status?.capture == nil && w.recorded?.path == "/tmp/b.pcap")
    }
}
