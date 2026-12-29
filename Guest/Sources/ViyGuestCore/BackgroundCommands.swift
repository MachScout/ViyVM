import Foundation
import ViyProtocol

/// Commands that go on while nobody waits for them. They are known until the daemon ends, the ended ones only while they are among the last.
public final class BackgroundCommands: @unchecked Sendable {
    private final class Entry: @unchecked Sendable {
        let id: String, command: RunningCommand, began = ContinuousClock.now
        private let lock = NSLock()
        private var reason: Reason?
        enum Reason { case time, request }
        init(_ id: String, _ c: RunningCommand) { self.id = id; command = c }

        /// The output may come a moment after the end; a program left in the background may keep it open for good.
        var isOver: Bool {
            guard let end = command.ended else { return false }
            return command.isDrained || end.duration(to: .now) > .milliseconds(500)
        }
        func end(_ why: Reason) {
            if command.status == nil { lock.lock(); if reason == nil { reason = why }; lock.unlock() }
            command.end()
            command.drain(0.5)
        }
        func told(_ text: String?, _ tail: Int?) -> CommandState {
            // Asked before the output is read, or something could come in between.
            let over = isOver
            lock.lock(); let reason = reason; lock.unlock()
            let end = command.ended ?? .now
            let found = text.map { command.output.has($0) || command.errors.has($0) }
            var out = command.output.text, err = command.errors.text, cut = command.output.isCut || command.errors.isCut
            if let tail { cut = cut || out.count > tail || err.count > tail; out = String(out.suffix(tail)); err = String(err.suffix(tail)) }
            return CommandState(id: id, running: !over, seconds: ((began.duration(to: end) / .seconds(1)) * 10).rounded() / 10, status: over ? command.status : nil, output: out, errors: err, truncated: cut,
                                timedOut: over && reason == .time ? true : nil, stopped: over && reason == .request ? true : nil, found: found)
        }
    }

    private let lock = NSLock(), most: Int, kept: Int
    private var entries: [Entry] = [], last = 0
    /// Part of every id, so that one from before a restart of the daemon does not mean another command now.
    private let run = String((0..<4).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! })
    public init(running: Int = CommandLimits.running, ended: Int = CommandLimits.ended) { most = running; kept = ended }

    /// Without a time limit it runs until it ends or is ended.
    public func start(_ command: [String], timeout: Double?) throws -> CommandState {
        lock.lock(); defer { lock.unlock() }
        let running = entries.filter { $0.command.ended == nil }
        guard running.count < most else {
            throw ViyError(.badRequest, "\(running.count) commands run in the background already: \(running.map(\.id).joined(separator: ", ")).", hint: "End one of them with stop.")
        }
        // Those that ended first go first, however long ago they began.
        let ended = entries.compactMap { e in e.command.ended.map { (e, $0) } }.sorted { $0.1 < $1.1 }.dropLast(kept).map(\.0.id)
        entries.removeAll { ended.contains($0.id) }
        let c = try RunningCommand(command, keepEnd: true)
        last += 1
        let e = Entry("c\(last)-\(run)", c)
        entries.append(e)
        if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak e] in if let e, e.command.status == nil { e.end(.time) } } }
        return CommandState(id: e.id, running: true, seconds: 0)
    }

    /// Whether it waits for an answer of macOS. Its question may be old, so the log goes back further than for one that somebody waits for.
    public func waits(_ id: String) throws -> Bool {
        lock.lock(); let e = entries.first { $0.id == id }; lock.unlock()
        guard let e, e.command.status == nil else { return false }
        return try CommandRunner.waits(e.command, back: 600) { try CommandRunner.run($0, timeout: 6) }
    }

    public func look(_ r: CommandRequest) throws -> CommandState {
        lock.lock(); let e = entries.first { $0.id == r.id }, known = entries.map(\.id); lock.unlock()
        guard let e else {
            throw ViyError(.commandNotFound, "There is no command \(r.id) in the background." + (known.isEmpty ? "" : " There are: \(known.joined(separator: ", "))."), hint: "Only the last \(kept) that ended are kept, and none over a restart of the VM.")
        }
        if let t = r.text, t.isEmpty || t.count > RunningCommand.Output.maxText { throw ViyError(.badRequest, "The text to wait for must have 1 to \(RunningCommand.Output.maxText) characters.") }
        if r.stop == true { e.end(.request) }
        return e.told(r.text, r.tail)
    }
}
