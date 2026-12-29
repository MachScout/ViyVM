import Foundation
import ViyProtocol

/// Runs a program to its end or to its time limit, and keeps the first part of what it writes.
public enum CommandRunner {
    public static let maxOutput = 1 << 20

    /// A line for zsh in the home folder. As in other shells, `log` is the program and not a builtin of zsh, and a pattern that fits
    /// nothing stays as it is, so that an address may have a question mark.
    public static func shell(_ line: String) -> [String] { ["/bin/zsh", "-lc", "cd; disable log 2>/dev/null; setopt no_nomatch; " + line] }

    /// With a `key` the command can be ended early by `endWaiting`.
    public static func run(_ command: [String], timeout: Double, key: String? = nil) throws -> ExecResult {
        let c = try RunningCommand(command)
        if let key { keys.set(key, c) }
        defer { if let key { keys.set(key, nil) } }
        let timedOut = !c.wait(timeout)
        if timedOut { c.end() }
        // A program left in the background may keep the pipe open; what it wrote so far is enough.
        c.drain(0.5)
        return ExecResult(status: c.status ?? 128 + SIGKILL, output: c.output.text, errors: c.errors.text, truncated: c.output.isCut || c.errors.isCut, timedOut: timedOut)
    }

    /// Ends the command that `run` waits for if it waits for an answer of macOS, and `run` then answers with what there is. False, and nothing
    /// is done, when it does not, or when there is none any more.
    public static func endWaiting(_ key: String) throws -> Bool {
        guard let c = keys.get(key), try waits(c, back: 60, { try run($0, timeout: 12) }), keys.get(key) === c else { return false }
        c.end()
        return true
    }

    /// Whether a command waits for an answer of macOS; `log` runs the command that reads the log, which goes back `back` seconds at most.
    /// A log that can't be read to its end proves nothing: the answer may be in the part that is missing.
    static func waits(_ c: RunningCommand, back: Int, _ log: ([String]) throws -> ExecResult) throws -> Bool {
        // Twice, because the log may end in the middle of a request that gets its answer at once. Silence may also mean that macOS let the
        // process in without a word, so it has to stand still as well.
        var turns: [Int32: Int32] = [:]
        for n in 1...2 {
            // The first use after a start of the system took 6 s.
            let read = try log(ConsentLog.arguments(last: min(back, c.logSeconds)))
            guard read.status == 0, !read.timedOut, !read.truncated else { return false }
            let w = ConsentLog.waiting(read.output, c.pids)
            guard !w.asked.isEmpty || w.silent.contains(where: { n == 1 || turns[$0] != nil && turns[$0] == ProcessMark.turns($0) }) else { return false }
            turns = Dictionary(uniqueKeysWithValues: w.silent.compactMap { p in ProcessMark.turns(p).map { (p, $0) } })
        }
        return true
    }

    private final class Keys: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String: RunningCommand] = [:]
        func set(_ k: String, _ c: RunningCommand?) { lock.lock(); all[k] = c; lock.unlock() }
        func get(_ k: String) -> RunningCommand? { lock.lock(); defer { lock.unlock() }; return all[k] }
    }
    private static let keys = Keys()
}

/// One process, and not another that got its number later.
struct ProcessMark: Hashable {
    let pid: Int32, parent: Int32, group: Int32
    private let seconds, micros: UInt64

    /// Nil when there is none, or only what is left of one that has ended.
    init?(_ pid: Int32) {
        var i = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, size) == size, i.pbi_status != UInt32(SZOMB) else { return nil }
        self.pid = pid; parent = Int32(i.pbi_ppid); group = Int32(i.pbi_pgid); seconds = i.pbi_start_tvsec; micros = i.pbi_start_tvusec
    }
    /// The parent and the group may change; when it began does not.
    static func == (a: Self, b: Self) -> Bool { a.pid == b.pid && a.seconds == b.seconds && a.micros == b.micros }
    func hash(into h: inout Hasher) { h.combine(pid); h.combine(seconds); h.combine(micros) }
    /// As it is now.
    var now: ProcessMark? { ProcessMark(pid).flatMap { $0 == self ? $0 : nil } }
    func send(_ signal: Int32) { if now != nil { kill(pid, signal) } }

    static func members(of group: Int32) -> [ProcessMark] {
        numbers { proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), $0, $1) }.compactMap(Self.init).filter { $0.group == group }
    }
    var children: [ProcessMark] { Self.numbers { proc_listchildpids(pid, $0, $1) }.compactMap(Self.init).filter { $0.parent == pid } }
    /// How often a process got a processor so far; nil when there is none.
    static func turns(_ pid: Int32) -> Int32? {
        var i = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &i, size) == size ? i.pti_csw : nil
    }
    private static func numbers(_ list: (UnsafeMutablePointer<Int32>, Int32) -> Int32) -> [Int32] {
        var all = [Int32](repeating: 0, count: 1024)
        // The number of bytes or of processes, by the call; the rest is 0.
        _ = list(&all, Int32(all.count * MemoryLayout<Int32>.size))
        return all.filter { $0 > 0 }
    }
}

/// The processes of one command. They run below launchctl and sudo, and may have started others. Those whose parent has ended are no
/// longer below it, but still in its process group. When all of them have ended, the number of the group is free for strangers, so it
/// counts only while one that is known for sure is in it.
final class Family: @unchecked Sendable {
    private let lock = NSLock(), number: Int32
    private var known: Set<ProcessMark>

    init(known: Set<ProcessMark>, group: Int32) { self.known = known; number = group }

    /// For the moment when the first of them has just ended: nobody else can have its number yet.
    func ended() { lock.lock(); known.formUnion(ProcessMark.members(of: number)); lock.unlock() }

    /// Those that run now, children before their parents.
    var running: [ProcessMark] {
        lock.lock(); defer { lock.unlock() }
        var sure = known.compactMap(\.now)
        if sure.contains(where: { $0.group == number }) { sure += ProcessMark.members(of: number) }
        var seen: Set<ProcessMark> = [], all: [ProcessMark] = []
        func add(_ p: ProcessMark) {
            guard seen.insert(p).inserted else { return }
            p.children.forEach(add)
            all.append(p)
        }
        sure.forEach(add)
        known = seen
        return all
    }
}

/// A program that was started, with what it has written so far.
public final class RunningCommand: @unchecked Sendable {
    /// Filled when it ends, not when somebody looks.
    private final class End: @unchecked Sendable {
        private let lock = NSLock(), group = DispatchGroup()
        private var at: ContinuousClock.Instant?, family: Family?
        init() { group.enter() }
        func began(_ f: Family) { lock.lock(); defer { lock.unlock() }; family = f; if at != nil { f.ended() } }
        func ended() { lock.lock(); at = .now; family?.ended(); lock.unlock(); group.leave() }
        func wait(_ seconds: Double) -> Bool { group.wait(timeout: .now() + seconds) == .success }
        var time: ContinuousClock.Instant? { guard wait(0) else { return nil }; lock.lock(); defer { lock.unlock() }; return at }
    }
    private let process = Process(), ending = End(), family: Family, began = ContinuousClock.now
    let output, errors: Output

    /// With `keepEnd` long output loses its middle, otherwise its end.
    public init(_ command: [String], keepEnd: Bool = false) throws {
        let out = Pipe(), err = Pipe()
        process.executableURL = URL(fileURLWithPath: command[0]); process.arguments = Array(command.dropFirst())
        process.standardInput = FileHandle.nullDevice; process.standardOutput = out; process.standardError = err
        process.terminationHandler = { [ending] _ in ending.ended() }
        try process.run()
        // It has a process group of its own, with its number.
        let pid = process.processIdentifier
        family = Family(known: Set([ProcessMark(pid)].compactMap { $0 }), group: pid)
        ending.began(family)
        output = Output(out.fileHandleForReading, keepEnd: keepEnd); errors = Output(err.fileHandleForReading, keepEnd: keepEnd)
    }

    /// False when it still runs after so many seconds.
    public func wait(_ seconds: Double) -> Bool { ending.wait(seconds) }
    /// Exit code, or 128 and the number of the signal; nil while it runs.
    public var status: Int32? { wait(0) ? (process.terminationReason == .exit ? 0 : 128) + process.terminationStatus : nil }
    /// When it ended; nil while it runs.
    var ended: ContinuousClock.Instant? { ending.time }
    /// Lets the rest of the output come, for at most so long.
    func drain(_ seconds: Double) { let end = DispatchTime.now() + seconds; output.wait(until: end); errors.wait(until: end) }
    /// Everything it wrote is here.
    var isDrained: Bool { output.wait(until: .now()) && errors.wait(until: .now()) }

    /// How far back in the log a question of it may be.
    var logSeconds: Int { 2 + Int((.now - began).components.seconds) }
    /// Its processes that run now.
    var pids: Set<Int32> { Set(family.running.map(\.pid)) }

    /// Ends it and what it has started, politely at first.
    public func end() {
        family.running.forEach { $0.send(SIGTERM) }
        // Not by the clock of the VM, which may be set back at any moment.
        let limit = ContinuousClock.now + .seconds(2)
        while .now < limit, !family.running.isEmpty { usleep(50_000) }
        family.running.forEach { $0.send(SIGKILL) }
        _ = wait(5)
    }

    /// Reads a pipe to its end, keeping no more than `CommandRunner.maxOutput`.
    final class Output: @unchecked Sendable {
        private let lock = NSLock(), over = DispatchGroup(), room: Int, endRoom: Int
        private var head = Data(), tail = Data(), dropped = 0
        /// Texts that were asked for, and whether they came. The last bytes are kept for one that comes in two parts.
        private var texts: [String: Bool] = [:], last = Data()
        static let maxText = 1000

        init(_ h: FileHandle, keepEnd: Bool) {
            endRoom = keepEnd ? CommandRunner.maxOutput / 2 : 0; room = CommandRunner.maxOutput - endRoom
            over.enter()
            Thread.detachNewThread { [self] in
                // Not read(upToCount:): that waits for all of the bytes, so a program that lives on would hide what it wrote.
                while case let part = h.availableData, !part.isEmpty { add(part) }
                over.leave()
            }
        }

        private func add(_ part: Data) {
            lock.lock(); defer { lock.unlock() }
            let first = part.prefix(max(0, room - head.count)), rest = part.dropFirst(first.count)
            head += first
            if endRoom == 0 { dropped += rest.count } else {
                tail += rest
                // Not at every part, or a long output would be moved all the time.
                if tail.count > endRoom + 1 << 16 { dropped += tail.count - endRoom; tail = Data(tail.suffix(endRoom)) }
            }
            let near = last + part
            for (t, came) in texts where !came { if Self.has(near, t) { texts[t] = true } }
            last = Data(near.suffix(Self.maxText * 4))
        }

        @discardableResult func wait(until t: DispatchTime) -> Bool { over.wait(timeout: t) == .success }
        var isCut: Bool { lock.lock(); defer { lock.unlock() }; return dropped > 0 }
        var text: String {
            lock.lock(); defer { lock.unlock() }
            guard endRoom > 0, dropped > 0 else { return String(decoding: head + tail, as: UTF8.self) }
            return String(decoding: head, as: UTF8.self) + "\n… \(dropped) bytes left out …\n" + String(decoding: tail, as: UTF8.self)
        }

        /// Whether the text has been in the output. From the first question on nothing is missed, however much comes.
        func has(_ text: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if let known = texts[text] { return known }
            let came = dropped > 0 ? Self.has(head, text) || Self.has(tail, text) : Self.has(head + tail, text)
            texts[text] = came
            return came
        }
        private static func has(_ d: Data, _ text: String) -> Bool { String(decoding: d, as: UTF8.self).range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}
