import ViyCore
import AppKit
import Testing
import ViyProtocol
@testable import ViyRunner

@Suite struct ControlTests {
    private let t = ContinuousClock.now

    @Test func nobodyIsHurriedWhileNoAgentWaits() {
        var c = Control()
        #expect(c.phase(at: t) == .watching)
        c.take(at: t)
        #expect(c.phase(at: t + .seconds(36_000)) == .controlling)
    }

    @Test func theClockStartsAtTheFirstRefusal() {
        var c = Control(); c.take(at: t)
        c.refuse(at: t + .seconds(1000)); c.refuse(at: t + .seconds(1100))
        #expect(c.phase(at: t + .seconds(1119)) == .waiting)
        #expect(c.phase(at: t + .seconds(1121)) == .returning(29))
        #expect(c.phase(at: t + .seconds(1150)) == .over)
    }

    @Test func thePersonPutsItOff() {
        var c = Control(); c.take(at: t); c.refuse(at: t)
        c.personActed(at: t + .seconds(140))
        #expect(c.phase(at: t + .seconds(200)) == .waiting && c.phase(at: t + .seconds(265)) == .returning(25))
        c.release()
        #expect(c.phase(at: t + .seconds(900)) == .watching)
        c.refuse(at: t); c.take(at: t)
        #expect(c.phase(at: t + .seconds(900)) == .controlling)
    }

    /// Between the choice of an account and the typing the person may have given control back and taken it again.
    @Test func eachTimeOfControlIsItsOwn() {
        var c = Control(); c.take(at: t); let first = c.period
        c.take(at: t); #expect(c.holds(since: first))
        c.release(); #expect(!c.holds(since: first))
        c.take(at: t); #expect(!c.holds(since: first) && c.holds(since: c.period))
    }

    @Test(arguments: ["vm.input", "vm.element_action", "vm.type_credential", "vm.exec", "vm.exec_start", "vm.exec_secret", "vm.exec_root", "vm.update_tools", "vm.apply_settings", "vm.request_accessibility", "vm.copy", "vm.stop", "vm.pause", "vm.resume"])
    func actionsAreRefused(method: String) { #expect(Control.acts(Request(id: 1, method: method, params: .object([:])))) }

    @Test(arguments: ["vm.state", "vm.screenshot", "vm.events", "vm.elements", "vm.wait_for", "vm.show", "vm.hide", "vm.show_events", "vm.ip"])
    func lookingIsAllowed(method: String) { #expect(!Control.acts(Request(id: 1, method: method, params: .object([:])))) }

    @Test func directionAndForceDecide() {
        func acts(_ m: String, _ p: [String: JSONValue]) -> Bool { Control.acts(Request(id: 1, method: m, params: .object(p))) }
        #expect(!acts("vm.copy", ["direction": .string("from_vm")]) && acts("vm.copy", ["direction": .string("to_vm")]))
        #expect(!acts("vm.exec_look", ["id": .string("c1")]) && acts("vm.exec_look", ["id": .string("c1"), "stop": .bool(true)]))
        #expect(!acts("vm.stop", ["force": .bool(true)]) && acts("vm.stop", ["force": .bool(false)]))
    }

    @Test @MainActor func theStripTellsWhoControls() { Speech.test(in: .en) {
        #expect(Strip.look(.watching).controlling == false && Strip.look(.watching).button == nil)
        #expect(Strip.look(.controlling, paused: true).text.contains("stands still") && Strip.look(.watching, paused: true).button == "Continue")
        // Control goes back also from a paused machine, so its warning is seen there too.
        let warned = Strip.look(.returning(7), paused: true)
        #expect(warned.text.contains("7 s") && warned.controlling && warned.button == "Keep Control" && Strip.look(.waiting, paused: true).text.contains("agent is waiting"))
        #expect(Strip.look(.watching, hint: true).text.contains("Turn control on"))
        #expect(Strip.look(.controlling).button == nil && Strip.look(.controlling).controlling)
        #expect(Strip.look(.waiting).button == "Give Control Back" && Strip.look(.returning(7)).button == "Continue")
        #expect(Strip.look(.returning(7)).text.contains("7 s") && Strip.look(.controlling, shortcuts: true).text.contains("⌃⌥⎋"))
    } }

    @Test @MainActor func theWindowTakesAnotherLanguage() {
        let w = ScreenWindow(name: "a", view: GuestView(frame: NSRect(x: 0, y: 0, width: 800, height: 600)), width: 800, height: 600)
        for l in [Language.en, .uk, .en] { Speech.test(in: l) { w.relabel(); w.relabel() } }
        let items = w.window.toolbar?.items ?? []
        #expect(items.count == 5 && items.contains { $0.label == "Record the Screen" } && items.contains { $0.label == "More Actions" })
    }

    @Test @MainActor func onlyTheEndOfTheSessionEndsTheVM() {
        func quit(_ reason: OSType?) -> NSAppleEventDescriptor {
            let e = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEQuitApplication, targetDescriptor: nil, returnID: 0, transactionID: 0)
            if let reason { e.setAttribute(NSAppleEventDescriptor(enumCode: reason), forKeyword: AEKeyword(kAEQuitReason)) }
            return e
        }
        #expect(!QuitGuard.isEndOfSession(nil) && !QuitGuard.isEndOfSession(quit(nil)))
        #expect(QuitGuard.isEndOfSession(quit(kAEReallyLogOut)) && QuitGuard.isEndOfSession(quit(kAEShutDown)))
    }
}
