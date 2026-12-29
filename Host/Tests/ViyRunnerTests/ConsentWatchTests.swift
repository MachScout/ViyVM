import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

/// A screen with a question of macOS, or none.
@MainActor private final class AskingScreen: WaitSource {
    var question: String?, second: String?, accessibility = true, holes = false
    private(set) var reads = 0
    /// Of the seen text; as text recognition gives it.
    var recognized: String?
    /// The question is answered after so many looks.
    var answeredAfter = Int.max
    private(set) var looks = 0

    func status(brief: Bool) async -> VMStatus {
        looks += 1
        if looks > answeredAfter { question = nil }
        var s = VMStatus(name: "vm", state: .guestReady, display: Rect(x: 0, y: 0, width: 100, height: 100), screenSource: nil)
        s.accessibility = accessibility
        s.windows = question == nil ? [] : [WindowInfo(id: "w1", app: AppInfo(pid: 1, name: "UserNotificationCenter", bundleID: SettingsRun.notes), title: "", frame: s.display, layer: 0)]
        return s
    }
    func elements(_ r: ElementsRequest) async throws -> ElementList {
        ElementList(elements: holes ? [] : [ElementInfo(ref: "e-1", depth: 0, role: "Window"), ElementInfo(ref: "e-2", depth: 1, role: "StaticText", value: .string(question ?? "")), ElementInfo(ref: "e-3", depth: 1, role: "StaticText", value: .string(second ?? ""))], truncated: holes ? ["no_answer"] : [])
    }
    func texts(in region: Rect?, enough: @escaping @Sendable ([RecognizedText]) -> Bool) async throws -> [RecognizedText] { reads += 1; return (recognized ?? "").split(separator: "\n").map { RecognizedText(text: String($0), frame: Rect(x: 0, y: 0, width: 1, height: 1)) } }
    let events = EventLog(run: "r"), networkCursor: String? = nil
    func network(_ c: WaitCondition, since: String) throws -> WaitFound? { nil }
    func glance() async -> (cells: [UInt8], columns: Int)? { nil }
    func act(_ r: ElementActionRequest) async throws {}
    func shown(_ e: ElementInfo) -> ElementInfo { e }
}

@Suite @MainActor struct ConsentWatchTests {
    private static let ours = "“viy-guest-daemon” would like to access files in your Desktop folder."

    /// A command that runs until it is ended, or for so many looks.
    private func run(_ screen: AskingScreen, looks: Int = 1000, waits: Bool = true) async -> (ended: Bool, question: String?, asked: Int) {
        final class Command { var ended = false, asked = 0 }
        let c = Command()
        // Counted in looks and not in seconds: other tests may keep the main actor busy.
        let r = await ConsentWatch(source: screen, pace: 0.01).during({
            while !c.ended, screen.looks < looks { try await Task.sleep(for: .milliseconds(2)) }
            return c.ended
        }, end: { c.asked += 1; c.ended = waits; return waits })
        #expect(r.ended == c.ended)
        return ((try? r.result.get()) ?? false, r.question, c.asked)
    }

    @Test func aCommandThatWaitsForAnAnswerIsEnded() async {
        for question in [Self.ours, "“ViyGuestTools” would like to access files in your Desktop folder."] {
            let screen = AskingScreen()
            screen.question = question
            let r = await run(screen)
            #expect(r.ended && r.question == question && screen.reads == 0)
        }
    }

    @Test func withoutAccessibilityTheScreenIsRead() async {
        for holes in [false, true] {
            let screen = AskingScreen()
            screen.question = Self.ours; screen.accessibility = holes; screen.holes = holes
            // Another dash and a line that ends in the name, as seen by text recognition.
            screen.recognized = "“viy-guest–\ndaemon” möchte auf Dateien zugreifen"
            let r = await run(screen)
            #expect(r.ended && r.question?.contains("möchte") == true && screen.reads == 1)
        }
    }

    /// Seen on 14.6.1: a command waited for Desktop, and only the question that an earlier one had left was told.
    @Test func allOpenQuestionsAreTold() async {
        let screen = AskingScreen(), other = "“ViyGuestTools” wants access to control “System Events”."
        screen.question = Self.ours; screen.second = other
        #expect(await run(screen).question == Self.ours + " " + other)
    }

    @Test func otherQuestionsAndAnsweredOnesEndNothing() async {
        let other = AskingScreen()
        other.question = "“Probe” would like to access files in your Desktop folder."
        #expect(await run(other, looks: 20) == (false, nil, 0))
        let answered = AskingScreen()
        answered.question = Self.ours; answered.answeredAfter = 1
        #expect(await run(answered, looks: 20) == (false, nil, 0))
        #expect(await run(AskingScreen(), looks: 20) == (false, nil, 0))
    }

    /// Seen on 14.6.1: the question of a command that was ended stays on the screen, and the next command has nothing to do with it.
    @Test func aQuestionLeftFromAnotherCommandEndsNothing() async throws {
        let screen = AskingScreen()
        screen.question = Self.ours
        let r = await run(screen, looks: 40, waits: false)
        #expect(!r.ended && r.question == Self.ours && (1...8).contains(r.asked))
        let done = try JSONValue(encoding: ExecResult(status: 0, output: "a", errors: ""))
        #expect(try CommandMethods.told(done, Self.ours, false, knows: true) == done)
        let late = try JSONValue(encoding: ExecResult(status: 137, output: "", errors: "", timedOut: true))
        // The guest tools have said that it does not wait for it, as far as they can tell: the question is named and not blamed.
        let named: ExecResult = try CommandMethods.told(late, Self.ours, false, knows: true).decode()
        #expect(named.timedOut && named.asked == nil && named.hint?.contains(Self.ours) == true && named.hint?.contains("not known") == true)
        #expect(try CommandMethods.told(late, nil, false, knows: true) == late)
        // Older ones can't tell.
        #expect((try CommandMethods.told(late, Self.ours, false, knows: false).decode() as ExecResult).asked == Self.ours)
    }

    /// A command in the background gets a question as its own only when the guest tools say that it waits.
    @Test func onlyTheOneThatWaitsIsToldToWait() {
        let job = CommandState(id: "c1-abcd", running: true, seconds: 4), waits = CommandMethods.told(job, Self.ours, waits: true), server = CommandMethods.told(job, Self.ours, waits: false)
        #expect(waits.asked == Self.ours && waits.hint == ConsentWatch.hint)
        #expect(server.asked == nil && server.hint?.contains("not known") == true)
    }

    /// The question of another command is there, and this one ends while the guest tools are still reading their log.
    @Test func aResultDoesNotWaitForTheLog() async {
        let screen = AskingScreen()
        screen.question = Self.ours
        final class Call { var began = false, go: CheckedContinuation<Void, Never>? }
        let call = Call()
        let r = await ConsentWatch(source: screen, pace: 0.01, grace: 0.1).during({
            while !call.began { try await Task.sleep(for: .milliseconds(2)) }
            return 7
        // Like a call to the guest, which nothing cancels.
        }, end: { await withCheckedContinuation { call.go = $0; call.began = true }; return true })
        #expect((try? r.result.get()) == 7 && !r.ended)
        call.go?.resume()
    }

    @Test func aRefusalIsExplained() throws {
        func hint(_ status: Int32, _ output: String, _ errors: String) throws -> String? { (try CommandMethods.told(JSONValue(encoding: ExecResult(status: status, output: output, errors: errors)), nil, false, knows: true).decode() as ExecResult).hint }
        // Seen on 27.3.1 and 14.6.1.
        #expect(try hint(1, "", "ls: /Users/admin/Library/Containers/com.apple.TextEdit/Data: Operation not permitted\n") != nil)
        #expect(try hint(1, "", "Error: Could not write domain /Users/admin/Library/Containers/com.apple.TextEdit/Data/Library/Preferences/com.apple.TextEdit; exiting\n") != nil)
        #expect(try hint(1, "", "Error: unable to open database \"/Library/Application Support/com.apple.TCC/TCC.db\": authorization denied\n") != nil)
        #expect(try hint(0, "setremotelogin: Turning Remote Login on or off requires Full Disk Access privileges.\n", "") != nil)
        #expect(try hint(1, "", "ls: x: No such file or directory\n") == nil && hint(0, "Operation not permitted", "") == nil)
    }

    @Test func olderClientsSeeThatItDidNotEndByItself() throws {
        let plain = try JSONValue(encoding: ExecResult(status: 143, output: "a", errors: ""))
        #expect(try CommandMethods.told(plain, nil, false, knows: true) == plain)
        let r: ExecResult = try CommandMethods.told(plain, Self.ours, true, knows: true).decode()
        #expect(r.timedOut && r.asked == Self.ours && r.output == "a" && r.hint?.contains("full_disk_access \(PermissionRequest.guestTools)") == true)
    }
}

@Suite struct PermissionScriptTests {
    private struct Found: Decodable { var path: String; var twins: [String] }
    private func find(_ words: String...) throws -> Found {
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/osascript"); p.arguments = ["-l", "JavaScript", "-e", PermissionSubject.script] + words; p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return try JSONDecoder().decode(Found.self, from: data)
    }

    /// Safari in /Applications is a link to where macOS keeps it.
    @Test func aLinkToAnApplicationIsNoTwin() throws {
        let files = FileManager.default, folder = files.temporaryDirectory.appending(path: "viy-twins-\(UUID().uuidString)")
        defer { try? files.removeItem(at: folder) }
        for name in ["real/Browser.app/Contents", "linked", "other/Browser.app/Contents"] { try files.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true) }
        let app = folder.appending(path: "real/Browser.app").path, linked = folder.appending(path: "linked").path, other = folder.appending(path: "other").path
        try files.createSymbolicLink(atPath: linked + "/Browser.app", withDestinationPath: app)
        #expect(try find("com.example.browser", app, linked).twins.isEmpty)
        // Found by the link, too.
        #expect(try find("com.example.browser", linked + "/Browser.app", folder.appending(path: "real").path).twins.isEmpty)
        // Another one of that name still is one.
        #expect(try find("com.example.browser", app, linked, other).twins == [other + "/Browser.app"])
    }
}
