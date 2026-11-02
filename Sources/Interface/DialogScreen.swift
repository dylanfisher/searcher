import AppKit
import CoreGraphics

/// The screen another app's dialog is on, for the dialog palette to show on
/// (docs/decisions/0142-dialog-palette.md). The window server's list of windows gives the frame
/// of the app's front window without asking the app, so the main actor never waits on it, and
/// a window's bounds need no Screen Recording access, only its title would.
@MainActor
enum DialogScreen {
    /// The screen of the front window of the app with `pid`, or, when the window server lists
    /// none, the screen with the pointer.
    static func screen(of pid: pid_t) -> NSScreen? {
        let screens = NSScreen.screens
        guard
            let index = index(
                ofWindowAt: frontWindowBounds(of: pid), on: screens.map(\.frame),
                pointer: NSEvent.mouseLocation)
        else { return nil }
        return screens[index]
    }

    /// The index in `screens`, the screens' frames with the primary one first, of the screen a
    /// window at `bounds` overlaps most, or for no bounds or a window on no screen, the screen
    /// holding `pointer`; nil when that is on none either. `bounds` is in the window server's
    /// coordinates, which run down from the top left of the primary screen; `screens` and
    /// `pointer` are in AppKit's, which run up from its bottom left.
    static func index(ofWindowAt bounds: CGRect?, on screens: [CGRect], pointer: CGPoint) -> Int? {
        guard let primary = screens.first else { return nil }
        if let bounds {
            let frame = CGRect(
                x: bounds.minX, y: primary.maxY - bounds.maxY, width: bounds.width,
                height: bounds.height)
            func overlap(_ screen: CGRect) -> CGFloat {
                let shared = screen.intersection(frame)
                return shared.isNull ? 0 : shared.width * shared.height
            }
            if let best = screens.indices.max(by: { overlap(screens[$0]) < overlap(screens[$1]) }),
                overlap(screens[best]) > 0
            {
                return best
            }
        }
        return screens.firstIndex { $0.contains(pointer) }
    }

    /// The bounds of the frontmost on-screen window of the app with `pid` below the menu bar's
    /// level: the dialog, or the document window a Save sheet hangs from.
    private static func frontWindowBounds(of pid: pid_t) -> CGRect? {
        guard
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        let menuLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid,
                let layer = window[kCGWindowLayer as String] as? Int, layer < menuLevel,
                let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                !rect.isEmpty
            else { continue }
            return rect
        }
        return nil
    }
}
