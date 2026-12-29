import Foundation
import MCP
import Testing
import ViyCore
import ViyProtocol
@testable import ViyMCP

@Suite struct AgentJournalTests {
    private func entry(_ name: String, _ a: [String: Value], _ r: CallTool.Result) -> JournalEntry { ToolCalls.entry(name, .init(a), r, client: "mcp-5", began: Date()) }

    @Test func aCallIsKeptWithItsSize() {
        let head: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 2, 128, 0, 0, 1, 144, 8, 2]
        let e = entry("vm_screenshot", ["vm": "v", "maxWidth": 640], .init(content: [.image(Data(head), mimeType: "image/png"), .text("12345"), .text("678")]))
        #expect(e.size == JournalSize(asked: #"{"maxWidth":640,"vm":"v"}"#.count, text: 8, pictures: [.init(width: 640, height: 400)]) && e.vm == "v" && e.client == "mcp-5" && e.error == nil)
        // The journal of the VM has it, without secrets.
        #expect(e.params == nil)
    }

    @Test func whatNoRunnerSeesIsKeptWhole() {
        #expect(entry("vm_clone", ["source": "a", "name": "b"], .init(content: [.text("Created b.")])).params == .object(["source": .string("a"), "name": .string("b")]))
        let e = entry("vm_exec", ["vm": "v", "command": "secret"], .init(content: [.text(#"{"error":{"code":"timeout","message":"late"}}"#)], isError: true))
        #expect(e.error?.code == .timeout && e.params == nil)
    }
}
