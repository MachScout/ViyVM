import Foundation

extension Rect {
    public var area: Double { max(0, width) * max(0, height) }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public func intersection(_ o: Rect) -> Rect? {
        let l = max(x, o.x), t = max(y, o.y), r = min(maxX, o.maxX), b = min(maxY, o.maxY)
        return r > l && b > t ? Rect(x: l, y: t, width: r - l, height: b - t) : nil
    }

    /// What is left of it, in up to four pieces.
    public func minus(_ o: Rect) -> [Rect] {
        guard let i = intersection(o) else { return [self] }
        return [Rect(x: x, y: y, width: width, height: i.y - y), Rect(x: x, y: i.maxY, width: width, height: maxY - i.maxY),
                Rect(x: x, y: i.y, width: i.x - x, height: i.height), Rect(x: i.maxX, y: i.y, width: maxX - i.maxX, height: i.height)].filter { $0.area > 0 }
    }
}

extension WindowInfo {
    /// The clock, Spotlight and the like. They change all the time and are no content.
    public var isMenuBarItem: Bool { (24...25).contains(layer) && frame.y <= 1 && frame.height <= 50 }
    /// Lies above the ordinary windows: a menu, a panel, a dialog of the system.
    public var isFloating: Bool { layer > 0 && overlay != true && !isMenuBarItem && app.bundleID != "com.apple.dock" }
    /// Something of it can be seen. Guest tools that don't tell count as yes.
    public var isVisible: Bool { onScreen != false && share != 0 }
}

/// Finds out which parts of the windows can be seen.
public enum ScreenMap {
    /// Fills in `visible`, `share` and `overlay` of windows that are on the screen, given front to back.
    /// `clear` are windows that show what is behind them.
    public static func fill(_ windows: [WindowInfo], on display: Rect, clear: Set<String> = []) -> [WindowInfo] {
        var above: [Rect] = []
        return windows.map { w in
            var w = w
            let whole = w.frame.x <= display.x && w.frame.y <= display.y && w.frame.maxX >= display.maxX && w.frame.maxY >= display.maxY
            // The Dock and Notification Center have clear windows over all of the screen. The one of the login hides everything.
            let overlay = whole && w.layer != 0 && w.app.bundleID != "com.apple.loginwindow"
            if overlay { w.overlay = true }
            var parts = w.frame.intersection(display).map { [$0] } ?? []
            for a in above where !parts.isEmpty { parts = parts.flatMap { $0.minus(a) } }
            if let first = parts.first {
                w.visible = parts.dropFirst().reduce(first) { a, b in
                    let x = min(a.x, b.x), y = min(a.y, b.y)
                    return Rect(x: x, y: y, width: max(a.maxX, b.maxX) - x, height: max(a.maxY, b.maxY) - y)
                }
            }
            w.share = w.frame.area > 0 ? (parts.reduce(0) { $0 + $1.area } / w.frame.area * 1000).rounded(.up) / 1000 : 0
            if !overlay, !clear.contains(w.id) { above.append(w.frame) }
            return w
        }
    }
}
