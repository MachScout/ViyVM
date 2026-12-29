import Foundation
import ViyProtocol

/// Folders for one run: `viy start <vm> --share <name>:<folder>[:rw]`. Whoever names a folder there has allowed it for this run, so it needs
/// no place in the list of those that VMs may have.
extension SharedFolder {
    /// The words as they are. The name can have no colon, so the folder may have any. One whose own name ends in ":rw" is written with a
    /// slash behind it.
    public static func parse(_ text: String) throws -> SharedFolder {
        let form = "Write it as <name>:<folder>, or <name>:<folder>:rw for writing too."
        guard let colon = text.firstIndex(of: ":") else { throw ViyError(.badRequest, "\"\(text)\" has no name for the shared folder.", hint: form) }
        let name = String(text[..<colon]), rest = text[text.index(after: colon)...], writable = rest.hasSuffix(":rw"), path = String(writable ? rest.dropLast(3) : rest)
        guard !name.contains("/") else { throw ViyError(.badRequest, "\"\(text)\" has no name for the shared folder.", hint: form) }
        guard !path.isEmpty else { throw ViyError(.badRequest, "\"\(text)\" names no folder.", hint: form) }
        let s = SharedFolder(name: name, path: path, writable: writable)
        try s.checkName()
        return s
    }

    /// With the place where the folder really is.
    public init(forRun text: String) throws {
        var s = try Self.parse(text)
        let url = URL(fileURLWithPath: (s.path as NSString).expandingTildeInPath), real = SharedFolder(url, besides: [])
        // Other programs write it for what is the usual way here.
        guard real.isThere else { throw ViyError(.badRequest, "There is no folder \(real.path).", hint: s.path.hasSuffix(":ro") ? "Leave out :ro: without :rw a folder is only for reading." : nil) }
        s.path = real.path
        self = s
    }

    /// What `parse` reads back.
    var word: String { "\(name):\(path)" + (writable ? ":rw" : path.hasSuffix(":rw") ? "/" : "") }
}

extension Home {
    /// Before a start. The places of ViyVM itself stay closed for writing, whoever asks.
    public func check(forRun shares: [SharedFolder], besides kept: [SharedFolder], support: URL = defaultURL) throws {
        var names = Set<String>()
        for s in shares {
            if kept.contains(where: { $0.name.lowercased() == s.name.lowercased() }) { throw ViyError(.badRequest, "The settings of the VM have a shared folder \"\(s.name)\" already.", hint: "Give the one for this run another name.") }
            guard names.insert(s.name.lowercased()).inserted else { throw ViyError(.badRequest, "Two shared folders have the name \"\(s.name)\".") }
        }
        try check(shares, of: nil, support) { "leave out --share \(ShellWord.told($0.word))" }
    }
}
