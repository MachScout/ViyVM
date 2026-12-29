import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct RegistryCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "registry", abstract: "Registries that images are pushed to and pulled from.", subcommands: [Login.self, Logout.self])

    struct Login: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Check a login and keep it in the Keychain.",
            discussion: """
            Asks for the password. From a script it comes from standard input:
              printf %s "$PASSWORD" | viy registry login registry.lan --user ci
            Without the Keychain, as on a Mac that nobody logs in to, set VIY_REGISTRY, VIY_REGISTRY_USER and VIY_REGISTRY_PASSWORD instead.
            """)
        @Argument(help: "Address of the registry, for example registry.lan or 10.0.0.5:5000.") var registry: String
        @Option(help: "Name of the user.") var user: String?
        @OptionGroup var connection: ConnectionOptions
        @OptionGroup var common: Common

        func run() throws {
            let host = try ImageReference.check(host: registry), terminal = isatty(STDIN_FILENO) == 1
            var user = user ?? ""
            if user.isEmpty {
                guard terminal else { throw ViyError(.badRequest, "The name of the user is missing.", hint: "Add --user <name>.") }
                print("user: ", terminator: ""); fflush(stdout); user = readLine() ?? ""
            }
            let password = terminal ? try CredentialsCommand.Set.hidden("password: ") : String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
            guard !user.isEmpty, !user.contains(":"), !password.isEmpty else { throw ViyError(.badRequest, "A login needs a user, without a colon, and a password.") }
            let login = Credential(fields: ["login": Secret(user), "password": Secret(password)]), client = try RegistryClient(host, insecure: connection.insecure, login: login)
            defer { client.close() }
            try client.check()
            try RegistryLogins.store().write(host, login)
            common.done("Logged in to \(host) as \(user)")
        }
    }

    struct Logout: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Forget the login of a registry.")
        @Argument var registry: String
        @OptionGroup var common: Common
        func run() throws { let host = try ImageReference.check(host: registry); try RegistryLogins.store().remove(host); common.done("Forgot the login of \(host)") }
    }
}

struct ConnectionOptions: ParsableArguments {
    @Flag(help: "Use HTTP: everybody in the network can read the password and change the image. For a registry on this Mac or for trying.") var insecure = false

    func client(_ ref: ImageReference) throws -> RegistryClient { try RegistryClient(ref.host, insecure: insecure, login: RegistryLogins.find(ref.host)) }
}

extension ImageCommand {
    struct Push: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Send an image to a registry.",
            discussion: """
              viy image push sequoia-xcode registry.lan/macos/sequoia-xcode:16.4
            Only what the registry does not have yet is sent, so the next version of an image is quick, and an interrupted push goes on. \
            The saved state and shared folders stay here. Passwords are not in an image of ViyVM, but everything that was put on its disk is.
            """)
        @Argument(help: "Image to send.") var name: String
        @Argument(help: "Where to: registry/name:tag.") var reference: String
        @Option(name: .customLong("piece"), help: "Size of the pieces of the disk in MB, 1 to 512. Images share only pieces of the same size.") var pieceMB = Home.pieceMB
        @OptionGroup var connection: ConnectionOptions
        @OptionGroup var common: Common
        func run() throws {
            let ref = try ImageReference(reference), client = try connection.client(ref)
            defer { client.close() }
            let r = try common.home.push(name, to: ref, client, pieceMB: pieceMB, progress: percent("Pushing"))
            common.json ? Output.json(r) : print("Pushed \(ref)\n\(r.digest)\n\(Self.told(r, "sent"))")
        }
        static func told(_ r: TransferredImage, _ word: String) -> String {
            func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
            return "\(size(r.movedBytes)) of \(size(r.bytes)) \(word), \(r.moved) of \(r.pieces) pieces"
        }
    }

    struct Pull: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Get an image from a registry.",
            discussion: """
              viy image pull registry.lan/macos/sequoia-xcode:16.4
              viy image pull registry.lan/macos/sequoia-xcode@sha256:…      exactly this version
            The image is called sequoia-xcode-16.4 here. From a similar image that is here already, everything equal is taken. \
            An interrupted pull goes on. Images of Tart with a raw disk can be pulled too; they have no guest tools.
            """)
        @Argument(help: "What to get: registry/name:tag.") var reference: String
        @Option(help: "Name of the image on this Mac.") var name: String?
        @Flag(help: "Put it in place of an image with this name. VMs made from the old one stay.") var replace = false
        @OptionGroup var connection: ConnectionOptions
        @OptionGroup var common: Common
        func run() throws {
            let ref = try ImageReference(reference), client = try connection.client(ref), home = common.home
            defer { client.close() }
            let r = try home.pull(ref, as: name, client, replace: replace, progress: percent("Pulling"))
            common.json ? Output.json(r) : print("The image \(r.name) is here\n\(r.digest)\n\(Push.told(r, "fetched"))")
            if let t = AccountNote.text(image: r.name, home) { FileHandle.standardError.write(Data((t + "\n").utf8)) }
        }
    }
}
