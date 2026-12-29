import Foundation
import ViyProtocol

/// Lines of the shell, as far as a test needs to understand them. What is not plain is left as it is.
enum ShellLine {
    /// The commands that `;`, `&&` and line breaks separate; nil for a line that has more in it, such as a loop.
    static func parts(_ line: String) -> [String]? {
        split(line, at: ["&&", ";", "\n"]).flatMap { all in
            let first = all.compactMap { $0.split(separator: " ").first.map(String.init) }
            let more: Set = ["for", "while", "until", "if", "case", "do", "done", "then", "else", "fi", "function", "{", "}", "[["]
            return line.contains("<<") || line.contains("||") || first.contains(where: { more.contains($0) || $0.hasPrefix("(") || $0.hasPrefix("{") }) ? nil : all
        }
    }

    /// The line without the command at one end of it; what stands between the others stays as it was.
    static func without(first: String, _ line: String) -> String {
        guard let r = line.range(of: first) else { return line }
        let rest = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
        return String(rest.dropFirst(rest.hasPrefix("&&") ? 2 : 1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func without(last: String, _ line: String) -> String {
        guard let r = line.range(of: last, options: .backwards) else { return line }
        let rest = line[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        return String(rest.dropLast(rest.hasSuffix("&&") ? 2 : 1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Outside of quotes; nil when a quote does not end.
    private static func split(_ line: String, at separators: [String]) -> [String]? {
        var out = [""], quote: Character?, i = line.startIndex
        while i < line.endIndex {
            let c = line[i]
            if c == "\\", quote != "'", let next = line.index(i, offsetBy: 1, limitedBy: line.index(before: line.endIndex)) {
                out[out.count - 1] += String(line[i...next]); i = line.index(after: next); continue
            }
            if let q = quote { if c == q { quote = nil } } else if c == "'" || c == "\"" { quote = c } else if let s = separators.first(where: { line[i...].hasPrefix($0) }) {
                out.append(""); i = line.index(i, offsetBy: s.count); continue
            }
            out[out.count - 1].append(c); i = line.index(after: i)
        }
        return quote == nil ? out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : nil
    }

    /// The words of one plain command, without their quotes; nil when the shell would put something else in their place.
    static func words(_ command: String) -> [String]? {
        guard !command.contains(where: { "$`*?|<>&(){}".contains($0) }), let quoted = split(command, at: [" ", "\t"]) else { return nil }
        return quoted.map { w in
            var out = "", quote: Character?, escaped = false
            for c in w {
                if escaped { out.append(c); escaped = false } else if c == "\\", quote != "'" { escaped = true } else if c == quote { quote = nil } else if quote == nil, c == "'" || c == "\"" { quote = c } else { out.append(c) }
            }
            return out
        }
    }

    /// The application that `open` starts, and nothing else: with a document or arguments the line stays a command.
    static func launch(_ words: [String]) -> String? {
        guard let first = words.first, first == "open" || first == "/usr/bin/open" else { return nil }
        var rest = words.dropFirst().filter { !["-n", "-F", "-g", "-W"].contains($0) }
        if rest.count == 2, ["-a", "-b"].contains(rest[0]) { rest.removeFirst(); return rest[0] }
        return rest.count == 1 && rest[0].hasPrefix("/") && rest[0].trimmingCharacters(in: ["/"]).hasSuffix(".app") ? rest[0] : nil
    }

    static func sleep(_ words: [String]) -> Double? { words.count == 2 && ["sleep", "/bin/sleep"].contains(words[0]) ? Double(words[1]) : nil }

    /// It only reads: an agent looked at something with it.
    static func looks(_ command: String) -> Bool {
        var c = command
        for harmless in ["2>&1", "2>/dev/null", "2> /dev/null", ">/dev/null", "> /dev/null"] { c = c.replacing(harmless, with: "") }
        guard !c.contains(">"), !c.contains("$("), !c.contains("`"), !c.contains("&"), let all = split(c, at: ["|"]) else { return false }
        return !all.isEmpty && all.allSatisfy { part in
            let w = part.split(separator: " ").map(String.init), name = w.first.map { $0.split(separator: "/").last.map(String.init) ?? $0 } ?? "", args = w.dropFirst()
            func has(_ words: String...) -> Bool { args.contains { a in words.contains(a) } }
            return switch name {
            case "sed": !args.contains { $0.hasPrefix("-i") || $0 == "--in-place" }
            case "find": !has("-delete", "-exec", "-execdir", "-ok")
            case "defaults": has("read", "read-type", "domains", "find")
            case "plutil": has("-p", "-lint", "-extract") && !has("-replace", "-insert", "-remove", "-convert") && (!has("-extract") || has("-"))
            case "xattr": args.isEmpty || has("-l", "-p") || !args.contains { $0.hasPrefix("-") }
            case "codesign": has("-d", "-dv", "-dvv", "-dvvv", "-v", "-vv", "--verify", "--display") && !has("-s", "--sign")
            case "launchctl": has("list", "print", "blame")
            case "pkgutil": !args.contains { ["--forget", "--expand", "--expand-full", "--flatten"].contains($0) }
            case "systemextensionsctl": has("list")
            case "log": has("show", "stats")
            // These tell something, and with other words they change it or start a program.
            case "env": args.isEmpty
            case "date": args.allSatisfy { "+-%\"'".contains($0.first!) }
            case "hostname": args.allSatisfy { $0.hasPrefix("-") }
            case "ifconfig": args.count { !$0.hasPrefix("-") } < 2
            case "scutil": has("--get", "--dns", "--proxy", "--nwi", "-r")
            case "spctl": has("-a", "--assess", "--status")
            case "sysctl": !args.contains { $0 == "-w" || $0.contains("=") }
            case "sort": !has("-o")
            case "xxd": !has("-r")
            case "awk": !part.contains("system(")
            default: readers.contains(name)
            }
        }
    }
    private static let readers: Set = ["ls", "cat", "head", "tail", "grep", "egrep", "wc", "uniq", "cut", "tr", "stat", "file", "du", "df", "ps", "pgrep", "lsof", "netstat", "mdls", "md5",
                                      "shasum", "hexdump", "strings", "otool", "lsappinfo", "sw_vers", "uname", "whoami", "id", "groups", "printenv", "pwd", "cd", "echo", "printf", "which", "type", "test", "[",
                                      "true", "basename", "dirname", "realpath", "readlink", "diff", "cmp", "jq", "system_profiler", "screencapture", "kextstat", "csrutil", "uptime", "vm_stat", "top"]

    /// One word for the shell, whatever is in it; `~/` at the beginning stays the home folder.
    static func quoted(_ s: String) -> String {
        if s.hasPrefix("~/"), s.count > 2 { return "~/" + quoted(String(s.dropFirst(2))) }
        return s.wholeMatch(of: /[A-Za-z0-9_.\/:@%+=,-]+/) != nil ? s : ShellWord.quoted(s)
    }
}

/// Texts that are probably others in the next run.
enum Changing {
    static func has(_ s: String) -> Bool {
        s.contains(/\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[.\/]\d{1,2}[.\/]\d{2,4}|\b\d{1,2}:\d{2}\b|\d{6,}|[-_ ]\d{4,}\b/) || s.contains(/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-/)
            || s.matches(of: /\b[0-9a-f]{8,}\b/).contains { $0.output.contains(where: \.isNumber) && $0.output.contains(where: \.isLetter) }
    }
    static let note = "This looks like a date or a number of that one run. Is it the same in the next?"
}
