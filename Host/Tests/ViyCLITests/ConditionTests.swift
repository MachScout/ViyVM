import ArgumentParser
import Testing
import ViyProtocol
@testable import viy

@Suite struct ConditionCommandTests {
    private func change(_ words: String...) throws -> ConditionChange { try #require(try Viy.parseAsRoot(["conditions", "vm"] + words) as? ConditionsCommand).change() }

    @Test func wordsBecomeAChange() throws {
        #expect(try change() == ConditionChange())
        #expect(try change("--language", "uk", "--region", "UA", "--time-zone", "Europe/Kyiv", "--restart") == ConditionChange(language: "uk", region: "UA", timeZone: "Europe/Kyiv", restart: true))
        #expect(try change("--free-space", "1.5GB", "--appearance", "dark", "--accent", "pink", "--text-size", "large") == ConditionChange(freeSpace: ByteSize(1_500_000_000), appearance: .dark, accent: .pink, textSize: .large))
        #expect(try change("--more-contrast", "--no-less-motion", "--reset") == ConditionChange(reset: true, moreContrast: true, lessMotion: false))
        #expect(try change("--no-text-corrections") == ConditionChange(textCorrections: false))
        #expect(Viy.helpMessage().contains("conditions "))
    }

    /// A time before now begins like an option.
    @Test func aTimeBeforeNow() throws { #expect(try change("--time", "-2h").time == "-2h" && change("--time", "2027-03-28 01:59:50", "--reset").reset == true) }

    @Test func nonsenseIsFoundBeforeTheMachineIsAsked() {
        for bad in [["--time", "tomorrow"], ["--free-space", "10MB"], ["--language", "Ukrainian language"], ["--appearance", "gray"]] {
            #expect(throws: (any Error).self) { try #require(try Viy.parseAsRoot(["conditions", "vm"] + bad) as? ConditionsCommand).change() }
        }
    }
}
