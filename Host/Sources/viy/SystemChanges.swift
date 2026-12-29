import ArgumentParser
import ViyCore
import ViyProtocol

struct SystemCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "system", abstract: "Show what an installer or anything else changed in the system of a VM.",
        discussion: """
        Make a mark, let the installer work, and compare:
          viy system mark vm                       viy system changes vm
          viy system mark vm --name clean          viy system changes vm --since clean
          viy system changes vm --inside /Applications/MyApp.app
        Compared are files where software puts itself, services, background items, extensions, packages, permissions, users, certificates,
        profiles, network settings, the firewall and listening ports. The marks stay in the VM, also after a restart and in its copies.
        """,
        subcommands: [Mark.self, Marks.self, Changes.self])

    struct Mark: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remember how the system is now.")
        @Argument var vm: String
        @Option(help: "One of the same name is replaced.") var name = SystemMarkRequest.usual
        @OptionGroup var common: Common
        func run() throws {
            let a: SystemMarkAnswer = try VMClient(home: common.home, vm: vm).call("vm.system_mark", SystemMarkRequest(name: name), timeout: SystemMarkRequest.patience).result.decode()
            common.json ? Output.json(a) : print(a.lines.joined(separator: "\n"))
        }
    }

    struct Marks: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show the marks that the VM has.")
        @Argument var vm: String
        @OptionGroup var common: Common
        func run() throws {
            let a: SystemMarkList = try VMClient(home: common.home, vm: vm).call("vm.system_marks").result.decode()
            common.json ? Output.json(a) : print(a.marks.isEmpty ? "No marks. Make one: viy system mark \(vm)" : a.marks.map(\.line).joined(separator: "\n"))
        }
    }

    struct Changes: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show what is different since a mark.", discussion: "Files that belong together are told in one line. --all and --json give each of them.")
        @Argument var vm: String
        @Option(help: ArgumentHelp("The mark to compare with.", valueName: "name")) var since = SystemMarkRequest.usual
        @Flag(help: "Each file by itself.") var all = false
        @Option(help: ArgumentHelp("Only the files in this folder, each by itself.", valueName: "path")) var inside: String?
        @OptionGroup var common: Common

        func request() -> SystemChangesRequest { SystemChangesRequest(mark: since, all: all || common.json ? true : nil, inside: inside) }
        func run() throws {
            let client = try VMClient(home: common.home, vm: vm)
            let a = try SystemChanges.whole(request()) { try client.call("vm.system_changes", $0, timeout: SystemMarkRequest.patience).result.decode() }
            common.json ? Output.json(a) : print(a.lines(most: all || inside != nil ? .max : 40).joined(separator: "\n"))
        }
    }
}
