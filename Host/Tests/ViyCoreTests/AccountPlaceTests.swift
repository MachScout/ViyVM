import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct AccountPlaceTests {
    private func at(_ id: String?, _ page: String? = nil) -> AccountPlace { AccountPlace(app: AppInfo(pid: 5, name: "A", bundleID: id), page: page) }
    private let safari = "com.apple.Safari", chrome = "com.google.Chrome", terminal = "com.apple.Terminal"

    @Test func sitesAreWrittenInOneWay() throws {
        for (text, site) in [("Login.Example.com", "https://login.example.com"), ("https://a.example:443/x?y", "https://a.example"), ("http://localhost:8080", "http://localhost:8080"), ("*.example.com", "https://*.example.com"), ("http://*.a.example:81", "http://*.a.example:81")] {
            #expect(try AccountBinding.site(text) == site && AccountBinding.site(site) == site)
        }
        for bad in ["", "*", "*.com", "a b", "ftp://a.example", "https://", "a.*.example", "*.*.example.com", "me@a.example", "*.1.2.3", "file:///x"] { #expect(throws: ViyError.self, "\(bad)") { try AccountBinding.site(bad) } }
        for bad in ["", "Safari", "com.apple/x", "a b.c", ".a.b"] { #expect(throws: ViyError.self, "\(bad)") { try AccountBinding.app(bad) } }
    }

    @Test func aSiteIsNotMistakenForAnother() {
        #expect(AccountBinding.fits("https://a.example", "https://a.example") && AccountBinding.fits("https://*.a.example", "https://x.y.a.example"))
        for p in ["http://x.a.example", "https://a.example", "https://xa.example", "https://x.a.example.evil", "https://x.a.example:8443", "https://.a.example"] { #expect(!AccountBinding.fits("https://*.a.example", p), "\(p)") }
        #expect(!AccountBinding.fits("https://a.example", "https://a.example:8443") && !AccountBinding.fits("https://a.example", "https://b.a.example"))
    }

    @Test func aBindingDecides() throws {
        let page = "https://a.example"
        #expect(AccountBinding().allows(AccountPlace()) && AccountBinding().allows(at(chrome)), "accounts of before go everywhere")
        let app = try AccountBinding(apps: [terminal], sites: [])
        #expect(app.allows(at(terminal)) && !app.allows(at(safari, page)) && !app.allows(at(nil)) && !app.allows(AccountPlace()))
        let site = try AccountBinding(apps: [], sites: ["a.example"])
        #expect(site.allows(at(safari, page)) && !site.allows(at(safari)) && !site.allows(at(terminal)) && !site.allows(at(terminal, page)) && !site.allows(at(chrome, page)), "only Safari tells the page of every frame")
        let both = try AccountBinding(apps: [terminal], sites: ["a.example"])
        #expect(both.allows(at(terminal)) && both.allows(at(safari, page)) && !both.allows(at(safari, "https://b.example")))
        let all = try AccountBinding(apps: [safari], sites: []); #expect(all.allows(at(safari, "https://b.example")) && all.allows(at(safari)))
        do { try site.check(at(safari, "https://b.example"), account: "mail"); Issue.record("allowed") } catch {
            let e = error as! ViyError; #expect(e.code == .wrongPlace && e.message.contains("https://a.example") && e.message.contains("https://b.example"))
        }
    }

    @Test func whatAnAnswerIsAbout() {
        #expect(at(terminal).key == terminal && at(safari, "https://a.example").key == "\(safari) / https://a.example")
        #expect(at(safari).key == nil && at(chrome, "https://a.example").key == nil && at(nil).key == nil && at("").key == nil && AccountPlace().key == nil)
        // A page inside another application, of which nobody knows from where it comes.
        #expect(at(terminal, "").key == nil && at(safari, "").key == nil && at(terminal, "").lines.last == "page from: unknown" && at(safari, "").site == nil)
        // The page chooses the name of its field, and must not write lines of its own into the question.
        let f = AccountPlace(FocusInfo(accessibility: true, app: AppInfo(pid: 5, name: "Safari", bundleID: safari), field: .init(role: "TextField", name: "P\napplication: Bank", editable: true, secure: true), token: "t"))
        #expect(f.lines.count == 3 && f.lines[0] == "into: the password field \"P application: Bank\"" && f.lines[2] == "page from: unknown")
    }

    @Test func loosening() throws {
        func loose(_ a: [String], _ s: [String], _ b: [String], _ t: [String]) throws -> Bool { try AccountBinding(apps: b, sites: t).isLooser(than: AccountBinding(apps: a, sites: s)) }
        #expect(try !loose([], [], [terminal], []) && !loose([terminal], ["a.example"], [terminal], ["a.example"]) && !loose([safari], [], [safari], ["a.example"]))
        // Without its only browser a list opens Safari.
        #expect(try loose([chrome, terminal], ["a.example"], [terminal], ["a.example"]) && !loose([chrome, terminal], [], [terminal], []) && !loose([safari], ["a.example"], [], ["a.example"]))
        #expect(try loose([terminal], [], [], []) && loose([terminal], [], [safari], []) && loose([], ["a.example"], [], ["b.example"]) && loose([safari], ["a.example"], [safari], []) && loose([terminal], [], [terminal], ["a.example"]))
    }
}

@Suite struct AccountUseTests {
    private func home() throws -> TestHome {
        let t = TestHome(); try t.add(.images, "tahoe")
        for (n, origin) in [("a", "tahoe"), ("b", "tahoe"), ("own", nil)] as [(String, String?)] { var v = try t.add(.vms, n); v.meta.origin = origin; try v.save() }
        return t
    }
    private func store(_ names: String...) -> InMemoryCredentialStore { InMemoryCredentialStore(Dictionary(uniqueKeysWithValues: names.map { ($0, Credential(fields: ["password": Secret("x")])) })) }

    @Test func onlyTheAccountThatIsTypedHasUsers() throws {
        let t = try home()
        #expect(AccountUse(t.home, known: ["macos:tahoe", "macos", "mail"]).users == ["macos:tahoe": ["image tahoe", "VM a", "VM b"], "macos": ["VM own"]])
        #expect(AccountUse(t.home, known: ["macos:a", "macos:tahoe"]).users["macos:a"] == ["VM a"])
        func build(_ options: String) throws {
            let f = t.home.buildsFolder.appending(path: "new"); try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            try Data(#"{"options":{\#(options)}}"#.utf8).write(to: f.appending(path: "build.json"))
        }
        let all: Set = ["macos:new", "work"]
        try build(""); #expect(AccountUse(t.home, known: all).users == ["macos:new": ["unfinished image new"]])
        try build(#""accountName":"work","machine":{"automatic":true}"#); #expect(AccountUse(t.home, known: all).users == ["work": ["unfinished VM new"]])
        for none in [#""accountFile":"file:///a.json""#, #""machine":{}"#] { try build(none); #expect(AccountUse(t.home, known: all).users.isEmpty) }
        #expect(AccountUse(t.home, known: []).whole)
        try Data("{".utf8).write(to: t.home.bundleURL(.vms, "a").appending(path: "config.json"))
        #expect(!AccountUse(t.home, known: []).whole)
        #expect(AccountUse.words(["a", "b", "c", "d", "e"]) == "a, b, c, d, e" && AccountUse.words(["a", "b", "c", "d", "e", "f"]) == "a, b, c, d and 2 more")
    }

    /// An automatic installation names the account in the VM, and an image made from that VM and its copies still log in with it.
    @Test func theAccountOfADeletedVMIsStillUsedByItsImage() throws {
        let t = TestHome(); var vm = try t.add(.vms, "made"); vm.meta.macAccount = "macos:made"; try vm.save()
        let store = store("macos:made", "macos")
        try t.home.clone("made", to: "img", kind: .images); try t.home.clone("img", to: "copy"); try t.home.deleteVM("made")
        #expect(AccountUse.afterDeleting("made", names: MacAccount.names(vm: "made", vm.meta), t.home, store)?.contains("still used by: image img, VM copy") == true)
        #expect(try store.resolve("macos", vm: "copy", meta: t.home.open(.vms, "copy").meta) == store.find("macos:made"))
    }

    @Test func deletingTellsWhatStays() throws {
        let t = try home(), names = ["macos:tahoe", "macos"]
        func after(_ n: String, _ names: [String], _ s: InMemoryCredentialStore) -> String? { AccountUse.afterDeleting(n, names: names, t.home, s) }
        #expect(after("c", ["macos:c"] + names, store("macos:tahoe")) == nil, "one of many copies")
        #expect(after("tahoe", names, store("macos:tahoe"))?.contains("still used by: image tahoe, VM a, VM b") == true)
        #expect(after("c", ["macos:c"] + names, store("macos:c", "macos:tahoe"))?.hasSuffix("viy credentials remove macos:c") == true)
        #expect(after("c", names, store("macos")) == nil && after("c", ["macos:c"], store()) == nil, "the one for all is nobody's in particular")
        let s = store("macos:c"); _ = after("c", ["macos:c"], s); #expect(s.read("macos:c") != nil, "it only tells")
    }
}
