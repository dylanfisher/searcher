import AppKit
import MachO
import Testing

// Fails the run with one message when Tab sent through a window no longer moves the keys, which
// the key-focus tests rely on. A test process started from a shell is never active on macOS 27.2
// and has no key window, and NSWindow sends Tab on only to the key window, so those tests stand
// a window in as the key window (`KeyWindowStandIn`). If that stops working, those tests fail
// with a beep each; this names the cause first. It runs once, in the first pass of the main run
// loop that has an application, installed when the test bundle loads as WindowGuard is
// (docs/decisions/0151-key-routing-without-an-active-app.md).

public enum KeyRoutingCanary {
    /// What is wrong with Tab in a window standing in as the key window, or nil when Tab moves
    /// the keys to the next view of the loop.
    @MainActor public static func problem() -> String? {
        guard !tabMovesTheKeys(standingIn: true) else { return nil }
        let inert = tabMovesTheKeys(standingIn: false) ? "moves" : "doesn't move"
        let policies: [NSApplication.ActivationPolicy: String] = [
            .regular: "regular", .accessory: "accessory", .prohibited: "prohibited",
        ]
        let app =
            NSApp.map {
                let policy = policies[$0.activationPolicy()] ?? "\($0.activationPolicy().rawValue)"
                return "The app is \($0.isActive ? "" : "not ")active, activation policy \(policy)"
            } ?? "There is no application"
        return """
            Tab sent to a table in a window standing in as the app's key window didn't move the \
            keys to the next view, so the key-focus tests will fail. Without the stand-in, Tab \
            \(inert) the keys. \(app). \(ProcessInfo.processInfo.operatingSystemVersionString), \
            test runner linked against SDK \(runnerSDK()). See \
            docs/decisions/0151-key-routing-without-an-active-app.md.
            """
    }

    /// Whether a Tab `keyDown` on the first of two tables in a bare window moves the keys to the
    /// second.
    @MainActor private static func tabMovesTheKeys(standingIn: Bool) -> Bool {
        let window = SilentWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let tables = [0, 200].map { x in
            let table = NSTableView(frame: NSRect(x: x, y: 0, width: 180, height: 200))
            table.addTableColumn(NSTableColumn(identifier: .init("column")))
            window.contentView?.addSubview(table)
            return table
        }
        tables[0].nextKeyView = tables[1]
        guard window.makeFirstResponder(tables[0]),
            let tab = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\t",
                charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)
        else { return false }
        if standingIn { KeyWindowStandIn.begin(window) }
        tables[0].keyDown(with: tab)
        if standingIn { KeyWindowStandIn.end() }
        return window.firstResponder === tables[1]
    }

    /// The SDK the test runner's executable was linked against, as "27.2".
    private static func runnerSDK() -> String {
        guard let header = _dyld_get_image_header(0) else { return "unknown" }
        var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header.pointee.ncmds {
            let load = command.load(as: load_command.self)
            if load.cmd == UInt32(LC_BUILD_VERSION) {
                let sdk = command.load(as: build_version_command.self).sdk
                return "\(sdk >> 16).\((sdk >> 8) & 0xff)"
            }
            command = command.advanced(by: Int(load.cmdsize))
        }
        return "unknown"
    }
}

/// A window that takes a key nobody handled without playing the alert sound, so the canary's own
/// Tab doesn't add a BeepGuard failure to its message.
private final class SilentWindow: NSWindow {
    override func noResponder(for eventSelector: Selector) {}
}

private func installKeyRoutingCanary() {
    let observer = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0
    ) { observer, _ in
        let checked = MainActor.assumeIsolated { () -> Bool in
            // Test processes that never start an application have no windows to send keys to,
            // and a test that holds the stand-in is left alone until a later pass.
            guard NSApp as NSApplication? != nil, KeyWindowStandIn.window == nil else {
                return false
            }
            if let problem = KeyRoutingCanary.problem() {
                // The location is spelled out because the default one is a macro, which a plain
                // `swift build` can't expand without the testing plugin.
                Issue.record(
                    Comment(rawValue: problem),
                    sourceLocation: SourceLocation(
                        fileID: #fileID, filePath: #filePath, line: #line, column: #column))
            }
            return true
        }
        if checked { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
}

/// Installs the observer when the test bundle loads, before any test runs.
@used @section("__DATA,__mod_init_func")
private let installKeyRoutingCanaryAtLoad: @convention(c) () -> Void = installKeyRoutingCanary
