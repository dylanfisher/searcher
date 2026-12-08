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
// records the paths it is given and leaves them where they are (0148-list-tree.md). Nothing
// shows the tree yet (TV.4), so the tree is expanded through `Pane.expand`.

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

/// Shift-↓ across a folder's last row selects in two folders; every command that acts on the
/// selection is off for it. The commands still on are exactly those on with nothing selected,
/// less the ones on then that take the selection when there is one (Copy Path, Reveal in
/// Finder and Get Info act on the folder, Open on nothing), so a command that takes the
/// selection and misses the gate fails here.
@MainActor @Test func shiftDownAcrossABorderTurnsOffEveryCommandOnTheSelection() async throws {
    let window = try await TreeWindow()
    let docs = try window.docs
    window.pane.select(Selection())
    let withNothing = window.enabledCommands
    selectAlone("inner.txt", "zeta.txt", in: docs)
    let inOneFolder = window.enabledCommands
    selectAlone("zeta.txt", in: docs)

    window.table.run(SelectionCommands.extendDown.id)

    #expect(docs.selectedEntries.map(\.name) == ["zeta.txt"])
    #expect(window.pane.selectedEntries.map(\.name) == ["other.txt"])
    #expect(window.pane.selectsAcrossFolders)
    let acrossFolders = window.enabledCommands
    let onWithNothing: Set = [
        SystemCommands.copyPath.id, SystemCommands.revealInFinder.id, SystemCommands.getInfo.id,
        NavigationCommands.open.id,
    ]
    #expect(acrossFolders == withNothing.subtracting(onWithNothing))
    let gated = Set<CommandID>(
        [
            ClipboardCommands.copy.id, ClipboardCommands.cut.id, FileCommands.moveToTrash.id,
            FileCommands.duplicate.id, FileCommands.compress.id,
            FileCommands.copyToOtherPane.id, FileCommands.moveToOtherPane.id,
        ]
    ).union(onWithNothing).union(TagCommands.commands.map(\.command.id))
    #expect(gated.isSubset(of: inOneFolder))
    // The list pane holds one row of the selection, which Rename would otherwise take.
    #expect(!window.table.canRunCommand(FileCommands.rename.id))
    #expect(ClipboardCommands.selectedURLs(in: window.pane) == nil)
    #expect(FileCommands.selectedPaths(in: window.pane) == nil)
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
    #expect(window.pane.selectsAcrossFolders)

    window.table.run(SelectionCommands.extendUp.id)

    #expect(!window.pane.selectsAcrossFolders)
    #expect(window.pane.selectedEntries.isEmpty)
    #expect(window.table.canRunCommand(FileCommands.moveToTrash.id))
    window.table.run(FileCommands.moveToTrash.id)
    await settle { !window.trashed.all.isEmpty }
    #expect(window.trashed.all == [window.path("docs/zeta.txt")])
}
