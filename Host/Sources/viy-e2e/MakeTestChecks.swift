import Foundation
import ViyCore
import ViyProtocol

/// Works with Probe the way an agent does, by names and by coordinates and with a mistake, makes a test from it, and runs that test on a new VM.
/// To be started in the folder of the repository, after Examples/build-probe.sh. The first run also builds ViyTest.
func makeTestChecks(_ home: Home, _ image: String) throws {
    let app = URL(filePath: ProcessInfo.processInfo.environment["VIY_PROBE"] ?? "Examples/.build/Probe.app").standardizedFileURL, name = LiveVM.name("maketest", image)
    guard FileManager.default.fileExists(atPath: app.path) else { throw Failure("no \(app.path): run Examples/build-probe.sh first") }
    guard image.hasSuffix("-ax") else { throw Failure("\(image) has no Accessibility; take an image that ends in -ax") }

    var made = ""
    try withVM(LiveVM(home: home, image: image, name: name)) { vm in
        try vm.start(waitForGuest: true); try vm.waitDesktop()
        func client(_ who: String) throws -> ExpectationCheck.Call { let c = try VMClient(home: home, vm: name, clientId: who); return { try c.call($0, $1, timeout: $2).result } }
        let agent = try client("mcp-e2e")
        func input(_ actions: InputAction...) throws { _ = try agent("vm.input", JSONValue(encoding: ["actions": actions]), 120) }
        func place(_ id: String) throws -> (x: Double, y: Double) {
            let list: ElementList = try agent("vm.elements", JSONValue(encoding: ElementsRequest(limit: 2000)), 60).decode()
            guard let f = list.all.first(where: { $0.identifier == id })?.frame else { throw vm.failed("no element \(id)") }
            return (f.x + min(10, f.width / 2), f.y + f.height / 2)
        }

        _ = try agent("vm.copy", JSONValue(encoding: CopyRequest(direction: .toVM, hostPath: app.path, vmPath: "/Applications/Probe.app")), 600)
        _ = try agent("vm.conditions_set", JSONValue(encoding: ConditionChange(timeZone: "Asia/Tokyo", appearance: .dark)), 120)
        // By its path: right after the copy macOS does not always know it by its name.
        let opened: ExecResult = try agent("vm.exec", JSONValue(encoding: ExecRequest(command: ["/usr/bin/open", "/Applications/Probe.app"])), 60).decode()
        guard opened.status == 0 else { throw Failure("Probe was not opened: \(opened.errors)") }
        try input(.clickElement(ElementTarget(role: "Button", id: "later"), button: .left, count: 1, modifiers: [], ms: 30_000), .waitFor(WaitCondition(.element, value: "saved later", id: "status"), ms: 10_000))
        if (try? input(.clickElement(ElementTarget(role: "Button", name: "Store"), button: .left, count: 1, modifiers: [], ms: 500))) != nil { throw Failure("there is no button Store") }
        let field = try place("name"), box = try place("remember")
        try input(.click(x: field.x, y: field.y), .type("Olena"), .click(x: box.x, y: box.y))
        let save = try place("save")
        try input(.click(x: save.x, y: save.y))

        // What the look before a click costs. Tests get none.
        func median(_ call: ExpectationCheck.Call) throws -> Double {
            let status = try place("status")
            let times = try (0..<9).map { _ in
                let began = Date()
                _ = try call("vm.input", JSONValue(encoding: ["actions": [InputAction.click(x: status.x, y: status.y)]]), 30)
                return Date().timeIntervalSince(began)
            }
            return times.sorted()[4]
        }
        let without = try median(client("test-e2e")), with = try median(client("other-e2e"))
        vm.log(String(format: "a click takes %.3f s, and %.3f s with the look for the journal", without, with))
        guard with - without < 0.3 else { throw Failure("the look before a click takes too long") }

        let expect = [TestExpectation(element: ElementTarget(id: "status"), value: .string("saved Olena, remembered")), TestExpectation(element: ElementTarget(id: "remember"), value: .bool(true)), TestExpectation(command: "pgrep -x Probe")]
        let from = try MadeTest.source(name, home: home, you: "mcp-e2e", agent)
        do { _ = try MadeTest(from.page, client: "mcp-e2e", name: "saves", expect: [TestExpectation(file: "/there/is/none")], from.call); throw Failure("a wrong expectation was taken") } catch let e as ViyError { vm.log("refused as it should be: \(e.message)") }
        let test = try MadeTest(from.page, client: "mcp-e2e", name: "saves with remember", expect: expect, from.call)
        made = test.text
        print(made + test.lines.joined(separator: "\n"))
        for part in [#"vm.install("#, #"conditions.set(.timeZone("Asia/Tokyo"), .appearance(.dark))"#, #"button(id: "later").click("#, #"textField(id: "name").type("Olena")"#, #"checkBox(id: "remember").click()"#, #"button(id: "save").click()"#, #".expect(.value("saved Olena, remembered")"#] where !made.contains(part) {
            throw Failure("the test does not have \(part)")
        }
        guard !made.contains("click(x:"), !made.contains("Store") else { throw Failure("coordinates or the failed click are in the test") }
        try vm.stop()
    }

    // A project of its own, as a user has one. Its folder stays, so that only the first run builds everything.
    let folder = URL(filePath: "Examples/.build/made-test").standardizedFileURL, tests = folder.appending(path: "Tests/Made")
    try FileManager.default.createDirectory(at: tests, withIntermediateDirectories: true)
    try """
        // swift-tools-version:6.2
        import PackageDescription
        let package = Package(name: "Made", platforms: [.macOS("15.0")], dependencies: [.package(name: "ViyVM", path: "\(URL(filePath: ".").standardizedFileURL.path)")],
                              targets: [.testTarget(name: "Made", dependencies: [.product(name: "ViyTest", package: "ViyVM")])])
        """.write(to: folder.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
    try made.write(to: tests.appending(path: "Made.swift"), atomically: true, encoding: .utf8)
    let p = Process(); p.executableURL = URL(filePath: "/usr/bin/swift"); p.arguments = ["test", "--package-path", folder.path]
    // Otherwise macOS chooses among all ViyVM.app on this Mac, and may take one of another build.
    p.environment = ["VIY_APP": Programs.app?.path ?? ""].merging(ProcessInfo.processInfo.environment) { $1 }.merging(["VIY_TEST_IMAGE": image]) { $1 }
    try p.run(); p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw Failure("the test made from the work did not pass") }
}
