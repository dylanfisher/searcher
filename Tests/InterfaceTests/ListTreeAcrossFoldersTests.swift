import AppKit
import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

// The commands on a selection spanning the folders of a list's tree, through a real window on
// a disk image: the real listing service, folder monitors, queue, Trash and undo history, so
// nothing reaches the user's own Trash (0148-list-tree.md).

/// A table that keeps the row and operation of its last `setDropRow`, which AppKit draws as the
/// drop highlight.
private final class DropRowTable: ListingTableView {
    private(set) var dropRow: (row: Int, operation: NSTableView.DropOperation)?

    override func setDropRow(_ row: Int, dropOperation: NSTableView.DropOperation) {
        dropRow = (row, dropOperation)
        super.setDropRow(row, dropOperation: dropOperation)
    }
}

/// The paths a queue's trash was given, in order.
private final class TrashedPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []

    func add(_ path: String) {
        lock.withLock { paths.append(path) }
    }

    var all: [String] { lock.withLock { paths } }
}

/// A window at a disk image holding `a.txt`, `docs` with `inner.txt`, `sub` holding
/// `deep.txt` and `zeta.txt`, and `other.txt`, its list pane focused with `docs` expanded:
/// `a.txt`, `docs`, `inner.txt`, `sub`, `zeta.txt`, `other.txt`. Every folder is watched; the
/// queue's operations go into the window's undo history; its trash keeps the paths it is given
/// and trashes them in the image's own Trash.
@MainActor
private struct TreeDisk {
    let root: String
    let pane: Pane
    let controller: BrowserWindowController
    let paneController: PaneViewController
    let queue: FileOperationQueue
    let trashed = TrashedPaths()
    let clipboard = MemoryClipboard()
    let systemActions = StubSystemActions()

    /// Over the disk image at `root`, attached as `device`.
    init(at root: String, device: String) async throws {
        self.root = root
        try makeFolder(root + "/docs")
        try makeFolder(root + "/docs/sub")
        for path in ["a.txt", "docs/inner.txt", "docs/sub/deep.txt", "docs/zeta.txt", "other.txt"] {
            try Data(path.utf8).write(to: URL(fileURLWithPath: root + "/" + path))
        }
        let settings = untouchedSettings()
        let pane = Pane(
            location: Location(path: root), service: ListingService(),
            systemActions: systemActions, settings: settings, isFocused: true)
        self.pane = pane
        let history = UndoHistory(log: { _ in })
        let (finished, feed) = AsyncStream.makeStream(of: FileOperationQueue.Snapshot.self)
        history.follow(finished)
        var fileSystem = FileOperationQueue.FileSystem.real
        let trash = fileSystem.trash
        let trashed = trashed
        fileSystem.trash = { path throws(FileOperationError) in
            trashed.add(path)
            return try trash(path)
        }
        queue = FileOperationQueue(
            fileSystem: fileSystem, prompts: .unexpected, clock: ContinuousClock(),
            onChange: { _ in }, onAnyFinish: { feed.yield($0) })
        let mounts = MountTable(read: {
            [
                VolumeIdentity(device: "/dev/disk3s1", mountPoint: "/", kind: .local),
                VolumeIdentity(device: device, mountPoint: root, kind: .local),
            ]
        })
        await settle { mounts.isRead }
        var made: [PaneViewController] = []
        controller = BrowserWindowController(
            workspace: Workspace(tab: Tab(pane: pane)), workspaces: WorkspaceList(),
            favorites: Favorites(settings: settings),
            volumes: StubSidebarVolumes([]).list(), settings: settings, fileOperations: queue,
            clipboard: CutState(clipboard: clipboard), mountTable: mounts,
            undoHistory: history,
            takePaneController: { _, pane in
                let controller = PaneViewController(
                    pane: pane, iconCache: .shared, formatter: .init(),
                    tableView: DropRowTable(), monitorsFolders: true)
                made.append(controller)
                return controller
            })
        let window = try #require(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        paneController = try #require(made.first)
        list.tableView.registry = try AppCommands.registry()
        // No real event is being handled: no modifier is held unless a test says so.
        list.currentModifierFlags = { [] }
        await settle { pane.state.isLoaded && pane.monitor != nil }
        pane.expand("docs")
        await settle { self.rows.count == 6 && (try? self.docs.monitor) != nil }
    }

    var list: ListingViewController { paneController.listingViewController }
    var table: DropRowTable {
        get throws { try #require(list.tableView as? DropRowTable) }
    }
    var tree: ListTree {
        get throws { try #require(pane.listTree) }
    }

    /// The expanded folder `docs`'s pane.
    var docs: Pane {
        get throws { try #require(pane.listTree?.branch(named: "docs", in: pane)).pane }
    }

    func path(_ name: String) -> String { root + "/" + name }

    /// The table's rows: each one's name and depth, as the list shows them.
    var rows: [Row] {
        (0..<list.tableView.numberOfRows).compactMap { row in
            list.item(atRow: row).map { Row(name: $0.entry.name, depth: $0.depth) }
        }
    }

    struct Row: Equatable {
        let name: String
        let depth: Int
    }

    /// The table row showing `name`, the first one of that name.
    func row(_ name: String) throws -> Int {
        try #require(rows.firstIndex { $0.name == name })
    }

    /// Selects the rows `names` show, in whichever folders, as a Cmd-click on each does, the
    /// cursor on the last.
    func select(_ names: String...) throws {
        let rows = try names.map(row)
        try tree.select(
            rows: IndexSet(rows), cursorRow: rows.last, keepsAnchor: false, as: .once)
    }

    func run(_ command: Command) throws {
        try table.run(command.id)
    }

    /// Stops every monitor before the image goes.
    func stop() {
        pane.monitor?.stop()
        for branch in pane.listTree?.branchPanes ?? [] { branch.monitor?.stop() }
    }
}

/// The settled names `pane` has selected; empty while the selection settles.
@MainActor
private func selectedNames(_ pane: Pane) -> Set<String> {
    guard pane.selection.isSettled, case .only(let names) = pane.selection.members else {
        return []
    }
    return Set(names.map(\.name))
}

@MainActor @Suite(.serialized) struct ListTreeAcrossFoldersTests {
    /// A root file and a nested file selected: Move to Trash trashes exactly those two, the
    /// cursor goes to the next row the list shows, and Undo brings both back.
    @Test func trashTakesARootAndANestedFileAndUndoBringsBothBack() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(at: image.mountPoint, device: try #require(image.device))
        try disk.select("a.txt", "inner.txt")

        try disk.run(FileCommands.moveToTrash)

        await settle {
            !exists(disk.path("a.txt")) && !exists(disk.path("docs/inner.txt"))
                && disk.rows.map(\.name) == ["docs", "sub", "zeta.txt", "other.txt"]
        }
        #expect(disk.trashed.all == [disk.path("a.txt"), disk.path("docs/inner.txt")])
        #expect(exists(disk.path("docs/zeta.txt")))
        #expect(exists(disk.path("other.txt")))
        // The row after the cursor's, `inner.txt`, is the folder `sub` in `docs`.
        await settle { (try? selectedNames(disk.docs)) == ["sub"] }
        #expect(disk.pane.selection.isEmpty)

        try disk.run(UndoCommands.undo)

        await settle { exists(disk.path("a.txt")) && exists(disk.path("docs/inner.txt")) }
        await settle { disk.rows.count == 6 }
        disk.stop()
        try await image.detach(force: true)
    }

    /// Copy puts every selected item's URL on the clipboard, each from its own folder, in the
    /// order the list shows them.
    @Test func copyWritesEveryItemsURL() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(at: image.mountPoint, device: try #require(image.device))
        try disk.select("a.txt", "zeta.txt", "other.txt")

        try disk.run(ClipboardCommands.copy)

        #expect(
            disk.clipboard.fileURLs().map(\.path) == [
                disk.path("a.txt"), disk.path("docs/zeta.txt"), disk.path("other.txt"),
            ])
        disk.stop()
        try await image.detach(force: true)
    }

    /// A folder and a file in it selected trash the folder alone, which holds the file; the
    /// cursor goes past the folder's rows, and Undo brings the folder back with the file.
    @Test func aFolderAndItsChildSelectedTrashOneItem() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(at: image.mountPoint, device: try #require(image.device))
        try disk.select("docs", "inner.txt")

        try disk.run(FileCommands.moveToTrash)

        await settle {
            !exists(disk.path("docs")) && disk.rows.map(\.name) == ["a.txt", "other.txt"]
        }
        #expect(disk.trashed.all == [disk.path("docs")])
        await settle { selectedNames(disk.pane) == ["other.txt"] }

        try disk.run(UndoCommands.undo)

        await settle { exists(disk.path("docs/inner.txt")) }
        disk.stop()
        try await image.detach(force: true)
    }

    /// A drop on a nested file goes into the expanded folder holding it, whose row the table
    /// highlights, and what it dropped is selected there.
    @Test func aDropOnANestedFileLandsInItsFolder() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(at: image.mountPoint, device: try #require(image.device))
        let source = try TemporaryFolder("ListTreeAcrossFoldersTests-source")
        let file = source.url.appending(path: "x.txt")
        try Data("x".utf8).write(to: file)
        let pasteboard = testPasteboard()
        defer { pasteboard.releaseGlobally() }
        let info = dragInfo(of: [file], on: pasteboard)
        let table = try disk.table
        let zeta = try disk.row("zeta.txt")

        let operation = disk.list.tableView(
            table, validateDrop: info, proposedRow: zeta, proposedDropOperation: .on)

        #expect(operation == .copy)
        #expect(table.dropRow?.row == (try disk.row("docs")))
        #expect(table.dropRow?.operation == .on)
        #expect(
            disk.list.tableView(table, acceptDrop: info, row: zeta, dropOperation: .on))
        await settle { exists(disk.path("docs/x.txt")) }
        #expect(!exists(disk.path("x.txt")))
        await settle { (try? selectedNames(disk.docs)) == ["x.txt"] }
        disk.stop()
        try await image.detach(force: true)
    }

    /// Renaming an expanded folder keeps it expanded under its new name, with the folder
    /// expanded inside it, and Undo and Redo keep it expanded each time.
    @Test func renamingAnExpandedFolderKeepsItExpandedThroughUndoAndRedo() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(at: image.mountPoint, device: try #require(image.device))
        let docs = try disk.docs
        docs.expand("sub")
        await settle { disk.rows.count == 7 }
        func shows(_ folder: String) -> Bool {
            disk.rows == [
                .init(name: "a.txt", depth: 0), .init(name: folder, depth: 0),
                .init(name: "inner.txt", depth: 1), .init(name: "sub", depth: 1),
                .init(name: "deep.txt", depth: 2), .init(name: "zeta.txt", depth: 1),
                .init(name: "other.txt", depth: 0),
            ]
        }
        #expect(shows("docs"))

        let renamed = await FileCommands.rename(
            "docs", to: "box", in: disk.pane, queue: disk.queue)

        #expect(renamed.phase == .done)
        await settle { shows("box") }
        try disk.run(UndoCommands.undo)
        await settle { exists(disk.path("docs")) && shows("docs") }
        try disk.run(UndoCommands.redo)
        await settle { exists(disk.path("box")) && shows("box") }
        disk.stop()
        try await image.detach(force: true)
    }

    /// Open hands every selected file to the system in one call, each from its own folder, in
    /// the order the list shows them.
    @Test func openOpensEveryFileFromItsOwnFolder() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(at: image.mountPoint, device: try #require(image.device))
        try disk.select("inner.txt", "other.txt")

        #expect(try disk.table.canRunCommand(NavigationCommands.open.id))
        try disk.run(NavigationCommands.open)

        #expect(
            disk.systemActions.openedFileLists.map { $0.map(\.path) } == [
                [disk.path("docs/inner.txt"), disk.path("other.txt")]
            ])
        disk.stop()
        try await image.detach(force: true)
    }

    /// Quick Look shows every selected item, each from its own folder, in the order the list
    /// shows them, on the cursor's, and follows the selection while the panel is open.
    @Test func quickLookShowsEveryItemAndFollowsTheSelection() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(at: image.mountPoint, device: try #require(image.device))
        try disk.select("a.txt", "zeta.txt")
        let quickLook = disk.list.quickLook
        let panel = StubPanel()
        quickLook.begin(panel)

        try #require(quickLook.itemCount == 2)
        #expect(quickLook.url(at: 0).path == disk.path("a.txt"))
        #expect(quickLook.url(at: 1).path == disk.path("docs/zeta.txt"))
        #expect(panel.currentPreviewItemIndex == 1)

        try disk.select("inner.txt", "zeta.txt", "other.txt")

        await settle { quickLook.itemCount == 3 }
        #expect(quickLook.url(at: 2).path == disk.path("other.txt"))
        #expect(panel.currentPreviewItemIndex == 2)
        quickLook.end()
        disk.stop()
        try await image.detach(force: true)
    }
}

/// Stands in for the system Quick Look panel, which never shows.
@MainActor
private final class StubPanel: PreviewPanel {
    var currentPreviewItemIndex = 0
    func reloadData() {}
}
