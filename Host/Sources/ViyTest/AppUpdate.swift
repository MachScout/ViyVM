import Foundation
import Testing
import ViyCore
import ViyProtocol

/// How the new version comes in place of the old one.
public struct UpdateWay: Sendable {
    enum Kind: Sendable { case replacing(whileRunning: Bool), installer, sparkle(SparkleUpdate) }
    let kind: Kind

    /// The old one is quit, and the new one put in its place, as a person does with a disk image.
    public static let replacing = UpdateWay(kind: .replacing(whileRunning: false))
    /// With `true` the old one goes on running from files that are gone. Finder refuses that; updaters and scripts do it.
    public static func replacing(whileRunning: Bool) -> UpdateWay { .init(kind: .replacing(whileRunning: whileRunning)) }
    /// The package is installed by root, with nobody asked. What it does with a running application is up to the package.
    public static let installer = UpdateWay(kind: .installer)
    /// The old version updates itself with Sparkle, from a feed that offers the new one. `signature` is `sparkle:edSignature` of the archive,
    /// as `sign_update` prints it. `steps` do what a person does: choose the menu item, and press the buttons until the application restarts.
    /// The application is started with the address of the feed, and with `arguments`.
    public static func sparkle(signature: String, arguments: [String] = [], _ steps: @escaping @Sendable (App) async throws -> Void) -> UpdateWay {
        .init(kind: .sparkle(SparkleUpdate(signature: signature, arguments: arguments, steps: steps)))
    }
}

extension VM {
    /// Installs this version, from whatever file it is in; a package with the installer of macOS, as root.
    @discardableResult
    public func install(_ version: AppVersion, sourceLocation: SourceLocation = #_sourceLocation) async throws -> App {
        try await located(sourceLocation) {
            try await self.put(version)
            try await self.confirm(version, at: version.path)
            return App(vm: self, called: version.id)
        }
    }

    /// Updates the application from the version that is installed to another one, and tells what became of it.
    /// - `way`: without it a package is installed, and anything else is put in place of the old one.
    /// - `keeping`: files and folders in the VM, such as `~/notes.txt`, that have to be as they are now also after the update.
    /// The new version is not started, except by Sparkle.
    @discardableResult
    public func update(_ old: AppVersion, to new: AppVersion, by way: UpdateWay? = nil, keeping: [String] = [], within: Double = 120, sourceLocation: SourceLocation = #_sourceLocation) async throws -> AppUpdate {
        try await located(sourceLocation) {
            let way = way?.kind ?? (new.installer == nil ? .replacing(whileRunning: false) : .installer)
            // What can be known without the VM is told before anything is changed in it.
            switch way {
            case .installer: if new.installer == nil { throw VMTestError(message: "\(new.file.path) has no installer package. Update by .replacing, or give the .pkg.") }
            case .replacing: if new.installer != nil { throw VMTestError(message: "\(new.file.path) is an installer package: update by .installer.") }
            case .sparkle(let s): try await blocking { try SparkleFeed.check(old, new, signature: s.signature) }
            }
            try await self.confirm(old, at: old.path, " Install it first: vm.install(old).")
            if case .replacing(whileRunning: true) = way {} else if case .installer = way {} else { try await self.quit(old) }
            // macOS 27 lets nobody into the sandbox of an application, and not every test asks for its data. Whoever does is told then.
            let data: Result<AppData, any Error>
            do { data = .success(try await AppData.read(self, old, keeping: keeping)) } catch where keeping.isEmpty { data = .failure(error) }

            var before = try await self.look([old.path]), path = new.path
            switch way {
            case .replacing, .installer: try await self.put(new)
            case .sparkle(let s):
                path = old.path
                before = try await s.perform(self, old, new, within)
            }
            let there = try await self.confirm(new, at: path)
            return AppUpdate(app: App(vm: self, called: new.id), old: old, new: new, path: path, version: there.version, build: there.build, permissionsLost: new.permissionsLost(since: old), before: before, data: data, keeping: keeping)
        }
    }

    /// The same with the file of the new version.
    @discardableResult
    public func update(_ old: AppVersion, to new: URL, by way: UpdateWay? = nil, keeping: [String] = [], within: Double = 120, sourceLocation: SourceLocation = #_sourceLocation) async throws -> AppUpdate {
        let new = try await located(sourceLocation) { try await blocking { try AppVersion(new) } }
        return try await update(old, to: new, by: way, keeping: keeping, within: within, sourceLocation: sourceLocation)
    }

    // MARK: Pieces

    private func put(_ v: AppVersion) async throws {
        guard let package = v.installer else { try await install(v.app); return }
        let there = "/private/tmp/viy-\(UUID().uuidString.prefix(8)).pkg"
        try await copy(package, to: there)
        // Older packages may have a certificate that has ended since.
        let r = try await asRoot(["/usr/sbin/installer", "-allowUntrusted", "-pkg", there, "-target", "/"], timeout: 600)
        _ = try await asRoot(["/bin/rm", "-rf", there])
        guard r.status == 0 else {
            let said = (r.output + r.errors).split(separator: "\n").suffix(5).joined(separator: "\n")
            throw VMTestError(message: "\(package.lastPathComponent) was not installed: " + (r.timedOut ? "it did not end in 10 minutes." : "installer ended with \(r.status).") + (said.isEmpty ? "" : "\n\(said)"))
        }
        try await register("/Applications")
    }

    /// That exactly this version is at the path. Two builds may have the same version, so the signature is compared too.
    @discardableResult
    private func confirm(_ v: AppVersion, at path: String, _ advice: String = "") async throws -> SystemLook.Installed {
        guard let there = try await look([path]).apps.first else {
            throw VMTestError(message: "There is no \(path) in the VM." + (advice.isEmpty && v.installer != nil ? " An installer may leave out an application that is there already in another place." : advice))
        }
        if let wrong = there.differs(from: v) { throw VMTestError(message: "\(path) is \(wrong), and not \(v) of \(v.file.lastPathComponent)." + (advice.isEmpty && v.installer != nil ? " The installer reported success; packages leave out what is older than the installed application." : advice)) }
        return there
    }

    func asRoot(_ command: [String], timeout: Double = 60) async throws -> ExecResult {
        try await exec(ExecRequest(command: command, timeout: timeout, root: true))
    }

    func look(_ paths: [String]) async throws -> SystemLook {
        let r = try await asRoot(SystemLook.command + paths)
        guard r.status == 0, !r.truncated else { throw VMTestError(message: "What is installed in the VM could not be read: \(r.timedOut ? "no answer in a minute" : String(r.errors.prefix(300)))") }
        return SystemLook(r.output)
    }

    /// As a person does it, so that the application can save what it wants to.
    func quit(_ v: AppVersion) async throws {
        let program = v.path + "/Contents/MacOS/"
        func runs() async throws -> Bool { try await exec(ExecRequest(command: ["/bin/ps", "-axo", "comm="])).output.split(separator: "\n").contains { $0.hasPrefix(program) } }
        guard try await runs() else { return }
        if try await state().activeApp?.isCalled(v.id) == true { try await input([.key("cmd+q")]) } else {
            // One of the menu bar is seldom in front. macOS asks nobody whether this is allowed: seen with LuLu on 15.6.1.
            _ = try await exec(ExecRequest(command: ["/usr/bin/osascript", "-l", "JavaScript", "-e", """
            ObjC.import("AppKit");
            function run(a) { const l = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(a[0]); for (let i = 0; i < l.count; i++) l.objectAtIndex(i).terminate; }
            """, v.id]))
        }
        guard try await poll(20, { try await runs() ? nil : true }) == true else {
            throw VMTestError(message: "\(v) did not quit in 20 s. Maybe it asks something: whether to quit at all, or about a document that is not saved. Quit it in the test before the update, end it with kill(), or update it while it runs: .replacing(whileRunning: true).")
        }
    }
}

/// An update that was made: what is there now, and what can be asked about it later, when the new version has run.
public struct AppUpdate: Sendable, CustomStringConvertible, CustomTestStringConvertible {
    public let app: App
    public let old, new: AppVersion
    /// Where the new version is in the VM.
    public let path: String
    /// As they are in the VM now.
    public let version, build: String
    /// Why permissions given to the old version, and what it keeps in the Keychain, are not for the new one; nil when they stay.
    /// It follows from the signatures; the permissions of the VM are not looked at.
    public let permissionsLost: String?
    public var keepsPermissions: Bool { permissionsLost == nil }
    let before: SystemLook
    /// As it was before the update, or why it could not be read.
    let data: Result<AppData, any Error>
    let keeping: [String]

    public var description: String { "\(old) → \(new)" + (permissionsLost.map { ", permissions are lost: \($0)" } ?? ", permissions stay") }
    public var testDescription: String { description }

    /// Settings that are new, changed or gone since the moment before the update, and so with the files of `keeping`; of the files in
    /// Application Support those that are new or gone. The names of settings are told, never their values.
    /// What macOS and Sparkle write there by themselves is left out. An application may write its settings some seconds after its start.
    public func changes(sourceLocation: SourceLocation = #_sourceLocation) async throws -> [DataChange] {
        try await located(sourceLocation) { try await self.data.get().changes(until: AppData.read(self.app.vm, self.new, keeping: self.keeping, again: self.old)) }
    }

    /// Ends the test when a setting or a file is gone, or a setting or a file of `keeping` has changed. New ones are no loss.
    /// `except`: names of settings and paths of files that may; `*` stands for anything.
    public func expectDataKept(except: [String] = [], sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let lost = try await changes(sourceLocation: sourceLocation).filter { c in c.kind != .added && !except.contains { fnmatch($0, c.name, 0) == 0 } }
        guard lost.isEmpty else { throw VMTestError(message: "\(old) → \(new) did not keep everything:\n" + lost.prefix(30).map { "- \($0)" }.joined(separator: "\n") + (lost.count > 30 ? "\nand \(lost.count - 30) more" : ""), sourceLocation: sourceLocation) }
    }

    /// What is still of the old version: its processes, helpers in /Library/PrivilegedHelperTools, active system extensions, launch
    /// daemons and agents whose program is gone, and the application itself when the new one has another name.
    public func oldParts(sourceLocation: SourceLocation = #_sourceLocation) async throws -> [String] {
        try await located(sourceLocation) { try await self.oldParts() }
    }
    private func oldParts() async throws -> [String] {
        let new = new, old = old, before = before, path = path, now = try await app.vm.look(Array(Set([old.path, path])))
        return try await blocking { now.old(old, new, at: path, before: before) }
    }

    /// Waits until nothing of the old version is left: helpers and extensions change only after the new one has started.
    public func expectNothingOld(within: Double = 30, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            let last = Flagged()
            guard try await app.vm.poll(within, { () -> Bool? in last.parts = try await oldParts(); return last.parts.isEmpty ? true : nil }) != true else { return }
            throw VMTestError(message: "\(old) → \(new) left something of the old version after \(seconds(within)):\n" + last.parts.map { "- \($0)" }.joined(separator: "\n"))
        }
    }
    private final class Flagged { var parts: [String] = [] }
}

public typealias DataChange = ViyCore.DataChange

extension AppData {
    /// `again` is the old version when the state after the update is read: a folder may still have its old name.
    static func read(_ vm: VM, _ v: AppVersion, keeping: [String], again old: AppVersion? = nil) async throws -> AppData {
        let r = try await run(vm, settingsCommand(v), timeout: 30), all = r.status == 0 && !r.truncated ? settings(r.output) : nil
        // macOS 13 to 15 may say so instead of giving an empty list.
        guard all != nil || r.errors.contains("does not exist") else {
            throw VMTestError(message: "The settings of \(v.id) could not be read: \(r.timedOut ? "no answer in 30 s" : r.truncated ? "they are longer than 1 MB" : String(r.errors.prefix(300)))")
        }
        var data = AppData(settings: all ?? [:])
        data.add(names: try await list(vm, namesCommand([v, old].compactMap { $0 })))
        guard !keeping.isEmpty else { return data }
        let missing = data.add(contents: try await list(vm, contentsCommand(keeping)), of: keeping)
        if old == nil, !missing.isEmpty { throw VMTestError(message: "keeping: there is no \(missing.joined(separator: ", ")) in the VM before the update.") }
        return data
    }

    private static func list(_ vm: VM, _ command: [String]) async throws -> String {
        let paths = command.dropFirst(5).joined(separator: ", "), r = try await run(vm, command, timeout: 60)
        if r.timedOut { throw VMTestError(message: "The files \(paths) could not be read in 60 s.") }
        guard r.status == 0, r.errors.isEmpty, !r.truncated else { throw VMTestError(message: "The files \(paths) could not be read: \(r.truncated ? "there are too many" : String(r.errors.prefix(300)))") }
        return r.output
    }

    /// macOS asks on the screen whether the guest tools may read what is in Desktop, Documents and Downloads, and since macOS 14 what belongs to
    /// an application in a sandbox; until then the command waits. That is about ViyVM and not about the application under test, so the answer
    /// is given here, and the command once more.
    private static func run(_ vm: VM, _ command: [String], timeout: Double) async throws -> ExecResult {
        // Up to guest tools of 0.1.0 a question is told only when this is over. Newer ones tell it sooner, but need up to 11 s to be sure of it.
        var limit = min(15, timeout)
        for _ in 0..<5 {
            let r = try await vm.exec(ExecRequest(command: command, timeout: limit))
            guard r.timedOut else { return r }
            // Without a question the command only takes long, and nothing on the screen is about it.
            guard let asked = r.asked else {
                guard limit < timeout else { return r }
                limit = timeout
                continue
            }
            // Up to guest tools of 0.1.0 macOS names the daemon, later the application around it.
            let dialog = vm.app(id: "com.apple.UserNotificationCenter").place.adding(Criteria(role: .window, holds: .part(asked.contains("viy-guest-daemon") ? "viy-guest-daemon" : "ViyGuestTools"))), buttons = dialog.button()
            // With two of them it is not known which one is meant.
            guard let there = try? await dialog.all().count, there == 1, let n = try? await buttons.all().count, n > 1 else { break }
            // Its words are in the language of the VM, but in all versions the last button is the one that allows it.
            try await buttons[n - 1].click()
        }
        return try await vm.exec(ExecRequest(command: command, timeout: timeout))
    }
}

// MARK: Sparkle

/// The old version updates itself, from a `SparkleFeed`.
struct SparkleUpdate: Sendable {
    let signature: String, arguments: [String], steps: @Sendable (App) async throws -> Void

    /// Gives the look at the machine while the old version ran.
    func perform(_ vm: VM, _ old: AppVersion, _ new: AppVersion, _ within: Double) async throws -> SystemLook {
        let folder = "/private/tmp/viy-feed-\(UUID().uuidString.prefix(8))"
        let result: Result<SystemLook, any Error>
        do { result = .success(try await perform(vm, old, new, within, folder)) } catch { result = .failure(error) }
        _ = try? await vm.exec(ExecRequest(command: ["/bin/sh", "-c", "/usr/sbin/httpd -f \(folder)/httpd.conf -k stop; rm -rf \(folder)"]))
        return try result.get()
    }

    private func perform(_ vm: VM, _ old: AppVersion, _ new: AppVersion, _ within: Double, _ folder: String) async throws -> SystemLook {
        let port = try await serve(vm, new, folder)
        // As arguments they hold for this start only, and count more than what is in Info.plist; nothing of them stays in the settings.
        // Without the second one Sparkle would ask at the second start whether it may look for updates by itself.
        let app = try await vm.launch(old.path, arguments: ["-SUFeedURL", "http://localhost:\(port)/appcast.xml", "-SUEnableAutomaticChecks", "NO"] + arguments)
        let before = try await vm.look([old.path])
        try await steps(app)
        let done = try await vm.poll(within) { try await vm.look([old.path]).apps.first.map { $0.differs(from: new) == nil } == true ? true : nil }
        guard done == true else {
            let asked = try await vm.exec(ExecRequest(command: ["/bin/cat", "\(folder)/requests.txt"])).output
            throw VMTestError(message: "\(old) did not update itself to \(new) in \(seconds(within)) after the steps. " + SparkleFeed.explain(asked))
        }
        return before
    }

    private func serve(_ vm: VM, _ new: AppVersion, _ folder: String) async throws -> Int {
        let kind = new.file.pathExtension, here = FileManager.default.temporaryDirectory.appending(path: "viy-feed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: here) }
        try FileManager.default.createDirectory(at: here, withIntermediateDirectories: true)
        _ = try await vm.exec(ExecRequest(command: ["/bin/mkdir", "-p", "\(folder)/files"]))
        try await vm.copy(new.file, to: "\(folder)/files/update.\(kind)")
        let length = (try FileManager.default.attributesOfItem(atPath: new.file.resolvingSymlinksInPath().path)[.size] as? Int) ?? 0
        var said = ""
        // A port may be taken; nobody knows which are free.
        for _ in 0..<3 {
            let port = Int.random(in: 20000...48000)
            for (name, text) in [("files/appcast.xml", SparkleFeed.feed(new, "http://localhost:\(port)/update.\(kind)", length: length, signature: signature)), ("httpd.conf", SparkleFeed.server(folder, port))] {
                let file = here.appending(path: "text")
                try Data(text.utf8).write(to: file)
                try await vm.copy(file, to: "\(folder)/\(name)", replace: true)
            }
            let r = try await vm.exec(ExecRequest(command: ["/usr/sbin/httpd", "-f", "\(folder)/httpd.conf", "-k", "start"]))
            said = r.errors + r.output
            guard r.status == 0 else { continue }
            if try await vm.poll(10, { try await vm.exec(ExecRequest(command: ["/usr/bin/curl", "-sfo", "/dev/null", "http://localhost:\(port)/appcast.xml?ready"])).status == 0 ? true : nil }) == true { return port }
        }
        throw VMTestError(message: "The feed for Sparkle could not be served in the VM: \(said.isEmpty ? "the server does not answer" : String(said.prefix(300)))")
    }
}
