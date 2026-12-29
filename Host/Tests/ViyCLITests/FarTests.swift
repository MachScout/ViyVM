import ArgumentParser
import Foundation
import Synchronization
import Testing
import ViyProtocol
@testable import ViyCore
@testable import ViyRunner
@testable import viy

private final class Marker {}
/// The program that this build made, beside the tests.
let program = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "viy")

/// This Mac and another one, both made up. What is asked of the other goes through the stand-in for `ssh`.
final class TwoMacs {
    let far: StandIn, mac: Mac, near = FileManager.default.temporaryDirectory.appending(path: "viy-near-\(UUID().uuidString.prefix(6))")
    init(_ environment: [String: String] = [:]) throws {
        far = try StandIn(environment: environment); mac = far.mac(viy: program)
        try FileManager.default.createDirectory(at: near, withIntermediateDirectories: true)
        try Mac.add(mac, support: near)
    }
    deinit { far.remove(); far.forget(mac); try? FileManager.default.removeItem(at: near) }

    @discardableResult
    func add(_ kind: Home.Kind, _ name: String) throws -> VMBundle {
        let url = far.home.folder(kind).appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for f in ["disk.img", "nvram.bin"] { try Data(f.utf8).write(to: url.appending(path: f)) }
        let b = VMBundle(url: url, config: VMConfig(hardwareModel: MachineIdentity.v1Model(), machineIdentifier: MachineIdentity.identifier(ecid: 5), macAddress: MachineIdentity.randomMAC(),
                                                    cpuCount: 4, cpuCountMin: 2, memorySize: 1 << 33, memorySizeMin: 1 << 32), meta: VMMeta())
        try b.save(); return b
    }
    /// The runner of a VM over there, as far as a client can tell.
    func serve(_ vm: String, _ handler: @escaping ClientServer.Handler) throws -> ClientServer {
        try ClientServer(path: far.home.socketURL(vm).path, handler: handler)
    }

    struct Ran { var status: Int32; var out, errors: String; var error: ViyError? { SSHLink.error(in: errors) } }
    /// `viy` of this Mac, as a person calls it.
    func viy(_ words: [String], _ environment: [String: String] = [:], input: String? = nil) throws -> Ran {
        let (p, out, errors) = try start(words, environment, input: input)
        p.waitUntilExit()
        return Ran(status: p.terminationStatus, out: try String(contentsOf: out, encoding: .utf8), errors: try String(contentsOf: errors, encoding: .utf8))
    }
    func start(_ words: [String], _ environment: [String: String] = [:], input: String? = nil) throws -> (Process, out: URL, errors: URL) {
        let p = Process(), files = (near.appending(path: "out-\(UUID().uuidString)"), near.appending(path: "err-\(UUID().uuidString)"), near.appending(path: "in-\(UUID().uuidString)"))
        for f in [files.0, files.1] { FileManager.default.createFile(atPath: f.path, contents: nil) }
        try Data((input ?? "").utf8).write(to: files.2)
        p.executableURL = program; p.arguments = words
        p.standardOutput = try FileHandle(forWritingTo: files.0); p.standardError = try FileHandle(forWritingTo: files.1); p.standardInput = try FileHandle(forReadingFrom: files.2)
        p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("VIY_") }
            .merging(["VIY_SSH": StandIn.program.path, "VIY_HOME": near.path, "VIY_SUPPORT": near.path, "VIY_TEST_CREDENTIALS": near.appending(path: "accounts.json").path]) { $1 }.merging(environment) { $1 }
        try p.run()
        return (p, files.0, files.1)
    }
}

private func code(_ body: () throws -> Void) -> ViyError.Code? { do { try body(); return nil } catch { return (error as? ViyError)?.code } }

@Suite struct FarWordTests {
    @Test func theMacIsTakenOut() {
        #expect(FarCommands.words(["list", "--mac", "studio", "--json"]) == ["list", "--json"])
        #expect(FarCommands.words(["--mac=studio", "exec", "vm", "--", "ls", "--mac", "x"]) == ["exec", "vm", "--", "ls", "--mac", "x"])
    }

    /// A verb with another name would quietly not be there any more.
    @Test func onlyRealCommandsAreNamed() {
        let all = Set(Viy.configuration.subcommands.map { $0._commandName })
        #expect(FarCommands.there.subtracting(all).isEmpty && FarCommands.here.subtracting(all).isEmpty && FarCommands.looking.isSubset(of: FarCommands.there))
    }

    @Test(arguments: [["create", "a"], ["credentials", "list"], ["image", "list"], ["image", "pull", "r.lan/a:1"], ["registry", "logout", "r.lan"], ["policy"], ["config", "a"], ["start", "a", "--first-boot-account", "/f"], ["start", "a", "--disk", "x.img"], ["start", "a", "--share", "x:here"], ["start", "a", "--share", "/x"], ["tools", "update", "a", "--package", "/p"]])
    func whatStaysHereIsRefused(words: [String]) throws {
        guard let command = try? Viy.parseAsRoot(words) else { return }
        #expect(code { try FarCommands.check(command, words[0], Mac(name: "studio", host: "h")) } == .badRequest)
    }

    @Test(arguments: [["list"], ["start", "a", "--wait"], ["start", "a", "--disk", "/x.img"], ["start", "a", "--share", "x:/y:rw", "--share", "z:~/y"], ["ip", "a"], ["copy", "a", "vm:b"], ["screenshot", "a", "b.png"], ["journal"], ["tools", "update", "a"]])
    func theOthersMayGo(words: [String]) throws { try FarCommands.check(Viy.parseAsRoot(words), words[0], Mac(name: "studio", host: "h")) }
}

@Suite struct FarCommandTests {
    @Test func commandsRunOverThere() throws {
        let t = try TwoMacs(); try t.add(.images, "img")
        let list = try t.viy(["list", "--mac", "studio", "--json"])
        #expect(try list.status == 0 && JSONDecoder().decode([VMSummary].self, from: Data(list.out.utf8)).map(\.name) == ["img"], "\(list)")
        #expect(try t.viy(["clone", "img", "test-1"], ["VIY_MAC": "studio"]).status == 0 && t.far.home.names(.vms) == ["test-1"])
        // Nothing of it is here.
        #expect(Home(url: t.near).names(.vms).isEmpty)
        let missing = try t.viy(["state", "nope", "--mac", "studio", "--json"])
        #expect(missing.status != 0 && missing.error != nil, "\(missing)")
        let evil = try t.viy(["clone", "img", "a'; touch \(t.near.path)/bad; '", "--mac", "studio"])
        #expect(evil.status != 0 && !FileManager.default.fileExists(atPath: t.near.path + "/bad"))
        #expect(try t.viy(["credentials", "list", "--json"], ["VIY_MAC": "studio"]).error?.message.contains("VIY_MAC is set to studio") == true)
        #expect(try t.viy(["delete", "test-1", "--mac", "studio"]).status == 0 && t.far.home.names(.vms).isEmpty)
    }

    @Test func macsAreAddedAndShown() throws {
        let t = try TwoMacs(["VIY_SESSION": "here"]); try t.add(.images, "img")
        let shown = try t.viy(["macs"])
        #expect(shown.status == 0 && shown.out.contains("studio") && shown.out.contains("ready") && shown.out.contains("1 images"), "\(shown)")
        #expect(try t.viy(["macs", "add", "gone", "no-such-host", "--json"]).error?.code == .macUnavailable && Mac.all(support: t.near).count == 1)
        #expect(try t.viy(["macs", "add", "gone", "no-such-host", "--unchecked"]).status == 0 && t.viy(["macs"]).out.contains("unavailable"))
        #expect(try t.viy(["macs", "remove", "studio"]).status == 0 && Mac.all(support: t.near).map(\.name) == ["gone"])
    }

    /// Its VMs lie where macOS lets nobody read who comes over ssh: an empty list would look as if there were none.
    @Test func aFolderThatIsClosedOverThere() throws {
        let t = try TwoMacs(); try t.add(.images, "img")
        chmod(t.far.home.url.path, 0)
        defer { chmod(t.far.home.url.path, 0o700) }
        let shown = try t.viy(["macs"])
        #expect(shown.status == 0 && shown.out.contains("no VM starts") && shown.out.contains("can't be read"), "\(shown)")
        #expect(throws: ViyError.self) { try TestMac.check(t.mac) }
        for words in [["list"], ["start", "a"], ["macs", "look", "a"]] {
            let r = try t.viy(words + ["--json"], ["VIY_HOME": t.far.home.url.path, "VIY_FAR": "1"])
            #expect(r.status == 1 && r.error?.code == .macUnavailable, "\(words): \(r)")
        }
        #expect(try t.viy(["list", "--mac", "studio", "--json"]).error?.message.contains("can't be read") == true)
        // The way out has to stay open.
        #expect(try t.viy(["config", "home"], ["VIY_HOME": t.far.home.url.path]).status == 0)
    }

    @Test func aSleepingMacIsExplained() throws {
        let t = try TwoMacs(); try t.far.sleeps(true)
        #expect { try SSHLink(t.mac).list() } throws: { ($0 as? ViyError)?.code == .macUnavailable && ($0 as! ViyError).message.contains("not reachable") }
        #expect(try t.viy(["list", "--mac", "studio", "--json"]).error?.code == .macUnavailable)
    }

    @Test func theVersionHasToBeTheSame() throws {
        let t = try TwoMacs(), old = t.near.appending(path: "viy")
        try Data("#!/bin/sh\necho 0.0.1\n".utf8).write(to: old); chmod(old.path, 0o755)
        #expect { try SSHLink(t.far.mac(viy: old)).about() } throws: { ($0 as? ViyError)?.message.contains("has the version 0.0.1") == true }
        #expect { try SSHLink(t.far.mac(viy: t.near.appending(path: "none"))).about() } throws: { ($0 as? ViyError)?.message.contains("There is no viy on studio") == true }
        t.far.forget(t.far.mac(viy: old)); t.far.forget(t.far.mac(viy: t.near.appending(path: "none")))
    }

    /// As an agent sees two Macs.
    @Test func agentsUseBothMacs() throws {
        let t = try TwoMacs(["VIY_SESSION": "here"]); try t.add(.images, "img")
        try Data(#"{"mail":{"login":"me","password":"very-secret"}}"#.utf8).write(to: t.far.folder.appending(path: "accounts.json"))
        func call(_ id: Int, _ tool: String, _ a: String) -> String { #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(a)}}"# }
        /// One run of the server for each question, for its answers may come in any order.
        func ask(_ tool: String, _ a: String) throws -> String {
            let p = Process(), input = Pipe(), out = Pipe()
            p.executableURL = program; p.arguments = ["mcp"]; p.standardInput = input; p.standardOutput = out; p.standardError = FileHandle.nullDevice
            p.environment = ["HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(), "VIY_SSH": StandIn.program.path, "VIY_HOME": t.near.path, "VIY_SUPPORT": t.near.path, "VIY_TEST_CREDENTIALS": t.near.appending(path: "accounts.json").path]
            try p.run()
            defer { p.terminate() }
            let hello = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#
            try input.fileHandleForWriting.write(contentsOf: Data((hello + "\n" + #"{"jsonrpc":"2.0","method":"notifications/initialized"}"# + "\n" + call(2, tool, a) + "\n").utf8))
            var all = Data()
            while let part = try? out.fileHandleForReading.readSome(), !part.isEmpty { all += part; if String(decoding: all, as: UTF8.self).contains(#""id":2"#), all.last == 10 { break } }
            let text = String(decoding: all, as: UTF8.self)
            #expect(text.contains("studio/test-1; use that name"))
            return text.split(separator: "\n").last { $0.contains(#""id":2"#) }.map(String.init) ?? text
        }
        #expect(try ask("vm_list", "{}").replacing("\\/", with: "/").contains("studio/img"))
        #expect(try ask("vm_clone", #"{"source":"studio/img","name":"studio/test-1"}"#).contains(#""isError":true"#) == false && t.far.home.names(.vms) == ["test-1"])
        #expect(try ask("vm_clone", #"{"source":"studio/img","name":"test-2"}"#).contains("A copy stays on the Mac of its image"))
        let accounts = try ask("vm_credentials", "{}").replacing("\\/", with: "/")
        #expect(accounts.contains("studio/mail") && !accounts.contains("very-secret"))
        let deleted = try ask("vm_delete", #"{"vm":"studio/test-1"}"#)
        #expect(!deleted.contains("isError\":true") && t.far.home.names(.vms).isEmpty, "\(deleted)")
    }

    /// Killed tests read no answers any more, so nothing over there is waited for, not even in the middle of it.
    @Test func theHelperOfPythonEndsWithTheTests() throws {
        let t = try TwoMacs(["VIY_SESSION": "here"]); try t.add(.images, "img")
        let asked = DispatchSemaphore(value: 0), saves = try t.serve("test-a") { _, _ in asked.signal(); try await Task.sleep(for: .seconds(100)); return Reply(.null) }
        defer { saves.close() }
        let shell = Process(), input = Pipe(), said = Pipe()
        shell.executableURL = URL(filePath: "/bin/sh"); shell.arguments = ["-c", #""$0" test-machine far <&0 >/dev/null & echo $!; wait"#, program.path]
        shell.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "VIY_MAC": "studio", "VIY_SSH": StandIn.program.path, "VIY_HOME": t.near.path, "VIY_SUPPORT": t.near.path]
        shell.standardInput = input; shell.standardOutput = said
        try shell.run()
        defer { if shell.isRunning { kill(shell.processIdentifier, SIGKILL) } }
        let far = try #require(pid_t(String(decoding: said.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        input.fileHandleForWriting.write(Data(#"["test-machine","make","img","test-a","--owner","1","--base","img"]"#.utf8) + Data("\n".utf8) + Data(#"["test-machine","keep","test-a"]"#.utf8) + Data("\n".utf8))
        #expect(asked.wait(timeout: .now() + 30) == .success && kill(far, 0) == 0)
        kill(shell.processIdentifier, SIGKILL)
        for _ in 0..<200 where kill(far, 0) == 0 { usleep(50_000) }
        // Its input is still open.
        #expect(kill(far, 0) != 0)
        try? input.fileHandleForWriting.close()
    }
}

@Suite struct FarClientTests {
    @Test func requestsReachTheRunner() throws {
        let t = try TwoMacs(), vm = try t.add(.vms, "a")
        #expect { try VMClient(mac: t.mac, vm: "a") } throws: { ($0 as? ViyError)?.code == .vmNotRunning && ($0 as! ViyError).hint!.contains("--mac studio") }
        let lock = try t.far.home.lockForRunning(vm)
        let server = try t.serve("a") { r, client in Reply(.object(["who": .string(client.clientId ?? ""), "p": r.params]), data: Data([1, 2])) }
        defer { server.close(); withExtendedLifetime(lock) {} }
        let c = try VMClient(mac: t.mac, vm: "a", clientId: "mcp-7"), r = try c.call("vm.screenshot", .int(3))
        #expect(r.result["who"] == .string("mcp-7") && r.result["p"] == .int(3) && r.data == Data([1, 2]), "\(r)")
        #expect { try c.call("vm.update_tools") } throws: { ($0 as? ViyError)?.code == .badRequest }
        #expect(code { _ = try VMClient(mac: t.mac, vm: "../a") } == .badRequest || code { _ = try VMClient(mac: t.mac, vm: "../a") } != nil)
    }

    @Test func filesAreOfThisMac() throws {
        let t = try TwoMacs(), vm = try t.add(.vms, "a")
        let lock = try t.far.home.lockForRunning(vm), seen = Mutex<[String]>([]), films = t.far.home.url.appending(path: "recordings"), film = Mutex("")
        let server = try t.serve("a") { r, _ in
            switch r.method {
            case "vm.copy":
                let c: CopyRequest = try r.params.decode()
                seen.withLock { $0.append(c.hostPath) }
                if c.direction == .toVM { return Reply(.object(["text": .string(try String(contentsOfFile: c.hostPath + "/in it.txt", encoding: .utf8))])) }
                // Into a folder it would come under a name of the VM.
                let folder = c.hostPath.hasSuffix("/") || FileManager.default.fileExists(atPath: c.hostPath), path = c.hostPath + (folder ? "/.zshenv" : "")
                try Data("from the VM".utf8).write(to: URL(filePath: path))
                return Reply(.object(["kind": .string("file"), "bytes": .int(11), "sha256": .string(""), "path": .string(path)]))
            case "vm.record_start":
                let path = r.params["path"]?.string ?? films.appending(path: "a 1.mov").path
                try FileManager.default.createDirectory(at: films, withIntermediateDirectories: true); try Data("film".utf8).write(to: URL(filePath: path))
                film.withLock { $0 = path }
                return Reply(.object(["path": .string(path)]))
            default: return Reply(.object(["path": .string(film.withLock { $0 }), "seconds": .int(1)]))
            }
        }
        defer { server.close(); withExtendedLifetime(lock) {} }
        let c = try VMClient(mac: t.mac, vm: "a"), folder = t.near.appending(path: "a folder"), back = t.near.appending(path: "back")
        for f in [folder, back] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
        try Data("to the VM".utf8).write(to: folder.appending(path: "in it.txt"))
        func copy(_ d: CopyRequest.Direction, _ path: String) throws -> JSONValue { try c.call("vm.copy", JSONValue(encoding: CopyRequest(direction: d, hostPath: path, vmPath: "~/b.txt"))).result }
        #expect(try copy(.toVM, folder.path)["text"] == .string("to the VM"))
        #expect(try copy(.fromVM, back.path + "/")["path"] == .string(back.path + "/b.txt") && String(contentsOf: back.appending(path: "b.txt"), encoding: .utf8) == "from the VM")
        #expect(code { _ = try copy(.toVM, folder.path + "/none") } == .badRequest && code { _ = try copy(.toVM, "relative") } == .badRequest)
        // What gets no name here is refused before anybody over there is asked.
        let asked = seen.withLock { $0.count }
        #expect(code { _ = try c.call("vm.copy", JSONValue(encoding: CopyRequest(direction: .fromVM, hostPath: back.path, vmPath: "~/"))) } == .badRequest && seen.withLock { $0.count } == asked)
        #expect(seen.withLock { $0 }.allSatisfy { $0.hasPrefix(t.far.home.url.path + "/far/") })
        // Nothing stays over there.
        #expect(try FileManager.default.contentsOfDirectory(atPath: t.far.home.url.path + "/far").isEmpty)

        let mine = t.near.appending(path: "my film.mov").path
        #expect(try c.call("vm.record_start", .object(["path": .string(mine)])).result["path"] == .string(mine) && !FileManager.default.fileExists(atPath: mine))
        #expect(code { _ = try c.call("vm.record_start", .object(["path": .string(t.near.path + "/a.txt")])) } == .badRequest)
        // Another process may end it.
        let r = try VMClient(mac: t.mac, vm: "a").call("vm.record_stop").result
        #expect(try r["path"] == .string(mine) && r["seconds"] == .int(1) && String(contentsOfFile: mine, encoding: .utf8) == "film")
        #expect(try FileManager.default.contentsOfDirectory(atPath: films.path).isEmpty)
    }

    @Test func aLostConnectionIsTold() throws {
        let t = try TwoMacs(); try t.add(.images, "img")
        let desk = try FarDesk(t.mac), images: [TestImage] = try desk.ask(.images).decode()
        #expect(images.map(\.name) == ["img"])
        #expect(try desk.ask(.lock) == .bool(true) && FarDesk(t.mac).ask(.lock) == .bool(false))
        try desk.ask(.clone(image: "img", name: "test-x", base: "img"))
        #expect(code { try desk.ask(.clone(image: "img", name: "test-x", base: "img")) } != nil && desk.isOpen)
        #expect(try t.far.home.open(.vms, "test-x").meta.testOwner?.isAlive == true)
        t.far.cut()
        #expect(code { try desk.ask(.images) } == .macUnavailable && !desk.isOpen)
        // Its machines belong to nobody now, and the lock is free.
        let next = try FarDesk(t.mac), end = Date().addingTimeInterval(10)
        while try next.ask(.lock) != .bool(true), Date() < end { usleep(50_000) }
        let said: [String] = try next.ask(.sweep).decode()
        #expect(said.count == 1 && t.far.home.names(.vms).isEmpty, "\(said)")
    }
}
