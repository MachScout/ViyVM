import Foundation
import Testing
import ViyProtocol

/// What an element can be asked to be.
public struct ElementExpectation: Sendable {
    enum Kind: Sendable { case exists, gone, state(has: Bool, String), value(ElementValue), part(String) }
    let kind: Kind
    let words: String
    public static let exists = ElementExpectation(kind: .exists, words: "is there")
    /// It is not there. An application that does not answer proves nothing.
    public static let gone = ElementExpectation(kind: .gone, words: "is gone")
    public static let enabled = ElementExpectation(kind: .state(has: false, "disabled"), words: "enabled")
    public static let disabled = ElementExpectation(kind: .state(has: true, "disabled"), words: "disabled")
    public static let focused = ElementExpectation(kind: .state(has: true, "focused"), words: "focused")
    public static let selected = ElementExpectation(kind: .state(has: true, "selected"), words: "selected")
    public static func value(_ v: ElementValue) -> ElementExpectation { .init(kind: .value(v), words: "has the value \(v)") }
    public static func value(containing part: String) -> ElementExpectation { .init(kind: .part(part), words: "has \"\(part)\" in its value") }

    /// Nil when it is so, else how it is.
    func wrong(_ e: ElementInfo) -> String? {
        switch kind {
        case .exists: return nil
        case .gone: return "is still there"
        case .state(let has, let s): return e.states.contains(s) == has ? nil : "its state is [\(e.states.joined(separator: " "))], expected: \(words)"
        case .value(let v): return v.fits(e.value) ? nil : "its value is \(e.value.map { "\(ElementValue($0))" } ?? "empty"), expected: \(v)"
        case .part(let p): return TextMatch.part(p).fits(e.value?.string) ? nil : "its value is \(e.value.map { "\(ElementValue($0))" } ?? "empty"), expected to contain \"\(p)\""
        }
    }
}

extension Element {
    /// Waits until it is so; when it does not become so in time, the test ends here.
    @discardableResult
    public func expect(_ what: ElementExpectation, within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws -> ElementInfo? {
        try await located(sourceLocation) {
            guard case .gone = what.kind else { return try await find(within) { f, _ in what.wrong(f.info) }.info }
            var last: (look: Look, app: String?)?
            let gone = try await vm.poll(within, unsure: { if case .partly = last?.look { true } else { false } }) { () -> Bool? in
                let now = try await look()
                last = now
                switch now.0 {
                case .none, .noApp: return true
                default: return nil
                }
            }
            if gone == true { return nil }
            guard let last else { throw VMTestError(message: "\(description): no answer in \(seconds(within)).") }
            switch last.look {
            case .found(let f): throw VMTestError(message: "\(description) is still there after \(seconds(within)): \(f.info.brief).")
            case .many(_, let all): throw VMTestError(message: "\(description): \(all.count) are still there after \(seconds(within)): \(all.prefix(5).map { $0.brief }.joined(separator: ", ")).")
            default: throw VMTestError(message: explain(last.look, last.app, after: within))
            }
        }
    }

    /// Watches for that long, and ends the test as soon as it becomes so.
    public func never(_ what: ElementExpectation, for time: Double, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            var looks = 0
            let seen = try await vm.poll(time) { () -> String? in
                let (now, _) = try await look()
                if case .partly = now {} else { looks += 1 }
                switch (now, what.kind) {
                case (.found(let f), .gone): _ = f; return nil
                case (.none, .gone), (.noApp, .gone): return "it is gone"
                case (.found(let f), _): return what.wrong(f.info) == nil ? f.info.brief : nil
                case (.many(let step, let all), .exists) where step == place.steps.count - 1: return all.prefix(5).map { $0.brief }.joined(separator: ", ")
                default: return nil
                }
            }
            if let seen { throw VMTestError(message: "\(description): should not have happened in \(seconds(time)), but did (\(what.words)): \(seen).") }
            // A slow guest: one whole look after the time still tells that it is not so. If it is so by then, nobody knows since when.
            if looks == 0, try await vm.poll(vm.grace, { () -> Bool? in
                let (now, _) = try await look()
                switch (now, what.kind) {
                case (.partly, _): return nil
                case (.found, .gone): return true
                case (.none, .gone), (.noApp, .gone), (.many, .exists): return false
                case (.found(let f), _): return what.wrong(f.info) != nil
                default: return true
                }
            }) == true { looks = 1 }
            guard looks > 0 else { throw VMTestError(message: "\(description): not all elements could be read in \(seconds(time)), so there is no certain answer.") }
        }
    }
}

/// Something of the whole machine to wait for.
public struct Condition: Sendable {
    let wait: WaitCondition
    let words: String

    /// Texts match when they contain the given one, whatever the case.
    public static func window(of app: String? = nil, titled title: String? = nil, id: String? = nil) -> Condition {
        .init(wait: .init(.window, app: app, title: title, id: id), words: "a window" + of(app) + (title.map { " \"\($0)\"" } ?? "") + (id.map { " with id \"\($0)\"" } ?? ""))
    }
    public static func app(_ app: String) -> Condition { .init(wait: .init(.app, app: app), words: "\(app) running") }
    /// It happened since the last action of the test.
    public static func event(_ type: EventType, app: String? = nil, titled title: String? = nil) -> Condition {
        .init(wait: .init(.event, app: app, title: title, event: type), words: "the event \(type.rawValue)" + of(app) + (title.map { " \"\($0)\"" } ?? ""))
    }
    /// A connection to the server, or something sent to it, since the last action: a name, `*.name` or an address. Needs `network: true`.
    public static func connection(to host: String) -> Condition { .init(wait: .init(.connection, host: host), words: "a connection to \(host)") }
    /// A question to DNS since the last action. Needs `network: true`.
    public static func lookup(_ name: String) -> Condition { .init(wait: .init(.lookup, host: name), words: "a DNS lookup of \(name)") }
    /// A text on the screen, read by text recognition: for what Accessibility does not show.
    public static func text(_ text: String, in region: Rect? = nil) -> Condition { .init(wait: .init(.text, text: text, region: region), words: "the text \"\(text)\" on the screen") }
    /// The opposite, for windows, applications and texts.
    public static func gone(_ c: Condition) -> Condition {
        var w = c.wait
        w.gone = w.gone == true ? nil : true
        return .init(wait: w, words: "gone: \(c.words)")
    }
    private static func of(_ app: String?) -> String { app.map { " of \($0)" } ?? "" }
}

extension VM {
    /// Waits until it is so; when it does not become so in time, the test ends here.
    public func expect(_ c: Condition, within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            let r = try await wait(c, within)
            guard !r.satisfied else { return }
            var out = "Waited \(seconds(within)) in vain for: \(c.words)."
            if c.wait.kind == .window, let all = r.state?.windows {
                let names = all.filter { ($0.layer == 0 || $0.isFloating) && $0.onScreen != false }.prefix(10).map { w -> String in
                    var t = "\(w.app.name) \"\(w.title ?? "")\""
                    if let id = w.identifier { t += " #\(id)" }
                    return t
                }
                out += "\nOpen windows: " + (names.isEmpty ? "none" : names.joined(separator: ", "))
            }
            if c.wait.kind == .app, let a = r.state?.apps { out += "\nRunning: \(a.map(\.name).joined(separator: ", "))" }
            throw VMTestError(message: out)
        }
    }

    /// Watches for that long, and ends the test as soon as it becomes so.
    public func never(_ c: Condition, for time: Double, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            let r = try await wait(c, time)
            guard r.satisfied else { return }
            let seen = r.found.first.map(Self.told) ?? ""
            throw VMTestError(message: "Should not have happened in \(seconds(time)), but did: \(c.words)." + (seen.isEmpty ? "" : "\n\(seen)"))
        }
    }

    private static func told(_ f: WaitFound) -> String {
        if let e = f.event { return e.line }
        if let w = f.window { return w.line }
        if let c = f.connection { return c.line }
        if let l = f.lookup { return l.line }
        return f.text ?? f.app?.name ?? ""
    }

    private func wait(_ c: Condition, _ time: Double) async throws -> WaitResult {
        let clock = ContinuousClock(), end = clock.now + .seconds(time)
        while true {
            let left = max(0, (end - clock.now) / .seconds(1)), part = min(60, left)
            let r: WaitResult = try await runner.call("vm.wait_for", WaitRequest(conditions: [c.wait], timeout: part, since: since.events, networkSince: since.network), timeout: part + 30).decode()
            if r.satisfied || left <= 60 { return r }
            try Task.checkCancellation()
        }
    }
}
