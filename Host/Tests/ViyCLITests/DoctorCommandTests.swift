import Testing
@testable import viy

@Suite struct DoctorCommandTests {
    @Test func itIsThereAndShown() throws {
        #expect((try Viy.parseAsRoot(["doctor", "--json"]) as? DoctorCommand)?.common.json == true)
        #expect(Viy.helpMessage().contains("doctor") && !DoctorCommand.helpMessage().isEmpty)
    }
}
