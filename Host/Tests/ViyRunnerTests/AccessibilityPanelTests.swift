import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

/// System Settings, Accessibility, made up after what 13.6, 14.6.1, 15.6.1, 26.6.2 and 27.3.1 showed, with the settings behind it.
@MainActor private final class PanelMac: PermissionDesk, WaitSource {
    enum Page { case list, display, motion, size }
    let os: Int
    var on: Set<String> = [], size = 4, slow = 0, deaf: Set<String> = [], person = false, allowed = true, gone = 0, grey = 0, ending = 0, refusal = "error -600"
    private(set) var opened = 0, isOpen = false
    private var page = Page.list, acts: [String: () -> Void] = [:], refs = 0
    init(_ os: Int) { self.os = os }
    var source: any WaitSource { self }

    /// What the guest tells.
    var state: ConditionState {
        var s = ConditionState()
        s.moreContrast = on.contains("AX_INCREASE_CONTRAST"); s.lessMotion = on.contains("AX_REDUCE_MOTION"); s.lessTransparency = on.contains("AX_REDUCE_TRANSPARENCY")
        s.textSize = os == 13 ? nil : ["XXXS", "XXS", "XS", "small", "standard", "M", "L", "XL", "large", "XXXL", "AX1", "AX2", "huge", "AX4", "AX5"][size]
        return s
    }

    func run(_ c: [String]) async throws -> ExecResult {
        if person { throw Control.refusal }
        if c[0].hasSuffix("open"), ending > 0 { ending -= 1; return ExecResult(status: 1, output: "", errors: "_LSOpenURLs() failed with \(refusal) for the URL.\n") }
        if c[0].hasSuffix("pkill") { isOpen = false } else { isOpen = true; page = .list; opened += 1; slow = 2 }
        return ExecResult(status: 0, output: "", errors: "")
    }
    private func e(_ role: String, _ id: String?, _ name: String? = nil, value: JSONValue? = nil, states: [String] = [], _ act: (() -> Void)? = nil) -> ElementInfo {
        refs += 1
        acts["e-\(refs)"] = act
        return ElementInfo(ref: "e-\(refs)", depth: 1, role: role, name: name, identifier: id, value: value, states: states, actions: act != nil ? ["press"] : [], frame: Rect(x: 0, y: 0, width: 9, height: 9))
    }
    private func toggle(_ id: String, states: [String] = []) -> ElementInfo {
        e("CheckBox", id, value: .int(on.contains(id) ? 1 : 0), states: states) {
            guard !self.deaf.contains(id) else { return }
            self.on.formSymmetricDifference([id])
            // More contrast takes the transparency with it, and leaves it so when it goes back. Its switch is grey for a moment more.
            if id == "AX_INCREASE_CONTRAST" { if self.on.contains(id) { self.on.insert("AX_REDUCE_TRANSPARENCY") } else { self.grey = 2 } }
        }
    }
    func elements(_ r: ElementsRequest) async throws -> ElementList {
        guard allowed else { throw ViyError(.accessibilityNotGranted, "The guest tools have no Accessibility.", hint: "Allow it.") }
        guard isOpen else { return ElementList(elements: []) }
        // The window comes empty at first.
        slow -= 1
        guard slow < 0 else { return ElementList(elements: [e("Window", "main", "Barrierefreiheit")]) }
        var all = [e("Window", "main", "Barrierefreiheit"), e("Button", nil, "Zurück") { self.page = .list }]
        switch page {
        case .list:
            all += [e("Button", "AX_FEATURE_ZOOM") { Issue.record("Zoom") }, e("Button", "AX_FEATURE_DISPLAY") { self.page = .display }]
            if os > 15 { all.append(e("Button", "AX_FEATURE_MOTION") { self.page = .motion }) }
        case .motion: all.append(toggle("AX_REDUCE_MOTION"))
        case .display, .size:
            if os < 26 { all.append(toggle("AX_REDUCE_MOTION")) }
            all += [toggle("AX_INCREASE_CONTRAST"), toggle("AX_REDUCE_TRANSPARENCY", states: on.contains("AX_INCREASE_CONTRAST") || grey > 0 ? ["disabled"] : [])]
            grey -= 1
            if os > 13 { all.append(e("Button", "AX_FONT_SIZE") { self.page = .size }) }
            if page == .size {
                all += [e("Sheet", nil), e("Button", nil, "Kleiner") { self.size -= 1 }, e("Slider", "AX_FONT_SIZE_SLIDER", value: .int(Int64(size))), e("ValueIndicator", nil), e("Button", nil, "Größer") { self.size += 1 },
                        e("Button", "AX_OK", "Fertig") { self.page = .display }]
            }
        }
        return ElementList(elements: all)
    }
    func act(_ r: ElementActionRequest) async throws {
        if person { throw Control.refusal }
        // System Settings has drawn its list anew since it was read.
        if gone > 0 { gone -= 1; acts = [:] }
        guard let a = acts[r.ref] else { throw ViyError(.staleRef, "gone") }
        a()
    }
    func status(brief: Bool) async -> VMStatus {
        var s = VMStatus(name: "vm", state: .guestReady, display: Rect(x: 0, y: 0, width: 100, height: 100), screenSource: nil)
        s.apps = isOpen ? [AppInfo(pid: 1, name: "System Settings", bundleID: SettingsRun.settings)] : []; s.activeApp = s.apps?.first
        return s
    }
    func texts(in region: Rect?, enough: @escaping @Sendable ([RecognizedText]) -> Bool) async throws -> [RecognizedText] { [] }
    let events = EventLog(run: "r"), networkCursor: String? = nil
    func network(_ c: WaitCondition, since: String) throws -> WaitFound? { nil }
    func glance() async -> (cells: [UInt8], columns: Int)? { nil }
    func input(_ actions: [InputAction]) async throws { Issue.record("mouse or keys") }
    func checkPassword() async throws { Issue.record("a password") }
    func typePassword(_ ref: String) async throws -> TypeCredentialResult { Issue.record("a password"); return .init(outcome: .typed, secure: true, submitted: true) }

    /// As the guest leaves them, with the value that is wanted.
    func finish(_ change: ConditionChange, _ wanted: [(ConditionName, String)]) async throws -> [String] {
        let steps = [ConditionStep(.language, .set, value: "de")] + wanted.map { ConditionStep($0.0, .failed, value: $0.1, problem: "only System Settings can change it") }
        let r = try await AccessibilityPanel.finish(ConditionResult(steps: steps, state: state), of: change, self, pace: 0.02) { self.state }
        #expect(r.state == state && r.steps.first?.line.hasPrefix("language: de") == true && !isOpen)
        return r.steps.dropFirst().map(\.line)
    }
}

@Suite @MainActor struct AccessibilityPanelTests {
    @Test(arguments: [13, 14, 15, 26, 27]) func theFourAreSwitchedAndGoBack(_ os: Int) async throws {
        let mac = PanelMac(os)
        let set = try await mac.finish(.init(moreContrast: true, lessMotion: true, lessTransparency: true), [(.moreContrast, "on"), (.lessMotion, "on"), (.lessTransparency, "on")])
        #expect(set == ["more contrast: on", "less motion: on", "less transparency: on"] && mac.on.count == 3)
        // One panel is enough where Motion is in Display.
        #expect(mac.opened == (os < 26 ? 1 : 3))
        let back = try await mac.finish(.init(reset: true), [(.moreContrast, "off"), (.lessMotion, "off"), (.lessTransparency, "off")])
        #expect(back == ["more contrast: back to off", "less motion: back to off", "less transparency: back to off"] && mac.on.isEmpty)
    }

    /// Seen on 13.6 and 27.3.1: System Settings was just closed, and the link went to the one that ended.
    @Test(arguments: ["error -600", "error=Error Domain=NSOSStatusErrorDomain Code=-600 \"procNotFound: no eligible process with specified descriptor\""])
    func settingsThatStillEndAreOpenedAgain(_ refusal: String) async throws {
        let mac = PanelMac(27)
        mac.ending = 2; mac.refusal = refusal
        #expect(try await mac.finish(.init(lessTransparency: true), [(.lessTransparency, "on")]) == ["less transparency: on"] && mac.ending == 0)
        // Anything else is told at once.
        mac.ending = 2; mac.refusal = "error -10814"
        let r = try await mac.finish(.init(lessTransparency: false), [(.lessTransparency, "off")])
        #expect(r.first?.contains("did not open: _LSOpenURLs() failed with error -10814") == true && mac.ending == 1)
    }

    @Test func theSizeGoesStepByStep() async throws {
        let mac = PanelMac(27)
        #expect(try await mac.finish(.init(textSize: .huge), [(.textSize, "huge")]) == ["text size: huge"] && mac.size == 12)
        #expect(try await mac.finish(.init(textSize: .small), [(.textSize, "small")]) == ["text size: small"] && mac.size == 3)
        #expect(try await mac.finish(.init(reset: true), [(.textSize, "standard")]) == ["text size: back to standard"] && mac.size == 4)
        // One that has no word here, as a person may have chosen it.
        #expect(try await mac.finish(.init(reset: true), [(.textSize, "XL")]) == ["text size: back to XL"] && mac.size == 7)
    }

    /// Seen on 27.3.1 right after a switch.
    @Test func whatWasDrawnAnewIsReadAgain() async throws {
        let mac = PanelMac(27)
        mac.gone = 1
        #expect(try await mac.finish(.init(lessMotion: true, textSize: .large), [(.lessMotion, "on"), (.textSize, "large")]) == ["less motion: on", "text size: large"])
        for n in 1...4 {
            mac.gone = n
            let size = n % 2 == 0 ? TextSize.large : .small
            #expect(try await mac.finish(.init(textSize: size), [(.textSize, size.rawValue)]) == ["text size: \(size.rawValue)"])
        }
    }

    @Test func eachIsToldForItself() async throws {
        let mac = PanelMac(26)
        mac.deaf = ["AX_REDUCE_MOTION"]
        let r = try await mac.finish(.init(moreContrast: true, lessMotion: true, lessTransparency: false), [(.moreContrast, "on"), (.lessMotion, "on"), (.lessTransparency, "off")])
        #expect(r[0] == "more contrast: on" && r[1].contains("FAILED, Its switch in System Settings did not move") && r[2].contains("with more contrast there is less transparency too"))
        // Nothing to do costs no look into System Settings.
        let before = mac.opened
        #expect(try await mac.finish(.init(), []).isEmpty && mac.opened == before)
    }

    @Test func withoutAccessibilityAndWithAPerson() async throws {
        let mac = PanelMac(15)
        mac.allowed = false
        #expect(try await mac.finish(.init(lessMotion: true), [(.lessMotion, "on")]) == ["less motion: FAILED, The guest tools have no Accessibility. Allow it."])
        mac.person = true
        await #expect(throws: Control.refusal) { try await mac.finish(.init(lessMotion: true), [(.lessMotion, "on")]) }
    }
}
