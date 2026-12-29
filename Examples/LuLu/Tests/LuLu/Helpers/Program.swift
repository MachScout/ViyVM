import Testing
import ViyTest

/// How a program that wanted to connect ended.
enum Outcome: Equatable {
    case passed
    /// LuLu refuses at once: `curl` ends with 7. While an alert waits for an answer nothing comes, and that is `timedOut`.
    case refused, timedOut
    case other(Int)

    init(curl code: Int) { self = switch code { case 0: .passed; case 7: .refused; case 28: .timedOut; default: .other(code) } }
}

/// A program of its own for every test. LuLu keeps rules by path, so no test sees the rules of another.
struct Program: Sendable {
    let vm: VM
    let path: String
    var name: String { String(path.split(separator: "/").last!) }

    /// Spotlight does not index it. In a folder that it does index, LuLu now and then takes a new program for one that was there
    /// before it (BUG-07), because Spotlight has no date of it yet.
    static let folder = "/tmp/viy-lulu"

    init(_ path: String, vm: VM = .current) { self.path = path; self.vm = vm }

    static func curl(in folder: String = folder) async throws -> Program { try await copy(of: "/usr/bin/curl", in: folder) }

    /// A copy signed anew: what Apple signed, LuLu may allow by itself.
    static func copy(of tool: String, as name: String? = nil, in folder: String = folder, vm: VM = .current) async throws -> Program {
        let name = name ?? randomName(String(tool.split(separator: "/").last!)), path = "\(folder)/\(name)"
        try await vm.sh("mkdir -p '\(folder)' && cp '\(tool)' '\(path)' && codesign -f -s - -i 'test.\(name)' '\(path)'")
        return Program(path, vm: vm)
    }

    /// `curl` until it ends.
    func get(_ url: String, limit: Int = 8) async throws -> Outcome {
        Outcome(curl: Int(try await vm.run("'\(path)' \(Self.options(limit)) '\(url)'", timeout: Double(limit) + 10).status))
    }

    /// `curl` that goes on while the test answers an alert.
    func ask(_ urls: String...) async throws -> Request {
        // Every file needs its own -o.
        try await start("\(Self.options(60)) " + urls.map { "'\($0)'" }.joined(separator: " -o /dev/null "))
    }

    /// The program with these arguments, in the background.
    func start(_ arguments: String, input: String? = nil) async throws -> Request {
        let out = "\(Self.folder)/\(randomName("out"))", line = (input.map { "echo \($0) | " } ?? "") + "'\(path)' \(arguments)"
        try await vm.write("\(line) > /dev/null 2>&1\necho $? > \(out)\n", to: "\(out).sh")
        try await vm.sh("nohup /bin/sh \(out).sh > /dev/null 2>&1 &")
        return Request(program: self, out: out)
    }

    /// Repeats it until it ends like this: LuLu reads its files and takes over the network in its own time.
    func becomes(_ outcome: Outcome, _ url: String, within: Double = 30) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(within)
        repeat { if try await get(url, limit: 5) == outcome { return true } } while ContinuousClock.now < end
        return false
    }

    private static func options(_ limit: Int) -> String { "-sS -m \(limit) -o /dev/null" }
}

struct Request: Sendable {
    let program: Program
    let out: String

    /// Nil while it still waits.
    func code(within: Double = 30) async throws -> Int? {
        let line = "for i in $(seq \(max(1, Int(within * 10)))); do [ -s \(out) ] && break; sleep 0.1; done; cat \(out) 2>/dev/null"
        return Int(try await program.vm.run(line, timeout: within + 20).output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    func outcome(within: Double = 30) async throws -> Outcome? { try await code(within: within).map(Outcome.init(curl:)) }
}

/// A server in the VM itself. By the address of its network card a connection to it is a connection to outside for LuLu,
/// and nothing depends on the internet.
struct Server: Sendable {
    static let port = 8099
    let address: String
    var url: String { "http://\(address):\(Self.port)/" }
    var local: String { "http://127.0.0.1:\(Self.port)/" }

    static func start(vm: VM = .current) async throws -> Server {
        let script = """
        use IO::Socket::IP;
        $SIG{CHLD} = "IGNORE";
        $s = IO::Socket::IP->new(LocalHost => "::", LocalPort => \(port), Listen => 128, ReuseAddr => 1, V6Only => 0) or die $@;
        while (1) {
            $c = $s->accept or next;
            if (!fork) { sysread $c, $b, 4096; print $c "HTTP/1.1 200 OK\\r\\nContent-Length: 2\\r\\nConnection: close\\r\\n\\r\\nok"; exit }
            close $c;
        }
        """
        let file = Shared.file("server.pl")
        try await vm.write(script, to: file)
        // The one of the test before may still run.
        try await vm.sh("""
        if ! nc -z 127.0.0.1 \(port) 2>/dev/null; then nohup /usr/bin/perl \(file) > /dev/null 2>&1 & fi
        for i in $(seq 100); do nc -z 127.0.0.1 \(port) 2>/dev/null && exit 0; sleep 0.1; done; exit 1
        """)
        return Server(address: try await vm.sh("ipconfig getifaddr en0"))
    }
}
