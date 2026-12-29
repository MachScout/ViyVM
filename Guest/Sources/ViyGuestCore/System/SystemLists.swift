import Foundation
import ViyProtocol

/// Answers of small programs of macOS.
enum SystemLists {
    static func systemExtensions(_ text: String) -> [SystemItem] {
        var out: [SystemItem] = [], kind = ""
        func isGone(_ i: SystemItem) -> Bool { let s = i.facts["state"] ?? ""; return s.hasPrefix("terminated") || s.contains("uninstall") }
        for line in text.split(separator: "\n") {
            if line.hasPrefix("--- ") { kind = line.dropFirst(4).split(separator: " ").first.map { $0.replacingOccurrences(of: "com.apple.system_extension.", with: "") } ?? ""; continue }
            let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard c.count >= 6, c[2] != "teamID", let state = c.last?.trimmingCharacters(in: .whitespaces), state.hasPrefix("["), state.hasSuffix("]") else { continue }
            let named = c[3].split(separator: " ", maxSplits: 1).map(String.init)
            out.append(SystemItem(named.first ?? "", ["kind": kind, "name": c[4], "team": c[2], "version": named.count > 1 ? String(named[1].dropFirst().dropLast()) : nil, "state": String(state.dropFirst().dropLast())]))
        }
        // An older version stays in the list until the next start; the one in use has the plain name.
        var seen: Set<String> = []
        return (out.filter { !isGone($0) } + out.filter(isGone)).map { i in
            var i = i
            // One extension may be of two kinds.
            if !seen.insert(i.id).inserted { i.id += " (\(i.facts["version"] ?? "")\(isGone(i) ? "" : ", \(i.facts["kind"] ?? "")"))" }
            return i
        }
    }

    /// `  260    0 0xfffffe0007873b30 0x7898     0x7898     com.example.driver (5.0.0) 6EEE64C4-… <246 199>`. Those of macOS are loaded when they are needed.
    static func kernelExtensions(_ text: String) -> [SystemItem] {
        text.split(separator: "\n").compactMap { line in
            let c = line.split(separator: " ").map(String.init)
            guard c.count >= 7, Int(c[0]) != nil, c[6].hasPrefix("("), !c[5].hasPrefix("com.apple.") else { return nil }
            return SystemItem(c[5], ["version": String(c[6].dropFirst().dropLast())])
        }
    }

    /// Receipts of what macOS brings to itself, without anyone doing anything.
    static let ownPackages = ["com.apple.pkg.XProtect", "com.apple.pkg.MRTConfigData", "com.apple.pkg.Gatekeeper", "com.apple.pkg.CoreTypes", "com.apple.pkg.MobileDevice", "com.apple.files.data-template", "com.apple.pkg.RosettaUpdate",
                              "com.apple.pkg.SecurityConfigData", "com.apple.pkg.ChineseWordlist", "com.apple.pkg.IncompatibleKextConfigData", "com.apple.pkg.EndpointSecurity"]
    @Sendable static func packages(_ s: SystemSource) throws -> [SystemItem] {
        let folder = "/private/var/db/receipts"
        // From the files and not from pkgutil, which would have to be started once for each.
        return s.list(folder).filter { $0.hasSuffix(".plist") }.compactMap { name in
            guard let p = s.plist(folder + "/" + name), let id = p["PackageIdentifier"] as? String, !ownPackages.contains(where: id.hasPrefix) else { return nil }
            let prefix = p["InstallPrefixPath"] as? String ?? ""
            return SystemItem(id, ["version": p["PackageVersion"] as? String, "into": prefix.hasPrefix("/") ? prefix : "/" + prefix, "file": p["PackageFileName"] as? String])
        }
    }

    /// Only names and types of what is in them: the contents may hold passwords.
    static func profiles(_ text: String) throws -> [SystemItem] {
        guard let start = text.range(of: "<?xml") else {
            if text.contains("no configuration profiles") { return [] }
            throw Unreadable("profiles gave an unknown answer")
        }
        guard let all = try? PropertyListSerialization.propertyList(from: Data(text[start.lowerBound...].utf8), format: nil) as? [String: Any] else { throw Unreadable("profiles gave an unknown answer") }
        return all.flatMap { owner, list in
            (list as? [[String: Any]] ?? []).map { p in
                let types = (p["ProfileItems"] as? [[String: Any]] ?? []).compactMap { $0["PayloadType"] as? String }
                return SystemItem((p["ProfileIdentifier"] as? String ?? "?") + (owner == "_computerlevel" ? "" : " (user \(owner))"),
                                  ["name": p["ProfileDisplayName"] as? String, "organization": p["ProfileOrganization"] as? String, "contents": types.isEmpty ? nil : types.sorted().joined(separator: " "), "uuid": p["ProfileUUID"] as? String])
            }
        }.sorted { $0.id < $1.id }
    }

    @Sendable static func protection(_ s: SystemSource) throws -> [SystemItem] {
        // Each says it in a sentence; the exit code tells the same or nothing.
        func sentence(_ words: String...) throws -> String {
            let r = try s.run(words, 10)
            return (r.output + r.errors).split(separator: "\n").first.map(String.init) ?? "no answer"
        }
        return [SystemItem("System Integrity Protection", ["state": try sentence("/usr/bin/csrutil", "status").components(separatedBy: "status: ").last]),
                SystemItem("Gatekeeper", ["state": try sentence("/usr/sbin/spctl", "--status")]),
                SystemItem("FileVault", ["state": try sentence("/usr/bin/fdesetup", "status")])]
    }
}

/// Answers of `dscl -plist`.
enum Directory {
    private static func records(_ text: String) throws -> [[String: [String]]] {
        guard let all = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [[String: Any]] else { throw Unreadable("dscl gave an unknown answer") }
        return all.map { r in Dictionary(r.compactMap { k, v in (v as? [String]).map { (k.components(separatedBy: ":").last ?? k, $0) } }) { a, _ in a } }
    }
    static func users(_ text: String) throws -> [SystemItem] {
        try records(text).compactMap { r in
            r["RecordName"]?.first.map { SystemItem($0, ["uid": r["UniqueID"]?.first, "gid": r["PrimaryGroupID"]?.first, "home": r["NFSHomeDirectory"]?.first, "shell": r["UserShell"]?.first,
                                                        "name": r["RealName"]?.first, "hidden": r["IsHidden"]?.first == "1" ? "yes" : nil]) }
        }
    }
    static func groups(_ text: String) throws -> [SystemItem] {
        try records(text).compactMap { r in r["RecordName"]?.first.map { SystemItem($0, ["gid": r["PrimaryGroupID"]?.first, "members": r["GroupMembership"].flatMap { $0.isEmpty ? nil : $0.sorted().joined(separator: " ") }]) } }
    }
}

enum Certificates {
    /// `security find-certificate -a -Z`. By hash, for several may have one name.
    static func list(_ text: String) -> [SystemItem] {
        var out: [SystemItem] = [], hash: String?
        for line in text.split(separator: "\n") {
            if let (_, h) = pair(line, "SHA-256 hash: ") { hash = h } else if let h = hash, let (_, v) = pair(line, "\"labl\"<blob>=") {
                // A name with other letters comes in hexadecimal first and then in quotes.
                let name = v.firstIndex(of: "\"").map { String(v[$0...]) } ?? v
                hash = nil
                let words = name.trimmingCharacters(in: ["\""])
                // Made by macOS on each machine, when something needs them.
                if !["com.apple.systemdefault", "com.apple.kerberos.kdc"].contains(words) { out.append(SystemItem(words + " " + h.prefix(12).lowercased(), ["name": words, "sha256": h.lowercased()])) }
            }
        }
        return out
    }

    /// `security dump-trust-settings -d`. The command gives only names.
    static func trust(_ r: ExecResult) throws -> [SystemItem] {
        if r.status != 0 {
            guard (r.output + r.errors).contains("No Trust Settings were found") else { throw Unreadable("security failed with \(r.status): \(r.errors.prefix(160))") }
            return []
        }
        var out: [SystemItem] = [], uses: Set<String> = [], policy = ""
        func close() { if !out.isEmpty { out[out.count - 1].facts["for"] = uses.isEmpty ? "everything" : uses.sorted().joined(separator: ", ") }; uses = [] }
        for line in r.output.split(separator: "\n") {
            guard let (k, v) = pair(line, ":") else { continue }
            if line.hasPrefix("Cert ") { close(); out.append(SystemItem(v)); continue }
            if k.hasPrefix("Trust Setting ") { policy = "" }
            if k == "Policy OID" { policy = v.hasPrefix("Unknown") ? "other" : v }
            if k == "Result Type" { uses.insert((policy.isEmpty ? "everything" : policy) + " " + (v.contains("TrustRoot") || v.contains("TrustAsRoot") ? "trusted" : v.contains("Deny") ? "denied" : v.replacingOccurrences(of: "kSecTrustSettingsResult", with: ""))) }
        }
        close()
        return out
    }
}

enum Firewall {
    @Sendable static func read(_ s: SystemSource) throws -> [SystemItem] {
        let tool = "/usr/libexec/ApplicationFirewall/socketfilterfw"
        var state: [String: String] = [:]
        for (name, question) in [("state", "--getglobalstate"), ("block all", "--getblockall"), ("signed", "--getallowsigned"), ("stealth", "--getstealthmode")] { state[name] = onOff(try s.output(tool, question)) }
        var out = [SystemItem("application firewall", state)] + applications(try s.output(tool, "--listapps"))
        // Status and rules of the packet filter. Its anchors of macOS come and go with sharing of the network.
        let info = try s.output("/sbin/pfctl", "-s", "info")
        out.append(SystemItem("packet filter", ["state": info.contains("Status: Enabled") ? "on" : "off"]))
        for kind in ["rules", "nat"] { out += rules(try s.output("/sbin/pfctl", "-s", kind)) }
        return out
    }
    /// The words differ between versions: "Firewall is enabled. (State = 1)", "Stealth mode disabled", "… has block all state set to disabled."
    static func onOff(_ text: String) -> String {
        text.split(separator: "\n").map { l in
            let t = l.lowercased()
            return t.contains("disabled") || t.hasSuffix("off") || t.hasSuffix("off.") ? "off" : t.contains("enabled") || t.hasSuffix("on") || t.hasSuffix("on.") ? "on" : String(l)
        }.joined(separator: "/")
    }
    /// macOS adds its own programs when they listen for the first time.
    static func applications(_ text: String) -> [SystemItem] {
        var out: [SystemItem] = [], path: String?
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if let (n, p) = pair(line, ":"), Int(n) != nil, p.hasPrefix("/") { path = p } else if let p = path, t.hasPrefix("(") {
                path = nil
                if !isOfMacOS(p) { out.append(SystemItem(p, ["incoming": t.lowercased().contains("block") ? "blocked" : "allowed"])) }
            }
        }
        return out
    }
    static func rules(_ text: String) -> [SystemItem] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.contains("com.apple") }.map { SystemItem("rule " + $0) }
    }
}
