import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

@Suite struct CrashReportTests {
    private func report(_ path: String = "/Applications/Probe.app/Contents/MacOS/Probe", bug: String = "309", asi: String = #","asi":{"libswiftCore.dylib":["Probe/main.swift:5: Fatal error: on\npurpose\n"]}"#) -> String {
        #"{"app_name":"Probe","timestamp":"2026-12-24 18:45:02.00 +0100","bundleID":"com.machscout.viyvm.probe","bug_type":"\#(bug)","name":"Probe"}"# + "\n"
            + "{\n  \"pid\" : 738,\n \"procName\":\"Probe\",\"procPath\":\"\(path.replacing("/", with: "\\/"))\",\"exception\":{\"type\":\"EXC_BREAKPOINT\",\"signal\":\"SIGTRAP\"},\"termination\":{\"code\":5,\"indicator\":\"Trace/BPT trap: 5\"}\(asi)}"
    }

    @Test func causeAndApplication() throws {
        let r = try #require(try CrashReport(Data(report().utf8)))
        #expect(r.app == AppInfo(pid: 738, name: "Probe", bundleID: "com.machscout.viyvm.probe") && r.isOfUser)
        #expect(r.cause == "EXC_BREAKPOINT (SIGTRAP): Probe/main.swift:5: Fatal error: on purpose")
        #expect(try CrashReport(Data(report(asi: "").utf8))?.cause == "EXC_BREAKPOINT (SIGTRAP): Trace/BPT trap: 5")
        let e = r.event(file: "/x/Probe.ips")
        #expect(e.type == .appCrashed && e.app?.name == "Probe" && e.details?.hasSuffix("on purpose; report: /x/Probe.ips") == true)
    }

    @Test func onlyCrashesOfWhatTheUserWorksWith() throws {
        #expect(try CrashReport(Data(report(bug: "288").utf8)) == nil)
        for (path, told) in [("/usr/sbin/mDNSResponder", false), ("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", false), ("/System/Applications/TextEdit.app/Contents/MacOS/TextEdit", true),
                             ("/private/tmp/*/tool", true), ("/Library/SystemExtensions/*/x.systemextension/Contents/MacOS/x", true)] {
            #expect(try CrashReport(Data(report(path).utf8))?.isOfUser == told, "\(path)")
        }
        #expect(throws: (any Error).self) { try CrashReport(Data(report().dropLast(9).utf8)) }
        #expect(throws: (any Error).self) { try CrashReport(Data()) }
    }

    @Test func aFolderThatCannotBeReadIsNotEmpty() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "viy-crash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ name: String) throws { try Data(report().utf8).write(to: folder.appending(path: name)) }
        try write("old.ips")
        final class Disk: @unchecked Sendable { var fails = false }
        let disk = Disk()
        func make() -> CrashFolder { CrashFolder(folder.path) { if disk.fails { throw CocoaError(.fileReadNoPermission) }; return try FileManager.default.contentsOfDirectory(atPath: $0) } }
        var f = make()
        disk.fails = true; #expect(f.look().isEmpty)
        disk.fails = false; #expect(f.look().isEmpty)
        try write("new.ips"); #expect(f.look().count == 1)
        // Failing from the start: what the first good look finds is old.
        disk.fails = true; f = make(); #expect(f.look().isEmpty)
        disk.fails = false; #expect(f.look().isEmpty)
        try write("newer.ips"); #expect(f.look().count == 1)
    }

    @Test func onlyNewReportsAreToldAndEachOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "viy-crash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var none = CrashFolder(folder.path)
        #expect(none.look().isEmpty)
        func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: folder.appending(path: name)) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try write("old.ips", report())
        #expect(none.look().count == 1)
        var f = CrashFolder(folder.path)
        #expect(f.look().isEmpty)
        try write("a.ips", String(report().prefix(200))); try write(".b.ips", report()); try write("c.diag", report()); try write("d.ips", report("/usr/libexec/x"))
        #expect(f.look().isEmpty)
        try write("a.ips", report())
        #expect(f.look().map(\.details) == ["EXC_BREAKPOINT (SIGTRAP): Probe/main.swift:5: Fatal error: on purpose; report: \(folder.path)/a.ips"])
        #expect(f.look().isEmpty)
        // One that never gets whole does not come back forever.
        try write("e.ips", "{")
        for _ in 0..<30 { #expect(f.look().isEmpty) }
    }
}
