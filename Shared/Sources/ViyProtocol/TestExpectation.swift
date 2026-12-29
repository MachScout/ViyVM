import Foundation

/// What has to be so at the end of a test, as an agent or a person names it: one of element, window, app, text, file and command.
public struct TestExpectation: Codable, Equatable, Sendable {
    public var element: ElementTarget?
    /// All of the element's value; `value` in `element` is a part of it.
    public var value: JSONValue?
    /// Part of the title.
    public var window: String?
    public var app: String?
    /// On the screen, found by text recognition.
    public var text: String?
    /// Whole path in the VM, may start with `~/`.
    public var file: String?
    /// A line of the shell that changes nothing: a test may run it several times.
    public var command: String?
    /// Part of what the command writes.
    public var output: String?
    /// The opposite, for all but a command.
    public var gone: Bool?

    public init(element: ElementTarget? = nil, value: JSONValue? = nil, window: String? = nil, app: String? = nil, text: String? = nil, file: String? = nil, command: String? = nil, output: String? = nil, gone: Bool? = nil) {
        self.element = element; self.value = value; self.window = window; self.app = app; self.text = text; self.file = file; self.command = command; self.output = output; self.gone = gone
    }

    public func check() throws {
        guard [element != nil, window != nil, app != nil, text != nil, file != nil, command != nil].filter({ $0 }).count == 1 else {
            throw ViyError(.badRequest, "Each expectation needs one of element, window, app, text, file and command.", hint: #"For example {"element":{"id":"status"},"value":"saved"} or {"command":"cat ~/note.txt","output":"Hello"}"#)
        }
        guard value == nil || element != nil && gone != true else { throw ViyError(.badRequest, "value belongs to an element that is there.") }
        guard output == nil || command != nil else { throw ViyError(.badRequest, "output belongs to a command.") }
        guard command == nil || gone == nil else { throw ViyError(.badRequest, "gone does not belong to a command.") }
        guard element?.ref == nil else { throw ViyError(.badRequest, "A ref is another one in each run.", hint: "Name the element by id, name, role or row.") }
        if let file, !file.hasPrefix("/"), !file.hasPrefix("~/") { throw ViyError(.badRequest, "file must be a whole path in the VM; it may start with ~/.") }
    }
}
