import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

/// A macOS made of values.
private final class FakeMac: ConditionSystem {
    var user = UserSettings(), zone: String? = "GMT", network: Bool? = true, offset = 0.0, bootID = "b1", memory = ConditionMemory(), saves = 0
    /// Conditions that macOS takes and does nothing with, and those that it can't do.
    var deaf: Set<ConditionName> = [], refuses: Set<ConditionName> = [], loggedIn = true, networkStuck = false, userCalls: [UserSettings] = []
    /// What the disk has, and how often it still gets nothing new.
    lazy var disk = user
    var loses = 0, settled = 0
    let folder = FileManager.default.temporaryDirectory.appending(path: "viy-space-\(UUID().uuidString)").path
    lazy var space = SpaceHolder(folder: folder)

    init() {
        user.language = UserLanguage(languages: ["en-US"], locale: "en_US"); user.appearance = "light"; user.accent = .init(number: nil); user.corrections = [:]
        user.moreContrast = false; user.lessMotion = false; user.lessTransparency = false; user.textSize = TextSize.standard.category
    }
    deinit { try? FileManager.default.removeItem(atPath: folder) }

    func userSettings() throws -> UserSettings { guard loggedIn else { throw ViyError(.guestNotConnected, "Nobody is logged in.") }; return user }
    func setUser(_ s: UserSettings) throws -> UserSettings {
        userCalls.append(s)
        var out = UserSettings()
        out.late = ["language", "region", "accent", "textCorrections"]
        for n in refuses { out.problems[n.rawValue] = "not here" }
        func may(_ n: ConditionName) -> Bool { !deaf.contains(n) && !refuses.contains(n) }
        if let l = s.language, may(.language) { user.language = l }
        if let a = s.appearance, may(.appearance) { user.appearance = a }
        if let a = s.accent, may(.accent) { user.accent = a }
        if let c = s.corrections, may(.textCorrections) { user.corrections = c }
        #expect(s.moreContrast == nil && s.lessMotion == nil && s.lessTransparency == nil && s.textSize == nil, "macOS would not take these")
        return out
    }
    func timeZone() -> String? { zone }
    func setTimeZone(_ name: String) throws { guard name != "Mars/Base" else { throw ViyError(.badRequest, "no such zone") }; zone = name }
    func networkTime() -> Bool? { network }
    func setNetworkTime(_ on: Bool) throws { if networkStuck { throw ViyError(.internalError, "stuck") }; network = on }
    func clock() -> Double { Date().timeIntervalSince1970 + offset }
    func setClock(_ s: Double) throws { offset = s - Date().timeIntervalSince1970 }
    func boot() -> String { bootID }
    func settle() -> Bool {
        settled += 1
        if loses > 0 { loses -= 1; user = disk } else { disk = user }
        return true
    }
    func load() -> ConditionMemory { memory }
    func save(_ m: ConditionMemory) throws { memory = m; saves += 1 }
}

private let day = 86_400.0
private func now() -> Double { Date().timeIntervalSince1970 }

@Suite struct ConditionDeskTests {
    private let mac = FakeMac()
    private var desk: ConditionDesk { ConditionDesk(mac) }
    private func outcomes(_ r: ConditionResult) -> [String] { r.steps.map { "\($0.name.rawValue) \($0.outcome.rawValue)" } }
    /// Does in System Settings what the guest has left to the runner.
    private func runner(_ r: ConditionResult) -> ConditionState {
        for s in r.failed {
            switch s.name {
            case .moreContrast:
                mac.user.moreContrast = s.value == "on"
                // Together, and the second one stays on afterwards.
                if s.value == "on" { mac.user.lessTransparency = true }
            case .lessMotion: mac.user.lessMotion = s.value == "on"
            case .lessTransparency:
                #expect(s.value == "on" || mac.user.moreContrast == false, "its switch is grey")
                mac.user.lessTransparency = s.value == "on"
            case .textSize: mac.user.textSize = s.value.flatMap { TextSize(rawValue: $0) }?.category
            default: Issue.record("\(s.line)")
            }
        }
        return desk.state(now: now())
    }

    @Test func everythingIsSetAndGoesBack() throws {
        let first = mac.user
        let r = try desk.set(.init(language: "uk", region: "UA", timeZone: "Europe/Kyiv", time: "+30d", appearance: .dark, accent: .green, moreContrast: true, lessMotion: true, lessTransparency: true, textSize: .huge), now: now())
        let own = ["language", "region", "timeZone", "time", "appearance", "accent"], left = ["moreContrast", "lessMotion", "lessTransparency", "textSize"]
        #expect(outcomes(r) == own.map { $0 + " set" } + left.map { $0 + " failed" } && r.failed.map(\.value) == ["on", "on", "on", "huge"])
        #expect(r.steps[0].effect == .newApps && r.steps[4].effect == .running)
        #expect(r.state.language == "uk-UA" && r.state.timeZone == "Europe/Kyiv" && r.state.networkTime == false && r.state.accent == "green")
        #expect(abs((r.state.ahead ?? 0) - 30 * day) < 3 && r.state.changed.count == 6 && r.state.restartPending == true)
        let s = runner(r)
        #expect(s.changed.count == 10 && s.textSize == "huge")
        // All of the user in one process.
        #expect(mac.userCalls.count == 1)

        let back = try desk.set(.init(reset: true), now: now())
        #expect(outcomes(back) == own.map { $0 + " back" } + left.map { $0 + " failed" } && back.failed.map(\.value) == ["off", "off", "off", "standard"])
        #expect(back.state.changed == [.moreContrast, .lessMotion, .lessTransparency, .textSize] && back.state.restartPending == nil && back.state.ahead == nil)
        #expect(runner(back).changed.isEmpty)
        #expect(mac.user == first && mac.zone == "GMT" && mac.network == true && abs(mac.offset) < 1)
        #expect(try desk.set(.init(reset: true), now: now()).steps.isEmpty && mac.memory.user == UserSettings())
    }

    /// What the runner could not do is taken back all the same, and the first value is known also when it was changed twice.
    @Test func whatIsLeftToTheRunnerIsRemembered() throws {
        let first = mac.user
        _ = try desk.set(.init(lessMotion: true), now: now())
        #expect(desk.state(now: now()).changed.isEmpty)
        #expect(runner(try desk.set(.init(lessMotion: true, textSize: .large), now: now())).changed == [.lessMotion, .textSize])
        _ = runner(try desk.set(.init(textSize: .small), now: now()))
        // Another condition meanwhile does not make it forget them.
        _ = try desk.set(.init(appearance: .dark), now: now())
        #expect(runner(try desk.set(.init(reset: true, lessMotion: true), now: now())).changed == [.lessMotion])
        #expect(runner(try desk.set(.init(reset: true), now: now())).changed.isEmpty && mac.user == first)
    }

    /// Seen on 13.6 and 15.6.1: a machine that had been read with more contrast kept less transparency.
    @Test func whatTheContrastTakesWithItGoesBackToo() throws {
        let first = mac.user
        #expect(runner(try desk.set(.init(moreContrast: true), now: now())).changed == [.moreContrast, .lessTransparency])
        // Between two tests that both want it.
        #expect(outcomes(try desk.set(.init(reset: true, moreContrast: true), now: now())) == ["moreContrast already"])
        #expect(runner(try desk.set(.init(moreContrast: false), now: now())).changed == [.lessTransparency])
        let back = try desk.set(.init(reset: true), now: now())
        #expect(outcomes(back) == ["lessTransparency failed"] && back.failed.first?.value == "off")
        #expect(runner(back).changed.isEmpty && mac.user == first)

        #expect(outcomes(try desk.set(.init(moreContrast: true), now: now())) == ["moreContrast failed"])
        #expect(runner(try desk.set(.init(moreContrast: true), now: now())).changed.count == 2)
        #expect(runner(try desk.set(.init(reset: true), now: now())).changed.isEmpty && mac.user == first)
    }

    @Test func whoHadLessTransparencyBeforeKeepsIt() throws {
        mac.user.lessTransparency = true
        #expect(runner(try desk.set(.init(moreContrast: true), now: now())).changed == [.moreContrast])
        #expect(runner(try desk.set(.init(reset: true), now: now())).changed.isEmpty)
        #expect(mac.user.lessTransparency == true && mac.user.moreContrast == false)
    }

    /// What was not set before is not set afterwards, and one that a person had switched off stays off.
    @Test func correctionsOfTypedTextGoBackOneByOne() throws {
        let capitals = "NSAutomaticCapitalizationEnabled"
        for before: [String: JSONValue] in [[:], [capitals: .bool(false)], [capitals: .bool(true)], [capitals: .string("NO")]] {
            mac.user.corrections = before
            let word = [.bool(false), .string("NO")].contains(before[capitals]) ? "partly" : "on"
            #expect(try desk.state(now: now()).textCorrections == word && desk.set(.init(textCorrections: true), now: now()).steps[0].outcome == (word == "on" ? .already : .set))
            _ = try desk.set(.init(reset: true), now: now())
            let r = try desk.set(.init(textCorrections: false), now: now())
            #expect(outcomes(r) == ["textCorrections set"] && r.steps[0].effect == .newApps && r.state.textCorrections == "off" && r.state.changed == [.textCorrections])
            #expect(mac.user.corrections == TextCorrections.all(false))
            #expect(outcomes(try desk.set(.init(reset: true), now: now())) == ["textCorrections back"])
            #expect(mac.user.corrections == before && desk.state(now: now()).changed.isEmpty)
        }
    }

    /// Off and on again reads as `on`, like before the first change, and is not the same.
    @Test func correctionsThatOnlyLookAsBeforeGoBackToo() throws {
        for before: [String: JSONValue] in [[:], [TextCorrections.keys[1]: .int(0)]] {
            mac.user.corrections = before
            _ = try desk.set(.init(textCorrections: false), now: now())
            #expect(try desk.set(.init(textCorrections: true), now: now()).state.changed == [.textCorrections])
            // Another one of them by hand: still one that is off.
            if !before.isEmpty { mac.user.corrections = [TextCorrections.keys[0]: .bool(false)] }
            #expect(outcomes(try desk.set(.init(reset: true), now: now())) == ["textCorrections back"])
            #expect(mac.user.corrections == before && desk.state(now: now()).changed.isEmpty)
        }
    }

    @Test func correctionsKeepTheKindOfTheirValue() {
        for v: CFPropertyList in ["NO" as CFString, false as CFBoolean, 0 as CFNumber, 1.5 as CFNumber] {
            let read = TextCorrections.value(v)
            #expect(read.flatMap(TextCorrections.written).map { CFEqual($0, v) && CFGetTypeID($0) == CFGetTypeID(v) } == true, "\(v)")
        }
        #expect(TextCorrections.value(["a"] as CFArray) == nil)
        #expect(TextCorrections.word([TextCorrections.keys[0]: .string("NO")]) == "partly" && TextCorrections.word([TextCorrections.keys[0]: .string("YES")]) == "on")
    }

    /// Seen on 27.3.1: a VM whose conditions had been taken back with a restart came back in German.
    @Test func whatWasChangedIsOnTheDiskBeforeARestart() throws {
        let desk = desk
        // Nothing was changed: macOS is only asked to write.
        #expect(desk.settle() && mac.settled == 1 && mac.userCalls.isEmpty)
        _ = try desk.set(.init(language: "de", region: "DE", appearance: .dark), now: now())
        #expect(desk.settle() && mac.settled == 2 && mac.userCalls.count == 1)
        #expect(mac.disk.language?.language == "de-DE" && mac.disk.appearance == "dark")
        _ = try desk.set(.init(reset: true), now: now())
        mac.loses = 2
        #expect(desk.settle() && mac.settled == 5 && mac.userCalls.count == 4)
        #expect(mac.disk.language?.language == "en-US" && mac.disk.appearance == "light" && mac.disk == mac.user)
        // It has to be told when nothing helps.
        _ = try desk.set(.init(language: "uk"), now: now())
        mac.loses = 9
        #expect(!desk.settle())
        // Without a user there is nothing to look at.
        mac.loses = 0; mac.settled = 0; mac.loggedIn = false
        #expect(desk.settle() && mac.settled == 1)
    }

    @Test func theFirstValueIsKeptOverSeveralChanges() throws {
        _ = try desk.set(.init(timeZone: "Asia/Tokyo", appearance: .dark, accent: .red), now: now())
        _ = try desk.set(.init(timeZone: "Europe/Kyiv", accent: .pink), now: now())
        _ = try desk.set(.init(reset: true), now: now())
        #expect(mac.zone == "GMT" && mac.user.appearance == "light" && mac.user.accent == .init(number: nil))
    }

    @Test func aResetWithNamesKeepsThose() throws {
        _ = try desk.set(.init(language: "uk", timeZone: "Europe/Kyiv", appearance: .dark), now: now())
        // What a test library asks for between two tests: the conditions of the machine, and nothing of the last test.
        let r = try desk.set(.init(reset: true, language: "uk", appearance: .dark, moreContrast: false), now: now())
        #expect(outcomes(r) == ["language already", "region already", "timeZone back", "appearance already", "moreContrast already"])
        #expect(mac.user.language?.language == "uk-US" && mac.user.appearance == "dark" && mac.zone == "GMT" && mac.userCalls.count == 1)
        // The first values are still known.
        _ = try desk.set(.init(reset: true), now: now())
        #expect(mac.user.language == .init(languages: ["en-US"], locale: "en_US") && mac.user.appearance == "light")
    }

    @Test func aResetWithAnotherLanguageBeginsFromTheFirstOne() throws {
        _ = try desk.set(.init(language: "uk", region: "UA"), now: now())
        _ = try desk.set(.init(reset: true, language: "de"), now: now())
        #expect(mac.user.language == .init(languages: ["de-US", "en-US"], locale: "de_US"))
    }

    @Test func whatIsSoAlreadyIsLeftAlone() throws {
        let r = try desk.set(.init(region: "US", timeZone: "GMT", appearance: .light), now: now())
        #expect(outcomes(r) == ["region already", "timeZone already", "appearance already"] && mac.userCalls.isEmpty && mac.memory == ConditionMemory())
    }

    @Test func eachFailsForItself() throws {
        mac.deaf = [.accent]; mac.refuses = [.language]
        let r = try desk.set(.init(language: "uk", timeZone: "Mars/Base", appearance: .dark, accent: .pink, textSize: .large), now: now())
        #expect(outcomes(r) == ["language failed", "timeZone failed", "appearance set", "accent failed", "textSize failed"])
        #expect(r.steps[3].problem?.contains("did not take it; it is multicolor") == true && r.steps[0].problem == "not here" && r.steps[1].problem == "no such zone")
        // Nothing of it stays behind after a reset.
        _ = try desk.set(.init(reset: true), now: now())
        #expect(mac.user.appearance == "light" && desk.state(now: now()).changed.isEmpty)
    }

    @Test func withoutAUserTheRestWorks() throws {
        mac.loggedIn = false
        let r = try desk.set(.init(language: "uk", timeZone: "Europe/Kyiv", appearance: .dark), now: now())
        #expect(outcomes(r) == ["language failed", "timeZone set", "appearance failed"] && r.steps[0].problem?.contains("Nobody is logged in") == true)
        #expect(r.state.unknown["language"] == "Nobody is logged in." && r.state.appearance == nil)
    }

    /// macOS 13 has no text size. That says more than that it can't be read.
    @Test func whatThisMacOSDoesNotHaveIsToldPlainly() throws {
        mac.user.textSize = nil; mac.user.problems["textSize"] = "macOS 13 has no such setting"; mac.zone = nil
        let r = try desk.set(.init(timeZone: "Europe/Kyiv", textSize: .large), now: now())
        #expect(r.steps.map(\.problem) == ["how it is now can't be read, so it could not be taken back and was left alone", "macOS 13 has no such setting"] && mac.zone == nil)
    }

    @Test func badWordsChangeNothing() {
        #expect(throws: ViyError.self) { try desk.set(.init(timeZone: "Europe/Kyiv", time: "soon"), now: now()) }
        #expect(mac.zone == "GMT" && mac.saves == 0)
    }

    @Test func aRestartIsNeededOnlyForAnotherLanguageThanTheSessionHas() throws {
        #expect(try desk.set(.init(language: "uk"), now: now()).state.restartPending == true)
        #expect(try desk.set(.init(reset: true), now: now()).state.restartPending == nil)
        #expect(try desk.set(.init(language: "uk"), now: now()).state.restartPending == true)
        mac.bootID = "b2"
        #expect(desk.state(now: now()).restartPending == nil)
        // Now the session is Ukrainian, and going back needs one more.
        #expect(try desk.set(.init(reset: true), now: now()).state.restartPending == true)
        #expect(mac.user.language == .init(languages: ["en-US"], locale: "en_US"))
        mac.bootID = "b3"
        #expect(desk.state(now: now()).restartPending == nil)
    }
}

@Suite struct ConditionClockTests {
    private let mac = FakeMac()
    private var desk: ConditionDesk { ConditionDesk(mac) }

    @Test func aTimeIsInTheZoneThatIsSetWithIt() throws {
        let r = try desk.set(.init(timeZone: "Europe/Kiev", time: "2027-03-28 01:59:50"), now: now())
        #expect(r.failed.isEmpty && r.state.time?.hasPrefix("2027-03-28 01:59:5") == true)
        let utc = try ClockText("2027-03-27T23:59:50Z").seconds(in: .gmt, now: 0)
        #expect(abs(mac.clock() - utc) < 2)
        // The hour that is left out.
        let missing = try desk.set(.init(time: "2027-03-28 03:30:00"), now: now())
        #expect(missing.failed.first?.problem?.contains("does not exist") == true && abs(mac.clock() - utc) < 3)
    }

    /// The host sends the right time after a pause; the clock has to go on from where it would be.
    @Test func theDistanceSurvivesASavedState() throws {
        _ = try desk.set(.init(time: "+30d"), now: now())
        // An hour passed while the VM was saved.
        mac.offset -= 3600
        let late = try desk.putRight(now(), always: true)
        #expect(abs(late - 3600) < 1 && abs(mac.offset - 30 * day) < 1)
        // After a start of macOS the clock may be right again.
        mac.offset = 0
        _ = try desk.putRight(now(), always: false)
        #expect(abs(mac.offset - 30 * day) < 1)
    }

    /// macOS 13.6 did it four seconds after a pause of 27.6 seconds.
    @Test func theClockIsNotPutBackAfterAPause() throws {
        let desk = desk
        mac.offset = -27.6
        #expect(try !desk.clockWasSet() && mac.offset == -27.6, "there was no pause")
        _ = try desk.putRight(now(), always: true)
        #expect(try !desk.clockWasSet() && abs(mac.offset) < 0.2, "that was the desk itself")
        mac.offset = -27.6
        #expect(try desk.clockWasSet() && abs(mac.offset) < 0.2)
        // A person, and the network when the Mac itself is wrong.
        for o in [-3600, -2, 27.6] { mac.offset = o; #expect(try !desk.clockWasSet() && mac.offset == o) }
        // With a time that was set on purpose it is the same.
        _ = try desk.set(.init(time: "+30d"), now: now()); mac.offset -= 20
        _ = try desk.putRight(now(), always: true); mac.offset -= 20
        #expect(try desk.clockWasSet() && abs(mac.offset - 30 * day) < 1)
        // macOS gets its way in the end, when it insists.
        for _ in 0..<19 { mac.offset -= 20; #expect(try desk.clockWasSet()) }
        mac.offset -= 20
        #expect(try !desk.clockWasSet() && abs(mac.offset - 30 * day + 20) < 1)
    }

    /// The time service of 27.3.1 had not asked the network between two pauses.
    @Test func pausesAddUp() throws {
        let desk = desk
        for p in [8.0, 22.0] { mac.offset = -p; _ = try desk.putRight(now(), always: true) }
        for late in [30.0, 22, 22.8] { mac.offset = -late; #expect(try desk.clockWasSet() && abs(mac.offset) < 0.2, "\(late)") }
        for late in [8.0, 14, 26, 60] { mac.offset = -late; #expect(try !desk.clockWasSet() && mac.offset == -late, "\(late)") }
        // A pause that was too short to be seen does not make the service forget.
        mac.offset = 0; _ = try desk.putRight(now(), always: true); mac.offset = -30
        #expect(try desk.clockWasSet())
    }

    @Test func aClockThatNobodyHasSet() throws {
        mac.offset = -500
        #expect(try desk.putRight(now(), always: false) == 0 && mac.offset == -500)
        #expect(desk.state(now: now()).ahead == -500)
        #expect(try abs(desk.putRight(now(), always: true) - 500) < 1 && abs(mac.offset) < 1)
        // Two seconds are what macOS itself is off by after a start, and nothing that somebody asked for.
        mac.offset = -2.4
        #expect(desk.state(now: now()).ahead == nil)
    }

    @Test func networkTimeThatWasOffStaysOff() throws {
        mac.network = false
        _ = try desk.set(.init(time: "-1d"), now: now())
        _ = try desk.set(.init(time: "-2d"), now: now())
        _ = try desk.set(.init(reset: true), now: now())
        #expect(mac.network == false && abs(mac.offset) < 1)
    }

    @Test func networkTimeThatDoesNotStop() throws {
        mac.networkStuck = true
        let r = try desk.set(.init(time: "+1d"), now: now())
        #expect(r.failed.map(\.problem) == ["stuck"] && abs(mac.offset) < 1 && mac.memory.ahead == nil && r.state.changed.isEmpty)
    }

    /// Between two tests the same moment comes again.
    @Test func theSameTimeIsSetAgain() throws {
        _ = try desk.set(.init(time: "2027-01-01 00:00:00"), now: now())
        mac.offset += 700
        let r = try desk.set(.init(reset: true, time: "2027-01-01 00:00:00"), now: now())
        #expect(r.steps.map(\.outcome) == [.set] && r.state.time?.hasPrefix("2027-01-01 00:00:0") == true)
    }
}

@Suite(.serialized) struct SpaceHolderTests {
    /// Files on the disk of this Mac: a few megabytes for a moment.
    @Test func blocksAreHeldWithoutBeingWrittenAndComeBack() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "viy-hold-\(UUID().uuidString)").path, h = SpaceHolder(folder: folder)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        #expect(h.held == 0 && h.free! > 0 && h.size! > h.free!)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try h.hold(12_000_000)
        #expect(abs(h.held - 12_000_000) < 1_000_000)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder)
        // Empty: a file with a size would be filled with zeros on the disk.
        #expect(try files.allSatisfy { try FileManager.default.attributesOfItem(atPath: folder + "/" + $0)[.size] as? Int == 0 })
        // Another one finds them, as after a crash.
        try SpaceHolder(folder: folder).giveBack()
        #expect(h.held == 0)
    }

    /// Something writes a few megabytes at the wrong moment: that must not free everything.
    @Test func onlyWhatIsMissingIsGivenBack() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "viy-hold-\(UUID().uuidString)").path, h = SpaceHolder(folder: folder)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try h.hold(300_000_000)
        let held = h.held
        #expect(abs(held - 300_000_000) < 5_000_000)
        try h.release(10_000_000)
        #expect(held - h.held >= 10_000_000 && held - h.held < 40_000_000)
        // More than the small ones have.
        try h.release(200_000_000)
        #expect(held - h.held >= 200_000_000)
    }

    @Test func theSpaceIsKnownBeforeAnythingWasHeld() {
        let h = SpaceHolder(folder: FileManager.default.temporaryDirectory.appending(path: "viy-hold-\(UUID().uuidString)/conditions/space").path)
        #expect(h.free != nil && h.size != nil && h.held == 0)
    }

    @Test func moreThanThereIsIsRefused() {
        let h = SpaceHolder(folder: FileManager.default.temporaryDirectory.appending(path: "viy-hold-\(UUID().uuidString)").path)
        do { try h.leave(h.size! * 2); Issue.record("it was not refused") } catch { #expect("\(error)".contains("has only") && "\(error)".contains("viy set")) }
        #expect(h.held == 0)
    }

    @Test func nearlyIsRight() {
        #expect(SpaceHolder.tolerance(500_000_000) == 5_000_000 && SpaceHolder.tolerance(10_000_000_000) == 100_000_000)
    }
}

@Suite struct ZoneNameTests {
    @Test func fromTheLink() {
        #expect(ZoneNames.name(ofLink: "/var/db/timezone/zoneinfo/America/Argentina/Salta") == "America/Argentina/Salta")
        #expect(ZoneNames.name(ofLink: "/usr/share/zoneinfo/GMT") == "GMT" && ZoneNames.name(ofLink: "/etc/other") == nil)
    }

    @Test func byTheFilesOfMacOS() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "viy-zones-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: folder) }
        for z in ["Europe/Kiev", "Europe/Warsaw", "GMT", "America/New_York", "zone.tab"] {
            try FileManager.default.createDirectory(atPath: (folder + "/" + z as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data().write(to: URL(fileURLWithPath: folder + "/" + z))
        }
        #expect(try ZoneNames.find("europe/warsaw", in: folder) == "Europe/Warsaw")
        // macOS 13 may know only the older name.
        #expect(try ZoneNames.find("Europe/Kyiv", in: folder) == "Europe/Kiev")
        func why(_ z: String) -> String { do { return try ZoneNames.find(z, in: folder) } catch { return "\(error)" } }
        #expect(why("USA/New_York").contains("There are: America/New_York.") && why("Europe").contains("no time zone") && why("zone.tab").contains("no time zone") && why("Mars").contains("Write it like"))
    }

    @Test func networkTime() {
        #expect(NetworkTimeWords.isOn("Network Time: On\n") == true && NetworkTimeWords.isOn("Network Time: Off") == false)
        #expect(NetworkTimeWords.isOn("You need administrator access to run this tool... exiting!") == nil)
    }
}
