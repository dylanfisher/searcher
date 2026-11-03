import ApplicationServices
import Browser
import CoreGraphics
import Testing

@testable import Interface

/// A dialog that answers as the system's Open panel does: ⌘⇧G gives the path field the focus, a
/// typed character lands in the field, and Return moves the Where pop-up to the field's folder.
/// Selecting a sidebar row moves the Where pop-up to the row's name. Time moves only when the
/// steps pause.
private final class ScriptedDialog: DialogUI {
    var time = 0.0
    var modifiersHeldUntil = 0.0
    var frontmost = true
    var dialogFocused = true
    var pathFieldFocused = false
    var opensGoToFolder = true
    /// What the Where pop-up shows after Return with a path in the field; nil leaves it as it is.
    var showsOnReturn: ((String) -> String)? = { "\u{2068}\(Location(path: $0).name)\u{2069}" }
    var shown: String? = "Desktop"
    /// The names of the sidebar's rows.
    var sidebarRows: [String] = []
    /// Whether selecting a sidebar row moves the Where pop-up.
    var sidebarMoves = true
    private(set) var selectedRow: String?
    /// Every read fails with this while set.
    var failure: AccessibilityError?
    /// After this many posts, another app comes to the front.
    var leavesFrontAfter: Int?
    /// After this many posts, and until `frontUnknownUntil`, a read of the front app fails with
    /// `frontReadFailure`, or names no app when that is nil.
    var frontUnknownAfter: Int?
    var frontUnknownUntil = Double.infinity
    var frontReadFailure: AccessibilityError? = AccessibilityError(code: .cannotComplete)
    /// A read of the front app fails with `frontReadFailure` while Return is down, as when the
    /// app is busy going to the folder.
    var frontUnknownWhileReturnIsDown = false
    private var returnIsDown = false
    /// The post with this index can't be made, once.
    var postFailsAt: Int?
    /// A typed character shows in the field this long after its key goes down.
    var typingLag = 0.0
    /// Text the field adds after a typed character, as an inline completion would.
    var completion = ""
    private(set) var posted: [KeyCodeChord.Stroke] = []
    /// How many keys were posted at each read of the front app.
    private(set) var frontReads: [Int] = []
    /// Each text the path field was set to.
    private(set) var fills: [String] = []
    private(set) var firstPostTime: Double?
    private(set) var returnTime: Double?
    private var field = ""
    private var typing: (text: String, at: Double)?
    private let goToFolder = KeyCodeChord(keyCode: 5, modifiers: [.maskCommand, .maskShift])

    func now() -> Double { time }
    func pause() { time += 0.02 }
    var modifiersHeld: Bool { time < modifiersHeldUntil }
    func isFrontmost() throws(AccessibilityError) -> Bool? {
        frontReads.append(posted.count)
        if let failure { throw failure }
        if frontUnknownWhileReturnIsDown, returnIsDown, let frontReadFailure {
            throw frontReadFailure
        }
        if let frontUnknownAfter, posted.count >= frontUnknownAfter, time < frontUnknownUntil {
            if let frontReadFailure { throw frontReadFailure }
            return nil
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
        fills.append(path)
        field = path
        return true
    }

    func pathFieldValue() throws(AccessibilityError) -> String? {
        if let failure { throw failure }
        guard pathFieldFocused else { return nil }
        if let typing, time >= typing.at {
            field += typing.text + completion
            self.typing = nil
        }
        return field
    }

    func folderShown() throws(AccessibilityError) -> String? {
        if let failure { throw failure }
        return shown
    }

    func selectSidebarRow(named name: String) throws(AccessibilityError) -> Bool {
        if let failure { throw failure }
        guard sidebarRows.count(where: { $0 == name }) == 1 else { return false }
        selectedRow = name
        if sidebarMoves { shown = name }
        return true
    }

    func post(_ stroke: KeyCodeChord.Stroke) -> Bool {
        if posted.count == postFailsAt {
            postFailsAt = nil
            return false
        }
        firstPostTime = firstPostTime ?? time
        posted.append(stroke)
        if stroke.keyCode == goToFolder.keyCode, stroke.text == nil, !stroke.isDown,
            opensGoToFolder
        {
            pathFieldFocused = true
        }
        if let text = stroke.text, stroke.isDown, pathFieldFocused {
            typing = (text, time + typingLag)
        }
        if stroke.keyCode == 36, stroke.text == nil { returnIsDown = stroke.isDown }
        if stroke.keyCode == 36, !stroke.isDown, pathFieldFocused {
            returnTime = time
            if let showsOnReturn { shown = showsOnReturn(field) }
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
        .run(path: path, isFolder: isFolder, home: "/Users/dylan")
}

private func stroke(_ keyCode: CGKeyCode, down: Bool, _ flags: CGEventFlags = [])
    -> KeyCodeChord.Stroke
{
    KeyCodeChord.Stroke(keyCode: keyCode, isDown: down, flags: flags)
}

private let goToFolderStrokes = [
    stroke(55, down: true, .maskCommand), stroke(56, down: true, [.maskCommand, .maskShift]),
    stroke(5, down: true, [.maskCommand, .maskShift]),
    stroke(5, down: false, [.maskCommand, .maskShift]), stroke(56, down: false, .maskCommand),
    stroke(55, down: false),
]
private let typedS = KeyCodeChord.Stroke.typing("s")
private let returnStrokes = [stroke(36, down: true), stroke(36, down: false)]

@Test func goingToAFolderTypesGoToFolderThePathAndReturn() throws {
    let dialog = ScriptedDialog()

    try go(dialog)

    #expect(dialog.posted == goToFolderStrokes + typedS + returnStrokes)
    #expect(dialog.shown == "\u{2068}Projects\u{2069}")
}

@Test func thePathIsSetButItsLastCharacterWhichIsTyped() throws {
    let dialog = ScriptedDialog()
    dialog.typingLag = 0.1

    try go(dialog)

    #expect(dialog.fills == ["/Users/dylan/Project"])
    #expect(dialog.shown == "\u{2068}Projects\u{2069}")
    // Return waits for the typed character to show in the field.
    #expect(try #require(dialog.returnTime) >= 0.1)
}

@Test func theRootIsTypedWhole() {
    let dialog = ScriptedDialog()
    dialog.showsOnReturn = { _ in "Macintosh HD" }

    // The Where pop-up names / by its volume (0142's Consequences), so it doesn't confirm.
    #expect(throws: DialogGoFailed(step: .confirm, reason: .timedOut)) { try go(dialog, to: "/") }
    #expect(dialog.fills == [""])
    #expect(dialog.posted == goToFolderStrokes + KeyCodeChord.Stroke.typing("/") + returnStrokes)
}

@Test func aFieldThatShowsAnotherPathStopsTheGoBeforeReturn() {
    let dialog = ScriptedDialog()
    dialog.completion = "/"

    #expect(throws: DialogGoFailed(step: .setPath, reason: .pathFieldDiffers)) { try go(dialog) }
    #expect(!dialog.posted.contains { $0.keyCode == 36 })
}

@Test func aTypedCharacterThatNeverShowsTimesOutBeforeReturn() {
    let dialog = ScriptedDialog()
    dialog.typingLag = 5

    #expect(throws: DialogGoFailed(step: .setPath, reason: .timedOut)) { try go(dialog) }
    #expect(!dialog.posted.contains { $0.keyCode == 36 })
    #expect(dialog.time < 1)
}

@Test func anOpenGoToFolderSheetIsTypedInWithoutGoToFolder() throws {
    let dialog = ScriptedDialog()
    dialog.pathFieldFocused = true

    try go(dialog)

    #expect(dialog.posted == typedS + returnStrokes)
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

@Test func theFrontAppIsReadBeforeEachPressNeverBetweenAKeysDownAndUp() throws {
    let dialog = ScriptedDialog()

    try go(dialog)

    // Once while waiting for the dialog, then before ⌘⇧G, the typed character and Return.
    #expect(dialog.frontReads == [0, 0, 6, 8])
}

@Test func anAppThatLeavesTheFrontStopsTheGoBeforeItsNextKey() {
    let dialog = ScriptedDialog()
    dialog.leavesFrontAfter = 6

    #expect(throws: DialogGoFailed(step: .setPath, reason: .notFrontmost)) { try go(dialog) }
    #expect(dialog.posted == goToFolderStrokes)
}

@Test func aFrontAppReadThatTimesOutDuringReturnDoesntStopIt() throws {
    let dialog = ScriptedDialog()
    dialog.frontUnknownWhileReturnIsDown = true

    try go(dialog)

    #expect(dialog.posted == goToFolderStrokes + typedS + returnStrokes)
    #expect(dialog.shown == "\u{2068}Projects\u{2069}")
}

@Test func aFrontAppReadThatTimesOutIsReadAgainUntilItAnswers() throws {
    let dialog = ScriptedDialog()
    dialog.frontUnknownAfter = 8
    dialog.frontUnknownUntil = 0.3

    try go(dialog)

    #expect(dialog.posted == goToFolderStrokes + typedS + returnStrokes)
    #expect(try #require(dialog.returnTime) >= 0.3)
}

@Test func aFrontAppReadNamingNoAppIsReadAgainUntilItAnswers() throws {
    let dialog = ScriptedDialog()
    dialog.frontUnknownAfter = 8
    dialog.frontUnknownUntil = 0.3
    dialog.frontReadFailure = nil

    try go(dialog)

    #expect(dialog.posted == goToFolderStrokes + typedS + returnStrokes)
    #expect(try #require(dialog.returnTime) >= 0.3)
}

@Test func aFrontAppThatCantBeReadForASecondStopsTheGoBeforeItsNextKey() {
    let dialog = ScriptedDialog()
    dialog.frontUnknownAfter = 6

    #expect(throws: DialogGoFailed(step: .setPath, reason: .accessibility(.cannotComplete))) {
        try go(dialog)
    }
    #expect(dialog.posted == goToFolderStrokes)
    #expect(dialog.time >= DialogGoTo<ScriptedDialog>.dialogWait)
}

@Test func aFrontAppReadThatIsRefusedStopsTheGoAtOnce() {
    let dialog = ScriptedDialog()
    dialog.frontUnknownAfter = 6
    dialog.frontReadFailure = AccessibilityError(code: .apiDisabled)

    #expect(throws: DialogGoFailed(step: .setPath, reason: .accessibility(.apiDisabled))) {
        try go(dialog)
    }
    #expect(dialog.posted == goToFolderStrokes)
}

@Test func aKeyThatCantBeMadeLetsGoOfTheKeysItPutDown() {
    let dialog = ScriptedDialog()
    dialog.postFailsAt = 2

    #expect(throws: DialogGoFailed(step: .openGoTo, reason: .keyNotPosted)) { try go(dialog) }
    #expect(
        dialog.posted == [
            stroke(55, down: true, .maskCommand),
            stroke(56, down: true, [.maskCommand, .maskShift]),
            stroke(56, down: false), stroke(55, down: false),
        ])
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

@Test func aFolderInTheSidebarIsChosenThereWithoutAKey() throws {
    let dialog = ScriptedDialog()
    dialog.sidebarRows = ["Desktop", "Projects", "Downloads"]

    try go(dialog)

    #expect(dialog.selectedRow == "Projects")
    #expect(dialog.posted.isEmpty)
    #expect(dialog.shown == "Projects")
}

@Test func theHomeFolderAVolumeAndAFolderAtTheRootAreChosenInTheSidebar() {
    let sidebarName = DialogGoTo<ScriptedDialog>.sidebarName
    #expect(sidebarName("/Users/dylan", true, "/Users/dylan") == "dylan")
    #expect(sidebarName("/Volumes/Backup", true, "/Users/dylan") == "Backup")
    #expect(sidebarName("/Applications", true, "/Users/dylan") == "Applications")
}

@Test func aDeeperFolderNamedAsASidebarRowGoesThroughGoToFolder() throws {
    let dialog = ScriptedDialog()
    dialog.sidebarRows = ["Projects"]

    try go(dialog, to: "/Users/dylan/Code/Projects")

    #expect(dialog.selectedRow == nil)
    #expect(dialog.posted == goToFolderStrokes + typedS + returnStrokes)
}

@Test func aFileAndTheRootGoThroughGoToFolder() {
    let sidebarName = DialogGoTo<ScriptedDialog>.sidebarName
    #expect(sidebarName("/Users/dylan/Projects", false, "/Users/dylan") == nil)
    #expect(sidebarName("/", true, "/Users/dylan") == nil)
}

@Test func aFolderWithoutOneSidebarRowOfItsNameGoesThroughGoToFolder() throws {
    for rows in [[], ["Projects", "Projects"]] {
        let dialog = ScriptedDialog()
        dialog.sidebarRows = rows

        try go(dialog)

        #expect(dialog.selectedRow == nil)
        #expect(dialog.posted == goToFolderStrokes + typedS + returnStrokes)
    }
}

@Test func aSidebarRowThatDoesntMoveTheDialogFailsToConfirm() {
    let dialog = ScriptedDialog()
    dialog.sidebarRows = ["Projects"]
    dialog.sidebarMoves = false

    #expect(throws: DialogGoFailed(step: .confirm, reason: .timedOut)) { try go(dialog) }
    #expect(dialog.posted.isEmpty)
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
