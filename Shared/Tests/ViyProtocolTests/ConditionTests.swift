import Foundation
import Testing
import ViyProtocol

private func why(_ body: () throws -> Void) -> String { do { try body(); return "" } catch { return "\(error)" } }

@Suite struct ClockTextTests {
    private let kyiv = TimeZone(identifier: "Europe/Kiev")!, now = 1_800_000_000.0

    @Test func aTimeIsThatOfTheVM() throws {
        // Two hours before GMT in winter.
        #expect(try ClockText("2027-03-28 01:59:50").seconds(in: kyiv, now: now) == ClockText("2027-03-27T23:59:50Z").seconds(in: .gmt, now: now))
        #expect(try ClockText("2027-03-28T01:59:50+02:00").seconds(in: .gmt, now: now) == ClockText("2027-03-28 01:59:50").seconds(in: kyiv, now: now))
        #expect(try ClockText("2027-07-01 12:00").seconds(in: kyiv, now: now) == ClockText("2027-07-01T09:00:00Z").seconds(in: .gmt, now: now))
        #expect(try ClockText("2027-07-01").seconds(in: .gmt, now: now) == ClockText("2027-07-01 00:00:00").seconds(in: .gmt, now: now))
        #expect(try ClockText("+30d").seconds(in: kyiv, now: now) == now + 30 * 86_400)
        #expect(try ClockText("-90m").seconds(in: kyiv, now: now) == now - 5400)
        #expect(try ClockText.local(ClockText("2027-03-28 01:59:50").seconds(in: kyiv, now: now), in: kyiv) == "2027-03-28 01:59:50")
    }

    @Test func theHourThatIsLeftOutAndTheOneThatComesTwice() throws {
        #expect(why { _ = try ClockText("2027-03-28 03:30:00").seconds(in: kyiv, now: now) }.contains("does not exist in Europe/Ki"))
        // At 04:00 of summer time it is 03:00 again.
        #expect(try ClockText("2027-10-31 03:30:00").seconds(in: kyiv, now: now) == ClockText("2027-10-31T00:30:00Z").seconds(in: .gmt, now: now))
    }

    @Test func nonsenseIsRefused() {
        for t in ["", "tomorrow", "2027-13-01 10:00", "2027-02-29 10:00", "10:00", "+3", "+1y", "2027-01-01 25:00:00", "2027-01-01 10:00 PM"] { #expect(why { _ = try ClockText(t) }.contains("bad_request"), "\(t)") }
        for t in ["1999-12-31 10:00", "2101-01-01", "-20000d"] { #expect(why { _ = try ClockText(t).seconds(in: .gmt, now: now) }.contains("2000 to 2099"), "\(t)") }
    }
}

@Suite struct UserLanguageTests {
    private let american = UserLanguage(languages: ["en-US"], locale: "en_US")

    @Test func theRegionStaysUnlessItIsNamed() {
        #expect(american.with(language: "uk", region: nil) == .init(languages: ["uk-US", "en-US"], locale: "uk_US"))
        #expect(american.with(language: "uk", region: "ua") == .init(languages: ["uk-UA", "en-US"], locale: "uk_UA"))
        #expect(american.with(language: "pt-BR", region: nil) == .init(languages: ["pt-BR", "en-US"], locale: "pt_BR"))
        #expect(american.with(language: "pt_br", region: "PT").languages[0] == "pt-BR")
        #expect(american.with(language: "zh-hans", region: "CN") == .init(languages: ["zh-Hans-CN", "en-US"], locale: "zh-Hans_CN"))
        #expect(american.with(language: nil, region: "UA") == .init(languages: ["en-US"], locale: "en_UA"))
        #expect(american.with(language: "en-GB", region: nil) == .init(languages: ["en-GB"], locale: "en_GB"))
        #expect(american.with(language: nil, region: nil) == american)
        #expect(UserLanguage(languages: [], locale: "").with(language: "uk", region: nil) == .init(languages: ["uk"], locale: "uk"))
    }

    @Test func theRegionIsRead() {
        #expect(american.region == "US")
        // As macOS 27 writes it.
        #expect(UserLanguage(languages: ["en-US", "uk-UA"], locale: "en_US@rg=uazzzz").region == "UA")
        #expect(UserLanguage(languages: [], locale: "en_US@calendar=buddhist;rg=dezzzz").region == "DE")
        #expect(UserLanguage(languages: [], locale: "zh-Hans_CN").region == "CN" && UserLanguage(languages: [], locale: "es_419").region == "419")
        #expect(UserLanguage(languages: [], locale: "uk").region == nil)
        #expect(UserLanguage(languages: ["en-US"], locale: "en_US@rg=uazzzz").with(language: "de", region: nil).locale == "de_UA")
    }

    @Test func argumentsForOneApplication() throws {
        #expect(try LanguageTag.arguments(language: "uk", region: "UA") == ["-AppleLanguages", "(\"uk\")", "-AppleLocale", "uk_UA"])
        #expect(try LanguageTag.arguments(language: "pt-BR", region: nil) == ["-AppleLanguages", "(\"pt-BR\")", "-AppleLocale", "pt_BR"])
        #expect(try LanguageTag.arguments(language: "uk", region: nil) == ["-AppleLanguages", "(\"uk\")", "-AppleLocale", "uk"])
        #expect(throws: ViyError.self) { try LanguageTag.arguments(language: "ukrainian", region: nil) }
    }
}

@Suite struct ConditionChangeTests {
    @Test func sizes() throws {
        #expect(try ["500MB", "500 mb", "0.5GB", "500000000"].map { try ByteSize(parsing: $0).bytes } == Array(repeating: 500_000_000, count: 4))
        for t in ["", "500", "MB", "-1GB", "1.5.5GB", "half"] { #expect(throws: ViyError.self, "\(t)") { try ByteSize(parsing: t) } }
        #expect(ByteSize(500_000_000).text == "500 MB" && ByteSize(63_940_000_000).text == "63.9 GB")
        // An agent writes a text, a program a number.
        #expect(try JSONValue.object(["freeSpace": .string("2GB")]).decode(ConditionChange.self).freeSpace?.bytes == 2_000_000_000)
        #expect(try JSONValue(encoding: ConditionChange(freeSpace: ByteSize(7_000_000_000)))["freeSpace"] == .int(7_000_000_000))
    }

    @Test func whatIsWrongIsFoundBefore() {
        for c in [ConditionChange(language: "ukrainian"), .init(region: "Ukraine"), .init(timeZone: "../../etc/passwd"), .init(timeZone: "/etc"), .init(time: "soon"), .init(freeSpace: ByteSize(5_000_000))] {
            #expect(why { try c.check() }.hasPrefix("bad_request"), "\(c.summary)")
        }
        #expect(why { try ConditionChange(language: "uk", region: "UA", timeZone: "America/Argentina/Buenos_Aires", time: "+1d", freeSpace: .init(500_000_000)).check() } == "")
        #expect(why { try ConditionChange(timeZone: "Etc/GMT+5").check() } == "")
    }

    @Test func theLaterOneCounts() {
        let a = ConditionChange(language: "uk", appearance: .dark), b = ConditionChange(region: "UA", appearance: .light, lessMotion: false)
        #expect(a.merging(b).summary == "language=uk region=UA appearance=light lessMotion=false")
    }

    @Test func theStateIsToldInLines() {
        var s = ConditionState()
        s.language = "uk-UA"; s.time = "2027-03-28 01:59:50"; s.ahead = 92 * 86_400 + 3 * 3600 + 5; s.networkTime = false; s.freeSpace = ByteSize(500_000_000); s.diskSize = ByteSize(64_000_000_000); s.heldSpace = ByteSize(40_000_000_000)
        s.lessMotion = false; s.unknown = ["accent": "nobody is logged in"]; s.changed = [.language, .time]
        #expect(s.lines == ["language           uk-UA  (changed)", "time               2027-03-28 01:59:50, 92 d 3 h ahead, not set by the network  (changed)", "free space         500 MB of 64 GB, 40 GB held",
                            "accent             unknown: nobody is logged in", "less motion        off"])
        #expect(ConditionStep(.accent, .set, value: "green", effect: .newApps).line == "accent: green; for applications that start from now on, those that run may keep the old one")
        #expect(ConditionStep(.lessMotion, .failed, problem: "why").line == "less motion: FAILED, why" && ConditionStep(.timeZone, .back, value: "GMT", effect: .running).line == "time zone: back to GMT")
    }
}
