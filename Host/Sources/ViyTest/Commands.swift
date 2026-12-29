import Foundation
import Testing
import ViyProtocol

extension VM {
    /// Runs a line of the shell until it ends with this code and has `output` in what it writes: for files, settings and everything else that the screen does not show.
    /// It may run many times, so it should only look: `try await vm.expect(run: "cat ~/note.txt", output: "Hello")`.
    public func expect(run line: String, status: Int32 = 0, output: String? = nil, within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            var last: Ran?
            let ok = try await poll(within) { () -> Bool? in
                let ran = try await exec(ExecRequest(shell: line, timeout: max(10, within))).ran
                last = ran
                return ran.status == status && !ran.timedOut && output.map { ran.output.contains($0) } != false ? true : nil
            }
            guard ok == nil else { return }
            func beginning(_ s: String) -> String { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.count > 500 ? t.prefix(500) + "…" : t }
            var out = "Waited \(seconds(within)) in vain for: \(line)" + (output.map { " to write \"\($0)\"" } ?? " to end with \(status)") + "."
            if let last { out += last.timedOut ? "\nIt did not end." : "\nIt ended with \(last.status)" + (beginning(last.output).isEmpty ? " and wrote nothing." : " and wrote: \(beginning(last.output))") + (beginning(last.errors).isEmpty ? "" : "\nErrors: \(beginning(last.errors))") }
            throw VMTestError(message: out)
        }
    }

    /// Pastes with Cmd+V where the focus is. Any language, and long texts at once.
    public func paste(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.input([.paste(text)]) }
    }
}
