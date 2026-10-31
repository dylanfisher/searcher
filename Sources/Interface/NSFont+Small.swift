import AppKit

extension NSFont {
    /// The system font at the small size, for the app's secondary text: the path bar, the status
    /// bar and pane notes, detail lines, and an alert row's information.
    @MainActor static let smallSystem = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
}
