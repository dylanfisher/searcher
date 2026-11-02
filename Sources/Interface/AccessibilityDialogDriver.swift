import AppKit
import ApplicationServices
import Base
import CoreGraphics

/// The dialog driver for the system's Open and Save panels, through Accessibility and posted key
/// events. The app needs Accessibility access; without it every call fails with `.apiDisabled`.
public final class AccessibilityDialogDriver: DialogDriver {
    public init() {}

    func isDialogFocused(pid: pid_t) throws(AccessibilityError) -> Bool {
        try AccessibilityDialogUI(pid: pid).isDialogFocused()
    }

    @MainActor func go(to path: String, isFolder: Bool, pid: pid_t) async throws(DialogGoFailed) {
        // The layout is read here, on the main actor, where AppKit reads it.
        let goToFolder = DialogGoTo<AccessibilityDialogUI>.goToFolder
            .keyCodeChordOnCurrentLayout()
        guard
            let returnKey = DialogGoTo<AccessibilityDialogUI>.returnKey
                .keyCodeChordOnCurrentLayout()
        else { preconditionFailure("Return has a key code on every layout") }
        try await BlockingCallThread.run { () throws(DialogGoFailed) in
            try DialogGoTo(
                ui: AccessibilityDialogUI(pid: pid), goToFolder: goToFolder, returnKey: returnKey
            ).run(path: path, isFolder: isFolder)
        }
    }
}

/// One app's dialog as Accessibility shows it. Every element waits at most
/// `messagingTimeout` for the app to answer, so an app that hangs costs a key that much.
struct AccessibilityDialogUI: DialogUI {
    /// The identifiers AppKit gives an Open and a Save panel.
    static let dialogIdentifiers: Set<String> = ["open-panel", "save-panel"]
    /// The text field of the panel's Go to Folder sheet.
    static let pathFieldIdentifier = "PathTextField"
    /// The pop-up that names the folder the panel shows.
    static let wherePopUpIdentifier = "where popup"
    static let messagingTimeout: Float = 0.1
    /// How many elements a search for the Where pop-up looks at before it gives up.
    static let searchLimit = 400
    /// How long to wait between looks at the dialog.
    static let pollInterval = 0.02

    let pid: pid_t
    private let app: AXUIElement

    init(pid: pid_t) {
        self.pid = pid
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
    }

    func now() -> Double {
        ProcessInfo.processInfo.systemUptime
    }

    func pause() {
        Thread.sleep(forTimeInterval: Self.pollInterval)
    }

    var modifiersHeld: Bool {
        let held = CGEventSource.flagsState(.combinedSessionState)
        return KeyCodeChord.chordFlags.contains { held.contains($0.flag) }
    }

    var isFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    func isDialogFocused() throws(AccessibilityError) -> Bool {
        try dialog() != nil
    }

    func isPathFieldFocused() throws(AccessibilityError) -> Bool {
        try pathField() != nil
    }

    func setPathField(_ path: String) throws(AccessibilityError) -> Bool {
        guard let field = try pathField() else { return false }
        let result = AXUIElementSetAttributeValue(
            field, kAXValueAttribute as CFString, path as CFString)
        guard result == .success else { throw AccessibilityError(code: result) }
        return true
    }

    func folderShown() throws(AccessibilityError) -> String? {
        guard let dialog = try dialog(), let popUp = try wherePopUp(in: dialog) else { return nil }
        return try string(popUp, kAXValueAttribute)
    }

    func post(_ stroke: KeyCodeChord.Stroke) -> Bool {
        guard
            let event = CGEvent(
                keyboardEventSource: nil, virtualKey: stroke.keyCode, keyDown: stroke.isDown)
        else { return false }
        event.flags = stroke.flags
        event.post(tap: .cghidEventTap)
        return true
    }

    /// The app's focused window when it is a dialog, or the dialog shown as a sheet on it, as a
    /// Save panel is on a document window.
    private func dialog() throws(AccessibilityError) -> AXUIElement? {
        guard let window = try element(app, kAXFocusedWindowAttribute) else { return nil }
        if try isDialog(window) { return window }
        for child in try elements(window, kAXChildrenAttribute) {
            if try string(child, kAXRoleAttribute) == kAXSheetRole, try isDialog(child) {
                return child
            }
        }
        return nil
    }

    private func isDialog(_ element: AXUIElement) throws(AccessibilityError) -> Bool {
        try string(element, kAXIdentifierAttribute).map(Self.dialogIdentifiers.contains) == true
    }

    /// The Go to Folder sheet's text field, when it has the app's focus.
    private func pathField() throws(AccessibilityError) -> AXUIElement? {
        guard let focused = try element(app, kAXFocusedUIElementAttribute),
            try string(focused, kAXIdentifierAttribute) == Self.pathFieldIdentifier
        else { return nil }
        return focused
    }

    /// The Where pop-up, breadth first. Scroll areas hold the file list and the sidebar, never the
    /// pop-up, and are skipped: a folder of thousands of files would otherwise be read row by row.
    private func wherePopUp(in dialog: AXUIElement) throws(AccessibilityError) -> AXUIElement? {
        var queue = [dialog]
        var looked = 0
        while !queue.isEmpty, looked < Self.searchLimit {
            let element = queue.removeFirst()
            looked += 1
            let role = try string(element, kAXRoleAttribute)
            if role == kAXPopUpButtonRole,
                try string(element, kAXIdentifierAttribute) == Self.wherePopUpIdentifier
            {
                return element
            }
            if role != kAXScrollAreaRole {
                queue += try elements(element, kAXChildrenAttribute)
            }
        }
        return nil
    }

    /// The attribute's value; nil when the element has no such attribute or no value for it.
    private func value(_ element: AXUIElement, _ attribute: String) throws(AccessibilityError)
        -> CFTypeRef?
    {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        switch result {
        case .success: return value
        case .noValue, .attributeUnsupported: return nil
        default: throw AccessibilityError(code: result)
        }
    }

    private func string(_ element: AXUIElement, _ attribute: String) throws(AccessibilityError)
        -> String?
    {
        try value(element, attribute) as? String
    }

    private func element(_ element: AXUIElement, _ attribute: String) throws(AccessibilityError)
        -> AXUIElement?
    {
        guard let value = try value(element, attribute),
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return Self.timed(unsafeDowncast(value, to: AXUIElement.self))
    }

    private func elements(_ element: AXUIElement, _ attribute: String) throws(AccessibilityError)
        -> [AXUIElement]
    {
        guard let values = try value(element, attribute) as? [CFTypeRef] else { return [] }
        return values.filter { CFGetTypeID($0) == AXUIElementGetTypeID() }.map {
            Self.timed(unsafeDowncast($0, to: AXUIElement.self))
        }
    }

    /// `element` with the messaging timeout, which each element keeps for itself.
    private static func timed(_ element: AXUIElement) -> AXUIElement {
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        return element
    }
}
