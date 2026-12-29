import Foundation
import Synchronization
import ViyProtocol

/// Talks to a registry of images: https://github.com/opencontainers/distribution-spec
public final class RegistryClient: NSObject, URLSessionTaskDelegate, Sendable {
    public let host: String
    private let secure: Bool, login: Credential?, pause: Double
    /// The header that was accepted last, by what it was asked for.
    private let accepted: Mutex<[String: String]>
    private let configuration: URLSessionConfiguration
    private let session: Mutex<URLSession?> = Mutex(nil)

    /// `pause` is the wait after the first failure; it doubles with each one.
    public init(_ host: String, insecure: Bool = false, login: Credential? = nil, session: URLSessionConfiguration = .ephemeral, pause: Double = 1) throws {
        self.host = try ImageReference.check(host: host); secure = !insecure; self.login = login; self.pause = pause; accepted = Mutex([:])
        session.timeoutIntervalForRequest = 60; session.httpMaximumConnectionsPerHost = 8
        session.urlCache = nil; session.httpCookieStorage = nil; session.urlCredentialStorage = nil
        configuration = session
    }

    /// The session holds on to its delegate until it is told that it is over.
    public func close() { session.withLock { $0?.finishTasksAndInvalidate(); $0 = nil } }
    private var running: URLSession { session.withLock { s in let now = s ?? URLSession(configuration: configuration, delegate: self, delegateQueue: nil); s = now; return now } }

    // MARK: What it is asked for

    /// Whether the registry is there and takes the login.
    public func check() throws {
        // Some let everybody read, and would not look at a wrong password that they did not ask for.
        if let basic { accepted.withLock { $0[""] = basic } }
        let r = try ask("GET", "/v2/", scope: "")
        guard r.status == 200 else { throw failed(r, "answer as a registry does") }
    }

    func manifest(_ ref: ImageReference) throws -> Data {
        let r = try ask("GET", "/v2/\(ref.repository)/manifests/\(ref.version)", ["Accept": "\(ImageManifest.type), application/vnd.oci.image.index.v1+json"], scope: Self.pull(ref.repository))
        if r.status == 404 { throw ViyError(.registryFailed, "\(host) has no image \(ref).", hint: "Check the name and the tag.") }
        guard r.status == 200 else { throw failed(r, "give the image \(ref)") }
        if let wanted = ref.digest, Digested(r.body).digest != wanted { throw ViyError(.registryFailed, "\(host) sent another image than \(ref).") }
        return r.body
    }

    func put(_ manifest: Data, _ ref: ImageReference) throws {
        let r = try ask("PUT", "/v2/\(ref.repository)/manifests/\(ref.version)", ["Content-Type": ImageManifest.type], body: manifest, scope: Self.push(ref.repository))
        guard r.status == 201 else { throw failed(r, "take the image \(ref)") }
    }

    /// The blob, checked. A damaged one is asked for once more.
    func blob(_ b: ImageManifest.Blob, in repository: String) throws -> Data {
        for _ in 0..<2 {
            let r = try ask("GET", "/v2/\(repository)/blobs/\(b.digest)", scope: Self.pull(repository))
            guard r.status == 200 else { throw failed(r, "give a part of the image, \(b.digest.prefix(19))") }
            let got = Digested(r.body)
            if got.digest == b.digest, got.size == b.size { return r.body }
        }
        throw ViyError(.registryFailed, "A part of the image is damaged in \(host): \(b.digest) of \(repository).", hint: "Push the image again.")
    }

    func has(_ digest: String, in repository: String) throws -> Bool {
        let r = try ask("HEAD", "/v2/\(repository)/blobs/\(digest)", scope: Self.push(repository))
        if r.status == 404 { return false }
        guard r.status == 200 else { throw failed(r, "tell whether it has a part of the image") }
        return true
    }

    /// Takes a blob over from another repository of this registry, if the registry can do that.
    func mount(_ digest: String, from other: String, in repository: String) throws -> Bool {
        let r = try ask("POST", "/v2/\(repository)/blobs/uploads/?mount=\(digest)&from=\(other)", body: Data(), scope: Self.push(repository) + " " + Self.pull(other))
        // Refused, or an upload was begun instead: the caller sends it, and the registry forgets the upload.
        return r.status == 201
    }

    func upload(_ data: Data, _ digest: String, in repository: String) throws {
        var status = 0
        // An upload that broke off is begun anew: its address is good for one try.
        try patiently { [self] in
            let scope = Self.push(repository), begun = try askOnce("POST", address("/v2/\(repository)/blobs/uploads/"), body: Data(), scope: scope)
            guard begun.status == 202, let place = begun.location, var parts = URLComponents(url: place, resolvingAgainstBaseURL: true) else { throw failed(begun, "take a part of the image") }
            parts.percentEncodedQuery = [parts.percentEncodedQuery, "digest=\(digest)"].compactMap { $0 }.joined(separator: "&")
            let r = try askOnce("PUT", parts.url!, ["Content-Type": "application/octet-stream"], body: data, scope: scope)
            status = r.status
            guard status == 201 else { throw failed(r, "take a part of the image") }
        }
    }

    private static func pull(_ r: String) -> String { "repository:\(r):pull" }
    private static func push(_ r: String) -> String { "repository:\(r):pull,push" }

    // MARK: Requests

    private struct Answer: Sendable { var status: Int; var body: Data; var challenge: String?; var location: URL?; var from: URL? }
    /// Worth another try.
    private struct Passing: Error { var error: ViyError }

    private var basic: String? {
        login.map { "Basic " + Data("\($0.fields["login"]?.reveal() ?? ""):\($0.fields["password"]?.reveal() ?? "")".utf8).base64EncodedString() }
    }
    private func address(_ path: String) -> URL { URL(string: "\(secure ? "https" : "http")://\(host)\(path)")! }

    private func patiently<T>(_ job: () throws -> T) throws -> T {
        var wait = pause
        for _ in 0..<4 {
            do { return try job() } catch is Passing { Thread.sleep(forTimeInterval: wait); wait *= 2 }
        }
        do { return try job() } catch let p as Passing { throw p.error }
    }

    private func ask(_ method: String, _ path: String, _ headers: [String: String] = [:], body: Data? = nil, scope: String) throws -> Answer {
        try patiently { try askOnce(method, address(path), headers, body: body, scope: scope) }
    }

    private func isOurs(_ url: URL?) -> Bool { url?.host()?.lowercased() == address("/").host()?.lowercased() && url?.port == address("/").port && url?.scheme == address("/").scheme }

    /// One request, and once more with the login when the registry wants it.
    private func askOnce(_ method: String, _ url: URL, _ headers: [String: String] = [:], body: Data? = nil, scope: String) throws -> Answer {
        // The registry may send us to another server with an address that is good without a login.
        let ours = isOurs(url)
        var headers = headers
        if ours, let known = accepted.withLock({ $0[scope] ?? $0[""] }) { headers["Authorization"] = known }
        let first = try send(method, url, headers, body)
        // Nor does one that it sent us to say where to log in: it would get the login.
        guard first.status == 401, ours, isOurs(first.from) else { return first }
        guard let header = try authorization(first.challenge ?? "", scope), header != headers["Authorization"] else { throw refused(first.status) }
        headers["Authorization"] = header
        let second = try send(method, url, headers, body)
        guard second.status != 401 else { throw refused(second.status) }
        accepted.withLock { $0[scope] = header }
        return second
    }

    private func refused(_ status: Int) -> ViyError {
        ViyError(.registryFailed, login == nil ? "\(host) asks for a login." : status == 403 ? "\(host) does not allow this to the user \(login?.fields["login"]?.reveal() ?? "")." : "\(host) does not accept the login.", hint: status == 403 ? "Its owner sets the rights." : "Run: viy registry login \(host)")
    }

    private func failed(_ r: Answer, _ what: String) -> ViyError {
        if r.status == 401 || r.status == 403 { return refused(r.status) }
        struct Errors: Decodable { struct One: Decodable { var code, message: String? }; var errors: [One] }
        let why = (try? JSONDecoder().decode(Errors.self, from: r.body))?.errors.first.map { $0.message ?? $0.code ?? "" }
        return ViyError(.registryFailed, "\(host) did not \(what): HTTP \(r.status)" + (why.map { ", \($0.prefix(200))" } ?? "") + ".", hint: r.status == 413 ? "A proxy before the registry may limit the size of a request." : nil)
    }

    /// The header for a challenge. For `Bearer` the login goes to the server that gives out tokens, and never without encryption unless that was asked for.
    private func authorization(_ challenge: String, _ scope: String) throws -> String? {
        let words = challenge.split(separator: " ", maxSplits: 1).map(String.init)
        guard let kind = words.first?.lowercased(), kind == "bearer" else { return basic }
        let values = Dictionary((words.count > 1 ? words[1] : "").matches(of: /([a-z_]+)="([^"]*)"/).map { (String($0.1), String($0.2)) }) { a, _ in a }
        guard let realm = values["realm"], var parts = URLComponents(string: realm), parts.scheme == "https" || !secure && parts.scheme == "http" else { throw ViyError(.registryFailed, "\(host) names no safe place to log in.") }
        parts.queryItems = (parts.queryItems ?? []) + [values["service"].map { URLQueryItem(name: "service", value: $0) }].compactMap { $0 } + scope.split(separator: " ").map { URLQueryItem(name: "scope", value: String($0)) }
        struct Token: Decodable { var token, access_token: String? }
        let r = try send("GET", parts.url!, basic.map { ["Authorization": $0] } ?? [:], nil)
        guard r.status == 200, let t = try? JSONDecoder().decode(Token.self, from: r.body), let token = t.token ?? t.access_token else { throw refused(401) }
        return "Bearer \(token)"
    }

    private func send(_ method: String, _ url: URL, _ headers: [String: String], _ body: Data?) throws -> Answer {
        var request = URLRequest(url: url)
        request.httpMethod = method; request.httpBody = body
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let box = Reply(), done = DispatchSemaphore(value: 0)
        let finish: @Sendable (Data?, URLResponse?, (any Error)?) -> Void = { d, r, e in
            box.value.withLock { $0 = r is HTTPURLResponse && e == nil ? .success((d ?? Data(), r as! HTTPURLResponse)) : .failure(e ?? URLError(.badServerResponse)) }
            done.signal()
        }
        running.dataTask(with: request, completionHandler: finish).resume()
        done.wait()
        switch box.value.withLock({ $0! }) {
        case .success(let (data, r)):
            let a = Answer(status: r.statusCode, body: data, challenge: r.value(forHTTPHeaderField: "WWW-Authenticate"), location: r.value(forHTTPHeaderField: "Location").flatMap { URL(string: $0, relativeTo: url)?.absoluteURL }, from: r.url)
            if [408, 429].contains(a.status) || a.status >= 500 { throw Passing(error: failed(a, "answer")) }
            return a
        case .failure(let e):
            let code = (e as? URLError)?.code, untrusted: [URLError.Code?] = [.serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid]
            let error = ViyError(.registryFailed, "\(host) can't be reached: \(e.localizedDescription)", hint: untrusted.contains(code) ? "This Mac does not trust the certificate of the registry. Add the one of its authority to the System keychain." : "Check the address and the network. A registry without HTTPS needs --insecure.")
            // Waiting changes nothing about these.
            if untrusted.contains(code) || [.secureConnectionFailed, .cannotFindHost, .appTransportSecurityRequiresSecureConnection].contains(code) { throw error }
            throw Passing(error: error)
        }
    }

    private final class Reply: Sendable { let value = Mutex<Result<(Data, HTTPURLResponse), any Error>?>(nil) }

    /// The login does not go along to another server.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        var next = newRequest
        let old = task.originalRequest?.url, new = newRequest.url
        if old?.host() != new?.host() || old?.port != new?.port || old?.scheme != new?.scheme { next.setValue(nil, forHTTPHeaderField: "Authorization") }
        // From HTTPS there is no way back to a connection that everybody can read.
        completionHandler(old?.scheme == "https" && new?.scheme != "https" ? nil : next)
    }
}

/// Logins of registries, in the Keychain but apart from the accounts: those can be typed into a VM by an agent.
public enum RegistryLogins {
    public static func store() -> any CredentialStore { Credentials.store(service: "com.machscout.viyvm.registries") }

    /// `VIY_REGISTRY` with `VIY_REGISTRY_USER` and `VIY_REGISTRY_PASSWORD` for scripts, and else the Keychain.
    public static func find(_ host: String, environment: [String: String] = ProcessInfo.processInfo.environment, store: () -> any CredentialStore = { store() }) throws -> Credential? {
        if environment["VIY_REGISTRY"]?.lowercased() == host, let user = environment["VIY_REGISTRY_USER"], let password = environment["VIY_REGISTRY_PASSWORD"] { return Credential(fields: ["login": Secret(user), "password": Secret(password)]) }
        // A build that may not use the Keychain can still work with a registry that asks for no login.
        do { return try store().read(host) } catch let e as ViyError where e.code == .keychainUnavailable { return nil }
    }
}
