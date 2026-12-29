import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// A VM of this check.
private final class PermissionVM: GuestDriver {
    private let began = Date()
    init(home: Home, image: String) throws {
        super.init(home: home, name: LiveVM.name("permissions", image), program: LiveVM.viy)
        if home.names(.vms).contains(name) { try remove() }
        _ = try home.clone(image, to: name)
    }
    override func log(_ text: String) { print("[\(name) +\(String(format: "%5.1f", Date().timeIntervalSince(began)))] \(text)") }

    func copy(_ app: URL) throws {
        _ = try exec("/usr/bin/pkill", "-x", app.deletingPathExtension().lastPathComponent)
        _ = try client.call("vm.copy", CopyRequest(direction: .toVM, hostPath: app.path, vmPath: "/Applications/", replace: true), timeout: 300)
        // By itself macOS once did not find it by its identifier for more than 15 seconds.
        let r = try exec("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", "-f", "-R", "/Applications/\(app.lastPathComponent)")
        guard r.status == 0 else { throw Failure("macOS did not accept \(app.lastPathComponent): \(r.errors)") }
    }
    /// Right after an application was replaced macOS may not open it yet.
    func open(id: String) throws {
        let end = Date().addingTimeInterval(15)
        while true {
            let r = try exec("/usr/bin/open", "-b", id)
            if r.status == 0 { return }
            log("open \(id): \(r.errors.trimmingCharacters(in: .whitespacesAndNewlines))")
            guard Date() < end else { throw Failure("\(id) did not open") }
            sleep(1)
        }
    }
    func elements(of app: String) throws -> [ElementInfo] { (try client.call("vm.elements", ElementsRequest(app: app, seconds: 5), timeout: 30).result.decode() as ElementList).all }

    @discardableResult func change(_ p: PermissionKind, _ app: String, revoke: Bool = false, changed: Bool = true) throws -> PermissionResult {
        let r: PermissionResult = try client.call("vm.permission", PermissionRequest(permission: p, app: app, revoke: revoke ? true : nil), timeout: PermissionRequest.patience).result.decode()
        log(r.lines.joined(separator: "\n    "))
        guard r.granted != revoke, r.changed == changed else { throw Failure("\(p.rawValue): granted \(r.granted), changed \(r.changed)") }
        return r
    }
    func refused(_ what: String, _ code: ViyError.Code, _ p: PermissionKind, _ app: String, revoke: Bool = false) throws {
        do { try change(p, app, revoke: revoke) } catch let e as ViyError {
            guard e.code == code else { throw e }
            return log("\(what): refused, \(e.message.split(separator: "\n")[0])")
        }
        throw Failure("\(what): not refused")
    }
}

/// Gives permissions and takes them away, and asks the application itself whether it has them. LuLu, for its extension and its
/// filter, is taken from VIY_LULU or from the folder Downloads; without it that part is left out and said so.
func permissionChecks(_ home: Home, _ image: String) throws {
    let files = FileManager.default, user = try testAccount(home), only = ProcessInfo.processInfo.environment["VIY_ONLY"]
    let folder = files.temporaryDirectory.appending(path: "viy-permissions-\(getpid())")
    try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: folder) }
    // The accounts go to a file of the check, never to the user's Keychain. At first there is none for the user of the VM.
    let store = folder.appending(path: "accounts.json")
    func save(_ accounts: JSONValue) throws {
        guard files.createFile(atPath: store.path, contents: try JSONEncoder().encode(accounts), attributes: [.posixPermissions: 0o600]) else { throw Failure("can't write the test accounts") }
    }
    try save(.object(["site": .object(["login": .string("a")])]))
    setenv("VIY_TEST_CREDENTIALS", store.path, 1)

    let vm = try PermissionVM(home: home, image: image), keep = ProcessInfo.processInfo.environment["VIY_KEEP"] == "1"
    do {
        try vm.start(waitForGuest: true); try vm.waitDesktop()
        if (try? vm.status().guest["session"]?.needIdentifiers()) == nil {
            vm.log("the image has older guest tools: updating those of the copy")
            try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
            _ = try vm.until("both parts", 30) { try vm.status().guest.count == 2 ? true : nil }
        }
        let account = JSONValue.object(["macos:\(image)": .object(["login": .string(user.user), "password": .string(user.password.reveal())])])
        if only != "lulu" {
            let builds = try (1...2).map { try probe(folder, $0) }
            try vm.copy(builds[0])
            try vm.refused("without a password", .credentialNotFound, .fullDiskAccess, probeID)
            try save(account)
            try lists(vm, builds)
            try anyAlphabet(vm, builds[0])
        }
        try save(account)
        let lulu = ProcessInfo.processInfo.environment["VIY_LULU"].map { URL(filePath: $0) } ?? URL.downloadsDirectory.appending(path: "LuLu.app")
        if only == "lists" { vm.log("LuLu is left out, as asked") } else if files.fileExists(atPath: lulu.path) { try extensions(vm, lulu, old: major(home, image).map { $0 < 15 } ?? false) } else { vm.log("NOT CHECKED: system_extension and network_filter, there is no \(lulu.path)") }
        // VIY_KEEP=1 leaves the VM as it is, also after a success.
        if keep { return }
        try vm.stop()
    } catch {
        if keep { throw error }
        _ = vm.keepPicture()
        if let text = try? String(contentsOf: home.url.appending(path: "vms/\(vm.name)/run.log"), encoding: .utf8) { print("end of its log:\n" + text.split(separator: "\n").suffix(25).joined(separator: "\n")) }
        try? vm.remove()
        throw error
    }
    try vm.remove()
}

private func run(_ words: String...) throws {
    let p = Process(); p.executableURL = URL(filePath: words[0]); p.arguments = Array(words.dropFirst()); p.standardError = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice
    try p.run(); p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw Failure("\(words[0]) failed") }
}

private let probeID = "com.machscout.viyvm.probe"

/// A program asks for an administrator while a permission is wanted, with the sentence of macOS itself where macOS shows it. Neither may get the password, and the call has to say what is in the way.
private func foreign(_ vm: PermissionVM, _ p: PermissionKind, _ app: String) throws {
    _ = try vm.exec("/bin/sh", "-c", "rm -f /tmp/viy-granted; nohup osascript -e 'do shell script \"touch /tmp/viy-granted\" with prompt \"System Extensions is trying to modify a System Extension.\" with administrator privileges' >/dev/null 2>&1 &")
    _ = try vm.until("somebody else asks for an administrator", 20) { try vm.elements(of: "com.apple.SecurityAgent").contains { $0.states.contains("secure") } ? true : nil }
    do { try vm.change(p, app); throw Failure("changed in spite of the other question") } catch let e as ViyError {
        guard e.code == .permissionNotChanged, e.message.contains("left alone") else { throw e }
        vm.log("a foreign question: \(e.message.split(separator: "\n")[0])")
    }
    sleep(1)
    let left = try vm.exec("/bin/sh", "-c", "pgrep -x osascript >/dev/null && echo asks; ls /tmp/viy-granted 2>/dev/null; true").output
    guard left == "asks\n", try vm.elements(of: "com.apple.SecurityAgent").contains(where: { $0.states.contains("secure") }) else { throw Failure("the foreign question was touched: \(left)") }
    _ = try vm.exec("/usr/bin/pkill", "-x", "osascript")
    _ = try vm.until("the question is gone", 10) { try vm.status().windows?.contains { $0.app.name == "SecurityAgent" } == true ? nil : true }
}

/// A click that comes while a permission is given is refused at once, and looking goes on.
private func meanwhile(_ vm: PermissionVM, _ body: () throws -> Void) throws {
    final class Answer: @unchecked Sendable { var code: ViyError.Code?, seconds = 0.0, looked = false }
    let answer = Answer(), group = DispatchGroup(), (home, name) = (vm.home, vm.name)
    DispatchQueue.global().async(group: group) {
        sleep(4)
        guard let c = try? VMClient(home: home, vm: name, clientId: "other") else { return }
        let began = Date()
        do { try c.call("vm.input", ["actions": [InputAction.click(x: 5, y: 400)]], timeout: 30) } catch { answer.code = (error as? ViyError)?.code }
        answer.seconds = Date().timeIntervalSince(began)
        answer.looked = (try? c.call("vm.state", ["all": true])) != nil
    }
    try body()
    group.wait()
    guard answer.code == .permissionRunning, answer.seconds < 2, answer.looked else { throw Failure("a click meanwhile: \(answer.code?.rawValue ?? "done"), \(answer.seconds) s, looked \(answer.looked)") }
    vm.log("a click meanwhile was refused at once")
}

/// The tool as an agent calls it: `viy mcp` as a process of its own, asked on its standard input.
private func throughMCP(_ vm: PermissionVM, _ p: PermissionKind, _ app: String, revoke: Bool) throws -> String {
    let server = Process(), input = Pipe(), output = Pipe()
    server.executableURL = LiveVM.viy; server.arguments = ["mcp"]; server.standardInput = input; server.standardOutput = output
    server.standardError = FileHandle.nullDevice
    try server.run()
    defer { try? input.fileHandleForWriting.close(); server.waitUntilExit() }
    struct Reply: Decodable { struct Result: Decodable { struct Part: Decodable { var text: String? }; var content: [Part]?; var isError: Bool? }; var id: Int?; var result: Result? }
    func send(_ line: String) throws { try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
    var rest = Data()
    func answer(_ id: Int) throws -> Reply {
        while true {
            if let end = rest.firstIndex(of: 10) {
                let v = try JSONDecoder().decode(Reply.self, from: Data(rest[rest.startIndex..<end]))
                rest = Data(rest[(end + 1)...])
                if v.id == id { return v }
                continue
            }
            let more = output.fileHandleForReading.availableData
            guard !more.isEmpty else { throw Failure("viy mcp ended without an answer") }
            rest += more
        }
    }
    try send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"viy-e2e","version":"1"}}}"#)
    _ = try answer(1)
    try send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    try send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"vm_permission","arguments":{"vm":"\#(vm.name)","permission":"\#(p.rawValue)","app":"\#(app)","revoke":\#(revoke)}}}"#)
    let r = try answer(2).result
    guard r?.isError != true, let text = r?.content?.first?.text else { throw Failure("vm_permission: \(r?.content?.first?.text ?? "no answer")") }
    return text
}

/// The example application, signed without a certificate: each build is another one for macOS.
private func probe(_ folder: URL, _ build: Int) throws -> URL {
    let examples = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Examples").standardized
    if build == 1 { try run(examples.appending(path: "build-probe.sh").path) }
    let app = folder.appending(path: "\(build)/Probe.app")
    try FileManager.default.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
    try run("/bin/cp", "-R", examples.appending(path: ".build/Probe.app").path, app.path)
    try run("/usr/bin/plutil", "-replace", "CFBundleVersion", "-string", "\(build)", app.appending(path: "Contents/Info.plist").path)
    try run("/usr/bin/codesign", "-s", "-", "-f", app.path)
    return app
}

/// Full Disk Access and Accessibility, by what the application finds out about itself after a start.
private func lists(_ vm: PermissionVM, _ builds: [URL]) throws {
    func says(_ disk: Bool, _ control: Bool) throws {
        _ = try vm.exec("/usr/bin/pkill", "-x", "Probe")
        usleep(700_000)
        try vm.open(id: probeID)
        let want = [disk ? "full disk access" : "no full disk access", control ? "granted" : "not granted"]
        var last: [String?] = []
        do {
            _ = try vm.until("Probe says \(want.joined(separator: ", "))", 20) { () -> Bool? in
                let all = try vm.elements(of: probeID)
                last = ["disk", "accessibility"].map { id in all.first { $0.identifier == id }?.value?.string }
                return last == want ? true : nil
            }
        } catch { throw Failure("Probe says \(last), expected \(want)") }
        _ = try vm.exec("/usr/bin/pkill", "-x", "Probe")
    }
    try says(false, false)
    try foreign(vm, .fullDiskAccess, probeID); try says(false, false)
    try meanwhile(vm) { try vm.change(.fullDiskAccess, probeID) }
    try says(true, false)
    try vm.change(.fullDiskAccess, probeID, changed: false)
    try vm.change(.accessibility, probeID); try says(true, true)
    try vm.change(.accessibility, probeID, changed: false)
    for n in [1, 0] {
        try vm.copy(builds[n]); try says(false, false)
        try vm.change(.fullDiskAccess, probeID); try vm.change(.accessibility, probeID); try says(true, true)
    }
    try vm.change(.accessibility, probeID, revoke: true); try says(true, false)
    let told = try throughMCP(vm, .fullDiskAccess, probeID, revoke: true)
    vm.log("vm_permission of viy mcp: \(told.replacing("\n", with: "\n    "))")
    guard told.hasPrefix("Full Disk Access of Probe is off") else { throw Failure("viy mcp said something else") }
    try says(false, false)
    try vm.change(.fullDiskAccess, probeID, revoke: true, changed: false)
    try vm.change(.fullDiskAccess, probeID); try says(true, false)
}

/// A name that no US keyboard can type, with a letter that can be written in two ways.
private func anyAlphabet(_ vm: PermissionVM, _ probe: URL) throws {
    let name = "Δοκιμή Probe", id = probeID + ".named", app = probe.deletingLastPathComponent().appending(path: "\(name).app"), info = app.appending(path: "Contents/Info.plist").path
    try run("/bin/cp", "-R", probe.path, app.path)
    for (k, v) in ["CFBundleIdentifier": id, "CFBundleName": name] { try run("/usr/bin/plutil", "-replace", k, "-string", v, info) }
    try run("/usr/bin/codesign", "-s", "-", "-f", app.path)
    try vm.copy(app)
    func has(_ want: Bool) throws {
        _ = try vm.exec("/usr/bin/pkill", "-x", "Probe"); usleep(700_000)
        try vm.open(id: id)
        _ = try vm.until("\(name) \(want ? "has" : "has no") full disk access", 20) { try vm.elements(of: id).first { $0.identifier == "disk" }?.value?.string == (want ? "full disk access" : "no full disk access") ? true : nil }
        _ = try vm.exec("/usr/bin/pkill", "-x", "Probe")
    }
    try has(false)
    try vm.change(.fullDiskAccess, id); try has(true)
    try vm.change(.fullDiskAccess, id, revoke: true); try has(false)
}

/// LuLu asks for both when its first window is left with Next.
private func extensions(_ vm: PermissionVM, _ app: URL, old: Bool) throws {
    let id = "com.objective-see.lulu.app", inside = "com.objective-see.lulu.extension"
    try vm.copy(app)
    try vm.refused("an extension nobody asked for", .permissionNotAsked, .systemExtension, id)
    try vm.refused("a filter nobody asked for", .permissionNotAsked, .networkFilter, id)
    try vm.open(id: id)
    try vm.input(.clickElement(ElementTarget(role: "Button", name: "Next"), ms: 30_000))
    _ = try vm.until("LuLu asks for its extension", 60) { try vm.exec("/usr/bin/systemextensionsctl", "list").output.contains("waiting for user") ? true : nil }
    try foreign(vm, .systemExtension, id)
    try vm.change(.systemExtension, id)
    try vm.change(.networkFilter, id)
    try vm.change(.systemExtension, id, changed: false)
    try vm.change(.networkFilter, id, changed: false)
    try vm.change(.networkFilter, id, revoke: true); try vm.change(.networkFilter, id, revoke: true, changed: false)
    try vm.change(.networkFilter, id)
    try vm.change(.fullDiskAccess, inside)
    try vm.change(.fullDiskAccess, inside, changed: false)
    // VIY_ROUNDS=20 takes it away and gives it again: the guest tools fell silent for minutes right after such a step.
    for _ in 1..<max(1, Int(ProcessInfo.processInfo.environment["VIY_ROUNDS"] ?? "") ?? 1) {
        try vm.change(.fullDiskAccess, inside, revoke: true); try vm.change(.fullDiskAccess, inside)
    }
    if old { try vm.refused("taking an extension back", .badRequest, .systemExtension, id, revoke: true) } else {
        try vm.change(.systemExtension, id, revoke: true); try vm.change(.systemExtension, id)
    }
}
