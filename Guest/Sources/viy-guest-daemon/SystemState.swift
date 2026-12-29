import ViyGuestCore
import ViyProtocol

/// What is installed and set in the system, so that two moments can be compared.
enum SystemState {
    private static let marks = SystemMarks { try UserProcess.asRoot($0, timeout: $1) }

    static let part = Part(can: [.systemChanges], handlers: [
        "system.mark": { try JSONValue(encoding: marks.mark($0.decode())) },
        "system.marks": { _ in try JSONValue(encoding: marks.marks()) },
        "system.changes": { try JSONValue(encoding: marks.changes($0.decode())) },
    ])
}
