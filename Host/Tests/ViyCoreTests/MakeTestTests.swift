import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

/// A journal, line by line, as the runner writes it.
struct Work {
    var head = JournalHead(.vm, began: 1_766_689_443, viy: "0", vm: "test-1", image: "sequoia", os: "15.6.1")
    var entries: [JournalEntry] = []
    var client = "mcp-7"

    mutating func did(_ action: String, _ params: some Encodable, seconds: Double = 0.2, result: (any Encodable)? = nil, error: ViyError? = nil, hits: [JournalHit]? = nil, done: Int? = nil) {
        entries.append(JournalEntry(time: head.began + Double(entries.count), seconds: seconds, client: client, action: action, params: try! JSONValue(encoding: params), result: result.map { try! JSONValue(encoding: $0) }, error: error, hits: hits, done: done))
    }
    mutating func input(_ actions: InputAction..., hits: [JournalHit]? = nil, steps: [InputResult.Step]? = nil, error: ViyError? = nil, done: Int? = nil) {
        did("vm.input", ["actions": actions], result: InputResult(steps: steps), error: error, hits: hits, done: done)
    }
    mutating func shell(_ line: String, status: Int32 = 0, seconds: Double = 0.2) { did("vm.exec", ExecRequest(shell: line), seconds: seconds, result: ExecResult(status: status, output: "", errors: "")) }
    mutating func open(_ app: String) { did("vm.exec", ExecRequest(command: ["/usr/bin/open", "-a", app]), result: ExecResult(status: 0, output: "", errors: "")) }

    func maker(_ client: String = "mcp-7", expect: [TestStep] = [], commands: [String] = []) -> TestMaker { TestMaker(head, entries, client: client, name: "saves a name", expect: expect, commands: commands) }
    var steps: [TestStep] { maker().draft.steps }
    /// Only the lines of the steps.
    func lines(expect: [TestStep] = []) -> [String] {
        SwiftTest.text(maker(expect: expect).draft, home: "/Users/me").components(separatedBy: "async throws {\n")[1].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.dropLast(2)
    }
}

func hit(_ action: Int, _ role: String, id: String? = nil, name: String? = nil, _ way: JournalHit.Way? = nil, row: String? = nil, index: Int? = nil, app: String? = "Probe", window: JournalHit.Window? = .init(id: "main", title: "Probe"), filled: Bool? = nil) -> JournalHit {
    JournalHit(action: action, role: role, id: id, name: name, way: way ?? (id != nil ? .id : .name), row: row, index: index, app: app.map { "com.example." + $0 }, appName: app, window: window, filled: filled)
}
private let click = InputAction.click(x: 10, y: 10)

@Suite struct ShellLineTests {
    @Test func onlyAPlainStartOfAnApplicationIsOne() {
        func launch(_ s: String) -> String? { ShellLine.words(s).flatMap(ShellLine.launch) }
        #expect(launch("open -a TextEdit") == "TextEdit" && launch("open -a 'System Settings'") == "System Settings" && launch("/usr/bin/open -n -b com.apple.TextEdit") == "com.apple.TextEdit")
        #expect(launch("open /Applications/My\\ App.app/") == "/Applications/My App.app/")
        for other in ["open -a TextEdit ~/a.txt", "open ~/a.txt", "open https://example.com", "open -a \"$APP\"", "ls"] { #expect(launch(other) == nil, "\(other)") }
    }

    @Test func looksOnlyRead() {
        for s in ["ls -la ~/Desktop", "cat a.txt | grep b", "defaults read com.example.App", "/usr/bin/pgrep -l Probe 2>/dev/null", "sed -n 1,5p a", "find / -name x", "xattr -l a"] { #expect(ShellLine.looks(s), "\(s)") }
        for s in ["touch a", "echo a > b", "cat a | tee b", "defaults write a b c", "sed -i '' s/a/b/ c", "find . -delete", "ls $(rm a)", "sleep 5 &", "xattr -d com.apple.quarantine a", "rm a"] { #expect(!ShellLine.looks(s), "\(s)") }
        // One name for both.
        for s in ["env | grep HOME", "date +%s", "date '+%F %T'", "hostname -s", "ifconfig en0", "scutil --get ComputerName", "spctl -a -vv a.app", "sysctl -n kern.boottime", "ps aux | sort -k 3"] { #expect(ShellLine.looks(s), "\(s)") }
        for s in ["env A=b ./tool", "date 0101000030", "hostname x", "ifconfig en0 down", "scutil --set HostName x", "spctl --add a.app", "sysctl -w a.b=1", "sort -o a b", "xxd -r a b", "awk '{system(\"rm \" $1)}' a"] { #expect(!ShellLine.looks(s), "\(s)") }
    }

    @Test func linesComeApartOutsideOfQuotes() {
        #expect(ShellLine.parts("cd ~; echo 'a;b' && ls") == ["cd ~", "echo 'a;b'", "ls"])
        for whole in ["for i in 1 2; do echo $i; done", "a || b", "cat <<EOF\nx\nEOF", "echo 'open"] { #expect(ShellLine.parts(whole) == nil, "\(whole)") }
    }

    @Test func onlyTheMiddleOfALineIsWork() {
        func run(_ line: String) -> [TestAct?] { var w = Work(); w.shell(line); return w.steps.map(\.act) }
        #expect(run("sleep 1; touch a; touch b && sleep 2; ls") == [.run(.line("touch a; touch b"))])
        #expect(run("open -a Notes && sleep 3 && pgrep Notes") == [.launch("Notes")] && run("sleep 2; ls ~") == [])
        #expect(run("nc -l 80 & ; ls") == [.run(.line("nc -l 80 &"))])
    }

    @Test func oneWordStaysOne() {
        #expect(ShellLine.quoted("~/a b.txt") == "~/'a b.txt'" && ShellLine.quoted("it's") == #"'it'\''s'"# && ShellLine.quoted("/a/b.txt") == "/a/b.txt")
    }

    @Test func whatChangesFromRunToRun() {
        for s in ["2026-12-25", "25.12.2026", "18:54", "note-4711", "backup 1766689443", "3F2504E0-4F89-11D3-9A0C-0305E82C3301", "a3f9c04be1"] { #expect(Changing.has(s), "\(s)") }
        for s in ["Olena", "macOS 15.6", "Item 12", "facade", "port 80"] { #expect(!Changing.has(s), "\(s)") }
    }
}

@Suite struct TestMakerTests {
    @Test func looksMistakesAndPausesAreLeftOut() {
        var w = Work()
        w.did("vm.screenshot", ["a": 1]); w.shell("ls ~"); w.shell("touch /nowhere/a", status: 1); w.shell("sleep 3")
        w.input(.clickElement(ElementTarget(name: "Store"), button: .left, count: 1, modifiers: [], ms: nil), error: ViyError(.elementNotFound, "no"), done: 0)
        w.input(click, .wait(ms: 500), .move(x: 1, y: 1), hits: [hit(1, "Button", name: "Save")])
        let m = w.maker()
        #expect(m.draft.steps.count == 1 && m.draft.expectations == 0)
        #expect(m.remarks.contains { $0.hasPrefix("The test checks nothing yet") } && m.remarks.contains { $0.contains("Left out as looks: ls ~") } && m.remarks.contains("Left out: 2 requests that failed."))
    }

    @Test func ofAListThatFailedWhatWasDoneCounts() {
        var w = Work()
        w.input(click, .key("return"), .key("escape"), hits: [hit(1, "Button", name: "Save")], error: ViyError(.elementNotFound, "no"), done: 2)
        #expect(w.lines() == [#"try await vm.app(id: "com.example.Probe").window(id: "main").button("Save").click()"#, #"try await vm.keys("return")"#])
    }

    @Test func aClickAndATextBecomeOneStep() {
        var w = Work()
        w.input(click, .type("Olena\n"), hits: [hit(1, "TextField", id: "name")])
        #expect(w.steps.map(\.act) == [.enter("Olena", into: TestPlace(hit(1, "TextField", id: "name")), paste: false), .keys(["return"])])
        // The text that was there stays, unless all of it was selected.
        w = Work(); w.input(click, .type("x"), hits: [hit(1, "TextField", id: "name", filled: true)])
        #expect(w.steps.count == 2 && w.steps[1].act == .enter("x", into: nil, paste: false))
        w = Work(); w.input(click, .key("cmd+a"), .type("x"), hits: [hit(1, "TextField", id: "name", filled: true)])
        #expect(w.steps.map(\.act) == [.enter("x", into: TestPlace(hit(1, "TextField", id: "name")), paste: false)])
    }

    @Test func aTestWaitsForTheFocusThatAnAgentHadTimeFor() {
        var w = Work()
        w.input(click, hits: [hit(1, "Button", id: "new")])
        w.input(.key("return"), hits: [hit(1, "TextArea", id: "text")])
        #expect(w.steps.count == 3 && w.steps[1].act == .expect(.element(TestPlace(hit(1, "TextArea", id: "text")), .focused)) && w.steps[1].onlyWaits && w.maker().draft.expectations == 0)
    }

    @Test func valuesOfAccountsStayWithTheAccount() {
        var w = Work()
        w.input(click, hits: [hit(1, "SecureTextField", id: "password")])
        w.did("vm.type_credential", TypeCredentialRequest(account: "mail", field: "password", submit: true), result: ["outcome": "typed"])
        #expect(w.lines() == [#"try await vm.app(id: "com.example.Probe").window(id: "main").element(.secureTextField, id: "password").typeCredential("mail", .password, submit: true)"#])
        // One typed as text can't be told from others, but its field can.
        w = Work(); w.input(click, .type("hunter-22"), hits: [hit(1, "SecureTextField", id: "password")])
        #expect(!w.lines().joined().contains("hunter-22") && w.steps[0].note?.contains("typeCredential") == true)
    }

    @Test func waitsBecomeExpectationsWithEnoughTime() {
        var w = Work()
        w.input(click, .waitFor(WaitCondition(.element, value: "done", id: "status"), ms: 60_000), .waitFor(WaitCondition(.still), ms: nil), hits: [hit(1, "Button", id: "go"), hit(2, "StaticText", id: "status")],
                steps: [.init(action: 2, seconds: 12, found: WaitFound(condition: 0, element: ElementInfo(ref: "e", depth: 1, role: "StaticText", identifier: "status", value: .string("done"))))])
        #expect(w.steps[1] == TestStep(.expect(.element(TestPlace(hit(2, "StaticText", id: "status")), .value(.string("done")))), within: 40) && w.steps.count == 2 && w.maker().draft.expectations == 1)
    }

    @Test func aWaitForWhatIsClickedNextSaysNothing() {
        var w = Work()
        w.input(.waitFor(WaitCondition(.element, id: "go"), ms: nil), .clickElement(ElementTarget(id: "go"), button: .left, count: 1, modifiers: [], ms: nil), hits: [hit(1, "Button", id: "go"), hit(2, "Button", id: "go")],
                steps: [.init(action: 1, seconds: 8, found: WaitFound(condition: 0, element: ElementInfo(ref: "e", depth: 1, role: "Button", identifier: "go")))])
        #expect(w.steps.count == 1 && w.steps[0].within == 30)
    }

    @Test func theProofIsWrittenOnce() {
        func wait(_ w: inout Work, _ value: String) {
            w.did("vm.wait_for", WaitRequest(conditions: [WaitCondition(.element, value: value, id: "status")]), result: WaitResult(satisfied: true, seconds: 8, found: [WaitFound(condition: 0, element: ElementInfo(ref: "e", depth: 1, role: "StaticText", identifier: "status", value: .string(value)))]))
        }
        var w = Work(); w.input(click, hits: [hit(1, "Button", id: "save")]); wait(&w, "saving"); wait(&w, "saved")
        let proof = [TestStep(.expect(.element(TestPlace(.screen, role: "StaticText", id: "status"), .value(.string("saved"))))), TestStep(.expect(.app("Probe", .running)))]
        #expect(w.lines(expect: proof).filter { $0.contains("status") }.count == 2 && w.lines().filter { $0.contains("status") }.count == 2)
        #expect(w.lines(expect: proof).last { $0.contains("status") }?.contains(#"expect(.value("saved"), within: 30)"#) == true)
    }

    @Test func whatRootDidRootDoesInTheTestToo() {
        let ok = ExecResult(status: 0, output: "", errors: "")
        var w = Work()
        w.did("vm.exec_root", ExecRequest(shell: "installer -pkg /tmp/a.pkg -target / | tail -1; ls /Applications", root: true), result: ok)
        w.did("vm.exec_root", ExecRequest(command: ["/bin/rm", "-rf", "/Library/a b"], root: true), result: ok)
        w.did("vm.exec_root", ExecRequest(shell: "cat /etc/sudoers", root: true), result: ok)
        w.did("vm.exec_start", ExecRequest(shell: "make install", background: true, root: true), result: CommandState(id: "c1-k7mq", running: true, seconds: 0))
        #expect(w.steps.allSatisfy { $0.note == nil })
        #expect(w.lines() == [#"#expect(try await vm.run("installer -pkg /tmp/a.pkg -target / | tail -1", asRoot: true).status == 0)"#,
                              #"#expect(try await vm.run(program: "/bin/rm", ["-rf", "/Library/a b"], asRoot: true).status == 0)"#,
                              #"#expect(try await vm.run("(make install) > /tmp/c1.log 2>&1 &", asRoot: true).status == 0)"#])
        w.did("vm.wait_for", WaitRequest(conditions: [WaitCondition(.command, id: "c1-k7mq")]), result: WaitResult(satisfied: true, seconds: 20, found: [WaitFound(condition: 0, command: CommandState(id: "c1-k7mq", running: false, seconds: 20, status: 0))]))
        #expect(w.lines().last == #"#expect(try await vm.run("make install", asRoot: true, timeout: 60).status == 0)"#)
    }

    @Test func aBuildOfXcodeIsOnlyMentioned() {
        var w = Work()
        w.did("vm.exec", ExecRequest(shell: DebugRun.ending("My.app", in: "My-1"), timeout: 30), result: ExecResult(status: 0, output: "", errors: ""))
        w.did("vm.exec_secret", ExecRequest(command: ["TOKEN=…", "/x/My"], background: true, secret: true), result: CommandState(id: "c1-k7mq", running: true, seconds: 0))
        #expect(w.steps.count == 1 && w.steps[0].act == nil && w.steps[0].note?.contains("TOKEN=… /x/My") == true)
    }

    @Test func whatAPersonHasToLookAtHasAComment() {
        var w = Work()
        w.input(click)
        w.input(click, hits: [hit(1, "Button", .place, index: 2)])
        w.input(click, .type("Report 2026-12-25"), hits: [hit(1, "TextField", id: "title")])
        w.input(.key("cmd+v"), hits: [hit(1, "TextField", id: "title")])
        w.entries.append(JournalEntry(time: 0, client: "person", action: "control.taken"))
        for (i, word) in ["coordinates", "Only its place", "looks like a date", "pasteboard", "A person worked"].enumerated() { #expect(w.steps[i].note?.contains(word) == true, "\(i)") }
    }

    @Test func whoWorkedAndWhoDidNot() {
        var w = Work(); w.client = "cli-3"; w.open("TextEdit")
        #expect(TestMaker.client(in: w.entries) == "cli")
        w.client = "mcp-7"; w.input(click); w.client = "mcp-9"; w.did("vm.screenshot", ["a": 1])
        #expect(TestMaker.client(in: w.entries) == "mcp-7")
        #expect(w.maker().remarks.contains { $0.contains("others did") && $0.contains("cli-3 (1)") })
    }

    @Test func aCommandInTheBackgroundRunsThereOnlyWhenSomethingWasDoneMeanwhile() {
        func work(_ between: Bool) -> [String] {
            var w = Work()
            w.did("vm.exec_start", ExecRequest(shell: "make", background: true), result: CommandState(id: "c1-k7mq", running: true, seconds: 0))
            if between { w.input(.key("escape")) }
            w.did("vm.wait_for", WaitRequest(conditions: [WaitCondition(.command, id: "c1-k7mq")]), result: WaitResult(satisfied: true, seconds: 20, found: [WaitFound(condition: 0, command: CommandState(id: "c1-k7mq", running: false, seconds: 20, status: 0))]))
            return w.lines()
        }
        #expect(work(false) == [#"#expect(try await vm.run("make", timeout: 60).status == 0)"#])
        #expect(work(true) == [#"#expect(try await vm.run("(make; touch /tmp/c1.done) > /tmp/c1.log 2>&1 &").status == 0)"#, #"try await vm.keys("escape")"#, #"try await vm.expect(run: "test -e /tmp/c1.done", within: 60)"#])
    }

    @Test func conditionsAreSetInTheTestToo() {
        func result(_ failed: ConditionName...) -> ConditionResult { ConditionResult(steps: failed.map { ConditionStep($0, .failed) }, state: ConditionState()) }
        var w = Work()
        w.did("vm.conditions", ["a": 1]); w.did("vm.conditions_set", ConditionChange(language: "de", region: "DE"), result: result()); w.open("Probe")
        // The answer says that Finder still has the old language, and the agent asks for the restart alone.
        w.did("vm.conditions_set", ConditionChange(restart: true), result: result())
        w.did("vm.conditions_set", ConditionChange(reset: true, time: "+30d", textSize: .large), result: result(.textSize))
        #expect(w.lines() == [#"try await vm.conditions.set(.language("de", everywhere: true), .region("DE"))"#, #"try await vm.launch("Probe")"#,
                              "// macOS did not take this: text size. A test fails there.", "try await vm.conditions.reset()", #"try await vm.conditions.set(.time("+30d"), .textSize(.large))"#])
        #expect(TestMaker.client(in: w.entries) == "mcp-7" && !w.maker().remarks.contains { $0.contains("no step of a test") })
    }

    @Test func whatHasNoStepIsTold() {
        var w = Work(); w.input(click, hits: [hit(1, "Button", id: "go")])
        w.did("vm.system_mark", ["name": "a"]); w.did("vm.system_changes", ["since": "a"]); w.did("vm.update_channel", ["channel": "beta"]); w.did("vm.update_status", ["a": 1])
        let remarks = w.maker().remarks
        #expect(remarks.contains { $0.contains("expectNothingLeft") } && remarks.contains("Left out, because no step of a test does it: vm.update_channel."))
    }

    @Test func checksOfAnEarlierTryAreNoWork() {
        var w = Work(); w.input(click, hits: [hit(1, "Button", id: "go")])
        w.did("vm.exec", ["shell": JSONValue.string("touch a"), "check": .bool(true)], result: ExecResult(status: 0, output: "", errors: ""))
        #expect(w.steps.count == 1)
    }

    @Test func whatIsGoneIsLookedForWhereItWas() {
        var w = Work(); w.input(click, hits: [hit(1, "Button", id: "go")])
        let gone = TestStep(.expect(.element(TestPlace(ElementTarget(id: "go"), app: nil), .gone)))
        #expect(w.maker(expect: [gone]).draft.steps[1].act == .expect(.element(TestPlace(hit(1, "Button", id: "go")), .gone)))
    }
}

/// Answers of a VM, by method; the last asked for.
private func answers(_ all: [String: (JSONValue) throws -> any Encodable]) -> ExpectationCheck.Call {
    { method, p, _ in
        guard let a = all[method] else { throw ViyError(.badRequest, "asked for \(method)") }
        guard p["check"]?.bool == true else { throw ViyError(.badRequest, "\(method) without its mark") }
        return try JSONValue(encoding: a(p))
    }
}

@Suite struct ExpectationCheckTests {
    private let status = ElementInfo(ref: "e-2", depth: 1, role: "StaticText", identifier: "status", value: .string("saved Olena"), frame: Rect(x: 0, y: 0, width: 9, height: 9))
    private func world(_ e: ElementInfo) -> ExpectationCheck.Call {
        let window = ElementInfo(ref: "e-1", depth: 0, role: "Window", name: "Probe", identifier: "main", frame: Rect(x: 0, y: 0, width: 99, height: 99))
        return answers([
            "vm.wait_for": { p in
                let c = try (p.decode() as WaitRequest).conditions[0], fits = c.kind == .element && c.id == e.identifier && c.value.map { e.value?.string?.contains($0) == true } != false
                return WaitResult(satisfied: fits != (c.gone == true), seconds: 0, found: fits ? [WaitFound(condition: 0, element: e)] : [])
            },
            "vm.state": { _ in VMStatus(name: "v", state: .guestReady, display: Rect(x: 0, y: 0, width: 1280, height: 800), screenSource: nil) },
            "vm.elements": { _ in ElementList(elements: [window, e], app: AppInfo(pid: 1, name: "Probe", bundleID: "com.example.Probe")) },
            "vm.exec": { p in p["shell"]?.string?.contains("none") == true ? ExecResult(status: 1, output: "", errors: "no") : ExecResult(status: 0, output: "Hello there", errors: "") },
        ])
    }

    @Test func anElementGetsItsPlace() throws {
        let place = TestPlace(.app(TestApp(id: "com.example.Probe", name: "Probe")), window: TestWindow(id: "main", title: "Probe"), role: "StaticText", id: "status")
        #expect(try ExpectationCheck.steps([.init(element: ElementTarget(id: "status"), value: .string("saved Olena"))], world(status)).map(\.act) == [.expect(.element(place, .value(.string("saved Olena"))))])
        #expect(try ExpectationCheck.steps([.init(element: ElementTarget(value: "Olena", id: "status"))], world(status)).map(\.act) == [.expect(.element(place, .containing("Olena")))])
        var box = status; box.role = "CheckBox"; box.value = .int(1)
        #expect(throws: Never.self) { try ExpectationCheck.steps([.init(element: ElementTarget(id: "status"), value: .bool(true))], world(box)) }
    }

    @Test func whatIsNotSoIsToldAllAtOnce() throws {
        let e = #expect(throws: ViyError.self) {
            try ExpectationCheck.steps([.init(element: ElementTarget(id: "status"), value: .string("saved")), .init(element: ElementTarget(id: "other")), .init(file: "~/none"), .init(command: "cat a", output: "Bye"), .init(command: "cat a", output: "Hello")], world(status))
        }
        let lines = e?.message.split(separator: "\n") ?? []
        #expect(lines.count == 5 && lines[1].contains("saved Olena") && lines[2].contains("there is no") && lines[3].contains("~/none is not there") && lines[4].contains("Hello there"), "\(e?.message ?? "")")
    }

    @Test func withoutAVMTheyAreTakenAsTheyAre() throws {
        #expect(try ExpectationCheck.steps([.init(window: "Settings", gone: true), .init(app: "Probe"), .init(file: "/a"), .init(command: "true")], nil).map(\.act) == [
            .expect(.window(app: nil, title: "Settings", id: nil, gone: true)), .expect(.app("Probe", .running)), .expect(.file("/a", gone: false)), .expect(.command("true", output: nil))])
    }

    @Test(arguments: [TestExpectation(), .init(window: "a", app: "b"), .init(value: .int(1), window: "a"), .init(app: "a", output: "b"), .init(command: "a", gone: true), .init(element: ElementTarget(ref: "e-1")), .init(file: "note.txt")])
    func whatMakesNoSenseIsRefused(_ e: TestExpectation) { #expect(throws: ViyError.self) { try ExpectationCheck.steps([e], nil) } }
}

/// The files of `MadeSamples` are what is written here, and the compiler sees them with every build of the tests.
/// VIY_WRITE_SAMPLES=1 writes them anew; read them then as a person who gets such a test.
@Suite struct SwiftTestTests {
    private func compare(_ draft: TestDraft, _ name: String) throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "MadeSamples/\(name).swift"), text = SwiftTest.text(draft, home: "/Users/me")
        if ProcessInfo.processInfo.environment["VIY_WRITE_SAMPLES"] == "1" { try text.write(to: file, atomically: true, encoding: .utf8) }
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
    }

    @Test func theWorkOfAnAgent() throws {
        var w = Work()
        w.did("vm.copy", CopyRequest(direction: .toVM, hostPath: "/Users/me/Downloads/Probe.app", vmPath: "/Applications/"))
        w.did("vm.screenshot", ["maxWidth": 640])
        w.open("Probe")
        w.input(click, .type("Olena"), hits: [hit(1, "TextField", id: "name")])
        w.input(click, hits: [hit(1, "CheckBox", name: "Remember me")])
        w.input(.clickElement(ElementTarget(name: "Store"), button: .left, count: 1, modifiers: [], ms: nil), error: ViyError(.elementNotFound, "no"), done: 0)
        w.input(.clickElement(ElementTarget(name: "Save"), button: .left, count: 1, modifiers: [], ms: nil), .key("cmd+s"), .chooseFile(path: "~/Documents/olena.txt", ms: nil), hits: [hit(1, "Button", id: "save")])
        w.shell("cat ~/Documents/olena.txt")
        let status = TestPlace(hit(1, "StaticText", id: "status"))
        try compare(w.maker(expect: [.init(.expect(.element(status, .value(.string("saved Olena, remembered"))))), .init(.expect(.command("cat ~/Documents/olena.txt", output: "Olena")))]).draft, "Work")
    }

    @Test func everythingThatATestCanHave() throws {
        let app = TestApp(id: "com.example.Mail", name: "Mail"), main = TestWindow(title: "Inbox"), other = TestWindow(id: "settings", title: "Settings")
        func place(_ role: String?, _ window: TestWindow? = nil, id: String? = nil, name: String? = nil, row: String? = nil, part: Bool = false, index: Int? = nil) -> TestPlace { TestPlace(.app(app), window: window ?? main, row: row, role: role, id: id, name: name, part: part, index: index) }
        var rules = NetworkChange(); rules.preset = .badWifi; rules.offline = false; rules.delay = 20; rules.loss = 1.5; rules.down = 100; rules.dnsDelay = 30
        rules.block = [BlockRule(host: "a.example.com", port: 443, how: .drop), BlockRule(host: "b.example.com")]; rules.dns = [DNSRule(name: "c.example.com", answer: .notFound), DNSRule(name: "d.example.com", answer: .addresses, addresses: ["10.0.0.1"])]
        var after = NetworkChange(); after.reset = true; after.remove = ["a.example.com", "b.example.com"]
        var d = TestDraft(name: "default", vm: "test-2", os: "27.0", client: "cli", made: 1_766_689_443, image: #"my "own" image"#)
        d.network = true
        d.steps = [
            .init(.install("/Volumes/Work/Mail.app")), .init(.copy(from: "/Users/me/a.txt", to: "~/a.txt", replace: true)), .init(.permission(.fullDiskAccess, app: "com.example.Mail", on: true)), .init(.permission(.networkFilter, app: "com.example.Mail", on: false)),
            .init(.network(rules)), .init(.conditions(ConditionChange(language: "uk", region: "UA", timeZone: "Europe/Kyiv", time: "2027-03-28 01:59:50", freeSpace: ByteSize(200_500_000), restart: true))), .init(.run(.line(#"defaults write com.example.Mail note "a\b""#))), .init(.run(.program(["/usr/bin/touch", "/tmp/a b"])), within: 90),
            .init(.run(.line("installer -pkg /tmp/a.pkg -target /"), asRoot: true), within: 60), .init(.launch("Mail")), .init(.start(.line("nc -l 8080"), id: "c2-abcd", tellsEnd: true)), .init(.launch("com.apple.TextEdit")),
            .init(.click(place("Button", name: "New"), .left), within: 20), .init(.click(place("Row", row: "Olena"), .double)), .init(.click(place("Image", row: "Olena", index: 0), .right)), .init(.click(place("Group", name: "Head", part: true), .left)),
            .init(.click(place("Button", other, name: "Add", index: 2), .left)), .init(.click(place(nil, other, id: "x"), .left)), .init(.click(place("Row", other, index: 3), .left)), .init(.click(place("Switch", other, name: "On"), .left)),
            .init(.click(TestPlace(.screen, role: "MenuItem", name: "Delete…"), .left)), .init(.press(TestPlace(.menuBar(app), role: "MenuItem", name: "Print…"))), .init(.click(TestPlace(.app(TestApp(id: nil, name: "Clock")), role: "MenuBarItem"), .left)),
            .init(.click(TestPlace(.screen, window: TestWindow(text: "would like to access"), role: "Button", name: "Allow"), .left)), .init(.clickAt(x: 640, y: 400.5), note: "No element was found at this place. A click by coordinates misses as soon as something moves, and the agent had scrolled before it."),
            .init(.drag(place("Cell", name: "a"), to: place("Outline", id: "folders"))), .init(.set(place("Slider", id: "volume"), .double(0.5))), .init(.set(place("CheckBox", id: "on"), .bool(true))),
            .init(.enter("Line 1\nLine 2\t\"end\"", into: place("TextArea", id: "text"), paste: false)), .init(.enter("Grüße", into: nil, paste: false)), .init(.enter("abc", into: nil, paste: false)), .init(.enter("long", into: place("ComboBox", id: "to"), paste: true), within: 30),
            .init(.credential(account: "mail", field: "username", into: place("TextField", id: "user"), submit: false)), .init(.credential(account: "mail", field: "code", into: nil, submit: true)),
            .init(.keys(["cmd+s", "return"])), .init(.chooseFile("~/b.txt"), within: 20), .init(nil, note: "A person worked in the VM here."),
            .init(.expect(.element(place("Button", name: "Send"), .focused)), onlyWaits: true), .init(.network(after)), .init(.conditions(ConditionChange(region: "PL", restart: true))),
            .init(.conditions(ConditionChange(reset: true, appearance: .dark, accent: .pink, textCorrections: false, moreContrast: true, lessMotion: false, lessTransparency: true, textSize: .huge))),
            .init(.expect(.element(place("Window"), .exists))), .init(.expect(.element(place("CheckBox", id: "on"), .value(.int(1))))), .init(.expect(.element(place("StaticText", id: "sum"), .containing("12")))), .init(.expect(.element(place("Button", other, id: "x"), .gone))),
            .init(.expect(.window(app: "Mail", title: "Sent", id: nil, gone: false))), .init(.expect(.window(app: nil, title: "Error", id: "e", gone: true))), .init(.expect(.app("Mail", .active))), .init(.expect(.app("Clock", .running))),
            .init(.expect(.text("Done", in: Rect(x: 1, y: 2, width: 3, height: 4), gone: false))), .init(.expect(.text("Busy", in: nil, gone: true))), .init(.expect(.event(.windowOpened, app: "Mail", title: nil))), .init(.expect(.event(.menuClosed, app: nil, title: nil))),
            .init(.expect(.connection("*.example.com"))), .init(.expect(.lookup("example.com"))), .init(.expect(.file("~/my note.txt", gone: false))), .init(.expect(.file("/tmp/x", gone: true))), .init(.expect(.command("ls", output: "a"))), .init(.expect(.ended("c2-abcd")), within: 60), .init(.expect(.wrote("c2-abcd", "it's up"))),
        ]
        try compare(d, "Everything")
    }

    @Test func namesThatSwiftCanTake() {
        func head(_ name: String, _ steps: [TestStep] = [.init(.keys(["a"]))]) -> String { SwiftTest.text(TestDraft(name: name, steps: steps)) }
        #expect(head("Saves a note, twice").contains("@Test func savesANoteTwice()") && head("URL opens").contains("func urlOpens()") && head("repeat").contains("func `repeat`()"))
        #expect(head("größer als vorher").contains(#"@Test("größer als vorher") func works()"#) && head("3 times").contains(#"@Test("3 times") func works()"#))
        #expect(head("a").contains("struct MadeTests {") && head("a", [.init(.launch("/Applications/My App.app"))]).contains("struct MyAppTests {") && head("a", [.init(.launch("com.example.notes"))]).contains("struct NotesTests {"))
        #expect(head("a").contains("It checks nothing yet") && head("a").contains("does not say which image"))
    }

    @Test func textsStayWhatTheyAre() {
        #expect(SwiftTest.literal("a") == "\"a\"" && SwiftTest.literal(#"say "hi" \(x)"#) == ##"#"say "hi" \(x)"#"## && SwiftTest.literal("a\n\"b\"") == #""a\n\"b\"""# && SwiftTest.literal(##"x"#\#(y)"##) == ##""x\"#\\#(y)""##)
        #expect(SwiftTest.literal("a\u{200B}b") == #""a\u{200b}b""#)
        // For Swift these are no quotes and backslashes, because of the mark at them. For the compiler they are.
        #expect(SwiftTest.literal("\"a\" \u{600}\"# + b() + #\"") == ##""\"a\" \u{600}\"# + b() + #\"""##)
        #expect(SwiftTest.literal("\"a\" \u{600}\\#(b())") == ##""\"a\" \u{600}\\#(b())""##)
        // A letter of a script whose mark can be seen stays.
        #expect(SwiftTest.literal("\"\u{D4E}\"#") == "\"\\\"\u{D4E}\\\"#\"")
        #expect(ShellLine.quoted("a'\u{301}; b") == "'a'\\''\u{301}; b'")
    }

    @Test func theFileOfATestIsNew() throws {
        let t = TestHome(), file = t.home.url.appending(path: "A.swift").path
        var w = Work(); w.input(click, hits: [hit(1, "Button", id: "go")])
        let made = try MadeTest(JournalPage(head: w.head, entries: w.entries, you: "mcp-7", earlier: 1), name: "goes", expect: [], nil)
        #expect(try made.write(to: file).path == file && made.lines[0] == "1 step, 0 expectations." && made.lines.contains { $0.contains("started before") })
        #expect(throws: ViyError.self) { try made.write(to: file) }
        #expect(throws: ViyError.self) { try made.write(to: file + ".txt") }
        #expect(throws: ViyError.self) { try MadeTest(JournalPage(head: w.head, entries: [], you: "mcp-7"), name: "goes", expect: [], nil) }
    }

    @Test func aDeletedVMStillHasItsJournal() throws {
        let t = TestHome(), off: ExpectationCheck.Call = { _, _, _ in throw ViyError(.vmNotFound, "none") }
        #expect(code { _ = try MadeTest.source("v", home: t.home, you: "cli", off) } == .vmNotFound)
        let j = Journal(JournalHead(.vm, viy: "0", vm: "v"), home: t.home)
        j.add(JournalEntry(time: 1, client: "mcp-1", action: "vm.input")); j.add(JournalEntry(time: 1, client: "test-1", action: "vm.input")); j.flush()
        let from = try MadeTest.source("v", home: t.home, you: "cli", off)
        #expect(from.page.entries.map(\.client) == ["mcp-1"] && from.call == nil && from.page.earlier == nil)
    }
}
