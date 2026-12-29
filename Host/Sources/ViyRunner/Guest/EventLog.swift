import Foundation
import ViyProtocol

/// The last events of a VM. Clients read on from a cursor and learn when something is missing.
@MainActor final class EventLog {
    private let capacity: Int
    /// Tells the cursors of this run from those of earlier ones.
    private let run: String
    private var events: [VMEvent] = []
    private var last: UInt64 = 0
    var onAppend: (VMEvent) -> Void = { _ in }

    init(capacity: Int = 10_000, run: String = String(UInt64(Date().timeIntervalSince1970 * 1000), radix: 36)) { self.capacity = capacity; self.run = run }

    func append(_ event: GuestEvent, at time: Date = Date()) {
        last += 1
        let e = VMEvent(seq: last, ts: time, event: event)
        events.append(e)
        // Dropped in blocks, so that a full log does not shift on every event.
        if events.count > capacity + capacity / 10 { events.removeFirst(events.count - capacity) }
        onAppend(e)
    }

    var cursor: String { "\(run)-\(last)" }

    func page(_ request: EventsRequest) throws -> EventsPage {
        let limit = request.limit ?? 100
        guard (1...1000).contains(limit) else { throw ViyError(.badRequest, "limit must be 1 to 1000.") }
        let types = request.types.map(Set.init)
        func wanted(_ e: VMEvent) -> Bool { types?.contains(e.event.type) ?? true }

        guard let since = request.since else {
            return EventsPage(events: events.filter(wanted).suffix(limit), cursor: cursor, remaining: 0)
        }
        let parts = since.split(separator: "-")
        guard parts.count == 2, let after = UInt64(parts[1]) else { throw ViyError(.badRequest, "Bad cursor \"\(since)\".") }
        let oldest = events.first?.seq ?? last + 1
        let lost = parts[0] != run || after > last || after + 1 < oldest
        let rest = events.filter { (lost || $0.seq > after) && wanted($0) }
        var out = Array(rest.prefix(limit))
        let end = rest.count > limit ? out.last!.seq : last
        if lost {
            // Seen even through a filter: without it the client would trust a state that is out of date.
            out.insert(VMEvent(seq: oldest - 1, ts: out.first?.ts ?? Date(), event: GuestEvent(.eventsGap, source: .host, details: "cursor is too old")), at: 0)
        }
        return EventsPage(events: out, cursor: "\(run)-\(end)", remaining: max(0, rest.count - limit))
    }
}
