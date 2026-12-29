import Foundation
import ViyProtocol

/// Hardware model and ECID, which decide the provisioning UDID.
public enum MachineIdentity {
    /// The old hardware model. With it the UDID is `0000FE00-<ECID>`, known before the VM exists.
    public static func v1Model() -> Data {
        plist(["DataRepresentationVersion": 1, "PlatformVersion": 2, "MinimumSupportedOS": [13, 0, 0]])
    }

    public static func identifier(ecid: UInt64) -> Data { plist(["ECID": NSNumber(value: ecid)]) }

    /// `DataRepresentationVersion` of a hardware model; nil when it can't be read.
    public static func modelVersion(_ model: Data) -> Int? { read(model)?["DataRepresentationVersion"] as? Int }

    public static func ecid(_ identifier: Data) -> UInt64? { (read(identifier)?["ECID"] as? NSNumber)?.uint64Value }

    /// Nil for new models: their UDID is only known in the guest.
    public static func udid(model: Data, identifier: Data) -> String? {
        guard modelVersion(model) == 1, let ecid = ecid(identifier) else { return nil }
        return String(format: "0000FE00-%016llX", ecid)
    }

    public static func randomECID() -> UInt64 { .random(in: 1...UInt64(Int64.max)) }

    /// Locally administered unicast address.
    public static func randomMAC() -> String {
        var b = (0..<6).map { _ in UInt8.random(in: 0...255) }
        b[0] = (b[0] & 0xFC) | 0x02
        return b.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    public static func parseECID(_ text: String) throws -> UInt64 {
        let hex = text.lowercased().hasPrefix("0x")
        guard let v = hex ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text), v > 0 else {
            throw ViyError(.badRequest, "Bad ECID \"\(text)\".", hint: "Give a 64-bit number, for example 0x1122334455667788.")
        }
        return v
    }

    private static func plist(_ value: [String: Any]) -> Data {
        // Only numbers and arrays of numbers go in, which always encode.
        try! PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }
    private static func read(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}
