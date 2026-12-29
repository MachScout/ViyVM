import ViyProtocol

extension ViyError {
    /// The runner of a VM outlives an update of viy. When it does not know a method, an action or a condition that this viy has, the
    /// error says what helps; every other error stays as it is.
    var withOlderRunner: ViyError {
        guard code == .badRequest, hint == nil, message.hasPrefix("Unknown method ") || message.hasPrefix("Bad parameters for ") && (message.contains("unknown action \"") || message.contains("from invalid String value")) else { return self }
        return ViyError(code, message, hint: "This VM was started by an older viy that does not know this yet. Stop it and start it again.")
    }
}
