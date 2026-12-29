import Foundation
import Testing
@testable import ViyCore
import ViyProtocol

private func read(_ sample: String, _ turns: [TestTurn] = []) -> TestRun {
    var r = TestRun(package: URL(filePath: TestRunSamples.package))
    let lines = sample.split(separator: "\n").map { Data($0.utf8) }
    for l in lines where String(decoding: l, as: UTF8.self).hasPrefix("{\"kind\":\"test\"") { r.event(l) }
    for t in turns { r.turn(try! JSONEncoder().encode(t)) }
    for l in lines where !String(decoding: l, as: UTF8.self).hasPrefix("{\"kind\":\"test\"") { r.event(l) }
    return r
}
private extension [TestResult] { func named(_ id: String) throws -> TestResult { try #require(first { $0.id.hasPrefix(id) }) } }

@Suite struct TestEventTests {
    @Test func everyTestHasItsOutcome() throws {
        let r = read(TestRunSamples.run), all = r.results()
        #expect(r.ended && r.count == all.count && Set(all.map(\.id)).count == all.count)
        for (id, outcome) in [("UITests.Login/opens()", TestOutcome.passed), ("UITests.Login/saves()", .failed), ("UITests.Login/throwsAnError()", .failed), ("UITests.Login/known()", .knownIssue),
                              ("UITests.Login/later()", .skipped), ("UITests.Login/off()", .skipped), ("UITests.Resting/one()", .skipped), ("UITests.Settings/cancels()", .skipped), ("UITests.Settings/language(_:)", .failed)] {
            #expect(try all.named(id).outcome == outcome, "\(id)")
        }
        #expect(try all.named("UITests.Login/later()").reason == "waits for a new image")
        #expect(try all.named("UITests.Login/off()").reason == nil)
        #expect(try all.named("UITests.Resting/one()").reason == "the whole suite rests")
        #expect(try all.named("UITests.Settings/cancels()").reason == "not here")
    }

    @Test func aFailureHasItsTextItsLineAndItsArguments() throws {
        let all = read(TestRunSamples.run).results()
        let saves = try all.named("UITests.Login/saves()").attempts[0]
        #expect(saves.issues.map(\.text) == ["Expectation failed: a == 2", "Expectation failed: a == 3"])
        #expect(saves.issues[0].details.first == "the status has to be right")
        #expect(saves.issues[0].file == "Tests/UITests/A.swift" && saves.issues[0].line == 12 && saves.issues[0].place == "A.swift:12")
        #expect(saves.files.map(\.name).sorted() == ["saves-screen.png", "saves-state.txt"])
        #expect(try all.named("UITests.Login/throwsAnError()").attempts[0].issues[0].text == "Caught error: the button \"Save\" <did> not come & went")
        let language = try all.named("UITests.Settings/language(_:)")
        #expect(language.name == "Language can be changed" && language.suites == ["Settings of the app"])
        #expect(language.attempts[0].issues.map(\.arguments) == ["\"en\""] && Set(language.attempts[0].files.map(\.arguments)) == ["\"uk\"", "\"en\"", "\"a/b \"c\"\""])
    }

    @Test func equalNamesStayApart() throws {
        let all = read(TestRunSamples.run).results()
        #expect(try all.named("UITests.Login/Inner/opens()").suites == ["Login", "Inner"])
        #expect(all.filter { $0.name == "same()" }.map(\.file).sorted { $0! < $1! } == ["Tests/UITests/C.swift", "Tests/UITests/D.swift"])
        let raw = try all.named("UITests.Names/")
        #expect(raw.name == "a: b/c \"d\" <e>?" && raw.suites == ["Names"])
        var report = TestReport(package: "Sample", viy: "1", began: Date()), s = SystemRun(image: "a")
        s.tests = all; report.systems = [s]
        #expect(Set(report.rows.map { report.label($0.test, among: all) }).isSuperset(of: ["same() (C.swift:5)", "same() (D.swift:2)", "saves()"]))
    }

    /// Swift Testing starts all tests at once; what counts is how long a test had the VM.
    @Test func timeIsWithoutTheWaitForATurn() throws {
        let id = "UITests.Login/opens()/A.swift:7:6"
        let r = read(TestRunSamples.run, [.init(test: id, vm: "test-a-1", image: "a", ends: false, time: 100), .init(test: id, vm: "test-a-1", image: "a", ends: true, time: 104.5),
                                          .init(test: id, vm: "test-a-1", image: "a", ends: false, time: 200), .init(test: id, vm: "test-a-1", image: "a", ends: true, time: 201)])
        let t = try r.results().named(id)
        #expect(t.seconds == 5.5 && t.attempts[0].machine == "test-a-1" && r.images == ["a"])
    }

    @Test func aCrashNamesItsTest() throws {
        let last = SwiftTests.lastWords(TestRunSamples.crashOutput)
        #expect(last == "UITests/A.swift:33: Fatal error: boom")
        let r = read(TestRunSamples.crash), t = try r.results(last: last).named("UITests.crashes()")
        #expect(!r.ended && r.culprits == [t.id] && t.outcome == .failed && t.attempts[0].issues[0].details == [last!])
        #expect(try r.results(last: last).named("UITests.Other/fine()").outcome == .passed)
        // Ctrl-C is no fault of the test.
        #expect(try r.results(stopped: true).named("UITests.crashes()").outcome == .notRun)
    }

    @Test func ofSeveralOpenTestsTheOneWithTheVMIsMeant() throws {
        let lines = TestRunSamples.crash.split(separator: "\n").filter { !$0.contains("\"testEnded\"") }.joined(separator: "\n")
        #expect(read(lines).culprits.isEmpty && read(lines).results().allSatisfy { $0.outcome == .notRun })
        let r = read(lines, [.init(test: "UITests.Other/fine()/B.swift:3:24", vm: "v", image: "a", ends: false)])
        #expect(try r.results().named("UITests.Other/fine()").outcome == .failed && r.results().filter { $0.outcome == .notRun }.count == 2)
    }

    @Test func newerVersionsOfTheStreamAreReadToo() throws {
        let r = read(TestRunSamples.newer), all = r.results()
        #expect(try r.ended && all.named("UITests.Settings/warns()").outcome == .passed)
        let saves = try all.named("UITests.Login/saves()")
        #expect(saves.outcome == .failed && saves.file == "Tests/UITests/A.swift" && saves.attempts[0].files.map(\.name).sorted() == ["saves-screen.png", "saves-state.txt"])
    }

    @Test func strangeLinesAreLeftOut() {
        var r = TestRun(package: URL(filePath: "/p"))
        for l in ["", "{", "[]", #"{"kind":"event","payload":{"kind":"somethingNew","testID":"x"}}"#, #"{"kind":"event","payload":{"kind":"testEnded","testID":"unknown"}}"#] { #expect(r.event(Data(l.utf8)) == nil) }
        #expect(r.turn(Data("{}".utf8)) == nil && r.count == 0)
    }

    @Test func turnsAreToldOnlyWhenAsked() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "turns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let t = TestTurn(test: "a", vm: "v", image: "i", ends: false, time: 1)
        t.tell([:])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        t.tell([TestTurn.variable: file.path]); t.tell([TestTurn.variable: file.path])
        #expect(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { try JSONDecoder().decode(TestTurn.self, from: Data($0.utf8)) } == [t, t])
    }

    @Test func errorsOfTheBuildAreShort() {
        #expect(BuildErrors.lines(TestRunSamples.buildFailure, URL(filePath: "/work/Sample")) == ["Tests/UITests/E.swift:1:14: cannot convert value of type 'String' to specified type 'Int'"])
        #expect(BuildErrors.lines("error: no such module 'X'\nmore", URL(filePath: "/p")) == ["no such module 'X'"])
        #expect(SwiftTests.lastWords("error: Process '/long line' exited with unexpected signal code 9")?.contains("signal 9") == true)
    }
}

@Suite struct TestSettingsTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "settings-\(UUID().uuidString)/UITests")
    private func write(_ s: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(s.utf8).write(to: folder.appending(path: TestSettings.fileName))
        // As the command gives it: without a slash at the end.
        return URL(filePath: folder.path, directoryHint: .notDirectory)
    }

    @Test func theFileOfThePackage() throws {
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        #expect(try TestSettings.read(folder) == TestSettings())
        let s = try TestSettings.read(write(#"{"macos": ["13", "15"], "retry": 1, "out": "../out", "environment": {"A": "b"}}"#))
        #expect(s.macos == ["13", "15"] && s.retry == 1 && s.environment == ["A": "b"])
        #expect(s.out == folder.deletingLastPathComponent().appending(path: "out").path)
        for (text, word) in [("{", "valid JSON"), ("[]", "object"), (#"{"macOS": ["13"]}"#, "\"macOS\""), (#"{"retry": "once"}"#, "\"retry\"")] {
            #expect { try TestSettings.read(write(text)) } throws: { ($0 as? ViyError)?.message.contains(word) == true }
        }
    }

    @Test func optionsCountMore() {
        var file = TestSettings(), line = TestSettings()
        file.macos = ["13"]; file.macs = ["here", "studio"]; file.retry = 2; file.filter = ["A"]; file.options = ["-c", "release"]
        #expect(file.with(line) == file)
        line.images = ["x"]; line.retry = 0; line.options = ["-v"]
        let s = file.with(line)
        #expect(s.images == ["x"] && s.macos == nil && s.macs == ["here", "studio"] && s.retry == 0 && s.filter == ["A"] && s.options == ["-c", "release", "-v"])
    }

    private let images = [TestImage(name: "sequoia-old", os: "15.5", accessibility: true), TestImage(name: "sequoia-ax", os: "15.6.1", accessibility: true, created: Date(timeIntervalSince1970: 1)),
                          TestImage(name: "sequoia-new", os: "15.6.1", accessibility: true, created: Date(timeIntervalSince1970: 2)), TestImage(name: "sequoia", os: "15.7", accessibility: false),
                          TestImage(name: "ventura-ax", os: "13.6", accessibility: true), TestImage(name: "unknown", os: nil, accessibility: true)]

    @Test(arguments: [("15", "sequoia-new"), ("15.5", "sequoia-old"), ("13", "ventura-ax"), ("13.6.0", nil), ("1", nil), ("26", nil)])
    func theNewestImageOfAVersion(version: String, name: String?) { #expect(TestWish.macOS(version).image(images)?.name == name) }

    @Test func whatIsMissingIsToldAtOnce() throws {
        let here = [TestMac(images: images)]
        func wishes(_ i: [String]?, _ v: [String]?) throws -> [TestWish] { var s = TestSettings(); s.images = i; s.macos = v; return try TestWish.all(s, on: here) }
        #expect(try wishes(["ventura-ax", "unknown", "ventura-ax"], nil) == [.image("ventura-ax"), .image("unknown")])
        // Both mean one image.
        #expect(try wishes(nil, ["15", "15.6"]) == [.macOS("15")])
        #expect { try wishes(["ventura-ax", "gone"], ["26"]) } throws: { let m = ($0 as? ViyError)?.message ?? ""; return m.contains("image \"gone\"") && m.contains("macOS 26") && m.contains("without Accessibility") && !m.contains("no image \"ventura-ax\"") }
        #expect { try wishes(nil, nil) } throws: { ($0 as? ViyError)?.hint?.contains(TestSettings.fileName) == true }
        #expect { try wishes(nil, ["sequoia"]) } throws: { ($0 as? ViyError)?.message.contains("not a version") == true }
    }

    @Test func whatOnlyAnotherMacHas() throws {
        let mini = TestMac(mac: "mini", images: [TestImage(name: "tahoe", os: "26.1", accessibility: true)]), gone = TestMac(mac: "studio", images: [], error: ViyError(.macUnavailable, "It sleeps."))
        func wishes(_ v: [String], _ on: [TestMac]) throws -> [TestWish] { var s = TestSettings(); s.macos = v; return try TestWish.all(s, on: on) }
        #expect(try wishes(["15", "26"], [TestMac(mac: "here", images: images), mini]).count == 2)
        #expect { try wishes(["15", "14"], [TestMac(mac: "here", images: images), mini]) } throws: { let m = ($0 as? ViyError)?.message ?? ""; return m.contains("macOS 14") && m.contains("ventura-ax on this Mac (macOS 13.6)") && m.contains("tahoe on mini") }
        // Maybe that one has it.
        #expect(try wishes(["15", "14"], [TestMac(mac: "here", images: images), gone]) == [.macOS("15"), .macOS("14")])
        // One system for both Macs, but on another one the two wishes are two images.
        #expect(try wishes(["15", "15.6"], [TestMac(mac: "here", images: images), mini]).count == 1)
        #expect(try wishes(["15", "15.6"], [TestMac(mac: "here", images: images), TestMac(mac: "mini", images: [TestImage(name: "new", os: "15.7", accessibility: true)])]).count == 2)
    }

    /// Its wish goes to a Mac that had nothing to do any more.
    @Test func aMacThatIsGoneGivesItsWishBack() {
        let one = [TestImage(name: "a", os: "15", accessibility: true)], both = one + [TestImage(name: "b", os: "26", accessibility: true)], done = Locked([String]())
        let left = TestMac.handOut([.macOS("15"), .macOS("26")], to: [TestMac(mac: "studio", images: both), TestMac(mac: "mini", images: one)], check: { p in
            if p.mac == "studio" { usleep(100_000) }
            return p.mac != "studio"
        }) { at, place, _ in done.with { $0.append("\(at) \(place.mac!)") } }
        #expect(left == [1] && done.with { $0 } == ["0 mini"])
    }

    @Test func imagesOfTheFolder() throws {
        let h = TestHome()
        for (name, change) in [("good", { $0.os = "15.6"; $0.accessibility = true }), ("made-by-tests", { $0.prepared = PreparedMark(image: "good", name: "app", key: "k") }), ("half", { $0.needsSetup = true })] as [(String, (inout VMMeta) -> Void)] {
            var b = try h.add(.images, name); change(&b.meta); try b.save()
        }
        #expect(h.home.testImages().map(\.name) == ["good"])
    }

    @Test func placesTakeTurns() {
        let studio = [TestImage(name: "tahoe-ax", os: "26.2", accessibility: true), TestImage(name: "sequoia-studio", os: "15.6", accessibility: true)]
        let state = Locked((busy: [String: Int](), most: 0, done: [Int: String]()))
        TestMac.handOut([.macOS("15"), .macOS("26"), .macOS("13"), .macOS("15.5")], to: [TestMac(images: images), TestMac(mac: "studio", images: studio)]) { at, place, image in
            state.with { $0.busy[place.mac ?? "", default: 0] += 1; $0.most = max($0.most, $0.busy[place.mac ?? ""]!) }
            usleep(5000)
            state.with { $0.busy[place.mac ?? ""]! -= 1; $0.done[at] = "\(place.mac ?? "this"):\(image.name)" }
        }
        state.with {
            #expect($0.most == 1 && $0.done.count == 4)
            #expect($0.done[1] == "studio:tahoe-ax" && $0.done[2] == "this:ventura-ax" && $0.done[3] == "this:sequoia-old")
        }
        let none = Locked(0)
        TestMac.handOut([.macOS("15")], to: [TestMac(images: images)], while: { false }) { _, _, _ in none.with { $0 += 1 } }
        #expect(none.with { $0 } == 0)
    }
}
