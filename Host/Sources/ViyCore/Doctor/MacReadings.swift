import Foundation
import Security
import ViyProtocol

/// What the checks read from this Mac and can't find in the folder with the VMs. Tests put their own answers in.
public struct MacReadings: Sendable {
    public struct Hardware: Sendable { var chip: String; var appleSilicon, canRunVMs: Bool; var macOS: String }
    public struct Volume: Sendable { var format: String; var free: Int; var id: Int32 }
    /// How this `viy` lies on the disk.
    public struct Program: Sendable {
        /// `ViyVM.app`, or nil for a `viy` in a folder of a build.
        var app: URL?
        /// `viy` as a person would type its path.
        var command: URL
        /// Files that belong to it and are not there.
        var missing: [String]
        /// macOS lets it run VMs.
        var mayRunVMs: Bool
        /// Why the signature is not valid.
        var damage: String?
    }
    public struct Build: Sendable {
        var name, command: String
        public init(name: String, command: String) { self.name = name; self.command = command }
    }
    public struct Power: Sendable, Equatable { var sleep, displaySleep: Int? }
    /// `now` is what is found over ssh, for example.
    public enum Lock: Sendable, Equatable { case off, after(seconds: Int), now }
    public struct Installed: Sendable { var app: URL; var version: String? }

    var hardware: @Sendable () throws -> Hardware
    /// Nil when the folder is not there.
    var volume: @Sendable (URL) -> Volume?
    var program: @Sendable () throws -> Program
    /// Processes of macOS that run a VM, also those of other programs.
    var machines: @Sendable () throws -> Int
    /// Builds that have stopped half-way.
    var stoppedBuilds: @Sendable () -> [Build]
    var accounts: @Sendable () throws -> [String: Set<String>]
    var power: @Sendable () throws -> Power
    var screenLock: @Sendable () throws -> Lock
    /// Seconds without a person until the screen saver starts; 0 for never.
    var screenSaver: @Sendable () -> Int
    /// What `swift --version` says; nil when there is neither Xcode nor the command line tools.
    var swift: @Sendable () throws -> String?
    /// The ViyVM.app that `ViyTest` would take.
    var installed: @Sendable () -> Installed?
    var environment: [String: String]
    var user: URL
}

extension MacReadings {
    /// This Mac. The caller brings what needs the image builder or AppKit, which this module does not have.
    public static func here(stoppedBuilds: @escaping @Sendable () -> [Build], installed app: @escaping @Sendable () -> URL?) -> MacReadings {
        MacReadings(
            hardware: {
                let v = ProcessInfo.processInfo.operatingSystemVersion
                return Hardware(chip: text("machdep.cpu.brand_string") ?? "unknown chip", appleSilicon: number("hw.optional.arm64") == 1, canRunVMs: number("kern.hv_support") == 1,
                                macOS: "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : ""))
            },
            volume: { folder in
                var disk = statfs()
                guard statfs(folder.path, &disk) == 0, let free = Home.freeSpace(folder) else { return nil }
                return Volume(format: withUnsafeBytes(of: disk.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }, free: free, id: disk.f_fsid.val.0)
            },
            program: {
                let app = Programs.contents(Programs.here)?.deletingLastPathComponent()
                let parts = [Programs.viy, Programs.text, Programs.guestTools, Programs.guestToolsDisk]
                let right = SecTaskCreateFromSelf(nil).flatMap { SecTaskCopyValueForEntitlement($0, "com.apple.security.virtualization" as CFString, nil) } as? Bool
                return Program(app: app, command: Programs.command, missing: parts.filter { !FileManager.default.fileExists(atPath: $0.path) }.map(\.lastPathComponent), mayRunVMs: right == true, damage: app.flatMap(damage))
            },
            machines: { try running("/com.apple.Virtualization.VirtualMachine") },
            stoppedBuilds: stoppedBuilds,
            accounts: { stayQuiet(); return try Credentials.store().names() },
            power: { power(try output("/usr/bin/pmset", ["-g"])) },
            screenLock: {
                if MacScreen.isLocked { return .now }
                let said = try output("/usr/sbin/sysadminctl", ["-screenLock", "status"])
                guard let lock = screenLock(said) else { throw ViyError(.internalError, "macOS does not say when the screen locks.") }
                return lock
            },
            // macOS starts it after 20 minutes when nobody has chosen anything.
            screenSaver: { CFPreferencesCopyValue("idleTime" as CFString, "com.apple.screensaver" as CFString, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? Int ?? 1200 },
            swift: {
                // Without them /usr/bin/swift opens a window that offers to install them.
                guard (try? output("/usr/bin/xcode-select", ["-p"])) != nil else { return nil }
                return try output("/usr/bin/xcrun", ["swift", "--version"])
            },
            installed: { app().map(installed) },
            environment: ProcessInfo.processInfo.environment, user: URL.homeDirectory)
    }

    static func installed(_ app: URL) -> Installed { Installed(app: app, version: NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String) }

    /// `pmset -g`: what holds now, on the battery or on the charger.
    static func power(_ said: String) -> Power {
        func minutes(_ word: String) -> Int? {
            for line in said.split(whereSeparator: \.isNewline) {
                let w = line.split(separator: " ")
                if w.count > 1, w[0] == word { return Int(w[1]) }
            }
            return nil
        }
        return Power(sleep: minutes("sleep"), displaySleep: minutes("displaysleep"))
    }

    /// `sysadminctl -screenLock status`, seen on macOS 27: "screenLock delay is immediate", "… is 300 seconds", "screenLock is off".
    static func screenLock(_ said: String) -> Lock? {
        if said.contains("screenLock is off") { return .off }
        if said.contains("delay is immediate") { return .after(seconds: 0) }
        return said.firstMatch(of: /delay is (\d+)/).flatMap { Int($0.1) }.map { .after(seconds: $0) }
    }

    /// What a program of macOS prints, on both outputs. It is ended when it takes too long.
    package static func output(_ program: String, _ arguments: [String], limit: Double = 8) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: program); p.arguments = arguments; p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = out
        try p.run()
        let name = arguments.first == "swift" ? "swift" : (program as NSString).lastPathComponent
        let pid = p.processIdentifier, late = DispatchWorkItem { kill(pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: late)
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit(); late.cancel()
        if p.terminationReason == .uncaughtSignal { throw ViyError(.timeout, "\(name) gave no answer.") }
        guard p.terminationStatus == 0 else { throw ViyError(.internalError, "\(name) ended with \(p.terminationStatus): \(said.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")") }
        return said
    }

    private static func number(_ name: String) -> Int { var n: Int32 = 0, size = 4; return sysctlbyname(name, &n, &size, nil, 0) == 0 ? Int(n) : 0 }
    private static func text(_ name: String) -> String? {
        var b = [UInt8](repeating: 0, count: 128), size = b.count
        return sysctlbyname(name, &b, &size, nil, 0) == 0 ? String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) : nil
    }

    private static func running(_ end: String) throws -> Int {
        var pids = [pid_t](repeating: 0, count: 16384)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard n > 0 else { throw ViyError(.internalError, "macOS does not list its processes.") }
        return pids.prefix(Int(n)).count { pid in
            var path = [UInt8](repeating: 0, count: 4096)
            let size = proc_pidpath(pid, &path, UInt32(path.count))
            return size > 0 && String(decoding: path.prefix(Int(size)), as: UTF8.self).hasSuffix(end)
        }
    }

    /// Why the signature of the application is not valid any more, with everything inside.
    private static func damage(_ app: URL) -> String? {
        var code: SecStaticCode?
        var status = SecStaticCodeCreateWithPath(app as CFURL, [], &code)
        if status == errSecSuccess, let code { status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSCheckAllArchitectures), nil) }
        return status == errSecSuccess ? nil : SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
    }

    /// From here on the Keychain refuses instead of opening a window for the person, for example when it is locked. This call is marked as old,
    /// and there is no new one for the login Keychain; `dlsym` keeps the build without a warning.
    private static func stayQuiet() {
        typealias Allow = @convention(c) (UInt8) -> OSStatus
        guard let call = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainSetUserInteractionAllowed") else { return }
        _ = unsafeBitCast(call, to: Allow.self)(0)
    }
}
