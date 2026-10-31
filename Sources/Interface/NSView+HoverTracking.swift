import AppKit

extension NSView {
    /// Has the view hear `mouseEntered` and `mouseExited` while the app is active, over whatever
    /// part of it shows, which AppKit follows as the view resizes or scrolls.
    func trackHover() {
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self))
    }
}
