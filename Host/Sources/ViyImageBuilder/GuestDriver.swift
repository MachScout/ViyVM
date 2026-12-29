import AppKit
import ViyCore
import ViyProtocol

/// Works in a VM from the outside, by what its screen shows: for the time before there are guest tools, and for checks.
open class GuestDriver {
    public let home: Home, name: String
    public private(set) var client: VMClient!
    /// The `viy` that runs the VM.
    let program: URL
    /// ViyVM made the machine, so nothing but its own windows can be there. In an imported one applications may open at the login.
    public var isOurs = true

    /// The user of the VM, once somebody works with it: errors and the log don't tell its values.
    public var account: GuestAccount?
    func hidden(_ text: String) -> String { account?.hidden(in: text) ?? text }

    public init(home: Home, name: String, program: URL = Programs.viy) { self.home = home; self.name = name; self.program = program }

    open func log(_ text: String) {}

    public func start(disks: [URL] = [], firstBoot: FirstBoot? = nil, waitForGuest: Bool = false, network: Bool = false) throws {
        try home.start(name, executable: program, readOnlyDisks: disks, firstBoot: firstBoot, network: network, waitForGuest: waitForGuest)
        try connect()
        log("started")
    }

    /// To a VM that runs already.
    public func connect() throws { client = try VMClient(home: home, vm: name, clientId: "driver") }
    public func disconnect() { client = nil }

    public func stop() throws {
        do { try home.stop(name, force: false) } catch { throw failed("\(error)") }
        client = nil
        log("shut down")
    }

    /// Removes the VM whatever state it is in.
    public func remove() throws {
        client = nil
        if VMLock.isHeld(try home.bundleURL(.vms, name)) { try home.stop(name, force: true) }
        try home.deleteVM(name)
        log("deleted")
    }

    public func failed(_ why: String) -> ViyError { ViyError(.timeout, "\(hidden(why)); screen in \(keepPicture())") }

    // MARK: Screen and input

    public func input(_ actions: InputAction...) throws { try perform(actions) }
    public func perform(_ actions: [InputAction]) throws { try client.call("vm.input", ["actions": actions], timeout: 120) }

    public func screenshot(_ request: ScreenshotRequest = .init()) throws -> CGImage {
        guard let data = try client.call("vm.screenshot", request).data, let image = NSBitmapImageRep(data: data)?.cgImage else { throw ViyError(.captureFailed, "No picture came.") }
        return image
    }

    public func texts() throws -> [RecognizedText] { try texts(in: nil) }
    /// Small words are found more surely in a part of the screen than in all of it.
    public func texts(in region: Rect?, drawnOut: Bool = false) throws -> [RecognizedText] {
        try Self.patiently(tell: { log("this Mac can't read the screen now, trying again") }, late: { blind += $0 }) {
            let picture = try screenshot(.init(region: region))
            return drawnOut ? Self.drawnOut(picture) : picture
        } read: { max($0.width, $0.height) > 1280 ? try TextRecognizer.shared.readClosely($0) : try TextRecognizer.shared.read($0) }.map { t in
            var t = t
            if let region { t.frame.x += region.x; t.frame.y += region.y }
            return t
        }
    }

    /// Seconds that went into waiting for the text recognition. They don't count as the VM being slow.
    private var blind = 0.0

    /// The system's text recognition may fail for a minute or two and then work again. Each try gets a new picture.
    static func patiently<P>(_ limit: Double = 180, pause: Double = 1, tell: () -> Void, late: (Double) -> Void,
                             picture: () throws -> P, read: (P) throws -> [RecognizedText]) throws -> [RecognizedText] {
        let began = Date()
        var told = false
        defer { if told { late(Date().timeIntervalSince(began)) } }
        while true {
            let p = try picture()
            do { return try read(p) } catch {
                guard Date().timeIntervalSince(began) < limit else { throw error }
                if !told { tell(); told = true }
                Thread.sleep(forTimeInterval: pause)
            }
        }
    }

    /// The picture in gray, from black to white whatever range it had. Its few darkest and lightest points don't count: the pointer
    /// may be among them.
    static func drawnOut(_ image: CGImage) -> CGImage {
        let w = image.width, h = image.height
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = c.data else { return image }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let points = UnsafeMutableBufferPointer(start: data.bindMemory(to: UInt8.self, capacity: w * h), count: w * h), sorted = points.sorted()
        let low = Int(sorted[w * h / 50]), high = Int(sorted[w * h * 199 / 200])
        guard high > low else { return image }
        for i in points.indices { points[i] = UInt8(max(0, min(255, (Int(points[i]) - low) * 255 / (high - low)))) }
        return c.makeImage() ?? image
    }

    /// Looks until the check gives something. The last screen goes to a file when it never does.
    @discardableResult
    public func wait<T>(_ what: String, _ seconds: Double, _ check: ([RecognizedText]) throws -> T?) throws -> T {
        let end = Date().addingTimeInterval(seconds), before = blind
        var seen: [RecognizedText] = []
        repeat {
            if let now = try? texts() { seen = now; if let found = try check(now) { log("\(what): yes"); return found } }
            usleep(250_000)
        } while Date() < end.addingTimeInterval(blind - before)
        throw ViyError(.timeout, "\(what): not in \(seconds) s; screen in \(keepPicture()); text: \(hidden(seen.map(\.text).joined(separator: " | ")).prefix(600))")
    }

    public func until<T>(_ what: String, _ seconds: Double, _ check: () throws -> T?) throws -> T {
        let end = Date().addingTimeInterval(seconds)
        repeat { if let found = try check() { log("\(what): yes"); return found }; usleep(100_000) } while Date() < end
        throw failed("\(what): not in \(seconds) s")
    }

    public func keepPicture() -> String {
        // Whoever reports an error before the VM has started must not end in another one.
        guard client != nil else { return "no file, for there is no connection to the VM" }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(name)-failed.png")
        if let image = try? screenshot() { try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file) }
        return file.path
    }

    // MARK: The desktop

    public func waitDesktop(_ seconds: Double = 90) throws {
        let began = Date()
        var click = 5.0
        let menu = try wait("desktop", seconds) { t -> (x: Double, y: Double)? in
            if let f = menu(of: "Finder", in: t) { return f.center }
            guard Date().timeIntervalSince(began) > click, (try? status().activeApp?.name) == "Finder" else { return nil }
            // Now and then macOS 27 shows no menu bar until the desktop is clicked.
            click += 5; log("no menu bar yet: clicking the desktop"); try input(.click(x: 640, y: 480))
            return nil
        }
        // After login macOS 27 ignores the keyboard until something is clicked.
        try input(.click(x: menu.x, y: menu.y), .wait(ms: 500), .key("escape"), .wait(ms: 300))
    }

    /// The name of an application in the menu bar, which means that it is in front. When the screen as it is does not show it, the
    /// bar is read once more with its contrast drawn out: after a login macOS 14 may write there in white on almost white.
    public func menu(of app: String, in t: [RecognizedText]) -> RecognizedText? {
        if let f = Self.menu(of: app, in: t) { return f }
        guard let f = (try? texts(in: Rect(x: 0, y: 0, width: 640, height: 24), drawnOut: true)).flatMap({ Self.menu(of: app, in: $0) }) else { return nil }
        log("the menu bar was read with more contrast")
        return f
    }
    static func menu(of app: String, in t: [RecognizedText]) -> RecognizedText? { t.first { $0.frame.y < 24 && $0.text.contains(app) } }

    /// Opens an app from its folder in Finder, which has to be in front, and waits for its name in the menu bar.
    /// Not through Spotlight: in a fresh clone it is still indexing and offers web pages instead.
    public func open(_ app: String) throws {
        let folder = app == "Terminal" ? "cmd+shift+u" : "cmd+shift+a"
        func inFront(_ t: [RecognizedText]) -> Bool? { menu(of: app, in: t) != nil ? true : nil }
        for attempt in 1...3 {
            // It may have come up after the wait for it ended. The keys of another try would then go to it, and cmd+o there
            // opens a file.
            if attempt > 1, try inFront(texts()) == true { return }
            try input(.key(folder), .wait(ms: 1200), .type(app), .wait(ms: 500), .key("cmd+o"))
            do {
                // The first start of an application on a new machine of macOS 26 takes more than ten seconds now and then.
                try wait("\(app) in front", 30, inFront)
                return
            } catch { if attempt == 3 { throw error }; try input(.key("escape"), .key("escape")) }
        }
    }

    // MARK: Guest tools

    /// With covered windows too.
    public func status() throws -> VMStatus {
        var s: VMStatus = try client.call("vm.state", ["all": true]).result.decode()
        s.windows?.removeAll { $0.onScreen == false }
        return s
    }

    public struct Ran: Decodable { public var status: Int32; public var output, errors: String; public var timedOut: Bool }

    public func exec(_ command: String...) throws -> Ran {
        try client.call("vm.exec", .object(["command": .array(command.map(JSONValue.string))]), timeout: 60).result.decode()
    }

    /// Texts of notifications, from Accessibility where the VM allows it, else from the screen.
    private func notices() throws -> [RecognizedText] {
        guard try status().accessibility == true else { return try texts() }
        // Busy right after the start.
        let end = Date().addingTimeInterval(30)
        var list: ElementList = try client.call("vm.elements", ElementsRequest(app: "com.apple.notificationcenterui")).result.decode()
        while !list.unresponsive.isEmpty {
            guard Date() < end else { throw failed("Notification Center does not answer") }
            usleep(500_000); list = try client.call("vm.elements", ElementsRequest(app: "com.apple.notificationcenterui")).result.decode()
        }
        return list.all.flatMap { e in [e.name, e.value?.string].compactMap { $0 }.compactMap { t in e.frame.map { RecognizedText(text: t, frame: $0) } } }
    }

    /// The system tells about new background items a few seconds later, and the alert stays until someone closes it.
    public func closeBackgroundAlert() throws {
        var end = Date().addingTimeInterval(8), clicks = 0
        while Date() < end {
            if let a = try notices().first(where: { $0.text.contains("Background Items Added") || $0.text.contains("App Background Activity") }) {
                // The first click may do nothing: on macOS 14 the alert was read while it was still sliding in.
                guard clicks < 5 else { break }
                try input(.move(x: a.center.x, y: a.center.y + 20), .wait(ms: 1200), .click(x: a.frame.x - 57, y: a.frame.y - 8), .wait(ms: 1500))
                clicks += 1; end = max(end, Date().addingTimeInterval(3))
            }
            usleep(500_000)
        }
        let left = try notices().filter { $0.text.contains("Background Items") || $0.text.contains("Background Activity") }
        guard left.isEmpty else { throw failed("the background items alert is still there after \(clicks) clicks") }
        if clicks > 0 { log("closed the alert about background items, clicks: \(clicks)") }
    }

    /// An image starts with an empty desktop.
    public func noWindows(after seconds: UInt32 = 0) throws {
        guard isOurs else { return }
        // Applications of the last session open a few seconds after the desktop.
        sleep(seconds)
        let left = try status().windows?.filter { $0.layer == 0 } ?? []
        guard left.isEmpty else { throw failed("windows left: \(left.map { "\($0.app.name) \($0.frame)" })") }
        log("no windows")
    }
}

extension GuestDriver: RecipeScreen {
    public var size: (width: Double, height: Double) {
        let d = (try? home.open(.vms, name))?.config.display ?? (width: 1280, height: 800)
        return (Double(d.width), Double(d.height))
    }

    /// Checkboxes that are on are filled with a color; those that are off are white or gray.
    public func checkbox(leftOf text: RecognizedText) throws -> (on: Bool, x: Double, y: Double)? {
        let r = Self.boxArea(of: text)
        if let columns = Self.filled(try screenshot(.init(region: r))) { return (true, r.x + Double(columns.lowerBound + columns.upperBound) / 2, r.y + 9) }
        return (false, text.frame.x - 14, text.center.y)
    }

    /// With the start of the text: its frame begins at the box when the check mark was read as a letter, as in `V Share Mac Analytics`.
    static func boxArea(of text: RecognizedText) -> Rect { Rect(x: max(0, text.frame.x - 40).rounded(), y: (text.center.y - 9).rounded(), width: 60, height: 18) }

    /// From where to where a filled box goes.
    static func filled(_ image: CGImage) -> ClosedRange<Int>? {
        let rep = NSBitmapImageRep(cgImage: image)
        var columns: [Int] = []
        for x in 0..<rep.pixelsWide {
            let colored = (0..<rep.pixelsHigh).count { y in
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return max(c.redComponent, c.greenComponent, c.blueComponent) - min(c.redComponent, c.greenComponent, c.blueComponent) > 0.35
            }
            if colored >= 6 { columns.append(x) }
        }
        return columns.count >= 8 ? columns[0]...columns.last! : nil
    }
}
