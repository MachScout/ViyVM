import Foundation
import Logging
import MCP
import ViyCore
import ViyProtocol

/// `viy mcp`: serves the tools on standard input and output.
public enum MCPServer {
    public static func run(home: Home, executable: URL) async throws {
        let journal = Journal(JournalHead(.agent, viy: viyVersion, client: HomeAccess.client), home: home), access = HomeAccess(home, executable: executable, desk: HomeDesk(home, client: HomeAccess.client, record: { journal.add($0) }))
        let calls = ToolCalls(access, client: HomeAccess.client, journal: journal)
        let server = Server(name: "viy", version: viyVersion, instructions: ToolList.instructions + (Mac.all().isEmpty ? "" : "\n" + FarAccess.hint), capabilities: .init(tools: .init(listChanged: false)), admissionCheck: { context in
            // Nobody is refused: only the name of the program is wanted here.
            if let who = context.clientInfo { journal.set(program: "\(who.name) \(who.version)") }
        })
        for tool in ToolList.all {
            await server.addTool(tool) { arguments, _ in
                // A thread for every call: they block, some of them for minutes.
                await withCheckedContinuation { c in Thread.detachNewThread { c.resume(returning: calls.run(tool.name, arguments)) } }
            }
        }
        try await server.start(transport: PatientTransport(StdioTransport()))
        try await server.waitUntilFinished()
        journal.flush()
    }
}

/// The SDK drops requests that are still running when the input ends. This holds the end back until they are answered,
/// so that `printf … | viy mcp` works too.
actor PatientTransport: Transport {
    private let inner: any Transport
    nonisolated let logger: Logger
    private let patience: Duration
    private var open: Set<String> = []

    init(_ inner: any Transport, patience: Duration = .seconds(90)) { self.inner = inner; logger = inner.logger; self.patience = patience }

    func connect() async throws { try await inner.connect() }
    func disconnect() async { await inner.disconnect() }

    func send(_ data: Data, options: TransportSendOptions) async throws {
        // Whether it arrived or not, nobody waits for it any more.
        defer { for m in Self.messages(data) where m["method"] == nil { if let id = Self.key(m["id"]) { open.remove(id) } } }
        try await inner.send(data, options: options)
    }

    func receive() async -> AsyncThrowingStream<Data, any Error> {
        let source = await inner.receive()
        return AsyncThrowingStream { c in
            let task = Task {
                do {
                    for try await data in source { self.note(data); c.yield(data) }
                    let end = ContinuousClock.now + self.patience
                    while !self.open.isEmpty, .now < end { try await Task.sleep(for: .milliseconds(20)) }
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    private func note(_ data: Data) {
        for m in Self.messages(data) {
            guard let method = m["method"] as? String else { continue }
            if let id = Self.key(m["id"]) { open.insert(id) }
            // A cancelled request gets no answer.
            if method == "notifications/cancelled", let id = Self.key((m["params"] as? [String: Any])?["requestId"]) { open.remove(id) }
        }
    }

    private static func messages(_ data: Data) -> [[String: Any]] {
        let any = try? JSONSerialization.jsonObject(with: data)
        return any as? [[String: Any]] ?? (any as? [String: Any]).map { [$0] } ?? []
    }
    private static func key(_ id: Any?) -> String? {
        switch id {
        case let s as String: "s" + s
        case let n as NSNumber: "n\(n)"
        default: nil
        }
    }
}
