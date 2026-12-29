import Foundation
import ViyProtocol

/// `swift` or `python3` with everything it starts. It ends with this program, however that ends.
///
/// Seen with Swift 6.4: `swift test` takes the process with the tests along only after SIGINT; after SIGTERM and SIGKILL that one goes on.
/// So a shell holds the other end of a pipe and sends SIGINT when the pipe closes: by `stop`, or because `viy` was killed. The VM is not a
/// child to be killed: its runner notices that the process with the tests is gone, and switches the VM off. When `viy` is gone too, the shell
/// is the one who deletes it: then its parent is launchd. `ps` tells that; `kill -0` would also find a `viy` that nobody has waited for yet.
final class TestProcess: Sendable {
    private static let script = """
    viy=$1; shift
    exec 3<&0 </dev/null
    "$@" 3<&- & p=$!
    { read -r _ <&3; kill -INT $p; sleep 5; pkill -KILL -P $p; kill -KILL $p; } >/dev/null 2>&1 & w=$!
    wait $p; c=$?
    kill $w
    [ -x "$viy" ] && [ $(/bin/ps -o ppid= -p $$) -eq 1 ] && "$viy" test-machine clean
    exit $c
    """
    private let process: Locked<Process>, line: Locked<FileHandle?>, over = DispatchSemaphore(value: 0)

    /// What it writes is added to `log`.
    init(_ words: [String], environment: [String: String], log: URL, in folder: URL? = nil) throws {
        let p = Process(), pipe = Pipe()
        if let folder { p.currentDirectoryURL = folder }
        p.executableURL = URL(filePath: "/bin/sh"); p.arguments = ["-c", Self.script, "sh", Programs.viy.path] + words
        p.environment = environment; p.standardInput = pipe
        let fd = open(log.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw ViyError(.internalError, "Can't write \(log.path): \(String(cString: strerror(errno))).") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        p.standardOutput = file; p.standardError = file
        // The write end must not be in any other program that starts meanwhile, or closing it here would end nothing.
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        let over = over
        p.terminationHandler = { _ in over.signal() }
        process = Locked(p); line = Locked(pipe.fileHandleForWriting)
        do { try p.run() } catch { throw ViyError(.internalError, "Can't start \(words.first ?? "swift"): \(error.localizedDescription)") }
    }

    /// Asks it to end, and after five seconds makes it.
    func stop() { line.with { try? $0?.close(); $0 = nil } }

    /// Code of the program, or 128 and the signal that ended it.
    func wait() -> Int32 { over.wait(); defer { stop() }; return process.with { $0.terminationReason == .uncaughtSignal ? 128 + $0.terminationStatus : $0.terminationStatus } }
}

/// Lets others end a test run: Ctrl-C, for example.
public final class TestStop: Sendable {
    private let state = Locked((stopped: false, running: [ObjectIdentifier: TestProcess]()))
    public init() {}
    public var isStopped: Bool { state.with { $0.stopped } }
    public func stop() { state.with { s in s.stopped = true; return Array(s.running.values) }.forEach { $0.stop() } }

    /// Runs a program to its end; nil when nothing may start any more.
    func run(_ words: [String], environment: [String: String], log: URL, in folder: URL? = nil) throws -> Int32? {
        guard !isStopped else { return nil }
        let p = try TestProcess(words, environment: environment, log: log, in: folder)
        // Stopped while it started.
        if state.with({ s in s.running[ObjectIdentifier(p)] = p; return s.stopped }) { p.stop() }
        defer { state.with { _ = $0.running.removeValue(forKey: ObjectIdentifier(p)) } }
        return p.wait()
    }
}

/// Reads the lines that somebody else adds to a file, as they come.
final class LineTail: Sendable {
    private struct State { var file: FileHandle, rest = Data() }
    private let state: Locked<State>, source: any DispatchSourceFileSystemObject, take: @Sendable (Data) -> Void

    /// Begins at the end of what is there; the file has to exist. `take` is called on `queue`.
    init(_ url: URL, _ queue: DispatchQueue, _ take: @escaping @Sendable (Data) -> Void) throws {
        let f = try FileHandle(forReadingFrom: url)
        try f.seekToEnd()
        state = Locked(State(file: f)); self.take = take
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: f.fileDescriptor, eventMask: [.write, .extend], queue: queue)
        let read = Self.reader(state, take)
        source.setEventHandler(handler: read)
        source.activate()
    }

    private static func reader(_ state: Locked<State>, _ take: @escaping @Sendable (Data) -> Void) -> @Sendable () -> Void {
        {
            let lines = state.with { s -> [Data] in
                s.rest += (try? s.file.readToEnd()) ?? Data()
                guard let end = s.rest.lastIndex(of: 10) else { return [] }
                defer { s.rest = Data(s.rest[s.rest.index(after: end)...]) }
                return s.rest[..<end].split(separator: 10).map { Data($0) }
            }
            lines.forEach(take)
        }
    }

    /// Reads what is left; a last line without an end is given too. Call it on the queue.
    func finish() {
        source.cancel()
        Self.reader(state, take)()
        let rest = state.with { s in defer { s.rest = Data() }; return s.rest }
        if !rest.isEmpty { take(rest) }
    }
}

extension Home {
    /// Switches off and deletes a VM of tests.
    public func removeTestVM(_ name: String) throws {
        let folder = try bundleURL(.vms, name)
        // It switches itself off when its tests are gone, so it may end while it is asked to. After Ctrl-C it may only just begin, and not listen yet.
        for n in 1...20 where VMLock.isHeld(folder) {
            do { try stop(name, force: true, client: "test-\(getpid())") } catch { if VMLock.isHeld(folder) { if n == 20 { throw error }; usleep(500_000) } }
        }
        try deleteVM(name)
    }

    /// Deletes VMs whose tests are gone, for example killed. Only those with the mark; the name says nothing.
    public func sweepTestVMs(_ say: (String) -> Void) {
        for name in names(.vms) {
            guard let vm = try? open(.vms, name), let owner = vm.meta.testOwner, !owner.isAlive else { continue }
            do { try removeTestVM(name); say("removed \(name), whose tests are gone") } catch { say("could not remove \(name): \(error)") }
        }
    }
}
