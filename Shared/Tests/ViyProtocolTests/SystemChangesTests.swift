import Foundation
import Testing
import ViyProtocol

@Suite struct SystemChangesTests {
    private func file(_ kind: SystemChange.Kind, _ path: String, _ type: String = "file", size: Int = 1000) -> SystemChange { SystemChange(kind, .files, path, facts: ["type": type, "size": "\(size)"]) }
    private let mark = SystemMarkInfo(name: "clean", date: Date(timeIntervalSince1970: 1000), files: 5, seconds: 2)

    @Test func aFolderThatCameIsOneLine() {
        let all = [file(.added, "/Applications/X.app/Contents/Info.plist"), file(.added, "/Applications/X.app", "folder"), file(.added, "/Applications/X.app/Contents", "folder"), file(.added, "/Applications/X.app-old"),
                   file(.added, "/Applications/X.app/Contents/MacOS", "folder"), file(.added, "/Applications/X.app/Contents/MacOS/X", size: 2_500_000), file(.removed, "/opt/y", "folder")]
        let f = SystemChange.folded(all)
        // `-` comes before `/`, and still does not get between a folder and what is in it.
        #expect(f.map(\.line) == ["+ /Applications/X.app (folder, 2 files, 2.5 MB)", "+ /Applications/X.app-old (1.0 KB)", "- /opt/y (empty folder)"])
    }

    @Test func whatChangedInsideOfAnApplicationIsOneLine() {
        let all = (1...343).map { file(.changed, "/Applications/X.app/Contents/Resources/\(1000 + $0)") } + [file(.added, "/Applications/X.app/Contents/New"), file(.changed, "/private/etc/hosts"), file(.changed, "/private/etc/shells")]
        let f = SystemChange.folded(all)
        #expect(f.count == 3 && f[0].id == "/Applications/X.app" && f[0].inside?.count == 344)
        #expect(f[0].line == "~ /Applications/X.app: 1 added, 343 changed: Contents/New, Contents/Resources/1001, Contents/Resources/1002 … and 341 more files in it")
        // Many files of one folder too, a few not.
        #expect(SystemChange.folded((1...9).map { file(.added, "/usr/local/bin/\($0)") }).map(\.id) == ["/usr/local/bin"])
        #expect(SystemChange.folded((1...8).map { file(.added, "/usr/local/bin/\($0)") }).count == 8)
        // One file in an application stays itself.
        #expect(SystemChange.folded([file(.changed, "/Applications/X.app/Contents/a")]).map(\.id) == ["/Applications/X.app/Contents/a"])
    }

    @Test func linesTellWhatMatters() {
        var a = SystemChanges(mark: mark, changes: [
            SystemChange(.changed, .files, "/private/etc/hosts", facts: ["size": "240"], before: ["size": "213"]),
            SystemChange(.added, .files, "/usr/local/bin/x", facts: ["type": "link", "to": "/opt/x", "mode": "755", "owner": "root:wheel"]),
            SystemChange(.added, .daemons, "a.b", facts: ["starts": "/Library/x", "as": "root"]),
            SystemChange(.changed, .users, "u", facts: ["hidden": "yes"], before: [:]),
        ], unknown: [SystemUnknown(.permissions, "not allowed")], remarks: ["the VM was started again since the mark"])
        #expect(a.lines(now: Date(timeIntervalSince1970: 1300)) == [
            "4 changes since the mark \"clean\", made 5 min ago", "Note: the VM was started again since the mark", "files:", "  ~ /private/etc/hosts: size 213 → 240", "  + /usr/local/bin/x (link to /opt/x)",
            "launch daemons:", "  + a.b: as root, starts /Library/x", "users:", "  ~ u: hidden none → yes", "Unknown: permissions: not allowed"])
        #expect(a.lines(most: 1, now: Date(timeIntervalSince1970: 1300)).contains("  … and 1 more of these"))
        a.changes = []
        #expect(a.lines(now: Date(timeIntervalSince1970: 1010))[0] == "Nothing changed since the mark \"clean\", made 10 s ago")
    }

    @Test func partsOfALongAnswerComeTogether() throws {
        var asked: [String?] = []
        let a = try SystemChanges.whole(SystemChangesRequest(mark: "m", all: true)) { r in
            asked.append(r.next)
            let n = r.next.flatMap { Int($0) } ?? 0
            return SystemChanges(mark: mark, changes: [file(.added, "/\(n)")], total: 3, next: n < 2 ? "\(n + 1)" : nil)
        }
        #expect(asked == [nil, "1", "2"] && a.changes.map(\.id) == ["/0", "/1", "/2"] && a.next == nil && a.total == 3)
    }

    /// A host may be older than the guest tools.
    @Test func anAreaThatNobodyKnowsHereIsStillTold() throws {
        let c: SystemChange = try JSONDecoder().decode(SystemChange.self, from: Data(#"{"kind":"added","area":"new_things","id":"x","facts":{}}"#.utf8))
        #expect(c.area.words == "new things" && SystemChanges(mark: mark, changes: [c]).lines().contains("new things:"))
        #expect(Set(SystemArea.all).count == 19)
    }
}
