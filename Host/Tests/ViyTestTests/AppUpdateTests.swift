import CryptoKit
import Foundation
import Testing
@testable import ViyCore
import ViyProtocol
@testable import ViyTest

/// A machine that knows only what is installed in it, what runs, and the settings and files of an application.
private final class Desk: ViyTest.Runner, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var installed: [String: AppVersion] = [:], running: [(pid: Int, path: String)] = [], more = "", settings: [String: Any] = [:], names: [String] = [], contents: [String: String] = [:]
    /// What a package puts there; nil when it leaves the machine as it was.
    var package: AppVersion?, installerStatus: Int32 = 0, quits = true, inFront = true, ofRoot = false, requests = "", feedText = "", onCopy: ((CopyRequest) -> Void)?
    /// How many times macOS asks whether the guest tools may read something; commands that read settings and files wait until then.
    var questions = 0
    /// Whether ViyVM says that a command waits for macOS, and whose window the question is in.
    var told = true, sureAfter = 0.0, asker = "com.apple.UserNotificationCenter"
    /// What the command for the settings says when macOS lets nobody into the sandbox.
    var refused: String?
    var calls: [String] { lock.withLock { _calls } }
    func called(_ part: String) -> Int? { calls.firstIndex { $0.contains(part) } }

    init(_ v: AppVersion? = nil, runs: Bool = true) {
        guard let v else { return }
        installed[v.path] = v
        if runs { running = [(7, "\(v.path)/Contents/MacOS/Notes")] }
    }
    var look: String {
        installed.sorted { $0.key < $1.key }.map { "app\t\($0)\t\($1.id)\t\($1.version)\t\($1.build)\t\($1.signature.hash ?? "")\n" }.joined()
            + running.map { "process\t\($0.pid)\tFri Dec 25 10:00:0\($0.pid % 10) 2026\t\($0.path)\n" }.joined() + more
    }
    private func asks(_ look: JSONValue) -> Bool { look["app"].map { $0.string == asker } ?? true }
    private func quit() { if quits { running.removeAll { $0.path.contains("/Contents/MacOS/") } } }

    func call(_ method: String, _ params: JSONValue, timeout: Double) async throws -> (result: JSONValue, data: Data?) {
        func ran(_ output: String = "", _ status: Int32 = 0, _ errors: String = "") throws -> (JSONValue, Data?) { (try JSONValue(encoding: ExecResult(status: status, output: output, errors: errors)), nil) }
        switch method {
        case "vm.events": return (try JSONValue(encoding: EventsPage(events: [], cursor: "r-1", remaining: 0)), nil)
        case "vm.elements": return (try JSONValue(encoding: ElementList(elements: questions == 0 || !asks(params) ? [] : [
            ElementInfo(ref: "e-1", depth: 0, role: "Window", name: "alert", frame: Rect(x: 510, y: 110, width: 260, height: 196)),
            ElementInfo(ref: "e-2", depth: 1, role: "StaticText", value: .string("„ViyGuestTools“ möchte auf Daten anderer Apps zugreifen."), frame: Rect(x: 529, y: 213, width: 222, height: 34)),
            ElementInfo(ref: "e-3", depth: 1, role: "Button", name: "Nicht erlauben", identifier: "action-button-3", frame: Rect(x: 525, y: 261, width: 112, height: 30)),
            ElementInfo(ref: "e-4", depth: 1, role: "Button", name: "Erlauben", identifier: "action-button-1", frame: Rect(x: 643, y: 261, width: 112, height: 30))], app: questions > 0 && asks(params) ? AppInfo(pid: 9, name: "UserNotificationCenter", bundleID: asker) : nil)), nil)
        case "vm.state":
            var s = VMStatus(name: "vm", state: .guestReady, display: Rect(x: 0, y: 0, width: 1000, height: 800), screenSource: nil)
            s.apps = running.isEmpty ? [] : [AppInfo(pid: 7, name: "Notes", bundleID: "com.example.notes")]
            if questions > 0 { s.windows = [WindowInfo(id: "w9", app: AppInfo(pid: 9, name: "UserNotificationCenter"), title: "alert", frame: Rect(x: 510, y: 110, width: 260, height: 196), layer: 3)] }
            s.activeApp = inFront ? s.apps?.first : AppInfo(pid: 1, name: "Finder", bundleID: "com.apple.finder")
            return (try JSONValue(encoding: s), nil)
        case "vm.input":
            lock.withLock { _calls.append("input \(params)") }
            if questions > 0 { questions -= 1 } else { quit() }
            return (.object([:]), nil)
        case "vm.copy":
            let r: CopyRequest = try params.decode()
            lock.withLock { _calls.append("copy \(URL(filePath: r.hostPath).lastPathComponent) to \(r.vmPath)") }
            if r.hostPath.hasSuffix(".app") {
                if ofRoot { throw ViyError(.badRequest, "Can't replace \(r.vmPath): Permission denied") }
                installed[r.vmPath] = try AppVersion(URL(filePath: r.hostPath))
            }
            if r.vmPath.hasSuffix("appcast.xml") { feedText = try String(contentsOfFile: r.hostPath, encoding: .utf8) }
            onCopy?(r)
            return (.object([:]), nil)
        case "vm.exec", "vm.exec_root":
            let r: ExecRequest = try params.decode(), c = r.command ?? [], line = c.joined(separator: " ")
            lock.withLock { _calls.append((method == "vm.exec_root" ? "root " : "") + (c.first == "/bin/zsh" ? "zsh \(c.dropFirst(3).joined(separator: " "))" : line)) }
            switch c.first {
            case "/bin/zsh" where questions > 0 && ["settings", "files"].contains(c[3]):
                var r = ExecResult(status: 143, output: "", errors: "", timedOut: true)
                if told, try (params.decode() as ExecRequest).timeout ?? 0 >= sureAfter { r.asked = "„ViyGuestTools“ möchte auf Daten anderer Apps zugreifen." }
                return (try JSONValue(encoding: r), nil)
            case "/bin/zsh" where c[3] == "look": return try ran(look)
            case "/bin/zsh" where c[3] == "settings" && refused != nil: return (try JSONValue(encoding: ExecResult(status: 1, output: "", errors: refused!)), nil)
            case "/bin/zsh" where c[3] == "settings": return try ran(String(decoding: PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0), as: UTF8.self))
            case "/bin/zsh" where c[4] == "names": return try ran(names.map { $0 + "\n" }.joined())
            case "/bin/zsh":
                return try ran(c.dropFirst(5).filter { k in contents.keys.contains { $0.hasPrefix(k.replacing("~", with: "/Users/test")) } }.map { "found\t\($0)\n" }.joined() + contents.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)\n" }.joined())
            case "/bin/ps": return try ran(running.map(\.path).joined(separator: "\n"))
            case "/usr/bin/osascript": quit(); return try ran()
            case "/bin/sh" where line.contains("chown") && method == "vm.exec_root": ofRoot = false; return try ran()
            case "/usr/bin/plutil": return try ran("com.example.notes\n")
            case "/usr/sbin/installer":
                if let package { installed[package.path] = package }
                return try ran("installer: The install failed.", installerStatus)
            case "/bin/cat": return try ran(requests)
            case "/usr/bin/open": running = [(8, "/Applications/Notes.app/Contents/MacOS/Notes")]; return try ran()
            default: return try ran()
            }
        default: return (.object([:]), nil)
        }
    }
    var vm: VM { VM(name: "test-x", image: "img", os: .v(15, 6), runner: self, interval: 0.005, grace: 0.02) }
}

@Suite(.serialized) struct AppUpdateTests {
    let shelf: Shelf, old, new: AppVersion
    init() throws { shelf = try Shelf(); old = try shelf.one(shelf.app("1.0", build: "1")); new = try shelf.one(shelf.app("2.0", build: "2")) }

    @Test func installPutsAnyKindOfFileThere() async throws {
        let d = Desk()
        #expect(try await d.vm.install(shelf.one(shelf.zip(old.app, "a.zip"))).called == "com.example.notes")
        #expect(d.called("copy Notes.app to /Applications/Notes.app") != nil)
        let p = try shelf.one(shelf.pkg(old.app, "a.pkg")), e = Desk()
        e.package = p
        try await e.vm.install(p)
        #expect(e.calls.contains { $0.hasPrefix("root /usr/sbin/installer -allowUntrusted -pkg /private/tmp/viy-") && $0.hasSuffix(" -target /") })
        e.installerStatus = 1
        #expect(await message { try await e.vm.install(p) } == "a.pkg was not installed: installer ended with 1.\ninstaller: The install failed.")
    }

    @Test func theOldOneIsQuitAndReplaced() async throws {
        let d = Desk(old)
        let u = try await d.vm.update(old, to: new)
        #expect(u.version == "2.0" && u.build == "2" && u.keepsPermissions && u.path == "/Applications/Notes.app" && u.app.called == "com.example.notes")
        #expect(u.description == "Notes 1.0 (1) → Notes 2.0 (2), permissions stay")
        // The settings are read when it has written them, and before the new one is there.
        let quit = try #require(d.called("cmd+q")), read = try #require(d.called("zsh settings com.example.notes")), copy = try #require(d.called("copy Notes.app"))
        #expect(quit < read && read < copy)
        try await u.expectNothingOld(within: 0)
    }

    /// Seen on 13.6: a user may write into /Applications, and still can't move aside what an installer has put there.
    @Test func whatAnInstallerHasPutThereIsReplacedToo() async throws {
        let p = try shelf.one(shelf.pkg(old.app, "old.pkg")), d = Desk(p)
        d.ofRoot = true
        #expect(try await d.vm.update(p, to: new).version == "2.0")
        d.ofRoot = true
        try await d.vm.install(old)
        #expect(d.installed["/Applications/Notes.app"] == old)
    }

    @Test func oneThatIsNotInFrontIsAskedToQuit() async throws {
        let d = Desk(old); d.inFront = false
        _ = try await d.vm.update(old, to: new)
        #expect(d.called("cmd+q") == nil && d.called("osascript") != nil)
    }

    @Test func aProcessThatRunsOnIsOfTheOldVersion() async throws {
        let d = Desk(old)
        d.running += [(8, "/Applications/Notes.app/Contents/Library/LoginItems/Agent.app/Contents/Library/agent"), (9, "/usr/sbin/cupsd")]
        let u = try await d.vm.update(old, to: new, by: .replacing(whileRunning: true))
        #expect(d.called("cmd+q") == nil)
        #expect(try await u.oldParts() == ["process 7 has been running since before the update: /Applications/Notes.app/Contents/MacOS/Notes",
                                           "process 8 has been running since before the update: /Applications/Notes.app/Contents/Library/LoginItems/Agent.app/Contents/Library/agent"])
        #expect(await message { try await u.expectNothingOld(within: 0) }.contains("left something of the old version after 0 s:\n- process 7"))
        d.running = [(17, "/Applications/Notes.app/Contents/MacOS/Notes")]
        try await u.expectNothingOld(within: 0)
    }

    @Test func messagesSayWhatIsWrong() async throws {
        let nothing = Desk()
        #expect(await message { try await nothing.vm.update(old, to: new) } == "There is no /Applications/Notes.app in the VM. Install it first: vm.install(old).")
        let other = Desk(new)
        #expect(await message { try await other.vm.update(old, to: new) } == "/Applications/Notes.app is 2.0 (2), and not Notes 1.0 (1) of Notes.app. Install it first: vm.install(old).")
        // The same version, built once more.
        let twin = try shelf.one(shelf.app("1.0", build: "1", info: ["Extra": 1]))
        #expect(await message { try await Desk(twin).vm.update(old, to: new) }.contains("is 1.0 (1) of another build, and not Notes 1.0 (1)"))
        #expect(await message { try await Desk(old).vm.update(old, to: new, by: .installer) }.contains("has no installer package"))
        let p = try shelf.one(shelf.pkg(new.app, "new.pkg")), d = Desk(old)
        #expect(await message { try await d.vm.update(old, to: p, by: .replacing) }.contains("update by .installer"))
        #expect(await message { try await d.vm.update(old, to: p) }.contains("The installer reported success; packages leave out what is older"))
        #expect(await message { try await d.vm.update(old, to: new, keeping: ["~/notes.txt"]) } == "keeping: there is no ~/notes.txt in the VM before the update.")
        // Nothing was changed by any of them.
        #expect(d.installed["/Applications/Notes.app"] == old)
    }

    @Test func anInstallerIsTheWayOfAPackage() async throws {
        let p = try shelf.one(shelf.pkg(new.app, "new.pkg")), d = Desk(old)
        d.package = p
        #expect(try await d.vm.update(old, to: p).version == "2.0")
        #expect(d.called("cmd+q") == nil && d.called("root /usr/sbin/installer") != nil)
    }

    @Test func anotherNameLeavesTheOldOneThere() async throws {
        let d = Desk(old), renamed = try shelf.one(shelf.app("2.0", name: "Notes 2"))
        let u = try await d.vm.update(old, to: renamed)
        #expect(u.path == "/Applications/Notes 2.app")
        #expect(try await u.oldParts() == ["/Applications/Notes.app is still there beside /Applications/Notes 2.app"])
    }

    @Test func whatIsLostIsNamed() async throws {
        let d = Desk(old)
        d.settings = ["theme": "dark", "name": "Alice", "sizes": ["b": 2, "a": [1, 2]], "count": 1, "NSWindow Frame main": "1 2", "SULastCheckTime": Date()]
        d.names = ["/Users/test/Library/Application Support/Notes/notes.db", "/Users/test/Library/Application Support/Notes/log"]
        d.contents = ["/Users/test/a.txt": String(repeating: "a", count: 32), "/Users/test/b c.txt": String(repeating: "b", count: 32)]
        let u = try await d.vm.update(old, to: new, keeping: ["~/a.txt", "~/b c.txt"])
        #expect(try await u.changes().isEmpty)
        try await u.expectDataKept()

        d.settings = ["theme": "light", "sizes": ["a": [1, 2], "b": 2], "count": 1, "NSWindow Frame main": "3 4", "added": true]
        d.names = ["/Users/test/Library/Application Support/Notes/notes.db", "/Users/test/Library/Application Support/com.example.notes/new.db"]
        d.contents["/Users/test/a.txt"] = nil; d.contents["/Users/test/b c.txt"] = String(repeating: "c", count: 32)
        #expect(try await u.changes().map(\.description) == [
            "the setting added is new", "the setting name is gone", "the setting theme has changed", "the file /Users/test/a.txt is gone", "the file /Users/test/b c.txt has changed",
            "the file /Users/test/Library/Application Support/Notes/log is gone", "the file /Users/test/Library/Application Support/com.example.notes/new.db is new"])
        let said = await message { try await u.expectDataKept(except: ["theme", "*/Notes/log"]) }
        #expect(said == "Notes 1.0 (1) → Notes 2.0 (2) did not keep everything:\n- the setting name is gone\n- the file /Users/test/a.txt is gone\n- the file /Users/test/b c.txt has changed")
        // A test may have typed them from the Keychain.
        #expect(!"\(u) \(u.data)".contains("Alice"))
        try await u.expectDataKept(except: ["theme", "name", "/Users/*"])
    }

    /// Seen on 15.6.1 and 26.6.2 with TextEdit: until somebody answers, `defaults export` has no end.
    @Test func theQuestionOfMacOSAboutTheGuestToolsIsAnswered() async throws {
        let d = Desk(old, runs: false)
        d.settings = ["theme": "dark"]; d.contents = ["/Users/test/Desktop/a.txt": String(repeating: "a", count: 32)]; d.questions = 2
        let u = try await d.vm.update(old, to: new, keeping: ["~/Desktop/a.txt"])
        #expect(try d.questions == 0 && u.data.get().settings.count == 1 && u.data.get().kept.count == 1)
        #expect(d.calls.filter { $0.hasPrefix("input") }.count == 2 && d.calls.filter { $0.hasPrefix("zsh settings") }.count == 3)
        // Files in a sandbox count too.
        #expect(d.called("~/Library/Containers/com.example.notes/Data/Library/Application Support") != nil)
        d.settings = [:]; d.questions = 1
        // The guest tools need some seconds to be sure, and a slow VM more than the first try gives them.
        d.sureAfter = 20
        #expect(try await u.changes().map(\.description) == ["the setting theme is gone"])
    }

    /// Nothing is clicked when the command only takes long, or when the name is in a window of somebody else.
    @Test func onlyTheQuestionOfMacOSIsAnswered() async throws {
        for (told, asker) in [(false, "com.apple.UserNotificationCenter"), (true, "com.example.editor")] {
            let d = Desk(old, runs: false)
            d.settings = ["theme": "dark"]; d.questions = 1; d.told = told; d.asker = asker
            _ = try? await d.vm.update(old, to: new)
            #expect(d.questions == 1 && d.called("zsh settings") != nil && !d.calls.contains { $0.hasPrefix("input") })
        }
    }

    @Test func whatMacOSAskedComesWithTheResult() {
        var r = ExecResult(status: 143, output: "", errors: "", timedOut: true)
        r.asked = "a question"; r.hint = "a way out"
        #expect(r.ran.asked == "a question" && r.ran.hint == "a way out" && r.ran.timedOut)
    }

    /// Seen on 27.3.1 with TextEdit: no question comes, and `defaults export` alone would say that there are no settings.
    @Test func anUpdateGoesOnWhenMacOSLetsNobodyIntoTheSandbox() async throws {
        let d = Desk(old), says = "ls: /Users/admin/Library/Containers/com.example.notes/Data: Operation not permitted\n"
        d.refused = says
        let u = try await d.vm.update(old, to: new)
        #expect(u.version == "2.0")
        #expect(await message { try await u.expectDataKept() } == "The settings of com.example.notes could not be read: \(says)")
        // Whoever names files asks for the data, and is told before anything has changed.
        let e = Desk(old)
        e.refused = "no"
        #expect(await message { try await e.vm.update(old, to: new, keeping: ["~/a.txt"]) } == "The settings of com.example.notes could not be read: no")
        #expect(e.installed["/Applications/Notes.app"] == old)
    }

    @Test func partsInTheSystemAreCompared() async throws {
        func inside(_ version: String, _ helper: String?) -> (URL) throws -> Void {
            { app in
                let place = app.appending(path: "Contents/Library")
                try Shelf.write(["CFBundleIdentifier": "com.example.notes.filter", "CFBundleShortVersionString": version, "CFBundleVersion": "5"], place.appending(path: "SystemExtensions/com.example.notes.filter.systemextension/Contents/Info.plist"))
                guard let helper else { return }
                let file = place.appending(path: "LaunchServices/com.example.notes.helper")
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: file)
                try Shelf.sign(file, "identifier \"\(helper)\"")
            }
        }
        let old = try shelf.one(shelf.app("1.0", inside("1.0", "one"))), new = try shelf.one(shelf.app("2.0", inside("2.0", "two"))), bare = try shelf.one(shelf.app("3.0"))
        let before = SystemLook.Parts(old.app), after = SystemLook.Parts(new.app)
        #expect(before.extensions == ["com.example.notes.filter": "1.0/5"] && before.helpers.count == 1 && before.helpers != after.helpers)
        func more(_ helper: String, _ version: String, _ state: String = "activated enabled") -> String {
            "helper\tcom.example.notes.helper\t\(helper)\nhelper\tcom.example.other\tabc\nextension\t1 extension(s)\nextension\tenabled\tactive\tteamID\tbundleID (version)\tname\t[state]\n"
                + "extension\t*\t*\tABCDE12345\tcom.example.notes.filter (\(version)/5)\tNotes\t[\(state)]\nextension\t\t\tABCDE12345\tcom.example.notes.filter (0.9/5)\tNotes\t[terminated waiting to uninstall on reboot]\n"
                + "job\t/Library/LaunchDaemons/a.plist\t/Applications/Notes.app/Contents/Resources/tool\tgone\njob\t/Library/LaunchDaemons/b.plist\t/Applications/Other.app/tool\tgone\njob\t/Library/LaunchDaemons/c.plist\t/Library/PrivilegedHelperTools/com.example.notes.helper\tthere\n"
        }
        let d = Desk(old), helper = "com.example.notes.helper"
        d.more = more(before.helpers[helper]!, "1.0")
        let u = try await d.vm.update(old, to: new)
        #expect(try await u.oldParts() == ["the helper /Library/PrivilegedHelperTools/com.example.notes.helper is not the one of Notes 2.0", "the system extension com.example.notes.filter is 1.0/5 [activated enabled], and Notes 2.0 has 2.0/5",
                                           "/Library/LaunchDaemons/a.plist starts /Applications/Notes.app/Contents/Resources/tool, which is not there"])
        d.more = more(after.helpers[helper]!, "2.0").replacing("tool\tgone", with: "tool\tthere")
        #expect(try await u.oldParts().isEmpty)
        let v = try await d.vm.update(new, to: bare)
        #expect(try await v.oldParts() == ["the helper /Library/PrivilegedHelperTools/com.example.notes.helper is still there, and Notes 3.0 has none", "the system extension com.example.notes.filter 2.0/5 is still there [activated enabled], and Notes 3.0 has none"])
    }

    /// The scripts themselves, with the programs of this Mac; they only read.
    @Test func theScriptsReadWhatIsThere() throws {
        func run(_ a: String...) throws -> String {
            let p = Process(), o = Pipe()
            p.executableURL = URL(filePath: "/bin/zsh"); p.arguments = ["-c"] + a; p.standardOutput = o; p.standardError = FileHandle.nullDevice
            try p.run()
            let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            #expect(p.terminationStatus == 0)
            return String(decoding: d, as: UTF8.self)
        }
        let look = SystemLook(try run(SystemLook.script, "look", old.app.path, "/nothing/here.app"))
        #expect(look.apps == [.init(path: old.app.path, id: "com.example.notes", version: "1.0", build: "1", hash: old.signature.hash!)])
        #expect(look.apps[0].differs(from: old) == nil && look.apps[0].differs(from: new) == "1.0 (1)")
        #expect(look.processes.contains { $0.pid == "1" && $0.path == "/sbin/launchd" && $0.start.hasSuffix(" 20\($0.start.suffix(2))") })
        let files = try run(AppData.script, "files", "contents", old.app.path + "/Contents/Info.plist", "/nothing/here").split(separator: "\n")
        #expect(files.count == 2 && files[0] == "found\t\(old.app.path)/Contents/Info.plist" && files[1].hasSuffix(" \(old.app.path)/Contents/Info.plist") && files[1].split(separator: " ")[0].count == 32)
        #expect(try run(AppData.script, "files", "names", old.app.path).contains("\(old.app.path)/Contents/MacOS/Notes\n"))
    }

    @Test func equalSettingsHaveEqualMarks() {
        #expect(AppData.mark(["a": 1, "b": [true, "x"]] as [String: Any]) == AppData.mark(["b": [true, "x"], "a": 1] as [String: Any]))
        #expect(AppData.mark("1") != AppData.mark(1) && AppData.mark(["a", "b"]) != AppData.mark(["a;text 1:b"]) && AppData.mark(Data([1])) != AppData.mark(Data([2])))
    }

    // MARK: Sparkle

    private let key = Curve25519.Signing.PrivateKey()
    private func sparkle(_ version: String, _ build: String, key: String? = nil, info: [String: Any] = [:]) throws -> URL {
        let app = try shelf.app(version, build: build, info: ["SUPublicEDKey": key ?? self.key.publicKey.rawRepresentation.base64EncodedString()].merging(info) { $1 })
        // After signing: codesign takes no empty framework. Only its name is looked for.
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/Frameworks/Sparkle.framework"), withIntermediateDirectories: true)
        return app
    }

    @Test func sparkleTakesTheUpdateFromAFeedInTheVM() async throws {
        let old = try shelf.one(sparkle("1.0", "1")), file = try shelf.zip(sparkle("2.0", "2", info: ["LSMinimumSystemVersion": "13.0"]), "Notes.zip"), new = try shelf.one(file)
        let signature = try key.signature(for: Data(contentsOf: file)).base64EncodedString(), d = Desk(old)
        let u = try await d.vm.update(old, to: new, by: .sparkle(signature: signature, arguments: ["-quiet"]) { app in
            #expect(app.called == "com.example.notes")
            d.installed["/Applications/Notes.app"] = new
        }, within: 1)
        #expect(u.version == "2.0")
        let start = try #require(d.calls.first { $0.hasPrefix("/usr/bin/open") })
        let port = try #require(start.firstMatch(of: /-SUFeedURL http:\/\/localhost:(\d+)\/appcast.xml -SUEnableAutomaticChecks NO -quiet$/)).1
        let item = try #require(try XMLDocument(xmlString: d.feedText).rootElement()?.nodes(forXPath: "channel/item").first as? XMLElement), enclosure = try #require(item.elements(forName: "enclosure").first)
        #expect(item.elements(forName: "sparkle:version").first?.stringValue == "2" && item.elements(forName: "sparkle:minimumSystemVersion").first?.stringValue == "13.0")
        #expect(enclosure.attribute(forName: "url")?.stringValue == "http://localhost:\(port)/update.zip" && enclosure.attribute(forName: "sparkle:edSignature")?.stringValue == signature)
        #expect(enclosure.attribute(forName: "length")?.stringValue == "\(try Data(contentsOf: file).count)")
        #expect(d.calls.last { $0.contains("httpd") }?.contains("-k stop; rm -rf /private/tmp/viy-feed-") == true)

        // The one that ran before is of the old version.
        #expect(try await u.oldParts() == ["process 8 has been running since before the update: /Applications/Notes.app/Contents/MacOS/Notes"])

        let silent = Desk(old)
        silent.requests = "/appcast.xml?ready 200\n"
        #expect(await message { try await silent.vm.update(old, to: new, by: .sparkle(signature: signature) { _ in }, within: 0) }.contains("It has not asked for the feed"))
        #expect(silent.called("-k stop") != nil)
        #expect(SparkleFeed.explain("/appcast.xml?ready 200\n/appcast.xml 200\n").contains("has read the feed"))
        #expect(SparkleFeed.explain("/appcast.xml 200\n/update.zip 200\n").contains("has downloaded the update"))
    }

    @Test func whatSparkleWouldRefuseIsToldBefore() async throws {
        let plain = old, app = try sparkle("2.0", "2"), file = try shelf.zip(app, "Notes.zip"), new = try shelf.one(file), good = try key.signature(for: Data(contentsOf: file)).base64EncodedString()
        func said(_ old: AppVersion, _ new: AppVersion, _ signature: String) async -> String {
            let d = Desk(old), m = await message { try await d.vm.update(old, to: new, by: .sparkle(signature: signature) { _ in }) }
            #expect(d.calls.isEmpty)
            return m
        }
        let first = try shelf.one(sparkle("1.0", "1"))
        #expect(await said(plain, new, good).contains("there is no Sparkle.framework"))
        #expect(await said(first, try shelf.one(app), good).contains("Sparkle takes an archive"))
        #expect(await said(try shelf.one(sparkle("1.0", "1", key: "")), new, good).contains("no SUPublicEDKey. Such a version"))
        #expect(await said(try shelf.one(sparkle("1.0", "1", info: ["SURequireSignedFeed": true])), new, good).contains("SURequireSignedFeed"))
        #expect(await said(first, new, try key.signature(for: Data()).base64EncodedString()).contains("the signature does not fit Notes.zip"))
        #expect(await said(try shelf.one(sparkle("1.0", "2")), new, good).contains("Sparkle compares CFBundleVersion, and 2 is not newer than 2"))
        let bare = try shelf.zip(shelf.app("2.0", build: "2"), "bare.zip")
        #expect(await said(first, try shelf.one(bare), try key.signature(for: Data(contentsOf: bare)).base64EncodedString()).contains("the new version has no SUPublicEDKey"))
    }
}
