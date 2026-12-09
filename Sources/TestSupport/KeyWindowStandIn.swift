import AppKit
import ObjectiveC
import Testing

/// Makes a test's window the app's key window as AppKit's routing sees it, for the tests that
/// send Tab, Shift-Tab or Esc through a window. A test process started from a shell can't become
/// active on macOS 27.2, so it has no key window, and `NSWindow.keyDown` sends those keys' actions
/// with `NSApp.sendAction(_:to:nil,from:)`, which reaches only the key window: with none, the key
/// beeps and moves nothing. While a window stands in, `NSApp.keyWindow` returns it, so the key
/// takes the path through that window's responder chain it takes in the app. Nothing else about
/// the window changes: `isKeyWindow` stays false
/// (docs/decisions/0151-key-routing-without-an-active-app.md).
@MainActor public enum KeyWindowStandIn {
    /// The window `NSApp.keyWindow` returns, if one stands in.
    public static var window: NSWindow? { standIn.value }

    /// Makes `window` the app's key window until `end()`. Call `end()` in a `defer`.
    public static func begin(_ window: NSWindow) {
        installOnce
        if let left = standIn.value {
            // The location is spelled out because the default one is a macro, which a plain
            // `swift build` can't expand without the testing plugin.
            Issue.record(
                "\(left) still stands in as the key window: end() it in a defer.",
                sourceLocation: SourceLocation(
                    fileID: #fileID, filePath: #filePath, line: #line, column: #column))
        }
        standIn.value = window
    }

    /// Gives `NSApp.keyWindow` back to AppKit.
    public static func end() {
        standIn.value = nil
    }

    private static let installOnce: Void = {
        let selector = #selector(getter: NSApplication.keyWindow)
        guard let method = class_getInstanceMethod(NSApplication.self, selector) else {
            preconditionFailure("NSApplication has no keyWindow getter")
        }
        typealias Getter = @convention(c) (NSApplication, Selector) -> NSWindow?
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let replacement: @convention(block) (NSApplication) -> NSWindow? = { app in
            standIn.value ?? original(app, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }()
}

/// Set and read on the main thread only: by the tests, and by AppKit's calls to `keyWindow`.
private nonisolated(unsafe) let standIn = WeakWindow()

private final class WeakWindow {
    weak var value: NSWindow?
}
