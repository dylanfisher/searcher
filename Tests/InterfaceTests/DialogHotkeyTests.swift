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
    #expect(KeyChord("k", modifiers: .command).keyCodeChord(keyCode: usLayout) == cmdK)
    #expect(
        KeyChord("p", modifiers: [.command, .shift]).keyCodeChord(keyCode: usLayout) == shiftCmdP)
    #expect(
        KeyChord("k", modifiers: [.control, .option]).keyCodeChord(keyCode: usLayout)
            == KeyCodeChord(keyCode: 40, modifiers: [.maskControl, .maskAlternate]))
}

@Test func aShiftedCharacterTakesTheKeyThatTypesItWithShift() {
    #expect(
        KeyChord(">", modifiers: [.command, .shift]).keyCodeChord(keyCode: usLayout)
            == KeyCodeChord(keyCode: 47, modifiers: [.maskCommand, .maskShift]))
    #expect(KeyChord(">", modifiers: .command).keyCodeChord(keyCode: usLayout) == nil)
}

@Test func namedKeysHaveTheSameKeyCodeOnEveryLayout() {
    let noLayout: (Character, Bool) -> CGKeyCode? = { _, _ in nil }

    #expect(
        KeyChord(.up, modifiers: .command).keyCodeChord(keyCode: noLayout)
            == KeyCodeChord(keyCode: 126, modifiers: .maskCommand))
    #expect(KeyChord(.return).keyCodeChord(keyCode: noLayout)?.keyCode == 36)
    #expect(KeyChord(.function(5)).keyCodeChord(keyCode: noLayout)?.keyCode == 96)
}

@Test func aChordNoKeyTypesHasNoKeyCode() {
    #expect(KeyChord("ß", modifiers: .command).keyCodeChord(keyCode: usLayout) == nil)
    #expect(KeyChord(.function(21)).keyCodeChord(keyCode: usLayout) == nil)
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
    var asked: [pid_t] = []
    let pid = DialogHotkeyDecision.dialogPID(
        for: key, isRepeat: isRepeat, chords: [cmdK, shiftCmdP], frontPID: frontPID,
        ownPID: ownPID
    ) {
        asked.append($0)
        return isDialog
    }
    return (pid, asked)
}

@Test func aChordOverAnotherAppsDialogGoesToThePalette() {
    #expect(decide(cmdK).pid == 42)
    #expect(decide(shiftCmdP).pid == 42)
}

@Test func aChordOverAWindowThatIsntADialogPasses() {
    #expect(decide(cmdK, isDialog: false).pid == nil)
}

@Test func otherKeysPassWithoutAskingTheApp() {
    let cmdShiftK = KeyCodeChord(keyCode: 40, modifiers: [.maskCommand, .maskShift])
    let plainK = KeyCodeChord(keyCode: 40, modifiers: [])

    #expect(decide(cmdShiftK) == (nil, []))
    #expect(decide(plainK) == (nil, []))
}

@Test func aRepeatedChordPasses() {
    #expect(decide(cmdK, isRepeat: true) == (nil, []))
}

@Test func searchersOwnWindowsKeepTheirChords() {
    #expect(decide(cmdK, frontPID: 7, ownPID: 7) == (nil, []))
}

@Test func noFrontAppPasses() {
    #expect(decide(cmdK, frontPID: nil) == (nil, []))
}
