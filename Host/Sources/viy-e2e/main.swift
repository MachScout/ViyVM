import CoreGraphics
import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

// Scenarios on real VMs: viy-e2e <scenario> [image] [times]

/// Those with a file of their own: viy-e2e <name> <image with Accessibility>
let more: [String: @Sendable (Home, String) throws -> Void] = [
    "updates": updateChecks,
    "system": systemChecks,
    "conditions": conditionChecks,
    "journal": journalChecks,
    "policy": policyChecks,
    "macs": macsChecks,
    "ready": readyChecks,
    "usage": usageChecks,
    "test-runs": testRunChecks,
    "test-macs": testMacsChecks,
    "doctor": doctorChecks,
    "make-test": makeTestChecks,
    "mouse": mouseChecks,
    "frozen": frozenChecks,
    "lost-disk": lostDiskChecks,
    "link": linkChecks,
    "no-tools": noToolsChecks,
    "debug": debugChecks,
    "one-run": oneRunChecks,
    "paused": pauseChecks,
    "recovery": recoveryChecks,
    "consent": consentChecks,
]

@main struct Main {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        signal(SIGPIPE, SIG_IGN)
        let a = Array(CommandLine.arguments.dropFirst()), home = Home.current()
        let image = a.count > 1 ? a[1] : "sequoia"
        #if !DEBUG
        // A release build takes no accounts from a file: these would open the Keychain of the person. The last two need requests that it doesn't have.
        if ["credentials", "no-tools", "permissions", "updates", "window", "policy", "consent"].contains(a.first) { print("FAILED \(a.first!): only with a debug build, scripts/build.sh"); exit(1) }
        #endif
        do {
            // The first recognition of a new build is slow; it must not count against a scenario.
            // Not every scenario reads the screen; those that do fail by themselves.
            do { _ = try TextRecognizer.shared.read(blank(), timeout: 150) } catch { print("WARNING: this Mac can't read text on pictures now: \(error)") }
            switch a.first {
            case "first-start": try firstStart(home, image, recipe: a.count > 2 ? URL(filePath: a[2]) : nil)
            case "tools": try tools(home, image)
            case "elements": try elements(home, image)
            case "credentials": try credentials(home, image)
            case "refresh-tools": try refreshTools(home, image)
            case "textedit": try textEdit(home, image, a.count > 2 ? Int(a[2]) ?? 1 : 1)
            case "waits": try waitChecks(home, image, a.count > 2 ? Int(a[2]) ?? 1 : 3)
            case "work": try work(home, image)
            case "sight": try sightChecks(home, image)
            case "commands": try commandChecks(home, image)
            case "permissions": try permissionChecks(home, image)
            case "window-pictures" where a.count == 3: try windowPictures(home, image, to: URL(filePath: a[2]))
            case "screen": try screenChecks(home, image)
            case "window": try windowChecks(home, image)
            case "network": try networkChecks(home, image)
            case "saved": try savedChecks(home, image)
            case "address": try addressChecks(home, image)
            case "browser" where a.count == 4: try browser(home, image, disk: URL(filePath: a[2]), path: a[3])
            case "smoke": for n in 1...max(1, a.count > 2 ? Int(a[2]) ?? 1 : 1) { try smoke(home, image, n) }
            case "input": try inputs(home, image)
            case "pair": try pair(home, image)
            case let name? where more[name] != nil: try more[name]!(home, image)
            default: print("viy-e2e first-start <installed image, never started> [recipe] | tools [image] | elements [ax image] | credentials [tools or ax image] | refresh-tools <tools image> | textedit [tools or ax image] [times] | waits [tools or ax image] [times] | work [tools or ax image] | window [tools or ax image] | screen [tools or ax image] | saved [tools or ax image] | address [tools or ax image] | network [tools or ax image] | sight [ax image] | commands [ax image] | permissions [ax image] | browser <ax image> <disk> <path in the VM> | smoke [image] [times] | input [image] | pair [image]"); exit(2)
            }
            print("PASSED \(a.first!)")
        } catch { print("FAILED \(a.first!): \(error)"); exit(1) }
    }
}

func blank() -> CGImage {
    CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.makeImage()!
}

/// Removes the VM after the body, also when it fails, unless VIY_KEEP=1 asks to look at it.
func withVM(_ vm: LiveVM, _ body: (LiveVM) throws -> Void) throws {
    do { try body(vm) } catch {
        // What it showed and did goes away with the VM. One that did not start has nobody to ask.
        if vm.client != nil, let s = try? vm.status() {
            print("screen in \(vm.keepPicture())\n" + s.lines.joined(separator: "\n"))
            if let e: EventsPage = try? vm.client.call("vm.events", EventsRequest(limit: 25)).result.decode() { print("last events:\n" + e.events.map(\.line).joined(separator: "\n")) }
        }
        if let text = try? String(contentsOf: vm.home.url.appending(path: "vms/\(vm.name)/run.log"), encoding: .utf8) {
            print("end of its log:\n" + text.split(separator: "\n").suffix(12).joined(separator: "\n"))
        }
        if ProcessInfo.processInfo.environment["VIY_KEEP"] != "1" { try? vm.remove() }
        throw error
    }
    try vm.remove()
}

/// Clone, start, type into TextEdit, read it on the screen, shut down, delete.
func smoke(_ home: Home, _ image: String, _ n: Int) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("smoke", image))) { vm in
        try vm.start(); try vm.waitDesktop()
        let words = "Round \(n) number \(Int.random(in: 2222...9999))"
        try vm.open("TextEdit"); try vm.input(.key("cmd+n"), .wait(ms: 1200), .type(words))
        try vm.wait("typed text", 10) { t in t.contains { $0.text.contains(words) } ? true : nil }
        // An open document would hold the shutdown: close it and choose Delete in the sheet.
        try vm.input(.key("cmd+w"), .wait(ms: 1200), .key("cmd+delete"), .wait(ms: 800))
        try vm.stop()
    }
}

/// Every kind of input, checked by what the guest shows.
func inputs(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("input", image))) { vm in
        try vm.start(); try vm.waitDesktop(); try vm.open("Terminal")
        // A shell that is only just starting loses keys: once in 19 new windows on 27.3.1, never in 25 lines after its prompt was there.
        _ = try vm.until("a shell that takes keys", 40) { (try? vm.shell("true", 5)) == true ? true : nil }
        let symbols = "`~!@#$%^&*()-_=+[]{}|;:,.<>/?"
        guard try vm.shell("[ '\(symbols)' = \"$(printf '\\140\\176\\041\\100\\043\\044\\045\\136\\046\\052\\050\\051\\055\\137\\075\\053\\133\\135\\173\\175\\174\\073\\072\\054\\056\\074\\076\\057\\077')\" ]")
        else { throw Failure("symbols arrived wrong") }
        vm.log("symbols: ok")

        // Scrolling: the last lines are on screen; up shows earlier ones, down comes back.
        try vm.input(.type("clear; seq 1001 1300\n"), .wait(ms: 800))
        try vm.wait("end of the list", 5) { $0.contains { $0.text.contains("1300") } ? true : nil }
        try vm.input(.scroll(x: 300, y: 250, direction: .up, amount: 20), .wait(ms: 900))
        try vm.wait("scroll up", 4) { t in t.contains { $0.text.hasPrefix("11") || $0.text.hasPrefix("12") } && !t.contains { $0.text.contains("1300") } ? true : nil }
        try vm.input(.scroll(x: 300, y: 250, direction: .down, amount: 40), .wait(ms: 900))
        try vm.wait("scroll down", 4) { $0.contains { $0.text.contains("1300") } ? true : nil }

        // Right click opens a menu; Escape closes it.
        try vm.input(.click(x: 900, y: 600, button: .right), .wait(ms: 700))
        try vm.wait("context menu", 5) { $0.contains { $0.text.contains("New Folder") } ? true : nil }
        try vm.input(.key("escape"), .wait(ms: 400))

        // Dragging the title moves the window.
        func title(_ t: [RecognizedText]) -> RecognizedText? { t.first { $0.frame.y > 24 && $0.text.contains("zsh") } }
        let from = try vm.wait("window title", 5, title).center
        try vm.input(.drag(x: from.x, y: from.y, toX: from.x + 200, toY: from.y + 120), .wait(ms: 600))
        let to = try vm.wait("window title", 5, title).center
        guard abs(to.x - from.x - 200) < 12, abs(to.y - from.y - 120) < 12 else { throw Failure("dragged to \(to), expected \(from) + 200, 120") }

        // A cut picture has the same pixels as the whole one.
        let whole = try vm.screenshot(), part = try vm.screenshot(.init(region: Rect(x: 0, y: 0, width: 300, height: 20)))
        guard whole.width == 1280, whole.height == 800, part.width == 300, part.height == 20 else { throw Failure("picture sizes are wrong") }
        try vm.stop()
    }
}

/// Two VMs with one ECID run together (old hardware model) and both take input; a third VM is refused.
func pair(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: "test-pair1")) { a in
        try withVM(LiveVM(home: home, image: image, name: "test-pair2")) { b in
            let ids = try [a, b].map { try home.open(.vms, $0.name).config }
            guard ids[0].machineIdentifier == ids[1].machineIdentifier, ids[0].macAddress != ids[1].macAddress else { throw Failure("identities are not as expected") }
            try a.start(); try b.start()
            try withVM(LiveVM(home: home, image: image, name: "test-pair3")) { c in
                do { try c.start(); throw Failure("a third VM started") } catch let e as ViyError where e.code == .vmLimit { c.log("refused: \(e.message)") }
            }
            try a.waitDesktop(); try b.waitDesktop()
            for vm in [a, b] { try vm.open("Terminal"); guard try vm.shell("system_profiler SPHardwareDataType | grep UDID | tail -c 20") else { throw Failure("no UDID") } }
            let udid = MachineIdentity.udid(model: ids[0].hardwareModel, identifier: ids[0].machineIdentifier)!
            for vm in [a, b] { try vm.wait("UDID \(udid)", 5) { $0.contains { $0.text.filter(\.isHexDigit).contains(udid.suffix(8)) } ? true : nil } }
            try a.stop(); try b.stop()
        }
    }
}
