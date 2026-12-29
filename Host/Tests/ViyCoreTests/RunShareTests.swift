import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct RunShareTests {
    let t = TestHome()
    private func folder(_ name: String) throws -> URL {
        let url = t.home.url.appending(path: "mine/\(name)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func check(_ shares: [SharedFolder], _ kept: [SharedFolder] = []) -> ViyError? {
        do { try t.home.check(forRun: shares, besides: kept, support: t.support); return nil } catch { return error as? ViyError }
    }

    @Test(arguments: [("src:/a", "src", "/a", false), ("src:/a:rw", "src", "/a", true), ("my files:/a b/c", "my files", "/a b/c", false), ("x:/a:b/c:d", "x", "/a:b/c:d", false), ("x:/a:b:rw", "x", "/a:b", true),
                      ("x:/a:rw/", "x", "/a:rw/", false), ("x:/a:rw:rw", "x", "/a:rw", true), ("x:here", "x", "here", false)])
    func theNameEndsAtTheFirstColon(_ text: String, _ name: String, _ path: String, _ writable: Bool) throws {
        #expect(try SharedFolder.parse(text) == SharedFolder(name: name, path: path, writable: writable))
    }

    @Test(arguments: ["/a", "~/Projects", "here", "/a:rw", "./a:rw", ":/a", "x:", "x::rw", ".x:/a", "a\nb:/a"]) func whatHasNoNameOrNoFolderIsRefused(_ text: String) {
        #expect(code { _ = try SharedFolder.parse(text) } == .badRequest)
    }

    /// The runner gets it as a word, and has to read the same.
    @Test func theRunnerReadsWhatWasMeant() throws {
        for name in ["plain", "with space", "co:lon", "ends:rw"] {
            let url = try folder(name)
            for writable in [false, true] {
                let s = try SharedFolder(forRun: "n:\(url.path)" + (writable ? ":rw" : "/"))
                #expect(s.isThere && s.writable == writable && s.path.hasSuffix(name), "\(s)")
                let back = try SharedFolder.parse(s.word)
                #expect(back.name == s.name && back.writable == writable && URL(filePath: back.path).standardizedFileURL.path == s.path && check([back]) == nil, "\(s.word)")
            }
        }
    }

    @Test func theHomeFolderAndLinksAreFollowedOnce() throws {
        #expect(try SharedFolder(forRun: "h:~").path == SharedFolder(FileManager.default.homeDirectoryForCurrentUser, besides: []).path)
        let real = try folder("real"), link = t.home.url.appending(path: "mine/link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(try SharedFolder(forRun: "l:\(link.path)").path.hasSuffix("mine/real"))
        // A link that has come between the check and the start.
        #expect(check([try SharedFolder.parse("l:\(link.path)")])?.message.contains("through a link") == true)
    }

    @Test func namesDoNotClash() throws {
        let a = try SharedFolder(forRun: "Src:\(folder("a").path)"), b = try SharedFolder(forRun: "src:\(folder("b").path)"), c = try SharedFolder(forRun: "c:\(folder("a").path):rw")
        #expect(check([a, b])?.code == .badRequest)
        #expect(check([a], [b])?.hint?.contains("another name") == true)
        // The same folder may be there twice.
        #expect(check([a, c]) == nil && check([c], [a]) == nil)
    }

    @Test func neitherTheListNorTheSettingsAreTouched() throws {
        try t.home.learnShares(support: t.support); try t.add(.vms, "v")
        let s = try SharedFolder(forRun: "x:\(folder("a").path):rw")
        #expect(check([s]) == nil)
        #expect(try t.home.shareList(support: t.support).folders.isEmpty && t.home.open(.vms, "v").meta.extras == nil)
    }

    @Test func thePlacesOfViyVMStayClosed() throws {
        try FileManager.default.createDirectory(at: t.home.folder(.vms), withIntermediateDirectories: true); try t.home.learnShares(support: t.support)
        for place in [t.home.url, t.home.folder(.vms), t.support] {
            #expect(check([try SharedFolder(forRun: "x:\(place.path):rw")])?.message.contains("can't be shared for writing") == true, "\(place.path)")
        }
        let gone = try #require(check([try SharedFolder.parse("x:/none/such")]))
        #expect(gone.code == .badRequest && gone.hint?.contains("leave out --share x:/none/such") == true)
        #expect(throws: ViyError.self) { try SharedFolder(forRun: "x:/none/such:ro") }
    }

    /// As text it would be the whole disk.
    @Test func aFolderThatIsNotThereLeadsNowhere() throws {
        let up = String(repeating: "/..", count: 40), none = "/private/tmp/viy-none-\(UUID().uuidString)" + up
        for path in [none, "viy-none-\(UUID().uuidString)" + up, "~/viy-none-\(UUID().uuidString)" + up] {
            #expect(code { _ = try SharedFolder(forRun: "x:\(path)") } == .badRequest, "\(path)")
        }
        // The same for viy set --share and viy config shares add.
        try t.add(.vms, "v")
        for path in [none, "viy-none-\(UUID().uuidString)" + up] {
            let s = SharedFolder(name: "x", path: SharedFolder(URL(fileURLWithPath: path), besides: []).path)
            #expect(!s.isThere, "\(s.path)")
            #expect(code { try t.home.allow([s], support: t.support) } == .badRequest)
            #expect(code { try t.home.configure("v", support: t.support) { $0.shares = [s] } } == .badRequest)
        }
        // Where the folder is there, the way up is followed.
        #expect(try SharedFolder(forRun: "x:\(folder("a/b").path)/..").path.hasSuffix("mine/a"))
    }

    /// A name may begin with a dash, which must not look like the next option.
    @Test func theRunnerGetsEachShareAsOneWord() throws {
        let vm = try t.add(.vms, "v"), program = t.home.url.appending(path: "viy")
        try Data("#!/bin/sh\nprintf '<%s>' \"$@\"\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        let s = try SharedFolder(forRun: "-data:\(folder("a b").path):rw")
        #expect(code { try t.home.start("v", executable: program, shares: [s]) } == .vmFailed, "it ends at once")
        #expect(try String(contentsOf: vm.log, encoding: .utf8) == "<run><v><--share=-data:\(s.path):rw>")
    }
}
