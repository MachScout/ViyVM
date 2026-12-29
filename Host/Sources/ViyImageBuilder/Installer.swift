import Foundation
import ViyCore
import ViyRunner
import ViyProtocol
import Virtualization

/// What an IPSW file holds, read before anything is done with it.
public struct RestoreImage: Sendable {
    public var url: URL
    public var version: String, major: Int, build: String
    var model: Data, cpus: Int, memory: UInt64
    /// The hardware model it asks for: 1 for old systems, which run on no other.
    public var modelVersion: Int? { MachineIdentity.modelVersion(model) }

    public init(_ url: URL) throws {
        let answer = Answer<(String, Int, String, Data, Int, UInt64)>()
        VZMacOSRestoreImage.load(from: url) { r in
            answer.give(Result {
                let i = try r.get(), v = i.operatingSystemVersion
                guard let c = i.mostFeaturefulSupportedConfiguration else { throw ViyError(.badRequest, "This Mac can't run macOS \(v.majorVersion).\(v.minorVersion) in a VM.", hint: "It may need a newer macOS on this Mac.") }
                return (Release.words(v), v.majorVersion, i.buildVersion, c.hardwareModel.dataRepresentation, c.minimumSupportedCPUCount, c.minimumSupportedMemorySize)
            })
        }
        do { (version, major, build, model, cpus, memory) = try answer.wait() } catch let e as ViyError { throw e } catch {
            throw ViyError(.badRequest, "Can't read \(url.path): \(error.localizedDescription)")
        }
        self.url = url
    }
}

/// Carries a result out of a callback.
final class Answer<T>: @unchecked Sendable {
    private var result: Result<T, any Error>?
    private let done = DispatchSemaphore(value: 0)
    func give(_ r: Result<T, any Error>) { result = r; done.signal() }
    func wait() throws -> T { done.wait(); return try result!.get() }
}

public enum Installer {
    /// Whether this Mac still runs the hardware model; asked before anything is downloaded.
    public static func supports(_ model: Data) -> Bool { VZMacHardwareModel(dataRepresentation: model)?.isSupported ?? false }

    /// Installs macOS into a new folder. It takes several minutes and leaves a machine that has never been started.
    static func install(_ image: RestoreImage, identity: NewIdentity?, disk gigabytes: Int, cpus: Int, memory: UInt64, into folder: URL, progress: @escaping @Sendable (Double) -> Void) throws {
        let who = identity ?? NewIdentity(model: image.model, identifier: MachineIdentity.identifier(ecid: MachineIdentity.randomECID()))
        guard let model = VZMacHardwareModel(dataRepresentation: who.model), model.isSupported else { throw ViyError(.badVM, "This Mac does not support the hardware model.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let config = VMConfig(hardwareModel: who.model, machineIdentifier: who.identifier, macAddress: MachineIdentity.randomMAC(),
                              cpuCount: max(cpus, image.cpus), cpuCountMin: image.cpus, memorySize: max(memory, image.memory), memorySizeMin: image.memory)
        var meta = VMMeta(origin: "macOS \(image.version) (\(image.build))", createdAt: Date())
        meta.os = image.version
        let bundle = VMBundle(url: folder, config: config, meta: meta)
        FileManager.default.createFile(atPath: bundle.disk.path, contents: nil)
        let h = try FileHandle(forWritingTo: bundle.disk); try h.truncate(atOffset: UInt64(gigabytes) * 1_000_000_000); try h.close()
        _ = try VZMacAuxiliaryStorage(creatingStorageAt: bundle.nvram, hardwareModel: model, options: [])
        try bundle.save()

        let queue = DispatchQueue(label: "com.machscout.viyvm.install"), job = Job(), answer = Answer<Void>(), configuration = try bundle.configuration()
        let watch = Watch(progress)
        queue.async {
            let vm = VZVirtualMachine(configuration: configuration, queue: queue)
            let installer = VZMacOSInstaller(virtualMachine: vm, restoringFromImageAt: image.url)
            job.vm = vm; job.installer = installer
            job.observer = installer.progress.observe(\.fractionCompleted) { p, _ in watch.tell(p.fractionCompleted) }
            installer.install { r in answer.give(r.mapError { $0 as any Error }) }
        }
        defer { queue.sync { job.observer = nil; job.installer = nil; job.vm = nil } }
        do { try answer.wait() } catch { throw Self.explain(error) }
        // It switches the machine off itself, a moment after it is done.
        for _ in 0..<120 { if queue.sync(execute: { job.vm?.state == .stopped }) { return }; usleep(500_000) }
        let stopped = Answer<Void>()
        queue.async { job.vm?.stop { e in stopped.give(e.map { .failure($0) } ?? .success(())) } }
        try stopped.wait()
    }

    static let noPlace = ViyError(.vmLimit, "macOS runs at most two macOS VMs at a time, and installing takes one of them.", hint: "Stop one: viy list, viy stop <vm>.")

    /// Seen on 2026-12-24: the TLS connection to the signing server failed for a minute, and later it worked. Nothing is installed by then.
    static func isWorthAnotherTry(_ e: any Error) -> Bool { (e as? ViyError)?.message.contains("signs every installation") == true }

    /// The installer says only that it failed; the reason lies in the errors under it.
    static func explain(_ error: any Error) -> ViyError {
        var chain = [error as NSError]
        while chain.count < 8, let next = chain.last?.userInfo[NSUnderlyingErrorKey] as? NSError { chain.append(next) }
        if chain.contains(where: { $0.domain == VZErrorDomain && $0.code == VZError.Code.virtualMachineLimitExceeded.rawValue }) { return noPlace }
        if chain.contains(where: { $0.localizedDescription.contains("auth install options") }) {
            return ViyError(.vmFailed, "macOS was not installed: Apple's installer could not reach Apple's server that signs every installation.", hint: "Check the network of this Mac, also a VPN or a filter.")
        }
        let words = chain.map { "\($0.localizedDescription) (\($0.domain) \($0.code))" }
        return ViyError(.vmFailed, "macOS was not installed: \(words.joined(separator: " Because: "))")
    }

    /// Lives on the queue of the machine.
    private final class Job: @unchecked Sendable { var vm: VZVirtualMachine?, installer: VZMacOSInstaller?, observer: NSKeyValueObservation? }
}

/// Tells progress only when it shows: each percent once.
final class Watch: @unchecked Sendable {
    private let lock = NSLock(), tellIt: @Sendable (Double) -> Void
    private var last = -1
    init(_ tell: @escaping @Sendable (Double) -> Void) { tellIt = tell }
    func tell(_ part: Double) {
        let now = Int(part * 100)
        if lock.withLock({ () -> Bool in defer { last = now }; return now != last }) { tellIt(part) }
    }
}
