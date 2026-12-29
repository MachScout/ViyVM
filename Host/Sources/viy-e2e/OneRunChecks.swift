import Foundation
import ViyCore
import ViyProtocol

/// `viy ip`, and folders that a VM has for one run only: `viy start --share`. All through the command line, as scripts use it.
func oneRunChecks(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("ip-share", image))) { vm in
        struct Ran { var status: Int32; var out, errors: String }
        func run(_ program: String, _ words: [String]) throws -> Ran {
            let p = Process(), out = Pipe(), errors = FileManager.default.temporaryDirectory.appending(path: "viy-e2e-\(UUID().uuidString)")
            FileManager.default.createFile(atPath: errors.path, contents: nil); defer { try? FileManager.default.removeItem(at: errors) }
            p.executableURL = URL(filePath: program); p.arguments = words; p.standardOutput = out; p.standardError = try FileHandle(forWritingTo: errors)
            try p.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return Ran(status: p.terminationStatus, out: text.trimmingCharacters(in: .whitespacesAndNewlines), errors: try String(contentsOf: errors, encoding: .utf8))
        }
        func viy(_ words: String...) throws -> Ran { try run(LiveVM.viy.path, words) }
        func need(_ what: String, _ words: String...) throws -> String {
            let r = try run(LiveVM.viy.path, words)
            guard r.status == 0 else { throw Failure("\(what): \(r.errors)") }
            return r.out
        }
        func refused(_ what: String, _ part: String, _ words: String...) throws {
            let r = try run(LiveVM.viy.path, words)
            guard r.status == 1, r.errors.contains(part) else { throw Failure("\(what) should be refused with \"\(part)\": \(r)") }
            vm.log("\(what): refused, \(r.errors.split(separator: "\n").first ?? "")")
        }
        func sh(_ line: String) throws -> Ran { try viy("exec", vm.name, "--shell", line) }
        /// The address there, asked of macOS in the VM, and an answer from it to this Mac.
        func reach(_ ip: String, _ how: String) throws {
            // The list of this Mac knows an address before the guest tools are there again. Without their answer nothing is said about macOS.
            let own = try vm.until("an answer of the guest tools", 30) { () -> Ran? in let r = try sh("ipconfig getifaddr en0"); return r.errors.contains("guest tools") ? nil : r }
            guard own.out == ip else { throw Failure("viy ip says \(ip), macOS there \(own)") }
            guard try run("/sbin/ping", ["-c", "2", "-t", "5", ip]).status == 0 else { throw Failure("\(ip) does not answer this Mac, \(how)") }
            vm.log("\(ip) answers this Mac, \(how)")
        }

        let folder = FileManager.default.temporaryDirectory.appending(path: "viy one:run-\(UUID().uuidString.prefix(6))"), read = folder.appending(path: "in"), write = folder.appending(path: "out")
        for f in [read, write] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("from this Mac".utf8).write(to: read.appending(path: "a.txt"))
        let settings = try need("set", "set", vm.name, "--json"), list = try need("shares", "config", "shares", "--json")

        // MARK: With the folders
        try refused("the folder with the VMs for writing", "keeps its own files", "start", vm.name, "--share", "x:\(home.url.path):rw")
        _ = try need("start", "start", vm.name, "--share", "read:\(read.path)", "--share", "Out put:\(write.path):rw")
        let began = Date(), json = try need("ip", "ip", vm.name, "--wait", "120", "--json"), first = try JSONDecoder().decode(VMAddress.self, from: Data(json.utf8))
        vm.log(String(format: "%@ from %@, %.1f s after the start", first.ip, first.source.rawValue, Date().timeIntervalSince(began)))
        try vm.connect()
        _ = try vm.until("the user", 240) { try vm.status().state == .guestReady ? true : nil }
        try reach(need("ip", "ip", vm.name, "--wait", "30"), "right after the start")
        let state: VMStatus = try JSONDecoder().decode(VMStatus.self, from: Data(need("state", "state", vm.name, "--json").utf8))
        guard state.ip == first.ip, state.ipSource == .guestTools else { throw Failure("viy state says \(state.ip ?? "nothing") from \(state.ipSource?.rawValue ?? "nobody")") }

        let place = "/Volumes/My Shared Files"
        guard try sh("cat '\(place)/read/a.txt'").out == "from this Mac" else { throw Failure("the folder for reading is not there: \(try sh("ls -laR '\(place)'"))") }
        guard try sh("echo x > '\(place)/read/b.txt'").status != 0, !FileManager.default.fileExists(atPath: read.appending(path: "b.txt").path) else { throw Failure("the folder for reading took a file") }
        guard try sh("echo from the VM > '\(place)/Out put/c.txt'").status == 0, try String(contentsOf: write.appending(path: "c.txt"), encoding: .utf8) == "from the VM\n" else { throw Failure("the folder for writing took no file") }
        vm.log("one folder only for reading, one for writing too")
        try refused("saving", "for this run only", "save", vm.name)
        func same(_ when: String) throws {
            // These two change with every run.
            func kept(_ s: String) -> String { s.replacing(/"diskTakenGB" : [\d.]+|"saved" : (true|false)/, with: "") }
            guard try kept(need("set", "set", vm.name, "--json")) == kept(settings), try need("shares", "config", "shares", "--json") == list else { throw Failure("settings or list changed \(when)") }
        }
        try same("while it runs")
        vm.disconnect(); _ = try need("stop", "stop", vm.name)
        try same("after the stop")
        try refused("the address of a VM that is off", "not_running", "ip", vm.name, "--json")

        // MARK: Without them, under control if this Mac can
        let net: Bool = if #available(macOS 26, *) { true } else { false }
        _ = try net ? need("start", "start", vm.name, "--wait", "--net") : need("start", "start", vm.name, "--wait")
        try reach(need("ip", "ip", vm.name, "--wait", "30"), net ? "with --net" : "at the second start")
        guard try sh("ls '\(place)'").out.isEmpty else { throw Failure("the folders are still there at the next start") }
        vm.log("the folders are gone at the next start")

        // MARK: From a saved state
        _ = try need("save", "save", vm.name)
        try refused("a folder for a saved state", "shared folders it had", "start", vm.name, "--share", "read:\(read.path)")
        guard try FileManager.default.fileExists(atPath: home.open(.vms, vm.name).savedState.path) else { throw Failure("a refused start lost the state") }
        try same("after a refused start")
        // The Mac refuses to resume behind a locked screen; the rest is checked all the same.
        let on = try viy("start", vm.name)
        guard on.status == 0 else { return vm.log("NOT CHECKED, the saved state did not go on: \(on.errors)") }
        try reach(need("ip", "ip", vm.name, "--wait", "60"), "after the saved state went on")
    }
}
