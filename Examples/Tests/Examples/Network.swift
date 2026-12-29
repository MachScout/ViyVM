import Testing
import ViyTest

extension Desktop {
    @Suite struct Network {
        let vm = VM.current

        @Test func aBlockedServerIsReportedAtOnce() async throws {
            try await vm.network.block("example.com")
            let r = try await vm.run("curl -sS -m 10 https://example.com")
            #expect(r.status != 0)
            try await vm.expect(.lookup("example.com"), within: 5)
        }

        @Test func rulesOfAnotherTestAreGone() async throws {
            let r = try await vm.run("curl -sS -m 20 -o /dev/null -w '%{http_code}' https://example.com")
            #expect(r.output == "200", "\(r.errors)")
            try await vm.expect(.connection(to: "example.com"), within: 5)
        }

        @Test func anApplicationMayBeOffline() async throws {
            try await vm.network.set(.offline)
            #expect(try await vm.run("curl -sS -m 5 https://example.com").status != 0)
        }
    }
}
