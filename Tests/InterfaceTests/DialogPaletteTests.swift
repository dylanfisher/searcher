import AppKit
import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

/// Stands in for the event tap, which watches the user's keys in every app: a test presses a
/// chord with `press`, as the tap would hand one typed over another app's dialog.
@MainActor
private final class StubHotkey: DialogHotkey {
    private(set) var chords: [KeyChord]?
    private var handler: (@MainActor (pid_t) -> Void)?

    func start(chords: [KeyChord], handler: @escaping @MainActor (pid_t) -> Void)
        throws(DialogHotkeyFailed)
    {
        self.chords = chords
        self.handler = handler
    }

    func stop() {
        chords = nil
        handler = nil
    }

    /// A chord typed over the dialog of the app with `pid`.
    func press(pid: pid_t) throws {
        let handler = try #require(handler, "the hotkey isn't started")
        handler(pid)
    }
}

/// Stands in for Accessibility, which steers another app's dialog: it records each move and
/// fails with `failure` when given one.
private struct StubDriver: DialogDriver {
    struct Call: Equatable, Sendable {
        let path: String
        let isFolder: Bool
        let pid: pid_t
    }

    let calls = EventLog<Call>()
    var failure: DialogGoFailed?

    func frontAppPID(by deadline: Double) throws(AccessibilityError) -> pid_t? { nil }

    func isDialogFocused(pid: pid_t, by deadline: Double) throws(AccessibilityError) -> Bool {
        false
    }

    @MainActor func go(to path: String, isFolder: Bool, pid: pid_t) async throws(DialogGoFailed) {
        calls.append(Call(path: path, isFolder: isFolder, pid: pid))
        if let failure { throw failure }
    }
}

/// The dialog's app, as the hotkey hands it over.
private let dialogPID: pid_t = 4242
private let cmdK = KeyChord("k", modifiers: .command)

/// The app's windows, never shown, with one open at `/root`, and their dialog palette with a
/// stub hotkey and driver, started on ⌘K. Its panel stays off screen, where it takes its keys in
/// code (docs/decisions/0091-test-windows-on-second-display.md). The favorites are a file and a
/// folder in `temporary`, and a path there where nothing is.
@MainActor
private final class Fixture {
    let temporary: TemporaryFolder
    let settings: Settings
    let windows: WorkspaceWindows
    let hotkey = StubHotkey()
    let driver: StubDriver
    let palette: DialogPalette
    var beeps = 0
    var logs: [String] = []

    init(failure: DialogGoFailed? = nil) async throws {
        temporary = try TemporaryFolder("DialogPaletteTests")
        settings = storedSettings(in: temporary)
        windows = WorkspaceWindows(
            service: ListingService(
                lister: StubLister([
                    "/root": [folder("docs"), folder("drafts"), file("a.txt")],
                    "/root/docs": [file("inside.txt")],
                ])
            ) { "Test Disk" },
            mountTable: MountTable(), systemActions: StubSystemActions(), settings: settings,
            folderSizes: nil, clipboard: MemoryClipboard(), store: nil)
        windows.showsWindows = false
        let pane = windows.open(at: Location(path: "/root")).workspace.selectedTab.focusedPane
        await settle { pane.state.isLoaded }
        var driver = StubDriver()
        driver.failure = failure
        self.driver = driver
        palette = windows.makeDialogPalette(hotkey: hotkey, driver: driver)
        try makeFolder(favoriteFolder)
        #expect(FileManager.default.createFile(atPath: favoriteFile, contents: Data()))
        settings.favorites = [favoriteFile, favoriteFolder, missingFavorite].map {
            Favorite(path: $0)
        }
        palette.showsPanel = false
        palette.beep = { [unowned self] in beeps += 1 }
        palette.log = { [unowned self] in logs.append($0) }
        try palette.start(chords: [cmdK])
    }

    var favoriteFile: String { temporary.url.appending(path: "notes.txt").path }
    var favoriteFolder: String { temporary.url.appending(path: "Projects").path }
    var missingFavorite: String { temporary.url.appending(path: "Gone").path }

    var panel: PaletteWindowController {
        get throws { try #require(palette.panel, "the dialog palette doesn't show") }
    }

    /// The panel's field's editor, which has the keys.
    var editor: NSTextView {
        get throws {
            let editor = try #require(try panel.window?.firstResponder as? NSTextView)
            #expect(editor.isFieldEditor)
            return editor
        }
    }

    /// The rows' items, best first.
    var items: [PaletteItem] {
        get throws { try panel.viewController.palette.results.map(\.item) }
    }

    /// Replaces the field's text with `query`, as typing would, and waits until the first row is
    /// titled `first`.
    func type(_ query: String, first: String) async throws {
        let editor = try editor
        editor.insertText(
            query, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        let content = try panel.viewController
        await settle {
            content.shownQuery == query && content.palette.results.first?.item.title == first
        }
    }

    func pressReturn() throws {
        try editor.keyDown(with: try keyEvent("\r", keyCode: 36))
    }
}

/// The chord over a dialog shows the panel with the dialog's rows; a typed path and Return
/// close it and move the dialog to the folder chosen.
@MainActor @Test func aChordOverADialogListsFoldersAndReturnMovesTheDialog() async throws {
    let fixture = try await Fixture()
    #expect(fixture.hotkey.chords == [cmdK])
    #expect(fixture.palette.panel == nil)

    try fixture.hotkey.press(pid: dialogPID)

    let panel = try fixture.panel
    #expect(panel.viewController.field.placeholderString == "Go to a folder in the dialog")
    #expect(panel.window?.accessibilityLabel() == "Go to in Dialog")
    await settle { (try? fixture.items.isEmpty) == false }
    let items = try fixture.items
    // The open pane's folder and the favorites, and no command or saved workspace.
    #expect(items.contains { $0.id == .folder(path: "/root") })
    #expect(items.contains { $0.id == .folder(path: fixture.favoriteFile) })
    #expect(items.contains { $0.id == .folder(path: fixture.favoriteFolder) })
    #expect(items.allSatisfy { $0.kind == .folder })

    try await fixture.type("/root/do", first: "/root/docs")
    try fixture.pressReturn()

    #expect(fixture.palette.panel == nil)
    #expect(await fixture.driver.calls.wait { !$0.isEmpty })
    #expect(
        fixture.driver.calls.all == [
            StubDriver.Call(path: "/root/docs", isFolder: true, pid: dialogPID)
        ])
    #expect(fixture.beeps == 0)
}

/// A favorite is found on the disk off the main thread: a file moves the dialog to its folder
/// with it selected, and a folder into itself.
@MainActor @Test func aFavoriteFileOrFolderMovesTheDialogAsWhatItIs() async throws {
    for (name, isFolder) in [("notes.txt", false), ("Projects", true)] {
        let fixture = try await Fixture()
        try fixture.hotkey.press(pid: dialogPID)
        let path = isFolder ? fixture.favoriteFolder : fixture.favoriteFile
        try await fixture.type(name, first: path)

        try fixture.pressReturn()

        #expect(await fixture.driver.calls.wait { !$0.isEmpty })
        #expect(
            fixture.driver.calls.all == [
                StubDriver.Call(path: path, isFolder: isFolder, pid: dialogPID)
            ], "\(name)")
    }
}

@MainActor @Test func aFavoriteThatIsGoneBeepsAndMovesNothing() async throws {
    let fixture = try await Fixture()
    try fixture.hotkey.press(pid: dialogPID)
    try await fixture.type("Gone", first: fixture.missingFavorite)

    try fixture.pressReturn()

    await settle { fixture.beeps == 1 }
    #expect(fixture.logs.count == 1)
    #expect(fixture.driver.calls.all.isEmpty)
}

@MainActor @Test func escClosesThePanelWithoutMovingTheDialog() async throws {
    let fixture = try await Fixture()
    try fixture.hotkey.press(pid: dialogPID)

    try fixture.editor.keyDown(with: try keyEvent("\u{1B}", keyCode: 53))

    #expect(fixture.palette.panel == nil)
    #expect(fixture.driver.calls.all.isEmpty)
    #expect(fixture.beeps == 0)
}

/// The hotkey sees the chord first while the panel shows, since the dialog's app is still the
/// active one: the chord closes the panel, and the next one shows it again. With the keys in the
/// panel, the chord closes it as a key equivalent.
@MainActor @Test func theChordAgainClosesThePanel() async throws {
    let fixture = try await Fixture()
    try fixture.hotkey.press(pid: dialogPID)
    let first = try fixture.panel

    try fixture.hotkey.press(pid: dialogPID)

    #expect(fixture.palette.panel == nil)
    #expect(first.window?.isVisible != true)

    try fixture.hotkey.press(pid: dialogPID)
    let panel = try #require(try fixture.panel.window)
    #expect(panel.performKeyEquivalent(with: try keyEvent("k", modifiers: .command)))
    #expect(fixture.palette.panel == nil)
    #expect(fixture.driver.calls.all.isEmpty)
}

@MainActor @Test func aMoveThatFailsBeepsAndLogsTheStep() async throws {
    let failure = DialogGoFailed(step: .pressReturn, reason: .notFrontmost)
    let fixture = try await Fixture(failure: failure)
    try fixture.hotkey.press(pid: dialogPID)
    try await fixture.type("/root/do", first: "/root/docs")

    try fixture.pressReturn()

    await settle { fixture.beeps == 1 }
    #expect(fixture.logs == [failure.description])
    #expect(fixture.driver.calls.all.count == 1)
}

/// The panel takes the keys without making Searcher the active app, so the dialog's app keeps
/// them once it closes, and it doesn't hide because another app is active.
@MainActor @Test func thePanelTakesTheKeysWithoutActivatingSearcher() async throws {
    let fixture = try await Fixture()
    try fixture.hotkey.press(pid: dialogPID)
    let panel = try #require(try fixture.panel.window as? NSPanel)

    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(!panel.hidesOnDeactivate)
    #expect(panel.level >= .modalPanel)
}

@MainActor @Test func stopClosesThePanelAndStopsTheHotkey() async throws {
    let fixture = try await Fixture()
    try fixture.hotkey.press(pid: dialogPID)

    fixture.palette.stop()

    #expect(fixture.palette.panel == nil)
    #expect(fixture.hotkey.chords == nil)
}

/// Choosing a row moves the dialog only; it counts no visit for the palette.
@MainActor @Test func choosingARowCountsNoVisit() async throws {
    let fixture = try await Fixture()
    let before = fixture.windows.folderVisits.history
    try fixture.hotkey.press(pid: dialogPID)
    try await fixture.type("/root/do", first: "/root/docs")

    try fixture.pressReturn()

    #expect(await fixture.driver.calls.wait { !$0.isEmpty })
    #expect(fixture.windows.folderVisits.history == before)
}
