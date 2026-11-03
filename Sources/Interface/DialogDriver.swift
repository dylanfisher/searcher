import ApplicationServices
import Browser
import CoreGraphics

/// Reads and steers another app's Open or Save dialog: the system panel the app shows, which
/// Searcher reaches through Accessibility (docs/decisions/0142-dialog-palette.md). Tests use a
/// stub, so no test sends keys to another app or needs Accessibility.
protocol DialogDriver: Sendable {
    /// The pid of the app in front, nil when there is none. `deadline`, on `systemUptime`'s
    /// clock, bounds the wait for the answer; past it the call fails with `.cannotComplete`.
    func frontAppPID(by deadline: Double) throws(AccessibilityError) -> pid_t?

    /// Whether the focused window of the app with `pid` is an Open or Save dialog, or a window
    /// with one as a sheet. It waits on the other app, until `deadline` at most, so it never runs
    /// on the main thread.
    func isDialogFocused(pid: pid_t, by deadline: Double) throws(AccessibilityError) -> Bool

    /// Moves the dialog in the app with `pid` to the folder at `path`, or for a file to its folder
    /// with the file selected, as Go to Folder in the dialog does. Leaves Open or Save to the user.
    /// `home` is the home folder, whose sidebar rows the dialog can choose instead. The waits run
    /// on a thread of their own, never on the main actor.
    @MainActor func go(to path: String, isFolder: Bool, home: String, pid: pid_t)
        async
        throws(DialogGoFailed)
}

/// An Accessibility call that failed, or that the other app didn't answer in time
/// (`.cannotComplete`).
struct AccessibilityError: Error, Equatable {
    let code: AXError
}

/// Going to a path in a dialog stopped at `step`, for `reason`. Nothing is tried again.
struct DialogGoFailed: Error, Equatable, CustomStringConvertible {
    enum Step: String, Sendable {
        case waitForKeysUp = "waiting for the modifier keys to come up"
        case waitForDialog = "waiting for the dialog to be in front"
        case chooseInSidebar = "choosing the folder in the sidebar"
        case openGoTo = "opening Go to Folder"
        case setPath = "typing the path"
        case pressReturn = "pressing Return"
        case confirm = "waiting for the dialog to show the folder"
    }

    enum Reason: Equatable, Sendable {
        case timedOut
        /// Another app came to the front before a key was posted.
        case notFrontmost
        /// No key on the current layout types ⌘⇧G.
        case noKey
        /// The path field no longer had the focus.
        case noPathField
        /// The path field showed text other than the path once its last character was typed.
        case pathFieldDiffers
        case keyNotPosted
        case accessibility(AXError)
    }

    let step: Step
    let reason: Reason

    var description: String {
        let why =
            switch reason {
            case .timedOut: "timed out"
            case .notFrontmost: "the dialog's app is no longer in front"
            case .noKey: "no key on this keyboard layout types ⌘⇧G"
            case .noPathField: "the path field doesn't have the focus"
            case .pathFieldDiffers: "the path field shows another path"
            case .keyNotPosted: "the key event couldn't be made"
            case .accessibility(let code): "Accessibility error \(code.rawValue)"
            }
        return "Going to a folder in the dialog stopped \(step.rawValue): \(why)"
    }
}

/// What `DialogGoTo` reads from and does to one app's dialog. `AccessibilityDialogUI` is the real
/// one; tests pass a script.
protocol DialogUI {
    /// Seconds on a clock that only moves forward.
    func now() -> Double
    /// Waits before the next look at the dialog.
    func pause()
    var modifiersHeld: Bool { get }
    /// Whether the dialog's app is in front: false when another app is, nil when the read names no
    /// app.
    func isFrontmost() throws(AccessibilityError) -> Bool?
    func isDialogFocused() throws(AccessibilityError) -> Bool
    func isPathFieldFocused() throws(AccessibilityError) -> Bool
    /// Sets the focused path field's text, with the insertion point at its end; false when the
    /// path field doesn't have the focus.
    func setPathField(_ path: String) throws(AccessibilityError) -> Bool
    /// The focused path field's text, nil when the path field doesn't have the focus.
    func pathFieldValue() throws(AccessibilityError) -> String?
    /// Selects the row of the dialog's sidebar named `name`, which moves the dialog to its folder;
    /// false, selecting nothing, when no row or more than one has that name.
    func selectSidebarRow(named name: String) throws(AccessibilityError) -> Bool
    /// The name the dialog's Where pop-up shows, nil when there is none.
    func folderShown() throws(AccessibilityError) -> String?
    /// Posts one key event; false when it couldn't be made.
    func post(_ stroke: KeyCodeChord.Stroke) -> Bool
}

/// The steps of going to a path in a dialog, in order. Each wait is bounded; a step that fails
/// throws, naming itself, and nothing is tried again.
struct DialogGoTo<UI: DialogUI> {
    /// The dialog's own Go to Folder chord.
    static var goToFolder: KeyChord { KeyChord("g", modifiers: [.command, .shift]) }
    static var returnKey: KeyChord { KeyChord(.return) }

    /// How long the user's modifiers may stay down and the dialog take to be in front again,
    /// after the palette closes; and before each press, how long a read of the front app may go
    /// without an answer.
    static var dialogWait: Double { 1 }
    static var pathFieldWait: Double { 2 }
    /// How long a typed character may take to show in the path field.
    static var typingWait: Double { 0.5 }
    static var folderWait: Double { 3 }

    let ui: UI
    /// ⌘⇧G on the current layout, nil when no key types it.
    let goToFolder: KeyCodeChord?
    let returnKey: KeyCodeChord

    /// Goes to `path` through the dialog's sidebar when a row there is that folder, which shows no
    /// sheet, and through Go to Folder otherwise. `home` is the home folder.
    func run(path: String, isFolder: Bool, home: String) throws(DialogGoFailed) {
        let deadline = ui.now() + Self.dialogWait
        try wait(.waitForKeysUp, until: deadline) { () throws(AccessibilityError) in
            !ui.modifiersHeld
        }
        try wait(.waitForDialog, until: deadline) { () throws(AccessibilityError) in
            guard try ui.isFrontmost() == true else { return false }
            return try ui.isDialogFocused()
        }
        if let name = Self.sidebarName(path: path, isFolder: isFolder, home: home),
            try read(
                .chooseInSidebar,
                { () throws(AccessibilityError) in
                    try ui.selectSidebarRow(named: name)
                })
        {
            return try confirm(path: path, isFolder: isFolder)
        }
        if try !read(.openGoTo, ui.isPathFieldFocused) {
            guard let goToFolder else { throw DialogGoFailed(step: .openGoTo, reason: .noKey) }
            try post(goToFolder.press, step: .openGoTo)
            try wait(.openGoTo, until: ui.now() + Self.pathFieldWait) {
                () throws(AccessibilityError) in try ui.isPathFieldFocused()
            }
        }
        try fill(path)
        try post(returnKey.press, step: .pressReturn)
        try confirm(path: path, isFolder: isFolder)
    }

    /// Waits for the Where pop-up to name the folder the dialog went to.
    private func confirm(path: String, isFolder: Bool) throws(DialogGoFailed) {
        let name = Self.folderName(path: path, isFolder: isFolder)
        try wait(.confirm, until: ui.now() + Self.folderWait) { () throws(AccessibilityError) in
            try ui.folderShown().map(Self.withoutIsolates) == name
        }
    }

    /// The name of the sidebar row that would be the folder at `path`: the home folder, a folder
    /// in it, in `/` or a volume, as the sidebar lists them. Rows show names only, so a deeper
    /// folder with the same name as a row would be mistaken for it, and a file needs selecting,
    /// which only Go to Folder does; both get nil.
    static func sidebarName(path: String, isFolder: Bool, home: String) -> String? {
        let location = Location(path: path)
        guard isFolder, path != "/",
            path == home || [home, "/", "/Volumes"].contains(location.parent?.path)
        else { return nil }
        return location.name
    }

    /// The name the Where pop-up shows once the dialog is at `path`: the folder's, or for a file
    /// its folder's.
    static func folderName(path: String, isFolder: Bool) -> String {
        let location = Location(path: path)
        return (isFolder ? location : location.parent ?? location).name
    }

    /// `name` without the Unicode directional isolates the Where pop-up wraps some names in, as in
    /// "⁨TextEdit⁩ — iCloud".
    static func withoutIsolates(_ name: String) -> String {
        String(name.unicodeScalars.filter { $0 != "\u{2068}" && $0 != "\u{2069}" })
    }

    private func read<Value>(
        _ step: DialogGoFailed.Step, _ call: () throws(AccessibilityError) -> Value
    ) throws(DialogGoFailed) -> Value {
        do {
            return try call()
        } catch {
            throw DialogGoFailed(step: step, reason: .accessibility(error.code))
        }
    }

    /// Sets the path field to all of `path` but its last character, then types that character, so
    /// the sheet's suggestion list follows the path: a set value alone leaves the list on what it
    /// showed before, and Return goes to the list's selection. Then waits for the field to show
    /// the whole path, and stops on any other text, since Return would go somewhere else.
    private func fill(_ path: String) throws(DialogGoFailed) {
        guard let last = path.last else { preconditionFailure("A location's path is never empty") }
        let head = String(path.dropLast())
        guard try read(.setPath, { () throws(AccessibilityError) in try ui.setPathField(head) })
        else { throw DialogGoFailed(step: .setPath, reason: .noPathField) }
        try post(KeyCodeChord.Stroke.typing(last), step: .setPath)
        try wait(.setPath, until: ui.now() + Self.typingWait) { () throws(AccessibilityError) in
            switch try ui.pathFieldValue() {
            case path: .done
            case head: .notYet
            case nil: .stop(.noPathField)
            case _?: .stop(.pathFieldDiffers)
            }
        }
    }

    private enum Look {
        case done, notYet
        case stop(DialogGoFailed.Reason)
    }

    private func wait(
        _ step: DialogGoFailed.Step, until deadline: Double,
        _ condition: () throws(AccessibilityError) -> Bool
    ) throws(DialogGoFailed) {
        try wait(step, until: deadline) { () throws(AccessibilityError) in
            try condition() ? .done : .notYet
        }
    }

    /// Polls `look` until it is done or stops, or `deadline` passes. A read that fails counts as
    /// not yet, since the dialog changes under it; if the last read before the deadline failed,
    /// its error is the reason.
    private func wait(
        _ step: DialogGoFailed.Step, until deadline: Double,
        _ look: () throws(AccessibilityError) -> Look
    ) throws(DialogGoFailed) {
        while true {
            var failure: AccessibilityError?
            var seen = Look.notYet
            do {
                seen = try look()
            } catch {
                failure = error
            }
            switch seen {
            case .done: return
            case .notYet: break
            case .stop(let reason): throw DialogGoFailed(step: step, reason: reason)
            }
            guard ui.now() < deadline else {
                throw DialogGoFailed(
                    step: step, reason: failure.map { .accessibility($0.code) } ?? .timedOut)
            }
            ui.pause()
        }
    }

    /// Posts `strokes` once the dialog's app is in front, so no key lands in another app. The front
    /// app is read before the first stroke only: between a key's down and its up the app may be
    /// busy acting on it, and a read then times out, though the key went where it should. A read
    /// that names no app or times out (`cannotComplete`) is not an answer and is made again, up to
    /// `dialogWait`; only one that names another app, or fails otherwise, stops the press. A
    /// press that can't post a key lets go of the keys it put down, which types nothing, so no
    /// modifier stays held.
    private func post(_ strokes: [KeyCodeChord.Stroke], step: DialogGoFailed.Step)
        throws(DialogGoFailed)
    {
        try wait(step, until: ui.now() + Self.dialogWait) { () throws(AccessibilityError) in
            let front: Bool?
            do throws(AccessibilityError) {
                front = try ui.isFrontmost()
            } catch {
                guard error.code == .cannotComplete else {
                    return .stop(.accessibility(error.code))
                }
                throw error
            }
            switch front {
            case true?: return .done
            case false?: return .stop(.notFrontmost)
            case nil: return .notYet
            }
        }
        var down: [KeyCodeChord.Stroke] = []
        for stroke in strokes {
            guard ui.post(stroke) else {
                // The press already fails; a key up that can't be made adds nothing.
                for held in down.reversed() {
                    _ = ui.post(
                        KeyCodeChord.Stroke(
                            keyCode: held.keyCode, isDown: false, flags: [], text: held.text))
                }
                throw DialogGoFailed(step: step, reason: .keyNotPosted)
            }
            if stroke.isDown {
                down.append(stroke)
            } else {
                down.removeAll { $0.keyCode == stroke.keyCode }
            }
        }
    }
}
