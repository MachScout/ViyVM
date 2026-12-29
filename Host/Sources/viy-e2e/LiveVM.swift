import AppKit
import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

struct Failure: Error, CustomStringConvertible { var description: String; init(_ d: String) { description = d } }

/// A throwaway VM of a scenario. Only names that start with `test-` are ever started, stopped or deleted.
final class LiveVM: GuestDriver {
    private let began = Date()

    init(home: Home, image: String, name: String, prepare: (inout VMBundle) throws -> Void = { _ in }) throws {
        guard name.hasPrefix("test-") else { throw Failure("live tests only touch VMs named test-…") }
        super.init(home: home, name: name, program: Self.viy)
        if home.names(.vms).contains(name) {
            if VMLock.isHeld(try home.bundleURL(.vms, name)) { try home.stop(name, force: true) }
            try home.deleteVM(name)
        }
        var bundle = try home.clone(image, to: name)
        try prepare(&bundle); try bundle.save()
    }

    /// The machine of a scenario. Each image has one of its own, so that the same scenario can run on several of them at a time.
    static func name(_ scenario: String, _ image: String) -> String {
        "test-\(scenario)-" + image.filter { $0.isLetter || $0.isNumber }.suffix(12) + (ProcessInfo.processInfo.environment["VIY_TAG"] ?? "")
    }

    override func log(_ text: String) { print("[\(name) +\(String(format: "%5.1f", Date().timeIntervalSince(began)))] \(text)") }

    /// With VIY_APP=<path of ViyVM.app> the scenarios use the programs of the bundle.
    static let viy = ProcessInfo.processInfo.environment["VIY_APP"].map { URL(filePath: $0).appending(path: "Contents/Helpers/viy") } ?? Programs.viy

    /// Runs a command in the front Terminal and waits for its marker; false when it failed.
    func shell(_ command: String, _ seconds: Double = 20) throws -> Bool {
        let n = Int.random(in: 10_000...49_999)
        // The marker is computed, so the typed command itself never matches.
        try input(.type("clear; { \(command); } && echo PASS$((\(n)+\(n))) || echo FAIL$((\(n)+\(n)))\n"))
        return try wait("shell", seconds) { t in
            if t.contains(where: { $0.text.contains("PASS\(n * 2)") }) { true } else if t.contains(where: { $0.text.contains("FAIL\(n * 2)") }) { false } else { nil }
        }
    }
}
