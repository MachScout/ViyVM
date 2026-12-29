import Foundation
import ViyProtocol

/// Sets conditions, tells them, and takes them back.
public final class ConditionDesk: @unchecked Sendable {
    private let system: any ConditionSystem
    /// Two changes at a time would remember each other's values as the first ones.
    private let lock = NSLock()
    /// Settings of the user were changed since macOS started.
    private var touched = false
    public init(_ system: any ConditionSystem) { self.system = system }

    // MARK: Clock

    /// The right time, from what the host said when the request came.
    private struct Right {
        let now: Double, at = ContinuousClock.now
        var age: Double { at.duration(to: .now) / .seconds(1) }
        var seconds: Double { now + age }
    }

    /// After a pause: sets the clock to where it would be, and tells how late it was. `always` is for a clock that nobody has set too.
    public func putRight(_ now: Double, always: Bool) throws -> Double {
        lock.lock(); defer { lock.unlock() }
        let ahead = system.load().ahead
        guard always || ahead != nil else { return 0 }
        let late = now + (ahead ?? 0) - system.clock()
        if abs(late) > 0.5 { try system.setClock(now + (ahead ?? 0)) }
        if always { right = Right(now: now); left = 20; stood = (stood.filter { $0.end.age < Self.memory } + (late > 0.5 ? [(late, Right(now: now))] : [])).suffix(20) }
        return late
    }

    /// How long the clock stood in each of the last pauses, what is right since the last one, and how often it may still be put right.
    private var stood: [(late: Double, end: Right)] = [], right: Right?, left = 0
    /// Seconds after a pause. By then macOS has asked the network.
    static let memory = 1800.0

    /// Somebody has set the clock. True when it was late by the length of the last pauses again, and was put right.
    ///
    /// The time service of macOS counts by itself, and that count stood still during the pause. Some seconds after it Apple's push service tells it
    /// the time to within 35 seconds. If the pause was shorter it trusts its own count more, puts the clock back, and only asks the network again
    /// ten to twenty minutes later. It did so five or six times within 300 ms, each time after the clock had been put right, and then left it.
    /// Should it go on, somebody has to give in. To start the service anew is worse: it then sets the clock by the date of a file.
    /// Until it has asked the network the pauses add up: on 27.3.1 it was 30 s late after 8 s and 22 s. Seen on 13.6 and 27.3.1.
    public func clockWasSet() throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let right, left > 0, right.age < Self.memory else { return false }
        let now = right.seconds + (system.load().ahead ?? 0), late = now - system.clock()
        guard late > 0.5 else { return false }
        var sum = 0.0
        // Its count is not exact. Whoever else sets the clock, a person or the network, has a reason.
        guard stood.reversed().contains(where: { sum += $0.late; return abs(late - sum) < min(1.5, sum / 2) }) else {
            log(String(format: "somebody has set the clock back by %.1f s; it stood for %@ s in the last pauses", late, stood.map { String(format: "%.1f", $0.late) }.joined(separator: ", ")))
            return false
        }
        left -= 1
        try system.setClock(now)
        return true
    }

    // MARK: Reading

    public func state(now: Double) -> ConditionState {
        let right = Right(now: now)
        lock.lock(); defer { lock.unlock() }
        return state(right)
    }

    private func state(_ right: Right) -> ConditionState {
        var s = ConditionState()
        let m = system.load(), user = readUser()
        s.unknown = user.problems
        s.language = user.language?.language; s.region = user.language?.region
        s.appearance = user.appearance; s.accent = user.accent?.word; s.textSize = user.textWord; s.textCorrections = user.corrections.map(TextCorrections.word)
        s.moreContrast = user.moreContrast; s.lessMotion = user.lessMotion; s.lessTransparency = user.lessTransparency
        s.timeZone = system.timeZone()
        if s.timeZone == nil { s.unknown["timeZone"] = "macOS does not tell it" }
        let clock = system.clock(), ahead = clock - right.seconds
        s.time = ClockText.local(clock, in: zone(s.timeZone))
        // After a start the clock may be a little off until macOS has asked the network: 2 seconds behind were seen on 13.6.
        if abs(ahead) >= 5 { s.ahead = ahead.rounded() }
        s.networkTime = system.networkTime()
        s.freeSpace = system.space.free.map(ByteSize.init); s.diskSize = system.space.size.map(ByteSize.init)
        let held = system.space.held
        if held > 0 { s.heldSpace = ByteSize(held) }
        s.changed = ConditionName.allCases.filter { n in
            switch n {
            case .language: m.user.language.map { $0.languages != user.language?.languages } ?? false
            case .region: m.user.language.map { $0.region != user.language?.region } ?? false
            case .timeZone: m.timeZone != nil
            case .time: m.ahead != nil
            case .freeSpace: held > 0
            // The runner may have put one back meanwhile, and then there is nothing left to take back.
            case .appearance, .accent, .textCorrections, .moreContrast, .lessMotion, .lessTransparency, .textSize:
                Self.fields.first { $0.name == n }.map { f in f.get(m.user) != nil && !f.same(m.user, user) } ?? false
            }
        }
        if let began = m.began, m.boot == system.boot(), let l = user.language, l != began { s.restartPending = true }
        return s
    }

    private func readUser() -> UserSettings {
        do { return try system.userSettings() } catch {
            var s = UserSettings()
            let why = (error as? ViyError)?.message ?? "\(error)"
            for n in [ConditionName.language, .region, .appearance, .accent, .textCorrections, .moreContrast, .lessMotion, .lessTransparency, .textSize] { s.problems[n.rawValue] = why }
            return s
        }
    }

    private func zone(_ name: String?) -> TimeZone { name.flatMap(TimeZone.init(identifier:)) ?? .gmt }

    // MARK: Before a restart

    /// Right before macOS ends or restarts: what is not on the disk then is lost. macOS is asked to put everything there, and still a VM came back
    /// with the language it had before, seen on 27.3.1 a few seconds after a login. So what was changed is read again, and written again when it
    /// is not there. False when it did not stay.
    public func settle() -> Bool {
        // Not later than this for a change that does not end. A time of the clock would not do: the change may set the clock.
        let end = ContinuousClock.now + .seconds(10)
        while !lock.try() { guard .now < end else { return system.settle() }; usleep(50_000) }
        defer { lock.unlock() }
        guard touched else { return system.settle() }
        let wanted = readUser(), last = ContinuousClock.now + .seconds(15)
        guard wanted.language != nil else { return system.settle() }
        for _ in 0..<4 where .now < last {
            let sure = system.settle(), now = readUser()
            guard now.language != nil else { return false }
            // The others are kept by System Settings, not by the guest tools.
            var lost = UserSettings()
            if now.language != wanted.language { lost.language = wanted.language }
            if now.appearance != wanted.appearance { lost.appearance = wanted.appearance }
            if now.accent != wanted.accent { lost.accent = wanted.accent }
            if now.corrections != wanted.corrections { lost.corrections = wanted.corrections }
            if lost == UserSettings() { if sure { return true }; continue }
            log("settings were not on the disk, written again: \([lost.language?.languages.first, lost.appearance, lost.accent?.word, lost.corrections.map { "text corrections \(TextCorrections.word($0))" }].compactMap { $0 }.joined(separator: ", "))")
            _ = try? system.setUser(lost)
        }
        return false
    }

    // MARK: Changing

    public func set(_ c: ConditionChange, now: Double) throws -> ConditionResult {
        let right = Right(now: now)
        try c.check()
        lock.lock(); defer { lock.unlock() }
        var m = system.load(), steps: [ConditionStep] = []
        let reset = c.reset == true

        // First, so that there is room for all the rest.
        if reset, c.freeSpace == nil, system.space.held > 0 { steps.append(step(.freeSpace, .back) { try system.space.giveBack(); return "\(ByteSize(system.space.free ?? 0).text)" }) }
        steps += try changeUser(c, reset, &m)

        if let name = c.timeZone ?? (reset ? m.timeZone : nil) {
            let old = system.timeZone()
            if c.timeZone != nil, old == name { steps.append(ConditionStep(.timeZone, .already, value: name)) } else if let old {
                if m.timeZone == nil { m.timeZone = old; try system.save(m) }
                let s = step(.timeZone, c.timeZone == nil ? .back : .set, .running) { try system.setTimeZone(name); return system.timeZone() ?? name }
                steps.append(s)
                if c.timeZone == nil, s.outcome != .failed { m.timeZone = nil; try system.save(m) }
            } else { steps.append(Self.unknown(.timeZone)) }
        }
        if let wanted = c.freeSpace?.bytes {
            if system.space.fits(wanted) { steps.append(ConditionStep(.freeSpace, .already, value: ByteSize(system.space.free ?? wanted).text)) } else {
                steps.append(step(.freeSpace, .set, .running) { try system.space.leave(wanted); return ByteSize(system.space.free ?? wanted).text })
            }
        }
        // Last: the clock goes on from the moment that was asked for, and nothing before it takes time away.
        if let text = c.time { steps.append(try setTime(ClockText(text), right, &m)) } else if reset, m.ahead != nil { steps.append(try rightTime(right, &m)) }

        let order = ConditionName.allCases
        steps.sort { order.firstIndex(of: $0.name)! < order.firstIndex(of: $1.name)! }
        return ConditionResult(steps: steps, state: state(right))
    }

    private func step(_ n: ConditionName, _ done: ConditionStep.Outcome, _ effect: ConditionStep.Effect? = nil, _ body: () throws -> String) -> ConditionStep {
        do { return ConditionStep(n, done, value: try body(), effect: effect) } catch {
            let e = error as? ViyError
            return ConditionStep(n, .failed, problem: e.map { $0.message + ($0.hint.map { " \($0)" } ?? "") } ?? "\(error)")
        }
    }
    /// What can't be read could not be taken back either.
    private static func unknown(_ n: ConditionName, _ why: String? = nil) -> ConditionStep {
        ConditionStep(n, .failed, problem: why ?? "how it is now can't be read, so it could not be taken back and was left alone")
    }

    private func setTime(_ text: ClockText, _ right: Right, _ m: inout ConditionMemory) throws -> ConditionStep {
        let zone = zone(system.timeZone()), network = system.networkTime(), old = m
        if m.ahead == nil { m.networkTime = network }
        return try saving(&m, old) { m in
            step(.time, .set, .running) {
                let moment = try text.seconds(in: zone, now: right.seconds)
                // First, or macOS would put the clock right again.
                if network != false { try system.setNetworkTime(false) }
                if case .ahead(let d) = text.kind { m.ahead = d } else { m.ahead = moment - right.seconds }
                try system.save(m)
                let target = right.seconds + m.ahead!
                try system.setClock(target)
                guard abs(system.clock() - target) < 5 else { throw ViyError(.internalError, "macOS did not keep the time.") }
                return ClockText.local(target, in: zone)
            }
        }
    }

    /// Network time that was on before goes on again, for only macOS knows how to keep the clock right.
    private func rightTime(_ right: Right, _ m: inout ConditionMemory) throws -> ConditionStep {
        let on = m.networkTime ?? true
        let s = step(.time, .back, .running) {
            try system.setClock(right.seconds)
            if on { try system.setNetworkTime(true) }
            return ClockText.local(right.seconds, in: zone(system.timeZone()))
        }
        if s.outcome != .failed { m.ahead = nil; m.networkTime = nil; try system.save(m) }
        return s
    }

    /// A step that failed before it changed the clock leaves the memory as it was.
    private func saving(_ m: inout ConditionMemory, _ old: ConditionMemory, _ body: (inout ConditionMemory) throws -> ConditionStep) throws -> ConditionStep {
        try system.save(m)
        let s = try body(&m)
        if s.outcome == .failed, m.ahead == old.ahead { m = old; try system.save(m) }
        return s
    }

    /// What one condition of the user is about.
    private struct Field: Sendable {
        let name: ConditionName
        let get: @Sendable (UserSettings) -> String?
        let copy: @Sendable (UserSettings, inout UserSettings) -> Void
        /// Where the word leaves something out: only this tells whether it is all as it was.
        var whole: (@Sendable (UserSettings) -> [String: JSONValue]?)?
        func same(_ a: UserSettings, _ b: UserSettings) -> Bool { whole.map { $0(a) == $0(b) } ?? (get(a) == get(b)) }
    }
    private static let fields = [
        Field(name: .appearance, get: { $0.appearance }, copy: { $1.appearance = $0.appearance }),
        Field(name: .accent, get: { $0.accent?.word }, copy: { $1.accent = $0.accent }),
        Field(name: .textCorrections, get: { $0.corrections.map(TextCorrections.word) }, copy: { $1.corrections = $0.corrections }, whole: { $0.corrections }),
        Field(name: .moreContrast, get: { $0.moreContrast.map(onOff) }, copy: { $1.moreContrast = $0.moreContrast }),
        Field(name: .lessMotion, get: { $0.lessMotion.map(onOff) }, copy: { $1.lessMotion = $0.lessMotion }),
        Field(name: .lessTransparency, get: { $0.lessTransparency.map(onOff) }, copy: { $1.lessTransparency = $0.lessTransparency }),
        Field(name: .textSize, get: { $0.textWord }, copy: { $1.textSize = $0.textSize }),
    ]
    @Sendable private static func onOff(_ b: Bool) -> String { b ? "on" : "off" }

    /// Everything of the user in one go, because each needs a process of its own in their session.
    private func changeUser(_ c: ConditionChange, _ reset: Bool, _ m: inout ConditionMemory) throws -> [ConditionStep] {
        var wanted = UserSettings()
        wanted.appearance = c.appearance?.rawValue; wanted.accent = c.accent.map { .init(number: $0.number) }; wanted.textSize = c.textSize?.category
        wanted.corrections = c.textCorrections.map(TextCorrections.all); wanted.moreContrast = c.moreContrast; wanted.lessMotion = c.lessMotion; wanted.lessTransparency = c.lessTransparency
        let named = Set(Self.fields.filter { $0.get(wanted) != nil }.map(\.name)), tongue = c.language != nil || c.region != nil
        if reset {
            for f in Self.fields where !named.contains(f.name) { f.copy(m.user, &wanted) }
            // This one can't go back as long as there is more contrast.
            if wanted.moreContrast == true, c.lessTransparency == nil { wanted.lessTransparency = nil }
        }
        guard tongue || reset && m.user.language != nil || Self.fields.contains(where: { $0.get(wanted) != nil }) else { return [] }

        let now = readUser()
        var steps: [ConditionStep] = [], change = UserSettings()
        func why(_ n: ConditionName) -> String? { now.problems[n.rawValue] }

        // Both are one thing for macOS: the region is a part of the names of the languages.
        let languageNames = [ConditionName.language, .region].filter { n in reset && m.user.language != nil || (n == .language ? c.language != nil : c.region != nil) }
        if !languageNames.isEmpty {
            if let old = now.language {
                let new = (reset ? m.user.language ?? old : old).with(language: c.language, region: c.region)
                if new == old { steps += languageNames.map { ConditionStep($0, .already, value: $0 == .language ? old.language : old.region) } } else { change.language = new }
            } else { steps += languageNames.map { Self.unknown($0, why(.language)) } }
        }
        for f in Self.fields {
            guard let want = f.get(wanted) else { continue }
            guard let have = f.get(now) else { steps.append(Self.unknown(f.name, why(f.name))); continue }
            // Who asks for "on" has it already without a setting; what goes back has to be the same again.
            if named.contains(f.name) ? want == have : f.same(wanted, now) {
                if named.contains(f.name) { steps.append(ConditionStep(f.name, .already, value: have)) }
            } else { f.copy(wanted, &change) }
        }

        var after = now
        if change != UserSettings() {
            let boot = system.boot()
            if change.language != nil {
                if m.user.language == nil { m.user.language = now.language }
                if m.boot != boot { m.boot = boot; m.began = now.language }
            }
            for f in Self.fields where f.get(change) != nil && f.get(m.user) == nil { f.copy(now, &m.user) }
            // The contrast switches this one on too, and macOS leaves it on when the contrast goes back: 13.6 and 15.6.1.
            if change.moreContrast == true, m.user.lessTransparency == nil { m.user.lessTransparency = now.lessTransparency }
            try system.save(m)
        }
        // With the value that is wanted, for the one who can do it.
        let left = Set(Self.fields.filter { ConditionName.inSettings.contains($0.name) && $0.get(change) != nil }.map(\.name))
        let later = change.moreContrast == true ? left.union([.lessTransparency]) : left
        for f in Self.fields where left.contains(f.name) {
            steps.append(ConditionStep(f.name, .failed, value: f.get(change), problem: "only System Settings can change it"))
            f.copy(UserSettings(), &change)
        }
        if change != UserSettings() {
            var told = UserSettings(), broken: String?
            touched = true
            do { told = try system.setUser(change) } catch { broken = (error as? ViyError)?.message ?? "\(error)" }
            // Another process has the old values for a moment.
            let end = ContinuousClock.now + .seconds(3)
            func done() -> Bool { (change.language == nil || after.language == change.language) && Self.fields.allSatisfy { f in f.get(change) == nil || f.same(change, after) } }
            after = readUser()
            while !done(), told.problems.isEmpty, broken == nil, .now < end { usleep(200_000); after = readUser() }

            func add(_ n: ConditionName, _ ok: Bool, _ value: String?, back: Bool, _ late: Bool) {
                let problem = told.problems[n.rawValue] ?? broken ?? "macOS did not take it; it is \(value ?? "unknown")"
                steps.append(ok ? ConditionStep(n, back ? .back : .set, value: value, effect: late ? .newApps : .running) : ConditionStep(n, .failed, problem: problem))
            }
            if let l = change.language {
                for n in languageNames { add(n, after.language == l, n == .language ? after.language?.language : after.language?.region, back: n == .language ? c.language == nil : c.region == nil, true) }
            }
            for f in Self.fields where f.get(change) != nil { add(f.name, f.same(after, change), f.get(after), back: !named.contains(f.name), told.late.contains(f.name.rawValue)) }
        }
        // What is as it was before needs no memory any more. What could not be read, or did not go back, is still to be taken back.
        let kept = m
        if m.user.language == after.language { m.user.language = nil }
        for f in Self.fields where !later.contains(f.name) && f.get(m.user) != nil && f.same(m.user, after) { f.copy(UserSettings(), &m.user) }
        if m != kept { try system.save(m) }
        return steps
    }
}
