import Foundation
import Testing
import ViyProtocol
@testable import ViyCore
@testable import viy

/// `viy test` on this Mac and another one, both made up, with a script in the place of `swift`.
@Suite struct TestPoolTests {
    private final class Pool {
        let macs: TwoMacs, folder: URL
        var environment: [String: String]

        /// `run` is what happens for `swift test`: it has `$here`, `$where` (the Mac), `$n` (which run on it), and `say <kind>` about its one test.
        init(_ run: String, near: [String: String] = ["sequoia": "15.6"], far: [String: String] = ["tahoe": "26.2"]) throws {
            macs = try TwoMacs(["VIY_SESSION": "here"]); folder = macs.near.appending(path: "tests")
            for d in ["UI", "bin/UI.xctest", "programs"] { try FileManager.default.createDirectory(at: folder.appending(path: d), withIntermediateDirectories: true) }
            try Data().write(to: folder.appending(path: "UI/Package.swift"))
            let script = #"""
            #!/bin/sh
            here=\#(folder.path); viy=\#(program.path); all="$*"
            case "$all" in
            *--show-bin-path*) echo "$here/bin"; exit 0;;
            "build --build-tests"*) echo x >> "$here/builds"; exit 0;;
            "test list"*) echo "UI.S/a()"; exit 0;;
            esac
            while [ $# -gt 0 ]; do case "$1" in --event-stream-output-path) events=$2;; esac; shift; done
            where=${VIY_MAC:-here}; echo "$where $VIY_TEST_IMAGE" >> "$here/calls"; n=$(grep -c "^$where " "$here/calls")
            say() { echo "{\"kind\":\"event\",\"payload\":{\"kind\":\"$1\",\"instant\":{\"since1970\":1},\"testID\":\"UI.S/a()/A.swift:1:2\",\"messages\":[{\"symbol\":\"fail\",\"text\":\"it broke\"}]$2},\"version\":0}" >> "$events"; }
            echo "{\"kind\":\"test\",\"payload\":{\"kind\":\"function\",\"id\":\"UI.S/a()/A.swift:1:2\",\"name\":\"a()\",\"sourceLocation\":{\"_filePath\":\"$here/UI/A.swift\",\"line\":1}},\"version\":0}" >> "$events"
            say testStarted
            \#(run)
            say testEnded; echo '{"kind":"event","payload":{"kind":"runEnded"},"version":0}' >> "$events"
            """#
            let file = folder.appending(path: "programs/swift")
            try Data(script.utf8).write(to: file); chmod(file.path, 0o755)
            environment = ["PATH": "\(file.deletingLastPathComponent().path):/usr/bin:/bin"]
            for (name, os) in near { try image(name, os, Home(url: macs.near)) }
            for (name, os) in far { try image(name, os, macs.far.home) }
        }
        private func image(_ name: String, _ os: String, _ home: Home) throws {
            var b = try macs.add(.images, name)
            b.meta.os = os; b.meta.accessibility = true; try b.save()
            if home.url != macs.far.home.url {
                try FileManager.default.createDirectory(at: home.folder(.images), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: b.url, to: home.folder(.images).appending(path: name))
            }
        }
        func words(_ more: [String]) -> [String] { ["test", folder.appending(path: "UI").path, "--out", folder.appending(path: "out").path] + more }
        func test(_ more: String...) throws -> (Int32, TestReport, String) {
            let r = try macs.viy(words(more), environment)
            return (r.status, try TestReport(contentsOf: folder.appending(path: "out")), r.out)
        }
        func lines(_ file: String) -> [String] { (try? String(contentsOf: folder.appending(path: file), encoding: .utf8))?.split(separator: "\n").map(String.init) ?? [] }
    }
    /// Each run waits until the other one is there too.
    private static let together = #": > "$here/at-$where"; i=0; until [ -e "$here/at-here" ] && [ -e "$here/at-studio" ]; do i=$((i+1)); [ $i -gt 200 ] && exit 1; sleep 0.1; done"#

    @Test func bothMacsWorkAtOnce() throws {
        let p = try Pool(Self.together + "\n" + #"""
        if [ $where = studio ] && [ $n = 1 ]; then say issueRecorded ",\"issue\":{\"isKnown\":false}"; say testEnded; exit 1; fi
        """#)
        // That of the person is for commands about one Mac, and must not reach the run on this one.
        p.environment["VIY_MAC"] = "studio"
        let (status, r, out) = try p.test("--macos", "15,26", "--macs", "here,studio,here", "--retry", "1")
        #expect(status == 0 && r.systems.map(\.mac) == ["here", "studio"] && r.systems.map(\.image) == ["sequoia", "tahoe"], "\(out)")
        #expect(r.systems.map(\.summary) == ["1 passed", "1 unstable"], "\(out)")
        // Built once, and the second try is on the same Mac.
        #expect(p.lines("builds").count == 1 && p.lines("calls").sorted() == ["here sequoia", "studio tahoe", "studio tahoe"])
        #expect(out.contains("[macOS 26.2 (tahoe on studio)]") && out.contains("[macOS 15.6 (sequoia on this Mac)]"))
    }

    @Test func aMacThatSleepsIsLeftOut() throws {
        let p = try Pool("")
        try p.macs.far.sleeps(true)
        let (status, r, out) = try p.test("--macos", "15,26", "--macs", "here,studio")
        #expect(status == 2 && r.systems[0].isWhole && r.systems[1].problem == "It could not run: studio can't be used now, and no other Mac has an image of macOS 26 with Accessibility.", "\(out)")
        #expect(r.notes.filter { $0.hasPrefix("Without studio: ") && $0.contains("not reachable") }.count == 1 && p.lines("calls") == ["here sequoia"])
        // Nothing is missing, so this is no failure.
        let (good, one, _) = try p.test("--macos", "15", "--macs", "here,studio")
        #expect(good == 0 && one.systems.map(\.mac) == ["here"] && one.notes.contains { $0.hasPrefix("Without studio") })
        // Without any Mac nothing is built.
        let (none, empty, _) = try p.test("--macos", "26", "--macs", "studio")
        #expect(none == 2 && empty.systems.count == 1 && p.lines("builds").count == 2)
    }

    @Test func anotherVersionAndNobodyAtTheScreen() throws {
        let p = try Pool(""), old = p.macs.near.appending(path: "viy")
        try Data("#!/bin/sh\necho 0.0.1\n".utf8).write(to: old); chmod(old.path, 0o755)
        let mac = Mac(name: "old", host: p.macs.mac.host, viy: old.path)
        try Mac.add(mac, support: p.macs.near)
        defer { p.macs.far.forget(mac) }
        let (status, r, out) = try p.test("--macos", "15", "--macs", "old,here")
        #expect(status == 0 && r.systems.map(\.mac) == ["here"] && r.notes.contains { $0.contains("Without old: ") && $0.contains("0.0.1") }, "\(out)")
        #expect(try p.macs.viy(p.words(["--macos", "15", "--macs", "nobody"]), p.environment).status == 2)
        #expect(try p.macs.viy(["macs", "add", "here", "x", "--unchecked", "--json"]).error?.code == .badRequest)
        let locked = p.macs.near.appending(path: "viy-locked"), third = Mac(name: "studio", host: p.macs.mac.host, viy: locked.path)
        try Data("#!/bin/sh\n\(program.path) \"$@\" | sed 's/\\(\"loggedIn\" *: *\\)true/\\1false/'\n".utf8).write(to: locked); chmod(locked.path, 0o755)
        defer { p.macs.far.forget(third) }
        #expect { try TestMac.check(third) } throws: { ($0 as? ViyError)?.message.contains("Nobody is logged in at the screen of studio") == true }
    }

    @Test func whichMacsCount() throws {
        let p = try Pool(""), folder = p.folder.appending(path: "UI")
        try Data(#"{"macs": ["here", "studio"]}"#.utf8).write(to: folder.appending(path: TestSettings.fileName))
        func macs(_ words: [String], _ environment: [String: String] = [:]) throws -> [String]? { try (Viy.parseAsRoot(["test"] + words) as! TestCommand).settings(folder, environment).macs }
        #expect(try macs([]) == ["here", "studio"] && macs([], ["VIY_MAC": "mini"]) == ["mini"])
        #expect(try macs(["--macs", "a, b"], ["VIY_MAC": "mini"]) == ["a", "b"] && macs(["--mac", "a"], ["VIY_MAC": "mini"]) == ["a"])
        #expect(throws: (any Error).self) { try Viy.parseAsRoot(["test", "--mac", "a", "--macs", "b"]) }
    }

    /// Neither processes nor VMs stay, here and there, also when nobody is left to clean up.
    @Test(arguments: [SIGINT, SIGKILL])
    func nothingStaysAfterAnEnd(signal: Int32) throws {
        let p = try Pool(#"""
        if [ $where = here ]; then "$viy" test-machine make sequoia test-near --owner $$ --base sequoia >/dev/null; sleep 100 & else
        { echo '["lock"]'; echo '["test-machine","make","tahoe","test-far","--owner","1","--base","tahoe"]'; exec sleep 100; } | "$viy" test-machine far > "$here/far" & fi
        trap 'kill $!; pkill -P $$; exit 130' INT
        echo $$ >> "$here/pids"; wait; exit 1
        """#), near = Home(url: p.macs.near), far = p.macs.far.home
        let (viy, out, errors) = try p.macs.start(p.words(["--macos", "15,26", "--macs", "here,studio"]), p.environment)
        defer { if viy.isRunning { viy.terminate() } }
        func wait(_ what: String, _ done: () -> Bool) throws {
            let end = Date().addingTimeInterval(40)
            while !done() {
                guard Date() < end else { Issue.record("\(what): \((try? String(contentsOf: out, encoding: .utf8)) ?? "") \((try? String(contentsOf: errors, encoding: .utf8)) ?? "")"); throw CancellationError() }
                usleep(50_000)
            }
        }
        try wait("two VMs") { near.names(.vms) == ["test-near"] && far.names(.vms) == ["test-far"] && p.lines("pids").count == 2 }
        #expect(kill(viy.processIdentifier, signal) == 0)
        try wait("the end") { !viy.isRunning && p.lines("pids").allSatisfy { kill(Int32($0)!, 0) != 0 } }
        if signal == SIGINT { #expect(viy.terminationStatus == 130 && near.names(.vms).isEmpty && far.names(.vms).isEmpty) }
        try wait("the end of the VMs") { near.names(.vms).isEmpty && far.names(.vms).isEmpty }
    }
}
