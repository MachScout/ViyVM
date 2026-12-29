import ViyCore
import ViyProtocol

/// Replaces values that were typed into this VM in everything clients get to read.
@MainActor final class Redactor {
    private var known: [(value: String, name: String)] = []

    /// Fields of the protocol. They come from ViyVM, not from what the guest shows.
    private static let own: Set<String> = ["type", "source", "ref", "id", "role", "subrole", "states", "actions", "state", "cursor", "outcome", "bundleID", "screenSource", "capabilities"]

    func add(_ secret: Secret, account: String, field: String) {
        let value = secret.reveal()
        // Short ones would hit by chance; the user's name is part of every path.
        guard value.count >= 4, !(field == "login" && (account == "macos" || account.hasPrefix("macos:"))) else { return }
        guard !known.contains(where: { $0.value == value }) else { return }
        known.append((value, "‹\(account).\(field)›"))
        // One value may contain another.
        known.sort { $0.value.count > $1.value.count }
    }

    /// Passwords that a client types itself, as ViyVM does while it sets a machine up.
    func learn(_ actions: [InputAction]) {
        for case .secret(let value, let field) in actions where field == "password" { add(Secret(value), account: "macos", field: field) }
    }

    func clean(_ text: String) -> String {
        known.reduce(text) { $0.contains($1.value) ? $0.replacing($1.value, with: $1.name) : $0 }
    }

    /// The same for an output of which only a part is told: a value may have lost its beginning or its end where it was cut.
    private func cleanCut(_ text: String) -> String {
        var t = clean(text)
        // Two characters say nothing, and would be found by chance.
        for k in known {
            let lengths = (3..<max(3, k.value.count)).reversed()
            if let n = lengths.first(where: { t.hasPrefix(k.value.suffix($0)) }) { t = k.name + t.dropFirst(n); break }
        }
        for k in known {
            let lengths = (3..<max(3, k.value.count)).reversed()
            if let n = lengths.first(where: { t.hasSuffix(k.value.prefix($0)) }) { t = t.dropLast(n) + k.name; break }
        }
        return t
    }

    func clean(_ value: JSONValue) -> JSONValue {
        if known.isEmpty { return value }
        if case .object(var o) = value, o["truncated"]?.bool == true, o["output"]?.string != nil {
            for k in ["output", "errors"] { if let s = o[k]?.string { o[k] = .string(cleanCut(s)) } }
            o["truncated"] = nil
            guard case .object(var done) = clean(.object(o)) else { return value }
            done["truncated"] = .bool(true)
            return .object(done)
        }
        return switch value {
        case .string(let s): .string(clean(s))
        case .array(let a): .array(a.map(clean))
        case .object(let o): .object(o.reduce(into: [:]) { out, e in
            // Some elements give digits as a number.
            if e.key == "value", case .int(let n) = e.value, known.contains(where: { $0.value == "\(n)" }) { out[e.key] = .string(clean("\(n)")) }
            else { out[e.key] = Self.own.contains(e.key) ? e.value : clean(e.value) }
        })
        default: value
        }
    }

    func clean(_ e: ElementInfo) -> ElementInfo {
        guard !known.isEmpty else { return e }
        var e = e
        e.name = e.name.map(clean); e.label = e.label.map(clean); e.identifier = e.identifier.map(clean)
        if let v = e.value { e.value = clean(.object(["value": v]))["value"] }
        return e
    }

    func clean(_ e: any Error) -> any Error {
        guard !known.isEmpty else { return e }
        let v = e as? ViyError ?? ViyError(.internalError, "\(e)")
        return ViyError(v.code, clean(v.message), hint: v.hint.map(clean))
    }
}
