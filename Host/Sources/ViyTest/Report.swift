import Foundation
import Testing
import ViyCore
import ViyProtocol

/// What a test leaves for whoever reads its result: files next to it, in Xcode and in the folder of `--attachments-path`.
struct Report: Sendable {
    let vm: VM
    /// A connection of its own: the one of the test may still wait for an answer.
    let runner: any Runner
    let record: Bool
    private let film: URL
    private let start = Marks()

    private final class Marks: @unchecked Sendable { var events, network: String?; var filming = false, silent = false }

    init(_ vm: VM, _ host: Host, record: Bool) {
        self.init(vm, runner: host.connection(vm.name, purpose: "report"), record: record)
    }
    init(_ vm: VM, runner: any Runner, record: Bool) {
        self.vm = vm; self.runner = runner; self.record = record
        film = FileManager.default.temporaryDirectory.appending(path: "\(vm.name)-\(UUID().uuidString.prefix(8)).mp4")
    }

    func begin() async {
        start.events = vm.since.events; start.network = vm.since.network
        guard record else { return }
        do { _ = try await runner.call("vm.record_start", RecordingRequest(path: film.path)); start.filming = true } catch { say("the recording did not start: \(error)") }
    }

    func end(failed: Bool, of test: Test) async {
        // All files of a run lie in one folder on CI.
        let whose = String(test.name.prefix { $0 != "(" })
        func add(_ name: String, _ data: Data) { Attachment.record(data, named: "\(whose)-\(name)", sourceLocation: test.sourceLocation) }
        // The film ends where the test ended, not after all that is read here.
        if start.filming {
            do {
                _ = try await runner.call("vm.record_stop", timeout: 60)
                add("film.mp4", try Data(contentsOf: film))
            } catch { say("the recording was not written: \(error)") }
            try? FileManager.default.removeItem(at: film)
        }
        guard failed else { return }
        for (name, read) in parts {
            // Each part alone: when elements can't be read, the picture is still worth a lot.
            do { if let data = try await read() { add(name, data) } } catch { add(name + ".error.txt", Data("\(error)\n".utf8)) }
        }
    }

    /// Nil when there is nothing to tell.
    private var parts: [(String, @Sendable () async throws -> Data?)] {
        var out: [(String, @Sendable () async throws -> Data?)] = [
            ("screen.png", { try await runner.call("vm.screenshot", JSONValue(encoding: ScreenshotRequest()), timeout: 20).data ?? Data() }),
            ("state.txt", {
                let s: VMStatus = try await runner.call("vm.state", ["all": true]).decode()
                start.silent = s.unavailable["windows"] != nil
                return text(lines(s))
            }),
            // The machine is gone after the test, and with it all that could tell why its guest tools fell silent.
            ("agent.txt", { start.silent ? try await agent() : nil }),
            ("elements.txt", {
                let l: ElementList = try await runner.call("vm.elements", ElementsRequest(scope: .screen, identified: true, limit: 5000, seconds: 10), timeout: 60).decode()
                return text(l.lines)
            }),
            ("events.txt", { try await text(events()) }),
        ]
        if vm.hasNetwork {
            out.append(("connections.txt", {
                let p: NetworkLogPage = try await runner.call("vm.net_log", NetworkLogRequest(since: start.network, limit: 500)).decode()
                return text(p.connections.map(\.line) + p.lookups.map(\.line))
            }))
        }
        return out
    }

    func lines(_ s: VMStatus) -> [String] {
        ["VM \(vm.name), made from \(vm.image), macOS \(vm.os)"] + (s.frozen.map { [FrozenPictures.told($0)] } ?? [])
            + ["in front: \(s.activeApp?.name ?? "-")", "applications: \(s.apps?.map(\.name).joined(separator: ", ") ?? "?")", "windows, front to back:"]
            + (s.windows?.filter { $0.onScreen != false }.map(\.line) ?? []) + s.unavailable.sorted { $0.key < $1.key }.map { "no \($0.key): \($0.value)" }
    }

    /// The other half of the guest tools runs as root and still answers.
    private func agent() async throws -> Data {
        let look = ExecRequest(shell: GuestStacks.script, timeout: 60, root: true)
        let r: ExecResult = try await runner.call(look.method, look, timeout: 80).decode()
        return Data((r.output + r.errors).utf8)
    }

    /// Only of this test, the latest 500.
    private func events() async throws -> [String] {
        var all: [VMEvent] = [], since = start.events
        for _ in 0..<50 {
            let p: EventsPage = try await runner.call("vm.events", EventsRequest(since: since, limit: 1000)).decode()
            all += p.events; since = p.cursor
            if p.remaining == 0 { break }
        }
        return all.suffix(500).map(\.line)
    }

    private func text(_ lines: [String]) -> Data { Data((lines.joined(separator: "\n") + "\n").utf8) }
}

extension VM {
    /// A picture of the screen, or of an element or window, in the report of the test.
    @discardableResult
    public func screenshot(_ name: String, of element: Element? = nil, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Data {
        try await located(sourceLocation) {
            var region: Rect?
            if let element { region = try await element.find(10).info.frame }
            guard let png = try await runner.call("vm.screenshot", JSONValue(encoding: ScreenshotRequest(region: region)), timeout: 30).data else { throw VMTestError(message: "No screenshot came.") }
            Attachment.record(png, named: name.hasSuffix(".png") ? name : name + ".png", sourceLocation: sourceLocation)
            return png
        }
    }
}
