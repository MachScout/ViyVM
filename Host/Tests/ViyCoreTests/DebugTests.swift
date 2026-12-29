import Foundation
import Synchronization
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct DebugTests {
    private final class Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "viy-debug-\(UUID().uuidString.prefix(8))")
        init(_ names: String...) throws { for n in [""] + names { try FileManager.default.createDirectory(at: url.appending(path: n), withIntermediateDirectories: true) } }
        deinit { try? FileManager.default.removeItem(at: url) }
    }
    private func message(_ f: () throws -> Void) -> String { do { try f(); return "" } catch { return (error as? ViyError)?.message ?? "\(error)" } }

    // MARK: The project

    @Test func aFolderIsEnough() throws {
        let f = try Folder("One/My.xcodeproj", "Two/A.xcodeproj", "Two/A.xcworkspace", "Three/A.xcodeproj", "Three/B.xcodeproj", "None")
        func name(_ p: String) throws -> String { try XcodeProject(f.url.path + "/" + p, scheme: "S", support: f.url).url.lastPathComponent }
        #expect(try name("One") == "My.xcodeproj" && name("One/My.xcodeproj/") == "My.xcodeproj" && name("Two") == "A.xcworkspace" && name("Three/B.xcodeproj") == "B.xcodeproj")
        #expect(message { _ = try name("Three") }.contains("A.xcodeproj, B.xcodeproj") && message { _ = try name("None") }.contains("no Xcode project") && message { _ = try name("x.xcodeproj") }.contains("There is no"))
        // It would be an option of xcodebuild.
        #expect(message { _ = try XcodeProject(f.url.path + "/One", scheme: "-exportArchive") }.contains("no name of a scheme"))
        let w = try XcodeProject(f.url.path + "/Two", scheme: "S", support: f.url).words("build")
        #expect(w.contains("-workspace") && w.contains("Debug") && !w.contains("-allowProvisioningUpdates"))
    }

    private func settings(_ targets: [(name: String, type: String, platform: String)]) throws -> Data {
        struct Target: Encodable { var action = "build", target: String, buildSettings: [String: String] }
        let all = targets.map { t in
            let app = t.type == "application", full = app ? t.name + ".app" : t.name
            return Target(target: t.name, buildSettings: ["PRODUCT_TYPE": "com.apple.product-type." + t.type, "PLATFORM_NAME": t.platform, "TARGET_BUILD_DIR": "/b/Debug", "FULL_PRODUCT_NAME": full,
                "EXECUTABLE_PATH": app ? "\(full)/Contents/MacOS/\(t.name)" : full, "PRODUCT_BUNDLE_IDENTIFIER": app ? "a.b" : "", "MACOSX_DEPLOYMENT_TARGET": "14.0"])
        }
        // As Xcode writes it.
        let e = JSONEncoder(); e.outputFormatting = .prettyPrinted
        return try Data("Resolved packages: [x]\n".utf8) + e.encode(all) + Data("\nsh: line 7: 83834 Terminated: 15          { read -r _ 0<&3; } > /dev/null 2>&1\n".utf8)
    }

    @Test func theProductOfTheScheme() throws {
        let app = ("My", "application", "macosx"), other = ("Helper", "application", "macosx"), tool = ("my-tool", "tool", "macosx"), kit = ("Kit", "framework", "macosx"), phone = ("Phone", "application", "iphoneos")
        func made(_ t: [(String, String, String)], _ scheme: String = "S") throws -> XcodeProject.Product { try XcodeProject.product(in: settings(t), scheme: scheme) }
        #expect(try made([kit, app]) == .init(name: "My.app", path: "/b/Debug/My.app", program: "Contents/MacOS/My", bundleID: "a.b", oldest: "14.0"))
        #expect(try made([tool]) == .init(name: "my-tool", path: "/b/Debug/my-tool", program: "", bundleID: nil, oldest: "14.0"))
        #expect(try made([app, tool]).name == "My.app" && made([app, other], "Helper").name == "Helper.app" && made([app, tool], "my-tool").name == "my-tool")
        #expect(message { _ = try made([app, other]) }.contains("several programs: My, Helper") && message { _ = try made([kit]) }.contains("neither") && message { _ = try made([phone]) }.contains("nothing for macOS"))
        #expect(message { _ = try XcodeProject.product(in: Data("no".utf8), scheme: "S") }.contains("can't be read"))
    }

    @Test func errorsOfABuildAreToldOnce() {
        let log = "Compile a.swift\n/p/a.swift:3:5: error: no such thing\n   ^\n/p/a.swift:3:5: error: no such thing\nxcodebuild: error: x\nCompile error: y.swift is fine\nwarning: errors: 0\n"
        #expect(XcodeProject.errors(in: log) == ["/p/a.swift:3:5: error: no such thing", "xcodebuild: error: x", "Compile error: y.swift is fine"])
        #expect(XcodeProject.errors(in: (1...30).map { "a:\($0): error: x" }.joined(separator: "\n")).last == "… and 10 more")
    }

    // MARK: The crash

    private let report = """
    {"app_name":"My","bug_type":"309"}
    {"threads":[{"frames":[]},{"triggered":true,"queue":"com.apple.main-thread","frames":[{"imageIndex":0,"imageOffset":100,"symbol":"total","symbolLocation":8},{"imageIndex":1,"imageOffset":9,"symbol":"NSApplicationMain"},{"imageIndex":0,"imageOffset":204},{"imageIndex":2,"imageOffset":1},{"imageIndex":7}]}],
     "usedImages":[{"name":"My","path":"/Users/u/viy-debug/My.app/Contents/MacOS/My","uuid":"AA-BB"},{"name":"AppKit","path":"/System/AppKit","uuid":"C"},{"name":"X","path":"/Users/u/viy-debug/My.app/../../X","uuid":"D"}]}
    """

    @Test func theCrashedThreadWithItsLines() throws {
        let s = try #require(CrashStack(report)), copy = "/Users/u/viy-debug/My.app"
        #expect(s.thread == "com.apple.main-thread")
        var asked: [String] = []
        let lines = s.lines(copy: copy, original: "/b/My.app") { asked.append("\($0) \($1) \($2)"); return ["total (/p/a.swift:3)", "main (/p/a.swift:9)"] }
        #expect(asked == ["/b/My.app/Contents/MacOS/My AA-BB [100, 203]"])
        #expect(lines == ["0  My  total (/p/a.swift:3)", "1  AppKit  NSApplicationMain", "2  My  main (/p/a.swift:9)", "3  X  + 1", "4  ?  ?"])
        // Another build by now: what the VM says is all that is known.
        #expect(s.lines(copy: copy, original: "/b/My.app") { _, _, _ in nil }.prefix(3) == ["0  My  total + 8", "1  AppKit  NSApplicationMain", "2  My  + 204"])
        // As macOS writes paths in the folder of the user.
        #expect(CrashStack.file(of: "/Users/USER/*/My.app/Contents/MacOS/My", copy: copy, original: "/b/My.app") == "/b/My.app/Contents/MacOS/My" && CrashStack.file(of: "/Users/USER/*/tool", copy: "/Users/u/viy-debug/tool", original: "/b/tool") == "/b/tool")
        #expect(CrashStack.file(of: "/usr/lib/My.appx/a", copy: copy, original: "/b/My.app") == nil && CrashStack.file(of: "/x/My.app/../a", copy: copy, original: "/b/My.app") == nil)
        #expect(s.lines(copy: copy, original: "/b", limit: 2) { _, _, _ in nil }.last == "… 3 more")
        #expect(CrashStack("nothing") == nil && CrashStack("{}\n{}") == nil)
    }

    @Test func linesOnlyOfTheSameBuild() throws {
        let f = try Folder(), source = f.url.appending(path: "a.c"), program = f.url.appending(path: "a").path
        try Data("int deep(int n) {\n  return n + 1;\n}\nint main(void) { return deep(1); }\n".utf8).write(to: source)
        _ = try MacReadings.output("/usr/bin/xcrun", ["clang", "-g", "-O0", "-arch", "arm64", "-o", program, source.path], limit: 60)
        let id = try #require(try MacReadings.output("/usr/bin/xcrun", ["dwarfdump", "--uuid", program], limit: 30).split(separator: " ").dropFirst().first.map(String.init))
        let table = try MacReadings.output("/usr/bin/xcrun", ["nm", program], limit: 30), deep = try #require(table.split(separator: "\n").first { $0.hasSuffix(" _deep") }?.split(separator: " ").first.flatMap { Int($0, radix: 16) })
        #expect(CrashStack.names(program, id.lowercased(), [deep - 0x1_0000_0000 + 8])?.first?.contains("a.c:2)") == true)
        #expect(CrashStack.names(program, "0-0", [0]) == nil && CrashStack.names(program, "", [0]) == nil)
    }

    // MARK: The run

    private func status(_ os: String = "14.6.1", _ can: [Capability] = [.background], user: Bool = true, runner: [String]? = ["vm.exec_secret"]) -> VMStatus {
        var s = VMStatus(name: "v", state: .guestReady, display: Rect(x: 0, y: 0, width: 1, height: 1), screenSource: nil)
        s.guest["root"] = GuestPart(Hello(role: .root, version: "1", os: os, capabilities: can)); s.methods = runner; if user { s.guest["session"] = GuestPart(Hello(role: .session, version: "1", os: os)) }
        return s
    }
    private let app = XcodeProject.Product(name: "It's.app", path: "/b/It's.app", program: "Contents/MacOS/It's", bundleID: "a.b", oldest: "14.0")

    @Test func whatCanNotRunIsNotBuilt() throws {
        try DebugRun.check(status(), app); try DebugRun.check(status("14.0"), app)
        #expect(message { try DebugRun.check(status("13.6"), app) }.contains("for macOS 14.0 and later, and \"v\" has 13.6"))
        #expect(message { try DebugRun.check(status(user: false)) }.contains("nobody is logged in") && message { try DebugRun.check(status("14.6.1", [])) }.contains("don't know"))
        // Its journal would have the arguments, also of a request that it refuses.
        for old in [nil, ["vm.exec", "vm.exec_start"]] { #expect(message { try DebugRun.check(status(runner: old)) }.contains("older viy")) }
    }

    /// Its guest tools still seem to be there, and the build would be for nothing.
    @Test func nothingIsBuiltForAPausedVM() throws {
        var s = status(); s.state = .paused
        #expect { try DebugRun.check(s) } throws: { ($0 as? ViyError)?.code == .vmPaused }
    }

    @Test func argumentsArriveAsTheyAre() throws {
        let c = try DebugRun.command("/bin/echo", ["a b", "$HOME", "x=y"], ["V": "1 2=3"])
        #expect(c.starts(with: ["/usr/bin/env", "NSUnbufferedIO=YES", "V=1 2=3", "/bin/sh"]))
        #expect(try MacReadings.output(c[0], Array(c.dropFirst())) == "a b $HOME x=y\n")
        #expect(throws: ViyError.self) { try DebugRun.command("/a", [], ["-S": "x"]) }
    }

    @Test func aTimeThatNoVMTakesIsRefusedFirst() throws {
        let f = try Folder("My.xcodeproj"), project = try XcodeProject(f.url.path, scheme: "S", support: f.url)
        for t in [0, 0.5, 86_401, .nan] { #expect(message { _ = try DebugRun.start(project, vm: "v", limit: t, support: f.url) { m, _, _ in Issue.record("asked for \(m)"); return .null } }.contains("1 to 86400")) }
        try DebugRun.check([], [:], limit: 86_400); try DebugRun.check([], [:], limit: nil)
    }

    @Test func aProjectIsBuiltByOneAtATime() throws {
        let f = try Folder("My.xcodeproj", "Other.xcodeproj")
        func project(_ n: String) throws -> XcodeProject { try XcodeProject(f.url.path + "/\(n).xcodeproj", scheme: "S", support: f.url) }
        // Each opens the file anew, as another process does.
        let mine = try project("My"), again = try project("My"), other = try project("Other"), stop = TestStop()
        var waited = false
        try mine.alone(TestStop()) {
            #expect(message { _ = try other.alone(stop, limit: 0) { 1 } } == "")
            #expect(message { _ = try again.alone(stop, limit: 0, waiting: { waited = true }) { Issue.record("both build") } }.contains("goes on"))
            stop.stop()
            #expect(message { _ = try again.alone(stop) { Issue.record("both build") } }.contains("was ended"))
        }
        #expect(try waited && again.alone(TestStop(), limit: 0) { 2 } == 2)
    }

    @Test func xcodeStartsOnlyWhileTheProjectIsTheSame() throws {
        let f = try Folder("My.xcodeproj"), project = try XcodeProject(f.url.path, scheme: "S", support: f.url)
        XcodeProject.$still.withValue({ throw ViyError(.notAllowed, "moved") }) {
            #expect(message { _ = try project.product(TestStop()) } == "moved" && message { try project.build(app, TestStop()) } == "moved")
        }
    }

    @Test func aLongRunIsNotForgotten() throws {
        let f = try Folder(), vm = VM(ended(0)), runs = f.url.appending(path: "xcode/runs")
        for i in 0..<130 { try DebugRun(id: "c\(i)-abcd", vm: "v", product: app, place: "/x", cursor: nil, process: "/p").save(f.url) }
        #expect(try DebugRun.find("c0-abcd", vm: "v", support: f.url).id == "c0-abcd")
        let old = try #require(FileManager.default.contentsOfDirectory(atPath: runs.path).first { $0.hasPrefix("c0-") })
        try FileManager.default.setAttributes([.modificationDate: Date.now - 91 * 86_400], ofItemAtPath: runs.appending(path: old).path)
        _ = try DebugRun.launch(app, from: "My-1", vm: "w", arguments: [], environment: [:], limit: nil, support: f.url, vm.call)
        #expect(throws: ViyError.self) { try DebugRun.find("c0-abcd", vm: "v", support: f.url) }
    }

    @Test func offsetsOfAReportAreNotTrusted() throws {
        let s = try #require(CrashStack(report.replacing("\"imageOffset\":204", with: "\"imageOffset\":\(Int.min)")))
        var asked: [Int] = []
        let lines = s.lines(copy: "/Users/u/viy-debug/My.app", original: "/b/My.app") { asked = $2; return ["total (/p/a.swift:3)"] }
        #expect(asked == [100] && lines[0].contains("a.swift:3") && lines[2] == "2  My  ?")
    }

    @Test func theProgramKeepsTheNumberThatWasWrittenDown() throws {
        let f = try Folder(), file = f.url.path + "/a b"
        let c = try DebugRun.command("/bin/sh", ["-c", "echo $$"], [:], process: ShellWord.quoted(file))
        #expect(try MacReadings.output(c[0], Array(c.dropFirst())) == String(contentsOfFile: file, encoding: .utf8))
    }

    @Test func onlyNamesAreWrittenDown() throws {
        let c = try DebugRun.command("/x/My", ["--key", "hunter-22"], ["TOKEN": "hunter=22"], process: "/p")
        #expect(DebugRun.told(c) == ["NSUnbufferedIO=…", "TOKEN=…", "/x/My", "…", "…"])
        #expect(try DebugRun.told(DebugRun.command("/x", [], ["TOKEN": "\u{301}hunter"])) == ["NSUnbufferedIO=…", "TOKEN=…", "/x"])
        for c in [nil, [], ["hunter-22"], ["/usr/bin/env", "/bin/sh", "-c", "hunter-22"]] { #expect(DebugRun.told(c) == ["‹not told›"]) }
        let q = try Question.details("vm.exec_secret", JSONValue(encoding: ExecRequest(command: c, background: true, secret: true)))
        #expect(q.contains("TOKEN=") && q.contains("/x/My") && !q.contains("hunter"))
    }

    /// The real script, with a home folder of its own.
    @Test func theLastRunIsEnded() throws {
        let f = try Folder("viy-debug/It's-1/It's.app", "viy-debug/It's-2/It's.app"), program = f.url.resolvingSymlinksInPath().path + "/viy-debug/It's-1/It's.app/run", other = f.url.resolvingSymlinksInPath().path + "/viy-debug/It's-2/It's.app/run"
        // A copy of a program of macOS would not run.
        try Data("#include <unistd.h>\nint main(void) { return sleep(60); }\n".utf8).write(to: f.url.appending(path: "a.c"))
        for p in [program, other] { _ = try MacReadings.output("/usr/bin/xcrun", ["clang", "-o", p, f.url.path + "/a.c"], limit: 60) }
        let running = try [program, other].map { p in let x = Process(); x.executableURL = URL(filePath: p); try x.run(); return x }
        defer { running.forEach { $0.terminate() } }
        let ends = Process(); ends.executableURL = URL(filePath: "/bin/zsh"); ends.arguments = ["-c", DebugRun.ending("It's.app", in: "It's-1")]; ends.environment = ["HOME": f.url.resolvingSymlinksInPath().path, "PATH": "/usr/bin:/bin"]
        // A list that can't be read does not mean that nothing runs.
        for (i, ps) in ["#!/bin/sh\nexit 1\n", "#!/bin/sh\n"].enumerated() {
            let bin = f.url.path + "/bin\(i)"; try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
            try Data(ps.utf8).write(to: URL(filePath: bin + "/ps")); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/ps")
            let blind = Process(); blind.executableURL = ends.executableURL; blind.arguments = ends.arguments; blind.environment = ["HOME": ends.environment!["HOME"]!, "PATH": "\(bin):/usr/bin:/bin"]
            blind.standardError = FileHandle.nullDevice
            try blind.run(); blind.waitUntilExit()
            #expect(blind.terminationStatus == 1 && running[0].isRunning)
        }
        try ends.run(); ends.waitUntilExit()
        #expect(ends.terminationStatus == 0 && !running[0].isRunning && running[1].isRunning)
    }

    /// A VM that answers what it was told to.
    private final class VM: Sendable {
        let asked = Mutex<[(String, JSONValue)]>([]), end: CommandState, crash: String?, report: String, process: String
        let told = Mutex(false)
        init(_ end: CommandState, crash: String? = nil, report: String = "", process: String = "71") { self.process = process; self.end = end; self.crash = crash; self.report = report }
        func call(_ m: String, _ p: JSONValue, _: Double) throws -> JSONValue {
            asked.withLock { $0.append((m, p)) }
            switch m {
            case "vm.exec": return try JSONValue(encoding: ExecResult(status: 0, output: try (p.decode() as ExecRequest).command.map { $0[1].contains("/.runs/") ? process + "\n" : report } ?? "", errors: "", truncated: false, timedOut: false))
            case "vm.copy": return try JSONDecoder().decode(JSONValue.self, from: Data(#"{"kind":"tree","bytes":1,"sha256":"","path":"/Users/u/viy-debug/It's-1/It's.app"}"#.utf8))
            case "vm.events":
                let r: EventsRequest = try p.decode()
                // The report about the run before comes late, and first.
                func crashed(_ pid: Int32, _ what: String) -> VMEvent { VMEvent(seq: 2, ts: Date(), event: GuestEvent(.appCrashed, source: .diff, app: AppInfo(pid: pid, name: "It's", bundleID: "a.b"), details: what)) }
                guard r.since != nil, let crash else { return try JSONValue(encoding: EventsPage(events: [], cursor: "a-1", remaining: 0)) }
                return try JSONValue(encoding: EventsPage(events: told.withLock { let now = $0; $0 = true; return now } ? [crashed(71, crash)] : [crashed(70, "EXC_OLD; report: /old.ips")], cursor: "a-3", remaining: 0))
            case "vm.exec_secret": return try JSONValue(encoding: CommandState(id: "c1-abcd", running: true, seconds: 0))
            case "vm.exec_look": return try JSONValue(encoding: end)
            case "vm.wait_for":
                let r: WaitRequest = try p.decode()
                if r.conditions[0].kind == .command { return try JSONValue(encoding: WaitResult(satisfied: !end.running, seconds: 0, found: [])) }
                guard crash != nil else { throw ViyError(.badRequest, "no more") }
                return try JSONValue(encoding: WaitResult(satisfied: true, seconds: 0, found: []))
            default: Issue.record("asked for \(m)"); return .null
            }
        }
    }
    private func ended(_ status: Int32, stopped: Bool? = nil) -> CommandState { CommandState(id: "c1-abcd", running: false, seconds: 2, status: status, output: "out", stopped: stopped) }

    @Test func aRunFromCopyToCrash() throws {
        let f = try Folder(), vm = VM(ended(133), crash: "EXC_BREAKPOINT (SIGTRAP): Index out of range; report: /Users/u/Library/r.ips", report: report.replacing("My.app", with: "It's.app"))
        let run = try DebugRun.launch(app, from: "It's-1", vm: "v", arguments: ["x"], environment: [:], limit: 9, support: f.url, vm.call)
        #expect(vm.asked.withLock { $0.map(\.0) } == ["vm.exec", "vm.copy", "vm.events", "vm.exec_secret"])
        #expect(vm.asked.withLock { $0[1].1["vmPath"]?.string == "~/viy-debug/It's-1/It's.app" && $0[1].1["replace"]?.bool == true })
        #expect(try vm.asked.withLock { try ($0[3].1.decode() as ExecRequest).command?.suffix(2) } == ["/Users/u/viy-debug/It's-1/It's.app/Contents/MacOS/It's", "x"])
        // Another call finds it again, but only in its own VM.
        #expect(try DebugRun.find("c1-abcd", vm: "v", support: f.url) == run)
        // Commands are counted in each VM, so another one may have the same id.
        let other = try DebugRun.launch(app, from: "It's-1", vm: "studio/v", arguments: [], environment: [:], limit: nil, support: f.url, vm.call)
        #expect(try DebugRun.find("c1-abcd", vm: "v", support: f.url) == run && DebugRun.find("c1-abcd", vm: "studio/v", support: f.url) == other)
        for (id, name) in [("c1-abcd", "w"), ("../../x", "v"), ("c2-abcd", "v")] { #expect(throws: ViyError.self) { try DebugRun.find(id, vm: name, support: f.url) } }

        let s = try run.wait(5, names: { _, _, _ in ["f (/p/a.swift:3)", "g (/p/a.swift:9)"] }, vm.call)
        #expect(s.signal == SIGTRAP && s.crash?.report == "/Users/u/Library/r.ips")
        #expect(s.lines.prefix(5) == ["c1-abcd crashed with SIGTRAP after 2.0 s", "EXC_BREAKPOINT (SIGTRAP): Index out of range", "report in the VM: /Users/u/Library/r.ips", "thread that crashed (com.apple.main-thread):", "  0  My  f (/p/a.swift:3)"])
    }

    @Test func otherEnds() throws {
        let run = DebugRun(id: "c1-abcd", vm: "v", product: app, place: "/x", cursor: "a-1", process: "/x/.runs/1")
        func first(_ c: CommandState) throws -> (String, Int) { let vm = VM(c), s = try run.wait(1, vm.call); #expect(s.crash == nil); return (s.lines[0], vm.asked.withLock { $0.count }) }
        #expect(try first(ended(0)) == ("c1-abcd ended with exit code 0 after 2.0 s", 2) && first(ended(3)) == ("c1-abcd ended with exit code 3 after 2.0 s", 2))
        #expect(try first(ended(143, stopped: true)) == ("c1-abcd was stopped after 2.0 s", 2) && first(ended(137)) == ("c1-abcd ended with exit code 137, which may also mean SIGKILL, after 2.0 s", 2))
        // No report came: then nothing says that it crashed.
        #expect(try first(ended(134)) == ("c1-abcd ended with exit code 134, which may also mean SIGABRT, after 2.0 s", 5) && run.wait(1, VM(ended(134)).call).signal == nil)
        // Whose report it is can't be known.
        #expect(try run.wait(1, VM(ended(133), crash: "EXC", process: "").call).crash == nil)
        #expect(try first(CommandState(id: "c1-abcd", running: true, seconds: 1)).0 == "c1-abcd runs since 1.0 s")
    }

    @Test func aQuestionOfMacOSIsTold() throws {
        let run = DebugRun(id: "c1-abcd", vm: "v", product: app, place: "/x", cursor: "a-1", process: "/x/.runs/1")
        var c = CommandState(id: "c1-abcd", running: true, seconds: 1); c.hint = "Answer it."
        #expect(try run.wait(1, VM(c).call).lines == ["c1-abcd runs since 1.0 s", "Answer it."])
        c.asked = "May it?"
        #expect(try run.wait(1, VM(c).call).lines == ["c1-abcd runs since 1.0 s, and waits for macOS, which asks on the screen of the VM: May it?", "Answer it."])
    }

    @Test func aPauseWhileACrashIsLookedForIsTold() throws {
        let run = DebugRun(id: "c1-abcd", vm: "v", product: app, place: "/x", cursor: "a-1", process: "/x/.runs/1"), vm = VM(ended(133), crash: "EXC")
        for m in ["vm.exec", "vm.events"] {
            #expect { try run.wait(1) { if $0 == m { throw ViyError(.vmPaused, "paused") }; return try vm.call($0, $1, $2) } } throws: { ($0 as? ViyError)?.code == .vmPaused }
            #expect(try run.wait(1) { if $0 == m { throw ViyError(.timeout, "late") }; return try vm.call($0, $1, $2) }.crash == nil)
        }
    }

    @Test func aLookDoesNotWait() throws {
        let run = DebugRun(id: "c1-abcd", vm: "v", product: app, place: "/x", cursor: "a-1", process: "/x/.runs/1"), vm = VM(CommandState(id: "c1-abcd", running: true, seconds: 1))
        #expect(try run.wait(0, vm.call).command.running && vm.asked.withLock { $0.map(\.0) } == ["vm.exec_look"])
        #expect(try run.wait(0.2, vm.call).command.running)
        #expect(vm.asked.withLock { $0.compactMap { $0.0 == "vm.wait_for" ? $0.1["timeout"] : nil } }.allSatisfy { let t: Double? = try? $0.decode(); return t.map { $0 > 0 && $0 <= 0.2 } == true })
    }
}
