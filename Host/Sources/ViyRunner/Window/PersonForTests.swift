#if DEBUG
import AppKit
import ScreenCaptureKit
import ViyCore
import ViyProtocol

/// Lets a check act like the person at the Mac without touching the Mac's own mouse and keyboard. Not in release builds.
@MainActor enum PersonForTests {
    private struct Act: Decodable { var what: String; var x, y: Double?; var code: Int?; var flags: UInt?; var width, height: Double?; var answer: Question.Answer? }

    static func act(_ params: JSONValue, _ host: VMHost) async throws -> JSONValue {
        let a: Act = try params.decode(), window = host.screenWindow.window
        func send(_ e: NSEvent?) { if let e { window.sendEvent(e) } }
        func mouse(_ type: NSEvent.EventType) -> NSEvent? {
            // From the top left of the content below the strip, in points of the window.
            let p = NSPoint(x: a.x ?? 0, y: window.contentLayoutRect.height - Strip.height - (a.y ?? 0))
            return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        func key(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .init(rawValue: a.flags ?? 0), timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(a.code ?? 0))
        }
        switch a.what {
        case "click":
            // The window is hidden, and a window that is not active swallows the first click. So the view under the point gets it, as in an active window.
            guard let e = mouse(.mouseMoved), let content = window.contentView, let target = content.hitTest(content.superview?.convert(e.locationInWindow, from: nil) ?? e.locationInWindow) else { throw ViyError(.badRequest, "Nothing there.") }
            target.mouseMoved(with: e)
            if let d = mouse(.leftMouseDown) { target.mouseDown(with: d) }
            try await Task.sleep(for: .milliseconds(60))
            if let u = mouse(.leftMouseUp) { target.mouseUp(with: u) }
        case "key": send(key(.keyDown)); try await Task.sleep(for: .milliseconds(30)); send(key(.keyUp))
        case "key_down": send(key(.keyDown))
        case "take": host.takeControl()
        case "release": host.releaseControl("by the person")
        // On the screen, but behind everything, so that it can be photographed without disturbing anybody.
        case "behind": window.orderBack(nil)
        case "gone": window.orderOut(nil)
        case "refuse": try? host.agentActs(); host.screenWindow.update()
        case "hint": host.screenWindow.showHint()
        case "quit": NSApp.terminate(nil)
        case "answer": guard let x = a.answer, host.screenWindow.questions.press(x) else { throw ViyError(.badRequest, "No such button now.") }
        case "close": window.performClose(nil)
        case "size": window.setContentSize(NSSize(width: a.width ?? 800, height: (a.height ?? 500) + Strip.height)); window.contentView?.layoutSubtreeIfNeeded()
        default: throw ViyError(.badRequest, "Unknown: \(a.what)")
        }
        return .object(["held": .bool(host.control.held), "shown": .bool(host.screenWindow.shown), "question": host.screenWindow.questions.isShown ? .string(host.screenWindow.questions.question?.title ?? "") : .null])
    }

    /// The whole window, toolbar and strip included.
    static func picture(_ host: VMHost) async throws -> Data {
        let window = host.screenWindow.window, number = CGWindowID(window.windowNumber), size = window.frame.size, scale = window.backingScaleFactor
        do {
            let image = try await withTimeout(seconds: 5) {
                guard let w = try await SCShareableContent.currentProcess.windows.first(where: { $0.windowID == number }) else { throw ViyError(.captureFailed, "no window") }
                let c = SCStreamConfiguration(); c.width = Int(size.width * scale); c.height = Int(size.height * scale); c.showsCursor = false
                return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: c)
            }
            return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) ?? Data()
        } catch { return try await drawn(host) }
    }

    /// While the Mac is locked nothing can be captured. Then the window draws itself, and the guest's screen is put where the window shows it.
    private static func drawn(_ host: VMHost) async throws -> Data {
        guard let content = host.screenWindow.window.contentView, let all = content.superview, let view = content.subviews.first(where: { $0 is GuestView }),
              let rep = all.bitmapImageRepForCachingDisplay(in: all.bounds), let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { throw ViyError(.captureFailed, "The window can't be drawn.") }
        all.cacheDisplay(in: all.bounds, to: rep)
        var place = all.convert(view.bounds, from: view)
        if all.isFlipped { place.origin.y = all.bounds.height - place.maxY }
        context.interpolationQuality = .high
        context.draw(try await host.pixels(), in: place)
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
}
#endif
