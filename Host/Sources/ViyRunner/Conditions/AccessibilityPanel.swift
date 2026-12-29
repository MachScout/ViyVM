import Foundation
import ViyCore
import ViyProtocol

/// Contrast, motion, transparency and text size, which only System Settings may change: see `ConditionName.inSettings`.
/// Goes by identifiers, so the language of the VM does not matter. They were read in 13.6, 14.6.1, 15.6.1, 26.6.2 and 27.3.1.
@MainActor struct AccessibilityPanel {
    private static let link = "x-apple.systempreferences:com.apple.preference.universalaccess"
    /// Buttons in the list of panels. Motion has one of its own since macOS 26.
    private static let display = "AX_FEATURE_DISPLAY", motion = "AX_FEATURE_MOTION"
    private static let elements: [ConditionName: String] = [.moreContrast: "AX_INCREASE_CONTRAST", .lessMotion: "AX_REDUCE_MOTION", .lessTransparency: "AX_REDUCE_TRANSPARENCY", .textSize: "AX_FONT_SIZE"]
    private static let slider = "AX_FONT_SIZE_SLIDER", done = "AX_OK"
    private let run: SettingsRun

    /// What the guest has left to do.
    static func left(_ r: ConditionResult) -> [ConditionStep] { r.steps.filter { ConditionName.inSettings.contains($0.name) && $0.outcome == .failed && $0.value != nil } }

    /// Does it, each for itself: what is wrong with one is told in its step. `state` asks the guest, whose word counts and not that of the panel.
    static func finish(_ r: ConditionResult, of change: ConditionChange, _ desk: any PermissionDesk, pace: Double = 1, state: () async throws -> ConditionState) async throws -> ConditionResult {
        let left = left(r)
        guard !left.isEmpty else { return r }
        let panel = AccessibilityPanel(run: SettingsRun(desk, SettingsGuide.all.last!, asks: [], limit: 100, code: .internalError, pace: pace))
        var wrong: [ConditionName: String] = [:], r = r
        for s in left {
            do { try await panel.change(s.name, to: s.value!) } catch let e as ViyError {
                // A person has taken over, and wants to see what is there.
                guard e.code != .personInControl else { throw e }
                wrong[s.name] = e.message + (e.hint.map { " \($0)" } ?? "")
            }
        }
        try await panel.run.close()
        // Another process has the old values for a moment.
        for _ in 0..<15 {
            r.state = try await state()
            if left.allSatisfy({ wrong[$0.name] != nil || value($0.name, r.state) == $0.value }) { break }
            try await panel.run.pause(0.2)
        }
        for s in left {
            let i = r.steps.firstIndex { $0.name == s.name }!, now = value(s.name, r.state)
            r.steps[i] = if let why = wrong[s.name] { ConditionStep(s.name, .failed, problem: why) }
                else if now != s.value { ConditionStep(s.name, .failed, problem: "macOS did not take it; it is \(now ?? "unknown")") }
                else { ConditionStep(s.name, isNamed(s.name, change) ? .set : .back, value: now, effect: .running) }
        }
        return r
    }

    private static func value(_ n: ConditionName, _ s: ConditionState) -> String? {
        func word(_ b: Bool?) -> String? { b.map { $0 ? "on" : "off" } }
        return switch n { case .moreContrast: word(s.moreContrast); case .lessMotion: word(s.lessMotion); case .lessTransparency: word(s.lessTransparency); case .textSize: s.textSize; default: nil }
    }
    private static func isNamed(_ n: ConditionName, _ c: ConditionChange) -> Bool {
        switch n { case .moreContrast: c.moreContrast != nil; case .lessMotion: c.lessMotion != nil; case .lessTransparency: c.lessTransparency != nil; case .textSize: c.textSize != nil; default: false }
    }

    // MARK: In the panel

    private func change(_ name: ConditionName, to: String) async throws {
        let id = Self.elements[name]!, e = try await find(id)
        if name == .textSize { return try await size(to: to) }
        let on = to == "on"
        if SettingsRun.isOn(e) == on { return }
        // The one for the transparency is grey for a moment more when the contrast has just gone back.
        guard try await run.poll(2, { try await look(id)?.states.contains("disabled") == false ? true : nil }) == true else { throw run.failed("System Settings does not let it be changed now\(name == .lessTransparency && !on ? ": with more contrast there is less transparency too" : "").") }
        guard try await press({ try await look(id) }), try await run.poll(10, { try await look(id).map(SettingsRun.isOn) == on ? true : nil }) == true else { throw run.failed("Its switch in System Settings did not move.") }
    }

    private func look(_ id: String) async throws -> ElementInfo? { try await run.settings().first { $0.identifier == id } }

    /// Waits for an element and presses it. After each change System Settings draws its list anew, so what was read a moment ago may be gone; nothing
    /// was pressed then.
    private func press(_ what: () async throws -> ElementInfo?) async throws -> Bool {
        try await run.poll(20) { () -> Bool? in
            guard let e = try await what() else { return nil }
            try await run.push(e)
            return true
        } == true
    }

    /// What changes it. A link to the panel itself may lead only to the list of panels when System Settings was never open before, seen once on 27.3.1.
    private func find(_ id: String) async throws -> ElementInfo {
        if !run.steps.isEmpty, let e = try await look(id) { return e }
        run.did("Accessibility")
        try await run.open(Self.link)
        let panels = try await run.poll(SettingsRun.patience) { () -> [String]? in
            let all = try await run.settings().compactMap(\.identifier)
            return all.contains(Self.display) ? all : nil
        }
        guard let panels else { throw run.failed("System Settings did not show the list of Accessibility.") }
        let own = id == Self.elements[.lessMotion] && panels.contains(Self.motion) ? Self.motion : Self.display
        guard try await press({ try await look(own) }), let e = try await run.poll(20, { try await look(id) }) else { throw run.failed("System Settings has no switch for it in this macOS.") }
        return e
    }

    /// One step of the slider is one size, and it counts from 0. It can't be set, but has a button at each end.
    private func size(to word: String) async throws {
        guard let to = TextSize.place(word) else { throw run.failed("System Settings has no size \"\(word)\".") }
        guard try await press({ try await look(Self.elements[.textSize]!) }) else { throw run.failed("System Settings did not show the slider for the size.") }
        func sheet(not old: Int? = nil) async throws -> (place: Int, smaller: ElementInfo, larger: ElementInfo)? {
            let all = try await run.settings()
            guard let i = all.firstIndex(where: { $0.identifier == Self.slider }), let place = all[i].value?.int, place != old,
                  let smaller = all[..<i].last(where: { $0.role == "Button" }), let larger = all[i...].first(where: { $0.role == "Button" }) else { return nil }
            return (place, smaller, larger)
        }
        for _ in 0..<20 {
            guard let place = try await run.poll(20, { try await sheet()?.place }) else { throw run.failed("System Settings did not show the slider for the size.") }
            if place == to { _ = try await press { try await look(Self.done) }; return }
            guard try await press({ try await sheet().map { to > place ? $0.larger : $0.smaller } }), try await run.poll(5, { try await sheet(not: place) }) != nil else { throw run.failed("The slider for the size did not move.") }
        }
        throw run.failed("The slider for the size did not stop where it should.")
    }
}
