import AppKit
import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

// The commands on a list's tree, through a real window: its pane and list over a real temporary
// folder, the table's commands with the window's context, and the app's queue, whose trash
// records the paths it is given and leaves them where they are (0148-list-tree.md). The tree is
// expanded through `Pane.expand`.

/// The paths a queue's trash was given, in order.
private final class TrashedPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []

    func add(_ path: String) {
        lock.withLock { paths.append(path) }
    }

    var all: [String] { lock.withLock { paths } }
}

/// A window at a temporary folder holding `a.txt`, `docs` with `inner.txt` and `zeta.txt`, and
/// `other.txt`, its list pane with `docs` expanded: `a.txt`, `docs`, `inner.txt`, `zeta.txt`,
/// `other.txt`. Split right, so Copy and Move to Other Pane have a pane to go to.
@MainActor
private struct TreeWindow {
    let folder: TemporaryFolder
    let pane: Pane
    let trashed = TrashedPaths()
    let controller: BrowserWindowController
    let paneController: PaneViewController

    init() async throws {
        folder = try TemporaryFolder("ListTreeCommandsTests")
        let docs = folder.url.appending(path: "docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
        for path in ["a.txt", "docs/inner.txt", "docs/zeta.txt", "other.txt"] {
            try Data(path.utf8).write(to: folder.url.appending(path: path))
        }
        let settings = untouchedSettings()
        let pane = Pane(
            location: Location(path: folder.url.path), service: ListingService(),
            systemActions: StubSystemActions(), settings: settings, isFocused: true)
        self.pane = pane
        var fileSystem = FileOperationQueue.FileSystem.real
        let trashed = trashed
        fileSystem.trash = { path in
            trashed.add(path)
            return URL(fileURLWithPath: "/stub-trash/" + path)
        }
        let queue = FileOperationQueue(
            fileSystem: fileSystem, prompts: .unexpected, clock: ContinuousClock()
        ) { _ in }
        var made: [PaneViewController] = []
        let tab = Tab(pane: pane)
        controller = BrowserWindowController(
            workspace: Workspace(tab: tab), workspaces: WorkspaceList(),
            favorites: Favorites(settings: settings),
            volumes: StubSidebarVolumes([]).list(), settings: settings, fileOperations: queue,
            clipboard: CutState(clipboard: MemoryClipboard()),
            takePaneController: { _, pane in
                let controller = PaneViewController(
                    pane: pane, iconCache: TypeIconCache { _ in NSImage() }, formatter: .init(),
                    tableView: ListingTableView(), monitorsFolders: false)
                made.append(controller)
                return controller
            })
        let window = try #require(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        paneController = try #require(made.first)
        paneController.listingViewController.tableView.registry = try AppCommands.registry()
        await settle { pane.state.isLoaded }
        let first = tab.layout.focused
        _ = try #require(tab.split(.horizontal, in: Rect(x: 0, y: 0, width: 1200, height: 800)))
        tab.focus(first, recordingAs: nil)
        window.contentView?.layoutSubtreeIfNeeded()
        pane.expand("docs")
        await settle { pane.listTree?.count == 5 }
    }

    var table: ListingTableView { paneController.listingViewController.tableView }

    var docs: Pane {
        get throws { try #require(pane.listTree?.branch(named: "docs", in: pane)).pane }
    }

    func path(_ name: String) -> String { folder.url.appending(path: name).path }

    /// The commands the table would run now, as their menu items show them.
    var enabledCommands: Set<CommandID> {
        Set(AppCommands.bindings.map(\.command.id).filter { table.canRunCommand($0) })
    }
}

@MainActor
private func selectAlone(_ names: String..., in pane: Pane) {
    pane.select(
        Selection(Set(names.map(ExactName.init)), cursor: names.last.map(ExactName.init)))
}

/// Shift-↓ across a folder's last row selects in two folders; every command on for two rows of
/// one folder is on for them, and those that take the selection take each item's own path, in
/// the order the list shows them. Rename takes one item, so it is off for two in either case.
@MainActor @Test func shiftDownAcrossABorderTurnsOnEveryCommandOnTheSelection() async throws {
    let window = try await TreeWindow()
    let docs = try window.docs
    selectAlone("inner.txt", "zeta.txt", in: docs)
    let inOneFolder = window.enabledCommands
    selectAlone("zeta.txt", in: docs)

    window.table.run(SelectionCommands.extendDown.id)

    #expect(docs.selectedEntries.map(\.name) == ["zeta.txt"])
    #expect(window.pane.selectedEntries.map(\.name) == ["other.txt"])
    #expect(window.pane.listTree?.selectionPane == nil)
    // Undo Selection is on only here, for the steps the two selections made.
    #expect(
        window.enabledCommands.subtracting([SelectionCommands.undoSelection.id])
            == inOneFolder.subtracting([SelectionCommands.undoSelection.id]))
    #expect(!window.table.canRunCommand(FileCommands.rename.id))
    let paths = [window.path("docs/zeta.txt"), window.path("other.txt")]
    #expect(ClipboardCommands.selectedURLs(in: window.pane, outermost: true)?.map(\.path) == paths)
    #expect(FileCommands.selectedPaths(in: window.pane, outermost: true) == paths)
}

/// Undo Selection after a Shift-↓ across a folder's last row puts back the nested row alone,
/// and the table highlights it; Redo Selection puts back both rows (0077-selection-history.md).
@MainActor @Test func undoSelectionAfterAShiftDownAcrossLevelsInTheWindow() async throws {
    let window = try await TreeWindow()
    let docs = try window.docs
    let list = window.paneController.listingViewController
    selectAlone("zeta.txt", in: docs)
    window.table.run(SelectionCommands.extendDown.id)
    await settle { window.table.selectedRowIndexes == [3, 4] }

    #expect(window.table.canRunCommand(SelectionCommands.undoSelection.id))
    window.table.run(SelectionCommands.undoSelection.id)

    await settle { window.table.selectedRowIndexes == [3] }
    #expect(docs.selectedEntries.map(\.name) == ["zeta.txt"])
    #expect(window.pane.selection.isEmpty)
    #expect(list.item(atRow: 3)?.entry.name == "zeta.txt")
    window.table.run(SelectionCommands.redoSelection.id)
    await settle { window.table.selectedRowIndexes == [3, 4] }
    #expect(window.pane.selectedEntries.map(\.name) == ["other.txt"])
}

@MainActor @Test func downFromAFoldersLastChildInTheWindowLandsOnTheParentsNextRow()
    async throws
{
    let window = try await TreeWindow()
    let docs = try window.docs
    selectAlone("zeta.txt", in: docs)

    window.table.run(SelectionCommands.selectNext.id)

    #expect(window.pane.selectedEntries.map(\.name) == ["other.txt"])
    #expect(docs.selection.isEmpty)
}

@MainActor @Test func trashOnOneNestedFileQueuesThatFilesPath() async throws {
    let window = try await TreeWindow()
    selectAlone("inner.txt", in: try window.docs)
    #expect(window.table.canRunCommand(FileCommands.moveToTrash.id))

    window.table.run(FileCommands.moveToTrash.id)

    await settle { !window.trashed.all.isEmpty }
    #expect(window.trashed.all == [window.path("docs/inner.txt")])
}

@MainActor @Test func newFolderWithANestedRowSelectedMakesItInTheListsFolder() async throws {
    let window = try await TreeWindow()
    selectAlone("inner.txt", in: try window.docs)

    window.table.run(FileCommands.newFolder.id)

    await settle { exists(window.path("untitled folder")) }
    #expect(!exists(window.path("docs/untitled folder")))
}

/// Rename is on for a row of an expanded folder, and opens the name field over that row, in
/// its own folder's pane (ListTreeViewTests renames through it).
@MainActor @Test func renameOpensTheFieldOnARowOfAnExpandedFolder() async throws {
    let window = try await TreeWindow()
    selectAlone("inner.txt", in: try window.docs)

    #expect(window.table.canRunCommand(FileCommands.rename.id))
    window.table.run(FileCommands.rename.id)

    let rename = window.paneController.listingViewController.renameField
    #expect(rename.isEditing)
    #expect(rename.field.stringValue == "inner.txt")
}

/// Shift-↓ across a border and Shift-↑ back leaves the selection in one folder again, and a
/// command acts on that folder's rows.
@MainActor @Test func shrinkingASelectionBackIntoOneFolderTurnsItsCommandsOnAgain() async throws {
    let window = try await TreeWindow()
    let docs = try window.docs
    selectAlone("zeta.txt", in: docs)
    window.table.run(SelectionCommands.extendDown.id)
    #expect(window.pane.listTree?.selectionPane == nil)

    window.table.run(SelectionCommands.extendUp.id)

    #expect(window.pane.listTree?.selectionPane === docs)
    #expect(window.pane.selectedEntries.isEmpty)
    #expect(window.table.canRunCommand(FileCommands.moveToTrash.id))
    window.table.run(FileCommands.moveToTrash.id)
    await settle { !window.trashed.all.isEmpty }
    #expect(window.trashed.all == [window.path("docs/zeta.txt")])
}
