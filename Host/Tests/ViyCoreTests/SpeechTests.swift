import Foundation
import Testing
@testable import ViyCore

@Suite struct SpeechTests {
    static let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
    /// Files with texts for the person at the Mac. Only the application speaks other languages than English.
    static func files() throws -> [URL] {
        var out: [URL] = []
        for folder in ["ViyVMApp", "ViyRunner", "ViyCore"] {
            let all = FileManager.default.enumerator(at: sources.appending(path: folder), includingPropertiesForKeys: nil)
            while let u = all?.nextObject() as? URL { if u.pathExtension == "swift", !u.lastPathComponent.hasPrefix("Words") { out.append(u) } }
        }
        return out
    }
    private func holes(_ s: String) -> Set<String> { Set(s.matches(of: /%\d/).map { String($0.output) }) }

    @Test func everyTextHasATranslation() throws {
        var used = Set<String>()
        for f in try Self.files() {
            for m in try String(contentsOf: f, encoding: .utf8).matches(of: /\btr\("((?:[^"\\]|\\.)*)"/) { used.insert(String(m.output.1).replacing("\\n", with: "\n")) }
        }
        #expect(used.count > 200)
        #expect(Words.all.count == Words.uk.count, "twice: \(Dictionary(grouping: Words.all, by: \.0).filter { $1.count > 1 }.keys)")
        #expect(used.subtracting(Words.uk.keys).sorted() == [], "no translation")
        #expect(Set(Words.uk.keys).subtracting(used).sorted() == [], "not used any more")
        for (en, uk) in Words.uk { #expect(holes(en) == holes(uk), "\(en)") }
    }

    @Test func noTextSkipsTheTable() throws {
        for f in try Self.files() {
            for (n, line) in try String(contentsOf: f, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated() where line.contains(/[А-Яа-яІіЇїЄєҐґ]/) && !line.contains("Text(verbatim:") {
                Issue.record("\(f.lastPathComponent):\(n + 1) \(line)")
            }
        }
    }

    @Test func partsAreNotReadAsHoles() {
        #expect(Speech.text("%1 % lost, %2", [5, "%1"], in: .en) == "5 % lost, %1")
        #expect(Speech.text("no such text %1", ["x"], in: .uk) == "no such text x")
        #expect(Speech.text("%1", [], in: .en) == "%1" && Speech.text("%3", [1], in: .en) == "%3")
        #expect(Speech.text("Stop “%1”?", ["a"], in: .uk) == "Зупинити «a»?")
    }

    @Test func theSystemDecidesWhenAsked() {
        #expect(Speech.language(for: .system, system: ["uk-UA", "en"]) == .uk && Speech.language(for: .system, system: ["en-US", "uk-UA"]) == .en)
        #expect(Speech.language(for: .system, system: ["pl"]) == .en && Speech.language(for: .uk, system: ["en"]) == .uk)
    }

    @Test func theSettingsKeepWhatOthersWrote() throws {
        let t = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); defer { try? FileManager.default.removeItem(at: t) }
        try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
        try Data(#"{"home":"/tmp/x","later":[1,2],"language":"xx"}"#.utf8).write(to: t.appending(path: "settings.json"))
        #expect(Preferences.read(support: t).home == "/tmp/x" && Preferences.read(support: t).language == nil)
        try Preferences.update(support: t) { $0.language = .uk }
        try Home.save(URL(filePath: "/tmp/y"), support: t)
        let all = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: t.appending(path: "settings.json"))) as? [String: Any])
        #expect(all["later"] as? [Int] == [1, 2] && all["home"] as? String == "/tmp/y" && all["language"] as? String == "uk")
        try Preferences.update(support: t) { $0.language = nil }
        #expect(Preferences.read(support: t).language == nil && Preferences.read(support: t).home == "/tmp/y")
    }

    @Test func datesFollowTheChoice() {
        let d = Date(timeIntervalSince1970: 1_798_000_000)
        #expect(Speech.$fixed.withValue(.uk) { Speech.date(d) }.contains("груд") && Speech.$fixed.withValue(.en) { Speech.date(d) }.contains("Dec"))
    }
}
