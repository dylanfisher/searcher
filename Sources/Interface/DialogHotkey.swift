import Browser
import CoreGraphics

/// Watches every key the user types, in any app, for the chords that open the dialog palette
/// while another app's Open or Save dialog is in front (docs/decisions/0142-dialog-palette.md).
/// Tests use a stub, so no test watches the user's keys or needs Accessibility.
@MainActor
protocol DialogHotkey: AnyObject {
    /// Starts watching for `chords`, replacing any chords watched before. A chord typed while the
    /// front app's focused window is a dialog goes to `handler`, with the app's pid, and not to
    /// the app; every other key goes on to the app. A chord no key on the current layout types is
    /// left out, since nobody can type it.
    func start(chords: [KeyChord], handler: @escaping @MainActor (pid_t) -> Void)
        throws(DialogHotkeyFailed)
    /// Stops watching. Watching nothing, it does nothing.
    func stop()
}

/// The key watch couldn't start: macOS made no event tap, as when the app lacks Accessibility
/// access.
public struct DialogHotkeyFailed: Error, Equatable, CustomStringConvertible {
    public var description: String {
        "The dialog hotkey couldn't start: macOS made no event tap for it."
    }
}

/// Whether a key goes to the dialog palette or on to the app it was typed in.
enum DialogHotkeyDecision {
    /// How long deciding a chord may hold it, from the key event to the answer: every read of the
    /// front app and its focused window ends by then, and a chord whose answer comes later goes
    /// on to the app.
    static let checkTime = 0.1

    /// The pid of the app whose dialog the key opens the palette over, or nil to pass the key on.
    /// Only a chord pressed, not repeated, in another app whose focused window is a dialog opens
    /// it. Searcher's own windows keep their chords, which open its own palette. `frontPID` and
    /// `isDialogFocused` are asked only about a chord, and answer nil and false for an app that
    /// doesn't answer in time or any other failure, so that app keeps its key.
    static func dialogPID(
        for key: KeyCodeChord, isRepeat: Bool, chords: [KeyCodeChord], ownPID: pid_t,
        frontPID: () -> pid_t?, isDialogFocused: (pid_t) -> Bool
    ) -> pid_t? {
        guard !isRepeat, chords.contains(key), let front = frontPID(), front != ownPID,
            isDialogFocused(front)
        else { return nil }
        return front
    }
}

/// Follows whether Accessibility access is refused, from the hotkey's reads, so that a refusal
/// is logged once when it starts and once when it ends, not at every chord.
struct AccessibilityRefusal {
    enum Change: Equatable {
        case refused, granted
    }

    private(set) var isRefused = false

    /// Notes one read's outcome, its error or nil for none, and returns the change it makes.
    mutating func note(_ error: AccessibilityError?) -> Change? {
        let refused = error?.code == .apiDisabled
        defer { isRefused = refused }
        guard refused != isRefused else { return nil }
        return refused ? .refused : .granted
    }
}
