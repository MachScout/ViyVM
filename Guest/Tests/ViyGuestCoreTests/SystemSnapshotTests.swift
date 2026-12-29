import Foundation
import Testing
@testable import ViyGuestCore
import ViyProtocol

/// Files are those of a temporary folder; nothing of this Mac is looked at.
@Suite struct SystemSnapshotTests {
    /// Real path, for links are not followed.
    private final class Folder {
        let path: String
        init() { let p = FileManager.default.temporaryDirectory.appendingPathComponent("viy-\(UUID().uuidString)").path; mkdir(p, 0o755); path = String(cString: realpath(p, nil)) }
        deinit { chmod(path + "/closed", 0o755); try? FileManager.default.removeItem(atPath: path) }
        func write(_ name: String, _ text: String = "text") {
            let p = path + "/" + name
            try! FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try! Data(text.utf8).write(to: URL(fileURLWithPath: p))
        }
        /// Another time of writing, without waiting for it.
        func touch(_ name: String) { try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: path + "/" + name) }
        func remove(_ name: String) { try! FileManager.default.removeItem(atPath: path + "/" + name) }
        func read(_ places: [SystemPlace], leftOut: [LeftOut] = [], homes: [String] = [], limit: Double = 30) -> FileTable { FileWalk(places, homes: homes, leftOut: leftOut, limit: limit).read() }
    }
    private func told(_ c: [SystemChange], _ f: Folder) -> [String] { SystemChange.sorted(c).map { "\($0.kind.rawValue) \($0.id.replacingOccurrences(of: f.path, with: ""))" } }

    @Test func filesThatCameWentAndChanged() throws {
        let f = Folder()
        f.write("a/same"); f.write("a/other", "1234"); f.write("a/gone"); f.write("a/mode"); f.write("b/rewritten"); f.write("b/longer")
        symlink("same", f.path + "/a/link")
        let whole = [SystemPlace(path: f.path, look: .whole(hash: true), why: "")], old = f.read(whole)
        #expect(old.count == 10 && old.unread.isEmpty)
        #expect(try old.changes(to: f.read(whole)).isEmpty)

        f.write("a/other", "4321"); f.remove("a/gone"); chmod(f.path + "/a/mode", 0o4755); f.write("b/rewritten"); f.touch("b/rewritten"); f.write("b/longer", "longer text"); f.write("c/d/new")
        f.remove("a/link"); symlink("other", f.path + "/a/link")
        let c = try old.changes(to: f.read(whole))
        // What was written again with the same contents is no change.
        #expect(told(c, f) == ["removed /a/gone", "changed /a/link", "changed /a/mode", "changed /a/other", "changed /b/longer", "added /c", "added /c/d", "added /c/d/new"])
        func of(_ n: String) -> SystemChange { c.first { $0.id == f.path + n }! }
        #expect(of("/a/link").before == ["to": "same"] && of("/a/link").facts == ["to": "other"])
        #expect(of("/a/mode").facts == ["mode": "4755"] && of("/a/other").facts == ["contents": "new"] && of("/b/longer").facts == ["size": "11"])
        #expect(of("/c/d/new").facts["type"] == "file" && of("/c/d/new").facts["owner"]?.contains(":") == true)
    }

    /// Without the contents the time of writing has to do.
    @Test func filesThatAreNotReadChangeWithTheirTime() throws {
        let f = Folder(); f.write("x")
        let place = [SystemPlace(path: f.path, look: .whole(hash: false), why: "")], old = f.read(place)
        f.touch("x")
        #expect(try old.changes(to: f.read(place)).map(\.facts) == [["written": "1970-01-12T13:46:40Z"]])
    }

    @Test func placesHaveTheirOwnRules() throws {
        let f = Folder(), home = f.path + "/home"
        f.write("lib/Caches/com.apple.x/1"); f.write("lib/Caches/com.example/1"); f.write("lib/skip/1"); f.write("lib/.DS_Store"); f.write("home/prefs/a.plist", "1"); f.write("lib/note.log")
        let places = [SystemPlace(path: f.path + "/lib", look: .whole(hash: false), without: ["*.log"], why: ""), SystemPlace(path: f.path + "/lib/Caches", look: .names, without: ["com.apple.*", SystemPlaces.uuid], why: ""),
                      SystemPlace(path: "~/prefs", look: .names, why: ""), SystemPlace(path: f.path + "/none", look: .whole(hash: false), why: "")]
        func read() -> FileTable { f.read(places, leftOut: [LeftOut(path: f.path + "/lib/skip", why: "")], homes: [home]) }
        let old = read()
        #expect(Set(old.folders.keys) == ["", f.path + "/lib", f.path + "/lib/Caches", home + "/prefs"])
        f.write("lib/Caches/com.apple.x/2"); f.write("lib/Caches/com.example/2"); f.write("lib/skip/2"); f.write("home/prefs/a.plist", "other"); f.write("lib/other.log"); f.write("lib/Caches/\(UUID().uuidString)/1")
        #expect(try old.changes(to: read()).isEmpty)
        // A place that macOS made on the way is not told, what is in it is.
        f.write("lib/Caches/org.new/1"); f.write("home/prefs/b.plist"); f.write("none/x")
        #expect(told(try old.changes(to: read()), f) == ["added /home/prefs/b.plist", "added /lib/Caches/org.new", "added /none/x"])
    }

    /// Seen in VMs after the applications of macOS had been opened, and beside each something that is not Apple's.
    @Test func whatMacOSMakesForItselfIsNotTold() throws {
        let f = Folder(), home = f.path + "/home", id = UUID().uuidString, places = SystemPlaces.all.filter { $0.path.hasPrefix("~") }
        func read() -> FileTable { f.read(places, homes: [home]) }
        f.write("home/Library/com.apple.x/1")
        let old = read()
        for n in ["Safari/1", "Translation/1", "DES/1", "Caches/ARFileCache/1", "Caches/tvapp_bag", "Application Support/Music/1", "Application Support/summary-events/1", "Group Containers/group.is.workflow.shortcuts/1", "Application Scripts/group.tvappservices.container/1",
                  "Application Scripts/\(UUID().uuidString)/1", "Preferences/TokenBucketRateLimiter.plist"] { f.write("home/Library/" + n) }
        #expect(try old.changes(to: read()).isEmpty)
        f.write("home/Library/Fonts/a.ttf"); f.write("home/Library/Application Support/Music Tool/1"); f.write("home/Library/Containers/\(id)/1")
        #expect(told(try old.changes(to: read()), f) == ["added /home/Library/Application Support/Music Tool", "added /home/Library/Containers/\(id)", "added /home/Library/Fonts"])
    }

    /// 14.6.1 made the first of them while its applications were opened. A new 27.3.1 has all of them.
    @Test func foldersForLogsOfMacOSAreNotTold() throws {
        let f = Folder(), log = try #require(SystemPlaces.all.first { $0.path == "/private/var/log" })
        let place = [SystemPlace(path: f.path, look: log.look, without: log.without, why: "")]
        f.write("system.log")
        let old = f.read(place)
        for n in ["PrivacyPreservingMeasurement", "mDNSResponder", "dm", "cups", "com.apple.wifivelocity"] { f.write(n + "/1") }
        #expect(try old.changes(to: f.read(place)).isEmpty)
        f.write("myDaemon/1")
        #expect(told(try old.changes(to: f.read(place)), f) == ["added /myDaemon"])
    }

    /// Seen on 13.6: a newer list of certificates, and the one before it beside it.
    @Test func aListThatXProtectReplacesIsNotTold() throws {
        let f = Folder(); f.write("ssl/cert.pem", "old"); f.write("ssl/other")
        let place = [SystemPlace(path: f.path, look: .whole(hash: true), why: "")], old = f.read(place)
        f.write("ssl/cert.pem", "newer"); f.write("ssl/cert.pem.xprotect-backup", "old")
        #expect(try old.changes(to: f.read(place)).isEmpty)
        let second = f.read(place)
        f.write("ssl/cert.pem", "the newest"); f.write("ssl/cert.pem.xprotect-backup", "newer")
        #expect(try second.changes(to: f.read(place)).isEmpty)
        // Not a copy of what was there: somebody else used the name.
        f.write("ssl/cert.pem", "mine"); f.write("ssl/other.xprotect-backup", "x")
        #expect(told(try second.changes(to: f.read(place)), f) == ["added /ssl/other.xprotect-backup"])
        f.write("ssl/cert.pem.xprotect-backup", "y")
        #expect(told(try second.changes(to: f.read(place)), f) == ["changed /ssl/cert.pem", "changed /ssl/cert.pem.xprotect-backup", "added /ssl/other.xprotect-backup"])
    }

    @Test func aClosedFolderIsUnknownAndNotEmpty() throws {
        let f = Folder(); f.write("closed/in/x"); f.write("open/x")
        let place = [SystemPlace(path: f.path, look: .whole(hash: false), why: "")], old = f.read(place)
        chmod(f.path + "/closed", 0)
        let new = f.read(place)
        #expect(new.unread == [f.path + "/closed": "Permission denied"])
        #expect(try old.changes(to: new).map { $0.facts["mode"] } == ["0"])
        #expect(old.unknown(with: new) == [SystemUnknown(.files, f.path + "/closed: Permission denied")])
        // Nor when there was no time for it.
        #expect(f.read(place, limit: -1).unread.keys.sorted() == [f.path])
    }

    @Test func tablesSurviveTheFile() throws {
        let f = Folder(); f.write("\u{457}/\u{df} 1"); symlink("nowhere", f.path + "/l")
        let t = f.read([SystemPlace(path: f.path, look: .whole(hash: true), why: "")])
        var r = rest("m"); r.files = t.count
        let s = SystemSnapshot(rest: r, files: t), d = try s.packed()
        let back = try SystemSnapshot(packed: d)
        #expect(back.files == t && back.rest == s.rest)
        #expect(try SystemSnapshot.rest(of: d) == s.rest)
        for bad in [Data(), d.prefix(20), Data(repeating: 255, count: 40), d.dropLast(30)] { #expect(throws: ViyError.self) { try SystemSnapshot(packed: Data(bad)) } }
    }

    @Test func eachPlaceHasAReason() {
        #expect(SystemPlaces.all.allSatisfy { !$0.why.isEmpty && !$0.path.hasSuffix("/") } && (SystemPlaces.leftOut + SystemPlaces.notLookedAt).allSatisfy { !$0.why.isEmpty })
        #expect(Set(SystemPlaces.all.map(\.path)).count == SystemPlaces.all.count)
        // What is left out is inside of a place, otherwise the line does nothing.
        for l in SystemPlaces.leftOut { #expect(SystemPlaces.all.contains { l.path.hasPrefix($0.path + "/") }, "\(l.path)") }
    }

    // MARK: Snapshots

    private func rest(_ name: String, _ areas: [SystemArea: [SystemItem]] = [:], unknown: [SystemArea: String] = [:], date: Double = 1000) -> SystemSnapshot.Rest {
        var r = SystemSnapshot.Rest(name: name, date: Date(timeIntervalSince1970: date), system: "27.4 (A)", start: "s1", machine: "m1", user: "macos")
        for (k, v) in areas { r.areas[k.rawValue] = v }
        for (k, v) in unknown { r.unknown[k.rawValue] = v }
        return r
    }
    private func snapshot(_ r: SystemSnapshot.Rest) -> SystemSnapshot { SystemSnapshot(rest: r, files: FileTable()) }

    @Test func listsAreCompared() throws {
        let old = snapshot(rest("m", [.daemons: [SystemItem("a", ["loaded": "no", "as": "root"]), SystemItem("b")], .agents: [SystemItem("x")]], unknown: [.permissions: "closed"]))
        var r = rest("m", [.daemons: [SystemItem("a", ["loaded": "yes", "as": "root"]), SystemItem("c")], .agents: [], .permissions: []], unknown: [.rights: "no table"])
        r.start = "s2"; r.user = "other"
        let c = try old.changes(to: snapshot(r))
        #expect(c.changes == [SystemChange(.changed, .daemons, "a", facts: ["loaded": "yes"], before: ["loaded": "no"]), SystemChange(.removed, .daemons, "b"), SystemChange(.added, .daemons, "c")])
        // Never as removed or as nothing.
        #expect(Set(c.unknown.map(\.area)) == [.agents, .permissions, .rights] && c.unknown.first { $0.area == .permissions }?.why == "at the time of the mark: closed")
        #expect(c.remarks == ["the VM was started again since the mark"])
        r.system = "27.5 (B)"; r.machine = "m2"
        #expect(try old.changes(to: snapshot(r)).remarks.count == 2)
        r.form += 1
        #expect { try old.changes(to: snapshot(r)) } throws: { ($0 as? ViyError)?.code == .markNotFound }
    }

    @Test func aReaderThatFailsMakesItsAreaUnknown() {
        let s = SystemSnapshot.take("m", SystemSource { _, _ in throw Unreadable("no") }, homes: [], places: [], readers: [SystemReader(area: .users, read: { _ in [SystemItem("u")] }), SystemReader(area: .rights, read: { _ in throw Unreadable("closed") })])
        #expect(s.rest.areas == ["users": [SystemItem("u")]] && s.rest.unknown == ["rights": "closed"] && !s.rest.start.isEmpty && !s.rest.machine.isEmpty)
        #expect(Set(SystemReader.all.map(\.area)) == Set(SystemArea.all).subtracting([.files]))
    }

    @Test func marksAreKeptAndTheOldestGo() throws {
        let f = Folder(), store = MarkStore(folder: f.path + "/marks")
        for i in 1...MarkStore.most { #expect(try store.save(snapshot(rest("m\(i)", date: Double(i)))).isEmpty) }
        #expect(try store.save(snapshot(rest("m2", date: 100))).isEmpty)
        #expect(try store.save(snapshot(rest("new", date: 101))) == ["m1"])
        #expect(store.list().count == MarkStore.most && store.list().first?.name == "m3" && store.list().last?.name == "new")
        #expect { try store.open("m1") } throws: { ($0 as? ViyError)?.code == .markNotFound && ($0 as? ViyError)?.hint?.contains("m3, m4") == true }
        var s = stat(); stat(f.path + "/marks/new.mark", &s); #expect(s.st_mode & 0o777 == 0o600)
        stat(f.path + "/marks", &s); #expect(s.st_mode & 0o777 == 0o700)
        for bad in ["", "../x", ".x", "a/b", "a b", "\u{457}", String(repeating: "a", count: 101)] { #expect(throws: ViyError.self) { try store.open(bad) } }
    }

    @Test func answersComeInParts() throws {
        let f = Folder()
        for i in 0..<25 { f.write("etc/\(100 + i)") }
        let place = [SystemPlace(path: f.path, look: .whole(hash: true), why: "")], m = SystemMarks(store: MarkStore(folder: f.path + "-marks"), most: 10) { n in
            SystemSnapshot(rest: SystemSnapshot.Rest(name: n, date: Date(), system: "", start: "", machine: ""), files: FileWalk(place, homes: [], leftOut: [], limit: 30).read())
        }
        defer { try? FileManager.default.removeItem(atPath: f.path + "-marks") }
        #expect(try m.mark(SystemMarkRequest()).mark.name == SystemMarkRequest.usual && m.marks().marks.count == 1)
        for i in 0..<25 { f.write("etc/\(100 + i)", "other") }
        f.write("else/x")
        // Folded it is short.
        let short = try m.changes(SystemChangesRequest())
        #expect(short.changes.count == 2 && short.total == 27 && short.next == nil)
        var asked = 0
        let all = try SystemChanges.whole(SystemChangesRequest(all: true)) { asked += 1; return try m.changes($0) }
        #expect(asked == 3 && all.changes.count == 27 && Set(all.changes.map(\.id)).count == 27)
        #expect(try SystemChanges.whole(SystemChangesRequest(inside: f.path + "/etc/")) { try m.changes($0) }.changes.count == 25)
        #expect(throws: ViyError.self) { try m.changes(SystemChangesRequest(next: "old-10")) }
        #expect(throws: ViyError.self) { try m.changes(SystemChangesRequest(inside: "etc")) }
        #expect(throws: ViyError.self) { try m.changes(SystemChangesRequest(mark: "none")) }
    }
}
