import CryptoKit
import Foundation
import ViyProtocol

/// A scheme of an Xcode project, built on this Mac into a folder of ViyVM, so that an open Xcode does not wait for it.
public struct XcodeProject: Sendable {
    /// `.xcodeproj` or `.xcworkspace`, without links in the path.
    public let url: URL
    public let scheme, configuration: String
    let folder: URL

    /// What the scheme makes.
    public struct Product: Codable, Equatable, Sendable {
        /// `My.app`, or the name of a command line tool.
        public var name: String
        /// On this Mac.
        public var path: String
        /// The program inside of it: `Contents/MacOS/My`; empty for a tool.
        public var program: String
        public var bundleID: String?
        /// The oldest macOS that it is for.
        public var oldest: String?
    }

    /// `path` is a project, a workspace, or a folder with one of them.
    public init(_ path: String, scheme: String, configuration: String = "Debug", support: URL = Home.defaultURL) throws {
        func bad(_ why: String, _ hint: String? = nil) -> ViyError { ViyError(.badRequest, why, hint: hint) }
        for (what, word) in [("scheme", scheme), ("configuration", configuration)] where word.isEmpty || word.hasPrefix("-") { throw bad("\"\(word)\" is no name of a \(what).") }
        url = try Self.find(HostPath((path as NSString).expandingTildeInPath).path)
        self.scheme = scheme; self.configuration = configuration
        folder = Self.folder(support).appending(path: "\(url.deletingPathExtension().lastPathComponent)-\(Self.mark(url.path))")
    }
    static func mark(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() }

    /// Proves right before each start of Xcode that the project is still the one that the person has allowed: there may be an hour between.
    @TaskLocal public static var still: @Sendable () throws -> Void = {}

    /// Builds and runs lie here. No tool of an agent may write into it.
    static func folder(_ support: URL) -> URL { support.appending(path: "xcode") }

    private static func find(_ path: String) throws -> URL {
        let url = URL(filePath: path), kinds = ["xcworkspace", "xcodeproj"]
        if kinds.contains(url.pathExtension) {
            guard FileManager.default.fileExists(atPath: path) else { throw ViyError(.badRequest, "There is no \(path).") }
            return url
        }
        let all = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        // As xcodebuild itself does it: a workspace goes before the project beside it.
        for kind in kinds {
            let found = (all ?? []).filter { $0.pathExtension == kind }.sorted { $0.path < $1.path }
            if found.count > 1 { throw ViyError(.badRequest, "\(path) has several projects: \(found.map(\.lastPathComponent).joined(separator: ", ")).", hint: "Name one of them.") }
            if let one = found.first { return URL(filePath: path).appending(path: one.lastPathComponent) }
        }
        throw ViyError(.badRequest, "There is no Xcode project at \(path).", hint: "Give a .xcodeproj, a .xcworkspace, or the folder with it.")
    }

    /// Every scheme of a project is built in the same folder, by any `viy` and any agent of this Mac: one at a time, until the product is copied.
    func alone<T>(_ stop: TestStop, limit: Double = 3600, waiting: () -> Void = {}, _ body: () throws -> T) throws -> T {
        try makeFolder()
        let path = folder.appending(path: "lock").path, fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ViyError(.internalError, "Can't open \(path): \(String(cString: strerror(errno))).") }
        // A process that another thread is just starting has the descriptor for a moment too, and closing alone would leave it the lock.
        defer { flock(fd, LOCK_UN); close(fd) }
        let end = ContinuousClock.now + .seconds(limit)
        var told = false
        // `flock` that waits by itself could not be stopped.
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw ViyError(.internalError, "Can't lock \(path): \(String(cString: strerror(errno))).") }
            if !told { waiting(); told = true }
            guard !stop.isStopped else { throw ViyError(.buildFailed, "The build was ended.") }
            guard .now < end else { throw ViyError(.timeout, "Another build of \(url.lastPathComponent) goes on for more than \(Int(limit / 60)) minutes.") }
            usleep(200_000)
        }
        return try body()
    }
    private func makeFolder() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }

    var log: URL { folder.appending(path: "build.log") }

    /// `ENABLE_DEBUG_DYLIB`: otherwise the code of a command line tool lies in a second file beside it. Accounts and profiles of the person are never
    /// asked for: that is `-allowProvisioningUpdates`.
    func words(_ action: String...) -> [String] {
        ["/usr/bin/xcodebuild", url.pathExtension == "xcworkspace" ? "-workspace" : "-project", url.path, "-scheme", scheme, "-configuration", configuration,
         "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", folder.appending(path: "build").path] + action + ["ENABLE_DEBUG_DYLIB=NO"]
    }

    private func run(_ words: [String], to file: URL, _ stop: TestStop, limit: Double) throws -> Int32 {
        try? FileManager.default.removeItem(at: file)
        let late = Locked(false), timer = DispatchWorkItem { late.with { $0 = true }; stop.stop() }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: timer)
        defer { timer.cancel() }
        try Self.still()
        let code = try stop.run(words, environment: ProcessInfo.processInfo.environment, log: file)
        if late.with({ $0 }) { throw ViyError(.timeout, "xcodebuild was not ready after \(Int(limit / 60)) minutes and was ended.", hint: "Its output is in \(log.path)") }
        guard let code, !stop.isStopped else { throw ViyError(.buildFailed, "The build was ended.") }
        return code
    }

    /// Which product the scheme has. It takes some seconds and builds nothing, but Xcode reads the project and loads its packages.
    public func product(_ stop: TestStop) throws -> Product {
        try makeFolder()
        let file = folder.appending(path: "settings.json")
        // Its remarks would stand between the lines of the JSON.
        let code = try run(["/bin/sh", "-c", "e=$1; shift; exec \"$@\" 2>\"$e\"", "sh", log.path] + words("-showBuildSettings", "-json"), to: file, stop, limit: 600)
        guard code == 0 else { throw failed("Xcode can't read the scheme \"\(scheme)\"") }
        return try Self.product(in: Data(contentsOf: file), scheme: scheme)
    }

    static func product(in data: Data, scheme: String) throws -> Product {
        struct Target: Decodable { var target: String, buildSettings: [String: String] }
        // Before the JSON may stand what a package tells, and after it what the shell around xcodebuild says about its own end.
        guard let start = data.range(of: Data("[\n".utf8))?.lowerBound, let end = data.range(of: Data("\n]".utf8), options: .backwards)?.upperBound, start < end,
              let all = try? JSONDecoder().decode([Target].self, from: data[start..<end]) else {
            throw ViyError(.internalError, "The settings of the scheme \"\(scheme)\" can't be read.")
        }
        let runs = all.filter { ["com.apple.product-type.application", "com.apple.product-type.tool"].contains($0.buildSettings["PRODUCT_TYPE"]) }
        let mac = runs.filter { $0.buildSettings["PLATFORM_NAME"] == "macosx" }
        guard !mac.isEmpty else {
            throw ViyError(.badRequest, runs.isEmpty ? "The scheme \"\(scheme)\" makes neither an application nor a command line tool." : "The scheme \"\(scheme)\" makes nothing for macOS.", hint: "Choose another scheme: xcodebuild -list")
        }
        // Helpers may be built with the application: the one that is called like the scheme is meant.
        guard let one = mac.count == 1 ? mac[0] : mac.first(where: { $0.target == scheme }) ?? { let a = mac.filter { $0.buildSettings["PRODUCT_TYPE"]!.hasSuffix("application") }; return a.count == 1 ? a[0] : nil }() else {
            throw ViyError(.badRequest, "The scheme \"\(scheme)\" makes several programs: \(mac.map(\.target).joined(separator: ", ")).", hint: "Choose the scheme of one of them.")
        }
        let s = one.buildSettings
        guard let place = s["TARGET_BUILD_DIR"], let name = s["FULL_PRODUCT_NAME"], !name.contains("/"), let program = s["EXECUTABLE_PATH"] else { throw ViyError(.internalError, "Xcode does not tell where the product of \"\(one.target)\" lies.") }
        return Product(name: name, path: place + "/" + name, program: program.hasPrefix(name + "/") ? String(program.dropFirst(name.count + 1)) : "",
                       bundleID: s["PRODUCT_BUNDLE_IDENTIFIER"].flatMap { $0.isEmpty ? nil : $0 }, oldest: s["MACOSX_DEPLOYMENT_TARGET"])
    }

    public func build(_ product: Product, _ stop: TestStop, limit: Double = 3600) throws {
        guard try run(words("build"), to: log, stop, limit: limit) == 0 else { throw failed("The build failed") }
        guard FileManager.default.fileExists(atPath: product.path + (product.program.isEmpty ? "" : "/" + product.program)) else { throw ViyError(.internalError, "The build has not made \(product.path).", hint: "Its output is in \(log.path)") }
    }

    private func failed(_ what: String) -> ViyError {
        let lines = Self.errors(in: String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self))
        return ViyError(.buildFailed, what + (lines.isEmpty ? "." : ":\n" + lines.joined(separator: "\n")), hint: "All of its output is in \(log.path)")
    }

    /// Each error once, with file and line as the compiler gives them.
    static func errors(in log: String) -> [String] {
        var seen: Set<String> = [], out: [String] = []
        for l in log.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where l.contains(#/(^|\s)(fatal )?error: /#) && seen.insert(l).inserted { out.append(l) }
        return out.count > 20 ? out.prefix(20) + ["… and \(out.count - 20) more"] : out
    }
}

extension ViyError.Code { public static let buildFailed = Self(rawValue: "build_failed") }
