import AppKit
import Base
import Browser
import CoreGraphics
import os

/// The dialog hotkey as an active event tap on every key down in the login session. The tap runs
/// on a thread of its own, with its own run loop: deciding a key asks the front app through
/// Accessibility, which waits on that app, and every key the user types anywhere waits for the
/// answer. Needs Accessibility access; without it macOS makes no tap. The tap runs until `stop`,
/// so its owner stops it before letting it go.
@MainActor
public final class EventTapDialogHotkey: DialogHotkey {
    private let driver: any DialogDriver
    private var running: Tap?

    init(driver: any DialogDriver) {
        self.driver = driver
    }

    public convenience init() {
        self.init(driver: AccessibilityDialogDriver())
    }

    func start(chords: [KeyChord], handler: @escaping @MainActor (pid_t) -> Void)
        throws(DialogHotkeyFailed)
    {
        stop()
        let tap = Tap(
            chords: chords.compactMap { $0.keyCodeChordOnCurrentLayout() }, driver: driver,
            ownPID: ProcessInfo.processInfo.processIdentifier, handler: handler)
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                callback: tapCallback, userInfo: Unmanaged.passUnretained(tap).toOpaque())
        else { throw DialogHotkeyFailed() }
        tap.run(port: port)
        running = tap
    }

    func stop() {
        running?.stop()
        running = nil
    }

    /// One tap: what its callback reads, and the thread its run loop runs on.
    final class Tap: @unchecked Sendable {
        let chords: [KeyCodeChord]
        let driver: any DialogDriver
        let ownPID: pid_t
        let handler: @MainActor (pid_t) -> Void
        /// Set once by `run`, before the thread starts, and read by the callback after.
        private(set) var port: CFMachPort?
        /// The tap thread's run loop, once it runs, and whether `stop` has been called.
        private let state = OSAllocatedUnfairLock(
            uncheckedState: (runLoop: CFRunLoop?.none, isStopped: false))

        init(
            chords: [KeyCodeChord], driver: any DialogDriver, ownPID: pid_t,
            handler: @escaping @MainActor (pid_t) -> Void
        ) {
            self.chords = chords
            self.driver = driver
            self.ownPID = ownPID
            self.handler = handler
        }

        var isStopped: Bool {
            state.withLockUnchecked { $0.isStopped }
        }

        /// Starts the thread, which keeps `self` until its run loop ends.
        func run(port: CFMachPort) {
            self.port = port
            let thread = Thread { [self] in
                let source = CFMachPortCreateRunLoopSource(nil, self.port, 0)
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
                let stopped = state.withLockUnchecked {
                    $0.runLoop = CFRunLoopGetCurrent()
                    return $0.isStopped
                }
                if !stopped { CFRunLoopRun() }
            }
            thread.name = "DialogHotkey"
            // Every key the user types waits for this thread.
            thread.qualityOfService = .userInteractive
            thread.start()
        }

        func stop() {
            let runLoop = state.withLockUnchecked {
                $0.isStopped = true
                return $0.runLoop
            }
            if let port {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
            if let runLoop { CFRunLoopStop(runLoop) }
        }

        /// The event to pass on, or nil to swallow it.
        func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
            switch type {
            case .tapDisabledByTimeout, .tapDisabledByUserInput:
                // macOS turns a tap off when its callback is slow, or for secure input; turn
                // it back on unless it was stopped.
                if let port, !isStopped { CGEvent.tapEnable(tap: port, enable: true) }
                return event
            case .keyDown:
                let pid = DialogHotkeyDecision.dialogPID(
                    for: KeyCodeChord(event: event),
                    isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                    chords: chords,
                    frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                    ownPID: ownPID, isDialogFocused: isDialogFocused)
                guard let pid else { return event }
                Task { @MainActor [handler] in handler(pid) }
                return nil
            default:
                return event
            }
        }

        private func isDialogFocused(_ pid: pid_t) -> Bool {
            do {
                return try driver.isDialogFocused(pid: pid)
            } catch {
                Logger(category: .keys).debug(
                    "A key went on to app \(pid): its focused window couldn't be read: \(error.code.rawValue)"
                )
                return false
            }
        }
    }
}

/// The tap's callback, a C function: it finds its `Tap` in `userInfo`.
private func tapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<EventTapDialogHotkey.Tap>.fromOpaque(userInfo).takeUnretainedValue()
    return tap.handle(type, event).map(Unmanaged.passUnretained)
}
