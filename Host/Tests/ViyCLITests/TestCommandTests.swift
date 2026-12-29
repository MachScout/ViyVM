import Foundation
import Testing
@testable import ViyCore
@testable import viy

@Suite struct TestCommandTests {
    @Test func wordsBecomeSettings() throws {
        let c = try #require(try Viy.parseAsRoot(["test", "--package-path", "/nowhere/UITests", "--macos", "13, 15.6", "--retry", "1", "--filter", "Login", "--filter", "Editor", "--", "-c", "release"]) as? TestCommand)
        let s = try c.settings(URL(filePath: "/nowhere/UITests"))
        #expect(s.macos == ["13", "15.6"] && s.images == nil && s.retry == 1 && s.filter == ["Login", "Editor"] && s.skip == nil && s.options == ["-c", "release"])
        #expect(throws: (any Error).self) { try Viy.parseAsRoot(["test", "--macos", "13", "--images", "a"]) }
        #expect(throws: (any Error).self) { try Viy.parseAsRoot(["test", "UI", "--package-path", "UI"]) }
        let short = try #require(try Viy.parseAsRoot(["test", "UI", "--macos", "13", "--", "-x", "tests"]) as? TestCommand)
        #expect(short.folder == "UI" && short.options == ["-x", "tests"])
        #expect(Viy.helpMessage().contains("Run UI tests on several versions of macOS"))
    }

    @Test func linesForAPerson() {
        var s = SystemRun(image: "ventura-ax", os: "13.6")
        let bad = TestAttempt(outcome: .failed, issues: [TestIssue(text: "it broke", arguments: "\"uk\"", file: "Tests/A.swift", line: 7)])
        let t = TestResult(id: "UI.a()/A.swift:1:2", target: "UI", suites: [], name: "a()", outcome: .failed, seconds: 4.2, attempts: [bad])
        #expect(TestLines.text(.system(s)) == "\nmacOS 13.6 (ventura-ax)")
        #expect(TestLines.text(.over(s, t, label: "Login › a()")) == "  ✗ Login › a()  4.2 s\n      it broke (with \"uk\")\n      Tests/A.swift:7")
        s.mac = "studio"
        #expect(TestLines.text(.line(s, "ready")) == "  [macOS 13.6 (ventura-ax on studio)] ready")
    }
}
