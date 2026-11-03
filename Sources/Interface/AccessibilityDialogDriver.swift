import AppKit
import ApplicationServices
import Base
import CoreGraphics

/// The dialog driver for the system's Open and Save panels, through Accessibility and posted key
/// events. The app needs Accessibility access; without it every call fails with `.apiDisabled`.
public final class AccessibilityDialogDriver: DialogDriver {
    public init() {}

    func frontAppPID(by deadline: Double) throws(AccessibilityError) -> pid_t? {
        try AccessibilityReads(deadline: deadline).frontAppPID()
    }

    func isDialogFocused(pid: pid_t, by deadline: Double) throws(AccessibilityError) -> Bool {
        try AccessibilityDialogUI(pid: pid, deadline: deadline).isDialogFocused()
    }

    @MainActor func go(to path: String, isFolder: Bool, home: String, pid: pid_t)
        async
        throws(DialogGoFailed)
    {
        // The layout is read here, on the main actor, where AppKit reads it.
        let goToFolder = DialogGoTo<AccessibilityDialogUI>.goToFolder
            .keyCodeChordOnCurrentLayout()
        guard
            let returnKey = DialogGoTo<AccessibilityDialogUI>.returnKey
                .keyCodeChordOnCurrentLayout()
        else { preconditionFailure("Return has a key code on every layout") }
        try await BlockingCallThread.run { () throws(DialogGoFailed) in
            try DialogGoTo(
                ui: AccessibilityDialogUI(pid: pid, deadline: .infinity), goToFolder: goToFolder,
                returnKey: returnKey
            ).run(path: path, isFolder: isFolder, home: home)
        }
    }
}

/// Accessibility reads that all end by one deadline, on `systemUptime`'s clock. Each call waits
/// at most `messagingTimeout` for the other app, or less when the deadline is nearer; once the
/// deadline has passed, a read fails with `.cannotComplete`, the error of a call that timed out.
struct AccessibilityReads {
    static let messagingTimeout = 0.1

    let deadline: Double

    static func now() -> Double {
        ProcessInfo.processInfo.systemUptime
    }

    /// The app Accessibility says is in front: the one the window server sends keys to, read when
    /// asked, not from the main run loop's last look as `NSWorkspace.frontmostApplication` is.
    func frontAppPID() throws(AccessibilityError) -> pid_t? {
        // `bound` on the system-wide element sets the messaging timeout for the whole process,
        // the default every element starts with. No other code in Searcher uses Accessibility,
        // and every read here sets its own element's timeout first, so the default never counts.
        guard
            let app = try element(
                AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute)
        else { return nil }
        var pid: pid_t = 0
        let result = AXUIElementGetPid(app, &pid)
        guard result == .success else { throw AccessibilityError(code: result) }
        return pid
    }

    /// The attribute's value; nil when the element has no such attribute or no value for it.
    func value(_ element: AXUIElement, _ attribute: String) throws(AccessibilityError)
        -> CFTypeRef?
    {
        try bound(element)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        switch result {
        case .success: return value
        case .noValue, .attributeUnsupported: return nil
        default: throw AccessibilityError(code: result)
        }
    }

    func setValue(_ element: AXUIElement, _ attribute: String, to value: CFTypeRef)
        throws(AccessibilityError)
    {
        try bound(element)
        let result = AXUIElementSetAttributeValue(element, attribute as CFString, value)
        guard result == .success else { throw AccessibilityError(code: result) }
    }

    func string(_ element: AXUIElement, _ attribute: String) throws(AccessibilityError)
        -> String?
    {
        try value(element, attribute) as? String
    }

    func element(_ element: AXUIElement, _ attribute: String) throws(AccessibilityError)
        -> AXUIElement?
    {
        guard let value = try value(element, attribute),
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    func elements(_ element: AXUIElement, _ attribute: String) throws(AccessibilityError)
        -> [AXUIElement]
    {
        guard let values = try value(element, attribute) as? [CFTypeRef] else { return [] }
        return values.filter { CFGetTypeID($0) == AXUIElementGetTypeID() }.map {
            unsafeDowncast($0, to: AXUIElement.self)
        }
    }

    /// Gives `element` the time left for its next call. A timeout of 0 would mean the system's
    /// default of seconds, so a deadline already passed fails instead.
    private func bound(_ element: AXUIElement) throws(AccessibilityError) {
        let left = min(Self.messagingTimeout, deadline - Self.now())
        guard left > 0 else { throw AccessibilityError(code: .cannotComplete) }
        AXUIElementSetMessagingTimeout(element, Float(left))
    }
}

/// One app's dialog as Accessibility shows it, read within `reads`' deadline.
struct AccessibilityDialogUI: DialogUI {
    /// The identifiers AppKit gives an Open and a Save panel.
    static let dialogIdentifiers: Set<String> = ["open-panel", "save-panel"]
    /// The text field of the panel's Go to Folder sheet.
    static let pathFieldIdentifier = "PathTextField"
    /// The pop-up that names the folder the panel shows.
    static let wherePopUpIdentifier = "where popup"
    /// The description of the dialog's sidebar outline.
    static let sidebarDescription = "sidebar"
    /// The identifier of a sidebar row's section heading, such as Favorites.
    static let sidebarHeaderIdentifier = "xSidebarHeader"
    /// How many elements a search for the Where pop-up or the sidebar looks at before it gives up.
    static let searchLimit = 400
    /// How long to wait between looks at the dialog: short, since the Go to Folder sheet shows
    /// while the steps wait.
    static let pollInterval = 0.005

    let pid: pid_t
    private let app: AXUIElement
    private let reads: AccessibilityReads

    init(pid: pid_t, deadline: Double) {
        self.pid = pid
        app = AXUIElementCreateApplication(pid)
        reads = AccessibilityReads(deadline: deadline)
    }

    func now() -> Double {
        AccessibilityReads.now()
    }

    func pause() {
        Thread.sleep(forTimeInterval: Self.pollInterval)
    }

    var modifiersHeld: Bool {
        let held = CGEventSource.flagsState(.combinedSessionState)
        return KeyCodeChord.chordFlags.contains { held.contains($0.flag) }
    }

    func isFrontmost() throws(AccessibilityError) -> Bool? {
        try reads.frontAppPID().map { $0 == pid }
    }

    func isDialogFocused() throws(AccessibilityError) -> Bool {
        try dialog() != nil
    }

    func isPathFieldFocused() throws(AccessibilityError) -> Bool {
        try pathField() != nil
    }

    func setPathField(_ path: String) throws(AccessibilityError) -> Bool {
        guard let field = try pathField() else { return false }
        try reads.setValue(field, kAXValueAttribute, to: path as CFString)
        // The insertion point goes to the end, so a typed character comes after the path. The
        // field opens with its last path selected, and a set value can leave a selection that a
        // typed character would replace.
        var end = CFRange(location: path.utf16.count, length: 0)
        guard let range = AXValueCreate(.cfRange, &end) else {
            throw AccessibilityError(code: .failure)
        }
        try reads.setValue(field, kAXSelectedTextRangeAttribute, to: range)
        return true
    }

    func pathFieldValue() throws(AccessibilityError) -> String? {
        guard let field = try pathField() else { return nil }
        return try reads.string(field, kAXValueAttribute) ?? ""
    }

    func folderShown() throws(AccessibilityError) -> String? {
        guard let dialog = try dialog(), let popUp = try wherePopUp(in: dialog) else { return nil }
        return try reads.string(popUp, kAXValueAttribute)
    }

    func selectSidebarRow(named name: String) throws(AccessibilityError) -> Bool {
        guard let dialog = try dialog(), let sidebar = try find(in: dialog, isSidebar) else {
            return false
        }
        var matches: [AXUIElement] = []
        for row in try reads.elements(sidebar, kAXRowsAttribute) {
            if try rowName(row) == name { matches.append(row) }
        }
        guard matches.count == 1 else { return false }
        try reads.setValue(matches[0], kAXSelectedAttribute, to: kCFBooleanTrue)
        return true
    }

    func post(_ stroke: KeyCodeChord.Stroke) -> Bool {
        guard
            let event = CGEvent(
                keyboardEventSource: nil, virtualKey: stroke.keyCode, keyDown: stroke.isDown)
        else { return false }
        event.flags = stroke.flags
        if let text = stroke.text {
            let units = Array(text.utf16)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
        event.post(tap: .cghidEventTap)
        return true
    }

    /// The app's focused window when it is a dialog, or the dialog shown as a sheet on it, as a
    /// Save panel is on a document window.
    private func dialog() throws(AccessibilityError) -> AXUIElement? {
        guard let window = try reads.element(app, kAXFocusedWindowAttribute) else { return nil }
        if try isDialog(window) { return window }
        for child in try reads.elements(window, kAXChildrenAttribute) {
            if try reads.string(child, kAXRoleAttribute) == kAXSheetRole, try isDialog(child) {
                return child
            }
        }
        return nil
    }

    private func isDialog(_ element: AXUIElement) throws(AccessibilityError) -> Bool {
        try reads.string(element, kAXIdentifierAttribute).map(Self.dialogIdentifiers.contains)
            == true
    }

    /// The Go to Folder sheet's text field, when it has the app's focus.
    private func pathField() throws(AccessibilityError) -> AXUIElement? {
        guard let focused = try reads.element(app, kAXFocusedUIElementAttribute),
            try reads.string(focused, kAXIdentifierAttribute) == Self.pathFieldIdentifier
        else { return nil }
        return focused
    }

    /// The Where pop-up. Scroll areas hold the file list and the sidebar, never the pop-up, and
    /// are skipped: a folder of thousands of files would otherwise be read row by row.
    private func wherePopUp(in dialog: AXUIElement) throws(AccessibilityError) -> AXUIElement? {
        try find(in: dialog) { (element, role) throws(AccessibilityError) in
            guard role == kAXPopUpButtonRole else { return role == kAXScrollAreaRole ? .skip : .no }
            return try reads.string(element, kAXIdentifierAttribute) == Self.wherePopUpIdentifier
                ? .found : .no
        }
    }

    /// Whether `element` is the sidebar's outline. The file list's outline, list or browser holds
    /// one element per file, and isn't looked into.
    private func isSidebar(_ element: AXUIElement, role: String?) throws(AccessibilityError)
        -> Look
    {
        switch role {
        case kAXOutlineRole:
            try reads.string(element, kAXDescriptionAttribute) == Self.sidebarDescription
                ? .found : .skip
        case kAXListRole, kAXBrowserRole, kAXTableRole: .skip
        default: .no
        }
    }

    /// The name a sidebar row shows, nil for a section heading.
    private func rowName(_ row: AXUIElement) throws(AccessibilityError) -> String? {
        for cell in try reads.elements(row, kAXChildrenAttribute) {
            for child in try reads.elements(cell, kAXChildrenAttribute)
            where try reads.string(child, kAXRoleAttribute) == kAXStaticTextRole {
                guard
                    try reads.string(child, kAXIdentifierAttribute)
                        != Self.sidebarHeaderIdentifier
                else { return nil }
                return try reads.string(child, kAXValueAttribute)
            }
        }
        return nil
    }

    private enum Look {
        case found, no
        /// Not this element nor anything in it.
        case skip
    }

    /// The first element under `root`, breadth first, that `look` finds, within `searchLimit`.
    private func find(
        in root: AXUIElement,
        _ look: (AXUIElement, String?) throws(AccessibilityError) -> Look
    ) throws(AccessibilityError) -> AXUIElement? {
        var queue = [root]
        var looked = 0
        while !queue.isEmpty, looked < Self.searchLimit {
            let element = queue.removeFirst()
            looked += 1
            switch try look(element, reads.string(element, kAXRoleAttribute)) {
            case .found: return element
            case .skip: break
            case .no: queue += try reads.elements(element, kAXChildrenAttribute)
            }
        }
        return nil
    }
}
