import CryptoKit
import Foundation
import ViyProtocol

/// One-time codes, RFC 6238.
public struct TOTP: Sendable {
    enum Algorithm: String { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }
    private let key: SymmetricKey
    let algorithm: Algorithm
    let digits: Int
    public let period: Double

    init(key: Data, algorithm: Algorithm = .sha1, digits: Int = 6, period: Double = 30) { self.key = SymmetricKey(data: key); self.algorithm = algorithm; self.digits = digits; self.period = period }

    /// `otpauth://totp/…?secret=…` or the bare secret that sites show next to the QR code.
    public init(_ secret: Secret) throws {
        let bad = ViyError(.badRequest, "The totp field is not a one-time code secret.", hint: "Use the otpauth:// address, or the letters and digits shown next to the QR code.")
        let text = secret.reveal().trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased().hasPrefix("otpauth:") else {
            guard let key = Self.base32(text) else { throw bad }
            self.init(key: key); return
        }
        guard let c = URLComponents(string: text), c.host?.lowercased() == "totp" else { throw bad }
        let q = Dictionary((c.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard let key = q["secret"].flatMap(Self.base32), let algorithm = Algorithm(rawValue: (q["algorithm"] ?? "SHA1").uppercased()),
              let digits = Int(q["digits"] ?? "6"), (6...8).contains(digits), let period = Int(q["period"] ?? "30"), (10...300).contains(period) else { throw bad }
        self.init(key: key, algorithm: algorithm, digits: digits, period: Double(period))
    }

    public func code(at time: Date) -> String {
        let counter = withUnsafeBytes(of: UInt64(max(0, time.timeIntervalSince1970) / period).bigEndian) { Data($0) }
        let mac: [UInt8] = switch algorithm {
        case .sha1: Array(HMAC<Insecure.SHA1>.authenticationCode(for: counter, using: key))
        case .sha256: Array(HMAC<SHA256>.authenticationCode(for: counter, using: key))
        case .sha512: Array(HMAC<SHA512>.authenticationCode(for: counter, using: key))
        }
        let at = Int(mac.last! & 0xf)
        let n = mac[at..<at + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } & 0x7fff_ffff
        let text = String(n % UInt32(pow(10, Double(digits))))
        return String(repeating: "0", count: digits - text.count) + text
    }

    /// Seconds until the next code.
    public func remaining(at time: Date) -> Double { period - time.timeIntervalSince1970.truncatingRemainder(dividingBy: period) }

    static func base32(_ text: String) -> Data? {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var out = Data(), bits = 0, value: UInt32 = 0
        for c in text.uppercased() where c != " " && c != "-" && c != "=" {
            guard let i = letters.firstIndex(of: c) else { return nil }
            value = value << 5 | UInt32(i); bits += 5
            if bits >= 8 { bits -= 8; out.append(UInt8(truncatingIfNeeded: value >> UInt32(bits))); value &= (1 << UInt32(bits)) - 1 }
        }
        return out.isEmpty ? nil : out
    }
}
