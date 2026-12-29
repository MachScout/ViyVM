import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyTest

/// `Shared/Samples/viytest` holds ViyTest and its sister in Python to one behavior: `cases.json` says what is on the screen and what a test does, `answers.json`
/// what comes of it. The unit tests of both libraries read them. ViyTest leads: after a change of its rules write the answers anew with
/// `VIY_RECORD_SAMPLES=1 swift test --package-path Host --filter SampleTests`, look at the difference, and teach Python the same.
@Suite struct SampleTests {
    static let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Shared/Samples/viytest").standardizedFileURL
    static let recording = ProcessInfo.processInfo.environment["VIY_RECORD_SAMPLES"] == "1"

    struct Cases: Decodable {
        struct Look: Decodable { var elements: [JSONValue]; var app: Bool?; var truncated: [String]?; var silent: Bool? }
        struct Step: Decodable { var role, subrole, id, name, containing, holds, holds_part: String?; var value: JSONValue?; var index: Int? }
        struct Action: Decodable { var action: String; var text: String?; var append: Bool?; var value: JSONValue?; var to: [Step]?; var within: Double?; var expected: [String: JSONValue]? }
        struct Case: Decodable, CustomTestStringConvertible {
            var name: String; var looks: [Look]; var windows: [WindowInfo]?; var root: String?; var steps: [Step]; var then: Action
            /// What a field shows after each typing.
            var shows: [String]?
            var testDescription: String { name }
        }
        struct Tree: Decodable { var elements: [JSONValue]; var screen: Rect; var windows: [WindowInfo]; var names: [String] }
        struct Lines: Decodable { var elements: [JSONValue]; var windows: [WindowInfo]; var events: [VMEvent]; var connections: [NetworkConnection]; var lookups: [NetworkLookup] }
        struct Condition: Decodable { var language, region, timeZone, time: String?; var everywhere: Bool?; var freeSpace: Int?; var appearance: Appearance?; var accent: AccentColor?; var textSize: TextSize?; var textCorrections, moreContrast, lessMotion, lessTransparency: Bool? }
        var texts: [[String]]; var cases: [Case]; var lines: Lines; var trees: [Tree]
        var conditions: [[Condition]]; var languages: [[String?]]; var condition_steps: [ConditionStep]; var system_changes: [SystemChange]; var results: [ExecResult]
    }
    static let cases = try! JSONDecoder().decode(Cases.self, from: Data(contentsOf: folder.appending(path: "cases.json")))
    static let answers = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: folder.appending(path: "answers.json")))) ?? [:]

    /// Fields that every element has are left out in the file.
    private static func element(_ v: JSONValue) throws -> ElementInfo {
        guard case .object(var o) = v else { throw ViyError(.badRequest, "not an element") }
        o.merge(["states": .array([]), "actions": .array([])]) { old, _ in old }
        return try JSONValue.object(o).decode()
    }
    private static func criteria(_ s: Cases.Step) -> Criteria {
        Criteria(role: s.role.map(Role.init(rawValue:)), subrole: s.subrole, id: s.id, name: s.name.map { .whole($0) } ?? s.containing.map { .part($0) }, value: s.value.map(ElementValue.init),
                 holds: s.holds.map { .whole($0) } ?? s.holds_part.map { .part($0) }, index: s.index)
    }
    private static func expectation(_ all: [String: JSONValue]) throws -> ElementExpectation {
        switch all.first {
        case ("exists", let v)?: v.bool == true ? .exists : .gone
        case ("enabled", let v)?: v.bool == true ? .enabled : .disabled
        case ("focused", _)?: .focused
        case ("selected", _)?: .selected
        case ("value", let v)?: .value(ElementValue(v))
        case ("value_containing", let v)?: .value(containing: v.string ?? "")
        default: throw ViyError(.badRequest, "not an expectation")
        }
    }

    /// What is told, and what the runner was asked to do.
    static func answer(_ c: Cases.Case) async throws -> JSONValue {
        let f = FakeRunner()
        f.lists = try c.looks.map { l in
            let app = AppInfo(pid: 5, name: "TextEdit", bundleID: "com.apple.TextEdit")
            return ElementList(elements: try l.elements.map(element), app: l.app == false ? nil : app, truncated: l.truncated ?? [], unresponsive: l.silent == true ? [app] : [])
        }
        f.windows = c.windows ?? []
        if var left = c.shows { f.onType = { _ in left.removeFirst() } }
        let vm = f.vm, root: Place.Root = switch c.root { case "menu_bar": .menuBar("TextEdit"); case "screen": .screen; default: .app("TextEdit") }
        func place(_ steps: [Cases.Step]) -> Element { Element(place: Place(vm: vm, root: root, steps: steps.map(criteria))) }
        let e = place(c.steps), a = c.then, within = a.within ?? 5
        var out: [String: JSONValue] = [:]
        do {
            switch a.action {
            case "info": out["found"] = .string(try await e.info(within: within).ref)
            case "all": out["found"] = .array(try await e.all().map { .string($0.ref) })
            case "click": try await e.click(within: within)
            case "double_click": try await e.doubleClick(within: within)
            case "right_click": try await e.rightClick(within: within)
            case "drag": try await e.drag(to: place(a.to!), within: within)
            case "type": try await e.type(a.text!, append: a.append ?? false, within: within)
            case "paste": try await e.paste(a.text!, append: a.append ?? false, within: within)
            case "press": try await e.press(within: within)
            case "set": try await e.set(ElementValue(a.value!), within: within)
            case "expect": out["found"] = try await e.expect(expectation(a.expected!), within: within).map { .string($0.ref) } ?? .null
            case "never": try await e.never(expectation(a.expected!), for: within)
            default: throw ViyError(.badRequest, "unknown action \(a.action)")
            }
        } catch let e as VMTestError { out["error"] = .string(e.message) }
        let looks = ["vm.elements", "vm.state", "vm.events"]
        out["calls"] = .array(f.calls.filter { !looks.contains($0.0) }.map { .array([.string($0.0), $0.1]) })
        return .object(out)
    }

    /// What a command left, as a test gets it.
    static func result(_ r: ExecResult) -> JSONValue {
        let r = r.ran
        return .array([.int(Int64(r.status)), .string(r.output), .string(r.errors), .bool(r.timedOut), r.asked.map(JSONValue.string) ?? .null, r.hint.map(JSONValue.string) ?? .null])
    }

    static func texts() -> JSONValue {
        .array(cases.texts.map { t in .array([.bool(TextMatch.whole(t[1]).fits(t[0])), .bool(TextMatch.part(t[1]).fits(t[0])), .bool(AppInfo(pid: 1, name: t[0]).isCalled(t[1]))]) })
    }

    static func lines() throws -> JSONValue {
        let l = cases.lines, elements = try l.elements.map(element)
        return .object(["elements": .array(elements.map { .string($0.line) }), "brief": .array(elements.map { .string($0.brief) }), "windows": .array(l.windows.map { .string($0.line) }), "events": .array(l.events.map { .string($0.line) }),
                        "connections": .array(l.connections.map { .string($0.line) }), "lookups": .array(l.lookups.map { .string($0.line) })])
    }

    /// Of every element: its label, where it is clicked, whether its menu hides it, and what covers it; and what is found by each name.
    static func tree(_ t: Cases.Tree) throws -> JSONValue {
        let tree = Tree(try t.elements.map(element).labelled())
        let all: [JSONValue] = tree.elements.indices.map { i in
            let e = tree.elements[i], around = tree.around(i), p = e.visiblePoint(in: around, on: t.screen)
            return .array([e.label.map(JSONValue.string) ?? .null, p.map { .array([.double($0.x), .double($0.y)]) } ?? .null, .bool(tree.hiddenInMenu(i) != nil),
                           p.flatMap { Element.cover(at: $0, .init(info: e, around: around), t.windows) }.map(JSONValue.string) ?? .null])
        }
        func found(_ c: Criteria) -> JSONValue {
            switch tree.find([c]) {
            case .one(let i): .int(Int64(i))
            case .many(_, let all): .array(all.map { .int(Int64($0)) })
            case .none: .null
            }
        }
        return .object(["elements": .array(all), "names": .array(t.names.flatMap { [found(Criteria(name: .whole($0))), found(Criteria(name: .part($0))), found(Criteria(role: .row, holds: .part($0))), found(Criteria(role: .window, holds: .whole($0)))] })])
    }

    /// The words that the libraries share with ViyVM. A new one has to come to Python too.
    static func words() -> JSONValue {
        func all(_ s: [String]) -> JSONValue { .array(s.map(JSONValue.string)) }
        let nouns: [Role] = [.button, .window, .sheet, .textField, .secureTextField, .textArea, .checkBox, .radioButton, .popUpButton, .menuItem, .text, .row, .group, .link, "Slider"]
        return .object(["events": all(EventType.allCases.map(\.rawValue)), "presets": all(NetworkPreset.allCases.map(\.rawValue)), "dns": all(DNSRule.Answer.allCases.map(\.rawValue)),
                        "permissions": .object(Dictionary(uniqueKeysWithValues: PermissionKind.allCases.map { ($0.rawValue, .string($0.words)) })), "systems": .array(PermissionRequest.systems.map { .int(Int64($0)) }),
                        "nouns": .object(Dictionary(uniqueKeysWithValues: nouns.map { ($0.rawValue, all([Noun($0).one, Noun($0).many])) })),
                        "areas": .array(SystemArea.all.map { .string($0.rawValue) }), "conditions": all(ConditionName.allCases.map(\.rawValue)),
                        "appearances": all(Appearance.allCases.map(\.rawValue)), "accents": all(AccentColor.allCases.map(\.rawValue)), "text_sizes": all(TextSize.allCases.map(\.rawValue)),
                        // Everything that an element can be looked for by.
                        "marks": all(Mirror(reflecting: Criteria()).children.map { $0.label! }.sorted())])
    }

    /// What the runner is asked for, and the words that name a saved desktop: ViyTest and viytest share it when they are equal.
    static func conditions(_ all: [Cases.Condition]) throws -> JSONValue {
        let made = all.map { c -> VMCondition in
            if let v = c.language { return .language(v, everywhere: c.everywhere ?? false) }
            if let v = c.region { return .region(v, everywhere: c.everywhere ?? false) }
            if let v = c.timeZone { return .timeZone(v) }
            if let v = c.time { return .time(v) }
            if let v = c.freeSpace { return .freeSpace(megabytes: v) }
            if let v = c.appearance { return .appearance(v) }
            if let v = c.accent { return .accent(v) }
            if let v = c.textSize { return .textSize(v) }
            if let v = c.textCorrections { return .textCorrections(v) }
            if let v = c.moreContrast { return .moreContrast(v) }
            if let v = c.lessMotion { return .lessMotion(v) }
            return .lessTransparency(c.lessTransparency!)
        }
        let change = VMCondition.together(made)
        do { if !made.isEmpty { try change.check() } } catch let e as ViyError { return .object(["error": .string("\(e.message) \(e.hint ?? "")")]) }
        return .object(["names": .array(made.map { .string("\($0)") }), "change": try JSONValue(encoding: change)])
    }
    static func language(_ l: [String?]) throws -> JSONValue {
        do { return try JSONValue(encoding: LanguageTag.arguments(language: l[0], region: l[1])) } catch let e as ViyError { return .object(["error": .string("\(e.message) \(e.hint ?? "")")]) }
    }

    @Test func theAnswersAreStillTheSame() async throws {
        var now: [String: JSONValue] = ["texts": Self.texts(), "words": Self.words(), "lines": try Self.lines(), "trees": .array(try Self.cases.trees.map(Self.tree)),
                                      "conditions": .array(try Self.cases.conditions.map(Self.conditions)), "languages": .array(try Self.cases.languages.map(Self.language)),
                                      "condition_steps": .array(Self.cases.condition_steps.map { .string($0.line) }), "system_changes": .array(Self.cases.system_changes.map { .string($0.line) }), "results": .array(Self.cases.results.map(Self.result))]
        now["cases"] = .object(try await withThrowingTaskGroup(of: (String, JSONValue).self) { group in
            for c in Self.cases.cases { group.addTask { (c.name, try await Self.answer(c)) } }
            return try await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        })
        if Self.recording {
            let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            // A line for each answer, so that a difference can be read.
            func lines(_ v: JSONValue) throws -> String {
                switch v {
                case .object(let o): "{\n" + (try o.sorted { $0.key < $1.key }.map { "  " + (try String(decoding: e.encode($0.key), as: UTF8.self)) + ": " + (try String(decoding: e.encode($0.value), as: UTF8.self)) }.joined(separator: ",\n")) + "\n }"
                case .array(let a): "[\n" + (try a.map { "  " + (try String(decoding: e.encode($0), as: UTF8.self)) }.joined(separator: ",\n")) + "\n ]"
                default: try String(decoding: e.encode(v), as: UTF8.self)
                }
            }
            let text = "{\n" + (try now.sorted { $0.key < $1.key }.map { " \"\($0.key)\": " + (try lines($0.value)) }.joined(separator: ",\n")) + "\n}\n"
            try Data(text.utf8).write(to: Self.folder.appending(path: "answers.json"))
            return
        }
        // Through JSON, where 120.0 is 120.
        now = try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(now))
        for key in now.keys.sorted() where key != "cases" && now[key] != Self.answers[key] { Issue.record("\(key) changed: see the head of SampleTests.swift") }
        for c in Self.cases.cases {
            let a = now["cases"]?[c.name], b = Self.answers["cases"]?[c.name]
            #expect(a == b, "\(c.name) changed: see the head of SampleTests.swift")
        }
    }
}
