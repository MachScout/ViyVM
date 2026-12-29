import Foundation
import Security
import ViyProtocol

public enum PackageCheck {
    /// Team in the signature of this program; nil for an ad-hoc signature.
    public static func ownTeam() -> String? {
        var code: SecCode?, file: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file else { return nil }
        return team(file)
    }

    static func requirement(_ team: String) -> String { "identifier \"com.machscout.viyvm.guest-tools\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" }

    private static func team(_ code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [CFString: Any])?[kSecCodeInfoTeamIdentifier] as? String
    }

    /// Throws unless the application is whole and signed by the team as ViyGuestTools.
    public static func verify(_ app: URL, team: String?) throws {
        guard let team, team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else {
            throw ViyError(.toolsOutdated, "These guest tools have no Developer ID signature, so they can't check an update.", hint: "Install from the disk image: viy start <vm> --disk build/ViyGuestTools.img")
        }
        var code: SecStaticCode?, requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(Self.requirement(team) as CFString, [], &requirement) == errSecSuccess else { throw ViyError(.badRequest, "The package is not an application.") }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), requirement)
        guard status == errSecSuccess else {
            throw ViyError(.badRequest, "The package of guest tools is not signed by the team \(team), or was changed: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")")
        }
    }
}
