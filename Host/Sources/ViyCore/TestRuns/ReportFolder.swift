import Foundation
import ViyProtocol

/// The folder of the report. Everything in it is named from there, so it can be moved, packed and downloaded.
enum ReportFolder {
    static let own = ["index.html", "junit.xml", "report.json", "summary.md", "files"]

    /// Takes the last report away. A folder with something else in it is left alone.
    static func prepare(_ out: URL) throws {
        let fm = FileManager.default, there = (try? fm.contentsOfDirectory(atPath: out.path))?.filter { $0 != ".DS_Store" } ?? []
        let old = try? TestReport(contentsOf: out)
        let mine = there.filter(own.contains)
        guard mine.isEmpty || old != nil else {
            throw ViyError(.badRequest, "\(out.path) has \(mine.joined(separator: ", ")), but not from viy test.", hint: "Choose another folder with --out.")
        }
        do {
            for name in mine { try fm.removeItem(at: out.appending(path: name)) }
            try fm.createDirectory(at: out.appending(path: "files"), withIntermediateDirectories: true)
        } catch { throw ViyError(.badRequest, "Can't write into \(out.path): \(error.localizedDescription)") }
    }

    static func write(_ r: TestReport, to out: URL) throws {
        for (name, text) in [("report.json", String(decoding: try r.json, as: UTF8.self)), ("index.html", TestPage.html(r)), ("junit.xml", JUnit.xml(r)), ("summary.md", TestSummary.markdown(r))] {
            try Data(text.utf8).write(to: out.appending(path: name), options: .atomic)
        }
    }
}

/// Gives the files of tests names that every system and `upload-artifact` of GitHub take, and that say what they are.
enum Attachments {
    /// `path` is where they go, from the folder of the report. A file that is not there keeps its name and gets no path.
    static func move(_ results: inout [TestResult], to out: URL, _ path: String) throws {
        var taken: Set<String> = []
        let to = out.appending(path: path)
        for r in results.indices {
            for a in results[r].attempts.indices {
                for f in results[r].attempts[a].files.indices {
                    let file = results[r].attempts[a].files[f]
                    results[r].attempts[a].files[f].path = ""
                    guard !file.path.isEmpty, FileManager.default.fileExists(atPath: file.path) else { continue }
                    let wanted = clean(file.name) as NSString
                    var name = wanted as String, n = 1
                    // Two tests of one name attach files of one name; a different case is no difference on most disks.
                    while !taken.insert(name.lowercased()).inserted { n += 1; name = wanted.deletingPathExtension + "-\(n)" + (wanted.pathExtension.isEmpty ? "" : "." + wanted.pathExtension) }
                    try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
                    try FileManager.default.moveItem(atPath: file.path, toPath: to.appending(path: name).path)
                    results[r].attempts[a].files[f].path = "\(path)/\(name)"
                }
            }
        }
    }

    static func clean(_ name: String) -> String {
        let s = String(name.map { c in c.isNewline || "\"<>|*?:\\/%#`".contains(c) || c.unicodeScalars.contains { $0.value < 32 } ? "-" : c }).trimmingCharacters(in: .whitespaces)
        let short = s.count > 120 ? String(s.prefix(100)) + (((s as NSString).pathExtension).isEmpty ? "" : "." + (s as NSString).pathExtension.prefix(10)) : s
        return short.isEmpty || short.hasPrefix(".") ? "file\(short)" : short
    }
}
