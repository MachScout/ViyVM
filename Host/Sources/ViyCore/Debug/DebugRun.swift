import Foundation
import ViyProtocol

/// A program that was built here and runs in a VM. It is written down, so that another call can wait for its end.
public struct DebugRun: Codable, Equatable, Sendable {
    /// Of the command in the background.
    public var id: String
    public var vm: String
    public var product: XcodeProject.Product
    /// Where the copy lies in the VM.
    public var place: String
    /// Events after it may belong to this run.
    public var cursor: String?
    /// The file in the VM where the process has put its number. Reports about crashes come late, also those about the run before.
    public var process: String

    public typealias Call = (_ method: String, _ params: JSONValue, _ seconds: Double) throws -> JSONValue
    /// The folder in the home folder of the VM's user. macOS asks nobody about it.
    static let folder = "viy-debug"
    /// Seconds that macOS has to write about a crash: 43 were seen on 27.3.1.
    static let crashPatience = 90.0

    // MARK: Start

    /// What `check` needs of `vm.state`.
    public static let question = JSONValue.object(["brief": .bool(true), "methods": .bool(true)])

    /// What can't work is not built.
    public static func check(_ s: VMStatus, _ p: XcodeProject.Product? = nil) throws {
        if s.state == .paused { throw ViyError(.vmPaused, "\"\(s.name)\" is paused, so nothing was built.", hint: "Let it go on: viy resume \(s.name)") }
        guard let root = s.guest["root"], s.guest["session"] != nil else {
            throw ViyError(.guestNotConnected, "\"\(s.name)\" has no guest tools that answer, or nobody is logged in there.", hint: "Start it and wait until it is ready: viy start \(s.name) --wait")
        }
        guard root.capabilities.contains(.background) else { throw ViyError(.toolsOutdated, "The guest tools of this VM (\(root.version)) don't know commands in the background.", hint: "Update them: viy tools update <vm>") }
        guard s.methods?.contains("vm.exec_secret") == true else {
            throw ViyError(.badRequest, "\"\(s.name)\" was started by an older viy, which would write arguments and variables of the program into its journal.", hint: "Stop it and start it again.")
        }
        if let oldest = p?.oldest, let os = root.os, os.compare(oldest, options: .numeric) == .orderedAscending {
            throw ViyError(.badRequest, "\(p!.name) is for macOS \(oldest) and later, and \"\(s.name)\" has \(os).", hint: "Lower the deployment target of the project, or take a VM with a newer macOS.")
        }
    }

    /// Each project has a folder of its own: another checkout may make a program of the same name at the same time.
    /// Ends what runs from this place, as Xcode ends the last run, and waits for it. The path is compared as text, not as a pattern.
    static func ending(_ name: String, in project: String) -> String {
        """
        \(endingStart); mkdir -p $d/.runs $d/\(ShellWord.quoted(project)) || exit 1; p=$d/\(ShellWord.quoted(project + "/" + name))
        find $d/.runs -type f -mtime +7 -delete
        found() { l=$(ps -xwwo pid=,comm=) && [ -n "$l" ] || { echo "The list of processes can't be read." >&2; return 1; }
          printf '%s\\n' "$l" | while read -r n c; do case "$c" in "$p"|"$p"/*) echo $n;; esac; done; }
        for s in TERM KILL; do
          all=$(found) || exit 1; [ -z "$all" ] && exit 0
          echo "$all" | xargs kill -$s 2>/dev/null
          for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do all=$(found) || exit 1; [ -z "$all" ] && exit 0; sleep 0.2; done
        done
        exit 1
        """
    }
    private static let endingStart = "d=$HOME/\(folder)"
    static func isEnding(_ line: String) -> Bool { line.hasPrefix(endingStart + ";") }

    /// `env` puts nothing in the way of a `=` in the path, because the shell comes between them.
    /// The shell writes down its number, which the program keeps after `exec`.
    static func command(_ program: String, _ arguments: [String], _ environment: [String: String], process: String = "") throws -> [String] {
        for k in environment.keys where k.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) == nil { throw ViyError(.badRequest, "\"\(k)\" is no name of a variable.") }
        // As in Xcode: without it the last lines before a crash would stay in the program.
        let all = ["NSUnbufferedIO": "YES"].merging(environment) { $1 }
        return ["/usr/bin/env"] + all.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" } + ["/bin/sh", "-c", (process.isEmpty ? "" : "echo $$ > \(process); ") + #"cd; exec "$0" "$@""#, program] + arguments
    }

    /// What may be written down of it: names of variables, the program, and how many arguments there are. Cut at the byte: for Swift a `=` with
    /// an accent after it is another Character.
    public static func told(_ command: [String]?) -> [String] {
        guard let c = command, c.first == "/usr/bin/env", let shell = c.firstIndex(of: "/bin/sh"), c.count > shell + 3 else { return ["‹not told›"] }
        return c[1..<shell].map { String(decoding: $0.utf8.prefix { $0 != UInt8(ascii: "=") }, as: UTF8.self) + "=…" } + [c[shell + 3]] + c.dropFirst(shell + 4).map { _ in "…" }
    }

    /// Before a person is asked and before minutes of building.
    public static func check(_ arguments: [String], _ environment: [String: String], limit: Double?) throws {
        _ = try command("", arguments, environment)
        guard (1...ExecRequest.longest).contains(limit ?? 1) else { throw ViyError(.badRequest, "timeout must be 1 to \(Int(ExecRequest.longest)) seconds.", hint: "Without it there is no limit.") }
    }

    /// Builds, copies and starts. `say` tells a person how far it is.
    public static func start(_ project: XcodeProject, vm: String, arguments: [String] = [], environment: [String: String] = [:], limit: Double? = nil, support: URL = Home.defaultURL,
                             stop: TestStop = TestStop(), say: (String) -> Void = { _ in }, _ call: Call) throws -> DebugRun {
        try check(arguments, environment, limit: limit)
        let status: VMStatus = try call("vm.state", question, 30).decode()
        try check(status)
        return try project.alone(stop, waiting: { say("waiting for another build of this project") }) {
            say("reading the scheme \(project.scheme)")
            let product = try project.product(stop)
            try check(status, product)
            say("building \(product.name)")
            try project.build(product, stop)
            say("copying it to \(vm)")
            return try launch(product, from: project.folder.lastPathComponent, vm: vm, arguments: arguments, environment: environment, limit: limit, support: support, call)
        }
    }

    static func launch(_ product: XcodeProject.Product, from project: String, vm: String, arguments: [String], environment: [String: String], limit: Double?, support: URL, _ call: Call) throws -> DebugRun {
        let ended: ExecResult = try call("vm.exec", JSONValue(encoding: ExecRequest(shell: ending(product.name, in: project), timeout: 30)), 45).decode()
        guard ended.status == 0 else { throw ViyError(.internalError, "The last run of \(product.name) can't be ended in the VM. \(ended.errors.prefix(300))", hint: "See: viy exec \(vm) --shell 'ps -x'") }
        let copy: Transfer.Sum = try call("vm.copy", JSONValue(encoding: CopyRequest(direction: .toVM, hostPath: product.path, vmPath: "~/\(folder)/\(project)/\(product.name)", replace: true)), 6 * 3600).decode()
        let cursor = try? (call("vm.events", JSONValue(encoding: EventsRequest(limit: 1)), 10).decode() as EventsPage).cursor
        let program = product.program.isEmpty ? copy.path : copy.path + "/" + product.program
        let process = URL(filePath: copy.path).deletingLastPathComponent().deletingLastPathComponent().path + "/.runs/" + UUID().uuidString
        let r = ExecRequest(command: try command(program, arguments, environment, process: ShellWord.quoted(process)), timeout: limit, background: true, secret: true)
        let s: CommandState = try call(r.method, JSONValue(encoding: r), 30).decode()
        let run = DebugRun(id: s.id, vm: vm, product: product, place: copy.path, cursor: cursor, process: process)
        try run.save(support)
        return run
    }

    // MARK: Written down

    /// Commands count from 1 in each VM, so the id alone says too little. `vm` is `studio/demo` for one on another Mac.
    private static func file(_ id: String, _ vm: String, _ support: URL) throws -> URL {
        // It becomes the name of a file, and comes from a VM or an agent.
        guard id.wholeMatch(of: /[a-z0-9-]{1,40}/) != nil else { throw ViyError(.badRequest, "\"\(id)\" is no id of a run.") }
        return XcodeProject.folder(support).appending(path: "runs/\(id)-\(XcodeProject.mark(vm)).json")
    }

    func save(_ support: URL) throws {
        let f = try Self.file(id, vm, support), folder = f.deletingLastPathComponent(), files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: f, options: .atomic)
        // By age and not by number: a program may run on while a hundred others come and go. In so many days a VM is stopped once.
        let all = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]).map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now) }
        for (old, date) in all where date < .now - 90 * 86_400 { try? files.removeItem(at: old) }
    }

    public static func find(_ id: String, vm: String, support: URL = Home.defaultURL) throws -> DebugRun {
        guard let r = try? JSONDecoder().decode(DebugRun.self, from: Data(contentsOf: file(id, vm, support))), r.vm == vm else {
            throw ViyError(.commandNotFound, "There is no run \(id) of a build in \"\(vm)\".", hint: "The id comes from viy debug run or vm_debug_run. For other commands: viy wait \(vm) --command \(id)")
        }
        return r
    }

    // MARK: End

    public struct Crash: Codable, Equatable, Sendable {
        /// What macOS says, such as `EXC_BREAKPOINT (SIGTRAP): Fatal error: …`.
        public var cause: String
        /// Path in the VM.
        public var report: String?
        public var thread: String?
        /// The thread that crashed, with file and line where the build knows them.
        public var stack: [String]
    }

    public struct State: Codable, Sendable {
        public var command: CommandState
        /// The number of the signal that ended the program, when a report proves it. Without one `status` alone can't tell it from an exit code.
        public var signal: Int32?
        public var crash: Crash?

        public var lines: [String] {
            let c = command
            var first = "\(c.id) runs since \(c.seconds) s"
            if !c.running {
                let how = if c.timedOut == true { "was ended: its time ran out" } else if c.stopped == true { "was stopped" }
                    else if let signal { "crashed with \(DebugRun.name(of: signal))" }
                    else { "ended with exit code \(c.status ?? 0)" + (DebugRun.signal(c).map { ", which may also mean \(DebugRun.name(of: $0))," } ?? "") }
                first = "\(c.id) \(how) after \(c.seconds) s"
            }
            // It may wait for an answer on the screen, and would do so for good.
            if c.running, let question = c.asked { first += ", and waits for macOS, which asks on the screen of the VM: \(question)" }
            let more = c.running ? c.hint.map { [$0] } ?? [] : []
            guard let crash else { return [first] + more }
            return [first, crash.cause] + (crash.report.map { ["report in the VM: \($0)"] } ?? []) + (crash.stack.isEmpty ? [] : ["thread that crashed\(crash.thread.map { " (\($0))" } ?? ""):"] + crash.stack.map { "  " + $0 })
        }
    }

    /// Those after which macOS writes a report.
    static let crashes: [Int32: String] = [SIGILL: "SIGILL", SIGTRAP: "SIGTRAP", SIGABRT: "SIGABRT", SIGFPE: "SIGFPE", SIGBUS: "SIGBUS", SIGSEGV: "SIGSEGV", SIGSYS: "SIGSYS"]
    /// The guest tools give 128 and its number for a signal, and a program may end with such a code by itself.
    static func signal(_ c: CommandState) -> Int32? { c.status.flatMap { (129...159).contains($0) ? $0 - 128 : nil } }
    static func name(of signal: Int32) -> String { crashes[signal] ?? [SIGKILL: "SIGKILL", SIGTERM: "SIGTERM", SIGINT: "SIGINT", SIGHUP: "SIGHUP", SIGPIPE: "SIGPIPE"][signal] ?? "signal \(signal)" }

    /// Waits for the end, for so many seconds. After a crash it takes longer: until macOS has written about it.
    public func wait(_ seconds: Double, _ call: Call) throws -> State { try wait(seconds, names: CrashStack.names, call) }

    func wait(_ seconds: Double, names: (String, String, [Int]) -> [String]?, _ call: Call) throws -> State {
        let end = ContinuousClock.now + .seconds(max(0, seconds))
        while seconds > 0 {
            let left = min(600, ContinuousClock.now.duration(to: end) / .seconds(1))
            guard left > 0, !(try call("vm.wait_for", JSONValue(encoding: WaitRequest(conditions: [WaitCondition(.command, id: id)], timeout: left)), left + 30).decode() as WaitResult).satisfied else { break }
        }
        let c: CommandState = try call("vm.exec_look", JSONValue(encoding: ExecRequest(id: id)), 30).decode()
        guard !c.running, c.timedOut != true, c.stopped != true, let signal = Self.signal(c), Self.crashes[signal] != nil, let crash = try crash(names, call) else { return State(command: c) }
        return State(command: c, signal: signal, crash: crash)
    }

    private func crash(_ names: (String, String, [Int]) -> [String]?, _ call: Call) throws -> Crash? {
        // Whoever waits is told that the VM was paused, and can wait once more after it. Other errors leave only the report out.
        func maybe<T>(_ get: () throws -> T) throws -> T? { do { return try get() } catch let e as ViyError where e.code == .vmPaused { throw e } catch { return nil } }
        // Without the number of the process a report could be about another run.
        guard var cursor, let kept: ExecResult = try maybe({ try call("vm.exec", JSONValue(encoding: ExecRequest(command: ["/bin/cat", process], timeout: 20)), 35).decode() }),
              let pid = Int32(kept.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let end = ContinuousClock.now + .seconds(Self.crashPatience)
        var told: String?
        while told == nil {
            guard let page: EventsPage = try maybe({ try call("vm.events", JSONValue(encoding: EventsRequest(since: cursor, limit: 1000, types: [.appCrashed])), 10).decode() }) else { return nil }
            told = page.events.first { $0.event.app?.pid == pid }?.event.details
            cursor = page.cursor
            guard told == nil, page.remaining == 0 else { continue }
            // An event is waited for a minute at most.
            let left = min(45, ContinuousClock.now.duration(to: end) / .seconds(1))
            guard left > 0, try maybe({ try call("vm.wait_for", JSONValue(encoding: WaitRequest(conditions: [WaitCondition(.event, event: .appCrashed)], timeout: left, since: cursor)), left + 30) }) != nil else { return nil }
        }
        guard let told else { return nil }
        let parts = told.components(separatedBy: "report: "), report = parts.count > 1 ? parts.last : nil
        var out = Crash(cause: parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "; ")), report: report, stack: [])
        if let report, let text: ExecResult = try maybe({ try call("vm.exec", JSONValue(encoding: ExecRequest(command: ["/bin/cat", report], timeout: 20)), 35).decode() }), text.status == 0, let s = CrashStack(text.output) {
            out.thread = s.thread; out.stack = s.lines(copy: place, original: product.path, names: names)
        }
        return out
    }
}
