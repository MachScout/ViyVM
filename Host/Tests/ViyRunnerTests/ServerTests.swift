import Foundation
import Testing
import ViyProtocol
@testable import ViyCore
@testable import ViyRunner

@Suite struct ServerTests {
    let home = Home(url: FileManager.default.temporaryDirectory.appending(path: "viy-srv-\(UUID().uuidString.prefix(6))"))

    private func makeVM(_ name: String, model: Data = MachineIdentity.v1Model()) throws -> VMBundle {
        let url = home.folder(.vms).appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let b = VMBundle(url: url, config: VMConfig(hardwareModel: model, machineIdentifier: MachineIdentity.identifier(ecid: 5), macAddress: MachineIdentity.randomMAC(),
                                                    cpuCount: 4, cpuCountMin: 2, memorySize: 1 << 33, memorySizeMin: 1 << 32), meta: VMMeta())
        try b.save(); return b
    }
    private func serve(_ name: String, _ handler: @escaping ClientServer.Handler) throws -> ClientServer { try ClientServer(path: home.socketURL(name).path, handler: handler) }

    @Test func answersDataAndErrors() throws {
        _ = try makeVM("a")
        let big = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let server = try serve("a") { request, client in
            switch request.method {
            case "echo": Reply(.object(["who": .string(client.clientId ?? ""), "p": request.params]))
            case "data": Reply(.object(["n": .int(1)]), data: big)
            case "decode": Reply(try JSONValue(encoding: request.params.decode(ScreenshotRequest.self)))
            default: throw ViyError(.vmLimit, "no", hint: "h")
            }
        }
        defer { server.close(); try? FileManager.default.removeItem(at: home.url) }
        let path = try home.socketURL("a").path
        let mode = { (p: String) in (try FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? Int) }
        #expect(try mode(path) == 0o600 && mode((path as NSString).deletingLastPathComponent) == 0o700)

        let c = try VMClient(home: home, vm: "a", clientId: "me")
        #expect(try c.call("echo", .int(3)).result == .object(["who": .string("me"), "p": .int(3)]))
        #expect(try c.call("data").data == big)
        #expect { try c.call("other") } throws: { $0 as? ViyError == ViyError(.vmLimit, "no", hint: "h") }
        #expect { try c.call("decode", .object(["maxWidth": .string("x")])) } throws: { let e = $0 as? ViyError; return e?.code == .badRequest && e!.message.contains("maxWidth") }
        // Several clients at once, each with whole answers.
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let got = try? VMClient(home: home, vm: "a").call("data").data
            #expect(got == big)
        }
    }

    @Test func anOlderRunnerSaysWhatHelps() throws {
        _ = try makeVM("o")
        // It knows only vm.exec, and actions and conditions of its time.
        let server = try serve("o") { request, _ in
            struct Wait: Decodable { enum Kind: String, Decodable { case window }; struct One: Decodable { var kind: Kind }; var conditions: [One] }
            struct Input: Decodable { var actions: [InputAction] }
            switch request.method {
            case "vm.exec": return Reply()
            case "vm.wait_for": _ = try request.params.decode(Wait.self); return Reply()
            case "vm.input": _ = try request.params.decode(Input.self); return Reply()
            default: throw ViyError(.badRequest, "Unknown method \(request.method).")
            }
        }
        defer { server.close(); try? FileManager.default.removeItem(at: home.url) }
        let c = try VMClient(home: home, vm: "o")
        func helps(_ method: String, _ p: JSONValue) -> Bool { do { try c.call(method, p); return false } catch { return (error as? ViyError)?.hint?.contains("Stop it and start it again") == true } }
        let all = [ExecRequest(shell: "ls", root: true), ExecRequest(shell: "ls", background: true), ExecRequest(shell: "ls", background: true, root: true), ExecRequest(id: "c1", stop: true), ExecRequest(command: ["/a"], background: true, secret: true)]
        for r in all { #expect(try helps(r.method, JSONValue(encoding: r))) }
        #expect(ExecRequest(shell: "ls", timeout: 5).method == "vm.exec" && Set(all.map(\.method)).union(["vm.exec"]) == ExecRequest.methods)
        #expect(try helps("vm.wait_for", JSONValue(encoding: WaitRequest(conditions: [.init(.command, id: "c1")]))))
        #expect(helps("vm.input", .object(["actions": .array([.object(["action": .string("newer")])])])))
        // Other mistakes keep their own words.
        #expect(!helps("vm.input", .object([:])))
    }

    @Test func brokenClientDoesNotHurtOthers() throws {
        _ = try makeVM("b")
        let server = try serve("b") { _, _ in Reply() }
        defer { server.close(); try? FileManager.default.removeItem(at: home.url) }
        let path = try home.socketURL("b").path
        let bad = try #require(try UnixSocket.connect(path))
        try bad.send(.request(Request(id: 1, method: "x")))   // no hello
        #expect(try bad.receive() == nil)
        let old = try #require(try UnixSocket.connect(path))
        try old.send(.hello(Hello(role: .client, version: "0", proto: 99)))
        guard case .response(let r)? = try old.receiveMessage() else { Issue.record("no answer"); return }
        #expect(r.error?.code == .toolsOutdated)
        #expect(throws: Never.self) { try VMClient(home: home, vm: "b").call("x") }
    }

    @Test func deadRunnerIsReported() throws {
        let vm = try makeVM("c"); defer { try? FileManager.default.removeItem(at: home.url) }
        #expect { try VMClient(home: home, vm: "c") } throws: { ($0 as? ViyError)?.code == .vmNotRunning }
        RunRecord(state: .running).write(vm.url); try Data("one\nlast words\n".utf8).write(to: vm.log)
        #expect(home.state("c").state == .failed)
        #expect { try VMClient(home: home, vm: "c") } throws: { ($0 as? ViyError)?.message.contains("last words") ?? false }
        let lock = try home.lockForRunning(vm); #expect(home.state("c").state == .starting); lock.release()
    }

    @Test func sameIdentityOnlyForTheOldModel() throws {
        defer { try? FileManager.default.removeItem(at: home.url) }
        let new = try! PropertyListSerialization.data(fromPropertyList: ["DataRepresentationVersion": 2], format: .binary, options: 0)
        let locks = try [home.lockForRunning(makeVM("o1")), home.lockForRunning(makeVM("o2")), home.lockForRunning(makeVM("n1", model: new))]
        #expect { try home.lockForRunning(makeVM("n2", model: new)) } throws: { ($0 as? ViyError)?.code == .identityInUse }
        locks[2].release()
        #expect(throws: Never.self) { try home.lockForRunning(makeVM("n2", model: new)).release() }
        locks.forEach { $0.release() }
    }
}
