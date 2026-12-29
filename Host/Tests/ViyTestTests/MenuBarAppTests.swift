import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyTest

/// A machine where an application runs, but never comes to the front.
private final class Desk: ViyTest.Runner, @unchecked Sendable {
    private let lock = NSLock()
    private var _commands: [[String]] = []
    let type: String, others: [AppInfo], bundle: String?
    init(type: String, others: [AppInfo] = [], bundle: String? = nil) { self.type = type; self.others = others; self.bundle = bundle }
    var commands: [[String]] { lock.withLock { _commands } }

    func call(_ method: String, _ params: JSONValue, timeout: Double) async throws -> (result: JSONValue, data: Data?) {
        switch method {
        case "vm.state":
            var s = VMStatus(name: "vm", state: .guestReady, display: Rect(x: 0, y: 0, width: 1000, height: 800), screenSource: nil)
            s.activeApp = AppInfo(pid: 1, name: "Finder", bundleID: "com.apple.finder"); s.apps = [s.activeApp!] + others + [AppInfo(pid: 7, name: "LuLu", bundleID: "com.example.lulu")]
            return (try JSONValue(encoding: s), nil)
        case "vm.exec":
            let r: ExecRequest = try params.decode(), c = r.command ?? []
            lock.withLock { _commands.append(c) }
            if c.first?.hasSuffix("plutil") == true { return (try JSONValue(encoding: ExecResult(status: bundle == nil ? 1 : 0, output: (bundle ?? "no such key") + "\n", errors: "")), nil) }
            return (try JSONValue(encoding: ExecResult(status: 0, output: c.first?.hasSuffix("lsappinfo") == true ? "\"ApplicationType\"=\"\(type)\"\n" : "", errors: "")), nil)
        case "vm.events": return (try JSONValue(encoding: EventsPage(events: [], cursor: "r-7", remaining: 0)), nil)
        case "vm.elements": return (try JSONValue(encoding: ElementList(elements: [])), nil)
        default: return (.object([:]), nil)
        }
    }
    var vm: VM { VM(name: "test-x", image: "img", os: .v(13, 6), runner: self, interval: 0.005, grace: 0.02) }
}

@Suite struct MenuBarAppTests {
    @Test func launchDoesNotWaitForItToComeToTheFront() async throws {
        let d = Desk(type: "UIElement")
        #expect(try await d.vm.launch("LuLu", within: 5).called == "com.example.lulu")
        #expect(try await d.vm.launch("/Applications/LuLu.app", within: 5).called == "com.example.lulu")
        try await d.vm.app("LuLu").expect(.running, within: 1)
        try await d.vm.app("LuLu").kill()
        #expect(d.commands.last == ["/bin/kill", "-9", "7"])
    }

    @Test func aPathMeansThisApplicationAndNotItsHelper() async throws {
        let helper = [AppInfo(pid: 5, name: "LuLu Helper", bundleID: "com.example.lulu.helper")]
        for bundle in ["com.example.lulu", nil] {
            #expect(try await Desk(type: "UIElement", others: helper, bundle: bundle).vm.launch("/Applications/LuLu.app", within: 5).called == "com.example.lulu")
        }
        // Its file may be called other than itself.
        #expect(try await Desk(type: "UIElement", others: helper, bundle: "com.example.lulu").vm.launch("/Applications/Wall 4.app", within: 5).called == "com.example.lulu")
        #expect(await message { try await Desk(type: "UIElement", others: helper, bundle: "com.example.other").vm.launch("/Applications/LuLu.app", within: 0.1) }.contains("did not come to the front"))
    }

    @Test func anOrdinaryApplicationHasToComeToTheFront() async {
        let d = Desk(type: "Foreground")
        #expect(await message { try await d.vm.launch("LuLu", within: 0.1) }.contains("did not come to the front"))
        // The type is asked for once.
        #expect(d.commands.filter { $0[0].hasSuffix("lsappinfo") }.count == 1)
    }
}
