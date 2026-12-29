import Foundation
import Testing
import ViyCore
import ViyProtocol

public typealias SystemArea = ViyProtocol.SystemArea
public typealias SystemChange = ViyProtocol.SystemChange
public typealias SystemChanges = ViyProtocol.SystemChanges
public typealias SystemExpectation = ViyCore.SystemExpectation

/// How the system was at one moment. It stays in the machine, also when that restarts.
public struct SystemMark: Sendable, Equatable {
    public let name: String
    /// What could not be read then, with the reason: nothing can be said about it later.
    public let unknown: [String: String]
}

extension VM {
    /// Remembers how the system is now: files where software puts itself, services, extensions, permissions and the rest. Takes a few seconds.
    public func markSystem(sourceLocation: SourceLocation = #_sourceLocation) async throws -> SystemMark {
        try await located(sourceLocation) {
            let name = "test-" + UUID().uuidString.prefix(8).lowercased()
            let a: SystemMarkAnswer = try await runner.call("vm.system_mark", SystemMarkRequest(name: name), timeout: SystemMarkRequest.patience).decode()
            return SystemMark(name: a.mark.name, unknown: Dictionary(a.unknown.map { ($0.area.rawValue, $0.why) }) { $0 + "; " + $1 })
        }
    }

    /// Everything that is different since then, each file by itself.
    public func systemChanges(since mark: SystemMark, sourceLocation: SourceLocation = #_sourceLocation) async throws -> SystemChanges {
        try await located(sourceLocation) { try await self.changes(mark) }
    }
    private func changes(_ mark: SystemMark) async throws -> SystemChanges {
        try await SystemChanges.whole(SystemChangesRequest(mark: mark.name, all: true)) { try await self.runner.call("vm.system_changes", $0, timeout: SystemMarkRequest.patience).decode() }
    }

    /// Waits until all of these happened. With `nothingElse` nothing but them, and what is in `allowing`.
    /// Permissions can't be read while the guest tools have no Full Disk Access; an area in `unknown` may stay unknown when nothing else is expected.
    public func expectSystem(since mark: SystemMark, _ wanted: SystemExpectation..., nothingElse: Bool = false, allowing: [SystemExpectation] = [], unknown: Set<SystemArea> = [.permissions],
                             within: Double = 30, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            // Whoever writes this thinks that other changes are found.
            guard nothingElse || allowing.isEmpty else { throw VMTestError(message: "allowing goes with nothingElse: true. Without it other changes don't matter.") }
            try await self.settle(mark, "What changed in the system is not what was expected", wanted, nothingElse ? allowing : nil, unknown, within)
        }
    }

    /// Waits until the system is as it was, after a removal for example.
    public func expectNothingLeft(since mark: SystemMark, except: [SystemExpectation] = [], unknown: Set<SystemArea> = [.permissions], within: Double = 30, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.settle(mark, "The system is not as it was", [], except, unknown, within) }
    }

    /// Installers and removals leave some of their work to macOS, which is ready a little later.
    private func settle(_ mark: SystemMark, _ title: String, _ wanted: [SystemExpectation], _ others: [SystemExpectation]?, _ unknown: Set<SystemArea>, _ within: Double) async throws {
        var wrong: [String] = [], notes: [String] = []
        let right = try await poll(within) { () -> Bool? in
            let a = try await changes(mark)
            wrong = SystemExpectation.problems(a, wanted: wanted, others: others, unknown: unknown); notes = a.remarks
            return wrong.isEmpty ? true : nil
        }
        if right != true { throw VMTestError(message: "\(title) after \(seconds(within)).\n" + (wrong + notes.map { "Note: \($0)" }).joined(separator: "\n")) }
    }
}
