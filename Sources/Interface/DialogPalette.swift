import AppKit
import Base
import Browser
import os

/// The ⌘K panel over another app's Open or Save dialog: the palette with the visited folders,
/// the open panes' folders, a typed path's folders and the sidebar's favorites, and nothing else.
/// Choosing a row closes the panel and moves the dialog there through `DialogDriver`; the user
/// then presses Open or Save. A move that fails beeps and logs the step it stopped at. Nothing it
/// does counts a visit (docs/decisions/0142-dialog-palette.md).
///
/// It watches for its chords only between `start` and `stop`. The chords come to the hotkey
/// first while the panel shows, since the dialog's app is still the active one, so a chord
/// closes a panel that shows and opens one that doesn't.
@MainActor
public final class DialogPalette {
    static let label = "Go to in Dialog"
    static let placeholder = "Go to a folder in the dialog"

    private let hotkey: any DialogHotkey
    private let driver: any DialogDriver
    private let settings: Settings
    private let folderVisits: FolderVisits
    private let workspaces: WorkspaceList
    private let service: ListingService
    /// The chords `start` was given, which also close the panel when it has them as keys.
    private var chords: [KeyChord] = []
    /// The panel while it shows.
    private(set) var panel: PaletteWindowController?
    /// Whether the panel is put on screen. Tests turn it off: on screen it would take the keys
    /// the user types, wherever they are.
    var showsPanel = true
    /// The screen the panel shows on over the dialog of the app with a pid: the dialog's.
    var screen: @MainActor (pid_t) -> NSScreen? = DialogScreen.screen(of:)
    /// Signals a move that failed. Tests replace it.
    var beep: @MainActor () -> Void = { NSSound.beep() }
    /// Says why a move failed. The message names no path.
    var log: @MainActor (String) -> Void = { message in
        Logger(category: .keys).error("\(message, privacy: .public)")
    }

    /// A palette over the windows' `workspaces` and `folderVisits`, the favorites in `settings`,
    /// and typed paths listed by `service`, opened by `hotkey`'s chords, that moves dialogs
    /// through `driver`.
    init(
        settings: Settings, folderVisits: FolderVisits, workspaces: WorkspaceList,
        service: ListingService, hotkey: any DialogHotkey, driver: any DialogDriver
    ) {
        self.settings = settings
        self.folderVisits = folderVisits
        self.workspaces = workspaces
        self.service = service
        self.hotkey = hotkey
        self.driver = driver
    }

    /// Starts watching for `chords`, Open Quickly's as the user's shortcuts give them, replacing
    /// any watched before. Throws when macOS makes no event tap, as without Accessibility access.
    public func start(chords: [KeyChord]) throws(DialogHotkeyFailed) {
        try hotkey.start(chords: chords) { [weak self] pid in self?.toggle(over: pid) }
        self.chords = chords
    }

    /// Stops watching for the chords, and closes the panel if it shows.
    public func stop() {
        hotkey.stop()
        chords = []
        panel?.close()
    }

    /// Closes the panel if it shows, else shows it over the dialog of the app with `pid`.
    private func toggle(over pid: pid_t) {
        if let panel {
            panel.close()
            return
        }
        show(over: pid)
    }

    private func show(over pid: pid_t) {
        let open: @MainActor @Sendable (Location) -> Void = { [weak self] location in
            self?.go(to: location.folderPath, isFolder: true, pid: pid)
        }
        let openFavorite: @MainActor @Sendable (Location) -> Void = { [weak self] location in
            self?.goToFavorite(at: location.folderPath, pid: pid)
        }
        let visits = folderVisits
        let history: @MainActor () -> FolderHistory = { visits.history }
        let settings = settings
        let home = settings.home
        let sources: [any PaletteSource] = [
            FolderSource(history: history, workspaces: workspaces, open: open, home: home),
            PathSource(service: service, history: history, open: open, home: home),
            FavoriteSource(favorites: { settings.favorites }, open: openFavorite, home: home),
        ]
        let controller = PaletteWindowController(
            palette: Palette(sources: sources), settings: settings, label: Self.label,
            placeholder: Self.placeholder, nonactivating: true)
        controller.closingChords = { [weak self] in Set(self?.chords ?? []) }
        controller.onClose = { [weak self, weak controller] in
            guard let self, panel === controller else { return }
            panel = nil
        }
        panel = controller
        guard let screen = screen(pid) ?? NSScreen.screens.first else {
            preconditionFailure("there is no screen to show the dialog palette on")
        }
        controller.show(on: screen, ordersIn: showsPanel)
    }

    /// Finds the favorite at `path` off the main thread, as the sidebar does before it opens
    /// one, and moves the dialog to where it is: to a folder, or to a file's folder with the
    /// file selected. A package is a file, as the sidebar opens it.
    private func goToFavorite(at path: String, pid: pid_t) {
        let favorite = settings.favorites.first { $0.path == path } ?? Favorite(path: path)
        Task { [weak self] in
            let resolution = await BlockingCallThread.run { Favorite.resolve(favorite) }
            guard let self else { return }
            let found = resolution.favorite.path
            switch resolution.state {
            case .folder: go(to: found, isFolder: true, pid: pid)
            case .file: go(to: found, isFolder: false, pid: pid)
            case .missing, .unknown:
                failed("The favorite chosen in the dialog palette wasn't found")
            }
        }
    }

    private func go(to path: String, isFolder: Bool, pid: pid_t) {
        let driver = driver
        let home = settings.home
        Task { [weak self] in
            do throws(DialogGoFailed) {
                try await driver.go(to: path, isFolder: isFolder, home: home, pid: pid)
            } catch {
                self?.failed(error.description)
            }
        }
    }

    private func failed(_ message: String) {
        beep()
        log(message)
    }
}
