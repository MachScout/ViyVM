import Foundation
import ViyCore
import ViyProtocol

/// `viy usage` on a real run: an agent without a model makes calls whose cost is known, and the numbers have to say the same.
/// What is proven here and nowhere else: the calls of the MCP server and what the runner wrote about them find each other by client and time.
func usageChecks(_ home: Home, _ image: String) throws {
    let name = LiveVM.name("usage", image)
    var agent = ""
    try withVM(LiveVM(home: home, image: image, name: name)) { vm in
        try vm.start(waitForGuest: true); try vm.waitDesktop()
        let mcp = try Agent(); defer { mcp.end() }
        agent = mcp.name
        func call(_ tool: String, _ more: String = "") throws { try mcp.call(tool, #"{"vm":"\#(name)"\#(more.isEmpty ? "" : "," + more)}"#) }
        try call("vm_state")
        try call("vm_exec", #""shell":"open -a TextEdit; sleep 2""#)
        try call("vm_input", #""actions":[{"action":"wait","ms":1500},{"action":"wait","for":{"kind":"still"}}]"#)
        try call("vm_wait_for", #""conditions":[{"kind":"window","title":"no such window"}],"timeout":3"#)
        // A pause of the model, so that the next calls are another request.
        Thread.sleep(forTimeInterval: 3)
        try call("vm_exec", #""shell":"id""#); try call("vm_exec", #""shell":"id""#)
        try call("vm_screenshot", #""maxWidth":640"#); try call("vm_screenshot", #""maxWidth":640"#)
        try call("vm_input", #""actions":[{"action":"click","element":{"name":"no such button"},"ms":500}]"#)
        try vm.stop()
    }
    let p = Process(), out = Pipe()
    p.executableURL = LiveVM.viy; p.arguments = ["usage", name, "--json"]; p.standardOutput = out
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    let u = try JSONDecoder().decode(Usage.self, from: data)
    for l in u.lines() { print("  " + l) }
    guard u.run == agent, u.program == "viy-e2e 1", u.vms.count == 1, u.vms[0].name == name, u.vms[0].image == image, u.vms[0].known else { throw Failure("another run, or the journal of the VM was not found: \(u.run), \(u.vms)") }
    guard u.calls == 9, u.requests == 2, u.pictures == 2, u.estimate.pictures > 400 else { throw Failure("\(u.calls) calls in \(u.requests) requests with \(u.pictures) pictures") }
    func found(_ k: Usage.Finding.Kind) -> Int { u.findings.first { $0.kind == k }?.count ?? 0 }
    // The screen of a new VM may go on moving, then the wait for a still one is in vain too.
    guard found(.failed) == 1, 1...2 ~= found(.vain), found(.pauses) == 1, found(.sleeps) == 1, found(.repeated) == 1, found(.looks) == 1 else { throw Failure("findings: \(u.findings.map { "\($0.kind.rawValue) \($0.count)" })") }
    // 2 s of sleep, 1.5 s of a pause, half a second at least until the screen is still, 3 s in vain.
    guard u.time.waiting >= 6.9, u.time.waiting <= 13, u.time.between >= 2.9, abs(u.time.tools + u.time.waiting + u.time.between - u.time.all) < 0.1 else { throw Failure("time: \(u.time)") }
}

/// `viy mcp` as a process of its own, asked on its standard input. The value of a call does not matter here, only that it was answered.
private final class Agent {
    private let server = Process(), input = Pipe(), output = Pipe()
    private var rest = Data(), id = 0
    var name: String { "mcp-\(server.processIdentifier)" }

    init() throws {
        server.executableURL = LiveVM.viy; server.arguments = ["mcp"]; server.standardInput = input; server.standardOutput = output; server.standardError = FileHandle.nullDevice
        try server.run()
        try ask("initialize", #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"viy-e2e","version":"1"}}"#)
        try send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    }
    func call(_ tool: String, _ arguments: String) throws { try ask("tools/call", #"{"name":"\#(tool)","arguments":\#(arguments)}"#) }
    func end() { try? input.fileHandleForWriting.close(); server.waitUntilExit() }

    private func send(_ line: String) throws { try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
    private func ask(_ method: String, _ params: String) throws {
        struct Reply: Decodable { var id: Int? }
        id += 1
        try send(#"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#)
        while true {
            while let end = rest.firstIndex(of: 10) {
                let line = Data(rest[rest.startIndex..<end]); rest = Data(rest[(end + 1)...])
                if try JSONDecoder().decode(Reply.self, from: line).id == id { return }
            }
            let more = output.fileHandleForReading.availableData
            guard !more.isEmpty else { throw Failure("viy mcp ended without an answer") }
            rest += more
        }
    }
}
