import Foundation
import ViyCore
import ViyImageBuilder
import ViyProtocol

/// Updates of macOS in a copy of an image: viy-e2e updates <image with Accessibility> [stage]
///
/// Each stage can be run alone; without one they come one after the other in one VM.
/// - `beta`: switch to the beta and see that one is offered, of this macOS or else of the newest.
/// - `release`: switch to it and back, and see that no beta is offered any more.
/// - `install`: install what is offered, and see the new version with working guest tools and Accessibility. Takes up to some hours.
///
/// VIY_MACOS=27 takes the beta of that macOS instead of that of the VM. VIY_CHANNEL=release lets `install` take a release. What macOS really shows goes
/// into a folder of its own, whose place is printed: lists of `softwareupdate`, the panel in System Settings, and pictures of the screen.
func updateChecks(_ home: Home, _ image: String) throws {
    let words = CommandLine.arguments, environment = ProcessInfo.processInfo.environment
    let stages = ["beta", "release", "install"], only = words.count > 3 ? words[3] : nil
    guard only.map(stages.contains) != false else { throw Failure("stages: \(stages.joined(separator: ", "))") }
    let user = try testAccount(home), files = FileManager.default, folder = files.temporaryDirectory.appending(path: "viy-updates-\(getpid())")
    try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // The account goes to a file of the check, never to the user's Keychain.
    let store = folder.appending(path: "accounts.json"), account = JSONValue.object(["macos:\(image)": .object(["login": .string(user.user), "password": .string(user.password.reveal())])])
    guard files.createFile(atPath: store.path, contents: try JSONEncoder().encode(account), attributes: [.posixPermissions: 0o600]) else { throw Failure("can't write the test account") }
    defer { try? files.removeItem(at: store) }
    setenv("VIY_TEST_CREDENTIALS", store.path, 1)

    let vm = try LiveVM(home: home, image: image, name: LiveVM.name("updates", image)), check = UpdateCheck(vm: vm, folder: folder, macos: environment["VIY_MACOS"].flatMap { Int($0) })
    print("What macOS shows is kept in \(folder.path)")
    do {
        try vm.start(waitForGuest: true); try vm.waitDesktop()
        if only != "install" || environment["VIY_CHANNEL"] != "release" { try check.beta() }
        if only != "beta", only != "install" { try check.release() }
        if only == nil || only == "install" {
            if only == nil, environment["VIY_CHANNEL"] != "release" { try check.beta() }
            try check.install()
        }
        if environment["VIY_KEEP"] == "1" { return }
        try vm.stop()
    } catch {
        check.keep("at the failure")
        if environment["VIY_KEEP"] != "1" { try? vm.remove() }
        throw error
    }
    try vm.remove()
}

private struct UpdateCheck {
    let vm: LiveVM, folder: URL, macos: Int?

    private func channel(_ r: UpdateChannelRequest) throws -> UpdateStatus {
        let s: UpdateStatus = try vm.client.call("vm.update_channel", r, timeout: UpdateChannelRequest.patience).result.decode()
        vm.log(s.lines.joined(separator: "\n    "))
        // As macOS writes it: the samples of the unit tests for lists with betas are assumed until one is here.
        let raw: Ran = try vm.client.call("vm.exec_root", ExecRequest(command: ["/usr/sbin/softwareupdate", "--list"], timeout: 300, root: true), timeout: 320).result.decode()
        write("list \(r.channel.rawValue).txt", "\(s.now.words)\n--- output\n\(raw.output)\n--- errors\n\(raw.errors)")
        return s
    }
    func beta() throws {
        func offered(_ macos: Int?) throws -> UpdateStatus? {
            let s = try channel(.init(channel: .beta, macos: macos))
            guard s.channel.kind == .beta, macos == nil || s.channel.macos == macos else { throw Failure("the channel is \(s.channel.words)") }
            guard let offers = s.offers else { throw Failure("offers are unknown: \(s.unknown ?? "?")") }
            return offers.contains(where: \.beta) ? s : nil
        }
        if try offered(macos) != nil { return }
        // For an older macOS Apple has one only now and then. That of the newest macOS shows as well that the way works.
        let newest = BetaChannel.all.last!.macos
        guard macos == nil, try offered(newest) != nil else { throw Failure("no beta is offered; does Apple have one now?") }
        vm.log("NOTE: Apple has no beta of this macOS now, only of macOS \(newest)")
    }
    func release() throws {
        let s = try channel(.init(channel: .release))
        guard s.channel.kind == .release, let offers = s.offers else { throw Failure("channel \(s.channel.words), offers \(s.unknown ?? "?")") }
        guard !offers.contains(where: \.beta) else { throw Failure("a beta is still offered: \(offers.map(\.words))") }
    }

    func install() throws {
        var p: UpdateProgress = try vm.client.call("vm.update_install", UpdateInstallRequest(macos: macos, acceptLicense: true), timeout: UpdateInstallRequest.patience).result.decode()
        let from = p.from
        do { _ = try vm.client.call("vm.input", ["actions": [InputAction.key("escape")]]); throw Failure("input was not refused during the update") } catch let e as ViyError where e.code == .updateRunning { vm.log("input is refused meanwhile") }
        var phase: UpdateProgress.Phase?, tenth = -1, phases: [UpdateProgress.Phase] = []
        while !p.phase.ended {
            if p.phase != phase || (p.percent ?? 0) / 10 != tenth { if p.phase != phase { phases.append(p.phase) }; phase = p.phase; tenth = (p.percent ?? 0) / 10; vm.log(p.line); keep("\(phases.count) \(p.phase.rawValue) \(p.percent ?? 0)") }
            p = try vm.client.call("vm.update_progress", UpdateProgressRequest(since: p.change, seconds: 60), timeout: 90).result.decode()
        }
        vm.log(p.lines.joined(separator: "\n    ")); keep("\(phases.count + 1) \(p.phase.rawValue)")
        if let e = p.error { throw e }
        guard phases.contains(.restarting) else { throw Failure("no restart was seen: \(phases.map(\.rawValue))") }
        guard let to = p.to, to.version.compare(from.version, options: .numeric) != .orderedAscending, to != from, to.build == p.offer.build || p.offer.build == nil else { throw Failure("it has \(p.to?.words ?? "?"), offered was \(p.offer.words)") }
        guard p.accessibility == true else { throw Failure("Accessibility is \(p.accessibility.map { "\($0)" } ?? "unknown") after the update") }
        // It was said once 13 seconds before the window of the login was gone, which takes the clicks.
        let status: VMStatus = try vm.client.call("vm.state").result.decode()
        guard status.state == .guestReady, status.windows?.contains(where: { $0.app.bundleID == "com.apple.loginwindow" }) != true else { throw Failure("installed, but the login still goes on: \(status.state.rawValue)") }

        // Not what the runner says about itself, but what the new system does.
        let version = try vm.exec("/usr/bin/sw_vers", "-buildVersion")
        guard version.output.trimmingCharacters(in: .whitespacesAndNewlines) == to.build else { throw Failure("sw_vers says \(version.output)") }
        let who = try (vm.client.call("vm.exec_root", ExecRequest(command: ["/usr/bin/whoami"], root: true)).result.decode() as Ran).output
        guard who.hasPrefix("root") else { throw Failure("a command as root ran as \(who)") }
        _ = try vm.exec("/usr/bin/open", "-a", "TextEdit")
        _ = try vm.until("elements of the menu bar of TextEdit", 60) { () -> Bool? in
            let all: ElementList? = try? vm.client.call("vm.elements", ElementsRequest(app: "com.apple.TextEdit", seconds: 5), timeout: 30).result.decode()
            return all?.all.isEmpty == false ? true : nil
        }
        let events: EventsPage = try vm.events(since: nil, [.macosUpdate])
        vm.log("last event: \(events.events.last?.event.details ?? "none")")
    }

    private func write(_ name: String, _ text: String) { try? text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8) }
    /// The panel with its names and identifiers, what may ask for the password, and the screen. Missing is what could not be had.
    func keep(_ name: String) {
        guard vm.client != nil else { return }
        if let data = try? vm.client.call("vm.screenshot", ScreenshotRequest()).data { try? data.write(to: folder.appending(path: name + ".png")) }
        let lines = ["com.apple.systempreferences", "com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent"].flatMap { app -> [String] in
            let list: ElementList? = try? vm.client.call("vm.elements", ElementsRequest(app: app, limit: 5000, seconds: 5), timeout: 30).result.decode()
            return ["== \(app)"] + (list?.all ?? []).map { e in String(repeating: " ", count: e.depth) + "\(e.role) name=\(e.name ?? "-") id=\(e.identifier ?? "-") value=\(e.value.map { "\($0)" } ?? "-") \(e.states)" }
        }
        write(name + ".txt", lines.joined(separator: "\n"))
    }
}
