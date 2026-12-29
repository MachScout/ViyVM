import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

/// Every answer here is made up: no test looks at this Mac.
@Suite struct DoctorTests {
    let t = TestHome()
    private var home: Home { t.home }

    private func volume(_ gb: Int = 500, _ format: String = "apfs") -> @Sendable (URL) -> MacReadings.Volume? {
        { FileManager.default.fileExists(atPath: $0.path) ? .init(format: format, free: gb * 1_000_000_000, id: 1) : nil }
    }
    private func image(_ name: String, tools: String? = viyVersion, accessibility: Bool? = true, _ change: (inout VMMeta) -> Void = { _ in }) throws {
        var b = try t.add(.images, name); b.meta.toolsVersion = tools; b.meta.accessibility = accessibility; change(&b.meta); try b.save()
    }
    /// An application with a `viy` in it.
    private func program(_ place: String = "ViyVM.app") throws -> MacReadings.Program {
        let app = home.url.appending(path: place), viy = app.appending(path: "Contents/Helpers/viy")
        try FileManager.default.createDirectory(at: viy.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: viy.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        return .init(app: app, command: viy, missing: [], mayRunVMs: true, damage: nil)
    }

    // MARK: Running the checks

    @Test func oneThatFailsOrHangsDoesNotStopTheOthers() {
        struct Broken: Error {}
        let never = DispatchSemaphore(value: 0), began = Date()
        let c = Checkup([Check("a") { throw Broken() }, Check("b") { never.wait(); return [] }, Check("c") { [Finding("c", .fine, "Good."), Finding("c", .advice, "Low.", "Do it.")] }], limit: 0.3)
        never.signal()
        #expect(c.findings.map(\.name) == ["a", "b", "c", "c"] && c.findings.map(\.state) == [.unknown, .unknown, .fine, .advice])
        #expect(c.findings[1].text.contains("no answer"))
        #expect(c.ready && Date().timeIntervalSince(began) < 5, "what is not known is no problem")
    }

    @Test func onlyAProblemMeansNotReady() throws {
        func up(_ s: Finding.State) -> Checkup { Checkup([Check("a") { [Finding("a", s, "Text.", "Do it.")] }]) }
        #expect(up(.fine).ready && up(.advice).ready && up(.unknown).ready && !up(.problem).ready)
        #expect(up(.problem).lines == ["PROBLEM    a  Text.", "              → Do it.", "", "1 problem."])
        #expect(up(.advice).lines.last == "This Mac is ready for ViyVM; 1 with advice.")
        let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(up(.problem)))
        #expect(json["ready"]?.bool == false && json["version"]?.string == viyVersion)
        guard case .array(let all)? = json["findings"] else { Issue.record("no findings"); return }
        #expect(all.map { $0["state"]?.string } == ["problem"] && all[0]["advice"]?.string == "Do it.")
    }

    /// A Mac on which all is well, through the same door as the command.
    @Test func aGoodMac() throws {
        try image("sequoia")
        let p = try program(), bin = p.command.deletingLastPathComponent().path, user = home.url.appending(path: "user")
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        try Data(#"{"mcpServers": {"viy": {"command": "\#(p.command.path)", "args": ["mcp"]}}}"#.utf8).write(to: user.appending(path: ".claude.json"))
        let mac = MacReadings(hardware: { .init(chip: "Apple M1", appleSilicon: true, canRunVMs: true, macOS: "27.4") }, volume: volume(), program: { p }, machines: { 0 }, stoppedBuilds: { [] },
                              accounts: { ["macos": ["login", "password"]] }, power: { .init(sleep: 0, displaySleep: 0) }, screenLock: { .off }, screenSaver: { 0 },
                              swift: { "Apple Swift version 6.4 (swiftlang-6.4.0.34.1)" }, installed: { .init(app: p.app!, version: viyVersion) }, environment: ["PATH": bin], user: user)
        let c = Checkup(Checkup.all(home, mac), limit: 60)
        #expect(c.findings.filter { $0.state != .fine } == [] && c.ready)
        // With its disk away nothing is told about the folder, above all not that it has no images.
        let away = Checkup(Checkup.all(Home(url: URL(filePath: "/Volumes/viy-none/VMs")), mac), limit: 60)
        #expect(away.findings.filter { $0.state != .fine }.map(\.name) == ["folder", "space", "leftovers", "images", "accounts"] && away.findings.count { $0.state == .problem } == 1)
        #expect(c.findings.map(\.name) == ["mac", "folder", "space", "app", "command", "places", "leftovers", "images", "accounts", "sleep", "lock", "swift", "tests", "agents"])
    }

    // MARK: The Mac and its disks

    @Test(arguments: [(true, true, "27.4", Finding.State.fine), (true, true, "15.6", .advice), (true, true, "14.6", .problem), (true, false, "27.4", .problem), (false, false, "15.0", .problem)])
    func theMac(_ silicon: Bool, _ vms: Bool, _ os: String, _ state: Finding.State) {
        let f = Checkup.hardware(.init(chip: "Chip", appleSilicon: silicon, canRunVMs: vms, macOS: os))
        #expect(f.state == state && (f.advice == nil) == (state == .fine))
    }

    @Test func theFolderWithTheVMs() throws {
        #expect(Checkup.folders(home, volume()).map(\.state) == [.fine])
        let exfat = Checkup.folders(home, volume(500, "exfat"))
        #expect(exfat.map(\.state) == [.problem] && exfat[0].text.contains("exfat"))
        let gone = Checkup.folders(Home(url: URL(filePath: "/Volumes/viy-none/VMs")), volume())
        #expect(gone.map(\.state) == [.problem] && gone[0].advice?.hasPrefix("Connect its disk") == true)
        #expect(Checkup.folders(Home(url: Home.defaultURL.appending(path: "none")), volume())[0].advice?.hasPrefix("Make the folder") == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: home.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.url.path) }
        #expect(Checkup.folders(home, volume())[0].text.contains("may not write"))
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: home.url.path)
        #expect(Checkup.folders(home, volume()).map(\.state) == [.problem] && Checkup.folders(home, volume())[0].text.contains("can't be read"))
    }

    /// The VMs in the main folder work without it, so this is no problem.
    @Test func aFolderOnADiskThatIsNotConnected() {
        let f = Checkup.folders(Home(url: home.url, folders: [URL(filePath: "/Volumes/viy none/VMs")]), volume())
        #expect(f.map(\.state) == [.fine, .advice] && f[1].advice?.hasSuffix("viy config folders remove '/Volumes/viy none/VMs'") == true)
    }

    @Test func freeSpace() throws {
        func state(_ gb: Int) -> Finding.State? { Checkup.space(home, volume(gb)).first?.state }
        #expect([500, 60, 30, 3].map(state) == [.fine, .advice, .problem, .problem], "before the first image")
        try image("a")
        #expect([500, 60, 30, 15, 3].map(state) == [.fine, .fine, .fine, .advice, .problem], "with an image")
        #expect(Checkup.space(Home(url: home.url.appending(path: "not/yet")), volume(500))[0].state == .fine)
        #expect(Checkup.space(home, { _ in nil })[0].state == .unknown)
    }

    // MARK: The program

    @Test func theApplication() throws {
        var p = try program()
        #expect(Checkup.app(p)[0].state == .fine)
        p.damage = "a sealed resource is missing"; #expect(Checkup.app(p)[0].text.contains("a sealed resource is missing") && Checkup.app(p)[0].state == .problem); p.damage = nil
        p.missing = ["viy-ocr"]; #expect(Checkup.app(p)[0].text.contains("viy-ocr")); p.missing = []
        p.mayRunVMs = false; #expect(Checkup.app(p)[0].state == .problem)
        p.app = nil; #expect(Checkup.app(p)[0].advice == "Build it with scripts/build.sh.")
        let away = try program("AppTranslocation/1234/d/ViyVM.app")
        #expect(Checkup.app(away)[0].state == .problem && Checkup.app(away)[0].advice?.contains("/Applications") == true)
        // A path that is gone tomorrow is never given to others.
        #expect(Checkup.command(away, "").advice?.contains("ln -sf /Applications/ViyVM.app/Contents/Helpers/viy /usr") == true)
    }

    @Test func theWordViyInTerminal() throws {
        let p = try program("My Apps/ViyVM.app"), other = try program("Old.app"), bin = home.url.appending(path: "bin"), link = bin.appending(path: "viy"), files = FileManager.default
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        let path = "/viy-none:\(bin.path)"
        #expect(Checkup.command(p, path).state == .advice && Checkup.command(p, path).advice?.contains("'\(p.command.path)'") == true)
        try files.createSymbolicLink(at: link, withDestinationURL: p.command)
        #expect(Checkup.command(p, path).state == .fine)
        #expect(Checkup.command(other, path).state == .advice)
        try files.removeItem(at: p.command)
        let dead = Checkup.command(other, path)
        #expect(dead.state == .problem && dead.advice?.hasSuffix(link.path) == true)
    }

    // MARK: VMs and images

    @Test func placesForVMs() throws {
        #expect(Checkup.places(home, 0).state == .fine && Checkup.places(home, 1).text.contains("another program"))
        #expect(Checkup.places(home, 2).state == .advice)
        let a = try t.add(.vms, "a"), b = try t.add(.vms, "b"), locks = try [a, b].map { try VMLock($0.url, .exclusive) }
        RunRecord(state: .guestReady).write(a.url); RunRecord(state: .stopped).write(b.url)
        #expect(Checkup.places(home, 1).text == "One VM runs now, a, and one more can start.")
        // The other one may have Linux, and then a place is free.
        let mixed = Checkup.places(home, 2)
        #expect(mixed.state == .advice && mixed.text.contains("among them a.") && !mixed.text.contains("no other can start") && mixed.advice?.hasSuffix("or: viy stop a") == true)
        RunRecord(state: .running).write(b.url)
        let full = Checkup.places(home, 3)
        #expect(full.text.contains("so no other can start") && full.advice == "Stop one first: viy stop a")
        locks.forEach { $0.release() }
        // A program that another test starts at this moment may hold a copy of the lock until it runs.
        for _ in 0..<200 where VMLock.isHeld(a.url) || VMLock.isHeld(b.url) { usleep(10_000) }
        #expect(Checkup.places(home, 0).text.contains("none runs"))
    }

    @Test func whatWasLeftBehind() throws {
        try t.add(.vms, "calm")
        #expect(Checkup.leftovers(home, []).map(\.state) == [.fine])
        let crashed = try t.add(.vms, "crashed"); RunRecord(state: .running).write(crashed.url)
        var tested = try t.add(.vms, "tested"); tested.meta.testOwner = .current; tested.meta.testOwner?.started = 1; try tested.save()
        let half = home.folder(.images).appending(path: ".partial-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: half, withIntermediateDirectories: true); try Data(count: 5000).write(to: half.appending(path: "disk.img"))
        let f = Checkup.leftovers(home, [.init(name: "sequoia", command: "viy image build")])
        #expect(f.map(\.state) == [.advice, .advice, .advice, .advice])
        #expect(f[0].advice == "Go on: viy image build sequoia --continue. Give it up: viy image build sequoia --discard")
        #expect(f[1].text.contains(" crashed ") && f[2].text.contains("tested") && f[3].text.contains(home.folder(.images).path))
        // A copy that is being made is no leftover, and nothing was cleaned up by looking.
        let working = try VMLock(half, .shared); #expect(Checkup.leftovers(home, []).count == 2); working.release()
        #expect(FileManager.default.fileExists(atPath: half.appending(path: "disk.img").path))
    }

    @Test func aPullThatWasInterrupted() throws {
        let left = home.folder(.images).appending(path: ".pull-0123456789abcdef")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true); try Data(count: 5000).write(to: left.appending(path: "disk.img"))
        let f = Checkup.leftovers(home, [])
        #expect(f.map(\.state) == [.advice] && f[0].text.contains("A pull of an image was interrupted") && f[0].advice?.contains("viy image pull") == true)
        // One that goes on now is no leftover.
        let working = try VMLock(left, .exclusive); #expect(Checkup.leftovers(home, []).map(\.state) == [.fine]); working.release()
    }

    @Test func aRunnerThatNobodyCanReach() throws {
        let vm = try t.add(.vms, "a"), lock = try VMLock(vm.url, .exclusive), path = try home.socketURL("a").path
        defer { lock.release() }
        RunRecord(state: .starting).write(vm.url)
        #expect(Checkup.leftovers(home, []).map(\.state) == [.fine], "it has no socket yet")
        RunRecord(state: .running).write(vm.url)
        let lost = Checkup.leftovers(home, [])
        #expect(lost.map(\.state) == [.problem] && lost[0].advice?.hasSuffix("kill \(getpid())") == true)
        let listener = try UnixSocket.listen(path); defer { close(listener); unlink(path) }
        #expect(Checkup.leftovers(home, []).map(\.state) == [.fine])
    }

    @Test func imagesAndWhatIsInThem() throws {
        #expect(Checkup.images(home).map(\.state) == [.advice] && Checkup.images(home)[0].advice?.contains("viy image build") == true)
        try image("good"); try image("mine", tools: "0.0.9") { $0.prepared = PreparedMark(image: "good", name: "x", key: "k") }
        #expect(Checkup.images(home).map(\.state) == [.fine])
        try image("old", tools: "0.0.9"); try image("shut", accessibility: false); try image("bare", tools: nil, accessibility: nil); try image("silent", accessibility: nil)
        let f = Checkup.images(home)
        #expect(f.map(\.state) == [.advice, .advice, .unknown, .unknown])
        #expect(f[0].text.hasSuffix(" in old.") && f[1].text.contains("from shut:") && f[2].text.hasSuffix(" in bare.") && f[3].text.hasSuffix(" in silent."))
        try Data("{".utf8).write(to: home.folder(.images).appending(path: "good/config.json"))
        #expect(Checkup.images(home)[0] == Finding("images", .problem, "These images can't be read: good.", "See why: viy list"))
        #expect(Checkup.older("0.9.0", than: "0.10.0") && !Checkup.older("0.2.0", than: "0.2.0"))
    }

    @Test func accountsOfTheImages() throws {
        func found(_ known: [String: Set<String>]) throws -> Finding { try Checkup.accounts(home) { known } }
        #expect(try found([:]).state == .fine)
        try image("sequoia") { $0.origin = "macOS 15.6.1 (24G90)" }; try image("ventura") { $0.macAccount = "named" }
        let none = try found(["mail": ["password"]])
        #expect(none.state == .advice && none.text.contains("sequoia, ventura") && none.advice?.hasPrefix("viy credentials set macos:sequoia ") == true)
        #expect(try found(["macos:sequoia": ["login", "password"], "named": []]).state == .fine)
        #expect(try found(["macos": ["login"]]).state == .advice, "an account without a password")
        #expect(try found(["macos": ["login", "password"]]).state == .fine)
        let locked = try Checkup.accounts(home) { throw ViyError(.keychainUnavailable, "It is locked.") }
        #expect(locked.state == .unknown && locked.text.hasSuffix("It is locked."))
    }

    // MARK: A Mac that runs tests

    /// As `pmset -g` prints it on macOS 27.4.
    private let pmset = """
        System-wide power settings:
         SleepDisabled\t\t0
        Currently in use:
         standby              1
         Sleep On Power Button 1
         hibernatefile        /var/vm/sleepimage
         disksleep            10
         sleep                1 (sleep prevented by powerd)
         displaysleep         10 (display sleep prevented by Safari)
        """

    @Test func sleepAndLock() {
        let p = MacReadings.power(pmset)
        #expect(p == .init(sleep: 1, displaySleep: 10) && MacReadings.power("") == .init())
        #expect([p, .init(sleep: 0), .init()].map { Checkup.sleep($0).state } == [.advice, .fine, .unknown])
        #expect(MacReadings.screenLock("2026-12-25 18:57:51.296 sysadminctl[36885:5467127] screenLock delay is immediate\n") == .after(seconds: 0))
        #expect(MacReadings.screenLock("sysadminctl[1:2] screenLock delay is 300 seconds") == .after(seconds: 300) && MacReadings.screenLock("sysadminctl[1:2] screenLock is off") == .off)
        #expect(MacReadings.screenLock("something new") == nil)
        #expect(Checkup.lock(.off, p, 300).state == .fine && Checkup.lock(.now, p, 0).text.contains("is locked"))
        #expect(Checkup.lock(.after(seconds: 0), p, 300).text.contains("for 5 min") && Checkup.lock(.after(seconds: 0), p, 0).text.contains("for 10 min"))
        #expect(Checkup.lock(.after(seconds: 0), .init(displaySleep: 0), 0).state == .fine && Checkup.lock(.after(seconds: 0), .init(), 0).state == .unknown)
    }

    @Test func aProgramThatHangsIsEnded() {
        let began = Date()
        #expect(code { _ = try MacReadings.output("/bin/sleep", ["30"], limit: 0.2) } == .timeout)
        #expect(code { _ = try MacReadings.output("/usr/bin/false", []) } == .internalError)
        #expect(Date().timeIntervalSince(began) < 10)
    }

    @Test func swiftForTests() {
        #expect(["swift-driver version: 1.168.6 Apple Swift version 6.4 (swiftlang-6.4.0.34.1 clang-2100.3.34.1)", "Apple Swift version 6.1.2 (x)", "hello", nil].map { Checkup.swift($0).state } == [.fine, .advice, .unknown, .advice])
    }

    @Test func theApplicationThatViyTestTakes() throws {
        let app = try #require(try program().app)
        #expect(Checkup.tests(.init(app: app, version: viyVersion), [:]).state == .fine)
        #expect(Checkup.tests(.init(app: app, version: "0.0.9"), [:]).text.contains("0.0.9"))
        #expect(Checkup.tests(.init(app: home.url, version: viyVersion), [:]).state == .advice && Checkup.tests(nil, [:]).state == .advice)
        #expect(Checkup.tests(.init(app: app, version: viyVersion), ["VIY_APP": "/viy-none/ViyVM.app"]).state == .problem)
    }

    // MARK: Agents

    @Test func onlyTheOwnEntryIsTaken() throws {
        let json = #"{"oauth": "private-1", "mcpServers": {"other": {"command": "private-2"}, "viy": {"type": "stdio", "command": "/a/viy", "args": ["mcp"], "env": {"KEY": "private-3"}}}, "projects": {"/private-4": {"mcpServers": {"viy": {"command": "viy", "args": []}}}, "/private-5": {}}}"#
        let e = try #require(AgentEntry.claude(Data(json.utf8)))
        #expect(e == [AgentEntry(command: "/a/viy", arguments: ["mcp"]), AgentEntry(command: "viy", arguments: [], inProject: true)])
        #expect(!"\(e)".contains("private") && AgentEntry.claude(Data("{".utf8)) == nil && AgentEntry.claude(Data("{}".utf8)) == [])
    }

    @Test func codexKeepsItInTOML() {
        let toml = """
            model = "x" # [mcp_servers.viy]
            [mcp_servers.other]
            command = "private"
            [mcp_servers.viy]
            command = "/My \\"Apps\\"/viy"
            args = [
              "mcp", # a word with ]
            ]
            [mcp_servers.viy.env]
            command = "private"
            """
        #expect(AgentEntry.codex(toml) == [AgentEntry(command: #"/My "Apps"/viy"#, arguments: ["mcp"])])
        #expect(AgentEntry.codex("[mcp_servers.'viy']\ncommand = '/a/viy'\nargs = ['mcp', '--x']\n") == [AgentEntry(command: "/a/viy", arguments: ["mcp", "--x"])])
        #expect(AgentEntry.codex("[mcp_servers.viy2]\ncommand = \"x\"") == [])
    }

    @Test func agentsAndTheirPath() throws {
        let p = try program(), other = try program("Old.app"), claude = home.url.appending(path: ".claude.json"), codex = home.url.appending(path: ".codex/config.toml")
        func look() -> [Finding] { Checkup.agents(p, [:], home.url) }
        func write(_ command: String, _ word: String = "mcp") throws { try Data(#"{"secret": "private", "mcpServers": {"viy": {"command": "\#(command)", "args": ["\#(word)"]}}}"#.utf8).write(to: claude) }
        #expect(look().map(\.state) == [.fine])
        try Data("{}".utf8).write(to: claude)
        #expect(look().map(\.state) == [.advice] && look()[0].advice?.hasSuffix("claude mcp add --scope user viy -- \(p.command.path) mcp") == true)
        try write("/viy-none/viy")
        #expect(look().map(\.state) == [.problem] && look()[0].text.contains("/viy-none/viy") && !"\(look())".contains("private"))
        try write(p.command.path, "list"); #expect(look().map(\.state) == [.problem])
        try write(other.command.path); #expect(look().map(\.state) == [.advice])
        try write(p.command.path); #expect(look().map(\.state) == [.fine])
        try FileManager.default.createDirectory(at: codex.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "[mcp_servers.viy]\ncommand = \"\(p.command.path)\"\nargs = [\"mcp\"]\n".write(to: codex, atomically: true, encoding: .utf8)
        #expect(look().map(\.text) == ["Claude Code starts this viy.", "Codex starts this viy."])
        try Data("[".utf8).write(to: claude); #expect(look().map(\.state) == [.unknown, .fine])
    }
}
