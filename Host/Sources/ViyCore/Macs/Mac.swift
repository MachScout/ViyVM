import Foundation
import Synchronization
import ViyProtocol

/// Another Mac of the same person. Its VMs are used from here over `ssh`; images, accounts and settings stay there.
public struct Mac: Codable, Equatable, Hashable, Sendable {
    /// How it is called here, as in `studio/test-1`.
    public var name: String
    /// What `ssh` is given: a host of the person's configuration, or user@host.
    public var host: String
    /// Where `viy` is over there; without it the usual places are tried.
    public var viy: String?
    public init(name: String, host: String, viy: String? = nil) { self.name = name; self.host = host; self.viy = viy }

    public func check() throws {
        do { try Home.check(name: name) } catch { throw ViyError(.badRequest, "Bad name \"\(name)\" for a Mac.", hint: "Use up to 64 letters, digits, dots, dashes and underscores.") }
        // ssh would take a dash at the beginning for an option.
        guard host.wholeMatch(of: /[A-Za-z0-9._\[][A-Za-z0-9._@:%+\/\[\]-]*/) != nil else {
            throw ViyError(.badRequest, "Bad host \"\(host)\".", hint: "Give what you give to ssh: a name of ~/.ssh/config, or user@host.")
        }
        if let viy, !viy.hasPrefix("/"), !viy.hasPrefix("~/") { throw ViyError(.badRequest, "Give the whole path of viy on \(name).") }
    }

    // MARK: The list, in settings.json

    public static func all(support: URL = Home.defaultURL) -> [Mac] { Preferences.read(support: support).macs ?? [] }

    public static func named(_ name: String, support: URL = Home.defaultURL) throws -> Mac {
        let all = all(support: support)
        if let mac = all.first(where: { $0.name == name }) { try mac.check(); return mac }
        throw ViyError(.badRequest, "There is no Mac called \"\(name)\".", hint: all.isEmpty ? "Add it: viy macs add \(name) <name for ssh>" : "There are: \(all.map(\.name).joined(separator: ", ")). See: viy macs")
    }

    /// The one that VIY_MAC names; nil when it is not set.
    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Mac? {
        guard let name = environment["VIY_MAC"], !name.isEmpty else { return nil }
        return try named(name, support: environment["VIY_SUPPORT"].flatMap { $0.isEmpty ? nil : URL(filePath: $0) } ?? Home.defaultURL)
    }

    /// `studio/test-1` is a VM on another Mac, `test-1` one here.
    public static func split(_ name: String, support: URL = Home.defaultURL) throws -> (mac: Mac?, name: String) {
        guard let slash = name.firstIndex(of: "/") else { return (nil, name) }
        let mac = try named(String(name[..<slash]), support: support), vm = String(name[name.index(after: slash)...])
        // It becomes a word of a command over there.
        try Home.check(name: vm)
        return (mac, vm)
    }

    public static func add(_ mac: Mac, support: URL = Home.defaultURL) throws {
        try mac.check()
        guard mac.name.lowercased() != TestMac.here else { throw ViyError(.badRequest, "\"\(TestMac.here)\" means this Mac in viy test --macs.", hint: "Give the other one another name.") }
        guard !all(support: support).contains(where: { $0.name.lowercased() == mac.name.lowercased() }) else { throw ViyError(.badRequest, "There is a Mac called \"\(mac.name)\" already.", hint: "Remove it first: viy macs remove \(mac.name)") }
        try Preferences.update(support: support) { $0.macs = ($0.macs ?? []) + [mac] }
    }

    @discardableResult
    public static func remove(_ name: String, support: URL = Home.defaultURL) throws -> Mac {
        let mac = try named(name, support: support), rest = all(support: support).filter { $0.name != name }
        try Preferences.update(support: support) { $0.macs = rest.isEmpty ? nil : rest }
        return mac
    }
}

extension ViyError.Code {
    /// Another Mac can't be used: it is not reachable, has no `viy` of this version, or nobody is logged in there.
    public static let macUnavailable = Self(rawValue: "mac_unavailable")
}

/// Answer of `viy macs look <vm>` over there.
public struct MacLook: Codable, Sendable {
    public var state: VMState
    public var error: ViyError?
    /// Where its runner listens; nil when it is off.
    public var socket: String?
    /// See `AccountNote`.
    public var note: String?

    public init(_ vm: String, _ home: Home, note: Bool) throws {
        _ = try home.open(.vms, vm)
        (state, error) = home.state(vm)
        socket = state.isOff ? nil : try home.socketURL(vm).path
        self.note = note ? AccountNote.once(vm, home) : nil
    }
}

/// Answer of `viy macs about` over there: whether it can run VMs, and how many it does.
public struct MacAbout: Codable, Sendable {
    public var version, macOS: String
    /// Somebody is logged in at its screen as the user of `ssh`. Without that no VM starts.
    public var loggedIn: Bool
    /// Why no VM would start there although somebody is.
    public var trouble: ViyError?
    public var running: [String]
    public var images: Int

    public init(_ home: Home) {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        version = viyVersion; macOS = "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
        loggedIn = LoginSession.isHere || LoginSession.exists
        do {
            try home.checkAccess { throw $0 }
            // The VMs start there, with other permissions than ssh has here.
            if loggedIn, !LoginSession.isHere { _ = try LoginSession.run(["--version"], executable: Programs.viy) }
        } catch { trouble = error as? ViyError ?? ViyError(.internalError, "\(error)") }
        running = home.names(.vms).filter { !home.state($0).state.isOff }; images = home.names(.images).count
    }
}

/// Asks all Macs at the same time, so that one that sleeps holds up nobody else. The answers are in the order of `all`.
public func parallel<T: Sendable, R: Sendable>(_ all: [T], _ job: @Sendable (T) -> R) -> [R] {
    let out = Mutex([Int: R]())
    withoutActuallyEscaping(job) { job in DispatchQueue.concurrentPerform(iterations: all.count) { i in let r = job(all[i]); out.withLock { $0[i] = r } } }
    return out.withLock { o in all.indices.compactMap { o[$0] } }
}
