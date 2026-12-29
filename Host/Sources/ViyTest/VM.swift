import Foundation
import Synchronization
import Testing
import ViyCore
import ViyProtocol

/// The machine of a test. Its application and dialogs are in it; the test itself runs on this Mac.
public final class VM: Sendable {
    @TaskLocal static var running: VM?

    /// The machine that `.vm(…)` gave to this test.
    public static var current: VM {
        guard let running else { preconditionFailure("VM.current is there only inside a test or suite with .vm(…).") }
        return running
    }

    public let name, image: String
    public let os: OSVersion
    let runner: any Runner
    let hasNetwork: Bool
    /// Seconds between two looks.
    let interval: Double
    /// While an application does not answer it is busy, for example with a slow disk, and nothing can be known of it: up to so many seconds of that are not counted.
    let grace: Double

    /// Where the logs stood before the last action: what it caused counts even when it came before the expectation.
    private struct Marks { var events, network: String? }
    private let marks = Mutex(Marks())
    let conditionMemory = Mutex(ConditionMemory())

    /// Programs that ran when the desktop was ready; what comes later was opened by tests.
    var first: Set<Int32> { programs.withLock { $0 } }
    private let programs = Mutex<Set<Int32>>([])
    func rememberPrograms() async throws { let now = Set(try await Machine.programs(self).map(\.pid)); programs.withLock { $0 = now } }

    init(name: String, image: String, os: OSVersion, runner: any Runner, hasNetwork: Bool = false, interval: Double = 0.1, grace: Double = 30) {
        self.name = name; self.image = image; self.os = os; self.runner = runner; self.hasNetwork = hasNetwork; self.interval = interval; self.grace = grace
    }

    // MARK: Applications

    /// By bundle identifier, for example `com.example.MyApp`.
    public func app(id: String) -> App { App(vm: self, called: id) }
    /// By name, as in the menu bar.
    public func app(_ name: String) -> App { App(vm: self, called: name) }

    /// Opens an application, by name, bundle identifier or path in the VM, and waits until it is in front and answers.
    /// One that lives in the menu bar may never come to the front: for it running is enough.
    @discardableResult
    public func launch(_ app: String, arguments: [String] = [], environment: [String: String] = [:], within: Double = 60, sourceLocation: SourceLocation = #_sourceLocation) async throws -> App {
        try await located(sourceLocation) {
            // Fresh: without the windows of the last time.
            var options = ["-F"]
            for (k, v) in environment.sorted(by: { $0.key < $1.key }) { options += ["--env", "\(k)=\(v)"] }
            // A dot may be in a name too, as in zoom.us.
            let ways = app.contains("/") ? [[app]] : app.contains(".") ? [["-b", app], ["-a", app]] : [["-a", app]]
            await self.mark()
            var ran: ExecResult!, wrong = ""
            // After its start macOS makes its list of applications anew, and for a moment some are not in it.
            tries: for n in 0..<3 {
                if n > 0 { try await self.register("/Applications"); try await Task.sleep(for: .seconds(n)) }
                wrong = ""
                for way in ways {
                    ran = try await self.exec(ExecRequest(command: ["/usr/bin/open"] + options + way + (arguments.isEmpty ? [] : ["--args"] + arguments), timeout: 60))
                    if ran.status == 0 { break tries }
                    wrong += (wrong.isEmpty ? "" : " / ") + ran.errors.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if app.contains("/") { break }
            }
            guard ran.status == 0 else { throw VMTestError(message: "\(app) did not open: \(wrong)") }
            let word = app.contains("/") ? URL(filePath: app).deletingPathExtension().lastPathComponent : app
            // A path means this application and not one with a longer name, such as its helper.
            let bundle = app.contains("/") ? try await self.bundleID(app) : nil
            func isIt(_ a: AppInfo) -> Bool { if let bundle { a.bundleID == bundle } else { a.isCalled(word) } }
            // Its file may be called other than itself, so what came to the front counts too.
            var clock = ContinuousClock.now, asked: Set<Int32> = []
            guard let found = try await self.poll(within, { () -> AppInfo? in
                let s = try await self.state()
                // Asked once, for the answer does not change.
                if s.activeApp.map(isIt) != true, let there = s.apps?.first(where: isIt), asked.insert(there.pid).inserted, try await self.isInMenuBar(there) { return there }
                // Right after the login the desktop may take the front back from an application that has just started.
                if ContinuousClock.now - clock > .seconds(5), s.activeApp.map(isIt) != true, let there = s.apps?.first(where: isIt), let id = there.bundleID {
                    clock = .now
                    _ = try await self.exec(ExecRequest(command: ["/usr/bin/open", "-b", id]))
                }
                guard let a = s.activeApp, s.apps?.contains(where: { $0.pid == a.pid }) == true else { return nil }
                return isIt(a) || (bundle == nil && app.contains("/") && a.name.hasPrefix(word)) ? a : nil
            }) else {
                let front = try? await self.state().activeApp?.name
                throw VMTestError(message: "\(app) was opened, but did not come to the front in \(seconds(within)). In front: \(front ?? "nothing").")
            }
            // Its first start on a machine may keep it busy with the disk for long. An image without Accessibility can't tell.
            _ = try await self.poll(within) { () -> Bool? in
                do { return try await self.elements(ElementsRequest(app: "\(found.bundleID ?? found.name)", limit: 50, seconds: 5)).unresponsive.isEmpty ? true : nil } catch let e as ViyError where e.code != .timeout { return true }
            }
            return App(vm: self, called: found.bundleID ?? found.name)
        }
    }

    /// Whether an application has no Dock icon, by what macOS calls its type.
    private func isInMenuBar(_ app: AppInfo) async throws -> Bool {
        let r = try await exec(ExecRequest(command: ["/usr/bin/lsappinfo", "info", "-only", "ApplicationType", "\(app.pid)"]))
        return r.status == 0 && r.output.contains("UIElement")
    }

    /// Of the application at a path in the VM; nil when it does not say.
    private func bundleID(_ path: String) async throws -> String? {
        let r = try await exec(ExecRequest(command: ["/usr/bin/plutil", "-extract", "CFBundleIdentifier", "raw", "-o", "-", path + "/Contents/Info.plist"]))
        let id = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.status == 0 && !id.isEmpty ? id : nil
    }

    // MARK: Mouse and keyboard

    /// Presses keys one after another: `"cmd+s"`, `"return"`.
    public func keys(_ combos: String..., sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.input(combos.map { .key($0) }) }
    }

    /// Types where the focus is. Only what the keyboard layout that is active in the VM has; for the rest there are `paste` and `set` of an element.
    /// macOS may correct it: see `VMCondition.textCorrections`.
    public func type(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.input([.type(text)]) }
    }

    /// A click at a place of the screen, for what Accessibility does not show.
    public func click(x: Double, y: Double, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.input([.click(x: x, y: y)]) }
    }

    /// Gives the open or save panel on the screen a file by its whole path in the VM, which may start with `~/`, and confirms. In a save panel the file gets this name in this folder.
    /// Waits for the panel, and until it has closed.
    public func chooseFile(_ path: String, within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.input([.chooseFile(path: path, ms: Int(within * 1000))]) }
    }

    public enum CredentialField: Sendable { case username, email, password, named(String)
        var word: String { switch self { case .username: "username"; case .email: "email"; case .password: "password"; case .named(let n): n } }
    }

    /// Types a value of the Keychain where the focus is, without telling it to the test. `macos` is the user of the VM.
    public func typeCredential(_ account: String, _ field: CredentialField, submit: Bool = false, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.typeCredential(account, field, ref: nil, submit: submit) }
    }

    func typeCredential(_ account: String, _ field: CredentialField, ref: String?, submit: Bool) async throws {
        await mark()
        let r: TypeCredentialResult = try await runner.call("vm.type_credential", TypeCredentialRequest(account: account, field: field.word, ref: ref, submit: submit), timeout: 120).decode()
        guard r.outcome == .typed else { throw VMTestError(message: "Typing \(field.word) of \"\(account)\" was interrupted: the focus went elsewhere.") }
    }

    func input(_ actions: [InputAction]) async throws {
        await mark()
        _ = try await runner.call("vm.input", ["actions": actions], timeout: 120)
    }

    // MARK: Files and commands

    /// Runs a line of the shell as the user of the VM, or as root. A code other than 0 is no error here: look at `status`.
    @discardableResult
    public func run(_ line: String, asRoot: Bool = false, timeout: Double = 30, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Ran {
        try await located(sourceLocation) { await self.mark(); return try await self.exec(ExecRequest(shell: line, timeout: timeout, root: asRoot ? true : nil)).ran }
    }
    /// Runs a program with its arguments as they are, without the shell.
    @discardableResult
    public func run(program: String, _ arguments: [String], asRoot: Bool = false, timeout: Double = 30, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Ran {
        try await located(sourceLocation) { await self.mark(); return try await self.exec(ExecRequest(command: [program] + arguments, timeout: timeout, root: asRoot ? true : nil)).ran }
    }

    func exec(_ r: ExecRequest) async throws -> ExecResult { try await runner.call(r.method, r, timeout: (r.timeout ?? 30) + 20).decode() }

    /// Copies a file or a folder of this Mac into the VM.
    public func copy(_ file: URL, to path: String, replace: Bool = false, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.copy(.toVM, file, path, replace) }
    }
    /// Copies a file or a folder of the VM to this Mac.
    public func copy(from path: String, to file: URL, replace: Bool = false, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.copy(.fromVM, file, path, replace) }
    }
    private func copy(_ way: CopyRequest.Direction, _ file: URL, _ path: String, _ replace: Bool) async throws {
        _ = try await runner.call("vm.copy", CopyRequest(direction: way, hostPath: file.path, vmPath: path, replace: replace), timeout: 600)
    }

    /// Puts an application into /Applications, in place of an older one.
    @discardableResult
    public func install(_ app: URL, sourceLocation: SourceLocation = #_sourceLocation) async throws -> App {
        try await located(sourceLocation) {
            guard app.pathExtension == "app", let bundle = Bundle(url: app), let id = bundle.bundleIdentifier else {
                throw VMTestError(message: "\(app.path) is not an application. For a .zip, .dmg or .pkg give install an AppVersion of it; a test goes through the windows of an installer by itself.")
            }
            let path = "/Applications/\(app.lastPathComponent)"
            // What an installer has put there belongs to root, and a user can't even move that aside: Finder asks for a password then.
            _ = try await self.asRoot(["/bin/sh", "-c", "u=$(stat -f %u /dev/console); [ ! -e \"$0\" ] || [ \"$(stat -f %u \"$0\")\" = $u ] || chown -R $u \"$0\"", path])
            try await self.copy(.toVM, app, path, true)
            try await self.register(path)
            return App(vm: self, called: id)
        }
    }

    /// Tells macOS that there are applications, so that they are found by their identifier.
    func register(_ path: String) async throws {
        let r = try await exec(ExecRequest(command: ["/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", "-f", "-R", path]))
        guard r.status == 0 else { throw VMTestError(message: "macOS in the VM did not accept \(path): \(r.errors.prefix(300))") }
    }

    // MARK: Inside

    /// With every window, covered ones too, front to back.
    func state() async throws -> VMStatus { try await runner.call("vm.state", ["all": true], timeout: 15).decode() }

    func elements(_ r: ElementsRequest) async throws -> ElementList { try await runner.call("vm.elements", r, timeout: 60).decode() }

    /// Remembers where the logs stand; called before everything that changes something in the VM.
    func mark() async {
        let events: EventsPage? = try? await runner.call("vm.events", EventsRequest(limit: 1)).decode()
        let net: NetworkLogPage? = hasNetwork ? try? await runner.call("vm.net_log", NetworkLogRequest(limit: 1)).decode() : nil
        marks.withLock { if let events { $0.events = events.cursor }; if let net { $0.network = net.cursor } }
    }
    var since: (events: String?, network: String?) { marks.withLock { ($0.events, $0.network) } }

    /// Looks until there is an answer or the time is out. What fails only for a moment is asked again.
    func poll<T: Sendable>(_ within: Double, unsure: () -> Bool = { false }, _ look: () async throws -> T?) async throws -> T? {
        let clock = ContinuousClock()
        var end = clock.now + .seconds(within), left = Duration.seconds(grace), last: (any Error)?, silent = false
        repeat {
            let began = clock.now
            do { if let t = try await look() { return t }; last = nil; silent = false } catch {
                let code = (error as? ViyError ?? (error as? VMTestError)?.cause)?.code
                guard let code, [.staleRef, .timeout, .guestNotConnected, .windowNotFound].contains(code) else { throw error }
                last = error; silent = code == .timeout
            }
            try await Task.sleep(for: .seconds(interval))
            // An answer takes about 50 ms; one that took seconds has used up the time just as silence does.
            let took = clock.now - began, d = min(left, silent || unsure() ? took : max(.zero, took - .milliseconds(200)))
            end += d; left -= d
        } while clock.now < end
        if let last { throw last }
        return nil
    }
}

extension ExecResult { var ran: Ran { Ran(status: status, output: output, errors: errors, timedOut: timedOut, asked: asked, hint: hint) } }

/// `10 s`, `0.5 s`.
func seconds(_ s: Double) -> String { (s == s.rounded() ? "\(Int(s))" : "\(s)") + " s" }

/// Gives an error the line of the test, whatever depth it comes from.
func located<T>(_ place: SourceLocation, _ body: () async throws -> T) async throws -> T {
    do { return try await body() } catch var e as VMTestError {
        if e.sourceLocation == nil { e.sourceLocation = place }
        throw e
    } catch let e as ViyError { throw VMTestError(message: e.told, cause: e.code == .testStep ? nil : e, sourceLocation: place) }
}

extension ViyError {
    var told: String {
        switch code {
        case .testStep: message
        case .personInControl: "A person controls the VM in its window, so the test was stopped."
        case .toolsOutdated: "The guest tools in the image are too old and don't know the identifiers of elements. Update them: viy tools update."
        case .accessibilityNotGranted: "This image has no Accessibility permission, so its elements can't be seen. Use an image that has it, for example …-ax."
        case .networkControlOff: "The VM was started without network control. Add network: true to .vm(…)."
        case .unmappedCharacter: "\(message) type enters only what the keyboard layout has; for the rest there are paste and set."
        default: description
        }
    }
}
