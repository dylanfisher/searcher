import Base
import Browser
import CoreGraphics
import Foundation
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
        /// Read and written only by the callback, on the tap's thread.
        private var refusal = AccessibilityRefusal()
        /// How long the run loop runs before it looks at `isStopped` again, so a `stop` whose
        /// `CFRunLoopStop` came before the loop ran still ends it.
        static let runSlice: CFTimeInterval = 0.5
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

        /// Whether the tap's run loop has its source and is running or about to run.
        var isListening: Bool {
            state.withLockUnchecked { $0.runLoop != nil }
        }

        /// Runs the tap's run loop on a thread of its own, which keeps `self` until the loop
        /// ends. Tests pass a `start` that runs the body where they choose.
        func run(
            port: CFMachPort, start: (@escaping @Sendable () -> Void) -> Void = Tap.startThread
        ) {
            self.port = port
            start { [self] in listen() }
        }

        static func startThread(_ body: @escaping @Sendable () -> Void) {
            let thread = Thread(block: body)
            thread.name = "DialogHotkey"
            // Every key the user types waits for this thread.
            thread.qualityOfService = .userInteractive
            thread.start()
        }

        /// Adds the port's source to this thread's run loop and runs it until `stop`. The source
        /// is made under the lock `stop` takes to mark the tap stopped, before it invalidates the
        /// port, so the port is valid while the source is made, or the tap is already stopped and
        /// nothing runs. A port invalidated some other way gives no source, and nothing runs.
        private func listen() {
            let listening = state.withLockUnchecked { state -> Bool in
                guard !state.isStopped else { return false }
                guard let port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
                    Logger(category: .keys).error(
                        "The dialog hotkey's event tap had no run loop source, so it doesn't run")
                    return false
                }
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
                state.runLoop = CFRunLoopGetCurrent()
                return true
            }
            guard listening else { return }
            Self.runUntilStopped(
                isStopped: { isStopped },
                slice: { CFRunLoopRunInMode(.defaultMode, Self.runSlice, false) != .finished })
        }

        /// Runs `slice` until `isStopped`, which is looked at before each slice, or until a slice
        /// returns false: a run loop whose source is gone has nothing left to run.
        static func runUntilStopped(isStopped: () -> Bool, slice: () -> Bool) {
            while !isStopped(), slice() {}
        }

        /// Marks the tap stopped, under the lock `listen` makes the source under, then turns the
        /// tap off and wakes the run loop. A loop that hasn't started yet sees the mark before
        /// its first slice.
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
                let deadline = AccessibilityReads.now() + DialogHotkeyDecision.checkTime
                let pid = DialogHotkeyDecision.dialogPID(
                    for: KeyCodeChord(event: event),
                    isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                    chords: chords, ownPID: ownPID,
                    frontPID: {
                        read { () throws(AccessibilityError) in
                            try driver.frontAppPID(by: deadline)
                        }.flatMap { $0 }
                    },
                    isDialogFocused: { pid in
                        read { () throws(AccessibilityError) in
                            try driver.isDialogFocused(pid: pid, by: deadline)
                        } ?? false
                    })
                guard let pid else { return event }
                Task { @MainActor [handler] in handler(pid) }
                return nil
            default:
                return event
            }
        }

        /// `call`'s answer, or nil when it fails: the chord then goes on to the app. Refused
        /// Accessibility access is logged as an error when it starts and as a notice when it
        /// ends; other failures, such as an app that doesn't answer in time, at debug level.
        private func read<Value>(_ call: () throws(AccessibilityError) -> Value) -> Value? {
            let log = Logger(category: .keys)
            var failure: AccessibilityError?
            var value: Value?
            do {
                value = try call()
            } catch {
                failure = error
                log.debug(
                    "A chord went on to the front app: Accessibility error \(error.code.rawValue)")
            }
            switch refusal.note(failure) {
            case .refused:
                log.error("Accessibility access is off, so the dialog hotkey passes every chord")
            case .granted:
                log.notice("Accessibility access is back, so the dialog hotkey works again")
            case nil:
                break
            }
            return value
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
