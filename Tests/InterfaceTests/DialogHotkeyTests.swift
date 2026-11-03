import ApplicationServices
import Browser
import CoreGraphics
import Foundation
import TestSupport
import Testing
import os

@testable import Interface

/// The keys of a US layout these tests type: each character's key code, and whether Shift types it.
private let usKeys: [Character: (code: CGKeyCode, shifted: Bool)] = [
    "k": (40, false), "p": (35, false), "g": (5, false), ".": (47, false), ">": (47, true),
]

private func usLayout(_ character: Character, shifted: Bool) -> CGKeyCode? {
    usKeys[character].flatMap { $0.shifted == shifted ? $0.code : nil }
}

private let cmdK = KeyCodeChord(keyCode: 40, modifiers: .maskCommand)
private let shiftCmdP = KeyCodeChord(keyCode: 35, modifiers: [.maskCommand, .maskShift])

@Test func characterChordsTakeTheirKeyCodeFromTheLayout() {
    #expect(KeyChord("k", modifiers: .command).keyCodeChord(layout: usLayout) == cmdK)
    #expect(
        KeyChord("p", modifiers: [.command, .shift]).keyCodeChord(layout: usLayout) == shiftCmdP)
    #expect(
        KeyChord("k", modifiers: [.control, .option]).keyCodeChord(layout: usLayout)
            == KeyCodeChord(keyCode: 40, modifiers: [.maskControl, .maskAlternate]))
}

@Test func aShiftedCharacterTakesTheKeyThatTypesItWithShift() {
    #expect(
        KeyChord(">", modifiers: [.command, .shift]).keyCodeChord(layout: usLayout)
            == KeyCodeChord(keyCode: 47, modifiers: [.maskCommand, .maskShift]))
    #expect(KeyChord(">", modifiers: .command).keyCodeChord(layout: usLayout) == nil)
}

@Test func namedKeysHaveTheSameKeyCodeOnEveryLayout() {
    #expect(
        KeyChord(.up, modifiers: .command).keyCodeChord(layout: nil)
            == KeyCodeChord(keyCode: 126, modifiers: .maskCommand))
    #expect(KeyChord(.return).keyCodeChord(layout: nil)?.keyCode == 36)
    #expect(KeyChord(.function(5)).keyCodeChord(layout: nil)?.keyCode == 96)
}

@Test func anASCIICapableLayoutIsUsedForCommandShortcuts() {
    var askedForASCIICapable = false

    let layout = KeyChord.commandLayout(current: "French", currentIsASCIICapable: true) {
        askedForASCIICapable = true
        return "ABC"
    }

    #expect(layout == "French")
    #expect(!askedForASCIICapable)
}

@Test func underANonLatinLayoutOnlyTheASCIICapableOneIsUsed() {
    #expect(
        KeyChord.commandLayout(current: "Russian", currentIsASCIICapable: false) { "ABC" }
            == "ABC")
    #expect(
        KeyChord.commandLayout(current: "Russian", currentIsASCIICapable: false) { String?.none }
            == nil)
}

@Test func aChordNoKeyTypesHasNoKeyCode() {
    #expect(KeyChord("ß", modifiers: .command).keyCodeChord(layout: usLayout) == nil)
    #expect(KeyChord(.function(21)).keyCodeChord(layout: usLayout) == nil)
}

@Test func aKeyEventsChordLeavesOutCapsLockFnAndTheNumericPad() throws {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 40, keyDown: true))
    event.flags = [.maskCommand, .maskAlphaShift, .maskSecondaryFn, .maskNumericPad]

    #expect(KeyCodeChord(event: event) == cmdK)
}

@Test func aPlainKeyIsPressedDownThenUp() {
    let press = KeyCodeChord(keyCode: 36, modifiers: []).press

    #expect(
        press == [
            KeyCodeChord.Stroke(keyCode: 36, isDown: true, flags: []),
            KeyCodeChord.Stroke(keyCode: 36, isDown: false, flags: []),
        ])
}

private func decide(
    _ key: KeyCodeChord, isRepeat: Bool = false, frontPID: pid_t? = 42, ownPID: pid_t = 7,
    isDialog: Bool = true
) -> (pid: pid_t?, asked: [pid_t]) {
    // A front app read is noted as -1, a dialog check as the pid it asks about.
    var asked: [pid_t] = []
    let pid = DialogHotkeyDecision.dialogPID(
        for: key, isRepeat: isRepeat, chords: [cmdK, shiftCmdP], ownPID: ownPID,
        frontPID: {
            asked.append(-1)
            return frontPID
        },
        isDialogFocused: {
            asked.append($0)
            return isDialog
        })
    return (pid, asked)
}

@Test func aChordOverAnotherAppsDialogGoesToThePalette() {
    #expect(decide(cmdK) == (42, [-1, 42]))
    #expect(decide(shiftCmdP).pid == 42)
}

@Test func aChordOverAWindowThatIsntADialogPasses() {
    #expect(decide(cmdK, isDialog: false).pid == nil)
}

@Test func otherKeysPassWithoutAskingAnything() {
    let cmdShiftK = KeyCodeChord(keyCode: 40, modifiers: [.maskCommand, .maskShift])
    let plainK = KeyCodeChord(keyCode: 40, modifiers: [])

    #expect(decide(cmdShiftK) == (nil, []))
    #expect(decide(plainK) == (nil, []))
}

@Test func aRepeatedChordPassesWithoutAskingAnything() {
    #expect(decide(cmdK, isRepeat: true) == (nil, []))
}

@Test func searchersOwnWindowsKeepTheirChords() {
    #expect(decide(cmdK, frontPID: 7, ownPID: 7) == (nil, [-1]))
}

@Test func noFrontAppPasses() {
    #expect(decide(cmdK, frontPID: nil) == (nil, [-1]))
}

@Test func refusedAccessIsReportedWhenItStartsAndWhenItEnds() {
    let refused = AccessibilityError(code: .apiDisabled)
    let timedOut = AccessibilityError(code: .cannotComplete)
    var refusal = AccessibilityRefusal()

    #expect(refusal.note(nil) == nil)
    #expect(refusal.note(timedOut) == nil)
    #expect(refusal.note(refused) == .refused)
    #expect(refusal.note(refused) == nil)
    #expect(refusal.note(nil) == .granted)
    #expect(refusal.note(nil) == nil)
}

@Test func aReadPastItsDeadlineFailsWithoutAskingTheApp() {
    let reads = AccessibilityReads(deadline: AccessibilityReads.now() - 1)

    #expect(throws: AccessibilityError(code: .cannotComplete)) {
        try reads.value(AXUIElementCreateSystemWide(), kAXRoleAttribute)
    }
}

@Test func aTapStoppedBeforeItsLoopRunsNeverRunsIt() {
    var slices = 0

    EventTapDialogHotkey.Tap.runUntilStopped(
        isStopped: { true },
        slice: {
            slices += 1
            return true
        })

    #expect(slices == 0)
}

@Test func aTapRunsItsLoopUntilStopped() {
    var slices = 0

    EventTapDialogHotkey.Tap.runUntilStopped(
        isStopped: { slices == 3 },
        slice: {
            slices += 1
            return true
        })

    #expect(slices == 3)
}

@Test func aRunLoopWithNothingLeftToRunEnds() {
    var slices = 0

    EventTapDialogHotkey.Tap.runUntilStopped(
        isStopped: { false },
        slice: {
            slices += 1
            return false
        })

    #expect(slices == 1)
}

/// A driver for taps that never decide a key: these tests only start and stop them.
private struct UnusedDriver: DialogDriver {
    func frontAppPID(by deadline: Double) throws(AccessibilityError) -> pid_t? { nil }
    func isDialogFocused(pid: pid_t, by deadline: Double) throws(AccessibilityError) -> Bool {
        false
    }
    @MainActor func go(to path: String, isFolder: Bool, home: String, pid: pid_t)
        async
        throws(DialogGoFailed)
    {}
}

private func machPort() throws -> CFMachPort {
    let port = CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)
    return try #require(port)
}

private func unusedTap() -> EventTapDialogHotkey.Tap {
    EventTapDialogHotkey.Tap(chords: [], driver: UnusedDriver(), ownPID: 0) { _ in }
}

/// A stop between the thread's start and its first line, as a setting turned on and off at
/// once makes, invalidates the port before the thread makes its source from it.
@Test func aTapStoppedBeforeItsThreadRunsEndsTheThread() throws {
    let tap = unusedTap()

    tap.run(port: try machPort()) { body in
        tap.stop()
        body()
    }

    #expect(!tap.isListening)
}

@Test func aTapStoppedBeforeItRunsNeverListens() throws {
    let tap = unusedTap()
    tap.stop()

    tap.run(port: try machPort()) { body in body() }

    #expect(!tap.isListening)
}

@Test func aPortInvalidatedBeforeItsThreadRunsEndsTheThread() throws {
    let tap = unusedTap()
    let port = try machPort()
    CFMachPortInvalidate(port)

    tap.run(port: port) { body in body() }

    #expect(!tap.isListening)
}

@Test func aStopAfterTheLoopRunsEndsTheThread() async throws {
    let tap = unusedTap()
    let ended = OSAllocatedUnfairLock(initialState: false)

    tap.run(port: try machPort()) { body in
        Thread {
            body()
            ended.withLock { $0 = true }
        }.start()
    }
    #expect(await poll { tap.isListening })
    tap.stop()

    #expect(await poll { ended.withLock { $0 } })
}
