import ArgumentParser
import Foundation
import ViyProtocol

/// How an error is told on standard error. Agents often keep only the last line of an output (`| tail -1`), so that line
/// alone says what went wrong and what to do about it; everything else comes before it.
enum Failure {
    static func text(_ e: ViyError) -> String {
        var lines = e.message.split(separator: "\n").map(String.init), before: [String] = []
        // Of several actions: which one failed is a detail, why it failed is not.
        if lines.count > 1, lines[0].wholeMatch(of: /Action \d+ of \d+ failed\. .*/) != nil { before.append(lines.removeFirst()) }
        var why = lines.isEmpty ? e.code.rawValue : lines.removeFirst()
        if !lines.isEmpty, why.hasSuffix(":") {
            // "It ended. Last log lines:" — what announces the list stays with the list; a dot inside of quotes ends nothing.
            if let end = why.range(of: ". ", options: .backwards), !why[end.upperBound...].contains("\"") {
                before.append(String(why[end.upperBound...])); why = String(why[..<end.lowerBound]) + "."
            } else { why = why.dropLast() + "." }
        }
        return last(before + lines, why, e.hint)
    }

    /// Words of the command line that can't be read; nil for everything else, such as 64 as the code of a command in the VM.
    static func badWords(_ error: any Error) -> String? {
        guard !(error is ExitCode), Viy.exitCode(for: error) == .validationFailure else { return nil }
        return text(Viy.message(for: error), usage: Viy.fullMessage(for: error))
    }

    /// The usage first.
    static func text(_ message: String, usage: String) -> String {
        var before = usage
        if let r = before.range(of: "Error: " + message), r.lowerBound == before.startIndex { before.removeSubrange(r) }
        var lines = before.split(separator: "\n").map(String.init), hint: String?
        // The library ends with "See 'viy input --help' for more information."
        if let l = lines.last?.trimmingCharacters(in: .whitespaces), l.hasPrefix("See '") { hint = l; lines.removeLast() }
        return last(lines, message, hint)
    }

    private static func last(_ before: [String], _ why: String, _ hint: String?) -> String {
        func one(_ s: String) -> String { s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ") }
        var out = "viy: " + one(why)
        if let hint, !hint.isEmpty { out += (".!?…:;".contains(out.last!) ? " " : ". ") + one(hint) }
        return (before.map { "     " + $0 } + [out]).joined(separator: "\n") + "\n"
    }
}
