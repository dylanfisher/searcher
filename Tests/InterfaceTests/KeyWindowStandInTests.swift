import AppKit
import TestSupport
import Testing

/// While a window stands in, AppKit's routing takes it for the key window, and after `end()` it
/// has its own key window again (docs/decisions/0151-key-routing-without-an-active-app.md).
@MainActor @Test func aWindowStandsInAsTheKeyWindowUntilItEnds() {
    let before = NSApplication.shared.keyWindow
    let window = testWindow(size: NSSize(width: 100, height: 100))

    KeyWindowStandIn.begin(window)
    #expect(NSApp.keyWindow === window)
    #expect(!window.isKeyWindow)
    KeyWindowStandIn.end()

    #expect(NSApp.keyWindow === before)
}

/// The canary in `Sources/TestSupport/KeyRoutingCanary.swift` finds nothing wrong where Tab
/// moves the keys through a window standing in as the key window.
@MainActor @Test func tabMovesTheKeysThroughAWindowStandingInAsTheKeyWindow() {
    _ = NSApplication.shared

    #expect(KeyRoutingCanary.problem() == nil)
}
