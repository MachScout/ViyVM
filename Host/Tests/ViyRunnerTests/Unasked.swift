import ViyCore
import ViyProtocol
@testable import ViyRunner

/// What most made-up VMs are never asked for. One that is asked has its own.
extension WaitSource {
    private var unasked: ViyError { ViyError(.internalError, "This made-up VM does not know that.") }
    func command(_ r: CommandRequest) async throws -> CommandState { throw unasked }
    func canPaste() throws { throw unasked }
    func lend(_ text: String) async throws { throw unasked }
    func takeBack(within: Double) async throws -> PasteResult { throw unasked }
    func resolve(_ path: String) async throws -> PanelPlace { throw unasked }
}
