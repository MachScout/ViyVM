import Foundation
import ViyCore
import ViyImageBuilder
import ViyProtocol

/// The mouse does not reach macOS in a VM, as it happened by itself on 13.6: ViyVM notices it and starts the service anew that takes it there.
@Sendable func mouseChecks(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("mouse", image))) { vm in
        /// What macOS itself says about the pointer, not the guest tools.
        func pointer() throws -> String {
            let r = try vm.exec("/usr/bin/osascript", "-l", "JavaScript", "-e", "ObjC.import('AppKit'); const p = $.NSEvent.mouseLocation; Math.round(p.x) + ',' + Math.round(p.y)")
            guard r.status == 0 else { throw Failure("osascript: \(r)") }
            return r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func root(_ line: String) throws -> String {
            let ask = ExecRequest(shell: line, root: true), r: ExecResult = try vm.client.call(ask.method, ask, timeout: 40).result.decode()
            guard r.status == 0 else { throw Failure("\(line): \(r)") }
            return r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let height = Int(try vm.startAndSee().display.height), repaired = "was started anew; now it does"
        func follows(_ x: Int, _ y: Int) throws -> Bool { try vm.input(.move(x: Double(x), y: Double(y)), .wait(ms: 200)); return try pointer() == "\(x),\(height - y)" }
        func log() throws -> String { try String(contentsOf: home.url.appending(path: "vms/\(vm.name)/run.log"), encoding: .utf8) }

        guard try follows(640, 300) else { throw Failure("the pointer does not follow in a new VM") }
        guard try !log().contains("not reach the guest") else { throw Failure("the service was started anew without need: \(try log())") }
        vm.log("a start where all is well: nothing done")

        // What broke by itself was the making of the mouse, at the start. That can't be done on purpose, but with the service stopped it is the same: nothing moves.
        let service = "AppleVirtualPlatformHIDBridge"
        _ = try root("/bin/kill -STOP $(/usr/bin/pgrep -f \(service))")
        guard try !follows(700, 420), try pointer() == "640,\(height - 300)" else { throw Failure("the pointer moves without its service") }
        vm.log("without its service the pointer stands still")

        // It is looked at whenever the guest tools call in, as after a login. Here they do it because they are started anew.
        let stopped = try root("/usr/bin/pgrep -f \(service); /usr/bin/pkill -9 -x ViyGuestTools")
        _ = try vm.until("a line about it in the log", 20) { try log().contains(repaired) ? true : nil }
        let now = try root("/usr/bin/pgrep -f \(service)")
        guard !stopped.isEmpty, !now.isEmpty, stopped != now else { throw Failure("stopped \(stopped), now \(now)") }
        _ = try vm.until("guest ready", 20) { try vm.status().state == .guestReady ? true : nil }
        guard try follows(660, 320), try follows(300, 500) else { throw Failure("the pointer does not follow after that") }
        // The keyboard comes the same way.
        try vm.open("TextEdit")
        vm.log("the service, \(stopped), was started anew as \(now); mouse and keyboard work")
        try vm.stop()
    }
}

extension LiveVM {
    @discardableResult fileprivate func startAndSee() throws -> VMStatus {
        try start(waitForGuest: true); try waitDesktop()
        return try until("both parts", 10) { let s = try status(); return s.guest.count == 2 ? s : nil }
    }
}
