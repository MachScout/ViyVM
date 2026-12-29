import ArgumentParser
import Testing
import ViyProtocol
@testable import viy

@Suite struct GrantTests {
    private func request(_ words: String...) throws -> PermissionRequest { try #require(try Viy.parseAsRoot(["grant", "vm"] + words) as? Grant).request() }

    @Test func wordsBecomeARequest() throws {
        #expect(try request("full_disk_access", "a.b") == .init(permission: .fullDiskAccess, app: "a.b"))
        #expect(try request("system-extension", "a.b", "--revoke") == .init(permission: .systemExtension, app: "a.b", revoke: true))
        #expect(throws: ViyError.self) { try request("camera", "a.b") }
        #expect(Viy.helpMessage().contains("grant "))
    }
}
