import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

/// `viy update`: a newer macOS in a VM, also a beta.
struct UpdateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update", abstract: "Update macOS in a VM, also to a beta, without an Apple Account.",
        discussion: """
        The usual way to a beta, in a copy of the VM:
          viy update channel vm beta                 the developer beta of the macOS that the VM has
          viy update channel vm beta --macos 27      the one of a newer macOS
          viy update install vm --accept-license     through System Settings, with the password of the VM's user
          viy update channel vm release              no more betas; the one that is installed stays
        The VM has to run, with guest tools that have the Accessibility permission, and the account macos:<image> has to be saved:
        see viy credentials. An installation takes from half an hour to some hours, with several restarts, and there is no way back.
        """, subcommands: [Status.self, Channel.self, Install.self, Wait.self])

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show the version, the channel, and what Apple offers.")
        @Argument var vm: String
        @Flag(help: "Don't ask Apple; that may take minutes.") var quick = false
        @OptionGroup var common: Common
        func run() throws {
            if !quick { UpdateCommand.asking() }
            let s: UpdateStatus = try VMClient(home: common.home, vm: vm).call("vm.update_status", UpdateStatusRequest(ask: !quick), timeout: UpdateStatusRequest.patience).result.decode()
            common.json ? Output.json(s) : print(s.lines.joined(separator: "\n"))
        }
    }

    struct Channel: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Say where the VM gets updates from, and show what is offered there.",
            discussion: """
            Betas are known for macOS \(BetaChannel.all.map { "\($0.macos)" }.joined(separator: ", ")). For another one give --audience and --catalog; they are in the macOS that \
            belongs to it: DeveloperSeed in SeedAudiences.plist and SeedCatalogs.plist of /System/Library/PrivateFrameworks/Seeding.framework/Versions/A/Resources.
            """)
        @Argument var vm: String
        @Argument(help: "beta or release.") var channel: String
        @Option(help: "The beta of this macOS, for example 27; that of the VM without it.") var macos: Int?
        @Option(help: "Audience by hand: a UUID.") var audience: String?
        @Option(help: "Catalog by hand: an address.") var catalog: String?
        @OptionGroup var common: Common

        func request() throws -> UpdateChannelRequest { try .init(word: channel, macos: macos, audience: audience, catalog: catalog) }
        func run() throws {
            let r = try request(), client = try VMClient(home: common.home, vm: vm)
            UpdateCommand.asking()
            let s: UpdateStatus = try client.call("vm.update_channel", r, timeout: UpdateChannelRequest.patience).result.decode()
            common.json ? Output.json(s) : print(s.lines.joined(separator: "\n"))
        }
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install what is offered, and wait until the new version runs.",
            discussion: """
            It goes on in the VM when this command is ended; viy update wait follows it again. While it goes on, input from others is refused.
            Another major version than that of the VM is installed only with --macos, or when the channel is the beta of it.
            """)
        @Argument var vm: String
        @Option(help: "Install this major version, for example 27.") var macos: Int?
        @Flag(help: "You have read Apple's license for the new macOS and agree: https://www.apple.com/legal/sla/") var acceptLicense = false
        @Flag(help: "Only begin; don't wait for the end.") var noWait = false
        @OptionGroup var common: Common

        func request() -> UpdateInstallRequest { .init(macos: macos, acceptLicense: acceptLicense) }
        func run() throws {
            let client = try VMClient(home: common.home, vm: vm)
            // Said before the first click: afterwards it is too late for a copy.
            if acceptLicense { UpdateCommand.note("There is no way back from an update. To have a copy: viy stop \(vm), viy clone \(vm) \(vm)-before, viy start \(vm)") }
            let p: UpdateProgress = try client.call("vm.update_install", request(), timeout: UpdateInstallRequest.patience).result.decode()
            if noWait { return common.json ? Output.json(p) : print(p.lines.joined(separator: "\n")) }
            try UpdateCommand.follow(client, vm, p, common, limit: nil)
        }
    }

    struct Wait: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Follow an installation until its end.", discussion: "Ends with 3 when the time ran out; the installation goes on then.")
        @Argument var vm: String
        @Option(help: "Seconds; no limit without it.") var timeout: Double?
        @OptionGroup var common: Common
        func run() throws {
            let client = try VMClient(home: common.home, vm: vm)
            try UpdateCommand.follow(client, vm, client.call("vm.update_progress", UpdateProgressRequest()).result.decode(), common, limit: timeout)
        }
    }

    /// A line for each phase, for each tenth of the download, and after five minutes without one. With --json only the end is printed.
    fileprivate static func follow(_ client: VMClient, _ vm: String, _ first: UpdateProgress, _ common: Common, limit: Double?) throws {
        let end = limit.map { Date().addingTimeInterval($0) }
        var p = first, told: UpdateProgress?
        func tell() { if !common.json, !p.phase.ended, isNews(p, after: told) { print(p.line); told = p } }
        tell()
        while !p.phase.ended {
            let left = end.map { $0.timeIntervalSinceNow } ?? 60
            guard left > 0 else { common.json ? Output.json(p) : print("Not yet: \(p.line)"); throw ExitCode(3) }
            do { p = try client.call("vm.update_progress", UpdateProgressRequest(since: p.change, seconds: min(60, left)), timeout: 90).result.decode() } catch let e as ViyError where e.code == .vmFailed {
                // The runner is gone, so the VM is off. macOS goes on with an update that was prepared when it starts again.
                throw ViyError(.updateFailed, "The VM was switched off during the update. Last seen: \(p.line)", hint: "Start it and see what it has: viy start \(vm) --wait, viy update status \(vm)")
            }
            tell()
        }
        common.json ? Output.json(p) : print(p.lines.joined(separator: "\n"))
        if p.phase == .failed { throw ExitCode(1) }
    }
    static func isNews(_ p: UpdateProgress, after old: UpdateProgress?) -> Bool {
        // macOS 27.3.1 stood at 98 % for half an hour, while it checked each of its files.
        guard let old, old.phase == p.phase, p.seconds - old.seconds < 300 else { return true }
        return p.percent.map { $0 / 10 } != old.percent.map { $0 / 10 } && p.percent != nil
    }
    /// macOS 14 took two minutes for a channel without a beta.
    fileprivate static func asking() { note("Apple is asked what it offers; this takes from some seconds to some minutes.") }
    fileprivate static func note(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
}
