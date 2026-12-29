import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

/// What the library for tests in Python can't do itself: it has no part of ViyCore. The same steps as in `Host`, `Machine` and `VMImage` of ViyTest.
/// The answers are JSON always. Nobody else should build on them; they change together with the library.
struct TestMachineCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "test-machine", abstract: "Machines of UI tests, for the library viytest.", shouldDisplay: false,
                                                    subcommands: [Look.self, Sweep.self, Make.self, GoOn.self, Remove.self, Keep.self, Prepared.self, Prepare.self, Ready.self, Save.self, Discard.self, Ask.self, Far.self, FarRunner.self, Clean.self])

    struct Look: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "The images, the machines that run, the file that tests lock, and whether the screen of this Mac is locked.")
        /// `stamp` changes when the disk of the image does.
        struct Image: Codable, Equatable { var name: String; var os: String?; var stamp: [String] }
        struct Answer: Codable, Equatable { var lock: String; var images: [Image]; var running: [String]; var locked: Bool }
        @OptionGroup var common: Common
        func run() throws { Output.json(Self.look(common.home)) }
        static func look(_ home: Home) -> Answer {
            Answer(lock: home.url.appending(path: "run/tests.lock").path,
                   images: home.names(.images).compactMap { try? TestImage(home.open(.images, $0)) }.map { Image(name: $0.name, os: $0.os, stamp: $0.stamp) },
                   running: home.names(.vms).filter { (try? home.bundleURL(.vms, $0)).map(VMLock.isHeld) ?? false }, locked: MacScreen.isLocked)
        }
    }

    struct Sweep: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete machines whose tests are gone, for example killed.")
        @OptionGroup var common: Common
        func run() throws { var said: [String] = []; common.home.sweepTestVMs { said.append($0) }; Output.json(["said": said]) }
    }

    struct Make: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Copy an image for tests. The copy switches itself off when their process is gone.")
        @Argument var image: String
        @Argument var name: String
        @Option(help: "Process of the tests.") var owner: Int32
        @Option(help: "What the person called the image; a prepared one has another name.") var base: String
        @Flag(help: "With the saved desktop of the image, to go on from it.") var saved = false
        @OptionGroup var common: Common
        func run() throws { Output.json(["socket": try Self.make(common.home, image, name, owner: owner, base: base, saved: saved).path]) }
        /// Where its runner will listen.
        static func make(_ home: Home, _ image: String, _ name: String, owner: Int32, base: String, saved: Bool = false) throws -> URL {
            guard let mark = ProcessMark(pid: owner) else { throw ViyError(.badRequest, "There is no process \(owner).") }
            guard home.names(.images).contains(image) else { throw ViyError(.vmNotFound, "No image named \"\(image)\".", hint: "Run: viy list") }
            var copy = try home.clone(image, from: .images, to: name, state: saved, testOwner: mark)
            // The user of the VM is looked for by the name of the image.
            if copy.meta.macAccount == nil { copy.meta.macAccount = "macos:\(base)"; try copy.save() }
            if saved { home.markUsed(image) }
            return try home.socketURL(name)
        }
    }

    struct GoOn: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Start a machine of tests from its saved desktop, and wait until its guest tools answer.")
        @Argument var name: String
        @Flag var net = false
        @OptionGroup var common: Common
        func run() throws {
            _ = try TestMachineCommand.own(name, common.home)
            try common.home.goOn(name, executable: Programs.viy, network: net); Output.json(["ok": true])
        }
    }

    /// The machine of tests, or a refusal: these commands never touch another VM.
    private static func own(_ name: String, _ home: Home) throws -> VMBundle {
        let vm = try home.open(.vms, name)
        guard vm.meta.testOwner != nil else { throw ViyError(.badRequest, "\"\(name)\" is not a machine of tests.") }
        return vm
    }
    static func remove(_ name: String, _ home: Home) throws {
        _ = try own(name, home)
        try home.removeTestVM(name)
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Switch a machine of tests off and delete it.")
        @Argument var name: String
        @OptionGroup var common: Common
        func run() throws { try TestMachineCommand.remove(name, common.home); Output.json(["ok": true]) }
    }

    struct Keep: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Save a machine of tests and leave it to the person.")
        @Argument var name: String
        @OptionGroup var common: Common
        func run() throws {
            let home = common.home
            _ = try TestMachineCommand.own(name, home)
            try home.stop(name, save: true)
            var vm = try home.open(.vms, name)
            vm.meta.testOwner = nil
            try vm.save()
            Output.json(["ok": true])
        }
    }

    struct Clean: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete machines of tests that have just been ended, here or on the Mac of VIY_MAC. For viy test, when it was killed.")
        @OptionGroup var common: Common
        func run() throws { TestMac.sweep(try Mac.fromEnvironment(), common.home) { print($0) } }
    }

    /// Which prepared image is meant.
    struct Mark: ParsableArguments {
        @Option(help: "The image that it was made from.") var base: String
        @Option(help: "What the tests call the preparation.") var called: String
        @Option(help: "Changes when it has to be made anew.") var key: String
        var mark: PreparedMark { PreparedMark(image: base, name: called, key: key) }
    }

    struct Prepared: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Look for a prepared image, and delete those that are out of date.")
        struct Answer: Codable, Equatable { var image: String?; var outdated: [String] = [] }
        @OptionGroup var mark: Mark
        @OptionGroup var common: Common
        func run() throws { Output.json(try Self.look(common.home, mark.mark)) }
        static func look(_ home: Home, _ mark: PreparedMark) throws -> Answer {
            var out = Answer()
            for name in home.names(.images) {
                guard let old = try? home.open(.images, name).meta.prepared, old.image == mark.image, old.name == mark.name else { continue }
                if old == mark { out.image = name; continue }
                try home.delete(.images, name); out.outdated.append(name)
            }
            return out
        }
    }

    struct Prepare: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Shut a machine of tests down and make a prepared image of it.")
        @Argument var vm: String
        @Argument var name: String
        @OptionGroup var mark: Mark
        @OptionGroup var common: Common
        func run() throws {
            _ = try TestMachineCommand.own(vm, common.home)
            try common.home.stop(vm)
            try Self.make(common.home, vm, name, mark.mark); Output.json(["ok": true])
        }
        static func make(_ home: Home, _ vm: String, _ name: String, _ mark: PreparedMark) throws {
            let half = name + ".new"
            // Left half done by tests that were killed; nobody else makes it now, for the caller holds the lock of the tests.
            if home.names(.images).contains(half) { try home.delete(.images, half) }
            var made = try home.makeImage(vm, name: half, state: false)
            made.meta.prepared = mark; made.meta.origin = mark.image
            try made.save()
            // Under its own name only when it is whole.
            try FileManager.default.moveItem(at: made.url, to: home.bundleURL(.images, name))
        }
    }
    /// Which saved desktop is meant.
    struct Desktop: ParsableArguments {
        @Argument(help: "The image that machines are copied from.") var image: String
        @Option(help: "What the person called it.") var base: String
        @Option(help: "What the tests call the preparation.") var called: String?
        @Flag var net = false
        @Option(help: "A condition, as JSON; may be repeated.") var condition: [String] = []
        func mark(_ home: Home) throws -> ReadyMark {
            let all = try condition.map { try JSONDecoder().decode(ConditionChange.self, from: Data($0.utf8)).summary }
            return try .ofTests(home, image, base: base, prepared: called, network: net, conditions: all)
        }
    }

    struct Ready: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Look for an image with a saved desktop, and delete those that nobody needs any more.")
        /// `name` is for a new one, and `problem` why there can be none.
        struct Answer: Codable, Equatable { var image: String?; var name: String; var problem: String?; var gone: [String] = [] }
        @OptionGroup var desktop: Desktop
        @OptionGroup var common: Common
        func run() throws { Output.json(try Self.look(common.home, desktop.image, desktop.mark(common.home))) }
        static func look(_ home: Home, _ image: String, _ mark: ReadyMark) throws -> Answer {
            let (fits, gone) = home.readyImages(for: mark)
            var out = Answer(image: fits, name: mark.name(for: image))
            for g in gone {
                out.gone.append("the saved desktop \(g.name) \(g.why), deleting it")
                do { try home.delete(.images, g.name) } catch { out.gone.append("could not delete \(g.name): \(error)") }
            }
            if fits == nil { do { try home.checkRoomForState(of: home.open(.images, image)) } catch let e as ViyError { out.problem = e.message } }
            return out
        }
    }

    struct Save: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Wait until a machine of tests is at rest, and make an image with its desktop.")
        struct Answer: Codable { var image: String; var calm: Bool }
        @Option(help: "The machine.") var vm: String
        @OptionGroup var desktop: Desktop
        @OptionGroup var common: Common
        func run() throws {
            let home = common.home, mark = try desktop.mark(home), name = mark.name(for: desktop.image)
            _ = try TestMachineCommand.own(vm, home)
            let calm = try home.waitUntilCalm(vm)
            try home.makeReady(vm, name: name, mark: mark)
            Output.json(Answer(image: name, calm: calm))
        }
    }

    struct Discard: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Delete an image with a saved desktop that tests made.")
        @Argument var image: String
        @OptionGroup var common: Common
        func run() throws { try Self.discard(image, common.home); Output.json(["ok": true]) }
        static func discard(_ image: String, _ home: Home) throws {
            guard try home.open(.images, image).meta.ready?.tests == true else { throw ViyError(.badRequest, "\(image) was not made by tests.") }
            try home.delete(.images, image)
        }
    }
}
