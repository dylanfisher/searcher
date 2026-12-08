# 0151. Tests send keys and presses the way AppKit routes them in an app that isn't active

- **Date:** 2026-12-08
- **Status:** accepted
- **Amends:** [0091](0091-test-windows-on-second-display.md) (what a test window may be: it
  can stand in as the key window), [0064](0064-serial-interface-tests.md) (one more reason the
  interface tests run one at a time)

## Context

TS.1. 17 interface tests failed on every run on this Mac, on `finder-parity`, on `main` and on
October commits whose gate was green under macOS 27.0.1. The Mac has run macOS 27.2 since
2026-10-31. They fell into five groups, each with its own cause.

### Probes (macOS 27.2, build 26B123, Xcode 27.2 27B52, M1 Max, 2026-12-08)

Small AppKit programs built with `swiftc` and started from an agent's shell, as the gate is,
and test bodies run with `./scripts/test --filter`. The test runner,
`swiftpm-testing-helper`, is linked against SDK 27.2 (`vtool -show-build`).

**The process can't become active.** With the activation policy left `.prohibited`, or set to
`.regular` or `.accessory` (each `setActivationPolicy` returned true), none of
`NSApp.activate()`, `activate(ignoringOtherApps: true)` and
`NSRunningApplication.current.activate(options: .activateAllWindows)` (which returned false)
made `NSApp.isActive` true. `makeKeyAndOrderFront`, `makeKey` and `orderFrontRegardless` then
`makeKey` left `isKeyWindow` false and `NSApp.keyWindow` nil. The tests never activated the
app or made a window key before (0091), and passed on 27.0.1, so that wasn't needed then.

The frontmost app was Finder, or after an activation attempt `UserNotificationCenter`. Three
windows at the modal panel level (layer 8) were on screen: one of `UserNotificationCenter`
(running since 2026-11-01) and two of `CoreServicesUIAgent` (running since two minutes after
the 2026-10-31 boot). Their text can't be read without screen capture. Whether they block
activation isn't known.

**Tab and Esc go to the key window only.** In a window with two tables, a Tab `keyDown` on the
first beeps and moves nothing, sent to the table, to `NSWindow.sendEvent` or to
`NSWindow.keyDown`; `selectNextKeyView` moves the keys. A trace of the overridden methods shows
the table passing the key to `NSWindow.keyDown`, which goes straight on to
`noResponder(for: keyDown:)`, the beep. The disassembly of `-[NSWindow keyDown:]` on 27.2
(`dyld_info -disassemble` on AppKit) calls `_NSPostProcessKeyboardUIKey`, which looks Tab up in
a table of keyboard actions and sends the action through `NSApp` with no target. A target-less
action reaches the key window's responder chain, and there is none. With an `NSApplication`
subclass whose `keyWindow` returns the window, the same Tab moves the keys through
`selectNextKeyView` and `selectKeyView(following:)`. Overriding `NSWindow.isKeyWindow` or
`NSApplication.isActive` alone changes nothing.

**A control takes a press only through the window.** On a fresh `NSButton` and a fresh
selectable `NSTextField` in a window that is ordered in but not key:

| Route | Button's action | Held highlight | Field's editor |
|---|---|---|---|
| `mouseDown(with:)` called on the control, up queued | not run, up left in queue | no | none |
| `window.sendEvent` down, then up | run | yes | yes |
| `NSApp.sendEvent` down, then up | run | yes | yes |
| posted, taken with `nextEvent`, `NSApp.sendEvent`, then the up likewise | run | yes | yes |

`-[NSControl(_NSTracking) mouseDown:]` on 27.2 checks the control's gesture recognizer and a
linked-on-or-after version, and when both hold sends `mouseDown` on up the responder chain
rather than tracking it. The press is then the gesture recognizer's, which gets the down and
the up only as the window sends them, and doesn't take the up from the queue. A press left
half done, a down with no up sent, leaves the control ignoring the next press. In a window
never ordered in no route reaches the control. An `NSTextView` still tracks a direct
`mouseDown` and takes the up.

**The other three groups aren't routing.**

- *Sidebar glyph color.* A bare source list draws a selected row's template symbol, with the
  row not emphasized, in the label color: black in Aqua, white in Dark Aqua, as the app's
  sidebar does. With `isKeyWindow`, `isActive` and `NSApp.keyWindow` faked it is the same. 0107
  and 0138 measured the accent there on 27.0.
- *Sidebar glass.* In a bare `NSSplitViewController` with a sidebar item, a unified toolbar
  and a full-size content view, the sidebar's `NSGlassEffectView` fills its slot (0, 0, 200,
  500 in a 700 × 500 window), corner radius 0, and runs under the title bar with the toolbar
  hidden, as in the app's window. An image of the probe's own window
  (`CGWindowListCreateImage`) shows the sidebar as a grey band from edge to edge, no inset card,
  in a window that isn't active. 0136 measured a card inset 8 points on 27.0.
- *Server share icon.* `CoreTypes.bundle` on 27.2 has no `GenericSharepoint.icns`, and
  `Bundle.image(forResource: "GenericSharepoint")` finds nothing, so `TypeIconCache.shareIcon`
  keeps the volume icon it shows until the read lands (0114).

## Decision

- **`KeyWindowStandIn` in `TestSupport`.** `begin(window)` makes `NSApp.keyWindow` return the
  window until `end()`, by replacing the getter's implementation once; with no window standing
  in, the getter is AppKit's. A test that sends Tab, Shift-Tab or Esc on to AppKit through a
  window stands that window in, so the key takes the path it takes in the app: the view's
  `keyDown`, the window's, the keyboard action through the key window's responder chain, the
  product's key view loop. Nothing else changes: the app isn't active and `isKeyWindow` stays
  false, so nothing draws as key. Five tests use it.
- **Controls are pressed through the queue.** `sendThroughTheQueue` sends the mouse up the way
  the event loop sends it, when the press left it in the queue, and runs `whileDown` between the
  down and the up. The eject button, path bar segment and selectable preview field tests press
  with it, through `BrowserWindow.sendEvent` as a click is sent. `performRealPress` keeps the
  route for views that track a press themselves, such as tables, and loses its `selectsText`,
  `pressesButton` and `whileDown` options.
- **A canary names the condition.** `KeyRoutingCanary`, installed when the test bundle loads as
  `WindowGuard` is, runs once in the first pass of the main run loop that has an application:
  Tab on a table in a bare window standing in as the key window must move the keys. If it
  doesn't, the run fails with one issue naming whether Tab works without the stand-in, whether
  the app is active and its activation policy, the macOS version and build, and the SDK the
  runner was linked against. Presses aren't in it: a press needs a window ordered in, which a
  run-loop observer shouldn't show.
- **The glyph color, glass frame and share icon tests stay failing.** Each now measures a
  change in macOS 27.2, and passing them means changing what they expect or the product, which
  this step doesn't do. They are TS.1's open items.

## Alternatives considered

- **Activate the app or make the window key** — rejected: every public route above failed from
  an agent's shell.
- **Override `isKeyWindow` on the test windows** — rejected: the routing reads `NSApp.keyWindow`,
  and the windows are the product's `BrowserWindow`.
- **Call `selectNextKeyView` in the tests** — rejected: it skips the views' own `keyDown`, such
  as the sidebar's, which is part of what the tests check.
- **Make the control track a direct `mouseDown` again** — rejected: it means replacing AppKit's
  `NSControl` code under test, and the route through the window is the one a click takes.
- **Post the events with `CGEvent`** — rejected: it needs the event-posting permission, which
  tests don't ask for.
- **Fail the canary whenever the app isn't active** — rejected: that is every run on this Mac
  now, and the tests pass without it.

## Consequences

- 14 of the 17 pass from an agent's shell; the eject, path bar and preview field tests also go
  through `BrowserWindow.sendEvent`, which they skipped before.
- `KeyWindowStandIn` is one setting for the whole process, so it needs the interface tests run
  one at a time (0064). A test that forgets `end()` makes the next `begin` record an issue; a
  closed and released window stops standing in by itself.
- If macOS changes the routing again, the canary's message comes before the tests' beeps.
- **Dylan, at the Mac's own screen:** read and dismiss the three dialogs, then run
  `./scripts/test --filter theSidebarsGlassRunsToTheTopAroundTheWindowButtons` and
  `glyphsTakeTheLabelColorAtRestAndTheSelectedRowsColor` from Terminal.app; and compare
  Finder's sidebar in an active window, a selected row's icon while the file list has the keys
  and the sidebar's inset, with what 0136 and 0138 describe. If Finder matches the probes, the
  two tests' expectations follow 27.2; if not, the inactive window is the cause. The share icon
  needs a new source; Finder's share rows on 27.2 show which.
