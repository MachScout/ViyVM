import Foundation
import ViyProtocol

/// Turns what somebody expects into steps, and looks whether it is so in the VM right now: a test that is wrong from the beginning helps nobody.
public enum ExpectationCheck {
    /// Method, parameters and seconds, as clients of a VM ask.
    public typealias Call = (String, JSONValue, Double) throws -> JSONValue
    /// Seconds that something may still take to become so.
    static let patience = 3.0
    /// Marks requests that belong to no work, so that a test made later leaves them out.
    static let mark = "check"

    /// Without `call` the VM is off, and nothing is looked at.
    public static func steps(_ all: [TestExpectation], _ call: Call?) throws -> [TestStep] {
        var out: [TestStep] = [], wrong: [String] = []
        for e in all {
            try e.check()
            let (check, why) = try call.map { try look(e, $0) } ?? (plain(e), nil)
            if let why { wrong.append(why) }
            let changes = [e.value?.string, e.element?.value, e.window, e.text, e.output, e.file].contains { $0.map(Changing.has) == true }
            out.append(TestStep(.expect(check), note: changes ? Changing.note : nil))
        }
        guard wrong.isEmpty else {
            throw ViyError(.badRequest, (wrong.count == 1 ? "This is not so in the VM now, and no test was made:" : "These are not so in the VM now, and no test was made:") + "\n" + wrong.map { "- " + $0 }.joined(separator: "\n"),
                           hint: "Say what is so, or bring the VM there first.")
        }
        return out
    }

    /// As it was said.
    private static func plain(_ e: TestExpectation) -> TestCheck {
        let gone = e.gone == true
        if let t = e.element { return .element(TestPlace(t, app: nil), gone ? .gone : e.value.map { .value($0) } ?? t.value.map { .containing($0) } ?? .exists) }
        if let w = e.window { return .window(app: nil, title: w, id: nil, gone: gone) }
        if let a = e.app { return .app(a, gone ? .gone : .running) }
        if let t = e.text { return .text(t, in: nil, gone: gone) }
        if let f = e.file { return .file(f, gone: gone) }
        return .command(e.command ?? "", output: e.output)
    }

    private static func look(_ e: TestExpectation, _ call: Call) throws -> (TestCheck, wrong: String?) {
        func ask<T: Decodable>(_ method: String, _ r: some Encodable, _ seconds: Double = 30) throws -> T {
            guard case .object(var o) = try JSONValue(encoding: r) else { throw ViyError(.internalError, "No parameters for \(method).") }
            o[mark] = .bool(true)
            return try call(method, .object(o), seconds).decode()
        }
        func wait(_ c: WaitCondition) throws -> WaitResult { try ask("vm.wait_for", WaitRequest(conditions: [c], timeout: patience), patience + 30) }
        let plain = plain(e), gone = e.gone == true

        if let t = e.element {
            func condition(_ value: String?) -> WaitCondition { WaitCondition(.element, gone: gone ? true : nil, role: t.role, name: t.name, value: value, id: t.id, row: t.row, scope: t.scope) }
            let r = try wait(condition(t.value ?? e.value?.string.flatMap { $0.isEmpty ? nil : $0 }))
            guard r.satisfied else {
                if gone { return (plain, "\(t.words) is still there") }
                let other = t.value == nil && e.value == nil ? nil : try wait(condition(nil)).found.first?.element
                return (plain, other.map { "\(t.words) is there, but it is \($0.line)" } ?? "there is no \(t.words)" + (t.scope == nil ? " in the front window; scope screen looks everywhere" : ""))
            }
            guard !gone, let found = r.found.first?.element else { return (plain, nil) }
            if let v = e.value, !same(v, found.value) { return (plain, "\(t.words) has not this value: it is \(found.line). For a part of it use value inside of element") }
            var place: TestPlace?
            let status: VMStatus = try ask("vm.state", JSONValue.object([:]))
            for scope in [t.scope, .screen] where place == nil {
                let list: ElementList = try ask("vm.elements", ElementsRequest(scope: scope, identified: true, limit: 5000, seconds: 5), 60)
                place = list.labelled().hit(ref: found.ref, status.windows ?? []).map(TestPlace.init)
            }
            guard let place else { return (plain, nil) }
            // The text of a label is its name too, and once is enough.
            let named = place.role == "StaticText" && place.name != nil
            return (.element(place, named ? .exists : e.value.map { .value($0) } ?? t.value.map { .containing($0) } ?? .exists), nil)
        }
        if let title = e.window {
            let r = try wait(WaitCondition(.window, gone: gone ? true : nil, title: title))
            guard r.satisfied else {
                let there = (r.state?.windows ?? []).filter { $0.layer == 0 && $0.onScreen != false }.compactMap(\.title).filter { !$0.isEmpty }
                return (plain, gone ? "the window \"\(title)\" is still there" : "there is no window \"\(title)\"; there are: \(there.isEmpty ? "none with a title" : there.map { "\"\($0)\"" }.joined(separator: ", "))")
            }
            return (.window(app: gone ? nil : r.found.first?.window?.app.name, title: title, id: nil, gone: gone), nil)
        }
        if let app = e.app { return (plain, try wait(WaitCondition(.app, gone: gone ? true : nil, app: app)).satisfied ? nil : "\(app) \(gone ? "still runs" : "does not run")") }
        if let text = e.text { return (plain, try wait(WaitCondition(.text, gone: gone ? true : nil, text: text)).satisfied ? nil : "the text \"\(text)\" is \(gone ? "still" : "not") on the screen") }
        if let file = e.file {
            let r: ExecResult = try ask("vm.exec", ExecRequest(shell: "test -e \(ShellLine.quoted(file))"))
            return (plain, (r.status == 0) == !gone ? nil : "\(file) \(gone ? "is still there" : "is not there")")
        }
        let r: ExecResult = try ask("vm.exec", ExecRequest(shell: e.command, timeout: 30), 50)
        guard r.status == 0, !r.timedOut else { return (plain, "\(e.command ?? "") \(r.timedOut ? "does not end" : "ends with \(r.status)")" + told(r.errors)) }
        if let part = e.output, !r.output.contains(part) { return (plain, "\(e.command ?? "") does not write \"\(part)\"" + told(r.output)) }
        return (plain, nil)
    }

    private static func told(_ s: String) -> String { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? "; it writes nothing" : "; it writes: \(t.prefix(300))" }

    /// Checkboxes tell 0 and 1.
    private static func same(_ a: JSONValue, _ b: JSONValue?) -> Bool {
        func number(_ v: JSONValue?) -> Double? { switch v { case .int(let n)?: Double(n); case .double(let n)?: n; case .bool(let b)?: b ? 1 : 0; default: nil } }
        if let s = a.string { return s == b?.string ?? "" }
        return number(a) != nil && number(a) == number(b)
    }
}
