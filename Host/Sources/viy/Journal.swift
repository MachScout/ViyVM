import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct JournalCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "journal", abstract: "Show what was done in VMs, and by whom.",
        discussion: """
        Without a name it lists the journals, the newest first: one for each run of a VM, one for each agent. With the name of a VM or an \
        agent it shows the last one. Journals stay when a VM is deleted: 30 days, 200 MB in all. They have no values of accounts, but \
        everything else that was typed or run.
        """)
    @Argument(help: "A VM, an agent such as mcp-4711, or the path of a journal.") var name: String?
    @Option(help: "Only what this client did; the beginning is enough: mcp, cli, test, person.") var client: String?
    @Flag(help: "All journals of this name, not only the last one.") var all = false
    @Flag(help: "Go on and show what comes, until Ctrl-C.") var follow = false
    @OptionGroup var common: Common

    func run() throws {
        guard let name else { return try list() }
        let isPath = name.contains("/")
        let found = isPath ? [try JournalFile(URL(fileURLWithPath: name))] : common.home.journals(of: name)
        guard let last = found.first else { throw ViyError(.badRequest, "There is no journal of \"\(name)\".", hint: "Run: viy journal") }
        var read: UInt64 = 0
        for f in (all ? found.reversed() : [last]) {
            common.json ? line(f.head) : print(head(f))
            read = 0
            try f.entries(after: &read).forEach(show)
        }
        while follow {
            usleep(300_000)
            try last.entries(after: &read).forEach(show)
        }
    }

    private func show(_ e: JournalEntry) {
        if let client, !e.client.hasPrefix(client) { return }
        common.json ? line(e) : print(e.line())
    }

    /// As in the file: one object in a line, the head first.
    private func line(_ value: some Encodable) {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: (try? e.encode(value)) ?? Data(), as: UTF8.self))
    }

    private func head(_ f: JournalFile) -> String { f.head.line() + "  " + f.url.path }

    private func list() throws {
        let all = common.home.journals()
        if common.json { return Output.json(all.map(\.head)) }
        if all.isEmpty { return print("No journals in \(common.home.journalFolder.path)") }
        all.prefix(50).forEach { print(head($0)) }
        if all.count > 50 { print("… and \(all.count - 50) older") }
    }
}
