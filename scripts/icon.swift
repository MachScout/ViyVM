// Draws Host/Install/AppIcon.icns: swift scripts/icon.swift. Viy is the one whose eyelids others have to lift.
import AppKit
let set = URL(filePath: NSTemporaryDirectory()).appending(path: "ViyVM-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
func draw(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(size) / 1024); t.concat()
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.16, green: 0.20, blue: 0.27, alpha: 1), ending: NSColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 1))!.draw(in: body, angle: -90)
    let eye = NSBezierPath()
    eye.move(to: NSPoint(x: 210, y: 520))
    eye.curve(to: NSPoint(x: 814, y: 520), controlPoint1: NSPoint(x: 350, y: 760), controlPoint2: NSPoint(x: 674, y: 760))
    eye.curve(to: NSPoint(x: 210, y: 520), controlPoint1: NSPoint(x: 674, y: 280), controlPoint2: NSPoint(x: 350, y: 280))
    NSColor(red: 0.96, green: 0.93, blue: 0.86, alpha: 1).setFill(); eye.fill()
    NSGraphicsContext.saveGraphicsState(); eye.addClip()
    NSColor(red: 0.93, green: 0.52, blue: 0.13, alpha: 1).setFill(); NSBezierPath(ovalIn: NSRect(x: 397, y: 390, width: 230, height: 230)).fill()
    NSColor.black.setFill(); NSBezierPath(ovalIn: NSRect(x: 457, y: 450, width: 110, height: 110)).fill()
    // The heavy eyelid.
    NSColor(red: 0.33, green: 0.38, blue: 0.47, alpha: 1).setFill(); NSBezierPath(rect: NSRect(x: 200, y: 560, width: 624, height: 200)).fill()
    NSGraphicsContext.restoreGraphicsState(); NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] { try draw(s).write(to: set.appending(path: "icon_\(s)x\(s).png")); try draw(s * 2).write(to: set.appending(path: "icon_\(s)x\(s)@2x.png")) }
let p = Process(); p.executableURL = URL(filePath: "/usr/bin/iconutil"); p.arguments = ["-c", "icns", set.path, "-o", "Host/Install/AppIcon.icns"]
try p.run(); p.waitUntilExit(); try? FileManager.default.removeItem(at: set); exit(p.terminationStatus)
