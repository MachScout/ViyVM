import Foundation
import Testing
import ViyProtocol
@testable import ViyTest

@Suite struct LabelSearchTests {
    @Test func aTextFindsItsControlWhenNothingIsCalledSo() async throws {
        let list = [e(0, "Window", "W", at: Rect(x: 0, y: 0, width: 400, height: 400)), e(1, "CheckBox", value: .int(1), at: Rect(x: 20, y: 100, width: 16, height: 16), ref: "box"),
                    e(1, "StaticText", value: .string("Allow DNS"), at: Rect(x: 42, y: 100, width: 80, height: 16), ref: "text")]
        let app = FakeRunner(list).vm.app("TextEdit")
        #expect(try await app.checkBox("Allow DNS").info().ref == "box")
        #expect(try await app.text("Allow DNS").info().ref == "text")
        // Without a role the text itself is what is called so.
        #expect(try await app.element(name: "Allow DNS").info().ref == "text")
        #expect(await message { try await app.checkBox("Allow Localhost").expect(.exists, within: 0.05) }.contains("label \"Allow DNS\""))
        let named = list + [e(1, "CheckBox", "Allow DNS", at: Rect(x: 200, y: 200, width: 90, height: 16), ref: "named")]
        #expect(try await FakeRunner(named).vm.app("TextEdit").checkBox("Allow DNS").info().ref == "named")
    }
}
