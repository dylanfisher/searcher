import AppKit
import Browser
import Carbon.HIToolbox
import Observation
import os

/// Runs the dialog palette while `Settings.dialogPalette` is on and macOS trusts Searcher with
/// Accessibility: starts its hotkey on Open Quickly's chords, as the user's shortcuts give them,
/// and stops it when the setting goes off or the trust goes away. The chords are read again when
/// the shortcuts change, and the hotkey is started again then and when the keyboard input source
/// changes, since it reads its key codes from the layout when it starts. Trust has no
/// notification, so it is read when the app becomes active and when Settings shows
/// (docs/decisions/0142-dialog-palette.md).
@MainActor @Observable
public final class DialogPaletteSetting {
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let trust: any AccessibilityTrust
    /// Makes the palette the first time it starts, so a launch with the setting off makes none.
    @ObservationIgnored private let makePalette: @MainActor () -> DialogPalette
    @ObservationIgnored private var palette: DialogPalette?
    /// The setting's value, as last read.
    private(set) var isOn: Bool
    /// Whether Searcher had Accessibility access when last read.
    private(set) var isTrusted: Bool
    /// Open Quickly's chords a menu could show, primary first, as the user's shortcuts give them.
    private(set) var chords: [KeyChord]
    /// The chords the hotkey was started with; nil while it is stopped.
    @ObservationIgnored private(set) var startedChords: [KeyChord]?
    /// Why the hotkey last failed to start, until OK dismisses it or a start succeeds.
    private(set) var problem: String?
    /// Posts an accessibility notification. Tests replace it to record what would be posted.
    @ObservationIgnored var postAccessibility:
        @MainActor (
            Any, NSAccessibility.Notification, [NSAccessibility.NotificationUserInfoKey: Any]?
        )
            -> Void = { element, notification, userInfo in
                NSAccessibility.post(
                    element: element, notification: notification, userInfo: userInfo)
            }
    /// Says why the hotkey didn't start. Tests replace it.
    @ObservationIgnored var log: @MainActor (String) -> Void = { message in
        Logger(category: .keys).error("\(message, privacy: .public)")
    }
    @ObservationIgnored private var becameActive: (any NSObjectProtocol)?
    @ObservationIgnored private var inputSources: InputSourceObserver?

    /// The setting over `settings`, with access read from macOS, that runs the palette
    /// `makePalette` makes. Starts the hotkey at once when the setting is on and Searcher is
    /// trusted, as at launch.
    public convenience init(
        settings: Settings, makePalette: @escaping @MainActor () -> DialogPalette
    ) {
        self.init(
            settings: settings, trust: SystemAccessibilityTrust(), makePalette: makePalette)
        // Other apps change the input source while Searcher isn't active, which is when the
        // hotkey matters, so the notification is delivered at once rather than held for the app
        // to become active. Tests call `inputSourceChanged` instead of posting a system-wide
        // notification.
        inputSources = InputSourceObserver { [weak self] in self?.inputSourceChanged() }
    }

    /// The same, with access read from `trust`; tests pass a stub.
    init(
        settings: Settings, trust: any AccessibilityTrust,
        makePalette: @escaping @MainActor () -> DialogPalette
    ) {
        self.settings = settings
        self.trust = trust
        self.makePalette = makePalette
        isOn = settings.dialogPalette
        isTrusted = trust.isAvailable && trust.isTrusted
        chords = Self.chords(in: settings)
        settings.observe(for: self) { [weak self] in self?.settingsChanged() }
        // AppKit posts the notification on the main thread.
        becameActive = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        apply()
    }

    isolated deinit {
        if let becameActive { NotificationCenter.default.removeObserver(becameActive) }
        palette?.stop()
    }

    /// Whether the running app can use the palette at all: only from its app bundle.
    var isAvailable: Bool { trust.isAvailable }

    /// Whether the pane says Searcher needs Accessibility access: the setting is on and macOS
    /// doesn't trust it.
    var needsTrust: Bool { isOn && isAvailable && !isTrusted }

    /// Turns the setting on or off. Turning it on has macOS ask the user for access when
    /// Searcher doesn't have it.
    func setOn(_ on: Bool) {
        precondition(isAvailable, "the dialog palette changed outside the app bundle")
        if on { isTrusted = trust.requestTrust() }
        settings.dialogPalette = on
    }

    /// Reads the trust again, and starts or stops the hotkey to match.
    public func refresh() {
        let trusted = trust.isAvailable && trust.isTrusted
        if trusted != isTrusted { isTrusted = trusted }
        apply()
    }

    func openPrivacySettings() {
        trust.openPrivacySettings()
    }

    func dismissProblem() {
        problem = nil
    }

    /// Starts the hotkey again while it runs, so it reads the new layout's key codes.
    func inputSourceChanged() {
        guard let chords = startedChords else { return }
        start(chords)
    }

    /// Follows the setting and Open Quickly's chords. Any other setting's change leaves the
    /// hotkey as it is, so a start that failed isn't tried again and logged at each one; the
    /// app becoming active tries it again.
    private func settingsChanged() {
        let on = settings.dialogPalette
        let chords = Self.chords(in: settings)
        guard on != isOn || chords != self.chords else { return }
        if on != isOn { isOn = on }
        if chords != self.chords { self.chords = chords }
        apply()
    }

    /// Starts the hotkey on `chords` while the setting is on, Searcher is trusted and Open
    /// Quickly has a chord, unless it already runs on them, and stops it otherwise. With no
    /// chord a tap would watch every key in every app and match none. Turning the setting off
    /// also clears the last failure, which no longer applies.
    private func apply() {
        if !isOn, problem != nil { problem = nil }
        guard isOn, isTrusted, !chords.isEmpty else {
            if startedChords != nil { stop() }
            return
        }
        if startedChords != chords { start(chords) }
    }

    private func start(_ chords: [KeyChord]) {
        let palette = palette ?? makePalette()
        self.palette = palette
        do throws(DialogHotkeyFailed) {
            try palette.start(chords: chords)
            startedChords = chords
            problem = nil
        } catch {
            // The hotkey stops the tap it had before it makes another, so nothing runs now.
            startedChords = nil
            log(error.description)
            guard problem != error.description else { return }
            problem = error.description
            postAccessibility(
                NSApp as Any, .announcementRequested,
                [
                    .announcement: error.description,
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ])
        }
    }

    private func stop() {
        palette?.stop()
        startedChords = nil
    }

    /// Open Quickly's chords that a menu could show, from the registry the menus use. A plain
    /// key a menu can't show isn't one either: it would take that key from every dialog.
    private static func chords(in settings: Settings) -> [KeyChord] {
        PaneViewController.registry(for: settings).command(for: WindowCommands.showPalette.id)
            .map(MainMenuBuilder.menuChords) ?? []
    }
}

/// Calls `changed` on the main actor each time the selected keyboard input source changes, in
/// any app, while it is kept.
@MainActor
private final class InputSourceObserver: NSObject {
    private let changed: @MainActor () -> Void

    init(_ changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(inputSourceChanged(_:)),
            name: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, suspensionBehavior: .deliverImmediately)
    }

    isolated deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    /// Distributed notifications are delivered on the main thread's run loop.
    @objc private func inputSourceChanged(_ notification: Notification) {
        changed()
    }
}
