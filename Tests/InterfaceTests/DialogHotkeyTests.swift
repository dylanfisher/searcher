import ApplicationServices
import Browser
import CoreGraphics
import Testing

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
    #expect(KeyChord("k", modifiers: .command).keyCodeChord(layouts: [usLayout]) == cmdK)
    #expect(
        KeyChord("p", modifiers: [.command, .shift]).keyCodeChord(layouts: [usLayout]) == shiftCmdP)
    #expect(
        KeyChord("k", modifiers: [.control, .option]).keyCodeChord(layouts: [usLayout])
            == KeyCodeChord(keyCode: 40, modifiers: [.maskControl, .maskAlternate]))
}

@Test func aShiftedCharacterTakesTheKeyThatTypesItWithShift() {
    #expect(
        KeyChord(">", modifiers: [.command, .shift]).keyCodeChord(layouts: [usLayout])
            == KeyCodeChord(keyCode: 47, modifiers: [.maskCommand, .maskShift]))
    #expect(KeyChord(">", modifiers: .command).keyCodeChord(layouts: [usLayout]) == nil)
}

@Test func namedKeysHaveTheSameKeyCodeOnEveryLayout() {
    #expect(
        KeyChord(.up, modifiers: .command).keyCodeChord(layouts: [])
            == KeyCodeChord(keyCode: 126, modifiers: .maskCommand))
    #expect(KeyChord(.return).keyCodeChord(layouts: [])?.keyCode == 36)
    #expect(KeyChord(.function(5)).keyCodeChord(layouts: [])?.keyCode == 96)
}

@Test func aLayoutWithoutTheCharacterFallsBackToTheNextOne() {
    let russian: KeyLayout = { character, shifted in
        character == "\u{43B}" && !shifted ? 40 : nil
    }

    #expect(KeyChord("k", modifiers: .command).keyCodeChord(layouts: [russian, usLayout]) == cmdK)
}

@Test func theFirstLayoutThatTypesTheCharacterWins() {
    let other: KeyLayout = { character, shifted in character == "k" && !shifted ? 9 : nil }

    #expect(
        KeyChord("k", modifiers: .command).keyCodeChord(layouts: [other, usLayout])
            == KeyCodeChord(keyCode: 9, modifiers: .maskCommand))
}

@Test func aChordNoKeyTypesHasNoKeyCode() {
    #expect(KeyChord("ß", modifiers: .command).keyCodeChord(layouts: [usLayout]) == nil)
    #expect(KeyChord(.function(21)).keyCodeChord(layouts: [usLayout]) == nil)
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

    EventTapDialogHotkey.Tap.runUntilStopped(isStopped: { true }, slice: { slices += 1 })

    #expect(slices == 0)
}

@Test func aTapRunsItsLoopUntilStopped() {
    var slices = 0

    EventTapDialogHotkey.Tap.runUntilStopped(isStopped: { slices == 3 }, slice: { slices += 1 })

    #expect(slices == 3)
}
