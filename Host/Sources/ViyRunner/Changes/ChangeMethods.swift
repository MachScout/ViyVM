import Foundation
import ViyProtocol

/// The last look of each observer.
@MainActor final class Observers {
    private var looks: [String: (look: Look, used: UInt64)] = [:]
    private var time: UInt64 = 0
    private static let most = 16

    subscript(_ name: String) -> Look? { looks[name]?.look }
    func set(_ look: Look, for name: String) {
        time += 1; looks[name] = (look, time)
        if looks.count > Self.most, let oldest = looks.min(by: { $0.value.used < $1.value.used })?.key { looks[oldest] = nil }
    }
}

/// Answers `vm.changes`.
@MainActor enum ChangeMethods {
    /// Nothing moved between two looks this far apart: the change is over.
    static let quiet = 0.15
    /// Something that never stops, such as a progress bar, is not waited for longer.
    static let longest = 2.0

    static func changes(_ r: ChangesRequest, client: String, _ host: VMHost) async throws -> ScreenChanges {
        let wait = r.wait ?? 0, name = r.observer ?? client
        guard (0...60).contains(wait) else { throw ViyError(.badRequest, "wait must be 0 to 60 seconds.") }
        let old = host.observers[name]
        if r.start == true, let old { return ScreenChanges(first: false, accessibility: old.accessibility) }
        let began = ContinuousClock.now
        func passed() -> Double { began.duration(to: .now) / .seconds(1) }

        var now = try await host.look(), out = now.changes(from: old)
        if old != nil {
            while out.isEmpty, passed() < wait {
                try await Task.sleep(for: .milliseconds(60))
                now = try await host.look(); out = now.changes(from: old)
            }
            if !out.isEmpty, wait > 0 {
                let first = passed()
                while passed() - first < longest {
                    try await Task.sleep(for: .seconds(quiet))
                    let next = try await host.look(), still = next == now
                    now = next
                    if still { break }
                }
                out = now.changes(from: old)
                out.seconds = (first * 100).rounded() / 100
            }
        }
        host.observers.set(now.remembering(old), for: name)
        return out
    }
}

extension VMHost {
    func look() async throws -> Look {
        let list: WindowList = try await guest.call(.session, "windows.list", timeout: 5).decode()
        guard list.accessibility else { return Look(list, nil) }
        return Look(list, try await elements(ElementsRequest(seconds: 5)))
    }
}
