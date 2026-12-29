import Foundation
import ViyGuestCore
import ViyProtocol

/// Copies to and from the host. The daemon starts itself as the user, so files get that user's rights and owner.
enum Files {
    static let program = "/usr/local/libexec/viy-guest-daemon"

    static func transfer(_ r: TransferRequest) throws -> JSONValue {
        guard r.path.hasPrefix("/") || r.path.hasPrefix("~/") else { throw ViyError(.badRequest, "Give the whole path in the VM, not \"\(r.path)\".") }
        let words = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        // Ends when the host closes the connection; the limit is for a copy that hangs.
        let run = try UserProcess.run([program, "--transfer", words], timeout: 6 * 3600, key: r.token)
        guard let a = try? JSONDecoder().decode(Outcome.self, from: Data(run.output.utf8)) else { throw ViyError(.internalError, "The copy failed: \(run.errors.prefix(300))") }
        if let e = a.error { throw e }
        return try JSONValue(encoding: a.sum)
    }

    struct Outcome: Codable { var sum: Transfer.Sum?; var error: ViyError? }

    /// The process that copies, already as the user.
    static func child(_ words: String) -> Never {
        var out = Outcome()
        do { out.sum = try perform(JSONDecoder().decode(TransferRequest.self, from: Data(words.utf8))) } catch { out.error = error as? ViyError ?? ViyError(.internalError, "\(error)") }
        FileHandle.standardOutput.write((try? JSONEncoder().encode(out)) ?? Data())
        exit(out.error == nil ? 0 : 1)
    }

    static func perform(_ r: TransferRequest) throws -> Transfer.Sum {
        guard let fd = HostLink.dialHost(port: transferPort) else { throw ViyError(.guestNotConnected, "The VM can't reach the runner for the copy.") }
        let s = FrameSocket(fd: fd)
        s.setReceiveTimeout(seconds: 120)
        try s.send([.json(Data(r.token.utf8))])
        let path = r.path.hasPrefix("~/") ? NSHomeDirectory() + r.path.dropFirst() : r.path
        return try r.receive ? Transfer.receive(path, asked: nil, replace: r.replace, s) : Transfer.send(path, s)
    }
}
