import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser

/// `/t` holds folders `docs` and `other` and files `a.txt` and `z.txt`; `/t/docs` holds
/// `inner.txt`, a folder `sub` and `x.txt`; `/t/docs/sub` holds `deep.txt`.
private let folders: [String: [DirectoryEntry]] = [
    "/": [folder("t")],
    "/t": [folder("docs"), folder("other"), file("a.txt"), file("z.txt")],
    "/t/docs": [file("inner.txt"), folder("sub"), file("x.txt")],
    "/t/docs/sub": [file("deep.txt")],
    "/t/other": [file("o.txt")],
]

/// A list pane at `/t`, loaded, with `docs` expanded: `a.txt`, `docs`, `inner.txt`, `sub`,
/// `x.txt`, `other`, `z.txt`.
@MainActor
private func expandedPane() async -> PaneFixture {
    let fixture = PaneFixture(at: "/t", folders: folders)
    await settle { fixture.pane.state.isLoaded }
    fixture.pane.expand("docs")
    await settle { fixture.pane.listTree?.count == 7 }
    return fixture
}

@MainActor
private func tree(_ pane: Pane) -> ListTree {
    guard let tree = pane.listTree else { preconditionFailure("the pane has no tree") }
    return tree
}

@MainActor
private func branchPane(_ name: String, in pane: Pane, of owner: Pane) -> Pane {
    guard let branch = tree(owner).branch(named: name, in: pane) else {
        preconditionFailure("\(name) isn't expanded")
    }
    return branch.pane
}

@MainActor
private func selected(_ pane: Pane) -> [String] {
    pane.selectedEntries.map(\.name)
}

@MainActor
private func selectAlone(_ name: String, in pane: Pane) {
    pane.select(Selection([ExactName(name)], cursor: ExactName(name)))
}

// MARK: - Moves over flat rows

@MainActor @Test func downFromAFoldersLastChildLandsOnTheParentsNextRow() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("x.txt", in: docs)
    #expect(pane.commandPane === docs)

    pane.commandPane.moveSelection(by: 1)

    #expect(selected(pane) == ["other"])
    #expect(docs.selection.isEmpty)
    #expect(pane.commandPane === pane)
    pane.commandPane.moveSelection(by: -1)
    #expect(selected(docs) == ["x.txt"])
    #expect(pane.selection.isEmpty)
    #expect(pane.commandPane === docs)
}

@MainActor @Test func homeEndAndPagesMoveOverTheTreesFlatRows() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    // The view sets the list pane's row count; a branch's own is never set.
    pane.visibleRowCount = 3

    pane.commandPane.selectLastRow(byKey: true)
    #expect(selected(pane) == ["z.txt"])
    pane.commandPane.selectFirstRow(byKey: true)
    #expect(selected(pane) == ["a.txt"])
    pane.commandPane.moveSelection(byPages: 1)
    #expect(selected(docs) == ["sub"])
    #expect(pane.selection.isEmpty)
    pane.commandPane.moveSelection(byPages: 1)
    #expect(selected(pane) == ["z.txt"])
    pane.commandPane.moveSelection(byPages: -1)
    #expect(selected(docs) == ["sub"])
}

@MainActor @Test func shiftDownAcrossABorderSelectsInTwoPanes() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("x.txt", in: docs)
    #expect(tree(pane).selectionPane != nil)

    pane.commandPane.moveSelection(by: 1, extending: true)

    #expect(selected(docs) == ["x.txt"])
    #expect(selected(pane) == ["other"])
    #expect(tree(pane).selectionPane == nil)
    // No one pane holds the whole selection, so commands go to the list pane, which reads
    // every folder's part.
    #expect(pane.commandPane === pane)
    pane.commandPane.moveSelection(by: -1, extending: true)
    #expect(selected(docs) == ["x.txt"])
    #expect(pane.selection.isEmpty)
    #expect(tree(pane).selectionPane != nil)
    #expect(pane.commandPane === docs)
    // Up past the folder's first row takes in the folder's own row, from the anchor.
    pane.commandPane.moveSelection(by: -3, extending: true)
    #expect(selected(docs) == ["inner.txt", "sub", "x.txt"])
    #expect(selected(pane) == ["docs"])
    #expect(pane.selection.cursor == ExactName("docs"))
}

@MainActor @Test func selectAllThenAPatchAddingAChildRowLeavesItUnselected() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)

    pane.commandPane.selectAll()

    #expect(selected(pane) == ["a.txt", "docs", "other", "z.txt"])
    #expect(selected(docs) == ["inner.txt", "sub", "x.txt"])
    #expect(tree(pane).selectionPane == nil)
    docs.apply(.patches([.update(file("new.txt"))]), at: docs.location)
    await settle { tree(pane).count == 8 }
    #expect(selected(docs) == ["inner.txt", "sub", "x.txt"])
}

@MainActor @Test func typeToSelectFindsRowsInEveryLevelInFlatOrder() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)

    #expect(SelectionCommands.selectFirstRow(startingWith: "inn", in: .init(pane: pane)))
    #expect(selected(docs) == ["inner.txt"])
    #expect(pane.commandPane === docs)
    // `deep.txt` is in a folder that isn't expanded, so it has no row.
    #expect(!SelectionCommands.selectFirstRow(startingWith: "dee", in: .init(pane: docs)))
    #expect(SelectionCommands.selectFirstRow(startingWith: "o", in: .init(pane: docs)))
    #expect(selected(pane) == ["other"])
    #expect(docs.selection.isEmpty)
}

@MainActor @Test func goToItemInABranchSelectsThereAloneAndCentersTheList() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("a.txt", in: pane)
    let request = pane.centeringRequest

    docs.jump(to: "x.txt")

    #expect(selected(docs) == ["x.txt"])
    #expect(pane.selection.isEmpty)
    #expect(pane.centeringRequest == request + 1)
}

// MARK: - Undo Selection

/// Each folder's selected names, the list's own under its folder, and where the cursor is.
@MainActor
private func treeSelection(_ fixture: PaneFixture) -> (names: [String: [String]], cursor: Int?) {
    let tree = tree(fixture.pane)
    var names: [String: [String]] = [:]
    for item in tree.selectedItems(outermost: false) {
        names[item.pane.location.folderPath, default: []].append(item.entry.name)
    }
    return (names, tree.cursorRow)
}

/// Shift-↓ from the list's own row into an expanded folder's selects in two folders; Undo
/// Selection puts back the list's row alone with the cursor on it, and Redo Selection the two
/// rows with the cursor in the folder. The held key's repeats join its press's step.
@MainActor @Test func undoSelectionAfterAShiftDownAcrossLevelsPutsBackTheRowItLeft() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let tab = fixture.tab
    selectAlone("docs", in: pane)

    pane.moveSelection(by: 1, extending: true)
    #expect(treeSelection(fixture) == (["/t": ["docs"], "/t/docs": ["inner.txt"]], 2))
    pane.moveSelection(by: 1, extending: true, isKeyRepeat: true)
    #expect(treeSelection(fixture).cursor == 3)
    #expect(tab.canUndoSelection)

    tab.undoSelection()
    #expect(treeSelection(fixture) == (["/t": ["docs"]], 1))
    #expect(tree(pane).cursorPane === pane)
    // A click that changes nothing is no step, so the way forward stays.
    tree(pane).select(rows: [1], cursorRow: 1, keepsAnchor: false, as: .once)
    #expect(tab.canRedoSelection)
    tab.redoSelection()
    #expect(treeSelection(fixture) == (["/t": ["docs"], "/t/docs": ["inner.txt", "sub"]], 3))
    #expect(tree(pane).cursorPane === branchPane("docs", in: pane, of: pane))
    // A move on from there goes from the cursor Redo Selection put back.
    pane.moveSelection(by: 1, extending: true)
    #expect(treeSelection(fixture).cursor == 4)
}

/// A step whose cursor and part of its selection were in a folder collapsed since restores
/// the part still shown, with no cursor, as one whose cursor's entry went; a step whose whole
/// selection was in it changes nothing shown, so it is skipped.
@MainActor @Test func aStepInACollapsedFolderRestoresThePartStillShown() async throws {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let tab = fixture.tab
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("x.txt", in: docs)
    tree(pane).select(rows: [0, 2], cursorRow: 2, keepsAnchor: false, as: .once)
    selectAlone("z.txt", in: pane)
    pane.collapse("docs")
    #expect(treeSelection(fixture) == (["/t": ["z.txt"]], 3))

    tab.undoSelection()

    #expect(treeSelection(fixture) == (["/t": ["a.txt"]], nil))
    // The step before, `x.txt` alone, is all in the collapsed folder.
    #expect(!tab.canUndoSelection)
    // Expanded again, the folder's rows show it, so it is restored.
    pane.expand("docs")
    await settle { tree(pane).count == 7 }
    #expect(tab.canUndoSelection)
    tab.undoSelection()
    #expect(treeSelection(fixture) == (["/t/docs": ["x.txt"]], 4))
}

/// A step that, resolved against the rows, would select just what is selected is skipped:
/// here the step's other row went from the folder.
@MainActor @Test func aStepThatWouldSelectWhatIsSelectedIsSkipped() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    pane.select(Selection([ExactName("a.txt"), ExactName("z.txt")], cursor: ExactName("z.txt")))
    selectAlone("z.txt", in: pane)
    #expect(fixture.tab.canUndoSelection)

    pane.apply(.patches([.remove(name: "a.txt")]), at: pane.location)
    await settle { tree(pane).count == 6 }

    #expect(!fixture.tab.canUndoSelection)
}

/// A step recorded before the first expand restores into the list pane, emptying the
/// expanded folder's part.
@MainActor @Test func aStepFromBeforeTheTreeRestoresTheListsRowsAlone() async {
    let fixture = PaneFixture(at: "/t", folders: folders)
    let pane = fixture.pane
    await settle { pane.state.isLoaded }
    selectAlone("a.txt", in: pane)
    selectAlone("z.txt", in: pane)
    pane.expand("docs")
    await settle { tree(pane).count == 7 }
    selectAlone("x.txt", in: branchPane("docs", in: pane, of: pane))

    fixture.tab.undoSelection()
    #expect(treeSelection(fixture) == (["/t": ["z.txt"]], 6))
    fixture.tab.undoSelection()
    #expect(treeSelection(fixture) == (["/t": ["a.txt"]], 0))
}

// MARK: - Rows that go

@MainActor @Test func collapseDeselectsTheRowsItHidesAndLeavesTheCursorOnTheFolder() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("inner.txt", in: docs)

    pane.collapse("docs")

    #expect(pane.selection.isEmpty)
    #expect(pane.commandPane === pane)
    #expect(tree(pane).selectionPane != nil)
    // The folder isn't selected, but the next move starts from its row.
    pane.commandPane.moveSelection(by: 1)
    #expect(selected(pane) == ["other"])
}

@MainActor @Test func aCollapseKeepsTheSelectionInRowsItDoesntHide() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("x.txt", in: docs)
    pane.commandPane.moveSelection(by: 1, extending: true)

    pane.collapse("docs")

    #expect(selected(pane) == ["other"])
    #expect(tree(pane).selectionPane != nil)
    #expect(pane.commandPane === pane)
}

@MainActor @Test func typingAFilterDeselectsTheRowsInsideABranch() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("x.txt", in: docs)

    // The filter field types into the pane commands act on, which hands it to the list.
    pane.commandPane.setFilter("t")

    #expect(pane.filter.text == "t")
    #expect(docs.filter.isEmpty)
    await settle { docs.isClosed }
    #expect(pane.commandPane === pane)
    #expect(tree(pane).selectionPane != nil)
    #expect(!selected(pane).contains("x.txt"))
    pane.setFilter("")
    await settle { tree(pane).count == 7 }
    let reopened = branchPane("docs", in: pane, of: pane)
    #expect(reopened.selection.isEmpty)
}

// MARK: - A branch's navigation goes to the list pane

@MainActor @Test func goToParentBackAndOpenFromABranchMoveTheListPane() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("sub", in: docs)
    #expect(docs.tab === fixture.tab)

    pane.commandPane.openSelection()

    #expect(pane.location == Location(path: "/t/docs/sub"))
    #expect(pane.listTree == nil && docs.isClosed)
    #expect(pane.commandPane.canGoBack)
    pane.navigate(to: Location(path: "/t"))
    await settle { pane.state.isLoaded && pane.location == Location(path: "/t") }
    pane.expand("docs")
    await settle { tree(pane).count == 7 }
    let again = branchPane("docs", in: pane, of: pane)
    selectAlone("x.txt", in: again)
    again.goBack()
    #expect(pane.location == Location(path: "/t/docs/sub"))
    pane.goBack()
    await settle { pane.state.isLoaded && pane.location == Location(path: "/t") }
    pane.expand("docs")
    await settle { tree(pane).count == 7 }
    branchPane("docs", in: pane, of: pane).goToParent()
    #expect(pane.location == Location(path: "/"))
}

@MainActor @Test func sortViewModeAndNewFolderFromABranchActOnTheListPane() async throws {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("x.txt", in: docs)
    let context = CommandContext(pane: pane.commandPane)
    #expect(context.pane === docs)

    #expect(FileCommands.destination(in: context) === pane)
    #expect(FileCommands.hasDestinationFolder(context))
    try #require(AppCommands.binding(for: ViewCommands.sortByKind)).run(context)
    #expect(pane.sortColumn == .kind)
    await settle { docs.sortColumn == .kind }
    try #require(AppCommands.binding(for: ViewCommands.asColumns)).run(context)
    #expect(pane.viewMode == .column)
    #expect(docs.isClosed)
}

// MARK: - Open items of 0148

/// A plain collapse of a folder that is expanded but closed, as under a filter, forgets it, so
/// it doesn't open again when the filter clears; the folders expanded below it are kept.
@MainActor @Test func collapsingAFolderClosedByAFilterForgetsItButNotTheFoldersBelow() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    branchPane("docs", in: pane, of: pane).expand("sub")
    await settle { tree(pane).count == 8 }
    pane.setFilter("o")
    await settle { tree(pane).count == 2 }

    pane.collapse("docs")
    pane.setFilter("")

    await settle { tree(pane).count == 4 }
    await drainMainQueue()
    #expect(tree(pane).count == 4)
    pane.expand("docs")
    await settle { tree(pane).count == 8 }
}

/// Expand All stops when a filter closes its branches: the folders it reached come back
/// expanded once the filter clears, and their folder rows stay as they are.
@MainActor @Test func expandAllStopsAtAFilter() async {
    let fixture = PaneFixture(
        at: "/e",
        folders: [
            "/e": [folder("docs")], "/e/docs": [folder("sub")], "/e/docs/sub": [folder("deeper")],
            "/e/docs/sub/deeper": [file("f")],
        ], held: true)
    let pane = fixture.pane
    for path in ["/e", "/e/docs", "/e/docs/sub/deeper"] { fixture.lister.release(path) }
    await settle { pane.state.isLoaded }
    pane.expand("docs", all: true)
    await settle { tree(pane).branch(named: "docs", in: pane) != nil }
    #expect(await fixture.lister.waitForCall("/e/docs/sub"))

    pane.setFilter("zz")
    await settle { tree(pane).count == 0 }
    pane.setFilter("")
    fixture.lister.release("/e/docs/sub")

    await settle { tree(pane).count == 3 }
    await drainMainQueue()
    #expect(tree(pane).count == 3)
}

/// Only a server's own listing tells which of its rows are there; kept rows at a server, which
/// may not be all its shares, don't.
@MainActor @Test func keptRowsAtAServerDontTellWhichFoldersWent() async {
    let listing = await Task.detached { Listing([folder("main")]) }.value
    let kept = ListingState.KeptRows(listing: listing, listedAt: Date(), isComplete: false)

    #expect(ListTree.decides(.serverListed(listing, .unmatchedMounts)))
    #expect(!ListTree.decides(.offline(kept)))
    #expect(!ListTree.decides(.slow(kept)))
}

#if DEBUG
    /// `count` files `w0000` on, with `prefix` for `w`.
    private func wideEntries(_ count: Int, prefix: String) -> [DirectoryEntry] {
        (0..<count).map { file(String(format: "\(prefix)%04d", $0)) }
    }

    /// The per-entry selection work every pane of `tree` has done on the main thread.
    @MainActor
    private func selectionWork(_ panes: [Pane]) -> Int {
        panes.reduce(0) { $0 + $1.mainSelectionWork }
    }

    /// B6: a move over a tree costs the rows that change. With 4,000 rows in each of two
    /// branches and all of them selected, plain and extending moves across a border do no work
    /// per entry.
    @MainActor @Test func aMoveAcrossBranchesCostsTheRowsThatChange() async {
        let fixture = PaneFixture(
            at: "/w",
            folders: [
                "/w": [folder("b1"), folder("b2")], "/w/b1": wideEntries(4_000, prefix: "p"),
                "/w/b2": wideEntries(4_000, prefix: "q"),
            ])
        let pane = fixture.pane
        await settle { pane.state.isLoaded }
        pane.expand("b1")
        pane.expand("b2")
        await settle { tree(pane).count == 8_002 }
        let b1 = branchPane("b1", in: pane, of: pane)
        let b2 = branchPane("b2", in: pane, of: pane)
        let panes = [pane, b1, b2]
        pane.commandPane.selectAll()
        selectAlone("p3999", in: b1)
        let work = selectionWork(panes)
        let treeWork = tree(pane).mainWork

        pane.commandPane.moveSelection(by: 2, extending: true)
        #expect(selected(b2) == ["q0000"])
        pane.commandPane.moveSelection(by: -1)
        pane.commandPane.moveSelection(by: 1)
        #expect(selected(b2) == ["q0000"])

        #expect(selectionWork(panes) - work < 40)
        #expect(tree(pane).mainWork - treeWork < 200)
    }

    /// The rows the list highlights after Select All over two wide expanded folders are every
    /// flat row, found a run at a time, with no work per row.
    @MainActor @Test func theSelectedRowsOfSelectAllCostARunPerFolder() async {
        let fixture = PaneFixture(
            at: "/w",
            folders: [
                "/w": [folder("b1"), folder("b2")], "/w/b1": wideEntries(4_000, prefix: "p"),
                "/w/b2": wideEntries(4_000, prefix: "q"),
            ])
        let pane = fixture.pane
        await settle { pane.state.isLoaded }
        pane.expand("b1")
        pane.expand("b2")
        await settle { tree(pane).count == 8_002 }
        pane.commandPane.selectAll()
        let treeWork = tree(pane).mainWork

        #expect(tree(pane).selectedRows == IndexSet(integersIn: 0..<8_002))
        #expect(tree(pane).selectedCount == 8_002)

        #expect(tree(pane).mainWork - treeWork < 100)
    }

    /// B8: a sort with every row selected and a folder expanded. The list pane reports its
    /// sorted rows a queue hop before the tree maps them, and the view and the status bar read
    /// the selected rows at that report; with the selection unchanged, those are the rows it
    /// had in the rows the tree shows, found with no work per row (TV.11).
    @MainActor @Test func aSortUnderSelectAllFindsTheShownRowsWithNoWorkPerRow() async {
        let fixture = PaneFixture(
            at: "/w",
            folders: ["/w": [folder("b1")] + wideEntries(4_000, prefix: "p"), "/w/b1": []])
        let pane = fixture.pane
        await settle { pane.state.isLoaded }
        pane.expand("b1")
        await settle { tree(pane).listing(of: branchPane("b1", in: pane, of: pane)) != nil }
        var readWhileUnmapped = 0
        var rowsRead: [IndexSet] = []
        pane.onChange = {
            let rows = tree(pane).selectedRows
            if tree(pane).listing(of: pane)?.column != pane.state.listing?.column {
                readWhileUnmapped += 1
                rowsRead.append(rows)
            }
        }
        pane.commandPane.selectAll()
        let treeWork = tree(pane).mainWork

        pane.setSort(.size, ascending: false)
        await settle { tree(pane).listing(of: pane)?.column == .size }

        #expect(readWhileUnmapped > 0)
        #expect(rowsRead.allSatisfy { $0 == IndexSet(integersIn: 0..<4_001) })
        #expect(tree(pane).mainWork - treeWork < 100)
    }
#endif

// MARK: - The list's view

/// → with folders selected in the list's rows and in an expanded folder's expands each.
@MainActor @Test func expandingTheSelectedFoldersExpandsThemInEveryFolder() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("sub", in: docs)
    pane.commandPane.moveSelection(by: 2, extending: true)
    #expect(selected(pane) == ["other"])

    pane.expandSelectedFolders()

    await settle { tree(pane).count == 9 }
    #expect(tree(pane).branch(named: "sub", in: docs) != nil)
    #expect(tree(pane).branch(named: "other", in: pane) != nil)
    pane.collapseSelectedFolders()
    #expect(tree(pane).count == 7)
    #expect(tree(pane).branch(named: "other", in: pane) == nil)
}

/// ← on a file inside an expanded folder selects that folder's row and collapses nothing; ←
/// again, on the folder's row, collapses it, as Finder's does.
@MainActor @Test func leftOnARowInsideAFolderSelectsTheFolderThenCollapsesIt() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    selectAlone("x.txt", in: branchPane("docs", in: pane, of: pane))

    pane.collapseSelectedFolders()

    #expect(tree(pane).count == 7)
    #expect(selected(pane) == ["docs"])
    #expect(tree(pane).selectedRows == [1])
    #expect(tree(pane).cursorRow == 1)
    pane.collapseSelectedFolders()
    #expect(tree(pane).count == 4)
    #expect(selected(pane) == ["docs"])
}

/// ← on a row two levels down selects the inner folder's row; the next ← collapses it, the
/// next selects the outer folder's row and the last collapses that.
@MainActor @Test func leftWalksANestedRowUpALevelAtATime() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    docs.expand("sub")
    await settle { tree(pane).count == 8 }
    selectAlone("deep.txt", in: branchPane("sub", in: docs, of: pane))

    pane.collapseSelectedFolders()
    #expect(tree(pane).count == 8)
    #expect(selected(docs) == ["sub"])
    pane.collapseSelectedFolders()
    #expect(tree(pane).count == 7)
    #expect(selected(docs) == ["sub"])
    pane.collapseSelectedFolders()
    #expect(tree(pane).count == 7)
    #expect(selected(pane) == ["docs"])
    #expect(docs.selection.isEmpty)
    pane.collapseSelectedFolders()
    #expect(tree(pane).count == 4)
}

/// A click's flat rows go to their own folders' panes: rows of one folder are that folder's
/// alone, and rows across a border are each folder's part, with the cursor on the row clicked.
@MainActor @Test func aClicksRowsGoToTheirOwnFoldersPanes() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("a.txt", in: pane)
    // a.txt, docs, inner.txt, sub, x.txt, other, z.txt
    tree(pane).select(rows: [2], cursorRow: 2, keepsAnchor: false, as: .once)
    await settle { docs.selection.isSettled }
    #expect(selected(docs) == ["inner.txt"])
    #expect(pane.selection.isEmpty)

    tree(pane).select(rows: IndexSet(2...5), cursorRow: 5, keepsAnchor: true, as: .once)

    await settle { docs.selection.isSettled && pane.selection.isSettled }
    #expect(selected(docs) == ["inner.txt", "sub", "x.txt"])
    #expect(selected(pane) == ["other"])
    #expect(tree(pane).cursorPane === pane)
    #expect(tree(pane).cursorRow == 5)
    #expect(docs.selection.anchor == ExactName("inner.txt"))
    #expect(tree(pane).selectedRows == IndexSet(2...5))
}

/// A folder change the tree hasn't mapped yet, a click on a row the list shows while the tree
/// is that queue hop behind, and the row's name the click must select.
struct StaleClick: CustomTestStringConvertible, Sendable {
    let label: String
    let folder: String
    let patches: [FolderChange.Patch]
    let row: Int
    let name: String
    let folderClicked: String

    var testDescription: String { label }
}

/// With `docs` and `sub` expanded the list shows a.txt, docs, inner.txt, sub, deep.txt,
/// x.txt, other, z.txt; each change lands in a pane whose branch remaps across the queue.
private let staleClicks = [
    StaleClick(
        label: "a row added above, in the root", folder: "/t",
        patches: [.update(file("0.txt"))], row: 6, name: "other", folderClicked: "/t"),
    StaleClick(
        label: "rows removed above, in the root", folder: "/t",
        patches: [.remove(name: "a.txt"), .remove(name: "other")], row: 7, name: "z.txt",
        folderClicked: "/t"),
    StaleClick(
        label: "a row added above, in the same branch", folder: "/t/docs",
        patches: [.update(file("b.txt"))], row: 5, name: "x.txt", folderClicked: "/t/docs"),
    StaleClick(
        label: "a row added in a branch above, a click in a deeper one", folder: "/t/docs",
        patches: [.update(file("b.txt"))], row: 4, name: "deep.txt",
        folderClicked: "/t/docs/sub"),
    StaleClick(
        label: "the expanded folder shrinking, a click on a later root row",
        folder: "/t/docs", patches: [.remove(name: "inner.txt"), .remove(name: "x.txt")],
        row: 6, name: "other", folderClicked: "/t"),
]

/// The list's rows are the tree's, which map each pane's rows a queue hop after the pane has
/// them: a click in that gap selects the row clicked, and the list highlights it, not the row
/// now at its index in the pane.
@MainActor @Test(arguments: staleClicks)
func aClickWhileTheTreeIsAHopBehindSelectsTheRowClicked(_ click: StaleClick) async throws {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    docs.expand("sub")
    await settle { tree(pane).count == 8 }
    let sub = branchPane("sub", in: docs, of: pane)
    let gate = DispatchQueue(label: "tv4.remap")
    gate.suspend()
    tree(pane).remapQueue = gate
    let changed = try #require([pane, docs].first { $0.location.path == click.folder })
    let before = changed.stateVersion

    changed.apply(.patches(click.patches), at: changed.location)
    await settle { changed.stateVersion != before }
    #expect(tree(pane).count == 8)
    tree(pane).select(
        rows: [click.row], cursorRow: click.row, keepsAnchor: false, as: .once)

    let clicked = try #require(
        [pane, docs, sub].first { $0.location.path == click.folderClicked })
    #expect(selected(clicked) == [click.name])
    for other in [pane, docs, sub] where other !== clicked {
        #expect(other.selection.isEmpty)
    }
    #expect(tree(pane).selectedRows == [click.row])
    #expect(tree(pane).cursorRow == click.row)
    gate.resume()
    await settle { tree(pane).count != 8 }
    #expect(selected(clicked) == [click.name])
}

// MARK: - Selections made outside the tree

/// A click giving a pane the rows, cursor and anchor it already has is still a choice of that
/// pane's rows alone: the rows selected in other folders go.
@MainActor @Test func aClickOnThePanesOwnSelectionDropsTheOtherFoldersRows() async throws {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("other", in: pane)
    pane.commandPane.moveSelection(by: -1, extending: true)
    #expect(selected(docs) == ["x.txt"])
    #expect(tree(pane).selectionPane == nil)
    let other = try #require(pane.state.listing?.row(named: "other"))

    pane.select(
        rows: IndexSet(integer: other), cursor: ExactName("other"), anchor: ExactName("other"))

    #expect(docs.selection.isEmpty)
    #expect(selected(pane) == ["other"])
    #expect(tree(pane).selectionPane != nil)
}

/// Navigating to the folder the list shows, with names to select, selects them among the
/// list's own rows, not among the rows of the folder holding the selection.
@MainActor @Test func navigatingToTheListsOwnFolderSelectsInTheListsRows() async {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("x.txt", in: docs)

    pane.navigate(
        to: pane.location, selection: Selection([ExactName("a.txt")], cursor: ExactName("a.txt")))

    #expect(selected(pane) == ["a.txt"])
    #expect(docs.selection.isEmpty)
}

/// A tab's saved state keeps the list's own selection apart from each expanded folder's, which
/// it keeps under the folder, and the cursor with the folder holding it.
@MainActor @Test func aTabsStateSavesEachFoldersNamesUnderItsFolder() async throws {
    let fixture = await expandedPane()
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    selectAlone("x.txt", in: docs)

    var saved = try #require(fixture.tab.state.panes.values.first)
    #expect(saved.selection.isEmpty)
    #expect(saved.nestedSelection == [Location(path: "/t/docs"): [ExactName("x.txt")]])
    #expect(saved.cursor == ExactName("x.txt"))
    #expect(saved.cursorFolder == Location(path: "/t/docs"))
    #expect(saved.expanded == [Location(path: "/t/docs")])
    selectAlone("a.txt", in: pane)
    pane.commandPane.moveSelection(by: 2, extending: true)
    #expect(selected(docs) == ["inner.txt"])
    saved = try #require(fixture.tab.state.panes.values.first)
    #expect(saved.selection == [ExactName("a.txt"), ExactName("docs")])
    #expect(saved.nestedSelection == [Location(path: "/t/docs"): [ExactName("inner.txt")]])
    #expect(saved.cursor == ExactName("inner.txt"))
}
