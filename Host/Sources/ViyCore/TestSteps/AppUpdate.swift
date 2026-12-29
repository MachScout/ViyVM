import CryptoKit
import Foundation
import ViyProtocol

/// A setting or a file that is not as it was.
public struct DataChange: Codable, Hashable, Sendable, CustomStringConvertible {
    public enum Kind: String, Codable, Sendable { case added, changed, gone }
    public enum What: String, Codable, Sendable { case setting, file }
    public var kind: Kind
    public var what: What
    /// Key of the setting, or path in the VM.
    public var name: String
    public var description: String { "the \(what == .setting ? "setting" : "file") \(name) " + (kind == .added ? "is new" : kind == .changed ? "has changed" : "is gone") }
}

/// The application, its processes and what it has put into the system, at one moment.
package struct SystemLook: Sendable {
    package struct Installed: Codable, Equatable, Sendable {
        package var path, id, version, build, hash: String
        package init(path: String, id: String, version: String, build: String, hash: String) { self.path = path; self.id = id; self.version = version; self.build = build; self.hash = hash }
        /// Nil when it is this version, else what it is.
        package func differs(from v: AppVersion) -> String? {
            let short = version.isEmpty ? build : version, same = id == v.id && short == v.version && build == v.build
            if same, v.signature.hash == nil || v.signature.hash == hash { return nil }
            return (id == v.id ? "" : "\(id) ") + short + (build.isEmpty || build == short ? "" : " (\(build))") + (same ? " of another build" : "")
        }
    }
    /// The number of a process may be given again, together with its start it is not.
    package struct Running: Hashable, Sendable { package var pid, start, path: String }
    package struct Job: Equatable, Sendable { package var file, program: String; package var isThere: Bool }
    package struct Extension: Equatable, Sendable { package var id, version, state: String }
    package var apps: [Installed] = [], processes: [Running] = [], helpers: [String: String] = [:], jobs: [Job] = [], extensions: [Extension] = []

    /// As root, with the paths of applications behind it.
    package static let command = ["/bin/zsh", "-c", script, "look"]
    /// One line for each thing, with tabs between its parts.
    package static let script = #"""
    value() { local v; v=$(/usr/bin/plutil -extract "$2" raw -o - "$1" 2>/dev/null) && print -rn -- "$v" }
    build() { /usr/bin/codesign -dvvv "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p' }
    for p in "$@"; do i="$p/Contents/Info.plist"
      [[ -e "$i" ]] && print -r -- "app"$'\t'"$p"$'\t'"$(value "$i" CFBundleIdentifier)"$'\t'"$(value "$i" CFBundleShortVersionString)"$'\t'"$(value "$i" CFBundleVersion)"$'\t'"$(build "$p")"
    done
    LC_ALL=C /bin/ps -axo pid=,lstart=,comm= | while read -r pid a b c d e program; do print -r -- "process"$'\t'"$pid"$'\t'"$a $b $c $d $e"$'\t'"$program"; done
    for f in /Library/PrivilegedHelperTools/*(N); do print -r -- "helper"$'\t'"${f:t}"$'\t'"$(build "$f")"; done
    for f in /Library/LaunchDaemons/*.plist(N) /Library/LaunchAgents/*.plist(N) /Users/*/Library/LaunchAgents/*.plist(N); do
      g=$(value "$f" Program); [[ -n "$g" ]] || g=$(value "$f" ProgramArguments.0)
      [[ "$g" == /* ]] && { [[ -e "$g" ]] && t=there || t=gone; print -r -- "job"$'\t'"$f"$'\t'"$g"$'\t'"$t" }
    done
    x=(/Library/SystemExtensions/*/*.systemextension(N))
    (( $#x )) && /usr/bin/systemextensionsctl list 2>/dev/null | /usr/bin/sed $'s/^/extension\t/'
    exit 0
    """#

    package init() {}
    /// What the command wrote.
    package init(_ text: String) {
        for line in text.split(separator: "\n") {
            let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            switch c[0] {
            case "app" where c.count == 6: apps.append(Installed(path: c[1], id: c[2], version: c[3], build: c[4], hash: c[5]))
            case "process" where c.count == 4: processes.append(Running(pid: c[1], start: c[2], path: c[3]))
            case "helper" where c.count == 3: helpers[c[1]] = c[2]
            case "job" where c.count == 4: jobs.append(Job(file: c[1], program: c[2], isThere: c[3] == "there"))
            // enabled, active, team, "identifier (version/build)", name, [state]
            case "extension" where c.count >= 7 && c[3] != "teamID":
                let named = c[4].split(separator: " ", maxSplits: 1).map(String.init), state = c.last!.trimmingCharacters(in: ["[", "]"])
                // Earlier ones stay in the list until the next restart.
                if !state.hasPrefix("terminated"), !state.contains("uninstall") { extensions.append(Extension(id: named.first ?? "", version: named.count > 1 ? String(named[1].dropFirst().dropLast()) : "", state: state)) }
            default: break
            }
        }
    }

    /// What an application has in it for the system.
    package struct Parts {
        /// Tools that are copied into /Library/PrivilegedHelperTools, with the hash of their signature.
        package var helpers: [String: String] = [:]
        /// Version and build of system extensions, as macOS lists them.
        package var extensions: [String: String] = [:]
        package init(_ app: URL) {
            func list(_ place: String) -> [URL] { (try? FileManager.default.contentsOfDirectory(at: app.appending(path: "Contents/Library/\(place)"), includingPropertiesForKeys: nil)) ?? [] }
            for f in list("LaunchServices") { helpers[f.lastPathComponent] = AppSignature(f).hash ?? "" }
            for f in list("SystemExtensions") where f.pathExtension == "systemextension" {
                guard let i = AppVersion.info(f), let id = i["CFBundleIdentifier"] as? String else { continue }
                extensions[id] = "\(i["CFBundleShortVersionString"] as? String ?? "")/\(i["CFBundleVersion"] as? String ?? "")"
            }
        }
    }

    /// What in this look is still of the old version.
    package func old(_ old: AppVersion, _ new: AppVersion, at path: String, before: SystemLook) -> [String] {
        let was = Parts(old.app), now = Parts(new.app), folder = "/Library/PrivilegedHelperTools/"
        let helperNames = Set(was.helpers.keys).union(now.helpers.keys), extensionNames = Set(was.extensions.keys).union(now.extensions.keys)
        func isOurs(_ program: String) -> Bool {
            program.hasPrefix(old.path + "/") || program.hasPrefix(path + "/") || helperNames.contains { program == folder + $0 } || extensionNames.contains { program.contains("/\($0).systemextension/") }
        }
        var out: [String] = []
        if path != old.path, let left = apps.first(where: { $0.path == old.path }) { out.append("\(left.path) is still there beside \(path)") }
        let earlier = Set(before.processes)
        out += processes.filter { earlier.contains($0) && isOurs($0.path) }.map { "process \($0.pid) has been running since before the update: \($0.path)" }
        for (name, hash) in helpers.sorted(by: { $0.key < $1.key }) where helperNames.contains(name) {
            if let wanted = now.helpers[name] { if wanted != hash { out.append("the helper \(folder)\(name) is not the one of \(new)") } } else { out.append("the helper \(folder)\(name) is still there, and \(new) has none") }
        }
        for e in extensions where extensionNames.contains(e.id) {
            if let wanted = now.extensions[e.id] { if wanted != e.version { out.append("the system extension \(e.id) is \(e.version) [\(e.state)], and \(new) has \(wanted)") } } else { out.append("the system extension \(e.id) \(e.version) is still there [\(e.state)], and \(new) has none") }
        }
        out += jobs.filter { !$0.isThere && isOurs($0.program) }.map { "\($0.file) starts \($0.program), which is not there" }
        return out
    }
}

/// Settings and files of an application at one moment. Of the settings only a hash is kept: a value may be a name or a password that a test typed.
package struct AppData: Codable, Sendable, Equatable {
    package var settings: [String: String] = [:]
    /// Of the files of `keeping`, with a hash of the contents.
    package var kept: [String: String] = [:]
    /// Paths in Application Support. An application changes these files whenever it runs, so only the names count.
    package var support: Set<String> = []

    /// Written by macOS and Sparkle for themselves.
    static func isOfOthers(_ key: String) -> Bool {
        ["SULastCheckTime", "SUHasLaunchedBefore", "SUUpdateGroupIdentifier", "SULastProfileSubmissionDate"].contains(key) || (key.hasPrefix("NS") && key.dropFirst(2).first?.isUppercase == true) || key.hasPrefix("com.apple.")
    }

    package func changes(until now: AppData) -> [DataChange] {
        func compare(_ a: [String: String], _ b: [String: String], _ what: DataChange.What) -> [DataChange] {
            Set(a.keys).union(b.keys).sorted().compactMap { k in
                a[k] == b[k] ? nil : DataChange(kind: a[k] == nil ? .added : b[k] == nil ? .gone : .changed, what: what, name: k)
            }
        }
        let files = { (s: Set<String>) in Dictionary(uniqueKeysWithValues: s.map { ($0, "") }) }
        return compare(settings, now.settings, .setting).filter { !Self.isOfOthers($0.name) } + compare(kept, now.kept, .file) + compare(files(support), files(now.support), .file)
    }

    /// Asks the service that keeps the settings; their file on the disk is some seconds behind. An application in a sandbox has them in a folder of
    /// its own, and when macOS lets nobody else in, `defaults` says that there are none (27.3.1). So the folder is tried first.
    package static func settingsCommand(_ v: AppVersion) -> [String] { ["/bin/zsh", "-c", settingsScript, "settings", v.id] }
    static let settingsScript = #"""
    d=~/Library/Containers/$1
    [[ ! -d $d ]] || /bin/ls $d/Data > /dev/null || {
      print -u2 "macOS keeps viy-guest-daemon, the guest tools, out of it. To let it in: System Settings › Privacy & Security › Files & Folders, in the VM."
      exit 1
    }
    exec /usr/bin/defaults export $1 -
    """#
    /// Reads what that command wrote; nil when it is no list of settings.
    package static func settings(_ output: String) -> [String: String]? {
        ((try? PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil)) as? [String: Any])?.mapValues(mark)
    }
    /// The files in Application Support, also in that of its sandbox. After an update the folder may still have its name from the old version.
    package static func namesCommand(_ versions: [AppVersion]) -> [String] {
        let names = Set(versions.flatMap { [$0.id, $0.name, AppVersion.info($0.app)?["CFBundleName"] as? String ?? $0.name] })
        return command("names", names.sorted().map { "~/Library/Application Support/\($0)" } + Set(versions.map(\.id)).sorted().map { "~/Library/Containers/\($0)/Data/Library/Application Support" })
    }
    package static func contentsCommand(_ keeping: [String]) -> [String] { command("contents", keeping) }
    private static func command(_ mode: String, _ paths: [String]) -> [String] { ["/bin/zsh", "-c", script, "files", mode] + paths }

    package init(settings: [String: String] = [:]) { self.settings = settings }
    /// In the same order in every process, so that equal data are equal texts.
    package func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(settings, forKey: .settings); try c.encode(kept, forKey: .kept); try c.encode(support.sorted(), forKey: .support)
    }
    /// Adds what these commands wrote.
    package mutating func add(names output: String) { for line in output.split(separator: "\n") where line.hasPrefix("/") { support.insert(String(line)) } }
    /// Gives those of `keeping` that are not there.
    package mutating func add(contents output: String, of keeping: [String]) -> [String] {
        let lines = output.split(separator: "\n").map(String.init)
        for line in lines where !line.hasPrefix("found\t") {
            let c = line.split(separator: " ", maxSplits: 1).map(String.init)
            if c.count == 2, c[0].count == 32 { kept[c[1]] = c[0] }
        }
        return keeping.filter { k in !lines.contains("found\t\(k)") }
    }

    package static let script = #"""
    mode=$1; shift
    for k in "$@"; do p=$k; [[ "$k" == "~/"* ]] && p="$HOME/${k:2}"
      [[ -e "$p" ]] || continue
      if [[ $mode == names ]]; then /usr/bin/find "$p" -type f; else print -r -- "found"$'\t'"$k"; /usr/bin/find "$p" -type f -exec /sbin/md5 -r {} +; fi
    done
    exit 0
    """#

    /// The same for equal values, whatever the order of the keys inside.
    package static func mark(_ value: Any) -> String {
        func words(_ v: Any) -> String {
            switch v {
            case let d as [String: Any]: "{" + d.keys.sorted().map { "\($0.utf8.count):\($0)=\(words(d[$0]!))" }.joined(separator: ";") + "}"
            case let a as [Any]: "[" + a.map(words).joined(separator: ";") + "]"
            case let d as Data: "data " + d.base64EncodedString()
            case let s as String: "text \(s.utf8.count):\(s)"
            case let d as Date: "date \(d.timeIntervalSince1970)"
            default: "number \(v)"
            }
        }
        return SHA256.hash(data: Data(words(value).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// The feed from which an old version updates itself. It comes from a web server of macOS inside the VM: Sparkle takes only http and https,
/// macOS lets an application talk http to its own machine without an exception in its Info.plist, and nothing on this Mac has to be open to the VM.
package enum SparkleFeed {
    /// What Sparkle would refuse, told before the VM has any work with it, and in words that say what to do.
    package static func check(_ old: AppVersion, _ new: AppVersion, signature: String) throws {
        let was = AppVersion.info(old.app) ?? [:], now = AppVersion.info(new.app) ?? [:]
        func no(_ why: String) -> ViyError { ViyError(.testStep, "\(old) can't update itself to \(new) with Sparkle: \(why)") }
        guard FileManager.default.fileExists(atPath: old.app.appending(path: "Contents/Frameworks/Sparkle.framework").path) else { throw no("there is no Sparkle.framework in it.") }
        guard new.file.pathExtension != "app" else { throw no("Sparkle takes an archive. Give the .zip, .dmg or .pkg that you publish.") }
        guard let key = (was["SUPublicEDKey"] as? String).flatMap({ Data(base64Encoded: $0) }), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else {
            throw no("it has no SUPublicEDKey. Such a version takes updates only over https, and the feed of a test is http.")
        }
        // 1 and "YES" count too.
        func isOn(_ v: Any?) -> Bool { (v as? NSNumber)?.boolValue ?? (v as? NSString)?.boolValue ?? false }
        guard !isOn(was["SURequireSignedFeed"]) else { throw no("it has SURequireSignedFeed, and the feed of a test can't be signed with your key.") }
        guard let s = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)), key.isValidSignature(s, for: try Data(contentsOf: new.file, options: .mappedIfSafe)) else {
            throw no("the signature does not fit \(new.file.lastPathComponent) and the key in the old version. Take sparkle:edSignature of this very file, from sign_update or from your feed.")
        }
        guard VersionOrder.compare(old.build, new.build) == .orderedAscending else { throw no("Sparkle compares CFBundleVersion, and \(new.build.isEmpty ? "an empty one" : new.build) is not newer than \(old.build.isEmpty ? "an empty one" : old.build).") }
        guard new.installer != nil || now["SUPublicEDKey"] != nil else { throw no("the new version has no SUPublicEDKey, and Sparkle does not let it go.") }
    }

    package static func feed(_ new: AppVersion, _ address: String, length: Int, signature: String) -> String {
        func safe(_ s: String) -> String { s.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing("\"", with: "&quot;") }
        let least = AppVersion.info(new.app)?["LSMinimumSystemVersion"] as? String
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><title>\(safe(new.name))</title><item>
        <title>\(safe(new.version))</title>
        <sparkle:version>\(safe(new.build))</sparkle:version>
        <sparkle:shortVersionString>\(safe(new.version))</sparkle:shortVersionString>
        \(least.map { "<sparkle:minimumSystemVersion>\(safe($0))</sparkle:minimumSystemVersion>" } ?? "")
        <enclosure url="\(safe(address))" length="\(length)" type="application/octet-stream" sparkle:edSignature="\(safe(signature.trimmingCharacters(in: .whitespacesAndNewlines)))"\(new.file.pathExtension == "pkg" ? " sparkle:installationType=\"package\"" : "")/>
        </item></channel></rss>

        """
    }

    /// Apache, which is a part of macOS, for this machine alone and as the user.
    package static func server(_ folder: String, _ port: Int) -> String {
        """
        ServerRoot "\(folder)"
        ServerName localhost
        Listen 127.0.0.1:\(port)
        PidFile "\(folder)/httpd.pid"
        ErrorLog "\(folder)/errors.txt"
        \([("mpm_prefork", "mod_mpm_prefork"), ("unixd", "mod_unixd"), ("authz_core", "mod_authz_core"), ("log_config", "mod_log_config")].map { "LoadModule \($0.0)_module /usr/libexec/apache2/\($0.1).so" }.joined(separator: "\n"))
        CustomLog "\(folder)/requests.txt" "%U%q %>s"
        DocumentRoot "\(folder)/files"

        """
    }

    /// Why the new version did not come, by the requests that the server has written down.
    package static func explain(_ requests: String) -> String {
        let r = requests.split(separator: "\n")
        if r.contains(where: { $0.hasPrefix("/update.") }) { return "It has downloaded the update, but the new version is not in its place. The steps may have to press one more button, such as \"Install and Relaunch\"." }
        if r.contains(where: { $0.hasPrefix("/appcast.xml") && !$0.hasPrefix("/appcast.xml?ready") }) { return "It has read the feed, but has not downloaded the update." }
        return "It has not asked for the feed: either the steps did not start the search for updates, or the application takes the address of the feed from its own code (feedURLString)."
    }
}
