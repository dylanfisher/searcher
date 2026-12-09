import AppKit
import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

// The list's disclosure triangles, indented rows and expand keys, through a real window: its
// pane and list over a real temporary folder, the real listing service, icon cache and folder
// monitors, and the app's queue (0148-list-tree.md).

/// A window at a temporary folder holding `paths`, a folder's ending in a slash, its list pane
/// focused, its list and its folders watched, its service keeping recent listings as the app's
/// does. By default: `a.txt`, `docs` with `inner.txt`,
/// `sub` holding `deep.txt` and `zeta.txt`, and `other.txt`. Without `monitorsFolders`, no
/// folder is watched.
@MainActor
private struct TreeView {
    let folder: TemporaryFolder
    let pane: Pane
    let controller: BrowserWindowController
    let paneController: PaneViewController

    init(
        _ paths: [String] = [
            "a.txt", "docs/", "docs/inner.txt", "docs/sub/", "docs/sub/deep.txt",
            "docs/zeta.txt", "other.txt",
        ], monitorsFolders: Bool = true
    ) async throws {
        folder = try TemporaryFolder("ListTreeViewTests")
        for path in paths {
            let url = folder.url.appending(path: path)
            if path.hasSuffix("/") {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            } else {
                try Data(path.utf8).write(to: url)
            }
        }
        let settings = untouchedSettings()
        // Recent listings on, as the app has them, so Back shows a folder's kept rows at once.
        let pane = Pane(
            location: Location(path: folder.url.path),
            service: ListingService(recentListings: RecentListings()),
            systemActions: StubSystemActions(), settings: settings, isFocused: true)
        self.pane = pane
        let queue = FileOperationQueue(prompts: .unexpected) { _ in }
        var made: [PaneViewController] = []
        controller = BrowserWindowController(
            workspace: Workspace(tab: Tab(pane: pane)), workspaces: WorkspaceList(),
            favorites: Favorites(settings: settings),
            volumes: StubSidebarVolumes([]).list(), settings: settings, fileOperations: queue,
            clipboard: CutState(clipboard: MemoryClipboard()),
            takePaneController: { _, pane in
                let controller = PaneViewController(
                    pane: pane, iconCache: .shared, formatter: .init(),
                    tableView: ListingTableView(), monitorsFolders: monitorsFolders)
                made.append(controller)
                return controller
            })
        let window = try #require(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        paneController = try #require(made.first)
        list.tableView.registry = try AppCommands.registry()
        // No real event is being handled: no modifier is held unless a test says so.
        list.currentModifierFlags = { [] }
        await settle { pane.state.isLoaded && (pane.monitor != nil || !monitorsFolders) }
    }

    var list: ListingViewController { paneController.listingViewController }
    var table: ListingTableView { list.tableView }

    /// The expanded folder `docs`'s pane.
    var docs: Pane {
        get throws { try #require(pane.listTree?.branch(named: "docs", in: pane)).pane }
    }

    func url(_ path: String) -> URL { folder.url.appending(path: path) }

    /// The table's rows: each one's name and depth, as the list shows them.
    var rows: [Row] {
        (0..<table.numberOfRows).compactMap { row in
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

    /// The name cell of `name`'s row, laid out as on screen.
    func nameCell(_ name: String) throws -> ListingNameCellView {
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        table.layoutSubtreeIfNeeded()
        let column = table.column(withIdentifier: SortColumn.name.identifier)
        return try #require(
            table.view(atColumn: column, row: try row(name), makeIfNecessary: true)
                as? ListingNameCellView)
    }

    /// Stops every monitor before the folder goes.
    func stop() {
        pane.monitor?.stop()
        for branch in pane.listTree?.branchPanes ?? [] { branch.monitor?.stop() }
    }
}

@MainActor
private func selectAlone(_ name: String, in pane: Pane) {
    pane.select(Selection([ExactName(name)], cursor: ExactName(name)))
}

/// The settled names `pane` has selected; empty while the selection settles.
@MainActor
private func selectedNames(_ pane: Pane) -> Set<String> {
    guard pane.selection.isSettled, case .only(let names) = pane.selection.members else {
        return []
    }
    return Set(names.map(\.name))
}

private let docsOpen: [TreeView.Row] = [
    .init(name: "a.txt", depth: 0), .init(name: "docs", depth: 0),
    .init(name: "inner.txt", depth: 1), .init(name: "sub", depth: 1),
    .init(name: "zeta.txt", depth: 1), .init(name: "other.txt", depth: 0),
]

/// → on a folder shows its rows under it, a level in, sorted by the list's column; the
/// selection stays on the folder and its triangle points down.
@MainActor @Test func rightArrowOnAFolderShowsItsRowsIndentedUnderIt() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    selectAlone("docs", in: view.pane)

    view.table.run(ColumnCommands.intoFolder.id)

    await settle { view.rows.count == 6 }
    #expect(view.rows == docsOpen)
    let top = try view.nameCell("a.txt")
    let nested = try view.nameCell("inner.txt")
    let topText = try #require(top.textField).frame.minX
    let nestedText = try #require(nested.textField).frame.minX
    // Text fields may sit a hair off their whole points.
    #expect(abs(nestedText - topText - ListingCellLayout.indentPerLevel) < 0.01)
    let topIcon = try #require(top.imageView).frame.minX
    #expect(try #require(nested.imageView).frame.minX - topIcon == ListingCellLayout.indentPerLevel)
    let nestedName = view.list.nameFrame(atRow: try view.row("inner.txt")).minX
    let topName = view.list.nameFrame(atRow: try view.row("a.txt")).minX
    #expect(abs(nestedName - topName - ListingCellLayout.indentPerLevel) < 0.01)
    let triangle = try #require(try view.nameCell("docs").disclosureButton)
    #expect(!triangle.isHidden && triangle.state == .on)
    #expect(try #require(try view.nameCell("sub").disclosureButton).state == .off)
    #expect(try #require(top.disclosureButton).isHidden)
    #expect(selectedNames(view.pane) == ["docs"])
}

/// A file made on disk in an expanded folder shows in its rows: the folder's pane is watched.
@MainActor @Test func aFileMadeInAnExpandedFolderAppearsThroughItsMonitor() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    let docs = try view.docs
    await settle { view.rows.count == 6 && docs.monitor != nil }

    let url = view.url("docs/new.txt")
    try await Task.detached { try Data().write(to: url) }.value

    await settle { view.rows.contains(.init(name: "new.txt", depth: 1)) }
    #expect(try view.row("new.txt") == view.row("inner.txt") + 1)
}

/// An expanded folder whose volume mounts again is watched again, as the list's own folder is.
/// The folder stands for the volume's mount point: volume events place panes by path.
@MainActor @Test func aRemountedVolumeIsWatchedAgainInAnExpandedFolder() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    let docs = try view.docs
    await settle { view.rows.count == 6 && docs.monitor != nil }
    let mountPoint = view.url("docs").path

    VolumeEvents.willEject(at: mountPoint)
    #expect(docs.monitor == nil)
    #expect(view.pane.monitor != nil)
    VolumeEvents.didMount(at: mountPoint)
    await settle { docs.state.isLoaded && docs.monitor != nil }
    let url = view.url("docs/new.txt")
    try await Task.detached { try Data().write(to: url) }.value

    await settle { view.rows.contains(.init(name: "new.txt", depth: 1)) }
    #expect(try view.row("new.txt") == view.row("inner.txt") + 1)
}

#if DEBUG
    /// Each expanded folder's pane is looked at once to start its monitor, not at each of the
    /// list's changes: Expand All brings a change per folder, and a pass over every expanded
    /// folder at each one kept 801 folders on W3 from listing in 90 s.
    @MainActor @Test func expandingThreeHundredFoldersLooksAtEachOnceForItsMonitor() async throws {
        let names = (0..<300).map { String(format: "f%03d", $0) }
        let view = try await TreeView(names.map { $0 + "/" }, monitorsFolders: false)
        let lookedAt = view.paneController.branchesLookedAt

        for name in names { view.pane.expand(name) }

        await settle {
            let tree = view.pane.listTree
            return tree?.branchPanes.count == names.count
                && tree?.branchPanes.allSatisfy { tree?.listing(of: $0) != nil } == true
        }
        #expect(view.paneController.branchesLookedAt - lookedAt == names.count)
    }
#endif

/// ← on an expanded folder takes its rows away; on a row inside it, it selects the folder's
/// row and a second ← collapses it, as Finder's does.
@MainActor @Test func leftArrowCollapsesTheSelectedFolder() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows.count == 6 }
    selectAlone("docs", in: view.pane)

    view.table.run(ColumnCommands.toParent.id)

    #expect(view.rows.map(\.name) == ["a.txt", "docs", "other.txt"])
    view.pane.expand("docs")
    await settle { view.rows.count == 6 }
    selectAlone("inner.txt", in: try view.docs)
    view.table.run(ColumnCommands.toParent.id)
    #expect(view.rows.count == 6)
    #expect(view.table.selectedRowIndexes == [1])
    view.table.run(ColumnCommands.toParent.id)
    #expect(view.rows.map(\.name) == ["a.txt", "docs", "other.txt"])
}

/// A click on a folder's triangle expands it and a second collapses it, and the selection
/// stays where it was; an Option-click expands every folder below it too.
@MainActor @Test func aClickOnATriangleTogglesItsFolderAndKeepsTheSelection() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    selectAlone("a.txt", in: view.pane)
    await settle { selectedNames(view.pane) == ["a.txt"] }

    try #require(try view.nameCell("docs").disclosureButton).performClick(nil)

    await settle { view.rows.count == 6 }
    #expect(view.rows == docsOpen)
    #expect(selectedNames(view.pane) == ["a.txt"])
    #expect(view.table.selectedRowIndexes == [try view.row("a.txt")])
    try #require(try view.nameCell("docs").disclosureButton).performClick(nil)
    #expect(view.rows.map(\.name) == ["a.txt", "docs", "other.txt"])
    #expect(selectedNames(view.pane) == ["a.txt"])

    view.list.currentModifierFlags = { .option }
    try #require(try view.nameCell("docs").disclosureButton).performClick(nil)

    await settle { view.rows.contains(.init(name: "deep.txt", depth: 2)) }
    #expect(selectedNames(view.pane) == ["a.txt"])
}

/// Option-→ expands the selected folder and every folder below it; Option-← collapses it and
/// forgets them, so a plain → then shows its own rows alone.
@MainActor @Test func expandAllAndCollapseAllActOnTheSubtree() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    selectAlone("docs", in: view.pane)

    view.table.run(ViewCommands.expandAll.id)

    await settle { view.rows.count == 7 }
    #expect(try view.row("deep.txt") == view.row("sub") + 1)
    #expect(view.rows[try view.row("deep.txt")].depth == 2)
    view.table.run(ViewCommands.collapseAll.id)
    #expect(view.rows.count == 3)
    view.table.run(ColumnCommands.intoFolder.id)
    await settle { view.rows.count == 6 }
    #expect(view.rows == docsOpen)
}

/// Rename on a row of an expanded folder renames that folder's file, through the name field
/// over its row.
@MainActor @Test func renameOnANestedRowRenamesTheNestedFile() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows.count == 6 }
    let docs = try view.docs
    selectAlone("inner.txt", in: docs)
    await settle { selectedNames(docs) == ["inner.txt"] && docs.monitor != nil }
    #expect(view.table.canRunCommand(FileCommands.rename.id))

    view.table.run(FileCommands.rename.id)

    let rename = view.list.renameField
    #expect(rename.isEditing)
    #expect(rename.field.stringValue == "inner.txt")
    let field = rename.field.frame
    let name = view.list.nameFrame(atRow: try view.row("inner.txt"))
    let clip = try #require(view.table.enclosingScrollView?.contentView)
    #expect(clip.convert(name, from: view.table).minX == field.minX)
    let editor = try #require(view.controller.window?.firstResponder as? NSTextView)
    editor.insertText("renamed", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(
        rename.control(
            rename.field, textView: editor,
            doCommandBy: #selector(NSResponder.insertNewline(_:))))

    await settle { FileManager.default.fileExists(atPath: view.url("docs/renamed.txt").path) }
    #expect(!FileManager.default.fileExists(atPath: view.url("docs/inner.txt").path))
    #expect(FileManager.default.fileExists(atPath: view.url("a.txt").path))
    await settle { view.rows.contains(.init(name: "renamed.txt", depth: 1)) }
    await settle { selectedNames(docs) == ["renamed.txt"] }
}

/// A click on a row just after a patch in an expanded folder above it moved the rows below
/// selects the row clicked, in its own folder's pane.
@MainActor @Test func aClickRightAfterAPatchAboveSelectsTheRowClicked() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    let docs = try view.docs
    await settle { view.rows.count == 6 && docs.monitor != nil }
    let url = view.url("docs/added.txt")
    try await Task.detached { try Data().write(to: url) }.value
    await settle { view.rows.count == 7 }

    view.table.selectRowIndexes([try view.row("other.txt")], byExtendingSelection: false)

    await settle { selectedNames(view.pane) == ["other.txt"] }
    #expect(docs.selection.isEmpty)
    view.table.selectRowIndexes([try view.row("zeta.txt")], byExtendingSelection: false)
    await settle { selectedNames(docs) == ["zeta.txt"] }
    #expect(view.pane.selection.isEmpty)
    #expect(view.table.selectedRowIndexes == [try view.row("zeta.txt")])
}

/// A Shift-click from a row of an expanded folder to a row below it selects in both folders.
@MainActor @Test func aShiftClickAcrossAFolderBorderSelectsInBothFolders() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows.count == 6 }
    let docs = try view.docs
    selectAlone("zeta.txt", in: docs)
    view.list.currentModifierFlags = { .shift }

    view.table.selectRowIndexes(
        IndexSet(try view.row("zeta.txt")...(try view.row("other.txt"))),
        byExtendingSelection: false)

    await settle {
        selectedNames(docs) == ["zeta.txt"] && selectedNames(view.pane) == ["other.txt"]
    }
    #expect(view.pane.listTree?.selectionPane == nil)
    #expect(docs.selection.anchor == ExactName("zeta.txt"))
}

/// Go to Item on a row of an expanded folder scrolls that row to the middle of the list.
@MainActor @Test func goToItemInAnExpandedFolderCentersItsRow() async throws {
    let names = (0..<200).map { "docs/f\(1000 + $0).txt" }
    let view = try await TreeView(["docs/"] + names + ["zz.txt"])
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows.count == 202 }
    let row = try view.row("f1150.txt")
    #expect(!view.table.visibleRect.intersects(view.table.rect(ofRow: row)))

    try view.docs.jump(to: "f1150.txt")

    let visible = view.table.visibleRect
    let middle = view.table.rect(ofRow: row).midY
    #expect(middle > visible.minY + visible.height / 4)
    #expect(middle < visible.maxY - visible.height / 4)
}

/// The rows of `docsOpen` with `sub` expanded too.
private let subOpen: [TreeView.Row] = [
    .init(name: "a.txt", depth: 0), .init(name: "docs", depth: 0),
    .init(name: "inner.txt", depth: 1), .init(name: "sub", depth: 1),
    .init(name: "deep.txt", depth: 2), .init(name: "zeta.txt", depth: 1),
    .init(name: "other.txt", depth: 0),
]

/// Expands `docs` and `sub` in `view`'s list and selects `deep.txt` alone in `sub`'s rows.
@MainActor
private func openTwoLevels(in view: TreeView) async throws {
    view.pane.expand("docs")
    await settle { view.rows.count == 6 }
    try view.docs.expand("sub")
    await settle { view.rows == subOpen }
    let sub = try #require(view.pane.listTree?.branch(named: "sub", in: try view.docs)).pane
    selectAlone("deep.txt", in: sub)
    await settle { view.table.selectedRowIndexes == [4] }
}

/// Back and Forward through their commands to a folder left with two levels expanded show both
/// levels again, the nested row under the cursor selected in the table.
@MainActor @Test func backAndForwardShowTheFoldersExpandedAndTheNestedCursor() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    let sub = Location(path: view.url("docs/sub").path)
    view.pane.navigate(to: sub)
    await settle { view.pane.state.isLoaded && view.rows.map(\.name) == ["deep.txt"] }
    view.pane.navigate(to: Location(path: view.folder.url.path))
    await settle { view.pane.state.isLoaded && view.rows.count == 3 }
    try await openTwoLevels(in: view)

    view.table.run(NavigationCommands.back.id)
    await settle { view.pane.location == sub && view.rows.map(\.name) == ["deep.txt"] }
    view.table.run(NavigationCommands.forward.id)

    await settle { view.rows == subOpen }
    await settle { view.table.selectedRowIndexes == [4] }
    #expect(view.pane.listTree?.cursorPane.location == sub)
    view.pane.navigate(to: sub)
    await settle { view.pane.location == sub && view.rows.map(\.name) == ["deep.txt"] }
    view.table.run(NavigationCommands.back.id)
    await settle { view.rows == subOpen }
    await settle { view.table.selectedRowIndexes == [4] }
}

/// Back in the list from column view at the folder it left, the folders it had expanded show
/// again, with the nested row under the cursor selected, as Finder keeps them through a switch
/// of view. A list that comes back after the columns' selection changed keeps the folders and
/// takes the columns' selection alone.
@MainActor @Test func switchingToColumnsAndBackShowsTheFoldersAndTheSelection() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    try await openTwoLevels(in: view)

    view.pane.setViewMode(.column)
    #expect(view.pane.listTree == nil)
    view.pane.setViewMode(.list)

    await settle { view.rows == subOpen }
    await settle { view.table.selectedRowIndexes == [4] }
    #expect(try #require(try view.nameCell("sub").disclosureButton).state == .on)
    view.pane.setViewMode(.column)
    let column = try #require(view.pane.columnTrail?.focused.pane)
    await settle { column.state.isLoaded }
    selectAlone("a.txt", in: column)
    view.pane.setViewMode(.list)
    await settle { view.rows == subOpen }
    await settle { view.table.selectedRowIndexes == [0] }
    #expect(view.pane.listTree?.cursorPane === view.pane)
}

/// A selection across levels, made with Shift-↓ from a nested row to a row of the list's own,
/// comes back whole from columns left as they opened: both parts, the cursor and the anchor.
@MainActor @Test func aSelectionAcrossLevelsComesBackWholeFromColumns() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows == docsOpen }
    selectAlone("zeta.txt", in: try view.docs)
    view.table.run(SelectionCommands.extendDown.id)
    await settle { view.table.selectedRowIndexes == [4, 5] }

    view.pane.setViewMode(.column)
    let column = try #require(view.pane.columnTrail?.focused.pane)
    await settle { column.state.isLoaded }
    view.pane.setViewMode(.list)

    await settle { view.rows == docsOpen }
    await settle { view.table.selectedRowIndexes == [4, 5] }
    let docs = try view.docs
    #expect(selectedNames(docs) == ["zeta.txt"])
    #expect(selectedNames(view.pane) == ["other.txt"])
    #expect(view.pane.listTree?.cursorPane === view.pane)
    #expect(view.pane.selection.cursor == ExactName("other.txt"))
    #expect(docs.selection.anchor == ExactName("zeta.txt"))
    // Shift-↑ from there shrinks the selection back to the anchor's row.
    view.table.run(SelectionCommands.extendUp.id)
    await settle { view.table.selectedRowIndexes == [4] }
}

/// The other way: a selection made with Shift-↓ from a folder's row onto its first nested row,
/// the anchor in the list's own rows and the cursor nested, comes back whole from columns.
@MainActor @Test func aSelectionIntoAFolderComesBackWholeFromColumns() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows == docsOpen }
    selectAlone("docs", in: view.pane)
    view.table.run(SelectionCommands.extendDown.id)
    await settle { view.table.selectedRowIndexes == [1, 2] }

    view.pane.setViewMode(.column)
    let column = try #require(view.pane.columnTrail?.focused.pane)
    await settle { column.state.isLoaded }
    view.pane.setViewMode(.list)

    await settle { view.rows == docsOpen }
    await settle { view.table.selectedRowIndexes == [1, 2] }
    let docs = try view.docs
    #expect(view.pane.listTree?.cursorPane === docs)
    #expect(docs.selection.cursor == ExactName("inner.txt"))
    #expect(view.pane.selection.anchor == ExactName("docs"))
    view.table.run(SelectionCommands.extendUp.id)
    await settle { view.table.selectedRowIndexes == [1] }
}

/// A split's new pane shows the folders its source shows expanded, with the nested row under
/// the cursor selected.
@MainActor @Test func aSplitsNewPaneShowsTheFoldersItsSourceShowsExpanded() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    try await openTwoLevels(in: view)
    let tab = try #require(view.pane.tab)

    let before = Set(tab.layout.panes)
    view.table.run(TilingCommands.splitRight.id)

    let id = try #require(Set(tab.layout.panes).subtracting(before).first)
    let copy = try #require(tab.panes[id])
    let list = try #require(view.controller.paneViewController(for: id)).listingViewController
    let rows = {
        (0..<list.tableView.numberOfRows).compactMap { row in
            list.item(atRow: row).map { TreeView.Row(name: $0.entry.name, depth: $0.depth) }
        }
    }
    await settle { rows() == subOpen }
    await settle { list.tableView.selectedRowIndexes == [4] }
    #expect(view.rows == subOpen)
    copy.monitor?.stop()
    for branch in copy.listTree?.branchPanes ?? [] { branch.monitor?.stop() }
}

/// A drag's spring-loaded folder that springs back shows the list as it was left: its folders
/// expanded, with the nested row under the cursor selected.
@MainActor @Test func aSpringBackShowsTheListsFoldersExpanded() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    try await openTwoLevels(in: view)

    view.pane.springOpen("docs")
    await settle { view.pane.state.isLoaded && view.rows.count == 3 }
    #expect(view.pane.location.name == "docs")
    view.pane.springBack()

    await settle { view.rows == subOpen }
    await settle { view.table.selectedRowIndexes == [4] }
}

/// Each row tells accessibility how deep it sits and whether its folder is open
/// (0040-list-accessibility.md).
@MainActor @Test func rowsReportTheirDisclosureLevelAndState() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows.count == 6 }
    view.controller.window?.contentView?.layoutSubtreeIfNeeded()
    view.table.layoutSubtreeIfNeeded()

    func rowView(_ name: String) throws -> NSTableRowView {
        try #require(view.table.rowView(atRow: try view.row(name), makeIfNecessary: false))
    }
    #expect(try rowView("inner.txt").accessibilityDisclosureLevel() == 1)
    #expect(try rowView("docs").accessibilityDisclosureLevel() == 0)
    #expect(try rowView("docs").isAccessibilityDisclosed())
    #expect(try !rowView("sub").isAccessibilityDisclosed())
}

/// A click on a triangle leaves the keys with the list, and accessibility reads it as a
/// disclosure triangle with a name (0040-list-accessibility.md).
@MainActor @Test func theTriangleTakesNoKeysAndHasAnAccessibilityName() async throws {
    let view = try await TreeView()
    defer { view.stop() }

    let triangle = try #require(try view.nameCell("docs").disclosureButton)

    #expect(triangle.refusesFirstResponder)
    #expect(!triangle.acceptsFirstResponder)
    #expect(triangle.accessibilityRole() == .disclosureTriangle)
    #expect(triangle.accessibilityLabel() == ListingViewController.disclosureLabel)
}

/// Typing "ac" where "a" lands in an expanded folder's rows keeps the "a": the query goes on in
/// the list's rows.
@MainActor @Test func typeSelectGoesOnWhenItsFirstLetterLandsInAFolder() async throws {
    let view = try await TreeView(["docs/", "docs/ab.txt", "docs/ac.txt", "zz.txt"])
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows.count == 4 }
    var beeps = 0
    view.table.beep = { beeps += 1 }

    view.table.keyDown(with: try keyEvent("a"))
    view.table.keyDown(with: try keyEvent("c"))

    #expect(view.table.typeSelect.query == "ac")
    #expect(try view.docs.selectedEntries.map(\.name) == ["ac.txt"])
    #expect(beeps == 0)
}

/// The status bar counts a selection in an expanded folder's rows.
@MainActor @Test func theStatusBarCountsANestedSelection() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows.count == 6 }

    selectAlone("inner.txt", in: try view.docs)

    await settle { view.controller.statusBar.text.hasPrefix("1 of 3 selected") }
}

/// The row menu of a nested row selects that row in its own folder, and Copy, services and
/// Quick Look take its file.
@MainActor @Test func theRowMenuServicesAndQuickLookTakeANestedRowsFile() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows.count == 6 }
    let docs = try view.docs

    _ = view.list.contextMenu(forRow: try view.row("zeta.txt"))

    await settle { selectedNames(docs) == ["zeta.txt"] }
    #expect(view.pane.selection.isEmpty)
    #expect(view.list.validRequestor(forSendType: .fileURL, returnType: nil) != nil)
    let pasteboard = testPasteboard()
    defer { pasteboard.releaseGlobally() }
    #expect(view.list.writeSelection(to: pasteboard, types: [.fileURL]))
    #expect(
        PasteboardFileClipboard(pasteboard: pasteboard).fileURLs().map(\.path)
            == [view.url("docs/zeta.txt").path])
    let quickLook = view.list.quickLook
    quickLook.begin(StubPanel())
    #expect(quickLook.itemCount == 1)
    #expect(quickLook.url(at: 0).path == view.url("docs/zeta.txt").path)
    quickLook.end()
}

/// A drop on a folder among an expanded folder's rows goes into it; on any other of its rows,
/// on a file or between rows, it goes into the expanded folder (ListTreeAcrossFoldersTests
/// drops one there).
@MainActor @Test func everyNestedRowTakesADrop() async throws {
    let view = try await TreeView()
    defer { view.stop() }
    view.pane.expand("docs")
    await settle { view.rows.count == 6 }
    let mounts = MountTable(read: {
        [VolumeIdentity(device: "/dev/disk3s1", mountPoint: "/", kind: .local)]
    })
    await settle { mounts.isRead }
    view.list.mountTable = mounts
    let source = try TemporaryFolder("ListTreeViewTests-source")
    let file = source.url.appending(path: "x.txt")
    try Data().write(to: file)

    let pasteboard = testPasteboard()
    defer { pasteboard.releaseGlobally() }
    let info = dragInfo(of: [file], on: pasteboard)
    func validate(_ name: String, _ operation: NSTableView.DropOperation) throws
        -> NSDragOperation
    {
        view.list.tableView(
            view.table, validateDrop: info, proposedRow: try view.row(name),
            proposedDropOperation: operation)
    }
    #expect(try validate("sub", .on) != [])
    #expect(try validate("zeta.txt", .on) != [])
    #expect(try validate("zeta.txt", .above) != [])
    #expect(try validate("other.txt", .on) != [])
}

/// Stands in for the system Quick Look panel, which never shows.
@MainActor
private final class StubPanel: PreviewPanel {
    var currentPreviewItemIndex = 0
    func reloadData() {}
}
