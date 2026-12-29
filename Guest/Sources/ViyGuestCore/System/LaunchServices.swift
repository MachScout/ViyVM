import Foundation
import ViyProtocol

/// Services of launchd: from their files, and from launchd itself, which also knows those that applications bring along without a file.
enum LaunchServices {
    @Sendable static func daemons(_ s: SystemSource) throws -> [SystemItem] {
        try read(s, domain: "system", folders: ["/Library/LaunchDaemons"], user: "root")
    }
    @Sendable static func agents(_ s: SystemSource) throws -> [SystemItem] {
        guard let user = s.session, let home = s.home else { throw Unreadable("nobody is logged in") }
        return try read(s, domain: "gui/\(user.uid)", folders: ["/Library/LaunchAgents", home + "/Library/LaunchAgents"], user: user.user)
    }

    private static func read(_ s: SystemSource, domain: String, folders: [String], user: String) throws -> [SystemItem] {
        let state = domainState(try s.output("/bin/launchctl", "print", domain))
        var out: [String: SystemItem] = [:]
        for folder in folders {
            for name in s.list(folder) where name.hasSuffix(".plist") {
                let path = folder + "/" + name
                guard let p = s.plist(path) else { out[name] = SystemItem(name, ["from": path, "problem": "not a property list"]); continue }
                let label = p["Label"] as? String ?? name
                out[label] = SystemItem(label, facts(p, user: user).merging(["from": path, "loaded": "no"]) { a, _ in a })
            }
        }
        for label in state.labels where !leaveOut(label) {
            // Between the two questions it may have gone.
            guard let r = try? s.run(["/bin/launchctl", "print", "\(domain)/\(label)"], 5), r.status == 0 else { continue }
            let f = service(r.output)
            // What macOS itself starts has its file in a sealed place. System extensions have a list of their own.
            if let from = f["from"], isOfMacOS(from) { continue }
            if let starts = f["starts"], isOfMacOS(starts) && f["from"] == nil || starts.hasPrefix("/Library/SystemExtensions/") { continue }
            var item = out[label] ?? SystemItem(label, ["as": user])
            item.facts.merge(f) { file, _ in file }
            item.facts["loaded"] = "yes"
            out[label] = item
        }
        for label in state.disabled where out[label] != nil { out[label]!.facts["disabled"] = "yes" }
        return out.values.sorted { $0.id < $1.id }
    }

    /// Those of macOS are many and come and go with what the user does; a file of an installer with such a name is seen among the files, and here too.
    /// `application.…` is a running application, and `NetworkExtension.…` a running system extension.
    static func leaveOut(_ label: String) -> Bool { ["com.apple.", "application.", "NetworkExtension.", "[0x"].contains { label.hasPrefix($0) } }

    static func facts(_ p: [String: Any], user: String) -> [String: String] {
        var out: [String: String] = ["as": p["UserName"] as? String ?? user]
        let words = p["ProgramArguments"] as? [String] ?? [], program = p["Program"] as? String ?? p["BundleProgram"] as? String
        out["starts"] = ([program ?? words.first].compactMap { $0 } + words.dropFirst()).joined(separator: " ")
        let always = p["KeepAlive"] as? Bool == true || p["KeepAlive"] is [String: Any] && !(p["KeepAlive"] is Bool)
        out["runs"] = always ? "always" : p["RunAtLoad"] as? Bool == true ? "at load" : "on demand"
        if p["Disabled"] as? Bool == true { out["disabled"] = "yes" }
        return out
    }

    /// `launchctl print <domain>`: the names of its services, and which are switched off.
    static func domainState(_ text: String) -> (labels: [String], disabled: Set<String>) {
        var part = "", labels: [String] = [], disabled: Set<String> = []
        for line in text.split(separator: "\n") {
            // The parts of the domain have one tab before them.
            if line.hasPrefix("\t"), !line.hasPrefix("\t\t") { part = line.hasSuffix("= {") ? line.dropLast(3).trimmingCharacters(in: .whitespaces) : ""; continue }
            switch part {
            // `   2679      - 	name`: process, last exit code, name, which may have a space in it.
            case "services": if let tab = line.lastIndex(of: "\t") { labels.append(String(line[line.index(after: tab)...])) }
            // `"name" => disabled`; `true` on older versions.
            case "disabled services": if let (k, v) = pair(line, " => "), v == "disabled" || v == "true" { disabled.insert(k.trimmingCharacters(in: ["\""])) }
            default: break
            }
        }
        return (labels, disabled)
    }

    /// `launchctl print <domain>/<label>`.
    static func service(_ text: String) -> [String: String] {
        var f: [String: String] = [:], arguments: [String] = [], inside = ""
        for line in text.split(separator: "\n") {
            guard line.hasPrefix("\t") else { continue }
            if line.hasPrefix("\t\t") { if inside == "arguments" { arguments.append(line.trimmingCharacters(in: .whitespaces)) }; continue }
            if line.hasSuffix("= {") { inside = line.dropLast(3).trimmingCharacters(in: .whitespaces); continue }
            guard let (k, v) = pair(line, " = ") else { inside = ""; continue }
            switch k {
            // `(submitted by smd.614)` has a process number in it: an application or another program brought it.
            case "path": if v.hasPrefix("/") { f["from"] = v }
            case "program": f["starts"] = v
            // `Contents/Resources/Helper (mode: 2)`, inside of the application.
            case "program identifier": if f["starts"] == nil { f["starts"] = v.range(of: " (mode:").map { String(v[..<$0.lowerBound]) } ?? v }
            case "username": f["as"] = v
            case "parent bundle identifier": f["of"] = v
            case "properties": f["runs"] = v.contains("keepalive") ? "always" : v.contains("runatload") ? "at load" : "on demand"
            default: break
            }
        }
        if let program = f["starts"], arguments.count > 1 { f["starts"] = ([program] + arguments.dropFirst()).joined(separator: " ") }
        return f
    }
}

/// `sfltool dumpbtm`.
enum BackgroundItems {
    static func parse(_ text: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [SystemItem] {
        var out: [String: SystemItem] = [:], user = "", record: [String: String] = [:]
        func close() {
            defer { record = [:] }
            guard let full = record["Identifier"], !full.isEmpty else { return }
            // `16.com.example.daemon`: before the name there is a number for the type.
            let id = full.split(separator: ".", maxSplits: 1).count == 2 && full.prefix(while: \.isNumber).count > 0 ? String(full.drop(while: \.isNumber).dropFirst()) : full
            let type = record["Type"].map { String($0.prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces) } ?? ""
            func value(_ k: String) -> String? { record[k].flatMap { $0.isEmpty || $0 == "(null)" ? nil : $0 } }
            let how = record["Disposition"] ?? "", enabled = how.contains("enabled") && !how.contains("disabled")
            // The name of a developer is only a heading over others, and macOS has items of its own.
            if type == "developer" || id.hasPrefix("com.apple.") { return }
            // So is an application that does not open at login itself. macOS adds it to its services when it likes: that of the guest tools a minute
            // after the login, on macOS 27.3.
            if type == "app", !enabled { return }
            // macOS remembers what was there once, also when its files are gone and nothing can start any more.
            let url = value("URL"), path = url.flatMap { $0.hasPrefix("file://") ? URL(string: $0)?.path : nil }, program = value("Executable Path")
            let places = [path, program].compactMap { $0 }.filter { $0.hasPrefix("/") }
            if !places.isEmpty, !places.contains(where: exists) { return }
            let key = Int(user).map { $0 >= 500 } == true ? "\(id) (user \(user))" : id
            out[key] = SystemItem(key, ["type": type, "name": value("Name"), "developer": value("Developer Name"), "team": value("Team Identifier"), "from": path, "starts": program,
                                        "enabled": enabled ? "yes" : "no", "allowed": how.contains("allowed") && !how.contains("disallowed") ? "yes" : "no"])
        }
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("Records for UID ") { close(); user = t.dropFirst(16).split(separator: " ").first.map(String.init) ?? ""; continue }
            if t.hasPrefix("#"), t.hasSuffix(":"), t.dropFirst().dropLast().allSatisfy(\.isNumber) { close(); record = ["#": t]; continue }
            // Lists inside of a record: `#1: 4.com.example.helper`.
            guard !record.isEmpty, !t.hasPrefix("#"), let (k, v) = pair(line, ": ") ?? (t.hasSuffix(":") ? (String(t.dropLast()), "") : nil), record[k] == nil else { continue }
            record[k] = v
        }
        close()
        return out.values.sorted { $0.id < $1.id }
    }
}
