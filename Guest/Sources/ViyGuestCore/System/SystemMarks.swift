import Foundation
import ViyProtocol

/// Answers the host: makes marks, compares with them, and gives long answers in parts.
public final class SystemMarks: @unchecked Sendable {
    private let store: MarkStore, take: @Sendable (String) -> SystemSnapshot
    /// One at a time: two at once would only make each other slow.
    private let work = NSLock()
    /// The rest of the last long answer.
    private var left: (id: String, answer: SystemChanges)?
    /// Changes in one answer: with long paths they stay far below what a frame can hold.
    private let most: Int

    init(store: MarkStore, most: Int = 10_000, take: @escaping @Sendable (String) -> SystemSnapshot) { self.store = store; self.most = most; self.take = take }

    /// `run` runs a program as root.
    public convenience init(run: @escaping @Sendable ([String], Double) throws -> ExecResult) {
        self.init(store: MarkStore()) { name in
            let s = ConsoleSession.current()
            return .take(name, SystemSource(run: run, session: s.map { ($0.user, $0.uid) }), homes: SystemSnapshot.homes())
        }
    }

    public func mark(_ r: SystemMarkRequest) throws -> SystemMarkAnswer {
        let name = r.name ?? SystemMarkRequest.usual
        try MarkStore.check(name)
        work.lock(); defer { work.unlock() }
        let s = take(name), dropped = try store.save(s)
        return SystemMarkAnswer(mark: s.rest.info, unknown: s.files.unknown(with: s.files) + s.rest.unknown.sorted { $0.key < $1.key }.map { SystemUnknown(SystemArea(rawValue: $0.key), $0.value) }, dropped: dropped)
    }

    public func marks() -> SystemMarkList { SystemMarkList(marks: store.list()) }

    public func changes(_ r: SystemChangesRequest) throws -> SystemChanges {
        work.lock(); defer { work.unlock() }
        if let next = r.next {
            let c = next.split(separator: "-").map(String.init)
            guard c.count == 2, let l = left, l.id == c[0], let from = Int(c[1]), from > 0, from < l.answer.changes.count else { throw ViyError(.badRequest, "The rest of this answer is not there any more.", hint: "Ask again from the beginning.") }
            return part(from)
        }
        if let i = r.inside, !i.hasPrefix("/") { throw ViyError(.badRequest, "Give the whole path of the folder in the VM, not \"\(i)\".") }
        left = nil
        let old = try store.open(r.mark ?? SystemMarkRequest.usual)
        var a = try old.changes(to: take(old.rest.name))
        if var i = r.inside {
            while i.count > 1, i.hasSuffix("/") { i.removeLast() }
            // As macOS calls them by itself.
            for short in ["/etc", "/var", "/tmp"] where i == short || i.hasPrefix(short + "/") { i = "/private" + i }
            a.changes = a.changes.filter { $0.area == .files && ($0.id == i || $0.id.hasPrefix(i == "/" ? "/" : i + "/")) }
            a.unknown = a.unknown.filter { $0.area == .files }
        }
        a.total = a.changes.count
        if r.all != true, r.inside == nil { a.changes = SystemChange.folded(a.changes) }
        guard a.changes.count > most else { return a }
        left = (String(UInt32.random(in: .min ... .max), radix: 36), a)
        return part(0)
    }

    private func part(_ from: Int) -> SystemChanges {
        var a = left!.answer
        let end = min(from + most, a.changes.count), all = a.changes.count
        a.changes = Array(a.changes[from..<end])
        if end < all { a.next = "\(left!.id)-\(end)" } else { left = nil }
        return a
    }
}
