import AppKit

extension NSWindowController {
    /// The controller's window. The app's window controllers make theirs in `init` and never lose
    /// it, so a controller without one is a bug.
    public var requiredWindow: NSWindow {
        guard let window else { preconditionFailure("the \(type(of: self)) has no window") }
        return window
    }
}
