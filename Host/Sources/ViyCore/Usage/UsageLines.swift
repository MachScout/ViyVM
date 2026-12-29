import Foundation
import ViyProtocol

/// `0.4 s`, `42 s`, `11 min 13 s`, `1 h 4 min`
func duration(_ s: Double) -> String {
    let n = Int(s.rounded())
    if s < 9.95 { return "\((s * 10).rounded() / 10) s" }
    if n < 60 { return "\(n) s" }
    if n < 3600 { return "\(n / 60) min \(n % 60) s" }
    return "\(n / 3600) h \(n % 3600 / 60) min"
}

/// `840`, `8.4k`, `84k`, `8.4M`
func short(_ n: Int) -> String {
    func one(_ x: Double, _ unit: String) -> String { x < 9.95 ? "\((x * 10).rounded() / 10)\(unit)" : "\(Int(x.rounded()))\(unit)" }
    return n < 1000 ? "\(n)" : n < 999_500 ? one(Double(n) / 1000, "k") : one(Double(n) / 1_000_000, "M")
}

private func left(_ s: String, _ n: Int) -> String { s.count < n ? s + String(repeating: " ", count: n - s.count) : s + " " }
private func right(_ s: String, _ n: Int) -> String { String(repeating: " ", count: max(0, n - s.count)) + s }
private func clock(_ t: Double, _ zone: TimeZone) -> String { Date(timeIntervalSince1970: t).formatted(Date.ISO8601FormatStyle(timeZone: zone).time(includingFractionalSeconds: false)) }
private func date(_ t: Double, _ zone: TimeZone) -> String { Date(timeIntervalSince1970: t).formatted(Date.ISO8601FormatStyle(dateTimeSeparator: .space, timeZone: zone).year().month().day().time(includingFractionalSeconds: false)) }

extension Usage {
    /// For people, on one screen.
    public func lines(_ zone: TimeZone = .current) -> [String] {
        func share(_ s: Double) -> String { time.all > 0 ? "\(Int((s / time.all * 100).rounded())) %" : "" }
        func row(_ name: String, _ seconds: Double, _ what: String = "") -> String { "  " + left(name, 14) + right(duration(seconds), 12) + right(share(seconds), 7) + (what.isEmpty ? "" : "   " + what) }
        var out = [(["Run \(run)", program, "ViyVM \(viy)"].compactMap { $0 } + ["\(date(began, zone)) – \(clock(ended, zone))"]).joined(separator: "  ")]
        out += vms.map { v in "VM \(v.name)" + (v.image.map { "  from \($0)" } ?? "") + (v.os.map { "  macOS \($0)" } ?? "") + (v.known ? "" : "  its journal has nothing of this run: waits, pauses and repeated calls in it are not counted") }

        out += ["", left("Time", 16) + right(duration(time.all), 12) + "          from the first call to the end of the last", row("in tools", time.tools), row("waiting", time.waiting, "asked for: wait, vm_wait_for, sleep")]
        out.append(row("between calls", time.between, "the model and the person" + (time.longest.map { "; at most \(duration($0.seconds)), at \(clock($0.time, zone))" } ?? "")))

        out += ["", "Calls  \(calls) in about \(requests) requests to the model" + (failed > 0 ? ", \(failed) failed" : "") + (clicks.byElement + clicks.byCoordinates > 0 ? "; clicks: \(clicks.byElement) by element, \(clicks.byCoordinates) by coordinates" : "")]
        out += tools.prefix(6).map { t in
            "  " + left(t.name, 20) + right("\(t.calls)", 6) + right(duration(t.seconds), 13) + right(short(t.tokens), 8) + " tokens" + (t.pictures > 0 ? ", \(t.pictures) pictures" : "") + (t.failed > 0 ? ", \(t.failed) failed" : "")
        }
        if tools.count > 6 { out.append("  and \(tools.count - 6) other tools, \(tools.dropFirst(6).reduce(0) { $0 + $1.calls }) calls, \(short(tools.dropFirst(6).reduce(0) { $0 + $1.tokens })) tokens") }

        out += ["", "Tokens of these calls, an estimate"]
        out.append("  written    \(right(short(estimate.written), 6))   the arguments")
        out.append("  answers    \(right(short(estimate.answers), 6))   " + (pictures > 0 ? "of them \(short(estimate.pictures)) in \(pictures) pictures" : "no pictures"))
        out.append("  read again \(right(short(estimate.readAgain), 6))   both stay in the context, and each later request reads them again")
        if let real { out += [""] + real.lines + (real.calls == calls ? [] : ["  it has \(real.calls) calls of ViyVM in this time, the journal \(calls)"]) } else { out.append("  Instructions, thinking and other tools are not in it: --transcript <file> of Claude Code tells the real numbers.") }

        func call(_ c: Call, _ what: String) -> String { "  \(clock(c.time, zone))  \(left(what, 40))\(c.words.cut(70))" }
        if !largest.isEmpty { out += ["", "The largest"] + largest.prefix(3).map { call($0, "\(short($0.tokens)) tokens, read again \($0.again) times") } }
        if !longest.isEmpty { out += ["The longest"] + longest.prefix(3).map { call($0, duration($0.seconds)) } }

        if !findings.isEmpty { out += ["", "Worth a look"] }
        for f in findings {
            let cost = [f.seconds.map(duration), f.tokens.map { "\(short($0)) tokens" }].compactMap { $0 }
            out.append("  " + f.text + (cost.isEmpty ? "" : " (\(cost.joined(separator: ", ")))"))
            if let a = f.advice { out.append("    " + a) }
        }
        return out
    }

    /// Two runs side by side; the difference only where it is a tenth or more.
    public static func lines(_ a: Usage, _ b: Usage, _ zone: TimeZone = .current) -> [String] {
        var rows: [(String, String, String, String)] = []
        func change(_ x: Double, _ y: Double, _ least: Double) -> String {
            guard abs(y - x) >= least, abs(y - x) >= max(x, y) / 10 else { return "" }
            guard x > 0 else { return "new" }
            // Twice as much and more is easier to read as a factor.
            return y >= 2 * x ? "× " + (y / x < 9.95 ? "\((y / x * 10).rounded() / 10)" : "\(Int((y / x).rounded()))") : "\(y > x ? "+" : "−")\(Int((abs(y - x) / x * 100).rounded())) %"
        }
        func seconds(_ name: String, _ v: (Usage) -> Double) { rows.append((name, duration(v(a)), duration(v(b)), change(v(a), v(b), 1))) }
        func count(_ name: String, _ v: (Usage) -> Int) { rows.append((name, "\(v(a))", "\(v(b))", change(Double(v(a)), Double(v(b)), 2))) }
        func tokens(_ name: String, _ v: (Usage) -> Int) { rows.append((name, short(v(a)), short(v(b)), change(Double(v(a)), Double(v(b)), 500))) }
        func gap(_ title: String = "") { rows.append((title, "", "", "")) }

        seconds("Time") { $0.time.all }; seconds("  in tools") { $0.time.tools }; seconds("  waiting") { $0.time.waiting }; seconds("  between calls") { $0.time.between }
        gap(); count("Requests, about") { $0.requests }; count("Calls") { $0.calls }; count("  failed") { $0.failed }
        let names = Dictionary((a.tools + b.tools).map { ($0.name, $0.calls) }, uniquingKeysWith: +).sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(6).map(\.key)
        for n in names { count("  " + n) { $0.tools.first { $0.name == n }?.calls ?? 0 } }
        count("Pictures") { $0.pictures }; count("Clicks by element") { $0.clicks.byElement }; count("  by coordinates") { $0.clicks.byCoordinates }
        gap(); gap("Tokens of the calls, an estimate"); tokens("  written") { $0.estimate.written }; tokens("  answers") { $0.estimate.answers }; tokens("  read again") { $0.estimate.readAgain }
        if a.real != nil, b.real != nil {
            func real(_ name: String, _ v: @escaping (RealUsage) -> Int) { tokens(name) { v($0.real!) } }
            gap(); gap("Tokens, from the transcripts"); count("  requests") { $0.real!.requests }
            real("  new") { $0.sum(\.input) + $0.sum(\.cacheWritten) }; real("  from the cache") { $0.sum(\.cacheRead) }; real("  written by it") { $0.sum(\.output) }; real("  largest context") { $0.contextAtMost }
        }
        gap(); gap("Worth a look")
        for (k, name) in [(Finding.Kind.vain, "  waits in vain"), (.pauses, "  fixed pauses"), (.sleeps, "  commands with sleep"), (.polled, "  asked for a command"), (.repeated, "  repeated calls"), (.looks, "  look after look")] {
            let v = { (u: Usage) in u.findings.first { $0.kind == k } }
            if v(a) != nil || v(b) != nil { count(name) { v($0)?.count ?? 0 } }
        }
        if rows.last?.0 == "Worth a look" { rows.removeLast(2) }

        func head(_ u: Usage) -> [String] { ["\(u.run)  \(date(u.began, zone))  ViyVM \(u.viy)" + (u.program.map { "  \($0)" } ?? "") + "  " + u.vms.map { $0.name + ($0.image.map { " from \($0)" } ?? "") }.joined(separator: ", ")] }
        let wide = max(16, a.run.count + 3, b.run.count + 3)
        var out = ["A  " + head(a)[0], "B  " + head(b)[0], "", left("", 24) + right("A", wide) + right("B", wide) + right("B to A", 12)]
        out += rows.map { r in r.1.isEmpty ? r.0 : (left(r.0, 24) + right(r.1, wide) + right(r.2, wide) + right(r.3, 12)).replacing(#/ +$/#, with: "") }
        out += ["", "The numbers don't tell whether both did the same work, and two runs of the same task differ by themselves."]
        return out
    }
}

extension RealUsage {
    public func sum(_ k: KeyPath<Model, Int>) -> Int { models.reduce(0) { $0 + $1[keyPath: k] } }

    var lines: [String] {
        var out = ["Tokens of the whole run, from the transcript"]
        out += models.map { m in "  \(m.model): \(m.requests) requests, new \(short(m.input + m.cacheWritten)), from the cache \(short(m.cacheRead)), written \(short(m.output))" + (m.thinking > 0 ? " (thinking \(short(m.thinking)))" : "") }
        out.append("  context \(short(contextAtFirst)) at first, \(short(contextAtMost)) at most" + (compactions > 0 ? "; compacted \(compactions == 1 ? "once" : "\(compactions) times"), \(duration(compacting))" : "")
                   + (otherCalls > 0 ? "; \(otherCalls) calls of other tools" : "") + (subagents > 0 ? "; with \(subagents) agents that it started" : ""))
        out.append("  \(duration(seconds)) from the order to the last word" + (person >= 1 ? "; for \(duration(person)) between the calls it waited for the person" : ""))
        return out
    }
}

extension AgentRun {
    /// ` 2  mcp-4711:2      2026-12-25 18:54:03   11 min 13 s   234 calls   240k tokens  test-1`
    public func line(_ number: Int, _ zone: TimeZone = .current) -> String {
        let tokens = entries.reduce(0) { $0 + TokenEstimate.written($1.size) + TokenEstimate.answer($1.size) }
        return "\(right("\(number)", 3))  \(left(name, 16))\(date(began, zone))\(right(duration(ended - began), 13))\(right("\(entries.count)", 7))\(right(short(tokens), 8))  \(vms.joined(separator: ", "))"
    }
    public static let listHead = "  #  " + left("RUN", 16) + left("BEGAN", 19) + right("TIME", 13) + right("CALLS", 7) + right("TOKENS", 8) + "  VMS"
}
