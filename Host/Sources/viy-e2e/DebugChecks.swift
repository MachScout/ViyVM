import Foundation
import ViyCore
import ViyProtocol

/// Builds a small Xcode project on this Mac and runs it in the VM: a normal end, an exit code, a crash of an application and of a command
/// line tool with file and line, a second run in place of the first, and an end by request. Needs Xcode.
func debugChecks(_ home: Home, _ image: String) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "viy-sample-\(getpid())"), files = FileManager.default
    defer { try? files.removeItem(at: folder) }
    for (path, text) in [("Sample.xcodeproj/project.pbxproj", project), ("Sample/main.swift", application), ("Tool/main.swift", tool)] {
        let f = folder.appending(path: path)
        try files.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: f)
    }
    func line(_ part: String, _ text: String) -> Int { text.components(separatedBy: "\n").firstIndex { $0.contains(part) }! + 1 }

    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("debug", image))) { vm in
        try vm.start(waitForGuest: true); try vm.waitDesktop()
        let call: DebugRun.Call = { try vm.client.call($0, $1, timeout: $2).result }
        func start(_ scheme: String, _ arguments: String..., environment: [String: String] = [:]) throws -> DebugRun {
            try DebugRun.start(XcodeProject(folder.path, scheme: scheme), vm: vm.name, arguments: arguments, environment: environment, call)
        }
        func check(_ what: String, _ s: DebugRun.State, _ fits: (DebugRun.State) -> Bool) throws {
            vm.log("\(what): " + (s.lines + [s.command.output, s.command.errors]).joined(separator: "\n").replacing("\n", with: "\n    "))
            guard fits(s) else { throw Failure(what) }
        }
        // The project is built here for the first time, so the times of the next ones are more telling.
        try check("an end", start("Sample", "ok", "two words", "$HOME'\"", environment: ["GREETING": "a=b c", "TOKEN": "hunter-22"]).wait(60, call)) {
            $0.command.status == 0 && $0.signal == nil && $0.command.output == "ready ok|two words|$HOME'\" a=b c\n" && $0.command.errors.contains("active true")
        }
        try check("an exit code", start("Sample", "three").wait(60, call)) { $0.command.status == 3 && $0.signal == nil && $0.crash == nil }
        let crashed = try start("Sample", "crash").wait(60, call)
        // How macOS writes them decides whether files and lines are found.
        if let r = crashed.crash?.report { vm.log("paths in the report: " + (try vm.client.call("vm.exec", ExecRequest(command: ["/usr/bin/grep", "Sample.app", r])).result.decode() as ExecResult).output) }
        try check("a crash", crashed) {
            guard let c = $0.crash, $0.signal == SIGTRAP || $0.signal == SIGILL else { return false }
            return $0.command.output.hasPrefix("ready crash") && c.cause.contains("SIGTRAP") && c.stack.contains { $0.hasSuffix("/Sample/main.swift:\(line("func total", application)))") } && c.stack.contains { $0.hasSuffix("/Sample/main.swift:\(line("// here", application)))") }
        }
        // Two at once: the report about the first one comes while the second is waited for.
        let early = try start("tool", "crash"), late = try start("tool", "crash"), lateEnd = try late.wait(60, call), earlyEnd = try early.wait(60, call)
        try check("the first of two crashes", earlyEnd) { $0.crash != nil }
        try check("the second of two crashes", lateEnd) { $0.crash?.report != nil && $0.crash?.report != earlyEnd.crash?.report && $0.command.output == "tool crash\n" && $0.crash?.stack.contains { $0.hasSuffix("/Tool/main.swift:\(line("func deep", tool)))") } == true }
        try check("a code like that of a signal", start("tool", "like a signal").wait(60, call)) { $0.command.status == 143 && $0.signal == nil && $0.lines[0].contains("may also mean SIGTERM") }
        try check("an exit code of a tool", start("tool", "seven").wait(60, call)) { $0.command.status == 7 && $0.crash == nil }

        let first = try start("Sample", "stay")
        try check("it goes on", first.wait(5, call)) { $0.command.running }
        let second = try start("Sample", "stay")
        try check("the first ends for the second", first.wait(5, call)) { $0.command.status == 128 + SIGTERM && $0.crash == nil }
        let _: CommandState = try vm.client.call("vm.exec_look", ExecRequest(id: second.id, stop: true)).result.decode()
        try check("ended by request", second.wait(5, call)) { !$0.command.running && $0.command.stopped == true && $0.crash == nil }

        try Data((application + "let wrong: Int = \"text\"\n").utf8).write(to: folder.appending(path: "Sample/main.swift"))
        do { _ = try start("Sample"); throw Failure("a wrong program was built") } catch let e as ViyError where e.code == .buildFailed && e.message.contains("main.swift:") { vm.log("a build that fails: \(e.message)") }
        try vm.stop()
        let journal = try home.journals(of: vm.name).map { try String(contentsOf: $0.url, encoding: .utf8) }.joined()
        guard journal.contains("vm.exec_secret"), journal.contains("TOKEN=…"), !journal.contains("hunter-22") else { throw Failure("the journal has the arguments, or nothing about the run") }
    }
}

private let application = #"""
    import AppKit
    struct Order { var items: [Int] }
    func total(_ o: Order) -> Int { o.items[3] }
    final class D: NSObject, NSApplicationDelegate {
        let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        func applicationDidFinishLaunching(_: Notification) {
            w.title = "Sample"; w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            print("ready", CommandLine.arguments.dropFirst().joined(separator: "|"), ProcessInfo.processInfo.environment["GREETING"] ?? "-")
            let how = CommandLine.arguments.dropFirst().first ?? ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                FileHandle.standardError.write(Data("active \(NSApp.isActive)\n".utf8))
                switch how { case "ok": exit(0); case "three": exit(3)
                case "crash": print(total(Order(items: [1]))) // here
                case "stay": break
                default: NSApp.terminate(nil) }
            }
        }
    }
    let d = D(); NSApplication.shared.delegate = d; NSApplication.shared.setActivationPolicy(.regular); NSApp.run()
    """#

private let tool = #"""
    import Foundation
    print("tool", CommandLine.arguments.dropFirst().joined(separator: "|"))
    func deep(_ n: Int) -> Int { let a = [1]; return a[n] }
    if CommandLine.arguments.contains("crash") { print(deep(7)) }
    if CommandLine.arguments.contains("seven") { exit(7) }
    if CommandLine.arguments.contains("like a signal") { exit(143) }
    """#

/// An application and a command line tool, as Xcode 16 and later write them.
private let project = #"""
    // !$*UTF8*$!
    { archiveVersion = 1; classes = {}; objectVersion = 77; rootObject = A0;
     objects = {
      A0 = {isa = PBXProject; buildConfigurationList = AC; compatibilityVersion = "Xcode 16.0"; mainGroup = A1; productRefGroup = A2; projectDirPath = ""; projectRoot = ""; targets = (A5, B5); };
      A1 = {isa = PBXGroup; children = (A3, B3, A2); sourceTree = "<group>"; };
      A2 = {isa = PBXGroup; children = (A4, B4); name = Products; sourceTree = "<group>"; };
      A3 = {isa = PBXFileSystemSynchronizedRootGroup; path = Sample; sourceTree = "<group>"; };
      B3 = {isa = PBXFileSystemSynchronizedRootGroup; path = Tool; sourceTree = "<group>"; };
      A4 = {isa = PBXFileReference; explicitFileType = wrapper.application; path = Sample.app; sourceTree = BUILT_PRODUCTS_DIR; };
      B4 = {isa = PBXFileReference; explicitFileType = "compiled.mach-o.executable"; path = tool; sourceTree = BUILT_PRODUCTS_DIR; };
      A5 = {isa = PBXNativeTarget; buildConfigurationList = AD; buildPhases = (A6); buildRules = (); dependencies = (); fileSystemSynchronizedGroups = (A3); name = Sample; productName = Sample; productReference = A4; productType = "com.apple.product-type.application"; };
      B5 = {isa = PBXNativeTarget; buildConfigurationList = BD; buildPhases = (B6); buildRules = (); dependencies = (); fileSystemSynchronizedGroups = (B3); name = tool; productName = tool; productReference = B4; productType = "com.apple.product-type.tool"; };
      A6 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
      B6 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
      AC = {isa = XCConfigurationList; buildConfigurations = (A7); defaultConfigurationName = Debug; };
      AD = {isa = XCConfigurationList; buildConfigurations = (A8); defaultConfigurationName = Debug; };
      BD = {isa = XCConfigurationList; buildConfigurations = (B8); defaultConfigurationName = Debug; };
      A7 = {isa = XCBuildConfiguration; name = Debug; buildSettings = { SDKROOT = macosx; MACOSX_DEPLOYMENT_TARGET = 13.0; SWIFT_VERSION = 5.0; SWIFT_OPTIMIZATION_LEVEL = "-Onone"; ONLY_ACTIVE_ARCH = YES; DEBUG_INFORMATION_FORMAT = dwarf; ENABLE_DEBUG_DYLIB = YES; ALWAYS_SEARCH_USER_PATHS = NO; CODE_SIGN_IDENTITY = "-"; CODE_SIGN_STYLE = Manual; }; };
      A8 = {isa = XCBuildConfiguration; name = Debug; buildSettings = { PRODUCT_NAME = "$(TARGET_NAME)"; PRODUCT_BUNDLE_IDENTIFIER = "com.example.viyvm.sample"; GENERATE_INFOPLIST_FILE = YES; }; };
      B8 = {isa = XCBuildConfiguration; name = Debug; buildSettings = { PRODUCT_NAME = "$(TARGET_NAME)"; }; };
     };
    }
    """#
