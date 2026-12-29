import Foundation
import Testing
@testable import ViyCore
import ViyProtocol
@testable import ViyTest

/// Small applications, archives and packages in a folder that goes away afterwards. Nothing is signed with a certificate.
final class Shelf {
    let folder = FileManager.default.temporaryDirectory.appending(path: "viy-shelf-\(UUID().uuidString)")
    var archives: Archives { Archives(folder: folder.appending(path: "unpacked")) }
    var releases: URL { folder.appending(path: "releases") }
    init() throws { try FileManager.default.createDirectory(at: releases, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// `knownBy`: a designated requirement that is the same in all versions, as a certificate gives; nil for a plain ad-hoc signature.
    @discardableResult
    func app(_ version: String, build: String? = nil, id: String = "com.example.notes", name: String = "Notes", in place: String? = nil, knownBy: String? = "identifier \"com.example.notes\"", signed: Bool = true,
             info more: [String: Any] = [:], _ inside: (URL) throws -> Void = { _ in }) throws -> URL {
        let app = folder.appending(path: place ?? "made/\(UUID().uuidString)").appending(path: "\(name).app"), files = FileManager.default
        try files.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try files.copyItem(at: URL(filePath: "/usr/bin/true"), to: app.appending(path: "Contents/MacOS/\(name)"))
        var info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": name, "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
        info["CFBundleVersion"] = build
        info.merge(more) { $1 }
        try Self.write(info, app.appending(path: "Contents/Info.plist"))
        try inside(app)
        if signed { try Self.sign(app, knownBy) }
        return app
    }
    static func sign(_ file: URL, _ knownBy: String?) throws {
        if let knownBy { try Archives.run("/usr/bin/codesign", "-f", "-s", "-", "-r=designated => \(knownBy)", file.path) } else { try Archives.run("/usr/bin/codesign", "-f", "-s", "-", file.path) }
    }
    static func write(_ plist: [String: Any], _ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: file)
    }

    @discardableResult func zip(_ what: URL, _ name: String) throws -> URL { let to = releases.appending(path: name); try Archives.run("/usr/bin/ditto", "-c", "-k", "--keepParent", what.path, to.path); return to }
    @discardableResult func dmg(_ what: URL, _ name: String) throws -> URL {
        let to = releases.appending(path: name)
        // Unlike create it mounts nothing, which takes long on a busy Mac.
        try Archives.run("/usr/bin/hdiutil", "makehybrid", "-quiet", "-hfs", "-o", to.path, what.deletingLastPathComponent().path)
        return to
    }
    /// One component, or with `product` around it, as an installer for people has.
    @discardableResult func pkg(_ app: URL, _ name: String, to place: String = "/Applications", product: Bool = false) throws -> URL {
        let to = releases.appending(path: name), part = product ? folder.appending(path: "part-\(UUID().uuidString).pkg") : to
        try Archives.run("/usr/bin/pkgbuild", "--root", app.deletingLastPathComponent().path, "--identifier", "com.example.pkg", "--version", "1", "--install-location", place, part.path)
        if product { try Archives.run("/usr/bin/productbuild", "--package", part.path, to.path) }
        return to
    }
    func all(_ ids: String...) throws -> AppVersions { try AppVersions(in: releases, ids, archives) { _ in } }
    func one(_ file: URL, _ ids: String...) throws -> AppVersion { try AppVersion(file, ids, archives) }
}

/// One after another: they wait for other programs, and all at once they would hold up the tests that measure time.
@Suite(.serialized) struct AppVersionTests {
    /// What is in it was copied as it was, with its links.
    @Test func aFolderWithTheNameOfAnArchiveIsAFolder() throws {
        let s = try Shelf(), app = try s.app("1.0", in: "image/Old.zip")
        try FileManager.default.createSymbolicLink(at: app.deletingLastPathComponent().appending(path: "way"), withDestinationURL: s.releases)
        let found = try s.one(s.dmg(app.deletingLastPathComponent(), "Notes.dmg"))
        #expect(found.version == "1.0")
        let all = FileManager.default.enumerator(atPath: s.folder.appending(path: "unpacked").path)?.compactMap { $0 as? String } ?? []
        #expect(all.contains { $0.hasSuffix("Notes.app") } && !all.contains { $0.hasSuffix("way") })
    }

    @Test(arguments: [("1.9", "1.10"), ("1.9.9", "2"), ("2.0b1", "2.0"), ("2.0b1", "2.0b2"), ("2.0-beta.2", "2.0-rc.1"), ("1.0", "1.0.1"), ("v1.2", "1.3"), ("2.0.beta", "2.0.1"), ("09.1", "9.2"), ("2024.12", "2025.1"),
                      ("99999999999999999999998", "99999999999999999999999")])
    func theFirstIsOlder(_ a: String, _ b: String) {
        #expect(VersionOrder.compare(a, b) == .orderedAscending)
        #expect(VersionOrder.compare(b, a) == .orderedDescending)
    }
    @Test(arguments: [("1", "1.0.0"), ("v2.1", "2.1"), ("1.0+5", "1.0+7"), ("1.01", "1.1"), ("1.0 b1", "1.0B1"), ("", "")])
    func bothAreTheSame(_ a: String, _ b: String) { #expect(VersionOrder.compare(a, b) == .orderedSame) }

    @Test func everyKindOfFileIsRead() throws {
        let s = try Shelf()
        try s.zip(s.app("1.9", build: "7"), "notes-1.9.zip")
        try s.dmg(s.app("1.10"), "notes-1.10.dmg")
        try s.pkg(s.app("2.0b1"), "notes-2.0b1.pkg", product: true)
        try s.app("2.0", in: "releases/new")
        for other in [".DS_Store", ".hidden.zip", "readme.txt"] { try Data("read me".utf8).write(to: s.releases.appending(path: other)) }
        let all = try s.all()
        #expect(all.map(\.version) == ["1.9", "1.10", "2.0b1", "2.0"])
        #expect(all.map(\.description) == ["Notes 1.9 (7)", "Notes 1.10", "Notes 2.0b1", "Notes 2.0"])
        #expect(all.allSatisfy { $0.id == "com.example.notes" && $0.path == "/Applications/Notes.app" && $0.name == "Notes" })
        #expect(all.last(3).map(\.version) == ["1.10", "2.0b1", "2.0"] && all.last(9).count == 4)
        #expect(all.oldest.version == "1.9" && all.newest.version == "2.0" && all.oldest.isOlder(than: "1.10"))
        #expect(all.map { $0.installer != nil } == [false, false, true, false])
        // Still whole after it was unpacked: macOS would not start it otherwise. Not --strict, because makehybrid leaves a mark of the Finder.
        for v in all { try Archives.run("/usr/bin/codesign", "--verify", v.app.path) }
    }

    @Test func whatWasUnpackedIsKeptUntilTheArchiveChanges() throws {
        let s = try Shelf()
        let file = try s.zip(s.app("1.0"), "notes.zip"), first = try s.one(file)
        let mark = first.app.appending(path: "mark")
        try Data().write(to: mark)
        #expect(try s.one(file) == first && FileManager.default.fileExists(atPath: mark.path))
        try FileManager.default.removeItem(at: file)
        try s.zip(s.app("1.1"), "notes.zip")
        let second = try s.one(file)
        #expect(second.version == "1.1" && second.app != first.app)
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.archives.folder.path).count == 2)
        // A day later the old one is of no use to anybody.
        let old = try FileManager.default.contentsOfDirectory(at: s.archives.folder, includingPropertiesForKeys: nil)
        for var e in old { var v = URLResourceValues(); v.creationDate = Date().addingTimeInterval(-90000); try e.setResourceValues(v) }
        _ = try s.one(s.zip(s.app("1.2"), "other.zip"))
        #expect(!FileManager.default.fileExists(atPath: first.app.path) && FileManager.default.fileExists(atPath: second.app.path))
    }

    @Test func aPackageTellsWhereItInstalls() throws {
        let s = try Shelf()
        #expect(try s.one(s.pkg(s.app("1.0"), "a.pkg", to: "/Applications/Example")).path == "/Applications/Example/Notes.app")
        // Everything of the application lies in the package without its folder.
        let app = try s.app("1.0", in: "bare"), to = s.releases.appending(path: "b.pkg")
        try Archives.run("/usr/bin/pkgbuild", "--root", app.path, "--identifier", "com.example.bare", "--version", "1", "--install-location", "/Applications/Notes.app", to.path)
        let v = try s.one(to)
        #expect(v.path == "/Applications/Notes.app" && v.name == "Notes" && v.version == "1.0" && v.signature.hash != nil)
    }

    @Test func anInstallerInsideOfADiskImageIsFound() throws {
        let s = try Shelf()
        let pkg = s.folder.appending(path: "disk/Notes.pkg")
        try FileManager.default.createDirectory(at: pkg.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: s.pkg(s.app("3.0"), "Notes.pkg"), to: pkg)
        let v = try s.one(s.dmg(pkg, "notes.dmg"))
        #expect(v.version == "3.0" && v.installer?.lastPathComponent == "Notes.pkg" && v.file.lastPathComponent == "notes.dmg")
        #expect(v.installer?.path.hasPrefix(s.archives.folder.resolvingSymlinksInPath().path) == true)
    }

    @Test func severalApplicationsHaveToBeNamed() throws {
        let s = try Shelf()
        try s.app("1.0", in: "releases/1"); try s.app("5.0", id: "com.example.other", name: "Other", in: "releases/1")
        #expect(throws: ViyError.self) { try s.all() }
        let said = #expect(throws: ViyError.self) { try s.all() }
        #expect(said?.message.contains("com.example.notes (Notes.app), com.example.other (Other.app)") == true)
        #expect(try s.all("com.example.other").map(\.version) == ["5.0"])
        // An identifier may have changed since the first version.
        #expect(try s.all("com.example.other", "com.example.notes").map(\.version) == ["1.0", "5.0"])
    }

    @Test func aHelperIsNotTheApplication() throws {
        let s = try Shelf()
        let app = try s.app("1.0", in: "both"), extra = try s.app("9.0", id: "com.example.remove", name: "Remove Notes", in: "both/Extras")
        let file = try s.zip(app.deletingLastPathComponent(), "notes.zip")
        #expect(try s.one(file).id == "com.example.notes")
        #expect(try s.one(file, "com.example.remove").name == extra.deletingPathExtension().lastPathComponent)
    }

    @Test func oneFileOfEachVersionIsTaken() throws {
        let s = try Shelf()
        let app = try s.app("1.0", build: "3")
        try s.pkg(app, "a.pkg"); try s.zip(app, "b.zip"); try s.zip(s.app("1.0", build: "4"), "c.zip")
        #expect(try s.all().map(\.file.lastPathComponent) == ["b.zip", "c.zip"])
    }

    @Test func messagesSayWhatIsWrong() throws {
        let s = try Shelf()
        func said(_ body: () throws -> Void) -> String { do { try body(); return "" } catch { return "\(error)" } }
        #expect(said { _ = try s.all() }.contains("There is no version of an application in"))
        #expect(said { _ = try AppVersions(in: s.folder.appending(path: "nothing"), [], s.archives) { _ in } }.contains("There is no folder"))
        let text = s.releases.appending(path: "bad.zip")
        try Data("not a zip".utf8).write(to: text)
        #expect(said { _ = try s.all() }.contains("bad.zip can't be unpacked: ditto ended with"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.archives.folder.path).isEmpty)
        try FileManager.default.removeItem(at: text)
        try s.zip(text.deletingLastPathComponent(), "../empty.zip")
        #expect(said { _ = try s.one(s.folder.appending(path: "empty.zip")) }.contains("There is no application in"))
        #expect(said { _ = try s.one(s.folder.appending(path: "none.zip")) }.contains("is not there"))
        #expect(said { _ = try s.one(s.app("1.0", info: ["CFBundleIdentifier": ""])) }.contains("has no CFBundleIdentifier"))
    }

    /// What a test file calls: the error of a step, and no other one.
    @Test func aTestGetsTheErrorOfAStep() throws {
        let s = try Shelf()
        #expect(throws: VMTestError.self) { try AppVersion(s.folder.appending(path: "none.zip")) }
        #expect(#expect(throws: VMTestError.self) { try AppVersions(in: s.releases) }?.message.hasPrefix("There is no version of an application in") == true)
    }

    /// The images often lie on an external disk, and what was unpacked lies beside them.
    @Test func aDiskImageIsReadAlsoWhenTheImagesLieOnAnExternalDisk() throws {
        let s = try Shelf(), image = s.folder.appending(path: "external.dmg"), disk = s.folder.appending(path: "external")
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: false)
        try Archives.run("/usr/bin/hdiutil", "create", "-quiet", "-size", "20m", "-fs", "APFS", "-volname", "viy-external", image.path)
        try Archives.run("/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-noautoopen", "-owners", "off", "-mountpoint", disk.path, image.path)
        defer { _ = try? Archives.run("/usr/bin/hdiutil", "detach", "-quiet", "-force", disk.path) }
        #expect(try AppVersion(s.dmg(s.app("1.5"), "notes.dmg"), [], Archives(folder: disk.appending(path: "unpacked"))).version == "1.5")
    }

    @Test func aLockedDiskImageAsksNobody() throws {
        let s = try Shelf()
        let to = s.releases.appending(path: "locked.dmg"), p = Process(), i = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/hdiutil"); p.arguments = ["create", "-quiet", "-encryption", "AES-256", "-stdinpass", "-size", "1m", "-layout", "NONE", to.path]; p.standardInput = i
        try p.run()
        i.fileHandleForWriting.write(Data("test".utf8)); try i.fileHandleForWriting.close(); p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let e = #expect(throws: ViyError.self) { try s.one(to) }
        #expect(e?.message.contains("has a password") == true)
    }

    @Test func macOSKnowsTheApplicationByItsRequirement() throws {
        let s = try Shelf()
        let old = try s.one(s.app("1.0")), new = try s.one(s.app("2.0"))
        #expect(old.signature.requirement == "identifier \"com.example.notes\"" && old.signature.isAdHoc && old.signature.team == nil)
        #expect(old.signature.hash?.count == 40 && old.signature.hash != new.signature.hash)
        #expect(new.permissionsLost(since: old) == nil)

        #expect(try s.one(s.app("2.0", id: "com.example.pad", knownBy: nil)).permissionsLost(since: old) == "the identifier is com.example.pad now, and was com.example.notes: for macOS this is another application")
        let plain = try s.one(s.app("1.0", knownBy: nil))
        #expect(new.permissionsLost(since: plain) == "Notes 1.0 was signed without a certificate, so macOS knows only that one build")
        #expect(plain.permissionsLost(since: plain) == nil)
        let strict = try s.one(s.app("1.0", knownBy: "identifier \"com.example.notes\" and anchor apple"))
        #expect(new.permissionsLost(since: strict)?.contains("does not meet what macOS remembers of Notes 1.0: identifier \"com.example.notes\" and anchor apple") == true)

        let broken = try s.app("2.0")
        try Data("more".utf8).write(to: broken.appending(path: "Contents/Info.plist.new"))
        try FileManager.default.moveItem(at: broken.appending(path: "Contents/Info.plist"), to: broken.appending(path: "Contents/old"))
        try Shelf.write(["CFBundleIdentifier": "com.example.notes", "CFBundleExecutable": "Notes", "CFBundleVersion": "3"], broken.appending(path: "Contents/Info.plist"))
        #expect(try s.one(broken).permissionsLost(since: old)?.contains("the signature of Notes 3 is broken") == true)
    }
}
