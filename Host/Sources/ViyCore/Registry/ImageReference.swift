import Foundation
import ViyProtocol

/// The name of an image in a registry: `registry.lan/macos/sequoia:15.6`, or with `@sha256:…` one certain version of it.
public struct ImageReference: Equatable, Sendable, CustomStringConvertible {
    public var host, repository: String
    public var tag, digest: String?

    public init(_ text: String) throws {
        func no(_ why: String) -> ViyError { ViyError(.badRequest, "\"\(text)\" is not a name of an image in a registry: \(why).", hint: "Write it as registry.lan/macos/sequoia:15.6") }
        guard let slash = text.firstIndex(of: "/") else { throw no("the registry is missing") }
        host = try Self.check(host: String(text[..<slash]))
        var rest = text[text.index(after: slash)...]
        if let at = rest.firstIndex(of: "@") {
            let d = String(rest[rest.index(after: at)...])
            guard Self.isDigest(d) else { throw no("after @ comes sha256: and 64 digits") }
            digest = d; rest = rest[..<at]
        }
        if let colon = rest.lastIndex(of: ":") {
            let t = String(rest[rest.index(after: colon)...])
            guard t.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9._-]{0,127}/) != nil else { throw no("the tag may have letters, digits, dots, dashes and underscores") }
            tag = t; rest = rest[..<colon]
        }
        repository = String(rest)
        guard repository.count <= 200, repository.wholeMatch(of: /[a-z0-9]+([._-]+[a-z0-9]+)*(\/[a-z0-9]+([._-]+[a-z0-9]+)*)*/) != nil else { throw no("the part after the registry has small letters, digits, dots, dashes, underscores and slashes") }
        guard tag != nil || digest != nil else { throw no("the tag is missing") }
    }

    /// There is no registry that is meant when none is named, so the name of a repository is not taken for one.
    public static func check(host: String) throws -> String {
        guard host.wholeMatch(of: /[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?/) != nil, host.contains(".") || host.contains(":") || host == "localhost" else {
            throw ViyError(.badRequest, "\"\(host)\" is not the address of a registry.", hint: "For example registry.lan or 10.0.0.5:5000, without https://")
        }
        return host.lowercased()
    }

    static func isDigest(_ s: String) -> Bool { s.wholeMatch(of: /sha256:[0-9a-f]{64}/) != nil }

    public var description: String { "\(host)/\(repository)" + (tag.map { ":\($0)" } ?? "") + (digest.map { "@\($0)" } ?? "") }
    /// What the registry is asked for. The digest counts when both are given.
    var version: String { digest ?? tag! }
    /// Name of the image on this Mac when no other is given.
    public var localName: String { "\(repository.split(separator: "/").last!)-\(tag ?? String(digest!.dropFirst(7).prefix(12)))" }
}

/// `viy.json` of an image that was pushed or pulled: where the same image is.
public struct RegistryMark: Codable, Equatable, Sendable {
    public var reference, digest: String
}
