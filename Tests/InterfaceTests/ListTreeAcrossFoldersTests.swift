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

/// The last state of each operation a queue finished, in order.
private final class FinishedStates: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [OperationState] = []

    func add(_ state: OperationState) {
        lock.withLock { states.append(state) }
    }

    var all: [OperationState] { lock.withLock { states } }
}

/// The confirmations a queue was asked for, each answered yes.
private final class Confirms: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [ConfirmRequest] = []

    func add(_ request: ConfirmRequest) {
        lock.withLock { requests.append(request) }
    }

    var all: [ConfirmRequest] { lock.withLock { requests } }
}

/// A window at a disk image holding `files`, each holding its own path, and the folders a path
/// ending in a slash names; its list pane is focused with the folders `expanding` expanded, in
/// order. By default `a.txt`, `docs` with `inner.txt`, `sub` holding `deep.txt` and
/// `zeta.txt`, and `other.txt`, with `docs` expanded: `a.txt`, `docs`, `inner.txt`, `sub`,
/// `zeta.txt`, `other.txt`. Every folder is watched; the queue's operations go into the
/// window's undo history, it answers yes to every confirmation, and its trash keeps the paths
/// it is given and trashes them in the image's own Trash.
@MainActor
private struct TreeDisk {
    /// `a.txt` at three levels and a file beside each lower one, with an empty `out`; with
    /// `docs` and `sub` expanded the rows are `a.txt`, `docs`, `a.txt`, `b.txt`, `sub`,
    /// `a.txt`, `c.txt`, `out`.
    static let sameNames = (
        files: ["a.txt", "docs/a.txt", "docs/b.txt", "docs/sub/a.txt", "docs/sub/c.txt", "out/"],
        expanding: ["docs", "docs/sub"]
    )

    let root: String
    let pane: Pane
    let controller: BrowserWindowController
    let paneController: PaneViewController
    let queue: FileOperationQueue
    let history: UndoHistory
    let mounts: MountTable
    let trashed = TrashedPaths()
    let confirms = Confirms()
    let finished = FinishedStates()
    let clipboard = MemoryClipboard()
    let systemActions = StubSystemActions()

    /// Over the disk image at `root`, attached as `device`.
    init(
        at root: String, device: String,
        files: [String] = [
            "a.txt", "docs/inner.txt", "docs/sub/deep.txt", "docs/zeta.txt", "other.txt",
        ],
        expanding: [String] = ["docs"]
    ) async throws {
        self.root = root
        for path in files {
            let full = root + "/" + path
            if path.hasSuffix("/") {
                try makeFolder(full)
                continue
            }
            try makeFolder(parentPath(of: full))
            try Data(path.utf8).write(to: URL(fileURLWithPath: full))
        }
        let settings = untouchedSettings()
        let pane = Pane(
            location: Location(path: root), service: ListingService(),
            systemActions: systemActions, settings: settings, isFocused: true)
        self.pane = pane
        let history = UndoHistory(log: { _ in })
        self.history = history
        let (finished, feed) = AsyncStream.makeStream(of: FileOperationQueue.Snapshot.self)
        history.follow(finished)
        var fileSystem = FileOperationQueue.FileSystem.real
        let trash = fileSystem.trash
        let trashed = trashed
        fileSystem.trash = { path throws(FileOperationError) in
            trashed.add(path)
            return try trash(path)
        }
        let confirms = confirms
        let states = self.finished
        queue = FileOperationQueue(
            fileSystem: fileSystem,
            prompts: FileOperationQueue.Prompts(
                resolve: FileOperationQueue.Prompts.unexpected.resolve,
                confirm: { request in
                    confirms.add(request)
                    return true
                }),
            clock: ContinuousClock(), onChange: { _ in },
            onAnyFinish: { snapshot in
                states.add(snapshot.state)
                feed.yield(snapshot)
            },
            willRun: { [weak history] id, operation in
                await history?.willRun(operation, id: id)
            })
        let mounts = MountTable(read: {
            [
                VolumeIdentity(device: "/dev/disk3s1", mountPoint: "/", kind: .local),
                VolumeIdentity(device: device, mountPoint: root, kind: .local),
            ]
        })
        self.mounts = mounts
        await settle { mounts.isRead }
        (controller, paneController) = try Self.window(
            showing: pane, settings: settings, queue: queue, clipboard: clipboard,
            mounts: mounts, history: history)
        list.tableView.registry = try AppCommands.registry()
        // No real event is being handled: no modifier is held unless a test says so.
        list.currentModifierFlags = { [] }
        await settle { pane.state.isLoaded && pane.monitor != nil }
        try await Self.expand(expanding, in: pane)
        let list = paneController.listingViewController
        await settle {
            list.tableView.numberOfRows == pane.listTree?.count ?? pane.state.listing?.count
        }
    }

    /// A window showing `pane`, and the view of `pane`.
    private static func window(
        showing pane: Pane, settings: Settings, queue: FileOperationQueue,
        clipboard: MemoryClipboard, mounts: MountTable, history: UndoHistory
    ) throws -> (BrowserWindowController, PaneViewController) {
        var made: [PaneViewController] = []
        let controller = BrowserWindowController(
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
        return (controller, try #require(made.first))
    }

    /// Expands each of `paths`, relative to `pane`'s folder, in order, and waits until each
    /// one's rows show and are watched.
    private static func expand(_ paths: [String], in pane: Pane) async throws {
        for path in paths {
            let parent = try #require(branchPane(parentPath(of: "/" + path).dropFirst(), of: pane))
            parent.expand(lastComponent(of: path))
            await settle {
                guard let branch = branchPane(Substring(path), of: pane) else { return false }
                return pane.listTree?.listing(of: branch) != nil && branch.monitor != nil
            }
        }
    }

    /// The pane of the expanded folder at `path`, relative to `pane`'s folder; `pane` itself
    /// for an empty path.
    private static func branchPane(_ path: Substring, of pane: Pane) -> Pane? {
        var found = pane
        for name in path.split(separator: "/") {
            guard let branch = pane.listTree?.branch(named: String(name), in: found) else {
                return nil
            }
            found = branch.pane
        }
        return found
    }

    /// Another window over the same queue, history, clipboard and mount table, its list pane at
    /// the image with the folders `expanding` expanded, and the view of that pane.
    func secondWindow(
        expanding: [String]
    ) async throws -> (BrowserWindowController, PaneViewController) {
        let settings = untouchedSettings()
        let other = Pane(
            location: Location(path: root), service: ListingService(),
            systemActions: StubSystemActions(), settings: settings, isFocused: true)
        let (controller, view) = try Self.window(
            showing: other, settings: settings, queue: queue, clipboard: clipboard,
            mounts: mounts, history: history)
        await settle { other.state.isLoaded && other.monitor != nil }
        try await Self.expand(expanding, in: other)
        return (controller, view)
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
    var rows: [Row] { Self.rows(of: list) }

    static func rows(of list: ListingViewController) -> [Row] {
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
        try select(rows: names.map(row))
    }

    /// Selects the table rows `rows`, the cursor on `cursor`, or on the last row without one.
    func select(rows: [Int], cursor: Int? = nil) throws {
        try tree.select(
            rows: IndexSet(rows), cursorRow: cursor ?? rows.last, keepsAnchor: false, as: .once)
    }

    func run(_ command: Command) throws {
        try table.run(command.id)
    }

    /// The paths of the selected items, `outermost` as `ListTree.selectedItems(outermost:)`.
    func selectedPaths(outermost: Bool) throws -> [String] {
        try tree.selectedItems(outermost: outermost).map { item in
            item.pane.location.folderChild(named: item.entry.name).folderPath
        }
    }

    /// Every path under the image, relative to it, a folder's with a slash, each file's with
    /// what it holds; hidden items and what is in them left out.
    func contents() throws -> [String] {
        try folderContents(root)
    }

    /// Holds the tree's remaps, so its rows stay as they are, until the result is released.
    func holdRemaps() throws -> HeldRemaps {
        let held = HeldRemaps()
        try tree.remapQueue = held.queue
        return held
    }

    /// Waits until the history has taken in every operation queued so far and every branch of
    /// the tree has mapped its pane's rows.
    func quiesce() async {
        await history.catchUp(with: queue)
        await settle { isMapped(pane.listTree?.root) }
    }

    /// Stops every monitor before the image goes.
    func stop() {
        pane.monitor?.stop()
        for branch in pane.listTree?.branchPanes ?? [] { branch.monitor?.stop() }
    }
}

/// A suspended queue for a tree's remaps, resumed once, by `release` or as it goes.
private final class HeldRemaps {
    let queue = DispatchQueue(label: "ListTreeAcrossFoldersTests.remap")
    private var isHeld = true

    init() {
        queue.suspend()
    }

    func release() {
        guard isHeld else { return }
        isHeld = false
        queue.resume()
    }

    deinit { release() }
}

/// Whether `branch` and every branch below it keep no pending name.
@MainActor
private func pendingNamesAreEmpty(_ branch: TreeBranch) -> Bool {
    branch.pendingNames.isEmpty && branch.children.allSatisfy { pendingNamesAreEmpty($0) }
}

/// Whether `branch` and every branch below it have mapped their panes' rows as they are.
@MainActor
private func isMapped(_ branch: TreeBranch?) -> Bool {
    guard let branch else { return true }
    return !branch.remapIsRunning && branch.mappedVersion == branch.pane.stateVersion
        && branch.children.allSatisfy { isMapped($0) }
}

/// Every path under `folder`, relative to it, a folder's with a slash, each text file's with
/// what it holds; hidden items and what is in them left out.
private func folderContents(_ folder: String) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder).filter { !$0.hasPrefix(".") }
        .sorted().flatMap { name in
            let path = folder + "/" + name
            var isFolder: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
            guard isFolder.boolValue else {
                let text = try? String(contentsOfFile: path, encoding: .utf8)
                return [text.map { "\(name): \($0)" } ?? name]
            }
            return try [name + "/"] + folderContents(path).map { name + "/" + $0 }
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

    /// A folder expanded in the list, renamed while the pane shows columns, shows expanded under
    /// its new name when the list comes back.
    @Test func aFolderRenamedInColumnViewShowsExpandedBackInTheList() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(at: image.mountPoint, device: try #require(image.device))
        disk.pane.setViewMode(.column)
        let column = try #require(disk.pane.columnTrail?.focused.pane)
        await settle { column.state.isLoaded }

        let renamed = await FileCommands.rename("docs", to: "box", in: column, queue: disk.queue)

        #expect(renamed.phase == .done)
        await settle { column.state.listing?.row(named: "box") != nil }
        disk.pane.setViewMode(.list)
        await settle {
            disk.rows == [
                .init(name: "a.txt", depth: 0), .init(name: "box", depth: 0),
                .init(name: "inner.txt", depth: 1), .init(name: "sub", depth: 1),
                .init(name: "zeta.txt", depth: 1), .init(name: "other.txt", depth: 0),
            ]
        }
        disk.stop()
        try await image.detach(force: true)
    }

    /// A rename in column view onto an expanded sibling fails, and the list comes back with
    /// both still expanded; a selected expanded folder renamed there comes back selected, with
    /// the selection in its rows and the cursor.
    @Test func renamesInColumnViewKeepTheSelectionAndRefuseASibling() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: ["a.txt", "docs/inner.txt", "docs/zeta.txt", "out/o.txt"],
            expanding: ["docs", "out"])
        let tree = try #require(disk.pane.listTree)
        // `docs` and its first row, from `docs`, as Shift-↓ selects them.
        tree.select(rows: [1], cursorRow: 1, keepsAnchor: false, as: .once)
        tree.select(rows: [1, 2], cursorRow: 2, keepsAnchor: true, as: .once)
        disk.pane.setViewMode(.column)
        let column = try #require(disk.pane.columnTrail?.focused.pane)
        await settle { column.state.isLoaded }

        let refused = await FileCommands.rename("docs", to: "out", in: column, queue: disk.queue)
        #expect(refused.phase != .done)
        let renamed = await FileCommands.rename("docs", to: "box", in: column, queue: disk.queue)

        #expect(renamed.phase == .done)
        // Undo and Redo report their renames made, each its own way round.
        try disk.run(UndoCommands.undo)
        await settle { exists(disk.path("docs")) }
        try disk.run(UndoCommands.redo)
        await settle { exists(disk.path("box")) }
        await settle { column.state.listing?.row(named: "box") != nil }
        disk.pane.setViewMode(.list)
        await settle {
            disk.rows == [
                .init(name: "a.txt", depth: 0), .init(name: "box", depth: 0),
                .init(name: "inner.txt", depth: 1), .init(name: "zeta.txt", depth: 1),
                .init(name: "out", depth: 0), .init(name: "o.txt", depth: 1),
            ]
        }
        await settle { disk.list.tableView.selectedRowIndexes == [1, 2] }
        #expect(disk.pane.listTree?.cursorPane.location.name == "box")
        // One cursor: the list's own rows take back theirs as the list left them, with none,
        // not the one the rename put on the folder's row in its column.
        #expect(disk.pane.selection.cursor == nil)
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

    // MARK: A renamed folder's expansion

    /// A renamed folder collapsed after the rename comes back collapsed through Undo and Redo:
    /// nothing kept for the rename expands it again.
    @Test func aRenamedFolderCollapsedStaysCollapsedThroughUndoAndRedo() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        let collapsed = { (folder: String) in
            [
                TreeDisk.Row(name: "a.txt", depth: 0), .init(name: folder, depth: 0),
                .init(name: "other.txt", depth: 0),
            ]
        }

        let renamed = await FileCommands.rename(
            "docs", to: "box", in: disk.pane, queue: disk.queue)
        #expect(renamed.phase == .done)
        await settle { disk.rows.count == 7 && disk.rows[1].name == "box" }
        disk.pane.collapse("box")
        try disk.run(UndoCommands.undo)
        await settle { exists(disk.path("docs")) && disk.rows.map(\.name).contains("docs") }
        await disk.quiesce()
        #expect(disk.rows == collapsed("docs"))
        #expect(try disk.tree.branch(named: "docs", in: disk.pane) == nil)
        try disk.run(UndoCommands.redo)
        await settle { exists(disk.path("box")) && disk.rows.map(\.name).contains("box") }
        await disk.quiesce()

        #expect(disk.rows == collapsed("box"))
        #expect(try disk.tree.branch(named: "box", in: disk.pane) == nil)
        #expect(try pendingNamesAreEmpty(disk.tree.root))
        disk.stop()
        try await image.detach(force: true)
    }

    /// A folder trashed while expanded comes back collapsed with Undo, and renaming it then
    /// leaves it collapsed: nothing kept from before the trash expands it.
    @Test func aFolderTrashedAndBroughtBackStaysCollapsedWhenRenamed() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        let collapsed = { (folder: String) in
            [
                TreeDisk.Row(name: "a.txt", depth: 0), .init(name: folder, depth: 0),
                .init(name: "other.txt", depth: 0),
            ]
        }
        try disk.select("docs")
        try disk.run(FileCommands.moveToTrash)
        await settle { !exists(disk.path("docs")) && disk.rows.count == 2 }
        try disk.run(UndoCommands.undo)
        await settle { exists(disk.path("docs")) && disk.rows.count == 3 }
        await disk.quiesce()
        #expect(disk.rows == collapsed("docs"))
        #expect(try disk.tree.branch(named: "docs", in: disk.pane) == nil)

        let renamed = await FileCommands.rename(
            "docs", to: "box", in: disk.pane, queue: disk.queue)

        #expect(renamed.phase == .done)
        await settle { disk.rows.map(\.name).contains("box") }
        await disk.quiesce()
        #expect(disk.rows == collapsed("box"))
        #expect(try disk.tree.branch(named: "box", in: disk.pane) == nil)
        disk.stop()
        try await image.detach(force: true)
    }

    /// The rows of the default image with the folder `docs` had renamed to `folder`, expanded
    /// with `sub` expanded in it.
    fileprivate static func expandedRows(_ folder: String) -> [TreeDisk.Row] {
        [
            .init(name: "a.txt", depth: 0), .init(name: folder, depth: 0),
            .init(name: "inner.txt", depth: 1), .init(name: "sub", depth: 1),
            .init(name: "deep.txt", depth: 2), .init(name: "zeta.txt", depth: 1),
            .init(name: "other.txt", depth: 0),
        ]
    }

    /// Waits until the default image's list shows `docs`, renamed to `folder`, expanded with
    /// `sub` expanded in it, and the tree has settled with no branch keeping a pending name.
    fileprivate func expectExpanded(_ disk: TreeDisk, as folder: String) async throws {
        await settle { exists(disk.path(folder)) && disk.rows == Self.expandedRows(folder) }
        await disk.quiesce()
        #expect(disk.rows == Self.expandedRows(folder))
        #expect(try pendingNamesAreEmpty(disk.tree.root))
    }

    /// Two renames, then two Undos, then two Redos, each pair run while the tree's rows are
    /// held back, keep the folder expanded with the folder expanded in it at every step.
    @Test func twoRenamesAndTheirUndosAndRedosKeepTheFolderExpanded() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])

        var held = try disk.holdRemaps()
        defer { held.release() }
        #expect(await disk.queue.perform(.rename(disk.path("docs"), to: "box")).phase == .done)
        #expect(await disk.queue.perform(.rename(disk.path("box"), to: "crate")).phase == .done)
        held.release()
        try await expectExpanded(disk, as: "crate")

        held = try disk.holdRemaps()
        #expect(await disk.history.undo(with: disk.queue).value?.phase == .done)
        #expect(await disk.history.undo(with: disk.queue).value?.phase == .done)
        held.release()
        try await expectExpanded(disk, as: "docs")

        held = try disk.holdRemaps()
        #expect(await disk.history.redo(with: disk.queue).value?.phase == .done)
        #expect(await disk.history.redo(with: disk.queue).value?.phase == .done)
        held.release()
        try await expectExpanded(disk, as: "crate")
        disk.stop()
        try await image.detach(force: true)
    }

    /// Eight renames in a row, none waiting for the rows, keep the folder expanded under the
    /// last name.
    @Test func eightRenamesInARowKeepTheFolderExpanded() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        var name = "docs"

        for number in 1...8 {
            let next = "n\(number)"
            #expect(await disk.queue.perform(.rename(disk.path(name), to: next)).phase == .done)
            name = next
        }

        try await expectExpanded(disk, as: "n8")
        disk.stop()
        try await image.detach(force: true)
    }

    /// A rename and its rename back, run while the rows still list the first name, keep the
    /// folder expanded under it.
    @Test func aRenameAndBackKeepTheFolderExpanded() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        let held = try disk.holdRemaps()
        defer { held.release() }

        #expect(await disk.queue.perform(.rename(disk.path("docs"), to: "box")).phase == .done)
        // The pane lists `box` as the rename back runs, so the tree maps rows from before the
        // renames, which list `docs`, then most likely rows listing `box`.
        await settle { disk.pane.state.listing?.row(named: "box") != nil }
        #expect(await disk.queue.perform(.rename(disk.path("box"), to: "docs")).phase == .done)
        held.release()

        try await expectExpanded(disk, as: "docs")
        disk.stop()
        try await image.detach(force: true)
    }

    /// Rows that miss a renamed folder under every name it had while it is on disk under one
    /// of them, as rows read during the rename can, aren't taken: rows that list it under its
    /// new name show it expanded. Here a rename to `box` is announced while the tree's rows are
    /// held back, the folder goes elsewhere and the pane lists that, then, with the pane no
    /// longer watching, the folder comes back as `box`: the tree is left with rows that miss
    /// it until the pane lists again.
    @Test func staleRowsMissingARenamedFolderAreNotTaken() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        let tree = try disk.tree
        let root = tree.root
        let held = try disk.holdRemaps()
        defer { held.release() }

        tree.willRename(disk.path("docs"), to: disk.path("box"))
        try FileManager.default.moveItem(atPath: disk.path("docs"), toPath: disk.path("zzz"))
        await settle { disk.pane.state.listing?.row(named: "zzz") != nil }
        disk.pane.monitor?.stop()
        try FileManager.default.moveItem(atPath: disk.path("zzz"), toPath: disk.path("box"))
        tree.renameEnded(disk.path("docs"), to: disk.path("box"), made: true)
        held.release()
        await settle { !root.remapIsRunning && root.skippedVersion == disk.pane.stateVersion }
        #expect(root.skippedVersion == disk.pane.stateVersion)
        disk.pane.reload()

        try await expectExpanded(disk, as: "box")
        disk.stop()
        try await image.detach(force: true)
    }

    /// Rows from before a rename and its rename back list the folder's name, but keep its
    /// pending names: rows read between the two, which list the other name, still show it.
    /// The pane isn't watching, so it lists only when told: the tree maps the rows from before
    /// once both renames end, then rows listing the other name, then rows listing its name.
    @Test func rowsFromBeforeARenameBackKeepItsOldNames() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        let tree = try disk.tree
        let root = tree.root
        let isTaken = { !root.remapIsRunning && root.mappedVersion == disk.pane.stateVersion }
        disk.pane.monitor?.stop()

        #expect(await disk.queue.perform(.rename(disk.path("docs"), to: "box")).phase == .done)
        #expect(await disk.queue.perform(.rename(disk.path("box"), to: "docs")).phase == .done)
        await disk.history.catchUp(with: disk.queue)
        await settle { isTaken() }
        #expect(tree.branch(named: "docs", in: disk.pane)?.pendingNames == ["docs", "box"])
        try FileManager.default.moveItem(atPath: disk.path("docs"), toPath: disk.path("box"))
        disk.pane.reload()
        await settle { disk.pane.state.listing?.row(named: "box") != nil && isTaken() }
        try FileManager.default.moveItem(atPath: disk.path("box"), toPath: disk.path("docs"))
        disk.pane.reload()

        try await expectExpanded(disk, as: "docs")
        disk.stop()
        try await image.detach(force: true)
    }

    /// Rows that list a folder's new name before its rename ends keep its old name, and the
    /// rename's end maps them again, so its old name goes then. The pane isn't watching, so
    /// nothing else lists the folder again.
    @Test func aRenameEndingAfterItsRowsClearsItsOldName() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        let tree = try disk.tree
        let root = tree.root
        disk.pane.monitor?.stop()

        tree.willRename(disk.path("docs"), to: disk.path("box"))
        try FileManager.default.moveItem(atPath: disk.path("docs"), toPath: disk.path("box"))
        disk.pane.reload()
        await settle {
            disk.pane.state.listing?.row(named: "box") != nil && !root.remapIsRunning
                && root.mappedVersion == disk.pane.stateVersion
        }
        #expect(tree.branch(named: "box", in: disk.pane)?.pendingNames == ["docs"])
        tree.renameEnded(disk.path("docs"), to: disk.path("box"), made: true)

        try await expectExpanded(disk, as: "box")
        disk.stop()
        try await image.detach(force: true)
    }

    /// Rows that miss a folder while its rename runs aren't taken, even when a look on disk
    /// finds it under none of its names, as a look can race the rename: the folder stays
    /// expanded. Here, with the pane not watching, the folder is elsewhere while a rename to
    /// `box` runs, then comes back as `box` and the rename ends.
    @Test func rowsMissingAFolderWhileItsRenameRunsAreNotTaken() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        let tree = try disk.tree
        let root = tree.root
        disk.pane.monitor?.stop()

        tree.willRename(disk.path("docs"), to: disk.path("box"))
        try FileManager.default.moveItem(atPath: disk.path("docs"), toPath: disk.path("zzz"))
        disk.pane.reload()
        await settle {
            disk.pane.state.listing?.row(named: "zzz") != nil && !root.remapIsRunning
                && root.skippedVersion == disk.pane.stateVersion
        }
        #expect(root.skippedVersion == disk.pane.stateVersion)
        try FileManager.default.moveItem(atPath: disk.path("zzz"), toPath: disk.path("box"))
        tree.renameEnded(disk.path("docs"), to: disk.path("box"), made: true)
        disk.pane.reload()

        try await expectExpanded(disk, as: "box")
        disk.stop()
        try await image.detach(force: true)
    }

    /// A renamed folder the rows miss, and that is on disk under none of its names, went: it is
    /// forgotten, so it shows collapsed under the name it was announced to take when it comes
    /// back under it.
    @Test func aRenamedFolderThatWentIsForgotten() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        let collapsed = { (folder: String) in
            [
                TreeDisk.Row(name: "a.txt", depth: 0), .init(name: folder, depth: 0),
                .init(name: "other.txt", depth: 0),
            ].sorted { $0.name < $1.name }
        }
        let tree = try disk.tree

        tree.willRename(disk.path("docs"), to: disk.path("box"))
        try FileManager.default.moveItem(atPath: disk.path("docs"), toPath: disk.path("zzz"))
        tree.renameEnded(disk.path("docs"), to: disk.path("box"), made: true)
        await settle { disk.rows == collapsed("zzz") }
        await disk.quiesce()
        #expect(disk.rows == collapsed("zzz"))
        try FileManager.default.moveItem(atPath: disk.path("zzz"), toPath: disk.path("box"))
        await settle { disk.rows.map(\.name).contains("box") }
        await disk.quiesce()

        #expect(disk.rows == collapsed("box"))
        #expect(tree.branch(named: "box", in: disk.pane) == nil)
        disk.stop()
        try await image.detach(force: true)
    }

    /// A rename that fails, to a name too long for a file, leaves the folder expanded under
    /// its name.
    @Test func aRenameThatFailsLeavesTheFolderExpanded() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])

        let renamed = await disk.queue.perform(
            .rename(disk.path("docs"), to: String(repeating: "x", count: 300)))

        #expect(renamed.phase != .done)
        try await expectExpanded(disk, as: "docs")
        disk.stop()
        try await image.detach(force: true)
    }

    /// A rename to the name of another expanded folder fails, and both folders stay expanded
    /// under their own names, each with the folder expanded in it.
    @Test func aRenameOntoAnotherExpandedFolderLeavesBoth() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files + ["out/x.txt", "out/deep/y.txt"],
            expanding: TreeDisk.sameNames.expanding + ["out", "out/deep"])
        let before = disk.rows

        let renamed = await disk.queue.perform(.rename(disk.path("docs"), to: "out"))

        #expect(renamed.phase != .done)
        await disk.quiesce()
        #expect(disk.rows == before)
        let tree = try disk.tree
        #expect(tree.branch(named: "out", in: disk.pane) != nil)
        #expect(try tree.branch(named: "sub", in: disk.docs) != nil)
        #expect(pendingNamesAreEmpty(tree.root))
        // What each remembers below it is kept too: each expands as it was once collapsed.
        for folder in ["docs", "out"] {
            disk.pane.collapse(folder)
            disk.pane.expand(folder)
        }
        await settle { disk.rows == before }
        await disk.quiesce()
        #expect(disk.rows == before)
        disk.stop()
        try await image.detach(force: true)
    }

    /// A folder renamed while a filter shows the list flat comes back expanded under its new
    /// name once the filter clears.
    @Test func aRenameUnderAFilterKeepsTheFolderExpanded() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        disk.pane.setFilter("o")
        await settle { disk.rows.map(\.name) == ["docs", "other.txt"] }

        #expect(await disk.queue.perform(.rename(disk.path("docs"), to: "box")).phase == .done)
        await settle { disk.rows.map(\.name) == ["box", "other.txt"] }
        disk.pane.setFilter("")

        try await expectExpanded(disk, as: "box")
        disk.stop()
        try await image.detach(force: true)
    }

    /// A collapsed folder renamed with a filter on shows collapsed once the filter is cleared:
    /// rows that don't decide, as filtered ones, forget nothing, so only the rename's own rule
    /// keeps it collapsed.
    @Test func aCollapsedFolderRenamedUnderAFilterStaysCollapsed() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        // `out` is expanded, so the list has a tree to hear the rename.
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files + ["out/x.txt"], expanding: ["out"])
        let rows = ["a.txt", "box", "out", "x.txt"]
        disk.pane.setFilter("o")
        await settle { disk.rows.map(\.name) == ["docs", "out"] }

        #expect(await disk.queue.perform(.rename(disk.path("docs"), to: "box")).phase == .done)
        await settle { disk.rows.map(\.name) == ["box", "out"] }
        disk.pane.setFilter("")

        await settle { disk.rows.map(\.name) == rows }
        await disk.quiesce()
        #expect(disk.rows.map(\.name) == rows)
        #expect(try disk.tree.branch(named: "box", in: disk.pane) == nil)
        disk.stop()
        try await image.detach(force: true)
    }

    /// A rename pressed in one window, and its Undo and Redo, keep the folder expanded in
    /// another window's list too.
    @Test func aRenameKeepsTheFolderExpandedInEveryWindow() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        let (other, view) = try await disk.secondWindow(expanding: ["docs", "docs/sub"])
        let list = view.listingViewController
        func shows(_ folder: String) -> Bool {
            TreeDisk.rows(of: list) == [
                .init(name: "a.txt", depth: 0), .init(name: folder, depth: 0),
                .init(name: "inner.txt", depth: 1), .init(name: "sub", depth: 1),
                .init(name: "deep.txt", depth: 2), .init(name: "zeta.txt", depth: 1),
                .init(name: "other.txt", depth: 0),
            ]
        }
        #expect(shows("docs"))

        _ = await FileCommands.rename("docs", to: "box", in: disk.pane, queue: disk.queue)

        await settle { shows("box") }
        try disk.run(UndoCommands.undo)
        await settle { exists(disk.path("docs")) && shows("docs") }
        try disk.run(UndoCommands.redo)
        await settle { exists(disk.path("box")) && shows("box") }
        await disk.quiesce()
        #expect(shows("box"))
        #expect(pendingNamesAreEmpty(try #require(view.pane.listTree).root))
        #expect(try pendingNamesAreEmpty(disk.tree.root))
        view.pane.monitor?.stop()
        for branch in view.pane.listTree?.branchPanes ?? [] { branch.monitor?.stop() }
        other.close()
        disk.stop()
        try await image.detach(force: true)
    }

    // MARK: The cursor after a trash

    /// The cursor on a row inside a selected expanded folder, not itself selected, goes on
    /// past the folder's rows once the trash takes the folder, as from the folder's row.
    @Test func aCursorInsideASelectedFolderGoesPastTheFolder() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(at: image.mountPoint, device: try #require(image.device))
        try disk.select(rows: [try disk.row("docs")], cursor: try disk.row("zeta.txt"))

        try disk.run(FileCommands.moveToTrash)

        await settle { !exists(disk.path("docs")) && disk.rows.count == 2 }
        await settle { selectedNames(disk.pane) == ["other.txt"] }
        disk.stop()
        try await image.detach(force: true)
    }

    // MARK: Commands on items of one name in three folders

    /// Duplicate makes a copy of each item beside it, in its own folder, and Undo and Redo
    /// take them away and make them again.
    @Test func duplicateCopiesEachItemInItsOwnFolder() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let before = try disk.contents()
        let after = [
            "a copy.txt: a.txt", "a.txt: a.txt", "docs/", "docs/a copy.txt: docs/a.txt",
            "docs/a.txt: docs/a.txt", "docs/b.txt: docs/b.txt", "docs/sub/",
            "docs/sub/a copy.txt: docs/sub/a.txt", "docs/sub/a.txt: docs/sub/a.txt",
            "docs/sub/c.txt: docs/sub/c.txt", "out/",
        ]
        try disk.select(rows: [0, 2, 5])

        try disk.run(FileCommands.duplicate)

        await settle { (try? disk.contents()) == after }
        try disk.run(UndoCommands.undo)
        await settle { (try? disk.contents()) == before }
        try disk.run(UndoCommands.redo)
        await settle { (try? disk.contents()) == after }
        disk.stop()
        try await image.detach(force: true)
    }

    /// Compress of items of different names from two folders makes one archive in the first
    /// item's folder, holding each item at its top; Undo takes it away.
    @Test func compressOfTwoFoldersItemsMakesOneArchiveInTheFirstsFolder() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let before = try disk.contents()
        let unpacked = try TemporaryFolder("ListTreeAcrossFoldersTests-unpacked")
        try disk.select(rows: [0, 4])

        try disk.run(FileCommands.compress)

        await settle { exists(disk.path("Archive.zip")) }
        await disk.quiesce()
        #expect(try disk.contents() == (before + ["Archive.zip"]).sorted())
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", disk.path("Archive.zip"), unpacked.url.path]
        try ditto.run()
        ditto.waitUntilExit()
        #expect(ditto.terminationStatus == 0)
        #expect(
            try folderContents(unpacked.url.path) == [
                "a.txt: a.txt", "sub/", "sub/a.txt: docs/sub/a.txt", "sub/c.txt: docs/sub/c.txt",
            ])
        try disk.run(UndoCommands.undo)
        await settle { (try? disk.contents()) == before }
        disk.stop()
        try await image.detach(force: true)
    }

    /// Compress of two items of one name from two folders is refused, and leaves nothing
    /// behind.
    @Test func compressOfTwoItemsOfOneNameLeavesNothing() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let before = try disk.contents()
        try disk.select(rows: [0, 2])

        try disk.run(FileCommands.compress)

        // The command queues the compress once its own task has run, so the finish is waited
        // for before the history is caught up with.
        await settle { !disk.finished.all.isEmpty }
        await disk.quiesce()
        #expect(try disk.contents() == before)
        #expect(!disk.history.canUndo)
        let failed = try #require(disk.finished.all.last)
        #expect(failed.errors.map(\.reason) == [.exists])
        #expect(failed.errors.map(\.path) == [disk.path("docs/a.txt")])
        disk.stop()
        try await image.detach(force: true)
    }

    /// Cut, then Paste, moves each item from its own folder into the list's folder; Undo puts
    /// each back and Redo moves them again.
    @Test func cutAndPasteMovesEachItemFromItsOwnFolder() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let before = try disk.contents()
        try disk.select(rows: [3, 6])

        let after = [
            "a.txt: a.txt", "b.txt: docs/b.txt", "c.txt: docs/sub/c.txt", "docs/",
            "docs/a.txt: docs/a.txt", "docs/sub/", "docs/sub/a.txt: docs/sub/a.txt", "out/",
        ]

        try disk.run(ClipboardCommands.cut)
        try disk.run(ClipboardCommands.paste)

        await settle { (try? disk.contents()) == after }
        try disk.run(UndoCommands.undo)
        await settle { (try? disk.contents()) == before }
        try disk.run(UndoCommands.redo)
        await settle { (try? disk.contents()) == after }
        disk.stop()
        try await image.detach(force: true)
    }

    /// Copy and Move to Other Pane send each item from its own folder to the other pane's,
    /// after asking once; Undo and Redo take them back and send them again.
    @Test(arguments: [false, true])
    func otherPaneTakesEachItemFromItsOwnFolder(moving: Bool) async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let tab = disk.controller.workspace.selectedTab
        let first = tab.layout.focused
        let other = try #require(
            tab.split(.horizontal, in: Rect(x: 0, y: 0, width: 1200, height: 800)))
        other.navigate(to: Location(path: disk.path("out")))
        await settle { other.state.isLoaded }
        tab.focus(first)
        let before = try disk.contents()
        let sent = ["out/a.txt: a.txt", "out/b.txt: docs/b.txt", "out/c.txt: docs/sub/c.txt"]
        let left = [
            "docs/", "docs/a.txt: docs/a.txt", "docs/sub/", "docs/sub/a.txt: docs/sub/a.txt",
        ]
        let after =
            moving
            ? left + ["out/"] + sent
            : (before.filter { $0 != "out/" } + ["out/"] + sent).sorted()
        let paths = [disk.path("a.txt"), disk.path("docs/b.txt"), disk.path("docs/sub/c.txt")]
        try disk.select(rows: [0, 3, 6])

        try disk.run(moving ? FileCommands.moveToOtherPane : FileCommands.copyToOtherPane)

        await settle { (try? disk.contents()) == after.sorted() }
        #expect(
            disk.confirms.all == [
                .otherPane(
                    moving
                        ? .move(paths, into: disk.path("out"))
                        : .copy(paths, into: disk.path("out")))
            ])
        try disk.run(UndoCommands.undo)
        await settle { (try? disk.contents()) == before }
        try disk.run(UndoCommands.redo)
        await settle { (try? disk.contents()) == after.sorted() }
        other.monitor?.stop()
        disk.stop()
        try await image.detach(force: true)
    }

    /// A tag toggled on items of one name in three folders tags each of them; Undo takes the
    /// tag off each and Redo puts it back.
    @Test func aTagTagsEachItemInItsOwnFolder() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let tag = try #require(FinderTag.all.first)
        let paths = [disk.path("a.txt"), disk.path("docs/a.txt"), disk.path("docs/sub/a.txt")]
        try disk.select(rows: [0, 2, 5])

        try disk.run(TagCommands.command(for: tag))

        await disk.quiesce()
        #expect(await TagCommands.tags(of: paths) == [[tag.name], [tag.name], [tag.name]])
        #expect(await TagCommands.tags(of: [disk.path("docs/b.txt")]) == [[]])
        #expect(await disk.history.undo(with: disk.queue).value?.phase == .done)
        #expect(await TagCommands.tags(of: paths) == [[], [], []])
        #expect(await disk.history.redo(with: disk.queue).value?.phase == .done)
        #expect(await TagCommands.tags(of: paths) == [[tag.name], [tag.name], [tag.name]])
        disk.stop()
        try await image.detach(force: true)
    }

    /// A drag of items from two folders writes each one's own URL, leaving out a row inside a
    /// selected folder; dropped on a folder row, they move there, and Undo moves them back.
    @Test func aDragOfTwoFoldersItemsDropsEachIntoAFolder() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let before = try disk.contents()
        let table = try disk.table
        func writer(_ row: Int) -> NSPasteboardItem? {
            disk.list.tableView(table, pasteboardWriterForRow: row) as? NSPasteboardItem
        }
        try disk.select(rows: [4, 5])
        #expect(writer(4) != nil)
        #expect(writer(5) == nil)
        try disk.select(rows: [3, 6])
        let items = try [3, 6].map { try #require(writer($0)) }
        #expect(
            items.map { $0.string(forType: .fileURL) } == [
                URL(fileURLWithPath: disk.path("docs/b.txt")).absoluteString,
                URL(fileURLWithPath: disk.path("docs/sub/c.txt")).absoluteString,
            ])
        let pasteboard = testPasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects(items))
        let info = StubDraggingInfo(pasteboard: pasteboard, mask: StubDraggingInfo.noKeys)
        let out = try disk.row("out")

        #expect(
            disk.list.tableView(
                table, validateDrop: info, proposedRow: out, proposedDropOperation: .on)
                == .move)
        #expect(disk.list.tableView(table, acceptDrop: info, row: out, dropOperation: .on))

        await settle {
            (try? disk.contents()) == [
                "a.txt: a.txt", "docs/", "docs/a.txt: docs/a.txt", "docs/sub/",
                "docs/sub/a.txt: docs/sub/a.txt", "out/", "out/b.txt: docs/b.txt",
                "out/c.txt: docs/sub/c.txt",
            ]
        }
        try disk.run(UndoCommands.undo)
        await settle { (try? disk.contents()) == before }
        disk.stop()
        try await image.detach(force: true)
    }

    /// A folder dragged onto a row inside it, its own or a nested file's, is refused.
    @Test func aFolderDraggedIntoItsOwnRowsIsRefused() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let pasteboard = testPasteboard()
        defer { pasteboard.releaseGlobally() }
        let info = dragInfo(of: [URL(fileURLWithPath: disk.path("docs"))], on: pasteboard)
        let table = try disk.table

        for row in [4, 5, 3] {
            #expect(
                disk.list.tableView(
                    table, validateDrop: info, proposedRow: row, proposedDropOperation: .on) == [])
        }
        disk.stop()
        try await image.detach(force: true)
    }

    /// What reads the selection's paths without changing anything.
    enum Reader: CaseIterable, Sendable {
        case copy, copyPath, open, services, quickActions, userCommand
    }

    /// Each reader of the selection gets every item of one name from its own folder, in the
    /// order the list shows them.
    @Test(arguments: Reader.allCases)
    func everyReaderGetsEachItemsOwnPath(reader: Reader) async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let paths = [disk.path("a.txt"), disk.path("docs/a.txt"), disk.path("docs/sub/a.txt")]
        try disk.select(rows: [0, 2, 5])
        let context = CommandContext(pane: disk.pane.commandPane, commandRuns: CommandRuns())

        let read: [String]?
        switch reader {
        case .copy:
            try disk.run(ClipboardCommands.copy)
            read = disk.clipboard.fileURLs().map(\.path)
        case .copyPath:
            try disk.run(SystemCommands.copyPath)
            read = disk.systemActions.copiedTexts.first?.components(separatedBy: "\n")
        case .open:
            try disk.run(NavigationCommands.open)
            read = disk.systemActions.openedFileLists.first?.map(\.path)
        case .services:
            let pasteboard = testPasteboard()
            defer { pasteboard.releaseGlobally() }
            #expect(disk.list.writeSelection(to: pasteboard, types: [.fileURL]))
            read = PasteboardFileClipboard(pasteboard: pasteboard).fileURLs().map(\.path)
        case .quickActions:
            read = QuickActions.files(in: context)
        case .userCommand:
            let command = try #require(
                configLoad(#"{"commands": [{"title": "T", "run": ["tool", "$selection"]}]}"#)
                    .commands.first)
            read = command.arguments(in: context).map { Array($0.dropFirst()) }
        }

        #expect(read == paths)
        disk.stop()
        try await image.detach(force: true)
    }

    /// Open With offers the apps for the types of every selected item, from each one's folder.
    @Test func openWithTakesEveryItemsType() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        try disk.select(rows: [3])
        let file = OpenWith.types(in: disk.pane.commandPane)
        try disk.select(rows: [1])
        let folder = OpenWith.types(in: disk.pane.commandPane)
        try disk.select(rows: [1, 3, 6])

        #expect(OpenWith.types(in: disk.pane.commandPane) == file.union(folder))
        #expect(file.count == 1 && folder.count == 1 && file != folder)
        disk.stop()
        try await image.detach(force: true)
    }

    // MARK: The selection a hop ahead of the tree

    /// A row a folder's pane lists that the tree hasn't mapped yet shifts no selected row: the
    /// selection's paths, and what Move to Trash takes, are the rows the tree shows.
    @Test func aRowListedButNotMappedShiftsNothing() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let gate = DispatchQueue(label: "ListTreeAcrossFoldersTests.remap")
        gate.suspend()
        defer { gate.resume() }
        try disk.tree.remapQueue = gate
        try disk.select(rows: [3])
        try Data("new".utf8).write(to: URL(fileURLWithPath: disk.path("docs/aa.txt")))
        await settle { (try? disk.docs.state.listing?.row(named: "aa.txt")) != nil }

        #expect(try disk.selectedPaths(outermost: true) == [disk.path("docs/b.txt")])
        try disk.run(FileCommands.moveToTrash)

        await settle { !exists(disk.path("docs/b.txt")) }
        await disk.history.catchUp(with: disk.queue)
        #expect(disk.trashed.all == [disk.path("docs/b.txt")])
        #expect(exists(disk.path("docs/aa.txt")))
        disk.stop()
        try await image.detach(force: true)
    }

    /// A selected file another app renamed to a name that sorts first, before the tree mapped
    /// its folder's rows again, leaves the selection; the other selected row of its folder,
    /// whose row the rename moved in the pane's rows, is the one Move to Trash takes.
    @Test func aSelectedFileRenamedAwayTrashesNothingElse() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let gate = DispatchQueue(label: "ListTreeAcrossFoldersTests.remap")
        gate.suspend()
        defer { gate.resume() }
        try disk.tree.remapQueue = gate
        try disk.select(rows: [2, 3])
        try FileManager.default.moveItem(
            atPath: disk.path("docs/b.txt"), toPath: disk.path("docs/0b.txt"))
        await settle { (try? disk.docs.state.listing?.row(named: "0b.txt")) != nil }

        #expect(try disk.selectedPaths(outermost: true) == [disk.path("docs/a.txt")])
        try disk.run(FileCommands.moveToTrash)

        await settle { !exists(disk.path("docs/a.txt")) }
        await disk.history.catchUp(with: disk.queue)
        #expect(disk.trashed.all == [disk.path("docs/a.txt")])
        #expect(exists(disk.path("docs/0b.txt")))
        #expect(exists(disk.path("a.txt")))
        disk.stop()
        try await image.detach(force: true)
    }

    /// An expanded folder removed on disk before the tree mapped its parent's rows again: its
    /// own rows go, with the part of the selection in them, while its parent's rows still show
    /// its row, and Move to Trash takes the rest of the selection alone.
    @Test func anExpandedFolderRemovedOnDiskTrashesTheRest() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        let gate = DispatchQueue(label: "ListTreeAcrossFoldersTests.remap")
        gate.suspend()
        defer { gate.resume() }
        try disk.tree.remapQueue = gate
        try disk.select(rows: [0, 6])
        let sub = try #require(disk.tree.branch(named: "sub", in: disk.docs)).pane
        try FileManager.default.removeItem(atPath: disk.path("docs/sub"))
        await settle {
            (try? disk.docs.state.listing?.row(named: "sub")) == nil
                && (try? disk.tree.listing(of: sub)) == nil
        }

        #expect(try disk.tree.listing(of: disk.docs)?.row(named: "sub") != nil)
        #expect(try disk.selectedPaths(outermost: true) == [disk.path("a.txt")])
        try disk.run(FileCommands.moveToTrash)

        await settle { !exists(disk.path("a.txt")) }
        await disk.history.catchUp(with: disk.queue)
        #expect(disk.trashed.all == [disk.path("a.txt")])
        #expect(exists(disk.path("docs/a.txt")) && exists(disk.path("docs/b.txt")))
        disk.stop()
        try await image.detach(force: true)
    }

    // MARK: Nested, collapsed and filtered selections

    /// A folder, a folder in it and a file in that, all selected: the outermost items are the
    /// top folder alone, and Copy takes it alone.
    @Test func aFolderHoldsEverySelectedRowBelowIt() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        try disk.select(rows: [1, 4, 5])

        #expect(try disk.selectedPaths(outermost: true) == [disk.path("docs")])
        #expect(
            try disk.selectedPaths(outermost: false) == [
                disk.path("docs"), disk.path("docs/sub"), disk.path("docs/sub/a.txt"),
            ])
        try disk.run(ClipboardCommands.copy)
        #expect(disk.clipboard.fileURLs().map(\.path) == [disk.path("docs")])
        disk.stop()
        try await image.detach(force: true)
    }

    /// A collapsed folder that remembers a folder expanded in it holds no rows, so the row
    /// after it is its own item; Move to Trash takes both.
    @Test func aCollapsedRememberingFolderHoldsNoRows() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        disk.pane.collapse("docs")
        await settle { disk.rows.map(\.name) == ["a.txt", "docs", "out"] }
        try disk.select(rows: [1, 2])

        #expect(try disk.selectedPaths(outermost: true) == [disk.path("docs"), disk.path("out")])
        try disk.run(FileCommands.moveToTrash)

        await settle { disk.rows.map(\.name) == ["a.txt"] }
        await disk.history.catchUp(with: disk.queue)
        #expect(disk.trashed.all == [disk.path("docs"), disk.path("out")])
        disk.stop()
        try await image.detach(force: true)
    }

    /// A filter typed over a selection spanning folders shows the list's own rows alone, an
    /// expanded folder among them collapsed, and a command takes the part of the selection
    /// they show.
    @Test func aFilterLeavesTheListsOwnPartOfTheSelection() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        try disk.select(rows: [3, 7])

        disk.pane.setFilter("o")

        await settle { disk.rows.map(\.name) == ["docs", "out"] }
        try disk.run(ClipboardCommands.copy)
        #expect(disk.clipboard.fileURLs().map(\.path) == [disk.path("out")])
        disk.stop()
        try await image.detach(force: true)
    }

    /// An expanded folder dropped into another folder of the tree keeps nothing: it shows
    /// collapsed there, and back where it was after Undo, as only a rename keeps a folder
    /// expanded (0148-list-tree.md).
    @Test func anExpandedFolderMovedIntoAnotherFolderShowsCollapsed() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            files: TreeDisk.sameNames.files, expanding: TreeDisk.sameNames.expanding)
        disk.pane.expand("out")
        await settle {
            disk.rows.count == 8 && (try? disk.tree.branch(named: "out", in: disk.pane)) != nil
        }
        let pasteboard = testPasteboard()
        defer { pasteboard.releaseGlobally() }
        let info = dragInfo(of: [URL(fileURLWithPath: disk.path("docs"))], on: pasteboard)
        let table = try disk.table
        let out = try disk.row("out")

        #expect(disk.list.tableView(table, acceptDrop: info, row: out, dropOperation: .on))

        let moved: [TreeDisk.Row] = [
            .init(name: "a.txt", depth: 0), .init(name: "out", depth: 0),
            .init(name: "docs", depth: 1),
        ]
        await settle { exists(disk.path("out/docs")) && disk.rows == moved }
        await disk.quiesce()
        #expect(disk.rows == moved)
        let outPane = try #require(disk.tree.branch(named: "out", in: disk.pane)).pane
        #expect(try disk.tree.branch(named: "docs", in: outPane) == nil)
        try disk.run(UndoCommands.undo)
        let back: [TreeDisk.Row] = [
            .init(name: "a.txt", depth: 0), .init(name: "docs", depth: 0),
            .init(name: "out", depth: 0),
        ]
        await settle { exists(disk.path("docs")) && disk.rows == back }
        await disk.quiesce()
        #expect(disk.rows == back)
        #expect(try disk.tree.branch(named: "docs", in: disk.pane) == nil)
        disk.stop()
        try await image.detach(force: true)
    }

    /// A folder renamed while its own folder is collapsed is remembered under its new name
    /// alone: a new folder given the old name before the rows show the rename comes up
    /// collapsed when its folder expands again.
    @Test func aRenameInACollapsedFolderForgetsTheOldName() async throws {
        let image = try await DiskImage("ListTreeAcrossFoldersTests")
        let disk = try await TreeDisk(
            at: image.mountPoint, device: try #require(image.device),
            expanding: ["docs", "docs/sub"])
        disk.pane.collapse("docs")
        await settle { disk.rows.count == 3 }

        let renamed = await disk.queue.perform(.rename(disk.path("docs/sub"), to: "box"))
        #expect(renamed.phase == .done)
        await disk.history.catchUp(with: disk.queue)
        try makeFolder(disk.path("docs/sub"))
        disk.pane.expand("docs")

        let rows: [TreeDisk.Row] = [
            .init(name: "a.txt", depth: 0), .init(name: "docs", depth: 0),
            .init(name: "box", depth: 1), .init(name: "deep.txt", depth: 2),
            .init(name: "inner.txt", depth: 1), .init(name: "sub", depth: 1),
            .init(name: "zeta.txt", depth: 1), .init(name: "other.txt", depth: 0),
        ]
        await settle { disk.rows == rows }
        await disk.quiesce()
        #expect(disk.rows == rows)
        #expect(try disk.tree.branch(named: "sub", in: disk.docs) == nil)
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
