import Foundation

/// From where a page comes: scheme, host and port. The rest of its address may hold secrets, and says nothing about who reads a field.
public enum WebOrigin {
    /// Nil for everything that is not a page of a server: files, `about:`, `data:`, `blob:`, and what can't be read exactly.
    public static func of(_ address: String) -> String? {
        guard let c = URLComponents(string: address), let scheme = c.scheme?.lowercased(), let usual = ["https": 443, "http": 80][scheme],
              let host = c.encodedHost?.lowercased(), isHost(host) else { return nil }
        return "\(scheme)://\(host)" + (c.port.map { $0 == usual ? "" : ":\($0)" } ?? "")
    }

    /// As browsers write it: names of other alphabets as `xn--…`.
    private static func isHost(_ h: String) -> Bool { !h.isEmpty && h.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || ".-_:[]".unicodeScalars.contains($0) } }
}
