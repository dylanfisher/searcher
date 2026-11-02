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
    /// The waits run on a thread of their own, never on the main actor.
    @MainActor func go(to path: String, isFolder: Bool, pid: pid_t) async throws(DialogGoFailed)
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
    func isFrontmost() throws(AccessibilityError) -> Bool
    func isDialogFocused() throws(AccessibilityError) -> Bool
    func isPathFieldFocused() throws(AccessibilityError) -> Bool
    /// Sets the focused path field's text; false when the path field doesn't have the focus.
    func setPathField(_ path: String) throws(AccessibilityError) -> Bool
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
    /// after the palette closes.
    static var dialogWait: Double { 1 }
    static var pathFieldWait: Double { 2 }
    static var folderWait: Double { 3 }

    let ui: UI
    /// ⌘⇧G on the current layout, nil when no key types it.
    let goToFolder: KeyCodeChord?
    let returnKey: KeyCodeChord

    func run(path: String, isFolder: Bool) throws(DialogGoFailed) {
        let deadline = ui.now() + Self.dialogWait
        try wait(.waitForKeysUp, until: deadline) { () throws(AccessibilityError) in
            !ui.modifiersHeld
        }
        try wait(.waitForDialog, until: deadline) { () throws(AccessibilityError) in
            guard try ui.isFrontmost() else { return false }
            return try ui.isDialogFocused()
        }
        if try !read(.openGoTo, ui.isPathFieldFocused) {
            guard let goToFolder else { throw DialogGoFailed(step: .openGoTo, reason: .noKey) }
            try post(goToFolder, step: .openGoTo)
            try wait(.openGoTo, until: ui.now() + Self.pathFieldWait) {
                () throws(AccessibilityError) in try ui.isPathFieldFocused()
            }
        }
        guard try read(.setPath, { () throws(AccessibilityError) in try ui.setPathField(path) })
        else { throw DialogGoFailed(step: .setPath, reason: .noPathField) }
        try post(returnKey, step: .pressReturn)
        let name = Self.folderName(path: path, isFolder: isFolder)
        try wait(.confirm, until: ui.now() + Self.folderWait) { () throws(AccessibilityError) in
            try ui.folderShown().map(Self.withoutIsolates) == name
        }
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

    /// Polls `condition` until it holds or `deadline` passes. A read that fails counts as not yet,
    /// since the dialog changes under it; if the last read before the deadline failed, its error
    /// is the reason.
    private func wait(
        _ step: DialogGoFailed.Step, until deadline: Double,
        _ condition: () throws(AccessibilityError) -> Bool
    ) throws(DialogGoFailed) {
        while true {
            var failure: AccessibilityError?
            do {
                if try condition() { return }
            } catch {
                failure = error
            }
            guard ui.now() < deadline else {
                throw DialogGoFailed(
                    step: step, reason: failure.map { .accessibility($0.code) } ?? .timedOut)
            }
            ui.pause()
        }
    }

    /// Posts the strokes of `chord`, each only while the dialog's app is still in front, so no
    /// key lands in another app. A press that stops part way lets go of the keys it put down,
    /// which types nothing, so no modifier stays held.
    private func post(_ chord: KeyCodeChord, step: DialogGoFailed.Step) throws(DialogGoFailed) {
        var down: [KeyCodeChord.Stroke] = []
        for stroke in chord.press {
            var reason: DialogGoFailed.Reason?
            do {
                if try !ui.isFrontmost() {
                    reason = .notFrontmost
                } else if !ui.post(stroke) {
                    reason = .keyNotPosted
                }
            } catch {
                reason = .accessibility(error.code)
            }
            if let reason {
                // The press already fails with `reason`; a key up that can't be made adds nothing.
                for held in down.reversed() {
                    _ = ui.post(
                        KeyCodeChord.Stroke(keyCode: held.keyCode, isDown: false, flags: []))
                }
                throw DialogGoFailed(step: step, reason: reason)
            }
            if stroke.isDown {
                down.append(stroke)
            } else {
                down.removeAll { $0.keyCode == stroke.keyCode }
            }
        }
    }
}
