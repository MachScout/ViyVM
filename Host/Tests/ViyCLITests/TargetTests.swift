import ArgumentParser
import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import viy

private func input(_ words: String...) throws -> [InputAction] { try #require(try Viy.parseAsRoot(["input", "vm"] + words) as? Input).parsed() }
private func act(_ words: [String]) throws -> (target: ElementTarget, action: ElementAction, value: JSONValue?) { try #require(try Viy.parseAsRoot(["act", "vm"] + words) as? Act).parsed() }
private func element(_ ref: String, _ role: String, _ name: String? = nil, depth: Int = 0, id: String? = nil, value: JSONValue? = nil, actions: [String] = []) -> ElementInfo {
    ElementInfo(ref: ref, depth: depth, role: role, name: name, identifier: id, value: value, actions: actions)
}

@Suite struct TargetWordTests {
    @Test func clicksByMarks() throws {
        #expect(try input("click", "Save", "--role", "Button") == [.clickElement(.init(role: "Button", name: "Save"))])
        #expect(try input("click", "--name", "Save", "--scope", "screen") == [.clickElement(.init(name: "Save", scope: .screen))])
        #expect(try input("double", "--id", "row-3") == [.clickElement(.init(id: "row-3"), count: 2)])
        #expect(try input("right", "--role", "Row", "--value", "notes") == [.clickElement(.init(role: "Row", value: "notes"), button: .right)])
        #expect(try input("move", "--ref", "e1a-2") == [.moveTo(.init(ref: "e1a-2"))])
        #expect(try input("double", "Notes") == [.clickElement(.init(name: "Notes"), count: 2)])
        #expect(try input("click", "Format", "--scope", "menu_bar") == [.clickElement(.init(name: "Format", scope: .menuBar))])
        // Beside an option a number can only be a name.
        #expect(try input("click", "7", "--role", "Button") == [.clickElement(.init(role: "Button", name: "7"))])
    }

    @Test(arguments: [["click", "1", "2", "--role", "Button"], ["click", "Save", "--name", "Open"], ["click", "Save", "--ref", "e1"], ["click", "--ref", "e1", "--role", "Button"],
                      ["click", "--scope", "screen"], ["click", "--name", "a", "--scope", "moon"], ["type", "x", "--name", "Field"], ["paste", "x", "--name", "Field"], ["paste"], ["choose-file", "a", "b"], ["double", "5"], ["move"], ["--actions", "[]", "--name", "x"]])
    func badTargetsAreExplained(words: [String]) {
        #expect { try (Viy.parseAsRoot(["input", "vm"] + words) as? Input)?.parsed() } throws: { ($0 as? ViyError)?.code == .badRequest }
    }

    @Test func pastesAndAnswersPanels() throws {
        #expect(try input("paste", "Grüße, 世界") == [.paste("Grüße, 世界")])
        #expect(try input("choose-file", "~/a b.json") == [.chooseFile(path: "~/a b.json")])
    }

    @Test func actsByRefAsBefore() throws {
        #expect(try act(["e1a-12", "press"]) == (.init(ref: "e1a-12"), .press, nil))
        #expect(try act(["e1a-12", "set_value", "Hello"]) == (.init(ref: "e1a-12"), .setValue, .string("Hello")))
        #expect(try act(["e1a-12", "set_value", "1", "--number"]) == (.init(ref: "e1a-12"), .setValue, .int(1)))
    }

    @Test func actsByMarks() throws {
        #expect(try act(["--role", "CheckBox", "--name", "Block", "press"]) == (.init(role: "CheckBox", name: "Block"), .press, nil))
        #expect(try act(["press", "--ref", "e1"]) == (.init(ref: "e1"), .press, nil))
        // --value is what it has, the last word what it gets.
        #expect(try act(["--value", "old", "set_value", "new"]) == (.init(value: "old"), .setValue, .string("new")))
    }

    @Test(arguments: [[], ["press"], ["e1"], ["e1", "fly"], ["e1", "press", "x"], ["e1", "set_value"], ["e1", "set_value", "a", "b"], ["e1", "set_value", "a", "--number"],
                      ["--name", "x"], ["--name", "x", "fly"], ["e1", "press", "--name", "x"], ["--scope", "screen", "press"]])
    func badActsAreExplained(words: [String]) {
        #expect { try act(words) } throws: { ($0 as? ViyError)?.code == .badRequest }
    }
}

@Suite struct TargetSearchTests {
    private let all = [
        element("w", "Window", "Block"), element("g", "Group", depth: 1),
        element("c", "CheckBox", "Block", depth: 2, id: "block", value: .int(0), actions: ["press"]), element("l", "StaticText", depth: 3, value: .string("Block")),
        element("a", "Button", "Block all", depth: 1, actions: ["press"]), element("t", "StaticText", depth: 1, value: .string("Rules")),
    ]
    private func found(_ t: ElementTarget, parts: Bool = true) -> [String] {
        let tree = ElementTree(all)
        return t.matches(in: tree, parts: parts, placed: false).map { tree.elements[$0].ref }
    }

    @Test func theWholeNameCountsFirst() {
        #expect(found(.init(name: "block")) == ["c"])
        #expect(found(.init(name: "Block a")) == ["a"] && found(.init(name: "Block a"), parts: false) == [])
        #expect(found(.init(name: "Rules")) == ["t"])
        #expect(found(.init(role: "AXButton")) == ["a"] && found(.init(id: "block")) == ["c"] && found(.init(id: "bloc")) == [] && found(.init(role: "CheckBox", value: "0")) == ["c"])
    }

    @Test func aFilterShowsParts() {
        let list = ElementList(elements: all)
        #expect(list.only(.init(name: "block")).elements.map(\.ref) == ["w", "c", "l", "a"])
        #expect(list.only(.init(role: "button")).truncated == [])
        let two = list.only(.init(name: "block"), limit: 2)
        #expect(two.elements.map(\.ref) == ["w", "c"] && two.truncated == ["limit"])
    }

    /// Older guest tools don't tell labels, so they are made here.
    @Test func aControlWithoutANameIsKnownByTheTextBesideIt() throws {
        let line = ElementList(elements: [ElementInfo(ref: "c", depth: 0, role: "CheckBox", value: .int(0), frame: Rect(x: 10, y: 10, width: 16, height: 16)),
                                          ElementInfo(ref: "t", depth: 0, role: "StaticText", value: .string("Allow DNS"), frame: Rect(x: 32, y: 10, width: 80, height: 16))])
        #expect(line.only(.init(role: "CheckBox", name: "allow dns")).elements.map(\.ref) == ["c"])
        #expect(try ElementSearch(limit: 0) { _ in line }.find(.init(role: "CheckBox", name: "Allow DNS")) == "c")
    }

    @Test func aRowTakesItsPart() throws {
        func row(_ n: Int, _ text: String) -> [ElementInfo] { [element("r\(n)", "Row"), element("t\(n)", "StaticText", depth: 1, value: .string(text)), element("b\(n)", "Button", "list", depth: 1, actions: ["press"])] }
        let list = ElementList(elements: row(1, "curl") + row(2, "curl-b"))
        #expect(list.only(.init(row: "curl-b")).elements.map(\.ref) == ["r2", "t2", "b2"] && list.only(.init(role: "Button", row: "curl")).elements.map(\.ref) == ["b1"])
        #expect(try ElementSearch(limit: 0) { _ in list }.find(.init(name: "list", row: "curl")) == "b1")
        let none = try #require(throws: ViyError.self) { try ElementSearch(limit: 0) { _ in list }.find(.init(name: "list", row: "wget")) }
        #expect(none.message.contains("no row") && none.message.contains("There are: Row with \"curl\", Row with \"curl-b\""))
        #expect(try act(["--row", "curl", "--name", "list", "press"]).target == .init(name: "list", row: "curl"))
        #expect(throws: ViyError.self) { try act(["--ref", "e1", "--row", "curl", "press"]) }
    }

    @Test func aFilterLooksAboveTheWindowToo() {
        var list = ElementList(elements: all); list.floating = [ElementList(elements: [element("m", "MenuItem", "Copy")]), ElementList(elements: [element("x", "Button", "Block")])]
        let some = list.only(.init(role: "Button"))
        #expect(some.all.map(\.ref) == ["a", "x"] && some.floating?.count == 1)
        #expect(list.only(.init(role: "Table")).floating == nil)
    }

    @Test func itWaitsForTheElement() throws {
        var looks = 0
        let search = ElementSearch(limit: 5, pause: 0.01) { r in
            looks += 1; #expect(r.scope == .screen && r.identified == true)
            if looks == 1 { throw ViyError(.windowNotFound, "no window") }
            return ElementList(elements: looks < 4 ? [] : all)
        }
        #expect(try search.find(.init(id: "block", scope: .screen)) == "c" && looks == 4)
        #expect(try ElementSearch { _ in throw ViyError(.internalError, "not needed") }.find(.init(ref: "e9")) == "e9")
    }

    @Test func candidatesAreTold() throws {
        let search = ElementSearch(limit: 0.05, several: 0, partsAfter: 0, pause: 0.01) { _ in ElementList(elements: all) }
        let two = try #require(throws: ViyError.self) { try search.find(.init(role: "StaticText")) }
        #expect(two.code == .elementAmbiguous && two.message.contains("\nl StaticText = \"Block\" in Window \"Block\"\nt StaticText = \"Rules\" in Window \"Block\""))
        #expect(Failure.text(two).split(separator: "\n").last == "viy: 2 elements fit StaticText, and nothing was done. Add --role, --id, --value, --row or --scope, or give the --ref of one.")
        let none = try #require(throws: ViyError.self) { try search.find(.init(role: "CheckBox", name: "Allow")) }
        #expect(none.code == .elementNotFound && none.message.contains("There are: CheckBox \"Block\" #block") && none.hint?.contains("--scope screen") == true)
    }

    @Test func otherErrorsEndItAtOnce() {
        #expect { try ElementSearch { _ in throw ViyError(.accessibilityNotGranted, "no") }.find(.init(name: "x")) } throws: { ($0 as? ViyError)?.code == .accessibilityNotGranted }
    }
}
