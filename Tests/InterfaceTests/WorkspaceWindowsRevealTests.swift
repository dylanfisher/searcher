import AppKit
import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

// Another app's Show in Finder, with Searcher as the file viewer, shows each item selected in its
// folder (docs/decisions/0137-default-file-viewer.md).

/// A folder on disk holding `a.txt`, `b.txt`, `c.txt`, `docs/inside.txt` and an empty
/// `other`, and windows over the real listing service that are never shown. Reveals use the
/// current window unless `currentWindow` is false
/// (docs/decisions/0143-reveal-in-current-window.md).
@MainActor
private struct RevealFixture {
    let folder: TemporaryFolder
    let settings: Settings
    let windows: WorkspaceWindows

    init(currentWindow: Bool = true) throws {
        folder = try TemporaryFolder("WorkspaceWindowsRevealTests")
        let root = folder.url.path
        for subfolder in ["docs", "other"] {
            try FileManager.default.createDirectory(
                atPath: root + "/" + subfolder, withIntermediateDirectories: false)
        }
        for name in ["a.txt", "b.txt", "c.txt", "docs/inside.txt"] {
            try Data(name.utf8).write(to: URL(fileURLWithPath: root + "/" + name))
        }
        settings = untouchedSettings()
        settings.revealsInCurrentWindow = currentWindow
        windows = WorkspaceWindows(
            service: ListingService(), mountTable: MountTable(),
            systemActions: StubSystemActions(), settings: settings, folderSizes: nil,
            clipboard: MemoryClipboard(), store: nil)
        windows.showsWindows = false
    }

    var root: String { folder.url.path }

    /// The URL of `relative` under the folder, as an open event names it.
    func url(_ relative: String, isFolder: Bool = false) -> URL {
        URL(fileURLWithPath: root + "/" + relative, isDirectory: isFolder)
    }

    /// The window whose focused pane is at `path`.
    func controller(at path: String) throws -> BrowserWindowController {
        try #require(
            windows.controllers.first {
                $0.workspace.selectedTab.focusedPane.location == Location(path: path)
            })
    }

    /// The names selected in `controller`'s focused pane, once its folder is listed in full and
    /// its selection settled, sorted.
    func selectedNames(in controller: BrowserWindowController) async -> [String] {
        await selectedNames(in: controller.workspace.selectedTab.focusedPane)
    }

    /// The names selected in `pane`, as `selectedNames(in:)` reads a window's.
    func selectedNames(in pane: Pane) async -> [String] {
        let pane = pane.commandPane
        await settle {
            pane.state.isLoaded && pane.state.listing?.count ?? 0 > 0 && pane.selection.isSettled
                && !pane.selectedEntries.isEmpty
        }
        return pane.selectedEntries.map(\.name).sorted()
    }

    /// Opens a window at `relative` under the folder and waits for its listing.
    @discardableResult
    func open(_ relative: String) async -> BrowserWindowController {
        let controller = windows.open(at: Location(path: root + "/" + relative))
        let pane = controller.workspace.selectedTab.focusedPane
        await settle { pane.state.isLoaded }
        return controller
    }

    func stop() {
        for controller in windows.controllers {
            for tab in controller.workspace.tabs {
                tab.focusedPane.monitor?.stop()
            }
        }
    }
}

/// Items in one folder share a window with all of them selected, a folder among them selected
/// rather than opened; an item in another folder gets a window of its own, in front.
@MainActor @Test func aRevealSelectsItsItemsInAWindowPerFolder() async throws {
    let fixture = try RevealFixture(currentWindow: false)
    defer { fixture.stop() }

    fixture.windows.reveal([
        fixture.url("a.txt"), fixture.url("docs/inside.txt"),
        fixture.url("docs", isFolder: true), fixture.url("c.txt"),
    ])

    #expect(fixture.windows.controllers.count == 2)
    let root = try fixture.controller(at: fixture.root)
    let docs = try fixture.controller(at: fixture.root + "/docs")
    #expect(await fixture.selectedNames(in: root) == ["a.txt", "c.txt", "docs"])
    #expect(await fixture.selectedNames(in: docs) == ["inside.txt"])
    #expect(fixture.windows.list.workspaces.count == 2)
}

/// A window already showing the folder is brought to the front and selects the items, and no
/// window opens.
@MainActor @Test func aRevealReusesAWindowShowingTheFolder() async throws {
    let fixture = try RevealFixture()
    defer { fixture.stop() }
    let shown = fixture.windows.open(at: Location(path: fixture.root))
    let pane = shown.workspace.selectedTab.focusedPane
    await settle { pane.state.isLoaded }
    let current = fixture.windows.open(at: Location(path: fixture.root + "/docs"))
    #expect(fixture.windows.list.workspaces.first !== shown.workspace)
    #expect(fixture.settings.revealsInCurrentWindow)

    fixture.windows.reveal([fixture.url("b.txt"), fixture.url("c.txt")])

    #expect(fixture.windows.controllers.count == 2)
    #expect(fixture.windows.list.workspaces.first === shown.workspace)
    #expect(await fixture.selectedNames(in: shown) == ["b.txt", "c.txt"])
    // With the setting on, the current window isn't moved either.
    #expect(current.workspace.tabs.count == 1)
    #expect(
        current.workspace.selectedTab.focusedPane.location
            == Location(path: fixture.root + "/docs"))
}

/// A reveal that comes while the last session is read waits for the restore, then opens in
/// front; with nothing restored, its window is the one the restore hands back, in place of the
/// home window.
@MainActor @Test func aRevealDuringTheRestoreWaitsForIt() async throws {
    let fixture = try RevealFixture()
    defer { fixture.stop() }
    fixture.windows.holdSavesUntilRestore()

    fixture.windows.reveal([fixture.url("b.txt")])
    #expect(fixture.windows.controllers.isEmpty)

    let key = await fixture.windows.restore(
        WorkspaceStore.Contents(session: nil, workspaces: [:], snapshots: [:]))

    let opened = try fixture.controller(at: fixture.root)
    #expect(key === opened)
    #expect(await fixture.selectedNames(in: opened) == ["b.txt"])
}

/// With the setting on, a reveal moves the focused pane of the most recently active window to
/// the item's folder, as a step Back returns from, and opens no window.
@MainActor @Test func aRevealMovesTheCurrentWindowsFocusedPane() async throws {
    let fixture = try RevealFixture()
    defer { fixture.stop() }
    let older = await fixture.open("docs")
    let current = await fixture.open("other")
    let pane = current.workspace.selectedTab.focusedPane

    let front = fixture.windows.reveal([fixture.url("b.txt")])

    #expect(front === current)
    #expect(fixture.windows.controllers.count == 2)
    #expect(fixture.windows.list.workspaces.first === current.workspace)
    #expect(pane.location == Location(path: fixture.root))
    #expect(await fixture.selectedNames(in: current) == ["b.txt"])
    #expect(
        older.workspace.selectedTab.focusedPane.location == Location(path: fixture.root + "/docs"))
    #expect(pane.canGoBack)
    pane.goBack()
    #expect(pane.location == Location(path: fixture.root + "/other"))
}

/// With the setting off, the same reveal opens a window at the folder and leaves the others.
@MainActor @Test func withTheSettingOffARevealOpensAWindow() async throws {
    let fixture = try RevealFixture(currentWindow: false)
    defer { fixture.stop() }
    await fixture.open("docs")
    let current = await fixture.open("other")

    let front = try #require(fixture.windows.reveal([fixture.url("b.txt")]))

    #expect(fixture.windows.controllers.count == 3)
    #expect(front !== current)
    #expect(
        current.workspace.selectedTab.focusedPane.location
            == Location(path: fixture.root + "/other"))
    #expect(await fixture.selectedNames(in: front) == ["b.txt"])
}

/// A minimized window isn't moved: with no other window, the reveal opens one.
@MainActor @Test func aRevealSkipsAMinimizedWindow() async throws {
    let fixture = try RevealFixture()
    defer { fixture.stop() }
    let minimized = await fixture.open("other")
    fixture.windows.windowIsMinimized = { $0 === minimized.window }

    let front = try #require(fixture.windows.reveal([fixture.url("b.txt")]))

    #expect(fixture.windows.controllers.count == 2)
    #expect(front !== minimized)
    #expect(
        minimized.workspace.selectedTab.focusedPane.location
            == Location(path: fixture.root + "/other"))
    #expect(await fixture.selectedNames(in: front) == ["b.txt"])
}

/// A reveal naming items in two folders shows the first in the current window's focused pane
/// and the second in a new tab of that window, which is selected.
@MainActor @Test func aTwoFolderRevealAddsATabToTheCurrentWindow() async throws {
    let fixture = try RevealFixture()
    defer { fixture.stop() }
    let current = await fixture.open("other")

    fixture.windows.reveal([fixture.url("a.txt"), fixture.url("docs/inside.txt")])

    #expect(fixture.windows.controllers.count == 1)
    let tabs = current.workspace.tabs
    try #require(tabs.count == 2)
    #expect(tabs[0].focusedPane.location == Location(path: fixture.root))
    #expect(tabs[1].focusedPane.location == Location(path: fixture.root + "/docs"))
    #expect(current.workspace.selectedTab === tabs[1])
    #expect(await fixture.selectedNames(in: tabs[0].focusedPane) == ["a.txt"])
    #expect(await fixture.selectedNames(in: tabs[1].focusedPane) == ["inside.txt"])
}

/// A reveal that comes during the restore waits for it, then moves the restored key window's
/// focused pane.
@MainActor @Test func aRevealDuringTheRestoreUsesTheRestoredKeyWindow() async throws {
    let fixture = try RevealFixture()
    defer { fixture.stop() }
    let saving = try RevealFixture()
    defer { saving.stop() }
    let back = await saving.open("docs")
    let key = await saving.open("other")
    let states = [back, key].map { $0.workspace.state(frame: Rect($0.requiredWindow.frame)) }
    let session = SessionState(workspaces: states.map(\.id), keyWindow: key.workspace.id)
    fixture.windows.holdSavesUntilRestore()

    fixture.windows.reveal([fixture.url("b.txt")])
    let front = try #require(
        await fixture.windows.restore(
            WorkspaceStore.Contents(
                session: session,
                workspaces: Dictionary(uniqueKeysWithValues: states.map { ($0.id, $0) }),
                snapshots: [:])))

    #expect(fixture.windows.controllers.count == 2)
    #expect(front.workspace.id == key.workspace.id)
    #expect(front.workspace.selectedTab.focusedPane.location == Location(path: fixture.root))
    #expect(await fixture.selectedNames(in: front) == ["b.txt"])
}

/// A folder the current pane already shows keeps it, though the reveal names another folder
/// first: that one opens in a new tab.
@MainActor @Test func aRevealKeepsTheCurrentPaneOnAFolderItShows() async throws {
    let fixture = try RevealFixture()
    defer { fixture.stop() }
    let current = await fixture.open("docs")

    fixture.windows.reveal([fixture.url("a.txt"), fixture.url("docs/inside.txt")])

    #expect(fixture.windows.controllers.count == 1)
    let tabs = current.workspace.tabs
    try #require(tabs.count == 2)
    #expect(tabs[0].focusedPane.location == Location(path: fixture.root + "/docs"))
    #expect(tabs[1].focusedPane.location == Location(path: fixture.root))
    #expect(!tabs[0].focusedPane.canGoBack)
    #expect(await fixture.selectedNames(in: tabs[0].focusedPane) == ["inside.txt"])
    #expect(await fixture.selectedNames(in: tabs[1].focusedPane) == ["a.txt"])
}

/// A minimized window that was active more recently is passed over for the window behind it.
@MainActor @Test func aRevealMovesTheWindowBehindAMinimizedOne() async throws {
    let fixture = try RevealFixture()
    defer { fixture.stop() }
    let eligible = await fixture.open("docs")
    let minimized = await fixture.open("other")
    fixture.windows.windowIsMinimized = { $0 === minimized.window }

    let front = fixture.windows.reveal([fixture.url("b.txt")])

    #expect(front === eligible)
    #expect(fixture.windows.controllers.count == 2)
    #expect(eligible.workspace.selectedTab.focusedPane.location == Location(path: fixture.root))
    #expect(await fixture.selectedNames(in: eligible) == ["b.txt"])
    #expect(
        minimized.workspace.selectedTab.focusedPane.location
            == Location(path: fixture.root + "/other"))
}

/// In column view the reveal starts the trail again at the folder, with the items selected in
/// its column.
@MainActor @Test func aRevealRebuildsTheCurrentPanesColumnTrail() async throws {
    let fixture = try RevealFixture()
    defer { fixture.stop() }
    let current = await fixture.open("other")
    let pane = current.workspace.selectedTab.focusedPane
    pane.setViewMode(.column)

    fixture.windows.reveal([fixture.url("b.txt")])

    let trail = try #require(pane.columnTrail)
    #expect(pane.location == Location(path: fixture.root))
    #expect(trail.columns.last?.pane.location == Location(path: fixture.root))
    #expect(await fixture.selectedNames(in: current) == ["b.txt"])
}
