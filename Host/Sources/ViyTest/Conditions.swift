import Foundation
import Testing
import ViyProtocol

public typealias ConditionState = ViyProtocol.ConditionState
public typealias Appearance = ViyProtocol.Appearance
public typealias AccentColor = ViyProtocol.AccentColor
public typealias TextSize = ViyProtocol.TextSize

/// What an application finds around it, for `.vm(…, conditions:)` and `vm.conditions`. Of two of the same kind the later one counts.
public struct VMCondition: Hashable, Sendable, CustomStringConvertible {
    let change: ConditionChange

    /// Such as `uk`, `pt-BR`. Applications that start from then on have it. `everywhere` restarts macOS, so that Finder and the menu bar have it too; that takes about a minute.
    /// For one application there is `vm.launch(_:language:region:)`, which changes nothing else.
    public static func language(_ tag: String, everywhere: Bool = false) -> VMCondition { .init(change: .init(language: tag, restart: everywhere ? true : nil)) }
    /// For dates and numbers, such as `UA`.
    public static func region(_ code: String, everywhere: Bool = false) -> VMCondition { .init(change: .init(region: code, restart: everywhere ? true : nil)) }
    /// Such as `Europe/Kyiv`.
    public static func timeZone(_ name: String) -> VMCondition { .init(change: .init(timeZone: name)) }
    /// The clock goes on from here: `2027-03-28 01:59:50` in the time zone of the VM, `2027-03-28T00:59:50Z`, or from the right time on `+30d`, `-2h`.
    /// Every test begins at this moment again.
    public static func time(_ text: String) -> VMCondition { .init(change: .init(time: text)) }
    /// How much is left on the disk, at least 100.
    public static func freeSpace(megabytes: Int) -> VMCondition { .init(change: .init(freeSpace: ByteSize(Int64(megabytes) * 1_000_000))) }
    public static func appearance(_ a: Appearance) -> VMCondition { .init(change: .init(appearance: a)) }
    public static func accent(_ c: AccentColor) -> VMCondition { .init(change: .init(accent: c)) }
    /// Whether macOS corrects what is typed: capital letters, spelling, quotes. `false` keeps a text of `type` as it is, in applications that start from then on.
    public static func textCorrections(_ on: Bool) -> VMCondition { .init(change: .init(textCorrections: on)) }
    public static func moreContrast(_ on: Bool = true) -> VMCondition { .init(change: .init(moreContrast: on)) }
    public static func lessMotion(_ on: Bool = true) -> VMCondition { .init(change: .init(lessMotion: on)) }
    public static func lessTransparency(_ on: Bool = true) -> VMCondition { .init(change: .init(lessTransparency: on)) }
    /// From macOS 14 on, for applications that follow it.
    public static func textSize(_ s: TextSize) -> VMCondition { .init(change: .init(textSize: s)) }

    /// The same for the same condition in every run: names of saved machines are made from it.
    public var description: String { change.summary }

    static func together(_ all: [VMCondition]) -> ConditionChange { all.reduce(ConditionChange()) { $0.merging($1.change) } }

    /// Called when the machine is ready, before the first test. May be called again, for example after a saved state: what is so already stays, and a time begins anew.
    static func apply(_ conditions: [VMCondition], to vm: VM) async throws {
        guard !conditions.isEmpty else { return }
        let base = together(conditions)
        try await vm.change(base)
        vm.conditionMemory.withLock { $0 = ConditionMemory(base: base) }
    }
}

/// What the tests of a machine have to take back.
struct ConditionMemory: Sendable {
    /// Of `.vm(…)`.
    var base = ConditionChange()
    /// A test changed something, and whether that needed a restart.
    var touched = false, restart = false

    /// What makes it so again for the next test; nil when nothing has to be done.
    var back: ConditionChange? {
        guard touched || base.time != nil else { return nil }
        var c = base
        // Without a test that changed something only the clock went on.
        if touched { c.reset = true; if restart { c.restart = true } } else { c = ConditionChange(time: base.time) }
        return c
    }
}

/// What applications find around them in the machine. Everything that a test changes here goes back before the next one.
public struct Conditions: Sendable {
    let vm: VM

    /// Fails when one of them could not be set.
    public func set(_ conditions: VMCondition..., sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            let c = VMCondition.together(conditions)
            // Before the change: a part of it may have been done when it fails.
            vm.conditionMemory.withLock { $0.touched = true; if c.restart == true { $0.restart = true } }
            try await vm.change(c)
        }
    }
    /// As `.vm(…, conditions:)` made it.
    public func reset(sourceLocation: SourceLocation = #_sourceLocation) async throws { try await located(sourceLocation) { try await vm.conditionsBack() } }
    /// How it is now, read from macOS in the VM.
    public func current(sourceLocation: SourceLocation = #_sourceLocation) async throws -> ConditionState {
        try await located(sourceLocation) { (try await vm.runner.call("vm.conditions", timeout: 60).decode() as ConditionResult).state }
    }
}

extension VM {
    public var conditions: Conditions { Conditions(vm: self) }

    /// Opens an application in another language, and leaves the rest of the machine as it is. See `launch(_:arguments:environment:within:)`.
    @discardableResult
    public func launch(_ app: String, language: String, region: String? = nil, arguments: [String] = [], environment: [String: String] = [:], within: Double = 60, sourceLocation: SourceLocation = #_sourceLocation) async throws -> App {
        let words = try await located(sourceLocation) { try LanguageTag.arguments(language: language, region: region) }
        return try await launch(app, arguments: words + arguments, environment: environment, within: within, sourceLocation: sourceLocation)
    }

    func conditionsBack() async throws {
        guard let c = conditionMemory.withLock({ $0.back }) else { return }
        try await change(c)
        conditionMemory.withLock { $0.touched = false; $0.restart = false }
    }

    fileprivate func change(_ c: ConditionChange) async throws {
        try c.check()
        await mark()
        let r: ConditionResult
        do { r = try await runner.call("vm.conditions_set", c, timeout: c.patience).decode() } catch let e as ViyError where e.code == .toolsOutdated { throw VMTestError(message: "\(e)", cause: e) }
        if r.restarted == true {
            if hasNetwork { try await Machine.address(self) }
            try await rememberPrograms()
            await mark()
        }
        guard r.failed.isEmpty else { throw VMTestError(message: "macOS \(os) did not take every condition. " + r.failed.map(\.line).joined(separator: ". ")) }
    }
}
