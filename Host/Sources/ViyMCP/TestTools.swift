import Foundation
import MCP
import ViyCore
import ViyProtocol

/// Makes a test from the work of the agent.
enum TestTools: ToolFile {
    static let all: [Tool] = [
        Tool(name: "vm_make_test", description: """
             Writes a Swift test for ViyTest from what you did in this VM since its start, so that it runs again without an agent; looks, failed tries and pauses are left out. \
             Call it at the end of the work, before vm_stop, and say in expect what proves that the work was right: each is checked in the VM now, and a test without any proves almost nothing. \
             What you waited for on the way is checked in the test too.
             """,
             inputSchema: Schema.object([
                 "vm": Schema.string("Name of the VM"),
                 "name": Schema.string("What the test shows, in a few English words, such as: saves a note"),
                 "expect": Schema.list(Schema.object([
                     "element": Schema.object([
                         "id": Schema.string("Identifier, all of it"), "name": Schema.string("Name or label"), "role": Schema.string("Such as StaticText or CheckBox"), "row": Schema.string("A text in its row"),
                         "value": Schema.string("Part of its value"), "scope": Schema.one(ElementsRequest.Scope.allCases.map(\.rawValue), "Where to look; front without it"),
                     ], "It is there; without a ref"),
                     "value": ["description": "The whole value of the element: a text, a number, or true for a checkbox that is on"],
                     "window": Schema.string("Part of the title of a window"), "app": Schema.string("An application that runs"),
                     "text": Schema.string("A text on the screen, for what Accessibility does not show"), "file": Schema.string("Whole path in the VM, may start with ~/"),
                     "command": Schema.string("A line of the shell that only looks and ends with 0"), "output": Schema.string("Part of what the command writes"),
                     "gone": Schema.bool("True: the opposite; not for a command"),
                 ]), "What has to be so at the end; each has one of element, window, app, text, file and command"),
                 "file": Schema.string("New file on this Mac that ends in .swift, a whole path; without it the answer has the test"),
             ], required: ["vm", "name", "expect"])),
    ]

    static func answer(_ name: String, _ a: ToolCalls.Arguments, _ call: (String, JSONValue, Double) throws -> JSONValue) throws -> [Tool.Content]? {
        guard name == "vm_make_test" else { return nil }
        let vm = try a.need("vm"), title = try a.need("name"), expect: [TestExpectation] = try a["expect"]?.decode() ?? [], file = a["file"]?.string
        if let file, !file.hasPrefix("/"), !file.hasPrefix("~/") { throw ViyError(.badRequest, "file must be a whole path on this Mac.") }
        return try withoutActuallyEscaping(call) { call in
            let from = try MadeTest.source(vm, home: .current(), you: "mcp-\(getpid())", call)
            let made = try MadeTest(from.page, client: from.page.you, name: title, expect: expect, from.call)
            guard let file else { return [.text(made.text), .text(made.lines.joined(separator: "\n"))] }
            let url = try made.write(to: file)
            return [.text((["Wrote \(url.path)."] + made.lines).joined(separator: "\n"))]
        }
    }
}
