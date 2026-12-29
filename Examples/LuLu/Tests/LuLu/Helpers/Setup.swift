import AppKit
import Foundation
import Testing
import ViyTest

/// Somebody else's application, a firewall with a system extension: https://github.com/objective-see/LuLu. Nothing of it is in this repository.
enum LuLuApp {
    static let id = "com.objective-see.lulu.app"
    static let bundle: URL = {
        let named = ProcessInfo.processInfo.environment["LULU_APP"] ?? ""
        return named.isEmpty ? URL.downloadsDirectory.appending(path: "LuLu.app") : URL(filePath: named)
    }()
    static let base = VMImage.fromEnvironment(default: "sequoia")

    /// Set up once for all tests, the way TC-01 does it, and with the first alert answered.
    static let ready = base.prepared("lulu", inputs: [bundle], version: 3) { vm in
        let lulu = LuLu(vm: vm)
        try await lulu.firstRun()
        try await lulu.settleFirstAlert()
    }

    /// The same, with a rule and a setting of its own. Making the image shuts the machine down, so its copies tell what LuLu keeps over a restart.
    static let kept = base.prepared("lulu-kept", inputs: [bundle], version: 3) { vm in
        let lulu = LuLu(vm: vm)
        try await lulu.firstRun()
        try await lulu.settleFirstAlert()
        let curl = try await Program.copy(of: "/usr/bin/curl", as: keptProgram, in: Shared.folder, vm: vm)
        try await lulu.rules { rules in try await rules.add(curl, .block) }
        try await lulu.settings("Mode") { mode in try await mode.set("No VirusTotal Mode", true) }
    }
    static let keptProgram = "curl-kept"
}

/// Says what is missing before any machine is made.
struct NeedsLuLu: SuiteTrait {
    func prepare(for test: Test) async throws {
        guard Bundle(url: LuLuApp.bundle)?.bundleIdentifier == LuLuApp.id else {
            throw Failure("There is no LuLu.app at \(LuLuApp.bundle.path). Download LuLu 4.6.0 (https://github.com/objective-see/LuLu/releases) and say in LULU_APP where it is.")
        }
    }
}
extension Trait where Self == NeedsLuLu { static var needsLuLu: NeedsLuLu { NeedsLuLu() } }

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

/// A folder of the VM that everybody may read, also the extension of LuLu, and that outlives a restart.
enum Shared {
    static let folder = "/Users/Shared/viy-lulu"
    static func file(_ name: String) -> String { "\(folder)/\(name)" }
}

extension VM {
    /// A line of the shell that has to work.
    @discardableResult
    func sh(_ line: String, timeout: Double = 30) async throws -> String {
        let ran = try await run(line, timeout: timeout)
        guard ran.status == 0, !ran.timedOut else { throw Failure("\(line)\n\(ran.timedOut ? "did not end in \(timeout) s" : "code \(ran.status)"): \(ran.errors)") }
        return ran.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `grant` needs guest tools as new as ViyVM.app, and those of an image may be older.
    func updateTools() async throws {
        let named = ProcessInfo.processInfo.environment["VIY_APP"] ?? ""
        guard let app = named.isEmpty ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.machscout.viyvm") : URL(filePath: named) else { throw Failure("ViyVM.app was not found.") }
        let update = Process(), said = Pipe()
        update.executableURL = app.appending(path: "Contents/Helpers/ViyVM Runner.app/Contents/MacOS/viy")
        update.arguments = ["tools", "update", name]
        update.standardOutput = said; update.standardError = said
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            update.terminationHandler = { _ in done.resume() }
            do { try update.run() } catch { update.terminationHandler = nil; done.resume(throwing: error) }
        }
        guard update.terminationStatus == 0 else { throw Failure("viy tools update: " + String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)) }
    }

    func write(_ text: String, to path: String) async throws {
        let ran = try await run(program: "/bin/sh", ["-c", "mkdir -p \"$(dirname \"$2\")\" && printf %s \"$1\" > \"$2\"", "sh", text, path])
        guard ran.status == 0 else { throw Failure("\(path): \(ran.errors)") }
    }
}

func randomName(_ start: String) -> String { "\(start)-" + String((0..<6).map { _ in "abcdefghijkmnpqrstuvwxyz".randomElement()! }) }
