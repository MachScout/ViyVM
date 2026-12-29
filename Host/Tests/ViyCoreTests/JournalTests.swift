import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct JournalTests {
    private let home = Home(url: FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString)"))
    private func done() { try? FileManager.default.removeItem(at: home.url) }
    private func entry(_ action: String, _ params: JSONValue? = nil, client: String = "mcp-1", at time: Double = 1_798_000_000, _ error: ViyError? = nil) -> JournalEntry {
        JournalEntry(time: time, seconds: 0.42, client: client, action: action, params: params, error: error)
    }

    @Test func whatIsWrittenCanBeRead() throws {
        defer { done() }
        let j = Journal(JournalHead(.vm, began: 1_798_000_000, viy: "0.1.0", vm: "test-1", image: "sequoia", os: "15.6.1"), home: home)
        j.flush()
        #expect(home.journals().isEmpty, "a file is made only for the first entry")
        let all = [entry("vm.input", .object(["actions": .array([.object(["action": .string("key"), "keys": .string("cmd+s")])])])), entry("vm.exec", .object(["shell": .string("ls")]), .init(.timeout, "late", hint: "h"))]
        all.forEach(j.add); j.flush()
        let f = try #require(home.journals().first)
        #expect(f.head.vm == "test-1" && f.head.image == "sequoia" && f.url.lastPathComponent == "2026-12-23T042640Z-test-1.jsonl")
        #expect(f.head.line(.gmt) == "VM test-1  from sequoia  macOS 15.6.1  since 2026-12-23 04:26:40")
        #expect(try f.entries() == all)
        let mode = { (p: String) in (try FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? Int) ?? 0 }
        #expect(try mode(f.url.path) == 0o600 && mode(home.journalFolder.path) == 0o700)
        // A crash in the middle of a line loses only that line.
        let h = try FileHandle(forWritingTo: f.url); try h.seekToEnd(); try h.write(contentsOf: Data(#"{"time":1,"sec"#.utf8)); try h.close()
        #expect(try JournalFile(f.url).entries() == all)
        // Who follows gets each line once, and a line that was not whole when all of it is there.
        var read: UInt64 = 0
        #expect(try f.entries(after: &read) == all && f.entries(after: &read) == [])
        let more = try FileHandle(forWritingTo: f.url); try more.seekToEnd(); try more.write(contentsOf: Data(#"onds":2,"client":"cli-2","action":"end"}"#.utf8 + [10])); try more.close()
        #expect(try f.entries(after: &read) == [JournalEntry(time: 1, seconds: 2, client: "cli-2", action: "end")])
    }

    @Test func theNewestComesFirstAndNamesChoose() {
        defer { done() }
        for (n, name) in ["a", "b", "a"].enumerated() {
            let j = Journal(JournalHead(.vm, began: 1_798_000_000 + Double(n), viy: "0", vm: name), home: home); j.add(entry("vm.exec")); j.flush()
        }
        // Two in the same second do not write into one file.
        for _ in 0..<2 { let j = Journal(JournalHead(.agent, began: 1_798_000_009, viy: "0", client: "mcp-7"), home: home); j.set(program: "x 1"); j.add(entry("vm_list")); j.flush() }
        #expect(home.journals().map { $0.head.vm ?? $0.head.client! } == ["mcp-7", "mcp-7", "a", "b", "a"])
        #expect(home.journals(of: "a").map(\.head.began) == [1_798_000_002, 1_798_000_000] && home.journals(of: "mcp-7").allSatisfy { $0.head.program == "x 1" } && home.journals(of: "c").isEmpty)
    }

    @Test func oldAndTooManyAreDeleted() throws {
        defer { done() }
        let folder = home.journalFolder; try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date()
        for (name, days, size) in [("new", 0.0, 400), ("week", 7, 400), ("month", 31, 10), ("big", 8, 400)] {
            let f = folder.appending(path: name + ".jsonl"); try Data(count: size).write(to: f)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-days * 86_400)], ofItemAtPath: f.path)
        }
        try Data().write(to: folder.appending(path: "notes.txt"))
        Journal.sweep(folder, now: now, days: 30, limit: 1000)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["new.jsonl", "notes.txt", "week.jsonl"])
    }

    /// The journal must never be a reason for work to fail.
    @Test func aFolderThatCanNotBeWrittenIsNoError() {
        let j = Journal(JournalHead(.vm, viy: "0", vm: "x"), home: Home(url: URL(filePath: "/dev/null/no")))
        j.add(entry("vm.exec")); j.add(entry("vm.exec")); j.flush()
    }

    @Test func longThingsAreCut() {
        let v = JSONValue.object(["a": .string(String(repeating: "x", count: 12)), "b": .array([.int(1), .int(2), .int(3)]), "c": .int(5)])
        #expect(v.shortened(text: 10, items: 2) == .object(["a": .string("xxxxxxxxxx… (2 more characters)"), "b": .array([.int(1), .int(2), .string("… (1 more)")]), "c": .int(5)]))
        #expect(v.shortened(text: 12, items: 3) == v)
    }

    @Test(arguments: [
        ("vm.input", #"{"actions":[{"action":"click","element":{"name":"Save","role":"Button"}},{"action":"type","text":"Alice\nBob"},{"action":"click","x":3.2,"y":4,"button":"right"},{"action":"wait","for":{"kind":"window","app":"TextEdit"}}]}"#,
         #"click Button "Save"; type "Alice⏎Bob"; right-click 3,4; wait for window TextEdit"#),
        ("vm.exec", #"{"shell":"ls -l"}"#, "run ls -l"), ("vm_exec", "{}", "run"), ("vm_clone", #"{"name":"t","source":"sequoia"}"#, "clone sequoia as t"),
        ("vm.type_credential", #"{"account":"onedrive","field":"password"}"#, "type password of the account onedrive"),
        ("vm.wait_for", #"{"conditions":[{"kind":"text","text":"Done"}]}"#, #"wait for text "Done""#),
        ("vm.permission", #"{"permission":"accessibility","app":"com.x","revoke":true}"#, "take the permission accessibility from com.x"),
        ("vm.screenshot", #"{"maxWidth":640}"#, "screenshot maxWidth 640"), ("control.taken", "{}", "control.taken"), ("vm.input", #"{"actions":"?"}"#, "input actions ?"),
    ]) func aLineSaysWhatWasDone(action: String, params: String, words: String) throws {
        let e = entry(action, try JSONDecoder().decode(JSONValue.self, from: Data(params.utf8)))
        #expect(e.words == words)
        #expect(e.line(.gmt) == "04:26:40  mcp-1  \(words)  0.4 s")
    }

    @Test func aFailureIsSeen() { #expect(entry("vm.exec", .object(["shell": .string("ls")]), .init(.timeout, "late\nmore")).line(.gmt) == "04:26:40  mcp-1  run ls  0.4 s  FAILED timeout: late") }
}
