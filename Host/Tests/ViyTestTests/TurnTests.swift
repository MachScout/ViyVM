import Testing
@testable import ViyTest

/// `viy test` finds a test by the text of its ID, as the event stream of Swift Testing has it.
@Suite struct TurnTests {
    @Suite struct Inner { @Test func id() { #expect("\(Test.current!.id)" == "ViyTestTests.TurnTests/Inner/id()/TurnTests.swift:6:28") } }
}
