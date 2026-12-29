import ArgumentParser
import Foundation
import ViyCore
import ViyMCP
import ViyProtocol

struct MCPCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp", abstract: "Serve the tools for agents over MCP, on standard input and output.",
        discussion: "For Claude Code, in all projects: claude mcp add --scope user viy -- <path to viy> mcp")
    func run() throws {
        guard let me = Bundle.main.executableURL else { throw ViyError(.internalError, "Can't find the viy program.") }
        let home = Home.current()
        Task {
            do { try await MCPServer.run(home: home, executable: me.resolvingSymlinksInPath()); Foundation.exit(0) } catch {
                FileHandle.standardError.write(Data("viy: \(error)\n".utf8)); Foundation.exit(1)
            }
        }
        dispatchMain()
    }
}
