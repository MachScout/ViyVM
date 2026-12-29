import AppKit
import ArgumentParser
import Foundation
import ViyCore
import ViyImageBuilder

struct DoctorCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor", abstract: "Check whether this Mac is ready for ViyVM, and say what to do.",
        discussion: """
        It only looks: nothing is changed, started or deleted. It ends with 1 when something will not work, and with 0 when there is \
        only advice. Of the configuration of Claude Code and Codex it reads the entry viy, and of the accounts the names.
        """)
    @OptionGroup var common: Common

    func run() throws {
        let home = common.home
        let mac = MacReadings.here(
            stoppedBuilds: { home.builds().filter { !$0.runs }.map { .init(name: $0.name, command: $0.record.options.machine == nil ? "viy image build" : "viy create") } },
            installed: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.machscout.viyvm") })
        let found = Checkup(Checkup.all(home, mac))
        if common.json { Output.json(found) } else { found.lines.forEach { print($0) } }
        if !found.ready { throw ExitCode(1) }
    }
}
