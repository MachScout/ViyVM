import ViyProtocol

/// Waits for the network of a VM that goes on from a saved state. While it was off, this Mac may have given the network of its VMs other
/// addresses. macOS in the guest then asks for its old one again, in vain, and gets a new one only after about ten seconds.
@MainActor struct NetworkBack {
    let guest: GuestHub
    var seconds = 15
    var forTools = 5.0

    /// The router answers for DNS, so its port 53 is open also when this Mac itself is offline. The address of a router that is not
    /// there any more answers nothing.
    static let script = #"""
    while (( SECONDS < $1 )); do
      router=$(/sbin/route -n get default 2>/dev/null | /usr/bin/awk '/gateway:/ { print $2 }')
      [[ -n $router ]] && /usr/bin/nc -z -G 1 $router 53 2>/dev/null && exit 0
      /bin/sleep 0.2
    done
    exit 1
    """#

    /// Rules that let nothing through are kept over the pause; then there is nothing to wait for.
    static func canCome(_ rules: NetworkRules?) -> Bool { rules.map { !$0.offline && $0.loss < 100 } ?? true }

    /// False when the time was out.
    func wait() async throws -> Bool {
        await guest.wait(for: .root, seconds: forTools)
        // At the login window there is no user to run it.
        let root = guest.parts[.root]?.hello.capabilities.contains(.asRoot) == true ? true : nil
        let command = ["/bin/zsh", "-fc", Self.script, "zsh", "\(seconds)"]
        let r: ExecResult = try await guest.call(.root, "exec.run", JSONValue(encoding: ExecRequest(command: command, timeout: Double(seconds) + 5, root: root)), timeout: Double(seconds) + 10).decode()
        return r.status == 0
    }
}
