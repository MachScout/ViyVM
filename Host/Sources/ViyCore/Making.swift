import Foundation
import ViyProtocol

public enum BuildStage: String, Codable, Sendable, CaseIterable {
    /// Finding or downloading the IPSW file.
    case ipsw
    case install, firstStart, tools, accessibility, check

    public var title: String {
        switch self {
        case .ipsw: "macOS from Apple"
        case .install: "installing macOS"
        case .firstStart: "first start and the user"
        case .tools: "guest tools and settings"
        case .accessibility: "Accessibility for the guest tools"
        case .check: "checking a clone"
        }
    }
}

/// An image or a VM that is not finished yet, for those who ask for it by its name. `viy image build` and `viy create` write the file.
public struct Making: Sendable, Equatable {
    public var name: String
    /// It becomes a VM, not an image.
    public var machine: Bool
    /// ViyVM goes through the first start itself, in a VM.
    public var automatic: Bool
    /// The account that the build types; nil when it needs none, or takes it from a file.
    public var account: String?
    public var stage: BuildStage?
    public var progress: Double?
    /// Its process is at work. Otherwise it has stopped half-way.
    public var runs: Bool

    /// Until it is finished, its VM has another name.
    public static func vmName(_ name: String) -> String { "build-\(name)" }
    public var command: String { "\(machine ? "viy create" : "viy image build") \(name)" }
    /// The command that shows how far it is.
    public var list: String { machine ? "viy list" : "viy image list" }
    /// For example `installing macOS, 45%`.
    public var words: String { (stage?.title ?? "beginning") + (runs ? progress.map { ", \(Int($0 * 100))%" } ?? "" : "") }

    static func read(_ home: Home, _ name: String) -> Making? {
        struct Record: Decodable {
            struct Options: Decodable { struct Machine: Decodable { var automatic: Bool? }; var machine: Machine?; var accountFile: URL?; var accountName: String? }
            var options: Options; var stage: BuildStage?; var progress: Double?
        }
        let folder = home.buildsFolder.appending(path: name)
        guard let data = try? Data(contentsOf: folder.appending(path: "build.json")), let r = try? JSONDecoder().decode(Record.self, from: data) else { return nil }
        let automatic = r.options.machine.map { $0.automatic == true } ?? true
        return Making(name: name, machine: r.options.machine != nil, automatic: automatic, account: automatic && r.options.accountFile == nil ? r.options.accountName ?? "macos:\(name)" : nil, stage: r.stage, progress: r.progress, runs: VMLock.isHeld(folder))
    }

    /// `vm`: its VM is there now.
    func notReady(vm: Bool) -> ViyError {
        let own = Self.vmName(name), look = "Until then its VM is \(own): viy show \(own), viy state \(own)."
        guard runs else {
            return ViyError(.vmNotFound, "\"\(name)\" is not finished: making it has stopped at \"\(words)\".", hint: "Why: \(list). Go on: \(command) --continue. Give it up: \(command) --discard." + (vm ? " \(look)" : ""))
        }
        let begins = automatic && [nil, .ipsw, .install].contains(stage)
        return ViyError(.vmNotFound, "\"\(name)\" is still being made: \(words).", hint: "How far it is: \(list)." + (vm ? " \(look)" : begins ? " From the first start of macOS on there is a VM to look at, \(own)." : ""))
    }
}

extension Home {
    /// Why there is no VM or image of this name yet; nil when nobody is making one.
    func unfinished(_ name: String) -> ViyError? {
        guard let m = Making.read(self, name) else { return nil }
        return m.notReady(vm: (try? bundleURL(.vms, Making.vmName(name))).map(Self.isBundle) ?? false)
    }
}
