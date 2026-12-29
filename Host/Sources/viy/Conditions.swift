import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

extension Appearance: @retroactive ExpressibleByArgument {}
extension AccentColor: @retroactive ExpressibleByArgument {}
extension TextSize: @retroactive ExpressibleByArgument {}

struct ConditionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "conditions", abstract: "Set the language, the time, the free space and other things that an application finds in a VM.",
        discussion: """
        Without options it tells how it is now, read from macOS there. What is not named stays as it is.
          viy conditions vm --language uk --region UA --time-zone Europe/Kyiv
          viy conditions vm --time "2027-03-28 01:59:50"
          viy conditions vm --time +30d
          viy conditions vm --free-space 500MB --appearance dark
          viy conditions vm --no-text-corrections
          viy conditions vm --reset
        --reset takes back everything that is not named with it, to what it was before the first change.
        Conditions stay over a restart and in copies of the VM until they are taken back.
        The answer says for each whether running applications notice it. The exit code is 1 when one of them failed.
        Contrast, motion, transparency and text size are switched in System Settings of the VM, which opens for some seconds.
        """)
    @Argument var vm: String
    @Option(help: "Language, like uk, pt-BR or zh-Hans.") var language: String?
    @Option(help: "Region for dates and numbers, like UA.") var region: String?
    @Flag(help: "Restart macOS there when Finder and the menu bar still have another language.") var restart = false
    @Option(help: "Like Europe/Kyiv.") var timeZone: String?
    @Option(parsing: .unconditional, help: "The clock goes on from here: a time in the time zone of the VM, or +30d, -2h from the right time.") var time: String?
    @Option(help: "Leave so much of the disk free, like 500MB.") var freeSpace: String?
    @Option(help: "By auto it changes with the time of the day.") var appearance: Appearance?
    @Option(help: "Accent color.") var accent: AccentColor?
    @Flag(inversion: .prefixedNo, help: "Whether macOS corrects typed text: capitals, spelling, quotes. For applications that start from then on.") var textCorrections: Bool?
    @Flag(inversion: .prefixedNo, help: "Increase contrast.") var moreContrast: Bool?
    @Flag(inversion: .prefixedNo, help: "Reduce motion.") var lessMotion: Bool?
    @Flag(inversion: .prefixedNo, help: "Reduce transparency.") var lessTransparency: Bool?
    @Option(help: "From macOS 14 on, for applications that follow it.") var textSize: TextSize?
    @Flag(help: "Take back what is not named here.") var reset = false
    @OptionGroup var common: Common

    func change() throws -> ConditionChange {
        let c = ConditionChange(reset: reset ? true : nil, language: language, region: region, timeZone: timeZone, time: time, freeSpace: try freeSpace.map(ByteSize.init(parsing:)), appearance: appearance,
                                accent: accent, textCorrections: textCorrections, moreContrast: moreContrast, lessMotion: lessMotion, lessTransparency: lessTransparency, textSize: textSize, restart: restart ? true : nil)
        try c.check()
        return c
    }

    func run() throws {
        let c = try change(), client = try VMClient(home: common.home, vm: vm)
        let r: ConditionResult = try (c == ConditionChange() ? client.call("vm.conditions", timeout: 60) : client.call("vm.conditions_set", c, timeout: c.patience)).result.decode()
        if common.json { Output.json(r) } else { print(r.lines.isEmpty ? "Nothing to take back." : r.lines.joined(separator: "\n")) }
        if !r.failed.isEmpty { throw ExitCode(1) }
    }
}
