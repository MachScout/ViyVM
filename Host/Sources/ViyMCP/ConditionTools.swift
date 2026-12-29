import MCP
import ViyProtocol

/// Language, time, free space and other things around an application.
enum ConditionTools: ToolFile {
    static let all: [Tool] = [
        Tool(name: "vm_conditions", description: """
             Sets what an application finds around it: language, clock, free space, look. Without any of them it tells how it is now. \
             What is not named stays; reset takes everything back to what it was, except what is named with it. \
             The answer says for each what became of it and whether running applications notice; take conditions back when you are done. \
             Contrast, motion, transparency and text size are switched in System Settings, which opens there for some seconds.
             """,
             inputSchema: Schema.object([
                 "vm": Schema.string("Name of the VM"),
                 "language": Schema.string("Like uk or pt-BR. For one application alone start it with: open -b <id> --args -AppleLanguages '(uk)' -AppleLocale uk_UA"),
                 "region": Schema.string("For dates and numbers, like UA"),
                 "restart": Schema.bool("Restart macOS there, about a minute, if Finder and the menu bar still have another language"),
                 "timeZone": Schema.string("Like Europe/Kyiv"),
                 "time": Schema.string("The clock goes on from here: \"2027-03-28 01:59:50\" in the time zone of the VM, or +30d, -2h from the right time"),
                 "freeSpace": Schema.string("How much of the disk is left, like 500MB; at least \(ConditionChange.leastSpace.text)"),
                 "appearance": Schema.one(Appearance.allCases.map(\.rawValue), "Light or dark"),
                 "accent": Schema.one(AccentColor.allCases.map(\.rawValue), "Accent color"),
                 "textCorrections": Schema.bool("False: macOS leaves typed text as it is, without capitals, spelling or quotes of its own, in applications that start from then on"),
                 "moreContrast": Schema.bool("Increase contrast"),
                 "lessMotion": Schema.bool("Reduce motion"),
                 "lessTransparency": Schema.bool("Reduce transparency"),
                 "textSize": Schema.one(TextSize.allCases.map(\.rawValue), "Text size, from macOS 14 on, for applications that follow it"),
                 "reset": Schema.bool("True: what is not named here goes back"),
             ], required: ["vm"])),
    ]

    static func answer(_ name: String, _ a: ToolCalls.Arguments, _ call: (String, JSONValue, Double) throws -> JSONValue) throws -> [Tool.Content]? {
        guard name == "vm_conditions" else { return nil }
        _ = try a.need("vm")
        let c: ConditionChange = try a.without("vm").decode()
        try c.check()
        let r: ConditionResult = try (c == ConditionChange() ? call("vm.conditions", .object([:]), 60) : call("vm.conditions_set", JSONValue(encoding: c), c.patience)).decode()
        return [.text(r.lines.isEmpty ? "Nothing to take back." : r.lines.joined(separator: "\n"))]
    }
}
