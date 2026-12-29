import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct Net: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Watch and change the network of a VM that was started with --net.",
        discussion: """
        Rules hold until the VM is switched off. The guest tools and agents reach the VM another way, so they work offline too.
          viy start vm --net                          viy net set vm --preset 3g
          viy net log vm --follow                     viy net set vm --offline
          viy net dns vm api.example.com 10.0.0.5     viy net dns vm '*.example.com' not-found
          viy net block vm api.example.com            viy net allow vm api.example.com
          viy net capture start vm out.pcap           viy net reset vm
        """,
        subcommands: [Show.self, Set.self, Block.self, DNS.self, Allow.self, Reset.self, Log.self, Capture.self])

    fileprivate static func change(_ vm: String, _ common: Common, _ f: (inout NetworkChange) throws -> Void) throws {
        var c = NetworkChange()
        try f(&c)
        show(try VMClient(home: common.home, vm: vm).call("vm.net_set", c).result.decode(), common)
    }
    fileprivate static func show(_ s: NetworkStatus, _ common: Common) { common.json ? Output.json(s) : s.lines.forEach { print($0) } }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "state", abstract: "Show the rules.")
        @Argument var vm: String
        @OptionGroup var common: Common
        func run() throws { Net.show(try VMClient(home: common.home, vm: vm).call("vm.net").result.decode(), common) }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Make the network slow or bad, or take it away.", discussion: "What is not named stays as it is.")
        @Argument var vm: String
        @Option(help: "Delay, loss and speed of: \(NetworkPreset.allCases.map(\.rawValue).joined(separator: ", ")).") var preset: NetworkPreset?
        @Flag(inversion: .prefixedNo, help: "No network at all.") var offline: Bool?
        @Option(help: "Milliseconds added each way.") var delay: Double?
        @Option(help: "Percent of the packets lost each way.") var loss: Double?
        @Option(help: "Limit to the VM, kbit/s; 0 for none.") var down: Int?
        @Option(help: "Limit from the VM, kbit/s; 0 for none.") var up: Int?
        @Option(help: "Milliseconds added to answers of DNS.") var dnsDelay: Double?
        @Option(help: "Percent of the questions to DNS lost.") var dnsLoss: Double?
        @Flag(inversion: .prefixedNo, help: "Close the known ways to encrypted DNS and iCloud Private Relay, so that names are asked for in the open.") var forcePlainDns: Bool?
        @OptionGroup var common: Common
        func run() throws {
            try Net.change(vm, common) {
                $0.preset = preset; $0.offline = offline; $0.delay = delay; $0.loss = loss; $0.down = down; $0.up = up; $0.dnsDelay = dnsDelay; $0.dnsLoss = dnsLoss; $0.forcePlainDNS = forcePlainDns
                guard $0 != NetworkChange() else { throw ViyError(.badRequest, "Say what to change.", hint: "See: viy net set --help") }
            }
        }
    }

    struct Block: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Close the way to servers.", discussion: "By a name, *.name for everything under it, an address, or a network such as 10.0.0.0/8.")
        @Argument var vm: String
        @Argument var hosts: [String]
        @Option(help: "Only this port.") var port: Int?
        @Flag(help: "Say nothing, so the application waits, instead of refusing.") var drop = false
        @OptionGroup var common: Common
        func run() throws { try Net.change(vm, common) { $0.block = hosts.map { BlockRule(host: $0, port: port, how: drop ? .drop : .refuse) } } }
    }

    struct DNS: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Answer questions about a name instead of the DNS server.",
            discussion: "The answer is one or more addresses, or not-found, refused, or none for silence. macOS in the VM may remember an earlier answer for a while.")
        @Argument var vm: String
        @Argument(help: "A name, or *.name for everything under it.") var name: String
        @Argument var answer: [String]
        @OptionGroup var common: Common
        func run() throws {
            let word = answer.count == 1 ? DNSRule.Answer(rawValue: answer[0].replacing("-", with: "_")) : nil
            try Net.change(vm, common) { $0.dns = [word.flatMap { $0 == .addresses ? nil : DNSRule(name: name, answer: $0) } ?? DNSRule(name: name, answer: .addresses, addresses: answer)] }
        }
    }

    struct Allow: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Take back the rules for servers and names.")
        @Argument var vm: String
        @Argument var hosts: [String]
        @OptionGroup var common: Common
        func run() throws { try Net.change(vm, common) { $0.remove = hosts } }
    }

    struct Reset: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Take back all rules.")
        @Argument var vm: String
        @OptionGroup var common: Common
        func run() throws { try Net.change(vm, common) { $0.reset = true } }
    }

    struct Log: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show connections and questions to DNS.", discussion: "Names, sizes and times only. For the content see: viy net capture")
        @Argument var vm: String
        @Option(help: "Cursor printed by an earlier call; only what is new or changed since.") var since: String?
        @Option(help: "Only connections, or only lookups.") var kind: NetworkLogRequest.Kind?
        @Option(help: "Only this name, *.name, address or network.") var host: String?
        @Option(help: "At most this many.") var limit = 100
        @Flag(help: "Go on until Ctrl+C.") var follow = false
        @OptionGroup var common: Common
        func run() throws {
            let client = try VMClient(home: common.home, vm: vm)
            var r = NetworkLogRequest(since: since, kind: kind, host: host, limit: limit)
            while true {
                let page: NetworkLogPage = try client.call("vm.net_log", r).result.decode()
                if common.json { Output.json(page) } else {
                    page.lines.forEach { print($0) }
                    if !follow { print("cursor \(page.cursor)") }
                }
                guard follow else { return }
                r.since = page.cursor; r.limit = 1000
                if page.remaining == 0 { sleep(1) }
            }
        }
    }

    struct Capture: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Record the packets themselves, for Wireshark or tcpdump.", discussion: "The file holds all that was sent, also what was not encrypted. It ends at 1 GB.", subcommands: [Begin.self, End.self])
        struct Begin: ParsableCommand {
            static let configuration = CommandConfiguration(commandName: "start", abstract: "Start recording.")
            @Argument var vm: String
            @Argument(help: "New .pcap file; without it one in the folder recordings of ViyVM.") var file: String?
            @OptionGroup var common: Common
            func run() throws {
                let path = file.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).path }
                let c: NetworkCapture = try common.client(vm).call("vm.net_capture_start", path.map { ["path": $0] } ?? [:]).result.decode()
                common.json ? Output.json(c) : print("Recording packets into \(c.path)")
            }
        }
        struct End: ParsableCommand {
            static let configuration = CommandConfiguration(commandName: "stop", abstract: "End the recording.")
            @Argument var vm: String
            @OptionGroup var common: Common
            func run() throws {
                let c: NetworkCapture = try common.client(vm).call("vm.net_capture_stop").result.decode()
                common.json ? Output.json(c) : print("\(c.path): \(c.packets) packets, \(c.bytes / 1024) KB" + (c.full == true ? "; it was full before the end" : ""))
            }
        }
    }
}

extension NetworkPreset: @retroactive ExpressibleByArgument {}
extension NetworkLogRequest.Kind: @retroactive ExpressibleByArgument {}
