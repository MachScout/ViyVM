import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct UsageCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "usage", abstract: "Show the time and the tokens that agents spent on VMs.",
        discussion: """
        Without a name it shows the last run of an agent; with two names it compares them. A run is named by its number in --list, by its name \
        there, by a VM for the last run in it, or by an agent such as mcp-4711 for its whole conversation.

        A conversation is cut into runs where nothing was asked for 30 minutes, or for 2 minutes when all its VMs had been stopped or deleted. \
        Tokens are an estimate from the size of what was asked and answered; the transcript of Claude Code has the real numbers.
        """)
    @Argument(help: "A run, a VM or an agent; two to compare them.") var names: [String] = []
    @Flag(help: "List the runs, the last one first.") var list = false
    @Option(help: "Transcript of Claude Code for the real tokens, for two runs one that has both or one for each. Only numbers and names of tools are read from it.") var transcript: [String] = []
    @OptionGroup var common: Common

    func validate() throws {
        if names.count > 2 { throw ValidationError("Give one run, or two to compare them.") }
        if list, !transcript.isEmpty { throw ValidationError("--transcript needs a run, not --list.") }
        if list, names.count > 1 { throw ValidationError("--list takes one VM or agent.") }
        if transcript.count > max(1, names.count) { throw ValidationError("There are more transcripts than runs.") }
    }

    func run() throws {
        let home = common.home
        if list { return try list(home) }
        let runs = names.isEmpty ? [try home.agentRun()] : try names.map { try home.agentRun($0) }
        let scripts = try transcript.map { try Transcript(URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)) }
        let all = try runs.enumerated().map { n, run in
            var u = Usage(run, home: home)
            if let t = scripts.count > 1 ? scripts[n] : scripts.first { u.real = try t.usage(of: run) }
            return u
        }
        if common.json { return all.count == 1 ? Output.json(all[0]) : Output.json(all) }
        (all.count == 1 ? all[0].lines() : Usage.lines(all[0], all[1])).forEach { print($0) }
    }

    private struct Row: Encodable { var number: Int; var run: String; var began, ended: Double; var calls: Int; var vms: [String]; var journal: String }

    private func list(_ home: Home) throws {
        // The numbers stay those of the whole list, because these are the ones that can be given.
        let runs = home.agentRuns().enumerated().filter { _, r in names.isEmpty || r.vms.contains(names[0]) || r.file.head.client == names[0] }
        if common.json { return Output.json(runs.map { Row(number: $0 + 1, run: $1.name, began: $1.began, ended: $1.ended, calls: $1.entries.count, vms: $1.vms, journal: $1.file.url.path) }) }
        if runs.isEmpty { return print("No agent has worked in \(names.first ?? "a VM") yet") }
        print(AgentRun.listHead)
        runs.prefix(30).forEach { print($1.line($0 + 1)) }
        if runs.count > 30 { print("… and \(runs.count - 30) older") }
    }
}
