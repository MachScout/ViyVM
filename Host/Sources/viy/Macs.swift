import ArgumentParser
import Foundation
import Synchronization
import ViyCore
import ViyProtocol

struct MacsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "macs", abstract: "Use VMs on other Macs of yours, over SSH.",
        discussion: """
        macOS runs two VMs at a time on one Mac. With another Mac there are two more.
          viy macs add studio studio.local      viy macs
          viy list --mac studio                 viy start test-1 --mac studio --wait
        Remote Login has to be on over there, ssh has to work without a question, ViyVM of the same version has to be there, and you have to be \
        logged in at its screen. With VIY_MAC=studio all commands about VMs go there. Images, accounts and settings stay on their Mac.
        """,
        subcommands: [Show.self, Add.self, Remove.self, Look.self, About.self, Accounts.self, Place.self, Clear.self, Receive.self, Send.self, Desk.self, InSession.self], defaultSubcommand: Show.self)

    struct Row: Encodable {
        var name, host: String
        var viy: String?
        var state: String
        var about: MacAbout?
        var error: ViyError?

        init(_ mac: Mac) {
            name = mac.name; host = mac.host; viy = mac.viy
            do {
                let a = try SSHLink(mac).about()
                about = a; state = !a.loggedIn ? "nobody logged in" : a.trouble != nil ? "no VM starts" : "ready"
            } catch { state = "unavailable"; self.error = error as? ViyError ?? ViyError(.internalError, "\(error)") }
        }
        var lines: [String] {
            func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: max(n, s.count + 2), withPad: " ", startingAt: 0) }
            let first = pad(name, 16) + pad(host, 28) + pad(state, 18)
            if let error { return [first.trimmingCharacters(in: .whitespaces), "    \(error.message)" + (error.hint.map { " \($0)" } ?? "")] }
            guard let a = about else { return [first] }
            let missing = !a.loggedIn ? ["    No VM starts until you log in at its screen."] : a.trouble.map { ["    \($0.message)" + ($0.hint.map { " \($0)" } ?? "")] } ?? []
            return [first + "macOS \(a.macOS), \(a.images) images, " + (a.running.isEmpty ? "no VM runs" : "running: " + a.running.joined(separator: ", "))] + missing
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show the Macs, and whether they can be used now.")
        @OptionGroup var common: Common
        func run() throws {
            let macs = Mac.all()
            let rows = parallel(macs) { Row($0) }
            if common.json { return Output.json(rows) }
            if macs.isEmpty { return print("No other Macs. Add one: viy macs add <name> <name for ssh>") }
            rows.flatMap(\.lines).forEach { print($0) }
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add a Mac, when it can be reached and has ViyVM.")
        @Argument(help: "How to call it here.") var name: String
        @Argument(help: "What you give to ssh: a host of ~/.ssh/config, or user@host.") var host: String
        @Option(help: "Where viy is over there, when it is not in Applications.") var viy: String?
        @Flag(help: "Add it also when it can't be reached now.") var unchecked = false
        @OptionGroup var common: Common
        func run() throws {
            let mac = Mac(name: name, host: host, viy: viy)
            // A name that is taken or bad is told before anything is asked over there.
            if Mac.all().contains(where: { $0.name == name }) || unchecked { try Mac.add(mac); return common.done("Added \(name)") }
            try mac.check()
            let about = try SSHLink(mac).about()
            try Mac.add(mac)
            common.done("Added \(name): macOS \(about.macOS), \(about.images) images." + (!about.loggedIn ? " Nobody is logged in at its screen; no VM starts there until you are." : about.trouble.map { " No VM starts there yet: \($0.message) \($0.hint ?? "")" } ?? ""))
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Take a Mac off the list. Its VMs stay as they are.")
        @Argument var name: String
        @OptionGroup var common: Common
        func run() throws { SSHLink(try Mac.remove(name)).close(); common.done("Removed \(name)") }
    }

    // MARK: What viy of another Mac asks for

    struct Look: ParsableCommand {
        static let configuration = CommandConfiguration(shouldDisplay: false)
        @Argument var vm: String
        @Flag var note = false
        @OptionGroup var common: Common
        func run() throws { Output.json(try MacLook(vm, common.openHome(), note: note)) }
    }
    struct About: ParsableCommand {
        static let configuration = CommandConfiguration(shouldDisplay: false)
        @OptionGroup var common: Common
        func run() throws { Output.json(MacAbout(common.home)) }
    }
    /// Names of accounts and fields; values never leave this Mac.
    struct Accounts: ParsableCommand {
        static let configuration = CommandConfiguration(shouldDisplay: false)
        @OptionGroup var common: Common
        func run() throws { Output.json(try Credentials.store().list()) }
    }
    struct Place: ParsableCommand {
        static let configuration = CommandConfiguration(shouldDisplay: false)
        @Flag var recordings = false
        @OptionGroup var common: Common
        func run() throws { Output.json(["path": try FarPlaces.make(common.home, recordings: recordings).path]) }
    }
    struct Clear: ParsableCommand {
        static let configuration = CommandConfiguration(shouldDisplay: false)
        @Argument var path: String
        @OptionGroup var common: Common
        func run() throws { try FarPlaces.clear(path, common.home) }
    }
    struct Receive: ParsableCommand {
        static let configuration = CommandConfiguration(shouldDisplay: false)
        @Argument var folder: String
        func run() throws { _ = try FarPlaces.overStandardStreams { try Transfer.receive(folder + "/", asked: nil, replace: false, $0) } }
    }
    struct Send: ParsableCommand {
        static let configuration = CommandConfiguration(shouldDisplay: false)
        @Argument var path: String
        func run() throws { _ = try FarPlaces.overStandardStreams { try Transfer.send(path, $0) } }
    }
    struct Desk: ParsableCommand {
        static let configuration = CommandConfiguration(shouldDisplay: false)
        @OptionGroup var common: Common
        func run() throws {
            let home = try common.openHome()
            let starting = Atomic(false)
            let desk = TestDesk(home) { name, network in
                starting.store(true, ordering: .relaxed); defer { starting.store(false, ordering: .relaxed) }
                guard !LoginSession.isHere else { return try home.start(name, executable: Programs.viy, network: network, waitForGuest: true) }
                let r = try LoginSession.run(["start", name, "--wait", "--json"] + (network ? ["--net"] : []), executable: Programs.viy)
                if r.status != 0 { throw SSHLink.error(in: String(decoding: r.errors, as: UTF8.self)) ?? ViyError(.vmFailed, "\(name) did not start.") }
            }
            // A start takes long. Nobody waits for it any more, and without its owner the VM switches itself off.
            try FarPlaces.overStandardStreams(cut: { if starting.load(ordering: .relaxed) { Foundation.exit(1) } }) { try desk.serve($0) }
        }
    }
    struct InSession: ParsableCommand {
        static let configuration = CommandConfiguration(shouldDisplay: false)
        @Argument var folder: String
        func run() throws { try LoginSession.serve(URL(filePath: folder), executable: Programs.viy) }
    }
}
