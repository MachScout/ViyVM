import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

/// What the library in Python asks about files of this Mac, and about what it has read in a VM. The answers come from the code that ViyTest uses
/// too, so the two judge alike.
enum TestQuestion: Codable {
    /// Versions of an application in a file, or in a folder with `all`.
    case versions(path: String, ids: [String], all: Bool)
    /// Why permissions given to the old one are not for the new one; null when they stay.
    case permissionsLost(old: AppVersion, new: AppVersion)
    /// The command for the VM that tells what is installed; the paths of applications come behind it.
    case lookCommand
    /// Those that read settings and files of the first version.
    case commands(versions: [AppVersion], keeping: [String])
    /// What `look` found at the place of this version; null when nothing is there.
    case installed(version: AppVersion, path: String, look: String)
    case oldParts(old: AppVersion, new: AppVersion, path: String, before: String, now: String)
    /// `settings` is null when macOS has none.
    case data(settings: String?, names: String, contents: String, keeping: [String])
    case dataChanges(before: AppData, now: AppData)
    case sparkleCheck(old: AppVersion, new: AppVersion, signature: String)
    case sparkleFiles(new: AppVersion, folder: String, port: Int, length: Int, signature: String)
    case sparkleSaid(requests: String)
    /// What is not as a test expects it. Without `allowed` other changes don't matter.
    case systemProblems(changes: SystemChanges, wanted: [SystemExpectation], allowed: [SystemExpectation]?, unknown: [SystemArea])

    struct Versions: Codable { var versions: [AppVersion]; var said: [String] }
    struct Commands: Codable { var settings, names, contents: [String] }
    struct Installed: Codable { var version, build: String; var wrong: String? }
    /// `missing` are those of `keeping` that are not there. Without `data` the settings could not be read.
    struct Data: Codable { var data: AppData?; var missing: [String] }
    struct Change: Codable { var kind: DataChange.Kind; var what: DataChange.What; var name, words: String }
    struct Files: Codable { var feed, server: String }

    func answer(_ archives: Archives = .shared) throws -> JSONValue {
        switch self {
        case .versions(let path, let ids, let all):
            guard all else { return try JSONValue(encoding: Versions(versions: [AppVersion(URL(filePath: path), ids, archives)], said: [])) }
            var said: [String] = []
            let found = try AppVersions(in: URL(filePath: path), ids, archives) { said.append($0) }
            return try JSONValue(encoding: Versions(versions: Array(found), said: said))
        case .permissionsLost(let old, let new): return new.permissionsLost(since: old).map(JSONValue.string) ?? .null
        case .lookCommand: return try JSONValue(encoding: SystemLook.command)
        case .commands(let versions, let keeping):
            return try JSONValue(encoding: Commands(settings: AppData.settingsCommand(versions[0]), names: AppData.namesCommand(versions), contents: AppData.contentsCommand(keeping)))
        case .installed(let version, let path, let look):
            guard let there = SystemLook(look).apps.first(where: { $0.path == path }) else { return .null }
            return try JSONValue(encoding: Installed(version: there.version, build: there.build, wrong: there.differs(from: version)))
        case .oldParts(let old, let new, let path, let before, let now): return try JSONValue(encoding: SystemLook(now).old(old, new, at: path, before: SystemLook(before)))
        case .data(let settings, let names, let contents, let keeping):
            let all = settings.map(AppData.settings) ?? [:]
            guard let all else { return try JSONValue(encoding: Data(data: nil, missing: [])) }
            var d = AppData(settings: all)
            d.add(names: names)
            let missing = d.add(contents: contents, of: keeping)
            return try JSONValue(encoding: Data(data: d, missing: missing))
        case .dataChanges(let before, let now): return try JSONValue(encoding: before.changes(until: now).map { Change(kind: $0.kind, what: $0.what, name: $0.name, words: $0.description) })
        case .sparkleCheck(let old, let new, let signature): try SparkleFeed.check(old, new, signature: signature); return .null
        case .sparkleFiles(let new, let folder, let port, let length, let signature):
            return try JSONValue(encoding: Files(feed: SparkleFeed.feed(new, "http://localhost:\(port)/update.\(new.file.pathExtension)", length: length, signature: signature), server: SparkleFeed.server(folder, port)))
        case .sparkleSaid(let requests): return .string(SparkleFeed.explain(requests))
        case .systemProblems(let changes, let wanted, let allowed, let unknown):
            return try JSONValue(encoding: SystemExpectation.problems(changes, wanted: wanted, others: allowed, unknown: Set(unknown)))
        }
    }
}

extension TestMachineCommand {
    struct Ask: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Answer a question on standard input.")
        @OptionGroup var common: Common
        func run() throws { Output.json(try JSONDecoder().decode(TestQuestion.self, from: FileHandle.standardInput.readToEnd() ?? Data()).answer()) }
    }

    // MARK: Another Mac

    /// Does the commands about machines on the Mac of VIY_MAC, for as long as the tests run: each line of standard input is the words of one, each
    /// line of the output its answer. The desk over there owns the machines and holds the lock, so both go when this process does; and that
    /// ends with its input and with the tests, also when they are killed.
    struct Far: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Do these commands on the Mac of VIY_MAC.")
        struct Answer: Encodable { var value: JSONValue?; var error: ViyError? }
        @OptionGroup var common: Common

        func run() throws {
            // The end of the input is only seen between two commands, and a start over there takes long.
            let tests = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .global())
            tests.setEventHandler { Foundation.exit(0) }; tests.resume()
            var desk: FarDesk?
            while let line = readLine() {
                var out = Answer()
                do {
                    guard let mac = try Mac.fromEnvironment() else { throw ViyError(.badRequest, "VIY_MAC is not set.") }
                    // A lost connection is a new desk for the next test. The machines of the old one switch themselves off.
                    if desk?.isOpen != true { desk = try FarDesk(mac) }
                    out.value = try Self.perform(JSONDecoder().decode([String].self, from: Data(line.utf8)), desk!, common.home)
                } catch { out.error = error as? ViyError ?? ViyError(.internalError, "\(error)") }
                let e = JSONEncoder(); e.outputFormatting = .withoutEscapingSlashes
                print(String(decoding: try e.encode(out), as: UTF8.self))
            }
        }

        /// The same words and answers as here. `home` is of this Mac, for the lock among the tests here.
        static func perform(_ words: [String], _ desk: FarDesk, _ home: Home) throws -> JSONValue {
            if words == ["lock"] { return .object(["ok": try desk.ask(.lock)]) }
            if words == ["unlock"] { try desk.ask(.unlock); return .object(["ok": .bool(true)]) }
            func images() throws -> [TestImage] { try desk.ask(.images).decode() }
            switch try Viy.parseAsRoot(words) {
            case is Look:
                return try JSONValue(encoding: Look.Answer(lock: home.url.appending(path: "run/tests-\(desk.mac.name).lock").path, images: images().map { .init(name: $0.name, os: $0.os, stamp: $0.stamp) },
                                                           running: desk.ask(.running).decode(), locked: false))
            case is Sweep: return .object(["said": try desk.ask(.sweep)])
            case let c as Make: try desk.ask(.clone(image: c.image, name: c.name, base: c.base)); return .object(["socket": .string("")])
            case let c as Start: try desk.ask(.start(name: c.vm, network: c.net))
            case let c as Remove: try desk.ask(.remove(name: c.name))
            case let c as Keep: try desk.ask(.keep(name: c.name))
            case let c as Prepared:
                var out = Prepared.Answer()
                for i in try images() {
                    guard let old = i.prepared, old.image == c.mark.base, old.name == c.mark.called else { continue }
                    if old == c.mark.mark { out.image = i.name; continue }
                    try desk.ask(.deleteImage(name: i.name)); out.outdated.append(i.name)
                }
                return try JSONValue(encoding: out)
            case let c as Prepare: try desk.ask(.prepare(vm: c.vm, image: c.name, mark: c.mark.mark))
            default: throw ViyError(.badRequest, "\(words.joined(separator: " ")) works only on the Mac where it is called.")
            }
            return .object(["ok": .bool(true)])
        }
    }

    /// Speaks for the runner of a VM on the Mac of VIY_MAC, with the frames of its socket on standard input and output. Files that a request names
    /// are of this Mac.
    struct FarRunner: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Pass requests on to the runner of a VM on the Mac of VIY_MAC.")
        @Argument var name: String
        @OptionGroup var common: Common
        func run() throws {
            guard let mac = try Mac.fromEnvironment() else { throw ViyError(.badRequest, "VIY_MAC is not set.") }
            try FarPlaces.overStandardStreams { try Self.serve($0) { try VMClient(mac: mac, vm: name, clientId: $0) } }
        }

        static func serve(_ socket: FrameSocket, _ connect: (String) throws -> VMClient) throws {
            guard case .hello(let hello)? = try socket.receiveMessage() else { return }
            let client: VMClient
            do { client = try connect(hello.clientId ?? VMClient.ownName) } catch { return try socket.send(.response(Response(id: 0, error: error as? ViyError ?? ViyError(.internalError, "\(error)")))) }
            try socket.send(.welcome(Welcome()))
            while case .request(let r)? = try socket.receiveMessage() {
                do {
                    // The library knows how long to wait, and ends this process when it is too long.
                    let (result, data) = try client.call(r.method, r.params, timeout: 3600)
                    var frames = [try Message.response(Response(id: r.id, result: result)).frame()]
                    if let data, let id = result["stream"]?.int.map(UInt32.init) {
                        for start in stride(from: 0, to: data.count, by: 64 << 10) { frames.append(.chunk(stream: id, data.dropFirst(start).prefix(64 << 10))) }
                        frames.append(.chunk(stream: id, Foundation.Data()))
                    }
                    try socket.send(frames)
                } catch let e as ViyError { try socket.send(.response(Response(id: r.id, error: e))) }
            }
        }
    }
}
