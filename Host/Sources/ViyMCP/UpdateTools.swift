import MCP
import ViyCore
import ViyProtocol

/// Updates of macOS in a VM, also to a beta.
enum UpdateTools: ToolFile {
    static let all: [Tool] = [
        Tool(name: "vm_update", description: """
             Updates macOS in a VM, also to a developer beta, without an Apple Account. status tells version, channel and what Apple offers; channel switches between beta and release and tells what is offered then; \
             install goes through System Settings with the saved password and returns at once; wait follows it. An installation takes half an hour to some hours with restarts, meanwhile input is refused, \
             and there is no way back: do it in a clone, and set accept_license only when the user has agreed to Apple's license.
             """,
             inputSchema: Schema.object([
                 "vm": Schema.string("Name of the running VM"),
                 "action": Schema.one(Action.allCases.map(\.rawValue), "What to do"),
                 "channel": Schema.one(["beta", "release"], "For channel"),
                 "macos": Schema.integer("For channel: the beta of this macOS, for example 27; that of the VM without it. For install: this major version"),
                 "audience": Schema.string("For channel, by hand with catalog: a UUID"),
                 "catalog": Schema.string("For channel, by hand with audience: an https address"),
                 "accept_license": Schema.bool("For install: the user agrees to https://www.apple.com/legal/sla/"),
                 "timeout": Schema.integer("For wait: seconds, up to 600; 300 without it. It answers earlier when a new phase begins"),
             ], required: ["vm", "action"])),
    ]
    enum Action: String, CaseIterable { case status, channel, install, wait }

    static func answer(_ name: String, _ a: ToolCalls.Arguments, _ call: (String, JSONValue, Double) throws -> JSONValue) throws -> [Tool.Content]? {
        guard name == "vm_update" else { return nil }
        let word = try a.need("action")
        guard let action = Action(rawValue: word) else { throw ViyError(.badRequest, "There is no action \"\(word)\".", hint: "Actions: \(Action.allCases.map(\.rawValue).joined(separator: ", "))") }
        let macos = a["macos"]?.int
        func text(_ lines: [String]) -> [Tool.Content] { [.text(lines.joined(separator: "\n"))] }
        switch action {
        case .status: return text((try call("vm.update_status", JSONValue(encoding: UpdateStatusRequest()), UpdateStatusRequest.patience).decode() as UpdateStatus).lines)
        case .channel:
            let r = try UpdateChannelRequest(word: a.need("channel"), macos: macos, audience: a["audience"]?.string, catalog: a["catalog"]?.string)
            return text((try call("vm.update_channel", JSONValue(encoding: r), UpdateChannelRequest.patience).decode() as UpdateStatus).lines)
        case .install:
            let p: UpdateProgress = try call("vm.update_install", JSONValue(encoding: UpdateInstallRequest(macos: macos, acceptLicense: a["accept_license"]?.bool)), UpdateInstallRequest.patience).decode()
            return text(p.lines + ["It goes on by itself; follow it with action wait."])
        case .wait:
            let seconds = min(600, max(1, a["timeout"]?.int.map(Double.init) ?? 300))
            var p: UpdateProgress = try call("vm.update_progress", JSONValue(encoding: UpdateProgressRequest()), 30).decode()
            if !p.phase.ended { p = try call("vm.update_progress", JSONValue(encoding: UpdateProgressRequest(since: p.change, seconds: seconds, phases: true)), seconds + 30).decode() }
            if p.phase == .failed, let e = p.error { throw e }
            return text(p.lines)
        }
    }
}
