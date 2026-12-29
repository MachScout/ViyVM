import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// Commands in the background, as root and for the shell, pasting, choosing files, the clock with seconds.
/// Instead of an image it takes the name of a running VM made for it, `commands-…`, which stays.
func commandChecks(_ home: Home, _ image: String) throws {
    if image.hasPrefix("commands-") {
        final class Own: GuestDriver { override func log(_ text: String) { print("[\(name)] \(text)") } }
        let vm = Own(home: home, name: image)
        try vm.connect()
        return try vm.checkEverything()
    }
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("commands", image))) { vm in
        try vm.start(waitForGuest: true)
        try vm.checkEverything()
        try vm.stop()
    }
}

extension GuestDriver {
    fileprivate func checkEverything() throws {
        _ = try until("both parts", 10) { try status().guest.count == 2 ? true : nil }
        // An image may still have older tools.
        if try status().guest["root"]?.capabilities.contains(.background) != true {
            let s: VMStatus = try client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240).result.decode()
            log("tools updated: \(s.guest.mapValues(\.version))")
        }
        try backgroundCommands(); try shellAndRoot(); try clock(); try labels()
        try pasting(); try panels()
    }

    private func ask<T: Decodable>(_ r: ExecRequest, _ seconds: Double = 40) throws -> T { try client.call(r.method, r, timeout: seconds).result.decode() }
    private func shell(_ line: String) throws -> ExecResult { try ask(ExecRequest(shell: line)) }
    private func start(_ line: String, timeout: Double? = nil, root: Bool? = nil) throws -> String {
        let began = Date(), s: CommandState = try ask(ExecRequest(shell: line, timeout: timeout, background: true, root: root))
        guard s.running, Date().timeIntervalSince(began) < 3 else { throw Failure("not at once: \(s)") }
        return s.id
    }
    private func waitFor(_ c: WaitCondition..., seconds: Double = 20) throws -> WaitResult {
        try client.call("vm.wait_for", WaitRequest(conditions: c, timeout: seconds), timeout: seconds + 30).result.decode()
    }
    private func act(_ a: InputAction...) throws -> InputResult { try client.call("vm.input", ["actions": a], timeout: a.patience).result.decode() }
    private func refused(_ what: String, _ code: ViyError.Code, _ part: String, _ body: () throws -> Void) throws {
        do { try body() } catch let e as ViyError {
            guard e.code == code, "\(e)".contains(part) else { throw Failure("\(what): expected \(code.rawValue) with \(part), got \(e)") }
            return log("\(what): \("\(e)".replacing("\n", with: " | ").prefix(300))")
        }
        throw Failure("\(what): nothing was wrong")
    }

    private func backgroundCommands() throws {
        let id = try start("echo starting; sleep 2; echo Server listening; sleep 2; echo bye >&2; exit 3")
        let text = try waitFor(.init(.command, id: id, text: "LISTENING"))
        guard text.satisfied, text.found[0].command?.running == true, (1.5...4).contains(text.seconds) else { throw Failure("its text: \(text)") }
        // Between actions, with the exit code in the answer.
        let lines = try act(.waitFor(.init(.command, id: id))).lines
        guard lines.first?.contains("\(id) ended after") == true, lines[0].contains("exit code 3"), lines[0].contains("Server listening"), lines[0].contains("errors: bye") else { throw Failure("its end: \(lines)") }
        log(lines[0].replacing("\n", with: " | "))
        try refused("a text that can't come any more", .commandEnded, "exit code 3") { _ = try waitFor(.init(.command, id: id, text: "ready")) }
        try refused("an unknown command", .commandNotFound, "c999") { _ = try waitFor(.init(.command, id: "c999")) }

        // It runs below launchctl and sudo: a child, one whose parent has ended, one that does not listen, and as root.
        for root in [nil, true] {
            let tree = try start("sleep 7001 & (sleep 7002 &); sh -c 'trap \"\" TERM; while :; do sleep 0.7003; done' & echo up; wait", root: root)
            guard try waitFor(.init(.command, id: tree, text: "up")).satisfied else { throw Failure("the tree did not start") }
            // The pattern does not fit the line that looks for it.
            let count = "ps -axo command | grep -c '[7]00[123]'"
            guard try shell(count).output != "0\n" else { throw Failure("the tree: \(try shell("ps -axo pid,ppid,pgid,user,command | grep 700"))") }
            let s: CommandState = try ask(ExecRequest(id: tree, stop: true))
            guard s.stopped == true, !s.running, try shell(count).output == "0\n" else { throw Failure("not all of it ended: \(s) \(try shell("ps -axo pid,ppid,pgid,user,command | grep 700"))") }
        }
        let limited = try start("sleep 300", timeout: 1)
        guard try waitFor(.init(.command, id: limited)).found.first?.command?.timedOut == true else { throw Failure("no time limit") }
        log("commands in the background: ok")
    }

    private func shellAndRoot() throws {
        let r = try shell("log show --last 1s --style compact >/dev/null && echo http://a.com/?b=1 ~/none* /et[c]/host?")
        guard r.status == 0, r.output.hasPrefix("http://a.com/?b=1 /Users/"), r.output.hasSuffix("/none* /etc/hosts\n") else { throw Failure("the shell: \(r)") }
        let who = "id -un; pwd; echo $HOME"
        let user = try shell(who), root: ExecResult = try ask(ExecRequest(shell: who, root: true)), direct: ExecResult = try ask(ExecRequest(command: ["/usr/bin/id", "-u"], root: true))
        guard !user.output.hasPrefix("root"), root.output == "root\n/var/root\n/var/root\n" || root.output == "root\n/private/var/root\n/var/root\n", direct.output == "0\n" else { throw Failure("root: \(user) \(root) \(direct)") }
        log("shell and root: ok")
    }

    private func clock() throws {
        let done = try client.call("vm.apply_settings", timeout: 120).result
        guard done["clockSeconds"]?.string == "ok" else { throw Failure("settings: \(done)") }
        do { try wait("a clock with seconds", 15) { t in t.contains { $0.frame.y < 30 && $0.text.contains(/\d[:.]\d\d[:.]\d\d/) } ? true : nil } } catch {
            // It failed once on 13.6, with a time in the picture that was over: was the program not started anew, or is the picture old?
            log("in the VM: " + (try shell("date; defaults read com.apple.menuextra.clock ShowSeconds; ps -axo pid,lstart,stat,comm | grep '[C]ontrolCenter$'").output.replacing("\n", with: " | ")))
            _ = try act(.key("cmd+space"), .wait(ms: 2000))
            log("texts after Spotlight was opened: " + (try texts().map(\.text).joined(separator: " | ")))
            throw error
        }
        usleep(1_500_000)
        let before: EventsPage = try client.call("vm.events", EventsRequest(limit: 1)).result.decode()
        guard try act(.waitFor(.init(.still), ms: 4000)).steps?[0].still == true else { throw Failure("the clock disturbs the wait for rest") }
        sleep(5)
        let after: EventsPage = try client.call("vm.events", EventsRequest(since: before.cursor)).result.decode()
        guard after.events.isEmpty else { throw Failure("the clock makes events: \(after.events.map(\.line))") }
        // A second time nothing is started anew.
        let pid = try shell("pgrep -x ControlCenter").output
        _ = try client.call("vm.apply_settings", timeout: 120)
        guard try shell("pgrep -x ControlCenter").output == pid else { throw Failure("ControlCenter was started anew") }
        log("the clock: ok")
    }

    private func labels() throws {
        let id = try start("osascript -e 'display dialog \"Imported 12 rules\" buttons {\"Fine\"}'")
        let r = try waitFor(.init(.element, name: "imported", scope: .screen))
        guard r.satisfied, r.found[0].element?.role == "StaticText" else { throw Failure("the label: \(r); screen in \(keepPicture())") }
        _ = try act(.clickElement(.init(role: "Button", name: "Fine", scope: .screen)), .waitFor(.init(.element, gone: true, name: "Imported", scope: .screen)), .waitFor(.init(.command, id: id)))
        log("the text of a label: ok")
    }

    private static let foreign = "Grüße, 世界! Γειά σου, «élan» — 100 €"

    private func pasting() throws {
        func board() throws -> String { try shell("LC_CTYPE=UTF-8 pbpaste").output }
        func area() throws -> String? { (try client.call("vm.elements", ElementsRequest()).result.decode() as ElementList).all.first { $0.role == "TextArea" }?.value?.string }
        guard try shell("pkill -9 -x TextEdit; printf 'war schön hier' | LC_CTYPE=UTF-8 pbcopy; open -a TextEdit").status == 0 else { throw Failure("no TextEdit") }
        _ = try act(.waitFor(.init(.app, active: true, app: "TextEdit"), ms: 30_000), .key("cmd+n"), .clickElement(.init(role: "TextArea"), ms: 20_000))
        let began = Date(), r = try act(.paste(Self.foreign))
        log(String(format: "pasted in %.1f s; %@", Date().timeIntervalSince(began), r.lines.joined()))
        guard try waitFor(.init(.element, role: "TextArea", value: Self.foreign)).satisfied else { throw Failure("TextEdit has: \(try area() ?? "nothing")") }
        log("the pasteboard afterwards: \(try board())")
        guard try board() == "war schön hier" else { throw Failure("the pasteboard was not given back") }
        // Not only text comes back: all that a copy of formatted text has put there.
        _ = try act(.key("cmd+a"), .key("cmd+b"), .key("cmd+c"), .waitFor(.init(.still)))
        let kinds = "osascript -e 'clipboard info' | tr ',' '\\n' | grep -c ."
        let rich = try shell(kinds + "; pbpaste -Prefer rtf | md5").output
        _ = try act(.key("cmd+a"), .paste("plain"))
        guard try shell(kinds + "; pbpaste -Prefer rtf | md5").output == rich, !rich.hasPrefix("2\n") else { throw Failure("formatted text: \(rich) \(try shell(kinds))") }
        log("kinds on the pasteboard: \(rich.replacing("\n", with: " "))")
        _ = try shell("printf 'war schön hier' | LC_CTYPE=UTF-8 pbcopy")
        let long = String(repeating: "Eine Zeile für später, line of a long text.\n", count: 220), start = Date()
        _ = try act(.key("cmd+a"), .paste(long))
        _ = try until("the long text", 10) { try area()?.hasPrefix("Eine Zeile") == true ? true : nil }
        log(String(format: "%d characters in %.1f s", long.count, Date().timeIntervalSince(start)))

        guard try shell("open -a Terminal").status == 0 else { throw Failure("no Terminal") }
        _ = try act(.waitFor(.init(.app, active: true, app: "Terminal"), ms: 30_000), .waitFor(.init(.window, app: "Terminal")), .waitFor(.init(.still)),
                    .paste("printf '%s' '\(Self.foreign)' > ~/viy-paste.txt"), .key("return"))
        _ = try until("the file from Terminal", 10) { try shell("cat ~/viy-paste.txt 2>/dev/null").output == Self.foreign ? true : nil }
        guard try board() == "war schön hier" else { throw Failure("the pasteboard was not given back after Terminal") }
        _ = try shell("rm ~/viy-paste.txt; pkill -9 -x Terminal; pkill -9 -x TextEdit; open -a Finder")
        _ = try act(.waitFor(.init(.app, active: true, app: "Finder")), .waitFor(.init(.still)))
        try refused("a paste that nobody takes", .timeout, "was not pasted") { _ = try act(.paste("nobody")) }
        guard try board() == "war schön hier" else { throw Failure("the pasteboard was not given back after nobody took it") }
        log("pasting: ok")
    }

    private func panels() throws {
        guard try shell("mkdir -p ~/viy-files; echo first > ~/viy-files/first.txt; echo second > ~/viy-files/Règles.txt; echo x > ~/viy-files/x.zip; open -a TextEdit").status == 0 else { throw Failure("no files") }
        let home = try shell("echo ~").output.trimmingCharacters(in: .newlines)
        _ = try act(.waitFor(.init(.app, active: true, app: "TextEdit"), ms: 30_000), .waitFor(.init(.still)))
        for file in ["\(home)/viy-files/first.txt", "~/viy-files/Règles.txt"] {
            let r = try act(.key("cmd+o"), .chooseFile(path: file, ms: 20_000), .waitFor(.init(.window, title: String(file.split(separator: "/").last!.dropLast(4)))))
            log(r.lines.joined(separator: "; "))
        }
        try refused("a file that is not there", .elementNotFound, "none.txt") { _ = try act(.key("cmd+o"), .chooseFile(path: "\(home)/viy-files/none.txt", ms: 20_000)) }
        _ = try act(.key("escape"), .waitFor(.init(.still)), .key("cmd+n"), .clickElement(.init(role: "TextArea")), .type("saved"), .key("cmd+s"))
        log(try act(.chooseFile(path: "\(home)/viy-files/new.rtf", ms: 20_000)).lines.joined())
        // TextEdit writes the file after its panel has closed.
        let closed = Date()
        var written = false
        while !written, Date().timeIntervalSince(closed) < 5 { written = try shell("cat ~/viy-files/new.rtf 2>/dev/null").output.contains("saved") }
        log(String(format: "the file was there %.1f s after the panel", Date().timeIntervalSince(closed)))
        guard written else { throw Failure("not saved: \(try shell("ls -R ~/viy-files")); screen in \(keepPicture())") }
        _ = try shell("pkill -9 -x TextEdit")
        try places(home)
        _ = try shell("rm -r ~/viy-files /tmp/viy-tmp.txt")
        log("panels: ok")
    }

    /// Folders, links, and a place that macOS knows by another name: the test application tells what its panel gave it.
    private func places(_ home: String) throws {
        let app = URL(filePath: ProcessInfo.processInfo.environment["VIY_PROBE"] ?? "Examples/.build/Probe.app"), files = home + "/viy-files"
        guard FileManager.default.fileExists(atPath: app.path) else { throw Failure("no \(app.path): run Examples/build-probe.sh first") }
        try client.call("vm.copy", CopyRequest(direction: .toVM, hostPath: app.path, vmPath: "/Applications/Probe.app", replace: true), timeout: 120)
        let ready = "mkdir ~/viy-files/in; ln -s ~/viy-files/first.txt ~/viy-files/link.txt; ln -s ~/viy-files/in ~/viy-files/way; echo x > \"$HOME/viy-files/Nouveau d'été.txt\"; echo x > /tmp/viy-tmp.txt; open /Applications/Probe.app --args --menu-bar"
        guard try shell(ready).status == 0 else { throw Failure("no links or no Probe") }
        _ = try act(.waitFor(.init(.window, app: "Probe", title: "Menu Bar Probe"), ms: 30_000))
        for (path, right) in [("~/viy-files/in", ["\(files)/in"]), ("~/viy-files/way", ["\(files)/in", "\(files)/way"]),
                              ("~/viy-files/link.txt", ["\(files)/first.txt", "\(files)/link.txt"]), ("/tmp/viy-tmp.txt", ["/tmp/viy-tmp.txt", "/private/tmp/viy-tmp.txt"]),
                              // Probe has no Edit menu, so neither Cmd+A nor Cmd+V does anything there.
                              ("~/viy-files/Nouveau d'été.txt", ["\(files)/Nouveau d'été.txt"])] {
            _ = try act(.clickElement(.init(name: "cancel")), .clickElement(.init(name: "Choose…")), .chooseFile(path: path, ms: 20_000))
            let got = try until("what \(path) gave", 8) {
                try elements(.init(app: "com.machscout.viyvm.probe")).all.first { $0.identifier == "told" }?.value?.string.flatMap { $0.hasPrefix("chose ") ? String($0.dropFirst(6)) : nil }
            }
            log("\(path) gave \(got)")
            guard right.contains(got) else { throw Failure("\(path) gave \(got)") }
        }
        _ = try shell("pkill -9 -x Probe")
    }
}
