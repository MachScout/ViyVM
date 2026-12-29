import Testing
import ViyProtocol
@testable import ViyGuestCore

@Suite struct LabelledControlTests {
    @Test func whatAccessibilitySaysIsALabelAndNoName() throws {
        for role in ["AXCheckBox", "AXRadioButton", "AXPopUpButton"] {
            let box = Fake(role); box.labelText = "Allow DNS"
            #expect(try box.describe().info.label == "Allow DNS" && box.describe().info.name == nil)
            box.f.title = "DNS"
            #expect(try box.describe().info.label == nil)
        }
        let button = Fake("AXButton"); button.labelText = "x"
        #expect(try button.describe().info.label == nil)
        // Only a switch of macOS 13 is a button with a number.
        button.text = .int(0)
        #expect(try button.describe().info.label == "x")
        // A field had it as its name before, and keeps it.
        let field = Fake("AXTextField"); field.labelText = "Port"
        #expect(try field.describe().info.name == "Port" && field.describe().info.label == nil)
    }
}
