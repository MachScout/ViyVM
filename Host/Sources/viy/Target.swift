import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

/// What is known about an element, the same words for `input`, `act` and `elements`.
struct Marks: ParsableArguments {
    @Option(help: "Role of the element, such as Button, CheckBox or MenuItem.") var role: String?
    @Option(help: "Its name or label: the whole, or a part of it.") var name: String?
    @Option(help: "Its identifier, all of it: what stands after # in a line of viy elements.") var id: String?
    @Option(help: "Part of the value it has now.") var value: String?
    @Option(help: "A text in its row of a table or list, the whole or a part of it. Alone: the row itself.") var row: String?

    var target: ElementTarget { ElementTarget(role: role, name: name, value: value, id: id, row: row) }
    var isEmpty: Bool { target == ElementTarget() }
}

struct TargetOptions: ParsableArguments {
    @OptionGroup var marks: Marks
    @Option(help: "Where to look: front, focused, menu_bar or screen. Without it in the focused window and what lies above it.") var scope: String?
    @Option(help: "Ref of the element, instead of all that.") var ref: String?
    var isEmpty: Bool { marks.isEmpty && scope == nil && ref == nil }

    /// Nil when nothing was said. `word` is a name given without an option.
    func target(_ word: String? = nil) throws -> ElementTarget? {
        var t = marks.target
        if let word {
            guard t.name == nil, ref == nil else { throw ViyError(.badRequest, "The element is named twice: \"\(word)\" and \(ref ?? "\"\(t.name!)\"").") }
            t.name = word
        }
        t.scope = try scope.map(ElementsRequest.Scope.init(word:)); t.ref = ref
        if t == ElementTarget() { return nil }
        guard ref == nil || t == ElementTarget(ref: ref) else { throw ViyError(.badRequest, "--ref names one element already.", hint: "Leave out --role, --name, --id, --value, --row and --scope.") }
        guard ref != nil || word != nil || !marks.isEmpty else { throw ViyError(.badRequest, "--scope only says where to look.", hint: "Name the element too, by --name, --role, --id, --value or --row.") }
        return t
    }
}

extension ElementsRequest.Scope {
    init(word: String) throws {
        guard let v = Self(rawValue: word) else { throw ViyError(.badRequest, "Unknown scope \"\(word)\".", hint: "One of: " + Self.allCases.map(\.rawValue).joined(separator: ", ")) }
        self = v
    }
}

extension ElementTarget {
    /// All that `viy elements` shows for these marks: a part of the name is enough. An action chooses by stricter rules, see `matches`.
    func filter(_ all: [ElementInfo]) -> [ElementInfo] {
        (row.map(ElementTree(all).inRows) ?? all).filter { e in fits(e) && (name == nil || [e.name, e.label, e.role == "StaticText" ? e.value?.string : nil].contains { Self.has($0, name!) }) }
    }
}

extension ElementList {
    /// Only what fits, everywhere in the list. `limit` counts what is left.
    func only(_ t: ElementTarget, limit: Int? = nil) -> ElementList {
        var left = limit ?? .max, cut = false
        func part(_ l: ElementList) -> ElementList {
            var l = l
            let found = t.filter(l.elements)
            l.elements = Array(found.prefix(left)); left -= l.elements.count; cut = cut || found.count > l.elements.count
            l.floating = l.floating?.map(part).filter { !$0.elements.isEmpty || !$0.truncated.isEmpty || !$0.unresponsive.isEmpty }
            if l.floating?.isEmpty == true { l.floating = nil }
            return l
        }
        var out = part(labelled())
        if cut, !out.truncated.contains("limit") { out.truncated.append("limit") }
        return out
    }
}

/// Finds the one element for `viy act`. It waits as a click does, but only until the element is there.
struct ElementSearch {
    var limit = 5.0, several = 0.5, partsAfter = 1.0, pause = 0.2
    /// To tell in which window each of several is.
    var windows: () -> [WindowInfo] = { [] }
    /// Reads the elements of a scope.
    let read: (ElementsRequest) throws -> ElementList

    func find(_ t: ElementTarget) throws -> String {
        if let ref = t.ref { return ref }
        let began = ContinuousClock.now
        func passed() -> Double { began.duration(to: .now) / .seconds(1) }
        var severalSince: Double?
        while true {
            let looked = passed(), why: String
            var near: [String] = [], hints: [String] = []
            do {
                let list = try read(ElementsRequest(scope: t.scope, identified: t.id == nil ? nil : true, limit: 5000, seconds: 3)).labelled(), tree = ElementTree(list.all)
                // Accessibility also presses the items of a closed menu, which have no place on the screen.
                let found = t.matches(in: tree, parts: looked >= partsAfter, placed: false)
                if found.count == 1 { return tree.elements[found[0]].ref }
                if found.count > 1 {
                    severalSince = severalSince ?? looked
                    if looked - severalSince! >= several || looked >= limit {
                        throw ViyError(.elementAmbiguous, "\(found.count) elements fit \(t.words), and nothing was done:\n" + tree.told(found, windows()),
                                       hint: "Add --role, --id, --value, --row or --scope, or give the --ref of one.")
                    }
                } else { severalSince = nil }
                let missing = t.missing(in: tree, placed: false)
                near = missing.near; hints = missing.hint.map { [$0] } ?? []
                why = missing.why + (list.truncated.isEmpty && list.unresponsive.isEmpty ? "" : ", but not all of them could be read")
            } catch let e as ViyError where [.timeout, .guestNotConnected, .windowNotFound].contains(e.code) { severalSince = nil; why = e.message }
            guard passed() < limit else {
                if t.scope == nil { hints.append("Only the focused window and what lies above it were searched; --scope screen looks everywhere.") }
                throw ViyError(.elementNotFound, "\(t.words): \(why) after \(Int(limit.rounded())) s." + (near.isEmpty ? "" : "\nThere are: " + near.joined(separator: ", ")),
                               hint: hints.isEmpty ? nil : hints.joined(separator: " "))
            }
            // A slow application is not asked all the time.
            Thread.sleep(forTimeInterval: min(max(pause, min(0.5, passed() - looked)), max(0.01, limit - passed())))
        }
    }
}
