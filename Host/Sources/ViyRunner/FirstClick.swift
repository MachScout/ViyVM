import Foundation
import ViyProtocol

/// What lies between a login and the moment when somebody could begin.
enum FirstClick {
    /// After a login macOS 27 ignores the keyboard, and at times shows no menu bar, until something is clicked.
    static func needed(_ os: String?) -> Bool { (os?.split(separator: ".").first.flatMap { Int($0) } ?? 0) >= 27 }

    /// `covered`: the login is still going on. `wait`: something is missing that has to come.
    enum Step: Equatable { case covered, wait, click(x: Double, y: Double), done }

    /// The login goes on for some seconds under a window of loginwindow with a progress bar, which takes the clicks: 12 s on macOS 14, 11 s on 15,
    /// 7 s on 26, and 13 s on 27.4 after the update to it. There was none on 13.6.
    static func covered(_ windows: [WindowInfo], width: Double, height: Double) -> Bool {
        windows.contains { $0.app.bundleID == "com.apple.loginwindow" && $0.frame.width >= width && $0.frame.height >= height }
    }

    /// What to do for this list of windows. Never clicks when there is anything a click could disturb.
    static func step(_ list: WindowList, needed: Bool, menuBar: Bool, clicked: Bool, width: Double, height: Double) -> Step {
        if covered(list.windows, width: width, height: height) { return .covered }
        guard needed else { return .done }
        if list.windows.contains(where: { $0.layer == 0 }) { return .done }
        guard list.activeApp?.bundleID == "com.apple.finder", list.windows.contains(where: { $0.app.bundleID == "com.apple.dock" }) else { return .wait }
        if clicked, menuBar { return .done }
        // Widgets lie on the desktop; the Dock's own window covers all of the screen.
        let things = list.windows.map(\.frame).filter { $0.width < width || $0.height < height }
        for (x, y) in [(0.5, 0.6), (0.5, 0.4), (0.4, 0.7), (0.6, 0.7), (0.65, 0.5), (0.35, 0.5)] {
            let p = (x: (width * x).rounded(), y: (height * y).rounded())
            if !things.contains(where: { p.x >= $0.x && p.y >= $0.y && p.x < $0.x + $0.width && p.y < $0.y + $0.height }) { return .click(x: p.x, y: p.y) }
        }
        return .done
    }
}
