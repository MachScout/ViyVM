import Foundation
import Testing
@testable import ViyProtocol

@Suite final class TransferTests {
    private let folder: URL
    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "viy-transfer-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder.appending(path: "in"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appending(path: "out"), withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: folder) }
    private func path(_ p: String) -> String { folder.appending(path: p).path }
    private func names(_ p: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: path(p)).sorted()) ?? [] }

    private static func pair() -> (FrameSocket, FrameSocket) {
        var fds: [Int32] = [0, 0]; socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        return (FrameSocket(fd: fds[0]), FrameSocket(fd: fds[1]))
    }

    /// Both sides at once, as the runner and the guest do it.
    private func copy(_ from: String, _ to: String, asked: String? = nil, replace: Bool = false) async -> (sent: Result<Transfer.Sum, any Error>, got: Result<Transfer.Sum, any Error>) {
        let (a, b) = Self.pair()
        async let sent = Task.detached { Result { defer { a.close() }; return try Transfer.send(from, a) } }.value
        async let got = Task.detached { Result { defer { b.close() }; return try Transfer.receive(to, asked: asked, replace: replace, b) } }.value
        return await (sent, got)
    }

    /// The path may have been given another end since it was allowed.
    @Test func nothingIsCopiedWhereItIsNotAllowedAnyMore() async throws {
        try Data("secret".utf8).write(to: folder.appending(path: "in/f"))
        let no: @Sendable () throws -> Void = { throw ViyError(.badRequest, "moved") }
        for sender in [true, false] {
            let (a, b) = Self.pair(), from = path("in/f"), to = path("out/f")
            async let sent = Task.detached { Result { defer { a.close() }; return try Transfer.send(from, a, still: sender ? no : {}) } }.value
            async let got = Task.detached { Result { defer { b.close() }; return try Transfer.receive(to, asked: nil, replace: false, b, still: sender ? {} : no) } }.value
            let r = await (sent, got)
            for x in [r.0, r.1] { #expect { try x.get() } throws: { ($0 as? ViyError)?.message == "moved" } }
            #expect(names("out") == [])
        }
    }

    @Test func aFileArrivesWithItsMode() async throws {
        let data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try data.write(to: folder.appending(path: "in/a.bin")); chmod(path("in/a.bin"), 0o755)
        let (sent, got) = await copy(path("in/a.bin"), path("out/b.bin"))
        #expect(try sent.get() == got.get() && sent.get().bytes == 300_000 && sent.get().path == path("out/b.bin"))
        #expect(try Data(contentsOf: folder.appending(path: "out/b.bin")) == data)
        var s = stat(); stat(path("out/b.bin"), &s); #expect(s.st_mode & 0o777 == 0o755)
        // Into a folder it keeps its name; an empty file is a file too.
        try Data().write(to: folder.appending(path: "in/empty"))
        #expect(try await copy(path("in/empty"), path("out")).got.get().path == path("out/empty"))
        #expect(names("out") == ["b.bin", "empty"])
    }

    @Test func aFolderKeepsLinksModesAndAttributes() async throws {
        let app = folder.appending(path: "in/My App.app/Contents")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: app.appending(path: "tool")); chmod(app.appending(path: "tool").path, 0o755)
        try FileManager.default.createSymbolicLink(atPath: app.appending(path: "link").path, withDestinationPath: "tool")
        try FileManager.default.createSymbolicLink(atPath: app.appending(path: "nowhere").path, withDestinationPath: "/no/such")
        #expect(setxattr(app.appending(path: "tool").path, "com.machscout.viyvm.test", "x", 1, 0, 0) == 0)
        let (sent, got) = await copy(path("in/My App.app"), path("out/"))
        #expect(try sent.get() == got.get() && sent.get().kind == .tree)
        let copy = path("out/My App.app/Contents") + "/"
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: copy + "link") == "tool")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: copy + "nowhere") == "/no/such")
        #expect(FileManager.default.isExecutableFile(atPath: copy + "tool") && getxattr(copy + "tool", "com.machscout.viyvm.test", nil, 0, 0, 0) == 1)
        #expect(names("out") == ["My App.app"])
    }

    /// ~/Documents has such a rule.
    @Test func aFolderThatNobodyMayDeleteIsCopied() async throws {
        func chmod(_ words: String...) throws { let p = try Process.run(URL(filePath: "/bin/chmod"), arguments: words); p.waitUntilExit(); #expect(p.terminationStatus == 0) }
        func rules(_ p: String) throws -> String {
            let ls = Process(), out = Pipe(); ls.executableURL = URL(filePath: "/bin/ls"); ls.arguments = ["-lde", path(p)]; ls.standardOutput = out
            try ls.run(); ls.waitUntilExit(); return String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        }
        try FileManager.default.createDirectory(atPath: path("in/Documents/inner"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appending(path: "in/Documents/inner/f"))
        let all = [path("in/Documents"), path("in/Documents/inner")]
        for p in all { try chmod("+a", "everyone deny delete", p) }
        try chmod("+a", "everyone deny delete,writeextattr", path("in/Documents")); try chmod("+a", "everyone allow list", path("in/Documents")); try chmod("+a", "group:_www deny delete", path("in/Documents"))
        defer { for p in all + [path("out/Documents"), path("out/Documents/inner")] where FileManager.default.fileExists(atPath: p) { try? chmod("-N", p) } }
        // The second one takes the place of the first, with a rule on the folder inside.
        for replace in [false, true] {
            let (sent, got) = await copy(path("in/Documents"), path("out/Documents"), replace: replace)
            #expect(try sent.get() == got.get())
            #expect(names("out") == ["Documents"] && names("out/Documents/inner") == ["f"])
            let r = try rules("out/Documents")
            #expect(!r.contains("everyone deny delete") && r.contains("deny writeextattr") && r.contains("allow list") && r.contains("_www deny delete"), "\(r)")
        }
        #expect(try rules("in/Documents").contains("deny delete"))
        // The folder that is replaced has a file with a second name elsewhere, which keeps its rules.
        try Data("x".utf8).write(to: folder.appending(path: "out/other")); #expect(link(path("out/other"), path("out/Documents/second")) == 0)
        try chmod("+a", "everyone deny delete", path("out/other"))
        defer { try? chmod("-RN", path("out")) }
        #expect(try await copy(path("in/Documents"), path("out/Documents"), replace: true).got.get().kind == .tree)
        #expect(try rules("out/other").contains("everyone deny delete"))
    }

    /// What an installer has put into /Applications can't be moved by the user. Here a rule of the folder says no.
    @Test func whatMayNotBeMovedStaysAsItWas() async throws {
        for d in ["in/tree", "out/tree"] { try FileManager.default.createDirectory(atPath: path(d), withIntermediateDirectories: true) }
        try Data("old".utf8).write(to: folder.appending(path: "out/tree/old"))
        func rule(_ words: String...) throws { let p = try Process.run(URL(filePath: "/bin/chmod"), arguments: words + [path("out/tree")]); p.waitUntilExit() }
        try rule("+a", "everyone deny delete")
        let r = await copy(path("in/tree"), path("out/tree"), replace: true)
        try rule("-N")
        for x in [r.sent, r.got] {
            #expect { try x.get() } throws: { ($0 as? ViyError)?.message == "Can't replace \(path("out/tree")): Permission denied" && ($0 as? ViyError)?.hint == "It belongs to another user. Remove it as root first." }
        }
        #expect(names("out") == ["tree"] && names("out/tree") == ["old"])
    }

    @Test func nothingIsReplacedWithoutAsking() async throws {
        for d in ["in/tree", "out/tree"] { try FileManager.default.createDirectory(atPath: path(d), withIntermediateDirectories: true) }
        try Data("new".utf8).write(to: folder.appending(path: "in/tree/new")); try Data("old".utf8).write(to: folder.appending(path: "out/tree/old"))
        try Data("1".utf8).write(to: folder.appending(path: "in/f")); try Data("2".utf8).write(to: folder.appending(path: "out/f"))
        let refused = await copy(path("in/f"), path("out/f"))
        for r in [refused.sent, refused.got] { #expect(throws: ViyError.self) { try r.get() } }
        #expect(try String(contentsOfFile: path("out/f"), encoding: .utf8) == "2")
        #expect(try await copy(path("in/f"), path("out/f"), replace: true).sent.get().bytes == 1)
        #expect(try String(contentsOfFile: path("out/f"), encoding: .utf8) == "1")
        #expect(throws: ViyError.self) { try refused.sent.get() }
        // A folder replaces the whole folder; a file never replaces a folder.
        #expect(try await copy(path("in/tree"), path("out/tree"), replace: true).got.get().path == path("out/tree"))
        #expect(names("out/tree") == ["new"] && names("out") == ["f", "tree"])
    }

    @Test func aBrokenConnectionLeavesNothing() async throws {
        let (a, b) = Self.pair()
        try a.send([.json(Data(#"{"value":{"kind":"file","name":"x","mode":420}}"#.utf8)), .chunk(stream: 0, Data(count: 5000))]); a.shutdown()
        #expect(throws: ViyError.self) { try Transfer.receive(path("out/x"), asked: nil, replace: false, b) }
        let (c, d) = Self.pair()
        try c.send([.json(Data(#"{"value":{"kind":"tree","name":"x","mode":420}}"#.utf8)), .chunk(stream: 0, Data(count: 5000))]); c.shutdown()
        #expect(throws: ViyError.self) { try Transfer.receive(path("out/y"), asked: nil, replace: false, d) }
        #expect(names("out").isEmpty)
    }

    @Test func theOtherSideCantChooseAnotherPlace() async throws {
        for name in ["../evil", "..", "", "a/b", "../\u{301}evil", "a/\u{301}b"] {
            let (a, b) = Self.pair()
            try a.send([.json(try JSONSerialization.data(withJSONObject: ["value": ["kind": "file", "name": name, "mode": 420]])), .chunk(stream: 0, Data([1])), .chunk(stream: 0, Data()),
                        .json(Data(#"{"value":{"bytes":1,"sha256":"4bf5122f344554c53bde2ebb8cd2b7e3d1600ad631c385a5d7cce23c7785459a"}}"#.utf8))])
            #expect(throws: ViyError.self, "\(name)") { try Transfer.receive(path("out/"), asked: nil, replace: true, b) }
        }
        #expect(names("out").isEmpty && names("") == ["in", "out"])
    }

    /// Whatever the VM calls it, `.zshenv` for one.
    @Test func aCopyIsNamedAfterThePathThatWasAskedFor() async throws {
        try Data("x".utf8).write(to: folder.appending(path: "in/.zshenv"))
        for to in ["out/", "out"] {
            let (a, b) = Self.pair(), from = path("in/.zshenv"), to = path(to) + (to.hasSuffix("/") ? "/" : "")
            async let sent = Task.detached { Result { defer { a.close() }; return try Transfer.send(from, a) } }.value
            async let got = Task.detached { Result { defer { b.close() }; return try Transfer.receive(to, asked: "~/Desktop/report.txt", replace: true, b) } }.value
            let r = await (sent, got)
            #expect(try r.0.get() == r.1.get() && r.1.get().path == path("out/report.txt"))
            #expect(names("out") == ["report.txt"])
        }
        // What only the VM can name needs a whole path here.
        let (a, b) = Self.pair(), from = path("in/.zshenv"), to = path("out/")
        async let sent = Task.detached { Result { defer { a.close() }; return try Transfer.send(from, a) } }.value
        async let got = Task.detached { Result { defer { b.close() }; return try Transfer.receive(to, asked: "~/", replace: true, b) } }.value
        for x in await [sent, got] { #expect { try x.get() } throws: { ($0 as? ViyError)?.message == "Give the whole path of the copy." } }
        #expect(names("out") == ["report.txt"])
        // And before the VM is asked.
        for to in [path("out"), path("out") + "/"] { #expect(throws: ViyError.self) { try Transfer.check(to, asked: "~/", replace: false) } }
        try Transfer.check(path("out/home"), asked: "~/", replace: false); try Transfer.check(path("out") + "/", asked: "~/a", replace: false)
    }

    /// Whoever asks for a file into a folder with `replace` means the file. What comes is for the VM to say.
    @Test func onlyAFolderOfTheSameNameIsReplaced() async throws {
        for d in ["in/report", "out/Desktop", "out/report"] { try FileManager.default.createDirectory(atPath: path(d), withIntermediateDirectories: true) }
        for f in ["in/report/new", "out/Desktop/mine", "out/report/old"] { try Data("x".utf8).write(to: folder.appending(path: f)) }
        #expect(try await copy(path("in/report"), path("out/Desktop"), asked: "~/report", replace: true).got.get().path == path("out/Desktop/report"))
        #expect(names("out/Desktop") == ["mine", "report"])
        #expect(try await copy(path("in/report"), path("out/report"), asked: "~/report", replace: true).got.get().path == path("out/report"))
        #expect(names("out/report") == ["new"])
    }

    @Test(arguments: [("/a/b.txt", "b.txt"), ("~/b", "b"), ("/a/b/", "b"), ("/a//b/.", "b"), ("/a/../b", "b"), ("/~", "~"), ("~", "~"), ("/a/.b", ".b"), ("/a/\u{301}b", "\u{301}b"),
                      ("~/", nil), ("~/.", nil), ("/", nil), ("", nil), ("/a/..", nil), ("/a/b\0", nil)] as [(String, String?)])
    func theLastPartOfAPath(path: String, name: String?) { #expect(Transfer.name(of: path) == name) }

    @Test func bothSidesLearnWhy() async throws {
        let missing = await copy(path("in/none"), path("out/x"))
        for r in [missing.sent, missing.got] { #expect { try r.get() } throws: { "\($0)".contains("No such file") } }
        try Data("1".utf8).write(to: folder.appending(path: "in/f"))
        let nowhere = await copy(path("in/f"), path("no/such/f"))
        for r in [nowhere.sent, nowhere.got] { #expect { try r.get() } throws: { "\($0)".contains("no folder") } }
    }

    /// The file is much bigger than what the connection holds, so the sender is still sending when the receiver gives up.
    @Test func aRefusalInTheMiddleIsExplained() async throws {
        try Data(count: 20 << 20).write(to: folder.appending(path: "in/big")); try Data().write(to: folder.appending(path: "out/big"))
        for _ in 0..<20 {
            let r = await copy(path("in/big"), path("out/big"))
            for r in [r.sent, r.got] { #expect { try r.get() } throws: { "\($0)".contains("already exists") } }
        }
    }

    @Test func aWrongChecksumIsRefused() throws {
        let (a, b) = Self.pair()
        try a.send([.json(Data(#"{"value":{"kind":"file","name":"x","mode":420}}"#.utf8)), .chunk(stream: 0, Data([1])), .chunk(stream: 0, Data()), .json(Data(#"{"value":{"bytes":1,"sha256":"00"}}"#.utf8))])
        #expect(throws: ViyError.self) { try Transfer.receive(path("out/x"), asked: nil, replace: false, b) }
        #expect(names("out").isEmpty)
    }
}
