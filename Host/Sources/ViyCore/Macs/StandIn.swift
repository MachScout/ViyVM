#if DEBUG
import Foundation

/// Stands in for `ssh` where there is no second Mac: it does here, with other folders, what it is told to do over there. For tests and `viy-e2e`.
///
/// A host is a folder with `home` for its VMs and `support` for its settings. Its accounts are a file, so nothing touches the user's Keychain.
public struct StandIn: Sendable {
    public let folder: URL, host: String, home: Home

    /// The programs that this process starts take it too, by VIY_SSH.
    public static let program: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "viy-ssh-\(getpid())"), url = folder.appending(path: "ssh")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try! Data(script.utf8).write(to: url)
        chmod(url.path, 0o700); setenv("VIY_SSH", url.path, 1)
        atexit { try? FileManager.default.removeItem(at: StandIn.program.deletingLastPathComponent()) }
        return url
    }()

    /// A `home` that is given stays: images can be copied without taking space only within one disk.
    public init(home: URL? = nil, environment: [String: String] = [:]) throws {
        host = "far-\(UUID().uuidString.prefix(6).lowercased())"
        folder = Self.program.deletingLastPathComponent().appending(path: host)
        let files = FileManager.default
        try files.createDirectory(at: folder.appending(path: "support"), withIntermediateDirectories: true)
        self.home = Home(url: home ?? folder.appending(path: "a home"))
        try files.createDirectory(at: self.home.url, withIntermediateDirectories: true)
        var all = ProcessInfo.processInfo.environment.filter { ["HOME", "USER", "LOGNAME", "TMPDIR"].contains($0.key) }
        all.merge(["PATH": "/usr/bin:/bin", "VIY_HOME": self.home.url.path, "VIY_SUPPORT": folder.appending(path: "support").path, "VIY_TEST_CREDENTIALS": folder.appending(path: "accounts.json").path]) { $1 }
        try Data(all.merging(environment) { $1 }.map { "\($0)=\($1)\n" }.joined().utf8).write(to: folder.appending(path: "environment"))
    }

    public func mac(_ name: String = "studio", viy: URL) -> Mac { Mac(name: name, host: host, viy: viy.path) }
    /// Deletes what the connection to such a Mac left in the folder of the sockets.
    public func forget(_ mac: Mac) {
        let link = SSHLink(mac)
        for f in (try? FileManager.default.contentsOfDirectory(atPath: link.folder.path)) ?? [] where f.hasPrefix(link.tag) { try? FileManager.default.removeItem(at: link.folder.appending(path: f)) }
    }

    /// The Mac falls asleep, or wakes up.
    public func sleeps(_ yes: Bool) throws {
        let mark = folder.appending(path: "asleep")
        if yes { try Data().write(to: mark); cut() } else { try FileManager.default.removeItem(at: mark) }
    }
    /// Ends the connection and all that goes through it.
    public func cut() {
        try? FileManager.default.removeItem(at: folder.appending(path: "open"))
        let list = folder.appending(path: "running")
        for pid in ((try? String(contentsOf: list, encoding: .utf8)) ?? "").split(separator: "\n").compactMap({ pid_t($0) }) { kill(pid, SIGTERM) }
        try? FileManager.default.removeItem(at: list)
    }
    public func remove() {
        cut()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Of ssh it knows only what `SSHLink` uses. A forwarded socket is a link to it, and the greeting is what the files of a login shell may say.
    private static let script = #"""
        #!/bin/sh
        op=; forward=
        while [ $# -gt 0 ]; do
          case "$1" in
            -o) shift ;;
            -O) op=$2; shift ;;
            -L) forward=$2; shift ;;
            --) host=$2; shift 2; break ;;
            *) echo "unknown option $1" >&2; exit 255 ;;
          esac
          shift
        done
        far="$(dirname "$0")/$host"
        [ -d "$far" ] || { echo "ssh: Could not resolve hostname $host: nodename nor servname provided, or not known" >&2; exit 255; }
        [ -e "$far/asleep" ] && { echo "ssh: connect to host $host port 22: Operation timed out" >&2; exit 255; }
        case "$op" in
          check) [ -e "$far/open" ] || exit 255; exit 0 ;;
          exit) rm -f "$far/open"; exit 0 ;;
          forward) [ -e "$far/open" ] || exit 255; ln -sfn "${forward#*:}" "${forward%%:*}"; exit ;;
        esac
        command=$*
        : > "$far/open"
        [ "$command" = true ] && exit 0
        set --
        while IFS= read -r line; do set -- "$@" "$line"; done < "$far/environment"
        echo $$ >> "$far/running"
        trap 'kill $child 2>/dev/null; exit 255' TERM
        echo "Welcome to $host"
        env -i "$@" /bin/sh -c "$command" <&0 &
        child=$!
        wait $child
        """#
}
#endif
