import Foundation

/// Whether a process waits for an answer of macOS to a question about privacy. Nothing but the log of `tccd` tells it: a process that waits
/// there looks like one that sleeps, and a question on the screen may be left from another command.
public enum ConsentLog {
    static func arguments(last seconds: Int) -> [String] {
        ["/usr/bin/log", "show", "--last", "\(seconds)s", "--style", "compact", "--predicate", "(process == \"tccd\" AND eventMessage BEGINSWITH \"AUTHREQ_\" AND NOT eventMessage BEGINSWITH \"AUTHREQ_SUBJECT\") OR (process == \"kernel\" AND eventMessage CONTAINS \"System Policy: \")"]
    }

    /// Those of the processes that macOS asks a person about, without an answer yet, and those that wait silently behind such a question. A check
    /// that has only no answer yet is neither. Lines that look different on another macOS count as nothing seen.
    ///
    /// Before a folder is read, macOS asks for Full Disk Access first and then for the folder. While the question about that folder is on the screen for
    /// somebody else, nothing is written about the second one, and the process waits all the same: a "no" to the first and then silence. When
    /// it is refused, the kernel says so. What only Full Disk Access opens is asked for without `preflight` (27.3.1), and nothing else comes then.
    static func waiting(_ log: String, _ pids: Set<Int32>) -> (asked: Set<Int32>, silent: Set<Int32>) {
        var before: Set<String> = [], asked: [String: Int32] = [:], prompted: Set<String> = [], silent: Set<Int32> = []
        for line in log.split(separator: "\n") {
            // tccd runs once for the system and once for each user, and each counts its messages by itself.
            guard let m = line.firstMatch(of: /tccd\[(\d+):.*?AUTHREQ_(\w+): msgID=([\d.]+),/) else {
                if let d = line.firstMatch(of: /System Policy: .*?\((\d+)\) deny\(/), let pid = Int32(d.1) { silent.remove(pid) }
                continue
            }
            let key = "\(m.1) \(m.3)"
            switch m.2 {
            case "CTX": if line.contains("service=kTCCServiceSystemPolicyAllFiles, preflight=yes,") { before.insert(key) } else { before.remove(key) }
            // The first process of the line that is not responsible for another one is the one that wants something.
            case "ATTRIBUTION":
                guard let p = line.firstMatch(of: /accessing=\{TCCDProcess: [^}]*?pid=(\d+),/), let pid = Int32(p.1), pids.contains(pid) else { continue }
                asked[key] = pid; silent.remove(pid)
            case "PROMPTING": prompted.insert(key)
            case "RESULT":
                prompted.remove(key)
                guard let pid = asked.removeValue(forKey: key) else { continue }
                if before.contains(key), line.contains("authValue=0,") { silent.insert(pid) }
            default: break
            }
        }
        return (Set(asked.filter { prompted.contains($0.key) }.values), silent)
    }
}
