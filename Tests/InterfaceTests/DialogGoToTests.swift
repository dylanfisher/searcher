import ApplicationServices
import Browser
import CoreGraphics
import Testing

@testable import Interface

/// A dialog that answers as the system's Open panel does: ⌘⇧G gives the path field the focus, and
/// Return with a path typed moves the Where pop-up to its folder. Time moves only when the steps
/// pause.
private final class ScriptedDialog: DialogUI {
    var time = 0.0
    var modifiersHeldUntil = 0.0
    var frontmost = true
    var dialogFocused = true
    var pathFieldFocused = false
    var opensGoToFolder = true
    /// What the Where pop-up shows after Return with a path typed; nil leaves it as it is.
    var showsOnReturn: ((String) -> String)? = { "\u{2068}\(Location(path: $0).name)\u{2069}" }
    var shown: String? = "Desktop"
    /// Every read fails with this while set.
    var failure: AccessibilityError?
    /// After this many posts, another app comes to the front.
    var leavesFrontAfter: Int?
    /// After this many posts, reading the front app fails.
    var frontReadFailsAfter: Int?
    private(set) var posted: [KeyCodeChord.Stroke] = []
    private(set) var firstPostTime: Double?
    private var typed: String?
    private let goToFolder = KeyCodeChord(keyCode: 5, modifiers: [.maskCommand, .maskShift])

    func now() -> Double { time }
    func pause() { time += 0.02 }
    var modifiersHeld: Bool { time < modifiersHeldUntil }
    func isFrontmost() throws(AccessibilityError) -> Bool {
        if let failure { throw failure }
        if let frontReadFailsAfter, posted.count >= frontReadFailsAfter {
            throw AccessibilityError(code: .cannotComplete)
        }
        return frontmost
    }

    func isDialogFocused() throws(AccessibilityError) -> Bool {
        if let failure { throw failure }
        return dialogFocused
    }

    func isPathFieldFocused() throws(AccessibilityError) -> Bool {
        if let failure { throw failure }
        return pathFieldFocused
    }

    func setPathField(_ path: String) throws(AccessibilityError) -> Bool {
        if let failure { throw failure }
        guard pathFieldFocused else { return false }
        typed = path
        return true
    }

    func folderShown() throws(AccessibilityError) -> String? {
        if let failure { throw failure }
        return shown
    }

    func post(_ stroke: KeyCodeChord.Stroke) -> Bool {
        firstPostTime = firstPostTime ?? time
        posted.append(stroke)
        if stroke.keyCode == goToFolder.keyCode, !stroke.isDown, opensGoToFolder {
            pathFieldFocused = true
        }
        if stroke.keyCode == 36, !stroke.isDown, let showsOnReturn, let typed {
            shown = showsOnReturn(typed)
            pathFieldFocused = false
        }
        if let leavesFrontAfter, posted.count >= leavesFrontAfter { frontmost = false }
        return true
    }
}

private let goToFolder = KeyCodeChord(keyCode: 5, modifiers: [.maskCommand, .maskShift])
private let returnKey = KeyCodeChord(keyCode: 36, modifiers: [])

private func go(
    _ dialog: ScriptedDialog, to path: String = "/Users/dylan/Projects", isFolder: Bool = true,
    goToFolder: KeyCodeChord? = goToFolder
) throws(DialogGoFailed) {
    try DialogGoTo(ui: dialog, goToFolder: goToFolder, returnKey: returnKey)
        .run(path: path, isFolder: isFolder)
}

private func stroke(_ keyCode: CGKeyCode, down: Bool, _ flags: CGEventFlags = [])
    -> KeyCodeChord.Stroke
{
    KeyCodeChord.Stroke(keyCode: keyCode, isDown: down, flags: flags)
}

@Test func goingToAFolderTypesGoToFolderThePathAndReturn() throws {
    let dialog = ScriptedDialog()

    try go(dialog)

    let both: CGEventFlags = [.maskCommand, .maskShift]
    #expect(
        dialog.posted == [
            stroke(55, down: true, .maskCommand), stroke(56, down: true, both),
            stroke(5, down: true, both), stroke(5, down: false, both),
            stroke(56, down: false, .maskCommand), stroke(55, down: false),
            stroke(36, down: true), stroke(36, down: false),
        ])
    #expect(dialog.shown == "\u{2068}Projects\u{2069}")
}

@Test func anOpenGoToFolderSheetIsTypedInWithoutGoToFolder() throws {
    let dialog = ScriptedDialog()
    dialog.pathFieldFocused = true

    try go(dialog)

    #expect(dialog.posted == [stroke(36, down: true), stroke(36, down: false)])
}

@Test func noKeyIsPostedUntilTheModifiersComeUp() throws {
    let dialog = ScriptedDialog()
    dialog.modifiersHeldUntil = 0.5

    try go(dialog)

    #expect(try #require(dialog.firstPostTime) >= 0.5)
}

@Test func modifiersHeldForASecondStopTheGoBeforeAnyKey() {
    let dialog = ScriptedDialog()
    dialog.modifiersHeldUntil = 5

    #expect(throws: DialogGoFailed(step: .waitForKeysUp, reason: .timedOut)) { try go(dialog) }
    #expect(dialog.posted.isEmpty)
}

@Test func aDialogThatIsntFocusedStopsTheGoBeforeAnyKey() {
    let dialog = ScriptedDialog()
    dialog.dialogFocused = false

    #expect(throws: DialogGoFailed(step: .waitForDialog, reason: .timedOut)) { try go(dialog) }
    #expect(dialog.posted.isEmpty)
    #expect(dialog.time >= DialogGoTo<ScriptedDialog>.dialogWait)
}

@Test func anAppThatLeavesTheFrontStopsThePressAndLetsGoOfItsModifiers() {
    let dialog = ScriptedDialog()
    dialog.leavesFrontAfter = 2

    #expect(throws: DialogGoFailed(step: .openGoTo, reason: .notFrontmost)) { try go(dialog) }
    #expect(
        dialog.posted == [
            stroke(55, down: true, .maskCommand),
            stroke(56, down: true, [.maskCommand, .maskShift]),
            stroke(56, down: false), stroke(55, down: false),
        ])
}

@Test func aFrontAppThatCantBeReadStopsThePressWithItsError() {
    let dialog = ScriptedDialog()
    dialog.frontReadFailsAfter = 1

    #expect(throws: DialogGoFailed(step: .openGoTo, reason: .accessibility(.cannotComplete))) {
        try go(dialog)
    }
    #expect(dialog.posted == [stroke(55, down: true, .maskCommand), stroke(55, down: false)])
}

@Test func aGoToFolderSheetThatNeverOpensTimesOut() {
    let dialog = ScriptedDialog()
    dialog.opensGoToFolder = false

    #expect(throws: DialogGoFailed(step: .openGoTo, reason: .timedOut)) { try go(dialog) }
    #expect(!dialog.posted.contains { $0.keyCode == 36 })
}

@Test func aLayoutWithoutGoToFolderStopsAtOpeningIt() {
    let dialog = ScriptedDialog()

    #expect(throws: DialogGoFailed(step: .openGoTo, reason: .noKey)) {
        try go(dialog, goToFolder: nil)
    }
    #expect(dialog.posted.isEmpty)
}

@Test func aDialogThatDoesntMoveFailsToConfirm() {
    let dialog = ScriptedDialog()
    dialog.showsOnReturn = nil

    #expect(throws: DialogGoFailed(step: .confirm, reason: .timedOut)) { try go(dialog) }
}

@Test func aFailedReadAtTheDeadlineIsTheReason() {
    let dialog = ScriptedDialog()
    dialog.failure = AccessibilityError(code: .cannotComplete)

    #expect(throws: DialogGoFailed(step: .waitForDialog, reason: .accessibility(.cannotComplete))) {
        try go(dialog)
    }
}

@Test func aFileIsConfirmedByItsFoldersName() throws {
    let dialog = ScriptedDialog()
    dialog.showsOnReturn = { _ in "Projects" }

    try go(dialog, to: "/Users/dylan/Projects/notes.txt", isFolder: false)
}

@Test func aFolderIsConfirmedByItsOwnName() {
    #expect(DialogGoTo<ScriptedDialog>.folderName(path: "/Users/dylan", isFolder: true) == "dylan")
}

@Test func theWherePopUpsIsolatesAreLeftOutOfItsName() {
    #expect(
        DialogGoTo<ScriptedDialog>.withoutIsolates("\u{2068}TextEdit\u{2069} — iCloud")
            == "TextEdit — iCloud")
}

@Test func aFailureNamesItsStep() {
    let failure = DialogGoFailed(step: .openGoTo, reason: .notFrontmost)

    #expect(failure.description.contains("opening Go to Folder"))
}
