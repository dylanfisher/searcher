import AppKit
import Browser
import BrowserTestSupport
import TestSupport
import Testing

@testable import Interface

/// Stands in for macOS's Accessibility grant: it says what `isTrusted` holds, and records each
/// prompt and each trip to System Settings.
@MainActor
final class StubAccessibilityTrust: AccessibilityTrust {
    var isAvailable: Bool
    var isTrusted: Bool
    private(set) var prompts = 0
    private(set) var privacySettingsOpened = 0

    init(isTrusted: Bool = false, isAvailable: Bool = true) {
        self.isTrusted = isTrusted
        self.isAvailable = isAvailable
    }

    func requestTrust() -> Bool {
        prompts += 1
        return isTrusted
    }

    func openPrivacySettings() {
        privacySettingsOpened += 1
    }
}

/// A dialog palette setting over `settings` that is off and never starts a palette, for tests
/// of the other settings.
@MainActor
func idleDialogPalette(_ settings: Settings) -> DialogPaletteSetting {
    DialogPaletteSetting(settings: settings, trust: StubAccessibilityTrust()) {
        preconditionFailure("an idle dialog palette setting started its palette")
    }
}

private let cmdK = KeyChord("k", modifiers: .command)
private let cmdShiftP = KeyChord("p", modifiers: [.command, .shift])
private let ctrlOptCmdJ = KeyChord("j", modifiers: [.control, .option, .command])

/// The Settings window, never shown, over settings of their own and the app's windows, with the
/// dialog palette of those windows behind a stub hotkey and driver and the setting over a stub
/// trust, so nothing watches the user's keys or asks macOS for access.
@MainActor
private final class Fixture {
    let settings = untouchedSettings()
    let windows: WorkspaceWindows
    let trust: StubAccessibilityTrust
    let hotkey = StubHotkey()
    let setting: DialogPaletteSetting
    let controller: SettingsWindowController
    /// How many palettes the setting made.
    private(set) var palettesMade = 0
    var announced: [String] = []
    var logs: [String] = []

    init(trust: StubAccessibilityTrust = StubAccessibilityTrust(), isOn: Bool = false) {
        self.trust = trust
        windows = WorkspaceWindows(
            service: ListingService(lister: StubLister([:])) { "Test Disk" },
            mountTable: MountTable(), systemActions: StubSystemActions(), settings: settings,
            folderSizes: nil, clipboard: MemoryClipboard(), store: nil)
        windows.showsWindows = false
        settings.dialogPalette = isOn
        let windows = windows
        let hotkey = hotkey
        var made: (() -> Void)?
        setting = DialogPaletteSetting(settings: settings, trust: trust) {
            made?()
            let palette = windows.makeDialogPalette(hotkey: hotkey, driver: StubDriver())
            palette.showsPanel = false
            return palette
        }
        controller = SettingsWindowController(
            settings: settings, loginItem: StubLoginItem(), fileViewer: StubFileViewerSetting(),
            dialogPalette: setting, systemActions: StubSystemActions())
        controller.bringForward = { _ in }
        controller.general.postAccessibility = { _, _, _ in }
        made = { [unowned self] in palettesMade += 1 }
        setting.postAccessibility = { [unowned self] _, notification, userInfo in
            #expect(notification == .announcementRequested)
            announced.append(userInfo?[.announcement] as? String ?? "")
        }
        setting.log = { [unowned self] in logs.append($0) }
    }

    var model: GeneralSettings { controller.general }

    func becomeActive() {
        NotificationCenter.default.post(
            name: NSApplication.didBecomeActiveNotification, object: NSApp)
    }
}

/// Checking the box without Accessibility access asks macOS for it, says it's needed with a
/// button to System Settings, and starts nothing.
@MainActor @Test func checkingWithoutAccessSaysItsNeededAndStartsNothing() {
    let fixture = Fixture()
    let model = fixture.model
    #expect(model.dialogPaletteTitle == "Use ⌘K in Open and Save dialogs")
    #expect(!model.usesDialogPalette)
    #expect(model.canChangeDialogPalette)

    model.setUsesDialogPalette(true)

    #expect(fixture.trust.prompts == 1)
    #expect(fixture.settings.dialogPalette)
    #expect(model.usesDialogPalette)
    #expect(fixture.setting.needsTrust)
    #expect(
        model.dialogPaletteTrustNote == "Searcher needs Accessibility access to use ⌘K in dialogs.")
    #expect(fixture.hotkey.starts == 0)
    #expect(fixture.palettesMade == 0)

    fixture.setting.openPrivacySettings()
    #expect(fixture.trust.privacySettingsOpened == 1)
}

/// Access granted in System Settings shows when the app becomes active again, or the Settings
/// window shows: the message goes and the hotkey starts on Open Quickly's chords.
@MainActor @Test func accessReadOnActivationStartsTheHotkey() {
    for byShowing in [false, true] {
        let fixture = Fixture()
        fixture.model.setUsesDialogPalette(true)
        fixture.trust.isTrusted = true
        #expect(fixture.hotkey.chords == nil)

        if byShowing {
            fixture.controller.show()
        } else {
            fixture.becomeActive()
        }

        #expect(!fixture.setting.needsTrust, "\(byShowing)")
        #expect(fixture.hotkey.chords == [cmdK, cmdShiftP], "\(byShowing)")
        #expect(fixture.palettesMade == 1, "\(byShowing)")
    }
}

/// With access already granted, checking the box starts the hotkey at once.
@MainActor @Test func checkingWithAccessStartsTheHotkey() {
    let fixture = Fixture(trust: StubAccessibilityTrust(isTrusted: true))

    fixture.model.setUsesDialogPalette(true)

    #expect(fixture.trust.prompts == 1)
    #expect(!fixture.setting.needsTrust)
    #expect(fixture.hotkey.chords == [cmdK, cmdShiftP])
}

/// The setting on at launch, with access, starts the hotkey with no click; off, it makes no
/// palette.
@MainActor @Test func theSettingOnAtLaunchStartsTheHotkey() {
    let on = Fixture(trust: StubAccessibilityTrust(isTrusted: true), isOn: true)
    #expect(on.hotkey.chords == [cmdK, cmdShiftP])
    #expect(on.trust.prompts == 0)

    let off = Fixture(trust: StubAccessibilityTrust(isTrusted: true))
    #expect(off.hotkey.starts == 0)
    #expect(off.palettesMade == 0)
}

/// A change to Open Quickly's shortcuts starts the hotkey again on the new chords, and the
/// checkbox names the new primary.
@MainActor @Test func changingOpenQuicklysShortcutRestartsTheHotkey() {
    let fixture = Fixture(trust: StubAccessibilityTrust(isTrusted: true), isOn: true)

    fixture.settings.shortcuts = [
        WindowCommands.showPalette.id: ShortcutOverride(primary: .chord(ctrlOptCmdJ))
    ]

    #expect(fixture.hotkey.chords == [ctrlOptCmdJ, cmdShiftP])
    #expect(fixture.hotkey.starts == 2)
    #expect(fixture.model.dialogPaletteTitle == "Use ⌃⌥⌘J in Open and Save dialogs")

    // Another command's shortcut leaves the hotkey running as it was.
    fixture.settings.shortcuts[WindowCommands.newTab.id] = ShortcutOverride(
        alternate: .chord(KeyChord("t", modifiers: [.control, .option, .command])))
    #expect(fixture.hotkey.starts == 2)
}

/// A new keyboard input source starts the running hotkey again, which reads the new layout's
/// key codes; a stopped one stays stopped.
@MainActor @Test func aNewInputSourceRestartsTheHotkey() {
    let fixture = Fixture(trust: StubAccessibilityTrust(isTrusted: true), isOn: true)

    fixture.setting.inputSourceChanged()

    #expect(fixture.hotkey.starts == 2)
    #expect(fixture.hotkey.chords == [cmdK, cmdShiftP])

    fixture.model.setUsesDialogPalette(false)
    fixture.setting.inputSourceChanged()
    #expect(fixture.hotkey.starts == 2)
    #expect(fixture.hotkey.chords == nil)
}

/// Unchecking stops the hotkey, and so does access taken away, read as the app becomes active.
@MainActor @Test func uncheckingOrLosingAccessStopsTheHotkey() {
    let fixture = Fixture(trust: StubAccessibilityTrust(isTrusted: true), isOn: true)

    fixture.model.setUsesDialogPalette(false)

    #expect(fixture.hotkey.chords == nil)
    #expect(!fixture.settings.dialogPalette)
    #expect(!fixture.setting.needsTrust)

    fixture.model.setUsesDialogPalette(true)
    #expect(fixture.hotkey.chords == [cmdK, cmdShiftP])
    fixture.trust.isTrusted = false
    fixture.becomeActive()

    #expect(fixture.hotkey.chords == nil)
    #expect(fixture.setting.needsTrust)
}

/// A hotkey that doesn't start shows why under the checkbox, is read out and logged, and stays
/// until OK; a start that works clears it.
@MainActor @Test func aHotkeyThatDoesntStartShowsWhy() {
    let fixture = Fixture(trust: StubAccessibilityTrust(isTrusted: true))
    fixture.hotkey.fails = true
    let failure = DialogHotkeyFailed().description

    fixture.model.setUsesDialogPalette(true)

    #expect(fixture.setting.problem == failure)
    #expect(fixture.announced == [failure])
    #expect(fixture.logs == [failure])
    #expect(fixture.hotkey.chords == nil)

    // Each activation tries again; the same failure is logged but not read out again.
    fixture.becomeActive()
    #expect(fixture.hotkey.starts == 2)
    #expect(fixture.announced == [failure])
    fixture.setting.dismissProblem()
    #expect(fixture.setting.problem == nil)

    fixture.hotkey.fails = true
    fixture.becomeActive()
    #expect(fixture.setting.problem == failure)
    fixture.hotkey.fails = false
    fixture.becomeActive()
    #expect(fixture.setting.problem == nil)
    #expect(fixture.hotkey.chords == [cmdK, cmdShiftP])
}

/// A start that failed isn't tried again, or logged again, at another setting's change; a change
/// of Open Quickly's chords tries it again, and turning the setting off clears the failure.
@MainActor @Test func aFailedStartWaitsForItsOwnSettingsAndClearsWhenOff() {
    let fixture = Fixture(trust: StubAccessibilityTrust(isTrusted: true))
    fixture.hotkey.fails = true
    fixture.model.setUsesDialogPalette(true)
    #expect(fixture.hotkey.starts == 1)

    fixture.settings.showHidden = true
    #expect(fixture.hotkey.starts == 1)
    #expect(fixture.logs.count == 1)

    fixture.settings.shortcuts = [
        WindowCommands.showPalette.id: ShortcutOverride(primary: .chord(ctrlOptCmdJ))
    ]
    #expect(fixture.hotkey.starts == 2)

    fixture.model.setUsesDialogPalette(false)
    #expect(fixture.setting.problem == nil)
    #expect(fixture.hotkey.starts == 2)
}

/// With both of Open Quickly's chords removed there's nothing to watch for: the hotkey stops,
/// and starts again when a chord comes back.
@MainActor @Test func noChordForOpenQuicklyStopsTheHotkey() {
    let fixture = Fixture(trust: StubAccessibilityTrust(isTrusted: true), isOn: true)
    #expect(fixture.hotkey.chords == [cmdK, cmdShiftP])

    fixture.settings.shortcuts = [
        WindowCommands.showPalette.id: ShortcutOverride(primary: .removed, alternate: .removed)
    ]

    #expect(fixture.hotkey.chords == nil)
    #expect(fixture.hotkey.starts == 1)
    #expect(fixture.model.dialogPaletteTitle == "Use Open Quickly in Open and Save dialogs")
    fixture.becomeActive()
    #expect(fixture.hotkey.starts == 1)

    fixture.settings.shortcuts = [:]
    #expect(fixture.hotkey.chords == [cmdK, cmdShiftP])
}

/// Run outside its app bundle, Searcher can't be granted access: the checkbox is off and
/// disabled and says why, even with the setting on in the config file, and nothing starts.
@MainActor @Test func outsideTheAppBundleTheDialogPaletteIsOff() {
    let fixture = Fixture(
        trust: StubAccessibilityTrust(isTrusted: true, isAvailable: false), isOn: true)
    let model = fixture.model

    #expect(!model.usesDialogPalette)
    #expect(!model.canChangeDialogPalette)
    #expect(model.dialogPaletteNote == GeneralSettings.dialogPaletteUnavailableNote)
    #expect(!fixture.setting.needsTrust)
    fixture.becomeActive()
    #expect(fixture.hotkey.starts == 0)
}
