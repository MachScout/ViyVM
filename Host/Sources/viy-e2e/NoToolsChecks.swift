import Foundation
import ViyCore
import ViyProtocol

/// A VM without guest tools: pictures, coordinates, the keyboard and accounts. A copy of an image loses its guest tools for this, and
/// ViyVM forgets that it ever had some.
@Sendable func noToolsChecks(_ home: Home, _ image: String) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "viy-no-tools-\(getpid())"), store = folder.appending(path: "accounts.json")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let login = "viy.\(Int.random(in: 1000...9999))@example.test", password = "Zq7#" + String((0..<12).map { _ in "abcdefghkmnpqrstuvwxyz23456789".randomElement()! })
    /// Read anew by the runner each time.
    func save(allowed: Bool) throws {
        let all: JSONValue = .object(["site": .object(["login": .string(login), "password": .string(password), "allow_unchecked": .bool(allowed)])])
        guard FileManager.default.createFile(atPath: store.path, contents: try JSONEncoder().encode(all), attributes: [.posixPermissions: 0o600]) else { throw Failure("can't write the test accounts") }
    }
    try save(allowed: false)
    setenv("VIY_TEST_CREDENTIALS", store.path, 1)

    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("bare", image))) { vm in
        try vm.start(waitForGuest: true); try vm.waitDesktop()
        try openPage(vm, login: login, password: password, next: "m")
        try vm.wait("page", 30) { $0.contains { $0.text.contains("Nothing yet") } ? true : nil }
        // It has to open without anybody's help after the next login.
        let agent = "/Library/LaunchAgents/test.viy.page.plist"
        _ = try vm.asRoot("""
            /usr/libexec/PlistBuddy -c 'Add :Label string test.viy.page' -c 'Add :RunAtLoad bool true' -c 'Add :ProgramArguments array' -c 'Add :ProgramArguments:0 string /usr/bin/open' \
              -c 'Add :ProgramArguments:1 string -a' -c 'Add :ProgramArguments:2 string Safari' -c 'Add :ProgramArguments:3 string /Users/Shared/viy-sign-in.html' \(agent) && chmod 644 \(agent) && \
            rm -rf /Library/LaunchDaemons/com.machscout.viyvm.guest-daemon.plist /Library/LaunchAgents/com.machscout.viyvm.guest-tools.plist /Applications/ViyGuestTools.app /usr/local/libexec/viy-guest-daemon /usr/local/libexec/ViyGuestTools.app
            """)
        try vm.stop()
        var bundle = try home.open(.vms, vm.name)
        bundle.meta.toolsVersion = nil; bundle.meta.toolsCan = nil; bundle.meta.provenTools = nil; bundle.meta.accessibility = nil
        try bundle.save()

        try vm.start()
        try vm.wait("the page after the login", 150) { $0.contains { $0.text.contains("Nothing yet") } ? true : nil }
        guard try vm.status().guest.isEmpty else { throw Failure("there are guest tools") }
        func type(_ field: String, submit: Bool = false) throws -> TypeCredentialResult {
            let began = Date(), r: TypeCredentialResult = try vm.client.call("vm.type_credential", TypeCredentialRequest(account: "site", field: field, submit: submit), timeout: 60).result.decode()
            vm.log(String(format: "%@: %@, checked %@, %.1f s", field, r.outcome.rawValue, "\(r.checked ?? true)", Date().timeIntervalSince(began)))
            return r
        }
        func focus(_ name: String) throws {
            let label = try vm.wait("label \(name)", 15) { $0.first { $0.text.hasPrefix(name) } }
            try vm.input(.click(x: label.frame.x + 12, y: label.center.y), .wait(ms: 500))
        }

        try focus("Mail")
        guard vm.code({ _ = try type("password") }) == .notSecureField else { throw Failure("a password was typed without a permission") }
        try vm.wait("nothing was typed", 5) { $0.contains { $0.text.contains("No keys yet") } ? true : nil }
        guard vm.code({ _ = try vm.exec("/usr/bin/true") }) == .guestNotConnected else { throw Failure("commands") }
        // A login may be seen, so it needs no permission.
        // Nobody but the screen tells where it went: for some seconds after a login a window of loginwindow takes the clicks, seen on 14.6.1.
        for n in 1... {
            let first = try type("login")
            guard first.outcome == .typed, first.checked == false, !first.secure else { throw Failure("login: \(first)") }
            if (try? vm.wait("the login in its field", 3) { $0.contains { $0.text.contains("Mail has \(login.count)") } ? true : nil }) == true { break }
            guard n < 3 else { throw Failure("the login did not get into its field") }
            try focus("Mail")
        }
        try save(allowed: true)
        try focus("Secret")
        let second = try type("password", submit: true)
        guard second.outcome == .typed, second.checked == false, second.submitted else { throw Failure("password: \(second)") }
        try vm.wait("the page accepts both", 8) { $0.contains { $0.text.contains("Signed in") } ? true : nil }

        let log = try Data(contentsOf: home.url.appending(path: "vms/\(vm.name)/run.log"))
        guard log.range(of: Data(password.utf8)) == nil, log.range(of: Data("the field was not checked".utf8)) != nil else { throw Failure("the log") }
        // Switched off by force: Safari asks about the form and wants to save the password, and either holds a shutdown.
        try home.stop(vm.name, force: true)
    }
}
