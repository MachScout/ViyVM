import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct Elements: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the interface elements of the VM (needs Accessibility in the guest).",
        discussion: """
        Without options it reads the focused window. --role, --name, --id, --value and --row leave only the elements that fit:
          viy elements vm --role CheckBox
          viy elements vm --row "curl"
          viy elements vm --scope screen --name "Save"

        The ref at the start of a line is for --ref of viy act and viy input. To click or to press something that is known by \
        its name or role, no list is needed: see viy input --help and viy act --help.
        """)
    @Argument var vm: String
    @OptionGroup var marks: Marks
    @Option(help: "front, focused, menu_bar or screen.") var scope: String?
    @Option(help: "Id of a window, as printed by: viy state") var window: String?
    @Option(help: "Only this element and what is inside it.") var ref: String?
    @Option(help: "All windows of this application, by name or bundle identifier.") var app: String?
    @Flag(help: "Also groups that have only an identifier.") var ids = false
    @Option(help: "How deep to go.") var depth: Int?
    @Option(help: "At most this many elements; with --role, --name, --id, --value or --row, of those that fit.") var limit: Int?
    @Option(help: "At most this long.") var seconds: Double?
    @OptionGroup var common: Common

    func run() throws {
        let few = !marks.isEmpty
        guard limit.map({ $0 > 0 }) ?? true else { throw ViyError(.badRequest, "--limit has to be 1 or more.") }
        let request = ElementsRequest(scope: try scope.map(ElementsRequest.Scope.init(word:)), window: window, ref: ref, app: app, identified: ids || marks.id != nil ? true : nil, depth: depth, limit: few ? 5000 : limit, seconds: seconds)
        var list: ElementList = try VMClient(home: common.home, vm: vm).call("vm.elements", request, timeout: 60).result.decode()
        if few { list = list.only(marks.target, limit: limit) }
        if common.json { return Output.json(list) }
        list.lines.forEach { print($0) }
        // Not in the list itself, where a script would take it for an element.
        if few, list.all.isEmpty { FileHandle.standardError.write(Data("viy: no element fits \(marks.target.words)\n".utf8)) }
    }
}

struct Act: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Act on an interface element of the VM.",
        discussion: """
        Examples:
          viy act vm --role CheckBox --name "Block" press
          viy act vm --id search set_value "Hello"
          viy act vm e1a-12 press            viy act vm e1a-12 set_value 1 --number

        Without a ref exactly one element has to fit. It waits up to 5 seconds until the element is there; if several fit, \
        nothing is done and the answer lists them. --value is what the element has now, not the new value.
        """)
    @Argument var vm: String
    @Argument(help: "Ref of the element, unless options name it; then press, set_value, focus, scroll_to_visible or show_menu; for set_value the new value.") var words: [String] = []
    @OptionGroup var options: TargetOptions
    @Flag(help: "The value is a number, as sliders and checkboxes take.") var number = false
    @OptionGroup var common: Common

    func parsed() throws -> (target: ElementTarget, action: ElementAction, value: JSONValue?) {
        var rest = words[...]
        let named = try options.target()
        // A ref in front, as before there were options.
        if named != nil, rest.count > 1, ElementAction(rawValue: rest[0]) == nil, ElementAction(rawValue: rest[1]) != nil {
            throw ViyError(.badRequest, "Name the element either by the ref \(rest[0]) or by options.")
        }
        guard let target = named ?? rest.popFirst().map({ ElementTarget(ref: $0) }) else { throw ViyError(.badRequest, "Say which element, and what to do with it.", hint: "See: viy act --help") }
        let actions = "One of: " + ElementAction.allCases.map(\.rawValue).joined(separator: ", ")
        guard let word = rest.popFirst() else {
            // `viy act vm press`: the word that was taken for a ref.
            if let ref = target.ref, ElementAction(rawValue: ref) != nil { throw ViyError(.badRequest, "Say which element to \(ref).", hint: "Give its ref before the action, or --role, --name, --id, --value or --row.") }
            throw ViyError(.badRequest, "Say what to do with the element.", hint: actions)
        }
        guard let action = ElementAction(rawValue: word) else { throw ViyError(.badRequest, "Unknown action \"\(word)\".", hint: actions) }
        let value = rest.popFirst()
        guard rest.isEmpty else { throw ViyError(.badRequest, "Too many words: \(rest.joined(separator: " "))", hint: "Put a value of several words in quotes.") }
        guard (action == .setValue) == (value != nil) else { throw ViyError(.badRequest, action == .setValue ? "set_value needs a value." : "Only set_value takes a value.") }
        guard number, let value else { return (target, action, value.map(JSONValue.string)) }
        guard let d = Double(value), d.isFinite else { throw ViyError(.badRequest, "\"\(value)\" is not a number.") }
        return (target, action, Int64(value).map(JSONValue.int) ?? .double(d))
    }

    func run() throws {
        let (target, action, value) = try parsed(), client = try VMClient(home: common.home, vm: vm)
        let windows = { (try? client.call("vm.state", ["all": true]).result.decode() as VMStatus)?.windows ?? [] }
        let ref = try ElementSearch(windows: windows) { try client.call("vm.elements", $0, timeout: 60).result.decode() }.find(target)
        let r: ElementActionResult = try client.call("vm.element_action", ElementActionRequest(ref: ref, action: action, value: value), timeout: 60).result.decode()
        if common.json { return Output.json(r) }
        print(r.outcome.rawValue)
        if let e = r.element { print(e.line) }
    }
}
