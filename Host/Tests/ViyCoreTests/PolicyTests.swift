import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct PolicyTests {
    private func made(_ f: (inout Policy) -> Void) -> Policy { var p = Policy(); f(&p); return p }

    @Test func whatIsNotSetIsAllowed() {
        let p = Policy()
        #expect(p.isEmpty && p.preset == .open)
        // A build runs programs on this Mac, so it is the one that has to be allowed.
        for k in PolicyKind.allCases { #expect(p.decision(k) == (k == .builds ? .ask : .allow)) }
        #expect(made { $0[.input] = .ask; $0[.input] = .allow }.isEmpty)
    }

    @Test func buildsAreAskedAboutOneProject() throws {
        let place = try HostPath("/private/tmp"), n = Need(.builds, file: FileUse("/tmp", writes: false))
        // Whatever is said about files.
        for p in [Policy(), Policy(.careful), made { $0.folders = ["/private/tmp"] }] { #expect(try Judge(p).judge(n).verdict == .ask(Grant(.builds, place.path))) }
        #expect(try Judge(made { $0.always = [Grant(.builds, "/private/tmp")] }).judge(n).verdict == .allow && Judge(made { $0.always = [Grant(.builds, "/private")] }).judge(n).verdict == .ask(Grant(.builds, place.path)))
        #expect(try Judge(made { $0[.builds] = .allow }).judge(n).verdict == .allow && Judge(Policy(.looking)).judge(n).verdict == .deny)
        let free = made { $0[.builds] = .allow }
        // Said by the person, it is a rule of its own, and still the preset that it is.
        let asked = made { $0.set(.builds, .ask) }
        #expect(!asked.isEmpty && asked.preset == .open && !asked.isLooser(than: Policy()) && Policy().stricter(Policy()).isEmpty)
        #expect(free.isLooser(than: Policy()) && !free.isEmpty && free.preset == nil && free.stricter(Policy())[.builds] == .ask)
        #expect(try JSONDecoder().decode(Policy.self, from: JSONEncoder().encode(free)) == free)
    }

    @Test func rootIsNeverFreerThanCommands() {
        #expect(made { $0[.commands] = .deny }.decision(.root) == .deny && made { $0[.commands] = .ask }.decision(.root) == .ask)
        #expect(made { $0[.root] = .deny }.decision(.commands) == .allow)
    }

    @Test func foldersAloneCloseTheRest() {
        #expect(made { $0.folders = ["/a"] }.decision(.files) == .deny && made { $0.folders = ["/a"]; $0[.files] = .ask }.decision(.files) == .ask)
    }

    @Test func theStrictestNameOfAnAccountCounts() {
        let p = made { $0[.accounts] = .ask; $0.accounts = ["mail": .allow, "macos:img": .deny] }
        #expect(p.decision(account: ["mail"]) == .allow && p.decision(account: ["other"]) == .ask)
        #expect(p.decision(account: ["macos", "macos:vm", "macos:img"]) == .deny)
    }

    @Test func presets() {
        for x in Policy.Preset.allCases { #expect(Policy(x).preset == x) }
        #expect(PolicyKind.allCases.allSatisfy { Policy(.looking).decision($0) == .deny })
        let c = Policy(.careful)
        #expect(c.decision(.input) == .allow && c.decision(.root) == .ask && c.decision(.delete) == .ask)
        #expect(made { $0[.network] = .deny }.preset == nil)
    }

    @Test func ofTwoTheStricterHolds() {
        let a = made { $0[.commands] = .ask; $0.folders = ["/p", "/q/in"]; $0.accounts = ["mail": .allow]; $0[.accounts] = .deny }
        let b = made { $0[.commands] = .deny; $0.folders = ["/p/sub", "/q", "/r"]; $0.accounts = ["bank": .ask] }
        for s in [a.stricter(b), b.stricter(a)] {
            #expect(s[.commands] == .deny && Set(s.folders) == ["/p/sub", "/q/in"] && s[.files] == .deny)
            #expect(s.decision(account: ["mail"]) == .allow && s.decision(account: ["bank"]) == .deny && s.decision(account: ["x"]) == .deny)
            #expect(!s.isLooser(than: a) && !s.isLooser(than: b))
        }
        #expect(a.stricter(Policy()).folders == a.folders && Policy().stricter(Policy()).isEmpty)
        // Names that only begin alike are not inside.
        #expect(made { $0.folders = ["/pp"] }.stricter(made { $0.folders = ["/p"] }).folders == [])
    }

    @Test func looseningIsSeen() {
        let p = made { $0[.commands] = .ask; $0.folders = ["/p"]; $0.accounts = ["mail": .deny] }
        func loose(_ f: (inout Policy) -> Void) -> Bool { var n = p; f(&n); return n.isLooser(than: p) }
        #expect(loose { $0[.commands] = .allow } && loose { $0.folders.append("/q") } && loose { $0[.files] = .ask } && loose { $0.accounts = [:] } && loose { $0.always = [Grant(.commands)] } && loose { $0.untilStop = [Grant(.commands)] })
        #expect(!loose { _ in } && !loose { $0[.commands] = .deny } && !loose { $0.folders = ["/p/x"] } && !loose { $0[.network] = .ask } && !loose { $0.accounts["other"] = .ask })
    }

    @Test func rulesAreKeptAsTheyAre() throws {
        let p = made { $0[.root] = .ask; $0.folders = ["/a b"]; $0.accounts = ["mail": .allow]; $0.always = [Grant(.root), Grant(.files, "read /x")]; $0.untilStop = [Grant(.network)] }
        #expect(try JSONDecoder().decode(Policy.self, from: JSONEncoder().encode(p)) == p)
    }

    @Test func itIsKnownWhenThePersonHasChangedThem() throws {
        let t = TestHome(); try t.add(.vms, "a")
        let first = try #require(try t.home.changePolicy("a") { $0[.commands] = .ask }.changed)
        #expect(try t.home.changePolicy("a") { $0.always = [Grant(.commands)] }.changed == first && t.home.changePolicy("a") { $0.always = []; $0.untilStop = [Grant(.root)] }.changed == first)
        usleep(1000)
        let second = try #require(try t.home.changePolicy("a") { $0.set(.commands, .ask) }.changed); #expect(second > first)
        #expect(try t.home.policy("a").changed == second && t.home.policy("a").preset == nil && t.home.changePolicy("a") { $0 = Policy(.careful) }.preset == .careful)
        // Nothing is left of rules that allow everything.
        #expect(try t.home.changePolicy("a") { $0 = Policy(.open) }.isEmpty && t.home.policy("a").changed == nil)
    }

    @Test func aNewRuleEndsTheAnswersAboutIt() {
        func after(_ k: PolicyKind) -> [Set<Grant>] {
            var p = made { $0.always = [Grant(.root), Grant(.network)]; $0.untilStop = [Grant(.commands), Grant(.network)] }
            p.set(k, .ask)
            return [p.always, p.untilStop]
        }
        #expect(after(.network) == [[Grant(.root)], [Grant(.commands)]] && after(.root) == [[Grant(.network)], [Grant(.commands), Grant(.network)]])
        // Commands as root are never freer than those of the user.
        #expect(after(.commands) == [[Grant(.network)], [Grant(.network)]])
    }

    @Test(arguments: [#"{"rules":{"comands":"deny"}}"#, #"{"rules":{"commands":"maybe"}}"#, #"{"rule":{}}"#, "", "[]", #"{"folders":"x"}"#])
    func whatIsNotUnderstoodIsNoFreedom(text: String) throws {
        let t = TestHome(), vm = try t.add(.vms, "a")
        try Data(text.utf8).write(to: vm.url.appending(path: Home.policyName))
        #expect(code { _ = try t.home.policy("a") } == .notAllowed)
        #expect(code { try t.home.changePolicy("a") { $0[.root] = .deny } } == .notAllowed)
        try t.home.changePolicy("a", anew: true) { $0[.root] = .deny }
        #expect(try t.home.policy("a").rulesAlone == { var p = Policy(); p[.root] = .deny; return p }())
    }

    // MARK: Copies

    @Test func aCopyTakesTheStricterRulesAndNoAnswers() throws {
        let t = TestHome(); try t.add(.vms, "a"); try t.add(.images, "img")
        try t.home.changePolicy("a") { $0[.commands] = .ask; $0.always = [Grant(.commands)]; $0.untilStop = [Grant(.commands)] }
        try t.home.changePolicy(nil) { $0[.network] = .deny; $0[.make] = .ask; $0.always = [Grant(.make)] }
        try t.home.clone("a", to: "b"); try t.home.clone("img", to: "c")
        let b = try t.home.policy("b"), c = try t.home.policy("c")
        #expect(b[.commands] == .ask && b[.network] == .deny && b[.make] == .allow && b.always.isEmpty && b.untilStop.isEmpty && b.changed == nil)
        #expect(c[.commands] == .allow && c[.network] == .deny)
        // An image is no VM: it carries what its source had, and the rules for new VMs come when one is made of it.
        try t.home.makeImage("a", name: "from-a")
        let i = try t.home.policy("from-a")
        #expect(i[.commands] == .ask && i[.network] == .allow && i.always.isEmpty)
    }

    @Test func brokenRulesAreNotCopiedAway() throws {
        let t = TestHome(), a = try t.add(.vms, "a")
        try Data("{".utf8).write(to: a.url.appending(path: Home.policyName))
        #expect(code { try t.home.clone("a", to: "b") } == .notAllowed && code { _ = try t.home.find("b") } == .vmNotFound)
    }

    @Test func openRulesLeaveNoFile() throws {
        let t = TestHome(), a = try t.add(.vms, "a"), file = a.url.appending(path: Home.policyName).path
        try t.home.changePolicy("a") { $0[.root] = .deny }; #expect(FileManager.default.fileExists(atPath: file))
        try t.home.changePolicy("a") { $0 = Policy() }; #expect(!FileManager.default.fileExists(atPath: file))
    }

    @Test func changesAtOnceLoseNothing() throws {
        let t = TestHome(), home = t.home; try t.add(.vms, "a")
        DispatchQueue.concurrentPerform(iterations: 20) { n in _ = try? home.changePolicy("a") { $0.accounts["a\(n)"] = .deny } }
        #expect(try t.home.policy("a").accounts.count == 20)
    }
}

@Suite struct HostPathTests {
    /// A folder with `in/sub`, `out/secret` and an empty `in/file`.
    private final class Tree {
        let root: String
        init() throws {
            root = try HostPath(FileManager.default.temporaryDirectory.path).path + "/viy-path-\(UUID().uuidString.prefix(8))"
            for d in ["in/sub", "out"] { try FileManager.default.createDirectory(atPath: "\(root)/\(d)", withIntermediateDirectories: true) }
            for f in ["in/file", "out/secret"] { try Data("x".utf8).write(to: URL(filePath: "\(root)/\(f)")) }
        }
        deinit { try? FileManager.default.removeItem(atPath: root) }
        func link(_ at: String, to: String) throws { try FileManager.default.createSymbolicLink(atPath: "\(root)/\(at)", withDestinationPath: to) }
        func may(_ path: String, writes: Bool = false, replaces: Bool = false, folders: [String] = ["in"]) -> Judge.Verdict? {
            var p = Policy(); p.folders = folders.map { "\(root)/\($0)" }
            return try? Judge(p).judge(.file(path.hasPrefix("/") ? path : "\(root)/\(path)", writes: writes, replaces: replaces)).verdict
        }
    }

    @Test func insideIsAllowedAndOutsideIsNot() throws {
        let t = try Tree()
        for w in [false, true] {
            #expect(t.may("in/file", writes: w) == .allow && t.may("in/sub/new/deep", writes: w) == .allow)
            #expect(t.may("out/secret", writes: w) == .deny && t.may("in/../out/secret", writes: w) == .deny && t.may("innn", writes: w) == .deny && t.may("/etc/hosts", writes: w) == .deny)
        }
        #expect(t.may("in/sub/../file") == .allow)
    }

    @Test func linksCountForWhereTheyLead() throws {
        let t = try Tree()
        try t.link("in/way", to: "../out"); try t.link("in/one", to: "\(t.root)/out/secret"); try t.link("out/back", to: "../in"); try t.link("in/none", to: "/tmp/viy-nowhere-\(UUID())")
        #expect(t.may("in/way/secret") == .deny && t.may("in/way/new", writes: true) == .deny && t.may("in/one") == .deny)
        // `..` after a link goes up from where the link leads.
        #expect(t.may("in/way/../in/file") == .allow && t.may("in/way/../out/secret") == .deny)
        #expect(t.may("out/back/file") == .allow)
        // Something written there would come out somewhere else.
        #expect(t.may("in/none", writes: true) == nil && t.may("in/new/../../out/secret") == nil)
    }

    /// The kernel ends a name at the byte, also when Swift sees one Character in a slash and the accent after it.
    @Test func aSlashWithAnAccentIsASlash() throws {
        let t = try Tree()
        try t.link("in/way", to: "../out")
        #expect(t.may("in/way/\u{301}new", writes: true) == .deny && t.may("in/\u{301}new", writes: true) == .allow)
    }

    /// A disk that is away takes the rules with it.
    @Test func withoutTheFolderNobodyKnowsTheRules() throws {
        let t = TestHome(); #expect(try t.home.policy(nil) == Policy())
        try FileManager.default.removeItem(at: t.home.url)
        #expect(throws: ViyError.self) { try t.home.policy(nil) }
    }

    @Test func otherSpellingsAreTheSamePlace() throws {
        let t = try Tree()
        let isSensitive = !FileManager.default.fileExists(atPath: "\(t.root)/IN")
        if !isSensitive { #expect(t.may("IN/File") == .allow && t.may("In/new", writes: true) == .allow && t.may("OUT/secret") == .deny) }
        #expect(t.may("in//sub///") == .allow)
        // macOS has two ways to each home folder and to /tmp.
        let private_ = try HostPath("/tmp"), other = try HostPath("/private/tmp")
        #expect(private_ == other && private_.path == "/private/tmp")
        if FileManager.default.fileExists(atPath: "/System/Volumes/Data/Users") { #expect(try HostPath("/System/Volumes/Data/Users").isSame(HostPath("/Users"))) }
    }

    @Test func aFolderInAnAllowedOneIsAllowed() throws {
        let t = try Tree()
        #expect(t.may("in/sub", writes: true, replaces: true) == .allow)
        // The allowed folder itself stays: a link in its place would lead anywhere.
        #expect(t.may("in", writes: true, replaces: true) == .deny && t.may("in", writes: true) == .allow && t.may("in/", writes: true, replaces: true) == .allow)
        #expect(t.may("", writes: true, replaces: true) == .deny)
    }

    @Test func anAllowedFolderThatBecameALinkIsNone() throws {
        let t = try Tree()
        try FileManager.default.removeItem(atPath: "\(t.root)/in"); try t.link("in", to: "out")
        #expect(t.may("in/secret") == .deny && t.may("out/secret") == .deny)
        try FileManager.default.removeItem(atPath: "\(t.root)/in")
        #expect(t.may("in/x", writes: true) == .deny)
    }

    @Test(arguments: ["relative", "", "~/x", "/a\0b"]) func onlyWholePaths(path: String) { #expect(code { _ = try HostPath(path) } == .badRequest) }

    @Test func aQuestionIsAboutOnePlaceAndOneUse() throws {
        let t = try Tree()
        var p = Policy(); p[.files] = .ask
        func ask(_ path: String, _ w: Bool = false, _ r: Bool = false, run: Set<Grant> = []) throws -> Judge.Verdict { try Judge(p, run: run).judge(.file("\(t.root)/\(path)", writes: w, replaces: r)).verdict }
        guard case .ask(let g) = try ask("in/../in/file") else { Issue.record("no question"); return }
        #expect(g == Grant(.files, "read \(t.root)/in/file"))
        #expect(try ask("in/file", run: [g]) == .allow && ask("in/file", true, run: [g]) != .allow && ask("out/secret", run: [g]) != .allow)
        guard case .ask(let write) = try ask("in/file", true) else { Issue.record("no question"); return }
        #expect(try ask("in/file", true, true, run: [write]) != .allow)
        p.always = [g]; #expect(try ask("in/file") == .allow)
    }

    /// The rules keep an English word before the path; the window of the rules shows it to a person.
    @Test func anAnswerAboutAFileIsInTheLanguageOfThePerson() throws {
        let t = try Tree(), judge = Judge(Policy(.careful))
        for (writes, replaces, text) in [(false, false, "Read %1"), (true, false, "Write %1"), (true, true, "Replace %1")] {
            let path = "\(t.root)/in/a b"
            guard case .ask(let g) = try judge.judge(.file(path, writes: writes, replaces: replaces)).verdict else { Issue.record("no question"); return }
            let (words, english, other) = Speech.test(in: .uk) { (g.words, text.replacing("%1", with: path), tr(text, path)) }
            #expect(words == other && other != english && other.hasSuffix(" \(path)"))
        }
        #expect(Speech.test(in: .uk) { Grant(.accounts, "read me").words } == "read me" && Grant(.root).words == nil)
    }

    /// Also without any rule: whoever writes the rules needs none.
    @Test func ownFilesAreNeverWritten() throws {
        let t = TestHome(), vm = try t.add(.vms, "a"), h = t.home.url.path, support = t.home.url.appending(path: "support")
        let places = try t.home.protectedPlaces(support: support, programs: [])
        func may(_ path: String, _ w: Bool = true, _ r: Bool = false) throws -> Judge.Verdict { try Judge(Policy(), protected: places).judge(.file(path, writes: w, replaces: r)).verdict }
        for p in [vm.url.path + "/policy.json", vm.url.path + "/new", "\(h)/policy.json", "\(h)/vms/other/x", "\(h)/run/questions/x.answer", "\(h)/journal/x", "\(h)/settings.json", "\(support.path)/settings.json", "\(h)/VMS/a/policy.json"] { #expect(try may(p) == .ownFiles, "\(p)") }
        #expect(try may(h, true, true) == .ownFiles && may((h as NSString).deletingLastPathComponent, true, true) == .ownFiles)
        #expect(try may("\(h)/recordings/x.mov") == .allow && may("\(h)/recordings/x.mov", true, true) == .allow && may(vm.url.path + "/disk.img", false) == .allow)
        try FileManager.default.createSymbolicLink(atPath: "\(h)/way", withDestinationPath: vm.url.path)
        #expect(try may("\(h)/way/policy.json") == .ownFiles)
        // Not even in an allowed folder.
        var p = Policy(); p.folders = [try HostPath(h).path]
        #expect(try Judge(p, protected: places).judge(.file("\(h)/policy.json", writes: true)).verdict == .ownFiles)
    }
}

@Suite struct SortingTests {
    private func kinds(_ m: String, _ p: [String: JSONValue] = [:]) -> [PolicyKind] { Sorting.needs(m, .object(p)).map(\.kind) }

    @Test func requestsFallUnderTheirRules() {
        #expect(kinds("vm.pause") == [.power] && kinds("vm.resume") == [.power])
        #expect(kinds("vm.screenshot") == [] && kinds("vm.input") == [.input] && kinds("vm.exec", ["shell": .string("ls")]) == [.commands])
        // Whatever the method says, the request itself tells for whom it runs.
        for m in ["vm.exec", "vm.exec_start", "vm.exec_secret", "vm.exec_root"] { #expect(kinds(m, ["root": .bool(true)]) == [.root]) }
        #expect(kinds("vm.exec_look", ["id": .string("c1")]) == [] && kinds("vm.exec_look", ["id": .string("c1"), "stop": .bool(true)]) == [.commands])
        #expect(kinds("vm.record_start") == [] && kinds("vm.record_start", ["path": .string("/x")]) == [.files])
        #expect(kinds("vm.net_capture_start", ["path": .string("/x")]) == [.network, .files] && kinds("vm.update_tools", ["path": .string("/x")]) == [.system, .files])
        // A copy that can't be read is not let through.
        #expect(kinds("vm.copy", ["x": .int(1)]) == [.files])
    }

    /// ViyVM types the password of the user there.
    @Test func aPermissionAndAnUpdateNeedTheAccountToo() {
        #expect(kinds("vm.permission") == [.permissions, .accounts] && kinds("vm.update_install") == [.system, .accounts])
        #expect(Sorting.needs("vm.permission", .object([:])).contains { $0.kind == .accounts && $0.accounts == ["macos"] })
    }

    @Test func aCopyWritesOnlyOutOfTheVM() throws {
        let up = try Sorting.needs("vm.copy", JSONValue(encoding: CopyRequest(direction: .toVM, hostPath: "/a", vmPath: "/b"))), down = try Sorting.needs("vm.copy", JSONValue(encoding: CopyRequest(direction: .fromVM, hostPath: "/a", vmPath: "/b", replace: true)))
        #expect(up == [.file("/a", writes: false)] && down == [.file("/a", writes: true, replaces: true)])
    }

    @Test func whatNobodySortedCountsAsAChange() { #expect(!Sorting.knows("vm.brand_new") && kinds("vm.brand_new") == [.system]) }

    @Test func whoIsJudged() {
        for c in ["mcp-12", "mcp", "client", "", "cli", "tester", "application", "apple-1", "viyx", "MCP-1"] { #expect(Asker.isJudged(c), "\(c)") }
        for c in ["cli-1", "test-1-steps", "app", "app-12", "driver", "viy", "viy-e2e"] { #expect(!Asker.isJudged(c), "\(c)") }
    }

    /// The runner may get a method that nobody thought about here. Its own files are read, so that this is seen at once.
    @Test func everyMethodOfTheRunnerIsSorted() throws {
        var found = Set<String>()
        for f in try SpeechTests.files() where f.path.contains("/ViyRunner/") {
            for m in try String(contentsOf: f, encoding: .utf8).matches(of: /"(vm\.[a-z_]+)"/) { found.insert(String(m.output.1)) }
        }
        #expect(found.count > 20)
        #expect(found.filter { !Sorting.knows($0) }.sorted() == [], "sort them in Sorting.swift")
    }
}

@Suite struct QuestionTests {
    @Test func nothingInAQuestionIsUnseen() {
        #expect(Question.visible("a\u{202E}b\u{200B}c\u{1B}[2J") == "a‹U+202E›b‹U+200B›c‹U+1B›[2J")
        #expect(Question.visible("ls" + String(repeating: " ", count: 500) + "; rm -rf ~") == "ls‹500 spaces and empty lines›; rm -rf ~")
        #expect(Question.visible("ls" + String(repeating: "\n", count: 90) + "x").contains("90 spaces"))
        #expect(Question.visible("a\u{3164}b\u{2800}c\u{A0}d") == "a‹U+3164›b‹U+2800›c‹U+A0›d")
        #expect(Question.visible("ls\n\n\n\n\n\nrm") == "ls\n‹5 empty lines›\nrm" && Question.visible("a\n\nb") == "a\n\nb")
        #expect(Question.visible("caf\u{E9}\t\u{449}\u{43E}\nx") == "caf\u{E9}\t\u{449}\u{43E}\nx")
        let long = Question.visible(String(repeating: "a", count: 9000) + "END")
        #expect(long.count < 4100 && long.hasSuffix("END") && long.contains("characters are not shown here"))
    }

    @Test func theWholeCommandIsShown() throws {
        func details(_ m: String, _ r: some Encodable) throws -> String { try Question.details(m, JSONValue(encoding: r)) }
        let long = "echo " + String(repeating: "x", count: 1000) + "; rm -rf ~"
        #expect(try details("vm.exec", ["shell": long]) == long)
        #expect(try details("vm.exec", ["command": ["/bin/rm", "a b", "it's", ""]]) == "/bin/rm 'a b' 'it'\\''s' ''")
        #expect(Question.details("vm.brand_new", .object(["a": .string("/b")])) == #"vm.brand_new {"a":"/b"}"#)
        #expect(try Question.details("vm.input", .object(["actions": JSONValue(encoding: [InputAction.type("sudo rm"), .key("return")])])) == "type: sudo rm\nkey return")
    }

    @Test func theFirstAnswerCounts() throws {
        let t = TestHome(), box = QuestionBox(t.home), q = Question(vm: "a", client: "mcp-1", kind: .root, details: "id")
        #expect(!box.answer(q.id, .always) && box.open() == [])
        try box.post(q)
        #expect(box.open().map(\.id) == [q.id] && box.reply(q.id) == nil)
        #expect(box.answer(q.id, .no) && !box.answer(q.id, .always) && box.reply(q.id) == .no && box.open() == [])
        box.remove(q.id); #expect(box.reply(q.id) == nil)
    }

    @Test func whatNobodyWaitsForIsNotShown() throws {
        let t = TestHome(), box = QuestionBox(t.home)
        var late = Question(vm: "a", client: "c", kind: .root, details: ""), dead = late
        late.until = 1; dead.id = UUID(); dead.asker.started = 1
        try box.post(late); try box.post(dead)
        #expect(box.open() == [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.folder.path).count == 1)
    }

    @Test func errorsSayWhatNotToTry() {
        let d = PolicyErrors.denied(.files, vm: "a", "copy x", folders: ["/p"]), n = PolicyErrors.notApproved(.nobody(120), "id")
        #expect(d.code == .notAllowed && d.message.contains("/p") && d.message.contains("Nothing was done") && d.hint!.contains("another way") && !d.hint!.contains("viy policy"))
        #expect(n.code == .notApproved && n.message.contains("120 seconds") && n.message.contains("It was: id"))
    }

    @Test func theListTellsAllRules() {
        var p = Policy(.careful); p.folders = ["/p"]; p.accounts = ["mail": .deny]; p.always = [Grant(.root)]; p.untilStop = [Grant(.accounts, "bank")]
        let l = p.lines(newVMs: false)
        #expect(l.count == PolicyKind.allCases.count - 1 && p.lines(newVMs: true).count == PolicyKind.allCases.count)
        #expect(l.contains { $0.hasPrefix("files ") && $0.contains("yes in /p; elsewhere ask me") } && l.contains { $0.contains("mail: no; others: ask me") } && l.contains { $0.contains("always allowed by an answer: all") } && l.contains { $0.contains("allowed until the VM stops by an answer: bank") })
    }

    @Test func theJournalTellsWhoDecided() throws {
        func words(_ p: [String: JSONValue]) -> String { JournalEntry(time: 0, client: "person", action: "policy", params: .object(p)).words }
        #expect(words(["rule": .string("root"), "answer": .string("once"), "for": .string("mcp-1")]) == "allowed once: root for mcp-1")
        #expect(words(["rule": .string("files"), "answer": .string("deny"), "for": .string("mcp-1"), "path": .string("/x")]) == "refused by a rule: files for mcp-1, /x")
        #expect(try JournalEntry(time: 0, client: "viy", action: "policy.rules", params: JSONValue(encoding: Policy(.careful))).words == "rules for agents: careful")
    }
}
