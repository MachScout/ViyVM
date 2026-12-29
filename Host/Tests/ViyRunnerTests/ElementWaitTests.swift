import Foundation
import Testing
import ViyProtocol
@testable import ViyRunner

/// A wait for an element finds what a click by element finds.
@Suite @MainActor struct ElementWaitTests {
    private let place = Rect(x: 10, y: 10, width: 50, height: 20)
    private func world(_ e: ElementInfo...) -> WaitTests.World { let w = WaitTests.World(); w.list = ElementList(elements: e); return w }
    private func there(_ w: WaitTests.World, _ c: WaitCondition) async throws -> String? { try await w.wait(c, timeout: 0).found.first?.element?.ref }
    private func gone(_ w: WaitTests.World, role: String? = nil, _ name: String) async throws -> Bool { try await w.wait(.init(.element, gone: true, role: role, name: name), timeout: 0).satisfied }

    @Test func theTextOfALabelCounts() async throws {
        let w = world(ElementInfo(ref: "e-1", depth: 0, role: "StaticText", value: .string("Imported 12 rules"), frame: place))
        #expect(try await there(w, .init(.element, name: "imported")) == "e-1")
        #expect(try await there(w, .init(.element, role: "AXStaticText", name: "Imported 12 rules")) == "e-1")
        #expect(try await !gone(w, "Imported"))
        #expect(try await gone(w, "Exported"))
        // The text of a field is its value, not its name.
        #expect(try await there(world(ElementInfo(ref: "e-1", depth: 0, role: "TextField", value: .string("Imported"), frame: place)), .init(.element, name: "Imported")) == nil)
    }

    @Test func theWholeNameComesFirst() async throws {
        let w = world(ElementInfo(ref: "e-1", depth: 0, role: "Button", name: "Allow All", frame: place), ElementInfo(ref: "e-2", depth: 0, role: "Button", name: "Allow", frame: place))
        #expect(try await there(w, .init(.element, name: "allow")) == "e-2")
    }

    @Test func aControlKnownByItsLabelIsNotGone() async throws {
        var box = ElementInfo(ref: "e-1", depth: 0, role: "CheckBox", frame: place); box.label = "Allow DNS"
        #expect(try await there(world(box), .init(.element, role: "CheckBox", name: "Allow DNS")) == "e-1")
        #expect(try await !gone(world(box), role: "CheckBox", "Allow DNS"))
        // Without a place a click can't use it, but it is there.
        box.frame = nil
        #expect(try await !gone(world(box), role: "CheckBox", "Allow DNS"))
    }

    @Test func aRowIsWaitedFor() async throws {
        func row(_ n: Int, _ text: String, _ button: String) -> [ElementInfo] {
            [ElementInfo(ref: "r\(n)", depth: 0, role: "Row", frame: place), ElementInfo(ref: "t\(n)", depth: 1, role: "StaticText", value: .string(text), frame: place), ElementInfo(ref: "b\(n)", depth: 1, role: "Button", name: button, frame: place)]
        }
        let w = WaitTests.World(); w.list = ElementList(elements: row(1, "curl", "Allow") + row(2, "curl-b", "Block"))
        #expect(try await there(w, .init(.element, name: "Block", row: "curl-b")) == "b2")
        #expect(try await there(w, .init(.element, row: "curl")) == "r1")
        #expect(try await there(w, .init(.element, name: "Block", row: "curl")) == nil)
        #expect(try await there(w, .init(.element, row: "wget")) == nil)
        func gone(_ name: String?, _ row: String) async throws -> Bool { try await w.wait(.init(.element, gone: true, name: name, row: row), timeout: 0).satisfied }
        // Another row that has the button proves nothing about this one.
        for (name, row, wanted) in [("Block", "curl", true), (nil, "wget", true), ("Allow", "curl", false), (nil, "curl", false)] as [(String?, String, Bool)] { #expect(try await gone(name, row) == wanted) }
    }

    @Test func aClosedMenuHasNoItems() async throws {
        let w = world(ElementInfo(ref: "e-1", depth: 0, role: "MenuItem", name: "Quit", frame: Rect(x: 0, y: 800, width: 0, height: 0)))
        #expect(try await there(w, .init(.element, name: "Quit")) == nil)
        #expect(try await gone(w, "Quit"))
    }

    @Test func whatAClickLeavesOutIsNotGone() async throws {
        let w = world(ElementInfo(ref: "e-1", depth: 0, role: "Window", name: "Downloading", frame: place), ElementInfo(ref: "e-2", depth: 1, role: "Button", name: "Stop"))
        #expect(try await !gone(w, "Downloading"))
        #expect(try await !gone(w, "Stop"))
        #expect(try await gone(w, "Done"))
        #expect(try await !gone(w, role: "Window", "Downloading"))
        #expect(try await there(w, .init(.element, role: "Window", name: "Downloading")) == "e-1")
    }
}
