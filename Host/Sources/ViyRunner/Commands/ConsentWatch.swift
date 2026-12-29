import Foundation
import ViyCore
import ViyProtocol

/// macOS holds the daemon responsible for commands and copies, and asks on the screen before they may read guarded folders. The command stands
/// still until somebody answers, and nobody who only waits for its output knows why. So the screen is looked at meanwhile.
@MainActor struct ConsentWatch {
    let source: any WaitSource
    var pace = 1.0

    /// As the question names them, in every language: the application around the daemon, and the daemon itself up to guest tools of 0.1.0.
    nonisolated static let names = ["ViyGuestTools", "viy-guest-daemon"]
    nonisolated static let hint = "Answer it, by hand or with a click on its button, and do this again: macOS remembers the answer. So that it does not ask about any folder: viy grant <vm> full_disk_access \(PermissionRequest.guestTools), or vm_permission."

    /// The work may end while `end` is asked. Its answer is waited for so long and no longer: whoever wants the result does not wait much more than
    /// the time of the command.
    var grace = 5.0
    private final class Seen { var question: String?, ended = false, asks = false }

    /// Does the work. When a question about the guest tools has stood on the screen for two looks, `end` is called: it ends the work if that
    /// is what waits for the answer, and tells whether it did. The question may be left from another command, so `end` is tried again only
    /// now and then. The answer has the question that was there at the end.
    func during<T: Sendable>(_ work: @escaping @MainActor () async throws -> T, end: @escaping @MainActor () async -> Bool) async -> (result: Result<T, any Error>, question: String?, ended: Bool) {
        let seen = Seen()
        let watch = Task { @MainActor in
            var read: [String: String] = [:], looks = 0
            while true {
                try? await Task.sleep(for: .seconds(pace))
                if Task.isCancelled { return }
                let now = await question(&read)
                if Task.isCancelled { return }
                looks = now != nil && now == seen.question ? looks + 1 : 0
                seen.question = now
                guard looks % 5 == 1 else { continue }
                seen.asks = true; seen.ended = await end(); seen.asks = false
                if seen.ended { return }
            }
        }
        let result: Result<T, any Error>
        do { result = .success(try await work()) } catch { result = .failure(error) }
        watch.cancel()
        let until = ContinuousClock.now + .seconds(grace)
        while seen.asks, .now < until { try? await Task.sleep(for: .milliseconds(20)) }
        return (result, seen.question, seen.ended)
    }

    /// The question about the guest tools that is on the screen now; all of them, one after another, when there are more.
    func question() async -> String? { var read: [String: String] = [:]; return await question(&read) }

    /// `read` keeps what was recognized in a window, which takes time and does not change.
    private func question(_ read: inout [String: String]) async -> String? {
        let status = await source.status(brief: false)
        let windows = status.windows?.filter { $0.app.isCalled(SettingsRun.notes) && $0.onScreen != false } ?? []
        guard !windows.isEmpty else { return nil }
        if status.accessibility == true, let list = try? await source.elements(ElementsRequest(app: SettingsRun.notes, limit: 500, seconds: 3)) {
            let texts = list.all.compactMap(SettingsRun.says).filter(Self.isAboutTools)
            if !texts.isEmpty { return texts.joined(separator: " ") }
            if list.truncated.isEmpty, list.unresponsive.isEmpty { return nil }
        }
        for w in windows {
            if read[w.id] == nil, let found = try? await source.texts(in: w.frame), !found.isEmpty { read[w.id] = found.map(\.text).joined(separator: " ") }
        }
        let texts = windows.compactMap { read[$0.id] }.filter(Self.isAboutTools)
        return texts.isEmpty ? nil : texts.joined(separator: " ")
    }

    /// Text recognition may see another dash, or a space at the end of a line.
    nonisolated static func isAboutTools(_ text: String) -> Bool {
        func letters(_ s: String) -> String { String(s.lowercased().filter(\.isLetter)) }
        return names.contains { letters(text).contains(letters($0)) }
    }
}

extension CommandMethods {
    /// Runs a command to its end, or to a question of macOS that it waits for.
    @MainActor static func run(_ method: String, _ params: JSONValue, _ timeout: Double, _ host: VMHost) async throws -> JSONValue {
        guard method == "exec.run" else {
            let answer = try await host.guest.call(.root, method, params, timeout: timeout)
            guard method == "exec.look", let s = try? answer.decode() as CommandState, s.running, let q = await ConsentWatch(source: host).question() else { return answer }
            let waits = try? await host.guest.call(.root, "exec.waits", JSONValue(encoding: CommandRequest(id: s.id)), timeout: 8)
            return try JSONValue(encoding: told(s, q, waits: waits?.bool == true))
        }
        var r: ExecRequest = try params.decode()
        let key = UUID().uuidString
        r.key = key
        let sent = try JSONValue(encoding: r)
        let (result, question, ended) = await ConsentWatch(source: host).during({ try await host.guest.call(.root, method, sent, timeout: timeout) }, end: { await end(key, host) })
        return try told(result.get(), question, ended, knows: knows(host))
    }

    /// Whether the guest tools can tell which command waits for macOS. Those of 0.1.0 can't.
    @MainActor private static func knows(_ host: VMHost) -> Bool { host.guest.parts[.root]?.hello.capabilities.contains(.sharedAccess) == true }

    /// Not every question can be told from the log, such as that about controlling another application.
    static func maybe(_ question: String) -> String { "macOS asks on the screen of the VM: \(question) It is not known whether this command waits for that. " + ConsentWatch.hint }

    static func told(_ state: CommandState, _ question: String, waits: Bool) -> CommandState {
        var s = state
        if waits { s.asked = question; s.hint = ConsentWatch.hint } else { s.hint = maybe(question) }
        return s
    }

    /// False when it does not wait for macOS. Older guest tools don't know this, and there the command ends by its time limit.
    @MainActor static func end(_ key: String, _ host: VMHost) async -> Bool {
        (try? await host.guest.call(.root, "exec.end_waiting", JSONValue(encoding: CommandRequest(id: key)), timeout: 20))?.bool == true
    }

    static let refusedHint = "macOS may have refused this because the guest tools have no access to it. To let commands read and change everything: viy grant <vm> full_disk_access \(PermissionRequest.guestTools), or vm_permission."

    /// What programs of macOS 13 to 27 write when it refused them guarded data without a question.
    static func isRefused(_ r: ExecResult) -> Bool {
        let text = r.errors + "\n" + r.output.prefix(10_000)
        // systemsetup ends with 0 all the same.
        return text.contains("requires Full Disk Access") || r.status != 0 && ["Operation not permitted", "authorization denied", "Could not write domain"].contains(where: r.errors.contains)
    }

    /// As if its time was over, because that is how older clients know that it did not end by itself.
    /// Guest tools that don't know what a command waits for get the question that is there: with them it is the likely one.
    static func told(_ answer: JSONValue, _ question: String?, _ ended: Bool, knows: Bool) throws -> JSONValue {
        var r: ExecResult = try answer.decode()
        if let question, !ended, r.timedOut, knows {
            r.hint = maybe(question)
            return try JSONValue(encoding: r)
        }
        guard let question, ended || r.timedOut else {
            guard isRefused(r) else { return answer }
            r.hint = refusedHint
            return try JSONValue(encoding: r)
        }
        r.timedOut = true; r.asked = question; r.hint = ConsentWatch.hint
        return try JSONValue(encoding: r)
    }
}
