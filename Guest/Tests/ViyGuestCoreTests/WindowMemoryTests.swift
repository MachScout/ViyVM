import Testing
@testable import ViyGuestCore

@Suite struct WindowMemoryTests {
    @Test func learnsAndForgets() {
        let m = WindowMemory<Int>()
        #expect(m.isNew("w1", at: 0) && m.title("w1") == nil)
        m.learn("w1", title: "A", identifier: "main", node: 10)
        #expect(m.identifier("w1") == "main")
        #expect(!m.isNew("w1", at: 0) && m.title("w1") == "A" && m.id(of: 10) == "w1")
        m.learn("w1", title: nil, node: 11)
        #expect(m.identifier("w1") == nil)
        #expect(!m.isNew("w1", at: 0) && m.title("w1") == nil && m.id(of: 10) == nil && m.id(of: 11) == "w1")
        m.focused("w1", of: 3)
        #expect(m.focus(of: 3) == "w1")
        m.keep([])
        #expect(m.focus(of: 3) == nil)
        #expect(m.isNew("w1", at: 0) && m.id(of: 11) == nil)
    }

    @Test func silentApplicationsAndUnknownWindowsWait() {
        let m = WindowMemory<Int>()
        m.asked(["w2"], at: 5)
        #expect(!m.isNew("w2", at: 5.9) && m.isNew("w2", at: 6))
        m.silent(7, at: 5)
        #expect(!m.mayAsk(7, at: 5.2) && m.mayAsk(7, at: 5.25) && m.mayAsk(8, at: 5))
        m.silent(7, at: 5.5)
        #expect(!m.mayAsk(7, at: 5.9) && m.mayAsk(7, at: 6))
        for _ in 0..<9 { m.silent(7, at: 10) }
        #expect(m.mayAsk(7, at: 14))
        m.answered(7); m.silent(7, at: 20)
        #expect(m.mayAsk(7, at: 20.25))
    }
}
