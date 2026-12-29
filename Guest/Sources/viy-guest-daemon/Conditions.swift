import Foundation
import ViyGuestCore
import ViyProtocol
import notify

/// Language, time, free space: what an application finds around it.
enum Conditions {
    static let desk = ConditionDesk(MacConditions())
    static let part = Part(can: [.conditions, .textCorrections], handlers: [
        "conditions.get": { try JSONValue(encoding: ConditionResult(state: desk.state(now: ($0.decode() as ConditionRequest).now))) },
        "conditions.set": { p in
            let r: ConditionRequest = try p.decode()
            return try JSONValue(encoding: desk.set(r.change ?? ConditionChange(), now: r.now))
        },
        // After a start of macOS. Only a clock that was set on purpose is touched.
        "conditions.clock": { try JSONValue(encoding: ClockAnswer(late: desk.putRight(($0.decode() as ConditionRequest).now, always: false))) },
        "conditions.restart": { _ in try restart() },
    ])

    /// macOS tells it whenever the clock was set, by anybody.
    static func watchClock() {
        var token: Int32 = 0
        notify_register_dispatch("com.apple.system.clock_set", &token, .global()) { _ in
            do { if try desk.clockWasSet() { log("macOS had put the clock back by the length of the pause; it is right again") } } catch { log("the clock was put back by the length of the pause: \(error)") }
        }
    }

    private static func restart() throws -> JSONValue {
        let login = try? UserProcess.asRoot(["/usr/bin/defaults", "read", "/Library/Preferences/com.apple.loginwindow", "autoLoginUser"], timeout: 10)
        guard login?.status == 0 || FileManager.default.fileExists(atPath: "/etc/kcpassword") else {
            throw ViyError(.badRequest, "macOS in this VM asks for a password at its start, so it was not restarted.", hint: "Restart it and log in, or switch on the automatic login there.")
        }
        // Answered first: the link goes down with the system.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            Settings.beforeTheEnd()
            let r = try? UserProcess.asRoot(["/sbin/shutdown", "-r", "now"], timeout: 20)
            log("restart: \(r.map { "\($0.status) \($0.output)" } ?? "failed")")
        }
        return .object([:])
    }

    // MARK: In the session of the user

    /// The daemon starts itself as the user with this word: alone it reads, with settings after it it changes them.
    static let word = "--conditions"

    static func child(_ words: String?) -> Never {
        var out: UserSettings
        if let words {
            do { out = UserLook.change(try JSONDecoder().decode(UserSettings.self, from: Data(words.utf8))) } catch { FileHandle.standardError.write(Data("\(error)".utf8)); exit(1) }
        } else { out = UserLook.read() }
        FileHandle.standardOutput.write((try? JSONEncoder().encode(out)) ?? Data())
        exit(0)
    }
}

/// macOS as it is.
struct MacConditions: ConditionSystem {
    private static let folder = "/private/var/db/com.machscout.viyvm.conditions", memory = folder + "/before.json"
    let space = SpaceHolder(folder: folder + "/space")

    func userSettings() throws -> UserSettings { try child([]) }
    func setUser(_ s: UserSettings) throws -> UserSettings { try child([String(decoding: JSONEncoder().encode(s), as: UTF8.self)]) }
    private func child(_ words: [String]) throws -> UserSettings {
        let r = try UserProcess.run([Files.program, Conditions.word] + words, timeout: 20)
        guard r.status == 0, let s = try? JSONDecoder().decode(UserSettings.self, from: Data(r.output.utf8)) else {
            throw ViyError(.internalError, "The settings of the user can't be read: \(r.timedOut ? "no answer in 20 s" : String(r.errors.prefix(300)))")
        }
        return s
    }

    func timeZone() -> String? { TimeZoneLink.name() }
    func setTimeZone(_ name: String) throws { try TimeZoneLink.set(name) }

    func networkTime() -> Bool? { (try? UserProcess.asRoot(["/usr/sbin/systemsetup", "-getusingnetworktime"], timeout: 15)).flatMap { NetworkTimeWords.isOn($0.output) } }
    func setNetworkTime(_ on: Bool) throws {
        let r = try UserProcess.asRoot(["/usr/sbin/systemsetup", "-setusingnetworktime", on ? "on" : "off"], timeout: 20)
        // As with the time zone, it may answer before the change is made.
        for _ in 0..<15 { if networkTime() == on { return }; usleep(200_000) }
        throw ViyError(.internalError, "Network time could not be switched \(on ? "on" : "off"): \((r.output + r.errors).trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))")
    }

    func clock() -> Double { Date().timeIntervalSince1970 }
    func setClock(_ s: Double) throws {
        var t = timeval(tv_sec: Int(s.rounded(.down)), tv_usec: Int32((s - s.rounded(.down)) * 1_000_000))
        guard settimeofday(&t, nil) == 0 else { throw ViyError(.internalError, "The clock was not set: \(String(cString: strerror(errno))).") }
    }

    func settle() -> Bool { Settings.settle() }

    func boot() -> String {
        var text = [UInt8](repeating: 0, count: 64), size = text.count
        sysctlbyname("kern.bootsessionuuid", &text, &size, nil, 0)
        return String(decoding: text.prefix { $0 != 0 }, as: UTF8.self)
    }

    func load() -> ConditionMemory { FileManager.default.contents(atPath: Self.memory).flatMap { try? JSONDecoder().decode(ConditionMemory.self, from: $0) } ?? ConditionMemory() }
    func save(_ m: ConditionMemory) throws {
        do {
            try FileManager.default.createDirectory(atPath: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(m).write(to: URL(fileURLWithPath: Self.memory), options: .atomic)
            Disk.settle(Self.memory)
        } catch { throw ViyError(.internalError, "How it was before can't be written down, so nothing was changed: \(error.localizedDescription)") }
    }
}
