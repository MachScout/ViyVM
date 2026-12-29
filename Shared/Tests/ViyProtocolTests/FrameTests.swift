import Foundation
import Testing
@testable import ViyProtocol

@Suite struct FrameTests {
    let frames: [Frame] = [.json(Data("{}".utf8)), .chunk(stream: 0xDEAD_BEEF, Data([1, 2, 3])), .chunk(stream: 7, Data()), .json(Data(repeating: 32, count: Frame.maxJSON))]

    @Test func headerIsLengthThenType() throws {
        #expect(try Frame.json(Data("{}".utf8)).encoded() == Data([0, 0, 0, 2, 0, 0x7B, 0x7D]))
        #expect(try Frame.chunk(stream: 1, Data([9])).encoded() == Data([0, 0, 0, 5, 1, 0, 0, 0, 1, 9]))
    }

    @Test(arguments: [1, 3, 7, 1000, 5_000_000]) func decodesAnySplit(size: Int) throws {
        let small = size < 100 ? Array(frames.dropLast()) : frames
        let bytes = try small.reduce(into: Data()) { $0 += try $1.encoded() }
        var decoder = FrameDecoder(), got: [Frame] = [], i = 0
        while i < bytes.count { got += try decoder.push(Data(bytes[i..<min(i + size, bytes.count)])); i += size }
        #expect(got == small)
    }

    @Test func rejectsBadHeadersAtOnce() {
        var a = FrameDecoder(), b = FrameDecoder(), c = FrameDecoder(), d = FrameDecoder()
        #expect(throws: FrameError.tooLong(Frame.maxJSON + 1)) { try a.push(Data([1, 0, 0, 1, 0])) }
        #expect(throws: FrameError.tooLong(0xFFFF_FFFF)) { try b.push(Data([255, 255, 255, 255, 1])) }
        #expect(throws: FrameError.unknownType(9)) { try c.push(Data([0, 0, 0, 0, 9])) }
        #expect(throws: FrameError.shortChunk) { try d.push(Data([0, 0, 0, 3, 1])) }
        #expect(throws: FrameError.self) { try Frame.json(Data(count: Frame.maxJSON + 1)).encoded() }
    }

    @Test(arguments: [0, 1, Frame.maxChunk, Frame.maxChunk + 1, 200_000]) func chunksRebuildTheData(size: Int) {
        let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
        let parts = Frame.chunks(data, stream: 4)
        #expect(parts.last == .chunk(stream: 4, Data()))
        #expect(parts.reduce(into: Data()) { if case .chunk(_, let d) = $1 { $0 += d } } == data)
    }
}

@Suite struct MessageTests {
    @Test func everyKindSurvivesARoundTrip() throws {
        let all: [Message] = [
            .hello(Hello(role: .session, version: "1", os: "13.6", capabilities: [.windows, .accessibility])), .welcome(Welcome()),
            .request(Request(id: 1, method: "vm.input", params: .object(["n": .int(1 << 62), "d": .double(0.5)]))),
            .response(Response(id: 1, result: .null)), .response(Response(id: 2, error: ViyError(.vmLimit, "two", hint: "stop one"))), .ping, .pong,
        ]
        for m in all {
            guard case .json(let d) = try m.frame() else { Issue.record("not JSON"); return }
            let back = try Message(json: d)
            if case .response(let r) = m, r.error == nil { guard case .response(let b) = back else { Issue.record("kind"); continue }; #expect(b.id == r.id && b.error == nil) }
            else { #expect(back == m) }
        }
    }

    @Test func otherProtocolVersionIsExplained() throws {
        #expect(try handshake(Hello(role: .client, version: "1")).proto == 1)
        #expect { try handshake(Hello(role: .session, version: "9", proto: 2)) } throws: { ($0 as? ViyError)?.code == .toolsOutdated }
    }

    @Test func unknownKindFails() { #expect(throws: (any Error).self) { try Message(json: Data(#"{"kind":"boom"}"#.utf8)) } }

    @Test func inputActionsUseDefaults() throws {
        let json = #"[{"action":"click","x":1,"y":2},{"action":"scroll","x":1,"y":1,"direction":"down"},{"action":"key","keys":"cmd+space"}]"#
        let got = try JSONDecoder().decode([InputAction].self, from: Data(json.utf8))
        #expect(got == [.click(x: 1, y: 2), .scroll(x: 1, y: 1, direction: .down, amount: 5), .key("cmd+space")])
        #expect(try JSONDecoder().decode([InputAction].self, from: JSONEncoder().encode(got)) == got)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(InputAction.self, from: Data(#"{"action":"fly"}"#.utf8)) }
    }

    /// As JSON it is still something to type, so older programs take it too.
    @Test func aSecretIsTypedAndNotTold() throws {
        let all = [InputAction.type("a"), .secret("b7", field: "password")], params = try JSONValue(encoding: ["actions": all])
        #expect(try params["actions"]?.decode([InputAction].self) == all)
        #expect(try InputAction.told(params)["actions"]?.decode([InputAction].self) == [.type("a"), .secret("‹macos.password›", field: "password")])
        #expect(InputAction.told(.object(["x": .int(1)])) == .object(["x": .int(1)]))
    }

    @Test func actionsThatLookFirst() throws {
        let json = #"[{"action":"click","element":{"name":"Save","role":"Button"},"count":2,"ms":300},{"action":"move","element":{"ref":"e-1"}},{"action":"wait","for":{"kind":"still"}},{"action":"wait","for":{"kind":"window","app":"X"},"ms":9},{"action":"wait","ms":5}]"#
        let got = try JSONDecoder().decode([InputAction].self, from: Data(json.utf8))
        #expect(got == [.clickElement(.init(role: "Button", name: "Save"), count: 2, ms: 300), .moveTo(.init(ref: "e-1")), .waitFor(.init(.still)), .waitFor(.init(.window, app: "X"), ms: 9), .wait(ms: 5)])
        #expect(try JSONDecoder().decode([InputAction].self, from: JSONEncoder().encode(got)) == got)
        for bad in [#"{"action":"click","element":{"name":"a"},"x":1,"y":1}"#, #"{"action":"type","element":{"name":"a"},"text":"b"}"#, #"{"action":"click","name":"a"}"#, #"{"action":"wait"}"#] {
            #expect(throws: (any Error).self, "\(bad)") { try JSONDecoder().decode(InputAction.self, from: Data(bad.utf8)) }
        }
    }
}
