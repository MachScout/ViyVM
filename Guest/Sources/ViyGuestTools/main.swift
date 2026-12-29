import AppKit
import ViyGuestCore
import ViyProtocol

// Runs in the user's session: window list, events and elements. It must be a real application with a running
// event loop, or the window server sends it nothing.
signal(SIGPIPE, SIG_IGN)

// A second copy, for example opened from Finder, would push the first one off the link.
let lockFile = open(NSTemporaryDirectory() + "com.machscout.viyvm.guest-tools.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
guard lockFile >= 0, flock(lockFile, LOCK_EX | LOCK_NB) == 0 else { log("already running"); exit(0) }

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

// Read once: the session keeps the direction it had at login.
let naturalScrolling = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true

Element.setTimeout()

let ask = SessionAsk()
let link = HostLink(
    hello: {
        let os = ProcessInfo.processInfo.systemVersion
        var capabilities: [Capability] = [.windows, .events, .pasteboard, .drawing, .keyboard, .dialed]
        if AXIsProcessTrusted() { capabilities += [.accessibility, .identifiers] }
        return Hello(role: .session, version: guestToolsVersion, os: os.version, build: os.build, user: NSUserName(), naturalScrolling: naturalScrolling, capabilities: capabilities)
    },
    handlers: [
        "elements.get": { try JSONValue(encoding: Elements.get($0.decode())) },
        "element.act": { try JSONValue(encoding: Elements.act($0.decode())) },
        "focus.get": { try JSONValue(encoding: Focus.get($0.decode())) },
        "pasteboard.put": { try Pasteboard.put($0) },
        "pasteboard.restore": { try Pasteboard.restore($0) },
        "windows.list": { try JSONValue(encoding: Windows.list($0.decode())) },
        // Needs no permission, and tells the host whether what it sends arrives.
        "pointer.get": { _ in
            guard let p = CGEvent(source: nil)?.location else { throw ViyError(.internalError, "macOS does not tell where the pointer is.") }
            return try JSONValue(encoding: PointerPlace(x: p.x, y: p.y))
        },
        "keyboard.get": { p in
            let r: KeyboardRequest = try p.decode()
            // macOS lets only the main thread ask for it, and ends other ones.
            return try JSONValue(encoding: DispatchQueue.main.sync { try MainActor.assumeIsolated { try Keyboard.get(r) } })
        },
        "screen.draw": { _ in try JSONValue(encoding: Drawing.draw()) },
        // Puts ViyGuestTools on the list in System Settings and shows the system's dialog; the user turns it on.
        "accessibility.request": { _ in .bool(AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)) },
    ],
    inbox: ask.inbox())

let axEvents = AXEvents { link.send($0) }
let watcher = MainActor.assumeIsolated { Watcher { e in
    if e.type == .windowOpened || e.type == .windowShown { axEvents.learn(e) }
    if e.type == .windowHidden, let w = e.window { axEvents.left(w) }
    link.send(e)
} }
axEvents.onGivenUp = { id in Task { @MainActor in watcher.givenUp(id) } }
MainActor.assumeIsolated { watcher.start() }
axEvents.start()
CrashReports.start { link.send($0) }
link.start()
app.run()
