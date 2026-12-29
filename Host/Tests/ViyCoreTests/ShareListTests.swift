import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct ShareListTests {
    let t = TestHome()
    private func folder(_ name: String) throws -> URL {
        let url = t.home.url.appending(path: "mine/\(name)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    /// A VM whose `viy.json` names folders, as one from somebody else.
    private func foreign(_ name: String, _ shares: [SharedFolder], in home: TestHome? = nil) throws {
        var b = try (home ?? t).add(.vms, name)
        b.meta.extras = VMExtras(); b.meta.extras?.shares = shares
        try b.save()
    }
    private func check(_ name: String, _ home: Home? = nil) -> ViyError.Code? { code { try (home ?? t.home).checkAllowed((home ?? t.home).open(.vms, name), support: t.support) } }
    private func share(_ url: URL, _ writable: Bool = false) -> SharedFolder { SharedFolder(url, writable: writable, besides: []) }

    @Test func aFolderThatIsNotInTheListStopsTheStart() throws {
        try t.home.learnShares(support: t.support)
        let docs = try folder("docs"), inside = try folder("docs/in")
        try foreign("a", [share(docs)])
        #expect(check("a") == .shareNotAllowed)
        try t.home.allow([share(docs)], support: t.support)
        #expect(check("a") == nil)
        // One list for all, with what is inside; not for writing, and not for what only looks like it is inside.
        try foreign("b", [share(inside)]); #expect(check("b") == nil)
        for (i, s) in [share(docs, true), share(inside, true), share(try folder("docs2")), SharedFolder(name: "x", path: docs.path + "/../docs2"), share(docs.deletingLastPathComponent())].enumerated() {
            try foreign("c\(i)", [s]); #expect(check("c\(i)") == .shareNotAllowed, "\(s.path)")
        }
        try t.home.allow([share(docs, true)], support: t.support)
        #expect(check("c0") == nil && check("c1") == nil && check("a") == nil)
        try t.home.disallow(share(docs).path, support: t.support)
        #expect(check("a") == .shareNotAllowed)
        #expect(code { try t.home.disallow(share(docs).path, support: t.support) } == .badRequest)
    }

    @Test func oneFolderHasTwoPaths() throws {
        let short = URL(filePath: "/tmp/viy-share-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: short, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: short) }
        try t.home.learnShares(support: t.support)
        for path in [short.path, "/private" + short.path] { try foreign("v\(path.count)", [SharedFolder(name: "x", path: path, writable: true)]) }
        try t.home.allow([share(short, true)], support: t.support)
        // Products of builds, which run in VMs and tell what ran.
        let built = XcodeProject.folder(t.support); try FileManager.default.createDirectory(at: built, withIntermediateDirectories: true)
        #expect(code { try t.home.check(shares: [SharedFolder(name: "x", path: HostPath(built.path).path, writable: true)], of: "a", support: t.support) } == .badRequest)
        for path in [short.path, "/private" + short.path] { #expect(check("v\(path.count)") == nil && code { try t.home.check(shares: [SharedFolder(name: "x", path: path, writable: true)], of: "a", support: t.support) } == nil, "\(path)") }
    }

    @Test func whatWasThereBeforeTheListIsNotAskedAbout() throws {
        let docs = share(try folder("docs"), true), more = share(try folder("more"))
        try foreign("old", [docs])
        #expect(check("old") == nil, "the first look makes the list")
        try foreign("new", [more])
        #expect(check("new") == .shareNotAllowed)
        // Only once: a list that can't be read does not begin anew.
        try Data("{".utf8).write(to: ShareList.file(t.support))
        #expect(check("old") == .shareNotAllowed)
        try t.home.allow([docs], support: t.support)
        #expect(check("old") == nil && check("new") == .shareNotAllowed)
    }

    @Test func VMsOfSomebodyElseComeAfterTheList() throws {
        let theirs = TestHome(), other = TestHome(), docs = share(try folder("docs"))
        try foreign("x", [docs], in: theirs); try foreign("y", [docs], in: other)
        try Preferences.update(support: t.support) { $0.home = t.home.url.path }
        try Home.add(folder: theirs.home.folder(.vms), support: t.support, environment: [:])
        #expect(check("x", Home.current(environment: [:], support: t.support)) == .shareNotAllowed)
        // The same for a main folder.
        try Home.save(other.home.url, support: other.support)
        #expect(code { try other.home.checkAllowed(other.home.open(.vms, "y"), support: other.support) } == .shareNotAllowed)
    }

    @Test func sharingWithOneVMAllowsTheFolderAndNothingElse() throws {
        try t.home.learnShares(support: t.support)
        let theirs = share(try folder("theirs")), mine = try folder("mine")
        try foreign("a", [theirs])
        let b = try t.home.configure("a", support: t.support) { $0.shares.append(SharedFolder(mine, besides: $0.shares)) }
        #expect(try t.home.strangeShares(b, support: t.support) == [theirs])
        try t.home.configure("a", support: t.support) { $0.shares.removeAll { $0 == theirs } }
        #expect(check("a") == nil)
        // A copy needs nothing of its own.
        try t.home.clone("a", to: "copy")
        #expect(check("copy") == nil)
    }

    @Test func manyWritersLoseNothing() throws {
        DispatchQueue.concurrentPerform(iterations: 20) { i in try! ShareList.update(t.support) { $0.add(SharedFolder(name: "\(i)", path: "/x/\(i)")) } }
        #expect(ShareList.read(t.support)?.folders.count == 20)
    }

    @Test func theListIsNotForVMs() throws {
        try t.home.learnShares(support: t.support)
        #expect(code { try t.home.allow([share(t.support, true)], support: t.support) } == .badRequest)
        #expect(try t.home.protectedPlaces(support: t.support, programs: []).contains(HostPath(ShareList.file(t.support).path)))
    }
}
