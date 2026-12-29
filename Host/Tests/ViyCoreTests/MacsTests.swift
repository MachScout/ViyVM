import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

private func hint(_ body: () throws -> Void) -> String { do { try body(); return "" } catch { return (error as? ViyError)?.hint ?? "\(error)" } }

@Suite struct MacListTests {
    private let support = FileManager.default.temporaryDirectory.appending(path: "viy-macs-\(UUID().uuidString.prefix(8))")

    @Test func addedFoundAndRemoved() throws {
        defer { try? FileManager.default.removeItem(at: support) }
        #expect(Mac.all(support: support).isEmpty && hint { _ = try Mac.named("studio", support: support) }.contains("viy macs add studio"))
        try Mac.add(Mac(name: "studio", host: "me@studio.local"), support: support)
        try Mac.add(Mac(name: "mini", host: "mini", viy: "~/ViyVM.app/Contents/Helpers/viy"), support: support)
        #expect(code { try Mac.add(Mac(name: "Studio", host: "other"), support: support) } == .badRequest)
        #expect(Mac.all(support: support).map(\.name) == ["studio", "mini"] && hint { _ = try Mac.named("x", support: support) }.contains("studio, mini"))
        #expect(try Mac.split("studio/test-1", support: support) == (Mac(name: "studio", host: "me@studio.local"), "test-1"))
        #expect(try Mac.split("test-1", support: support) == (nil, "test-1"))
        #expect(code { _ = try Mac.split("nobody/test-1", support: support) } == .badRequest)
        for vm in ["x'\u{301}$(touch bad)'\u{301}", "", "a b", "-n", "a/b"] { #expect(code { _ = try Mac.split("studio/" + vm, support: support) } == .badRequest, "\(vm)") }
        #expect(try Mac.fromEnvironment(["VIY_MAC": "mini", "VIY_SUPPORT": support.path])?.host == "mini")
        #expect(try Mac.fromEnvironment(["VIY_MAC": ""]) == nil)
        try Mac.remove("studio", support: support); try Mac.remove("mini", support: support)
        #expect(Mac.all(support: support).isEmpty)
    }

    /// Whatever `ssh` could take for an option or a command.
    @Test(arguments: ["-oProxyCommand=x", "", "a b", "a;b", "$(x)", "a\nb", "a'b"]) func badHosts(host: String) { #expect(code { try Mac(name: "a", host: host).check() } == .badRequest) }
    @Test(arguments: ["a/b", "", "../x", "-a b", "a;b"]) func badNames(name: String) { #expect(code { try Mac(name: name, host: "h").check() } == .badRequest) }
    @Test(arguments: ["studio", "me@studio.local", "ssh://me@studio:2222", "[fe80::1%en0]", "10.0.0.2"]) func goodHosts(host: String) throws { try Mac(name: "a", host: host).check() }
    @Test func viyIsAWholePath() { #expect(code { try Mac(name: "a", host: "h", viy: "viy").check() } == .badRequest) }
}

@Suite struct SSHLinkTests {
    /// What comes to `viy` over there is what was given here, whichever shell the user has.
    @Test(arguments: ["/bin/sh", "/bin/zsh", "/bin/bash", "/bin/tcsh"]) func wordsArriveAsTheyAre(shell: String) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "viy 'q' \(UUID().uuidString.prefix(8))"), viy = folder.appending(path: "viy")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("#!/bin/sh\n[ \"$1\" = --version ] && { echo \(viyVersion); exit; }\nprintf '%s\\0' \"$VIY_CLIENT\" \"${VIY_MAC-none}\" \"$@\"\n".utf8).write(to: viy)
        chmod(viy.path, 0o755)
        let words = ["exec", "a b", "it's", "'; touch \(folder.path)/bad; '", "$(touch bad)", "`x`", "\\", "\"", "!!", "~", "*", "", "-n", "Grüße, 世界", "two\nlines", "x'\u{301}$(touch bad)'\u{301}", "'\u{200D}; touch bad; '\u{FE0F}", "%d", "#", "a=b"]
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: shell); p.arguments = ["-c", SSHLink.wrapped(SSHLink(Mac(name: "a", host: "h", viy: viy.path), client: "mcp-'1").script(words))]
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": folder.path, "VIY_MAC": "loop"]; p.standardOutput = out; p.currentDirectoryURL = folder
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        let began = try #require(SSHLink.beginning(data))
        #expect(began.line == "viy-far ok")
        #expect(data.dropFirst(began.length).split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) } == ["mcp-'1", "none"] + words)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["viy"])
    }

    @Test func theBeginningIsFoundBehindAnyGreeting() {
        #expect(SSHLink.beginning(Data("Hello viy-far x\nviy-far ok\n[]".utf8)).map { ($0.line, $0.length) }! == ("viy-far ok", 27))
        #expect(SSHLink.beginning(Data("Hello\nviy-far ok".utf8)) == nil)
    }

    /// The texts are those of OpenSSH 10.
    @Test(arguments: [
        ("ssh: Could not resolve hostname x: nodename nor servname provided, or not known", "There is no Mac called h"), ("ssh: connect to host x port 22: Connection refused", "does not take ssh"),
        ("ssh: connect to host x port 22: Operation timed out", "not reachable"), ("me@x: Permission denied (publickey,password).", "without a password"),
        ("No ED25519 host key is known for x and you have requested strict checking.\nHost key verification failed.", "does not know studio"),
        ("@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @\nHost key verification failed.", "another key than before"), ("something new", "something new"),
    ]) func whatSSHSaysIsExplained(text: String, part: String) {
        let e = SSHLink(Mac(name: "studio", host: "h")).explained(text)
        #expect(e.code == .macUnavailable && e.message.contains(part) && e.hint != nil, "\(e)")
    }

    @Test func errorsAreFoundBehindOtherLines() {
        #expect(SSHLink.error(in: "a warning\n{\"error\":{\"code\":\"vm_in_use\",\"message\":\"m\"}}\n")?.code == .vmInUse)
        #expect(SSHLink.error(in: "no json") == nil)
    }

    @Test func pathsOfSocketsAreShort() {
        let l = SSHLink(Mac(name: String(repeating: "n", count: 64), host: String(repeating: "h", count: 200)))
        // ssh makes that of the connection under a longer name first.
        #expect(l.folder.appending(path: l.tag).path.utf8.count + 17 <= 103 && l.folder.appending(path: "\(l.tag)-\(SSHLink.hash(["x"])).sock").path.utf8.count <= 103)
    }

    @Test func allAreAskedInOrder() { #expect(parallel(Array(0..<20)) { $0 * 2 } == (0..<20).map { $0 * 2 } && parallel([Int]()) { $0 }.isEmpty) }
}

@Suite struct FarPlaceTests {
    private let t = TestHome()

    @Test func onlyItsOwnPlacesAreCleared() throws {
        let place = try FarPlaces.make(t.home, recordings: false), films = try FarPlaces.make(t.home, recordings: true), film = films.appending(path: "a.mov"), other = films.appending(path: "a.txt")
        for f in [film, other] { try Data().write(to: f) }
        let vm = try t.add(.vms, "a")
        for bad in [vm.url.path, films.path, other.path, t.home.url.path, place.deletingLastPathComponent().path, place.path + "/../../far", place.path + "/x"] { #expect(code { try FarPlaces.clear(bad, t.home) } == .badRequest, "\(bad)") }
        try FarPlaces.clear(place.path, t.home); try FarPlaces.clear(film.path, t.home)
        #expect(!FileManager.default.fileExists(atPath: place.path) && !FileManager.default.fileExists(atPath: film.path) && FileManager.default.fileExists(atPath: other.path))
    }

    @Test func oldOnesAreSwept() throws {
        let place = try FarPlaces.make(t.home, recordings: false)
        FarPlaces.sweep(t.home); #expect(FileManager.default.fileExists(atPath: place.path))
        FarPlaces.sweep(t.home, now: Date().addingTimeInterval(3 * 86_400)); #expect(!FileManager.default.fileExists(atPath: place.path))
    }
}

@Suite struct TestDeskTests {
    private let t = TestHome()

    @Test func ownMachinesOnly() throws {
        try t.add(.images, "img"); try t.add(.vms, "mine")
        let desk = TestDesk(t.home) { _, _ in }
        try _ = desk.perform(.clone(image: "img", name: "test-a", base: "img"))
        #expect(try t.home.open(.vms, "test-a").meta.testOwner == .current && t.home.open(.vms, "test-a").meta.macAccount == "macos:img")
        #expect(code { _ = try desk.perform(.remove(name: "mine")) } == .badRequest && code { _ = try desk.perform(.keep(name: "mine")) } == .badRequest)
        #expect(code { _ = try desk.perform(.deleteImage(name: "img")) } == .badRequest)
        var made = try t.add(.images, "prepared-n")
        made.meta.prepared = PreparedMark(image: "img", name: "n", key: "k"); try made.save()
        let images: [TestImage] = try desk.perform(.images).decode()
        #expect(images.map(\.name).sorted() == ["img", "prepared-n"] && images.first { $0.name == "prepared-n" }?.prepared?.key == "k")
        try _ = desk.perform(.deleteImage(name: "prepared-n")); try _ = desk.perform(.remove(name: "test-a"))
        #expect(t.home.names(.vms) == ["mine"] && t.home.names(.images) == ["img"])
    }

    @Test func oneHoldsTheLock() throws {
        let a = TestDesk(t.home) { _, _ in }, b = TestDesk(t.home) { _, _ in }
        #expect(try a.perform(.lock) == .bool(true) && a.perform(.lock) == .bool(true) && b.perform(.lock) == .bool(false))
        try _ = a.perform(.unlock); #expect(try b.perform(.lock) == .bool(true))
    }

    @Test func theDeadAreSweptAway() throws {
        var b = try t.add(.vms, "test-old"); try t.add(.vms, "test-of-a-person")
        b.meta.testOwner = try JSONDecoder().decode(ProcessMark.self, from: Data(#"{"pid":1,"started":1}"#.utf8)); try b.save()
        let said: [String] = try TestDesk(t.home) { _, _ in }.perform(.sweep).decode()
        #expect(said.count == 1 && said[0].contains("test-old") && t.home.names(.vms) == ["test-of-a-person"])
    }
}

@Suite struct LoginSessionTests {
    @Test func theJobGetsOnlyWhatIsOurs() throws {
        let j = LoginSession.job("l", URL(filePath: "/x/viy"), URL(filePath: "/h/run"), environment: ["VIY_HOME": "/h", "SECRET": "s", "VIY_SESSION": "none"])
        #expect(j["EnvironmentVariables"] as? [String: String] == ["VIY_HOME": "/h", "VIY_SESSION": "here"] && j["ProgramArguments"] as? [String] == ["/x/viy", "macs", "in-session", "/h/run"])
        // It has to be one that launchd can read.
        #expect(PropertyListSerialization.propertyList(j, isValidFor: .xml))
    }

    /// VMs often lie on an external disk. launchd answered "Input/output error" to a job there, on macOS 27.4.
    @Test func theJobLiesOnADiskThatKnowsOwners() {
        let place = LoginSession.Desk().job.deletingLastPathComponent().deletingLastPathComponent()
        var s = statfs()
        #expect(statfs(place.path, &s) == 0 && s.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) == 0 && place.path == FileManager.default.temporaryDirectory.path)
    }

    /// `viy start` waited for eleven minutes for an answer at a locked screen, and then said only that it did not end as it should.
    @Test func aQuestionAtTheScreenIsToldAtOnce() throws {
        let t = TestHome(), question = Unanswered(), desk = LoginSession.Desk(url: t.home.url.appending(path: "desk"))
        try FileManager.default.createDirectory(at: desk.url, withIntermediateDirectories: true)
        try JSONEncoder().encode(["a word"]).write(to: desk.words)
        func ask(_ home: Home) throws -> (status: Int32, out: Data, errors: Data) {
            try LoginSession.serve(desk.url, executable: URL(filePath: "/bin/echo"), home: home, patience: 0.2)
            return try LoginSession.answer(desk, limit: 30)
        }
        let began = Date()
        #expect { _ = try ask(Home(url: t.home.url, folders: [question.url])) } throws: { ($0 as? ViyError)?.message.contains(question.url.path) == true }
        #expect(Date().timeIntervalSince(began) < 10 && !FileManager.default.fileExists(atPath: desk.out.path), "the command was started all the same")
        let r = try ask(t.home)
        #expect(r.status == 0 && r.out == Data("a word\n".utf8) && r.errors.isEmpty)
    }
}
