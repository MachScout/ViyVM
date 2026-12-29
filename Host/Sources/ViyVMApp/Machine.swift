import Foundation
import ViyCore
import ViyProtocol

/// A VM as its row shows it.
struct Machine: Identifiable, Equatable, Sendable {
    var name: String
    var state: VMState
    var os, udid, origin: String?
    var error: ViyError?
    /// When its memory was saved. A failed VM can have a saved state too: the one that could not be resumed.
    var savedAt: Date?
    var windowShown = false, personInControl = false
    /// An agent did something there less than a minute ago. Not the seconds themselves: they change with every look, and the table would be drawn again each time.
    var busy = false
    /// Little is free on the Mac's disk where it lies. A machine that can't write there gets errors in its own disk.
    var lowSpace = false
    static let enoughSpace = 20_000_000_000
    /// macOS in it is being updated.
    var updating = false
    /// Rules for its network; nil without network control.
    var network: NetworkRules?
    /// Where it lies, when machines can be in more than one folder.
    var folder: String?
    /// Known, but can't be used now: another machine with its name is found first, or its disk is not connected.
    /// `making`: macOS is being installed into it, or that has stopped half-way.
    enum Trouble: Equatable { case nameTaken, away, making }
    var trouble: Trouble?
    var build: BuildItem?
    /// macOS is installed, and a person has to go through its first start.
    var needsSetup = false
    var id: String { trouble == nil || trouble == .making ? name : "\(folder ?? "")/\(name)" }

    enum Main: Equatable { case start, resume, show, hide, details, none }

    var main: Main {
        if trouble != nil { return .details }
        return switch state {
        case .stopped, .saved: .start
        case .paused: .resume
        case .starting, .running, .guestReady: windowShown ? .hide : .show
        case .stopping, .saving: .none
        case .failed: .details
        }
    }
    var runs: Bool { !state.isOff }
    var canStop: Bool { [.running, .guestReady, .paused].contains(state) }
    /// Copying and deleting need the files of the VM to be still.
    var isStill: Bool { !runs && trouble == nil }
    var asksBeforeStop: Bool { state != .guestReady || busy }

    var stateText: String {
        switch trouble {
        case .nameTaken: return tr("The name is taken")
        case .away: return tr("Disk not connected")
        case .making: return build?.short ?? ""
        case nil: break
        }
        if updating, canStop { return tr("Updating macOS…") }
        return switch state {
        case .stopped: needsSetup ? tr("Needs setup") : tr("Off")
        case .saved: tr("Saved")
        case .saving: tr("Saving…")
        case .paused: personInControl ? tr("Paused · you are in control") : tr("Paused")
        case .starting: tr("Starting…")
        case .running: tr("Running · waiting for guest tools")
        case .guestReady: personInControl ? tr("Ready · you are in control") : tr("Ready")
        case .stopping: tr("Stopping…")
        case .failed: tr("Failed")
        }
    }

    init(name: String, state: VMState, os: String? = nil, udid: String? = nil, origin: String? = nil, error: ViyError? = nil) {
        self.name = name; self.state = state; self.os = os; self.udid = udid; self.origin = origin; self.error = error
    }

    var networkText: String? { network.map { tr("Network under control: ") + ($0.words ?? tr("no changes")) } }

    /// A folder that can't be read is shown too, as failed, so that nothing on the disk goes unnoticed.
    init(_ s: VMSummary) {
        let trouble: Trouble? = switch s.state { case VMSummary.away: .away; case VMSummary.nameTaken: .nameTaken; default: nil }
        self.init(name: s.name, state: trouble != nil ? .stopped : VMState(rawValue: s.state) ?? .failed, os: s.os, udid: s.udid, origin: s.origin, error: s.error)
        savedAt = s.savedAt; folder = s.folder; self.trouble = trouble; needsSetup = s.needsSetup == true
    }

    init(_ b: BuildItem) {
        self.init(name: b.name, state: .stopped, error: b.error)
        build = b; trouble = .making; folder = b.folder
    }

    /// The first free name of the kind `base`, `base-2`, `base-3`.
    static func freeName(_ base: String, taken: [String]) -> String {
        let used = Set(taken.map { $0.lowercased() })
        return ([base] + (2...999).map { "\(base)-\($0)" }).first { !used.contains($0.lowercased()) } ?? base
    }

    /// Why a name can't be used, or nil.
    static func problem(_ name: String, taken: [String]) -> String? {
        if name.isEmpty { return "" }
        do { try Home.check(name: name) } catch { return tr("Up to 64 Latin letters, digits, dots, dashes and underscores.") }
        return taken.contains { $0.lowercased() == name.lowercased() } ? tr("This name is taken.") : nil
    }
}

struct ImageItem: Identifiable, Equatable, Sendable { var name: String; var os, udid: String?; var savedAt: Date?; var id: String { name } }

/// Runs a call that blocks on a thread of its own.
func blocking<T: Sendable>(_ job: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { c in Thread.detachNewThread { c.resume(with: Result { try job() }) } }
}
