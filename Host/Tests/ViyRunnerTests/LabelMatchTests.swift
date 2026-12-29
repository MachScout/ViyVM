import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

@Suite @MainActor struct LabelMatchTests {
    private func e(_ depth: Int, _ role: String, _ name: String? = nil, value: JSONValue? = nil, ref: String, at f: (Double, Double, Double, Double)) -> ElementInfo {
        ElementInfo(ref: ref, depth: depth, role: role, name: name, value: value, actions: role == "StaticText" ? [] : ["press"], frame: Rect(x: f.0, y: f.1, width: f.2, height: f.3))
    }
    private var settings: [ElementInfo] {
        [e(0, "Window", "Settings", ref: "w", at: (0, 40, 600, 400)), e(1, "CheckBox", value: .int(1), ref: "dns", at: (20, 100, 16, 16)), e(1, "StaticText", value: .string("Allow DNS:"), ref: "dns text", at: (42, 100, 80, 16)),
         e(1, "CheckBox", value: .int(0), ref: "sim", at: (20, 130, 16, 16)), e(1, "StaticText", value: .string("Allow Simulator"), ref: "sim text", at: (42, 130, 80, 16))]
    }

    @Test func aTextFindsItsControlForAClick() async throws {
        // From guest tools that know nothing of labels.
        let w = WaitTests.World(); w.list = ElementList(elements: settings)
        w.windows = [WindowInfo(id: "w1", app: AppInfo(pid: 2, name: "LuLu"), title: "Settings", frame: Rect(x: 0, y: 40, width: 600, height: 400), layer: 0)]
        let f = try await ElementFinder(source: w, interval: 0.02).find(.init(name: "Allow Simulator"))
        #expect(f.element.ref == "sim" && f.point == (28, 138) && f.element.label == "Allow Simulator")
    }

    @Test func theListShowsThem() {
        #expect(ElementList(elements: settings).lines[1] == "dns\t  CheckBox label \"Allow DNS:\" = 1 (press) 20,100 16×16")
        #expect(ElementTarget().missing(in: ElementTree(settings.labelled())).near == ["CheckBox \"Allow DNS:\" = 1", "CheckBox \"Allow Simulator\" = 0"])
    }
}
