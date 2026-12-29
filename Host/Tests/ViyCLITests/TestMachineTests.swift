import Foundation
import Testing
@testable import ViyCore
import ViyProtocol
@testable import viy

private final class Marker {}

@Suite struct TestMachineTests {
    /// A home with one image, removed at the end.
    private final class Place {
        let home = Home(url: FileManager.default.temporaryDirectory.appending(path: "viy-tm-\(UUID().uuidString.prefix(8))"))
        init() throws { try add(.images, "sequoia") { $0.os = "15.6" } }
        deinit { try? FileManager.default.removeItem(at: home.url) }
        func add(_ kind: Home.Kind, _ name: String, _ change: (inout VMMeta) -> Void = { _ in }) throws {
            let url = home.folder(kind).appending(path: name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for file in ["disk.img", "nvram.bin"] { try Data(file.utf8).write(to: url.appending(path: file)) }
            var meta = VMMeta(); change(&meta)
            try VMBundle(url: url, config: VMConfig(hardwareModel: MachineIdentity.v1Model(), machineIdentifier: MachineIdentity.identifier(ecid: 1), macAddress: "02:00:00:00:00:01", cpuCount: 4, cpuCountMin: 2, memorySize: 8 << 30, memorySizeMin: 4 << 30), meta: meta).save()
        }
        /// A process that has ended.
        func dead() throws -> ProcessMark {
            let p = Process(); p.executableURL = URL(filePath: "/bin/cat"); p.standardInput = Pipe()
            try p.run()
            let mark = try #require(ProcessMark(pid: p.processIdentifier))
            p.terminate(); p.waitUntilExit()
            return mark
        }
    }

    @Test func aCopyBelongsToTheProcessOfTheTests() throws {
        let p = try Place()
        let socket = try TestMachineCommand.Make.make(p.home, "sequoia", "test-a", owner: getpid(), base: "called")
        let meta = try p.home.open(.vms, "test-a").meta
        #expect(try socket == p.home.socketURL("test-a"))
        #expect(meta.testOwner == .current && meta.macAccount == "macos:called")
        let look = TestMachineCommand.Look.look(p.home), stamp = try TestImage(p.home.open(.images, "sequoia")).stamp
        #expect(look == .init(lock: p.home.url.appending(path: "run/tests.lock").path, images: [.init(name: "sequoia", os: "15.6", stamp: stamp)], running: [], locked: look.locked) && stamp.count == 3)
        #expect(throws: ViyError.self) { try TestMachineCommand.Make.make(p.home, "test-a", "test-b", owner: getpid(), base: "x") }
        try TestMachineCommand.remove("test-a", p.home)
        #expect(p.home.names(.vms).isEmpty)
    }

    @Test func onlyMachinesOfGoneTestsAreSwept() throws {
        let p = try Place(), dead = try p.dead()
        try p.add(.vms, "test-old") { $0.testOwner = dead }; try p.add(.vms, "test-now") { $0.testOwner = .current }; try p.add(.vms, "test-of-a-person")
        var said: [String] = []
        p.home.sweepTestVMs { said.append($0) }
        #expect(said == ["removed test-old, whose tests are gone"])
        #expect(p.home.names(.vms) == ["test-now", "test-of-a-person"])
        // A VM without the mark is never touched.
        #expect(throws: ViyError.self) { try TestMachineCommand.remove("test-of-a-person", p.home) }
    }

    @Test func aPreparedImageIsKnownByItsKey() throws {
        let p = try Place(), mark = PreparedMark(image: "sequoia", name: "probe", key: "1")
        try p.add(.vms, "test-a") { $0.testOwner = .current }; try p.add(.images, "prepared-probe-1.new")
        try TestMachineCommand.Prepare.make(p.home, "test-a", "prepared-probe-1", mark)
        #expect(try TestMachineCommand.Prepared.look(p.home, mark) == .init(image: "prepared-probe-1"))
        #expect(try p.home.open(.images, "prepared-probe-1").meta.testOwner == nil)
        #expect(try TestMachineCommand.Prepared.look(p.home, .init(image: "sequoia", name: "other", key: "2")) == .init())
        #expect(try TestMachineCommand.Prepared.look(p.home, .init(image: "sequoia", name: "probe", key: "2")) == .init(outdated: ["prepared-probe-1"]))
        #expect(p.home.names(.images) == ["sequoia"])
    }

    /// One of the same image and conditions is the same for ViyTest; others are kept apart.
    @Test func aSavedDesktopIsFoundByWhatItIsFor() throws {
        let p = try Place()
        func desktop(_ more: String...) throws -> TestMachineCommand.Ready { try #require(try Viy.parseAsRoot(["test-machine", "ready", "sequoia", "--base", "sequoia"] + more) as? TestMachineCommand.Ready) }
        func look(_ c: TestMachineCommand.Ready) throws -> TestMachineCommand.Ready.Answer { try TestMachineCommand.Ready.look(p.home, c.desktop.image, c.desktop.mark(p.home)) }
        let dark = try desktop("--net", "--condition", #"{"language": "uk", "restart": true}"#, "--condition", #"{"appearance": "dark"}"#), mark = try dark.desktop.mark(p.home)
        #expect(mark.use == "network control, language=uk restart, appearance=dark" && mark.tests == true)
        let none = try look(dark)
        #expect(none.image == nil && none.name == "ready-sequoia-\(mark.key.prefix(8))" && none.gone.isEmpty)

        func save(_ name: String, _ m: ReadyMark) throws {
            try p.add(.images, name) { $0.ready = m }
            try Data("state".utf8).write(to: p.home.folder(.images).appending(path: name).appending(path: "state.vzvmsave"))
        }
        var old = mark; old.key = "old"
        try save("ready-old", old)
        #expect(try look(dark).gone == ["the saved desktop ready-old is out of date, deleting it"] && !p.home.names(.images).contains("ready-old"))
        try save(none.name, mark)
        #expect(try p.home.open(.images, none.name).savedAt != nil)
        #expect(try look(dark).image == none.name)
        #expect(try look(desktop()).image == nil && look(desktop("--called", "probe")).name != none.name)

        #expect(throws: ViyError.self) { try TestMachineCommand.Discard.discard("sequoia", p.home) }
        try TestMachineCommand.Discard.discard(none.name, p.home)
        #expect(p.home.names(.images) == ["sequoia"])
    }

    @Test func questionsAreAnswered() throws {
        let p = try Place(), app = p.home.url.appending(path: "releases/Notes.app"), archives = Archives(folder: p.home.url.appending(path: "unpacked"))
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.notes", "CFBundleShortVersionString": "1.0"], format: .xml, options: 0).write(to: app.appending(path: "Contents/Info.plist"))
        func ask(_ text: String) throws -> JSONValue { try JSONDecoder().decode(TestQuestion.self, from: Data(text.utf8)).answer(archives) }
        let all = try ask(#"{"versions": {"path": "\#(app.deletingLastPathComponent().path)", "ids": [], "all": true}}"#), one = try #require(try all["versions"]?.decode([JSONValue].self).first)
        #expect(one["id"]?.string == "com.example.notes" && one["path"]?.string == "/Applications/Notes.app" && all["said"] == .array([]))
        let version = String(decoding: try JSONEncoder().encode(one), as: UTF8.self)
        #expect(try ask(#"{"installed": {"version": \#(version), "path": "/Applications/Notes.app", "look": ""}}"#) == .null)
        #expect(try ask(#"{"installed": {"version": \#(version), "path": "/Applications/Notes.app", "look": "app\t/Applications/Notes.app\tcom.example.notes\t0.9\t\tab"}}"#)["wrong"]?.string == "0.9")
        #expect(try ask(#"{"permissionsLost": {"old": \#(version), "new": \#(version)}}"#).string?.contains("is not signed") == true)
        // The sentence of a step, which the library shows as it is.
        let e = #expect(throws: ViyError.self) { try ask(#"{"versions": {"path": "/nothing", "ids": [], "all": false}}"#) }
        #expect(e == ViyError(.testStep, "/nothing is not there."))
    }

    /// `questions.json` has what viytest asks, and the answers that its own tests take from there: see `SampleTests` of ViyTest.
    @Test func theQuestionsOfPythonHaveTheSameAnswers() throws {
        struct Sample: Codable { var name: String; var ask: JSONValue; var answer: JSONValue? }
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Shared/Samples/viytest/questions.json").standardizedFileURL
        var all = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: file))
        let recording = ProcessInfo.processInfo.environment["VIY_RECORD_SAMPLES"] == "1"
        for i in all.indices {
            let now = try (all[i].ask.decode() as TestQuestion).answer()
            if !recording { #expect(try JSONValue(encoding: now) == all[i].answer ?? .null, "\(all[i].name)") }
            all[i].answer = now
        }
        guard recording else { return }
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try Data(("[\n" + (try all.map { " " + String(decoding: try e.encode($0), as: UTF8.self) }.joined(separator: ",\n")) + "\n]\n").utf8).write(to: file)
    }

    /// With VIY_MAC: the same words, done by the desk of the other Mac.
    @Test func anotherMacDoesTheSame() throws {
        let p = try Place(), studio = try StandIn(home: p.home.url), mac = studio.mac(viy: Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "viy"))
        defer { studio.remove(); studio.forget(mac) }
        let desk = try FarDesk(mac), here = Home(url: FileManager.default.temporaryDirectory.appending(path: "viy-near"))
        func far(_ words: String...) throws -> JSONValue { try TestMachineCommand.Far.perform(words, desk, here) }
        #expect(try far("lock")["ok"]?.bool == true)
        let look = try far("test-machine", "look")
        let answer: TestMachineCommand.Look.Answer = try look.decode()
        #expect(answer.lock == here.url.appending(path: "run/tests-studio.lock").path && answer.images.map(\.name) == ["sequoia"] && answer.running.isEmpty && !answer.locked)
        _ = try far("test-machine", "make", "sequoia", "test-a", "--owner", "1", "--base", "sequoia")
        #expect(try p.home.open(.vms, "test-a").meta.testOwner?.isAlive == true)
        #expect(try far("test-machine", "prepared", "--base", "sequoia", "--called", "x", "--key", "1") == .object(["outdated": .array([])]))
        _ = try far("test-machine", "remove", "test-a")
        #expect(p.home.names(.vms).isEmpty)
        #expect(throws: ViyError.self) { try far("test-machine", "ready", "sequoia", "--base", "sequoia") }
        #expect(throws: ViyError.self) { try far("delete", "sequoia") }
    }

    /// Between the library and a runner over there: greeting, answers, pictures and errors, as the socket of a runner has them.
    @Test func requestsArePassedOn() throws {
        let p = try Place()
        try p.add(.vms, "test-a")
        let listener = try UnixSocket.listen(p.home.socketURL("test-a").path)
        defer { Darwin.close(listener) }
        Thread.detachNewThread {
            guard let s = UnixSocket.accept(listener) else { return }
            _ = try? s.receiveMessage(); try? s.send(.welcome(Welcome()))
            while case .request(let r)? = try? s.receiveMessage() {
                if r.method == "vm.screenshot" {
                    try? s.send([Message.response(Response(id: r.id, result: .object(["stream": .int(3)]))).frame(), .chunk(stream: 3, Data(repeating: 7, count: 65_536)), .chunk(stream: 3, Data([1])), .chunk(stream: 3, Data())])
                } else { try? s.send(.response(Response(id: r.id, error: ViyError(.staleRef, "gone")))) }
            }
        }
        var ends: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
        let mine = FrameSocket(fd: ends[0]), theirs = FrameSocket(fd: ends[1]), home = p.home
        Thread.detachNewThread { try? TestMachineCommand.FarRunner.serve(theirs) { try VMClient(home: home, vm: "test-a", clientId: $0) } }
        try mine.send(.hello(Hello(role: .client, version: viyVersion, clientId: "test-1")))
        #expect(try mine.receiveMessage() == .welcome(Welcome()))
        try mine.send(.request(Request(id: 5, method: "vm.screenshot")))
        #expect(try mine.receiveMessage() == .response(Response(id: 5, result: .object(["stream": .int(3)]))))
        #expect(try mine.receive() == .chunk(stream: 3, Data(repeating: 7, count: 65_536)) && mine.receive() == .chunk(stream: 3, Data([1])) && mine.receive() == .chunk(stream: 3, Data()))
        try mine.send(.request(Request(id: 6, method: "vm.act")))
        #expect(try mine.receiveMessage() == .response(Response(id: 6, error: ViyError(.staleRef, "gone"))))
    }

    /// viytest tells a line that ends with these words while `viy` still waits.
    @Test func thePythonLibraryKnowsHowWaitingIsTold() throws {
        let host = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Python/viytest/_host.py").standardizedFileURL
        #expect(try String(contentsOf: host, encoding: .utf8).contains("_WAITS = \"\(Common.waits)\""))
    }
    @Test func itIsHidden() throws {
        #expect(!Viy.helpMessage().contains("test-machine"))
        #expect(try Viy.parseAsRoot(["test-machine", "look"]) is TestMachineCommand.Look)
    }
}
