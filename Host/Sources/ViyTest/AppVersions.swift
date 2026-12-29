import Foundation
import Testing
import ViyCore
import ViyProtocol

public typealias AppVersion = ViyCore.AppVersion
public typealias AppVersions = ViyCore.AppVersions
public typealias AppSignature = ViyCore.AppSignature

extension AppVersion {
    /// `ids` choose the application when there are several in the file.
    public init(_ file: URL, of ids: String...) throws { self = try asTestError { try AppVersion(file, ids, .shared) } }
}
extension AppVersion: CustomTestStringConvertible { public var testDescription: String { description } }

extension AppVersions {
    /// Looks for `.app`, `.zip`, `.dmg` and `.pkg` in the folder and in the folders inside. An archive without an application is left out.
    /// `ids`, bundle identifiers, are needed only when there are several applications, or when the identifier has changed since.
    public init(in folder: URL, of ids: String...) throws { self = try asTestError { try AppVersions(in: folder, ids, .shared, say: say) } }
}

/// For what ViyCore says about a step.
func asTestError<T>(_ body: () throws -> T) throws -> T {
    do { return try body() } catch let e as ViyError where e.code == .testStep { throw VMTestError(message: e.message) }
}
