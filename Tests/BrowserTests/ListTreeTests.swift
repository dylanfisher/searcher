import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser

/// `/r` holds folders `docs` and `other` and a file `a.txt`; `/r/docs` holds a folder `sub`, a
/// file `x.txt` and a hidden file; `/r/docs/sub` holds `deep.txt`.
private let folders: [String: [DirectoryEntry]] = [
    "/": [folder("r")],
    "/r": [folder("docs"), folder("other"), file("a.txt")],
    "/r/docs": [folder("sub"), file("x.txt"), file(".hidden")],
    "/r/docs/sub": [file("deep.txt")],
    "/r/other": [file("o.txt")],
]

/// A list pane at `/r` over `folders`, loaded.
@MainActor
private func loadedPane(held: Bool = false) async -> PaneFixture {
    let fixture = PaneFixture(at: "/r", folders: folders, held: held)
    if held { fixture.lister.release("/r") }
    await settle { fixture.pane.state.isLoaded }
    return fixture
}

@MainActor
private func tree(_ pane: Pane) -> ListTree {
    guard let tree = pane.listTree else { preconditionFailure("the pane has no tree") }
    return tree
}

/// The branch pane of the folder `name` in `pane`'s rows.
@MainActor
private func branchPane(_ name: String, in pane: Pane, of owner: Pane) -> Pane {
    guard let branch = tree(owner).branch(named: name, in: pane) else {
        preconditionFailure("\(name) isn't expanded")
    }
    return branch.pane
}

/// The tree's rows, each name indented two spaces per level.
@MainActor
private func shown(_ tree: ListTree) -> [String] {
    (0..<tree.count).map { flat in
        let item = tree.item(atRow: flat)
        guard let listing = tree.listing(of: item.pane) else {
            preconditionFailure("row \(flat) is in a pane with no rows")
        }
        return String(repeating: "  ", count: item.depth) + listing[item.row].name
    }
}

/// Whether every flat row's `(pane, row)` maps back to the same flat row.
@MainActor
private func agreesBothWays(_ tree: ListTree) -> Bool {
    (0..<tree.count).allSatisfy { flat in
        let item = tree.item(atRow: flat)
        return tree.flatRow(of: item.pane, row: item.row) == flat
    }
}

@MainActor @Test func aListPaneHasNoTreeUntilItsFirstExpand() async {
    let fixture = await loadedPane()

    #expect(fixture.pane.listTree == nil)
    fixture.pane.expand("docs")
    #expect(fixture.pane.listTree != nil)
}

@MainActor @Test func expandShowsTheChildsRowsAfterItsParentsRowAtDepthOne() async throws {
    let fixture = await loadedPane()
    let pane = fixture.pane

    pane.expand("docs")

    await settle { shown(tree(pane)) == ["a.txt", "docs", "  sub", "  x.txt", "other"] }
    #expect(tree(pane).item(atRow: 1).depth == 0)
    #expect(tree(pane).item(atRow: 2).depth == 1)
    #expect(tree(pane).item(atRow: 4).pane === pane)
    let docs = branchPane("docs", in: pane, of: pane)
    #expect(docs.location == Location(path: "/r/docs"))
    #expect(docs.containingTree === tree(pane))
    #expect(tree(pane).item(atRow: 2).pane === docs)
    #expect(agreesBothWays(tree(pane)))
}

@MainActor @Test func aBranchLoadsAtVisiblePriority() async throws {
    let fixture = await loadedPane(held: true)
    let pane = fixture.pane

    pane.expand("docs")

    #expect(await fixture.lister.waitForCall("/r/docs"))
    let load = try #require(branchPane("docs", in: pane, of: pane).load)
    #expect(load.priority == .visible)
    // A loading branch has no rows.
    #expect(shown(tree(pane)) == ["a.txt", "docs", "other"])
}

@MainActor @Test func rowLookupsAgreeBothWaysAfterAPatchAReSortAndANestedExpand() async {
    let fixture = await loadedPane()
    let pane = fixture.pane
    pane.expand("docs")
    pane.expand("other")
    await settle { tree(pane).count == 6 }

    let docs = branchPane("docs", in: pane, of: pane)
    docs.expand("sub")
    await settle {
        shown(tree(pane)) == [
            "a.txt", "docs", "  sub", "    deep.txt", "  x.txt", "other", "  o.txt",
        ]
    }
    #expect(agreesBothWays(tree(pane)))
    #expect(tree(pane).item(atRow: 3).depth == 2)

    pane.apply(.patches([.update(file("b.txt"))]), at: pane.location)
    docs.apply(.patches([.update(file("a0.txt"))]), at: docs.location)
    await settle {
        shown(tree(pane)) == [
            "a.txt", "b.txt", "docs", "  a0.txt", "  sub", "    deep.txt", "  x.txt", "other",
            "  o.txt",
        ]
    }
    #expect(agreesBothWays(tree(pane)))

    pane.setSort(.name, ascending: false)
    await settle {
        shown(tree(pane)) == [
            "other", "  o.txt", "docs", "  x.txt", "  sub", "    deep.txt", "  a0.txt", "b.txt",
            "a.txt",
        ]
    }
    #expect(agreesBothWays(tree(pane)))
    #expect(!docs.sortAscending)

    // Hidden files reach every branch.
    pane.settings.showHidden = true
    await settle { shown(tree(pane)).contains("  .hidden") }
    #expect(agreesBothWays(tree(pane)))
}

@MainActor @Test func removingAnExpandedFolderClosesItsBranchAndItsLoad() async {
    let fixture = await loadedPane(held: true)
    let pane = fixture.pane
    pane.expand("docs")
    #expect(await fixture.lister.waitForCall("/r/docs"))
    let docs = branchPane("docs", in: pane, of: pane)
    let monitor = StubMonitor()
    docs.monitor = monitor

    pane.apply(.patches([.remove(name: "docs")]), at: pane.location)

    await settle { shown(tree(pane)) == ["a.txt", "other"] }
    #expect(tree(pane).branch(named: "docs", in: pane) == nil)
    #expect(docs.isClosed)
    #expect(docs.containingTree == nil)
    #expect(monitor.stopCount == 1)
    fixture.lister.release("/r/docs")
    #expect(await fixture.lister.waitForFinished(2))
    await drainMainQueue()
    // The load was cancelled, so its listing never reached the closed branch.
    #expect(docs.state.isLoading)
}

@MainActor @Test func collapseThenExpandRestoresANestedBranch() async {
    let fixture = await loadedPane()
    let pane = fixture.pane
    pane.expand("docs")
    await settle { tree(pane).count == 5 }
    let docs = branchPane("docs", in: pane, of: pane)
    docs.expand("sub")
    await settle { tree(pane).count == 6 }
    let sub = branchPane("sub", in: docs, of: pane)

    pane.collapse("docs")

    #expect(shown(tree(pane)) == ["a.txt", "docs", "other"])
    #expect(docs.isClosed && sub.isClosed)
    pane.expand("docs")
    await settle {
        shown(tree(pane)) == ["a.txt", "docs", "  sub", "    deep.txt", "  x.txt", "other"]
    }
    #expect(agreesBothWays(tree(pane)))

    // Collapse All forgets the folders expanded below.
    pane.collapse("docs", all: true)
    pane.expand("docs")
    await settle { tree(pane).count == 5 }
    await drainMainQueue()
    #expect(shown(tree(pane)) == ["a.txt", "docs", "  sub", "  x.txt", "other"])
}

@MainActor @Test func expandAllExpandsEachLevelAsItsRowsLand() async {
    let fixture = await loadedPane()
    let pane = fixture.pane

    pane.expand("docs", all: true)

    await settle {
        shown(tree(pane)) == ["a.txt", "docs", "  sub", "    deep.txt", "  x.txt", "other"]
    }
    #expect(agreesBothWays(tree(pane)))
}

@MainActor @Test func navigatingOrLeavingTheListClosesTheTree() async {
    for navigates in [true, false] {
        let fixture = await loadedPane()
        let pane = fixture.pane
        pane.expand("docs")
        await settle { tree(pane).count == 5 }
        let docs = branchPane("docs", in: pane, of: pane)

        if navigates {
            pane.navigate(to: Location(path: "/"))
        } else {
            pane.setViewMode(.column)
        }

        #expect(pane.listTree == nil)
        #expect(docs.isClosed)
    }
}

@MainActor @Test func aBranchClosesWhenItsVolumeGoes() async {
    let fixture = PaneFixture(
        at: "/tv1-volumes",
        folders: [
            "/tv1-volumes": [folder("disk"), file("a.txt")], "/tv1-volumes/disk": [file("d")],
        ]
    )
    let pane = fixture.pane
    await settle { pane.state.isLoaded }
    pane.expand("disk")
    await settle { tree(pane).count == 3 }
    let disk = branchPane("disk", in: pane, of: pane)

    VolumeEvents.didUnmount(at: "/tv1-volumes/disk")

    #expect(disk.isClosed)
    #expect(pane.location == Location(path: "/tv1-volumes"))
    #expect(shown(tree(pane)) == ["a.txt", "disk"])
}

/// A list pane at `root`, loaded, with `docs`, its folder `sub` (named `middle`) and that
/// folder's `subsub` expanded: `docs`, `sub`, `subsub`, three files, `other`.
@MainActor
private func threeLevels(at root: String, middle: String = "sub") async -> PaneFixture {
    let settings = untouchedSettings()
    settings.showHidden = true
    let fixture = PaneFixture(
        at: root,
        folders: [
            root: [folder("docs"), folder("other")], "\(root)/docs": [folder(middle)],
            "\(root)/docs/\(middle)": [folder("subsub")],
            "\(root)/docs/\(middle)/subsub": [file("1"), file("2"), file("3")],
            "\(root)/other": [],
        ], settings: settings)
    let pane = fixture.pane
    await settle { pane.state.isLoaded }
    pane.expand("docs")
    await settle { tree(pane).count == 3 }
    branchPane("docs", in: pane, of: pane).expand(middle)
    await settle { tree(pane).count == 4 }
    let sub = branchPane(middle, in: branchPane("docs", in: pane, of: pane), of: pane)
    sub.expand("subsub")
    await settle { tree(pane).count == 7 }
    return fixture
}

enum MiddleClose: CaseIterable {
    case collapse, volume, removal, reSortThenRemoval, hidden
}

/// Closing a branch with an expanded folder under it takes the rows of both out of every
/// ancestor's totals, whichever way it closes.
@MainActor @Test(arguments: MiddleClose.allCases)
func closingAMiddleBranchOfThreeLevelsDropsEveryRowBelowIt(way: MiddleClose) async {
    let root = "/tv1-middle-\(way)"
    let middle = way == .hidden ? ".sub" : "sub"
    let fixture = await threeLevels(at: root, middle: middle)
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)

    switch way {
    case .collapse:
        docs.collapse(middle)
    case .volume:
        VolumeEvents.didUnmount(at: "\(root)/docs/\(middle)")
    case .removal:
        docs.apply(.patches([.remove(name: middle)]), at: docs.location)
    case .reSortThenRemoval:
        pane.setSort(.name, ascending: false)
        await settle { shown(tree(pane)).first == "other" }
        docs.apply(.patches([.remove(name: middle)]), at: docs.location)
    case .hidden:
        pane.settings.showHidden = false
    }

    let expected =
        switch way {
        case .collapse, .volume: ["docs", "  \(middle)", "other"]
        case .removal, .hidden: ["docs", "other"]
        case .reSortThenRemoval: ["other", "docs"]
        }
    await settle { tree(pane).count == expected.count }
    #expect(shown(tree(pane)) == expected)
    #expect(agreesBothWays(tree(pane)))
}

/// Collapse All on a folder that is collapsed already forgets the folders expanded below it.
@MainActor @Test func collapseAllOnACollapsedFolderForgetsTheFoldersBelowIt() async {
    let fixture = await loadedPane()
    let pane = fixture.pane
    pane.expand("docs")
    await settle { tree(pane).count == 5 }
    branchPane("docs", in: pane, of: pane).expand("sub")
    await settle { tree(pane).count == 6 }
    pane.collapse("docs")

    pane.collapse("docs", all: true)
    pane.expand("docs")

    await settle { tree(pane).count == 5 }
    await drainMainQueue()
    #expect(shown(tree(pane)) == ["a.txt", "docs", "  sub", "  x.txt", "other"])
}

/// A hidden folder that goes as hidden files hide is forgotten whether it was open or
/// collapsed and remembered: showing hidden files again doesn't expand it.
@MainActor @Test func aHiddenFolderThatGoesIsForgottenOpenOrRemembered() async {
    for remembered in [false, true] {
        let fixture = await threeLevels(at: "/tv1-hidden-\(remembered)", middle: ".sub")
        let pane = fixture.pane
        if remembered { pane.collapse("docs") }

        pane.settings.showHidden = false
        if remembered { pane.expand("docs") }
        await settle { shown(tree(pane)) == ["docs", "other"] }
        await drainMainQueue()
        pane.settings.showHidden = true

        await settle { shown(tree(pane)) == ["docs", "  .sub", "other"] }
        await drainMainQueue()
        #expect(shown(tree(pane)) == ["docs", "  .sub", "other"], "remembered: \(remembered)")
    }
}

/// An expanded hidden folder renamed to another hidden name, with hidden files turned off
/// before rows list its new name, is hidden, not read mid-rename: the rows that miss it are
/// taken, though it is on disk under its new name, and it is forgotten as any folder that
/// hides is. The rows are a stub's; only the new name is a folder on disk.
@MainActor @Test func aRenamedHiddenFolderHiddenBeforeItsNewNameListsIsForgotten() async throws {
    let disk = try TemporaryFolder("ListTreeTests")
    let root = disk.url.path
    try makeFolder(root + "/.new")
    let settings = untouchedSettings()
    settings.showHidden = true
    let fixture = PaneFixture(
        at: root,
        folders: [
            root: [folder(".old"), file("a.txt")], root + "/.old": [file("x")],
            root + "/.new": [file("x")],
        ], settings: settings)
    let pane = fixture.pane
    await settle { pane.state.isLoaded }
    pane.expand(".old")
    await settle { shown(tree(pane)) == [".old", "  x", "a.txt"] }
    let tree = tree(pane)

    tree.willRename(root + "/.old", to: root + "/.new")
    settings.showHidden = false
    tree.renameEnded(root + "/.old", to: root + "/.new", made: true)
    pane.apply(
        .patches([.remove(name: ".old"), .update(folder(".new")), .update(file("b.txt"))]),
        at: pane.location)

    await settle { shown(tree) == ["a.txt", "b.txt"] }
    #expect(shown(tree) == ["a.txt", "b.txt"])
    #expect(tree.root.skippedVersion == nil)
    settings.showHidden = true
    await settle { shown(tree) == [".new", "a.txt", "b.txt"] }
    await drainMainQueue()
    #expect(shown(tree) == [".new", "a.txt", "b.txt"])
}

/// Back to a folder shows its folders expanded again, each as its parent's rows list it, with
/// the entry under the cursor selected in its own folder's rows; Forward from there shows the
/// folder Back left, with nothing expanded, as it was left.
@MainActor @Test func backRestoresTheTreeAndTheNestedCursor() async {
    let fixture = await loadedPane()
    let pane = fixture.pane
    pane.expand("docs")
    await settle { tree(pane).count == 5 }
    let docs = branchPane("docs", in: pane, of: pane)
    docs.expand("sub")
    await settle { tree(pane).count == 6 }
    branchPane("sub", in: docs, of: pane).select(
        Selection([ExactName("deep.txt")], cursor: ExactName("deep.txt")))
    let before = shown(tree(pane))

    pane.navigate(to: Location(path: "/r/other"))
    await settle { pane.state.isLoaded && pane.location.name == "other" }
    #expect(pane.listTree == nil)
    pane.goBack()

    await settle { pane.listTree.map(shown) == before && tree(pane).cursorRow == 3 }
    #expect(shown(tree(pane)) == ["a.txt", "docs", "  sub", "    deep.txt", "  x.txt", "other"])
    #expect(tree(pane).selectedRows == [3])
    #expect(pane.selection.isEmpty)
    pane.goForward()
    await settle { pane.state.isLoaded && pane.location.name == "other" }
    #expect(pane.listTree == nil)
}

/// Back to a folder whose rows the recent listings keep shows them in the turn it starts, and
/// its folders expand from them, before its own listing lands.
@MainActor @Test func backOverKeptRowsExpandsTheFoldersBeforeTheListingLands() async {
    let fixture = PaneFixture(
        at: "/r", folders: folders, held: true, recentListings: RecentListings())
    for path in ["/r", "/r/docs", "/r/other"] { fixture.lister.release(path) }
    let pane = fixture.pane
    await settle { pane.state.isLoaded }
    pane.expand("docs")
    await settle { tree(pane).count == 5 }
    pane.navigate(to: Location(path: "/r/other"))
    await settle { pane.state.isLoaded && pane.location.name == "other" }
    fixture.lister.hold("/r")

    pane.goBack()

    #expect(pane.state.isCachedRefreshing)
    await settle { pane.listTree?.count == 5 }
    #expect(shown(tree(pane)) == ["a.txt", "docs", "  sub", "  x.txt", "other"])
    #expect(pane.state.isCachedRefreshing)
    fixture.lister.release("/r")
}

/// A pane at `/r` with `docs`, `docs/sub` and `other` expanded, `x.txt` selected in `docs`'s
/// rows under the cursor, switched to columns; the tree it keeps for the list.
@MainActor
private func columnsKeepingATree() async throws -> (PaneFixture, Pane.KeptTree) {
    let fixture = await loadedPane()
    let pane = fixture.pane
    pane.expand("docs")
    pane.expand("other")
    await settle { tree(pane).count == 6 }
    let docs = branchPane("docs", in: pane, of: pane)
    docs.expand("sub")
    await settle { tree(pane).count == 7 }
    docs.select(Selection([ExactName("x.txt")], cursor: ExactName("x.txt")))
    pane.setViewMode(.column)
    return (fixture, try #require(pane.columnKeptTree?.tree))
}

/// Selects `docs` and the `sub` row under it in `pane`'s tree, from `docs`, as Shift-↓
/// selects them: the anchor on `docs` in the list's own rows, the cursor on `sub` in `docs`'s.
@MainActor
private func selectDocsAndSub(in pane: Pane) {
    tree(pane).select(rows: [1], cursorRow: 1, keepsAnchor: false, as: .once)
    tree(pane).select(rows: [1, 2], cursorRow: 2, keepsAnchor: true, as: .once)
}

/// The pane of `columnsKeepingATree` back in the list, its folders open, with `docs` and `sub`
/// selected as `selectDocsAndSub` selects them, switched to columns again.
@MainActor
private func columnsKeepingASelectionAcrossLevels() async throws -> PaneFixture {
    let (fixture, _) = try await columnsKeepingATree()
    let pane = fixture.pane
    pane.setViewMode(.list)
    await settle { pane.listTree?.count == 7 }
    selectDocsAndSub(in: pane)
    #expect(pane.selection.anchor == ExactName("docs"))
    #expect(branchPane("docs", in: pane, of: pane).selection.cursor == ExactName("sub"))
    pane.setViewMode(.column)
    return fixture
}

/// A rename that ends unmade, as the undo history reports one that failed: its end, then its
/// announcement back's end.
@MainActor
private func failRename(_ from: String, to: String, in pane: Pane) {
    pane.renameEnded(from, to: to, made: false)
    pane.renameEnded(to, to: from, made: false)
}

/// In column mode, renames that fail change nothing the list comes back with: onto an
/// expanded sibling, and of an item never expanded onto one (whose end back names the
/// sibling as the item renamed).
@MainActor @Test func aFailedRenameInColumnsLeavesTheKeptTree() async throws {
    let (fixture, before) = try await columnsKeepingATree()
    let pane = fixture.pane
    let selection = pane.columnKeptTree?.selection
    #expect(before.expanded.contains(Location(path: "/r/other")))

    failRename("/r/docs", to: "/r/other", in: pane)
    failRename("/r/a.txt", to: "/r/other", in: pane)

    #expect(pane.columnKeptTree?.tree == before)
    #expect(pane.columnKeptTree?.selection == selection)
}

/// In column mode, a failed rename of a selected folder onto another selected item's name
/// leaves both selected; made, it leaves the folder alone under that name.
@MainActor @Test func aFailedRenameOntoASelectedNameInColumnsLeavesTheSelection() async throws {
    let (fixture, before) = try await columnsKeepingATree()
    let pane = fixture.pane
    pane.setViewMode(.list)
    await settle { pane.listTree?.count == 7 }
    tree(pane).select(rows: [0, 1], cursorRow: 0, keepsAnchor: false, as: .once)
    pane.setViewMode(.column)
    let selection = try #require(pane.columnKeptTree?.selection)
    #expect(selection.members == .only([ExactName("a.txt"), ExactName("docs")]))
    #expect(selection.cursor == ExactName("a.txt"))

    failRename("/r/docs", to: "/r/a.txt", in: pane)

    #expect(pane.columnKeptTree?.selection == selection)
    #expect(pane.columnKeptTree?.tree.expanded == before.expanded)
    // Made, the rename means `a.txt` was gone: its cursor goes, and the name is the folder's.
    pane.renameEnded("/r/docs", to: "/r/a.txt", made: true)
    #expect(pane.columnKeptTree?.selection.members == .only([ExactName("a.txt")]))
    #expect(pane.columnKeptTree?.selection.cursor == nil)
}

/// In column mode, a made rename moves the tree the list comes back with: the folders at and
/// under it, the selection in them by folder, and its name in its folder's selection, under
/// the cursor and the anchor. The undos of those renames, made the other way, put it all back.
@MainActor @Test func aMadeRenameInColumnsMovesTheKeptTreeAndItsUndoPutsItBack() async throws {
    let fixture = try await columnsKeepingASelectionAcrossLevels()
    let pane = fixture.pane
    let before = try #require(pane.columnKeptTree)

    pane.renameEnded("/r/docs/sub", to: "/r/docs/low", made: true)
    pane.renameEnded("/r/docs", to: "/r/box", made: true)

    let kept = try #require(pane.columnKeptTree)
    let box = Location(path: "/r/box")
    #expect(kept.tree.expanded == [box, Location(path: "/r/box/low"), Location(path: "/r/other")])
    #expect(kept.selection.members == .only([ExactName("box")]))
    #expect(kept.selection.anchor == ExactName("box"))
    #expect(kept.tree.selection == [box: [ExactName("low")]])
    #expect(kept.tree.cursor == ExactName("low"))
    #expect(kept.tree.cursorFolder == box)
    pane.renameEnded("/r/box", to: "/r/docs", made: true)
    pane.renameEnded("/r/docs/low", to: "/r/docs/sub", made: true)
    #expect(pane.columnKeptTree?.tree == before.tree)
    #expect(pane.columnKeptTree?.selection == before.selection)
}

/// In column mode, a chain of made renames moves the kept tree along it. A made rename onto a
/// name the kept tree holds means that item was gone: what it held there is dropped.
@MainActor @Test func aChainOfMadeRenamesInColumnsMovesTheKeptTreeAlong() async throws {
    let (fixture, _) = try await columnsKeepingATree()
    let pane = fixture.pane

    pane.renameEnded("/r/docs", to: "/r/box", made: true)
    pane.renameEnded("/r/box", to: "/r/cab", made: true)

    let cab = Location(path: "/r/cab")
    #expect(
        pane.columnKeptTree?.tree.expanded
            == [cab, Location(path: "/r/cab/sub"), Location(path: "/r/other")])
    #expect(pane.columnKeptTree?.tree.cursorFolder == cab)
    pane.renameEnded("/r/cab", to: "/r/other", made: true)
    let other = Location(path: "/r/other")
    #expect(pane.columnKeptTree?.tree.expanded == [other, Location(path: "/r/other/sub")])
    #expect(pane.columnKeptTree?.tree.selection == [other: [ExactName("x.txt")]])
}

/// In column mode, a made rename onto an expanded folder's name means that folder was gone:
/// the folders kept below it, the selection in its rows and the cursor there go with it.
@MainActor @Test func aMadeRenameOntoAKeptFolderInColumnsDropsWhatItHeld() async throws {
    let (fixture, _) = try await columnsKeepingATree()
    let pane = fixture.pane

    pane.renameEnded("/r/other", to: "/r/docs", made: true)

    let kept = try #require(pane.columnKeptTree?.tree)
    #expect(kept.expanded == [Location(path: "/r/docs")])
    #expect(kept.selection.isEmpty)
    #expect(kept.cursor == nil && kept.cursorFolder == nil)
}

/// In column mode, a made rename of the list's own folder moves the folder the list left with
/// its tree, so the list comes back at the new path expanded as it was.
@MainActor @Test func aMadeRenameOfTheListsFolderInColumnsMovesTheKeptTree() async throws {
    let (fixture, _) = try await columnsKeepingATree()
    let pane = fixture.pane

    pane.renameEnded("/r", to: "/q", made: true)

    let kept = try #require(pane.columnKeptTree)
    #expect(kept.location == Location(path: "/q"))
    let docs = Location(path: "/q/docs")
    #expect(
        kept.tree.expanded == [docs, Location(path: "/q/docs/sub"), Location(path: "/q/other")])
    #expect(kept.tree.selection == [docs: [ExactName("x.txt")]])
}

/// Back in the list from columns whose cursor moved but whose names selected are the ones
/// they opened on, the list takes back its whole selection as it left it.
@MainActor @Test func aCursorMovedInColumnsKeepsTheListsSelection() async throws {
    let fixture = try await columnsKeepingASelectionAcrossLevels()
    let pane = fixture.pane
    let column = try #require(pane.columnTrail?.focused.pane)
    await settle { column.state.isLoaded }
    column.select(Selection([ExactName("docs")], cursor: ExactName("docs")))
    await settle { column.selection.isSettled && column.selection.cursor == ExactName("docs") }

    pane.setViewMode(.list)

    await settle { pane.listTree?.count == 7 && pane.listTree?.selectedRows == [1, 2] }
    let docs = branchPane("docs", in: pane, of: pane)
    #expect(tree(pane).cursorPane === docs)
    #expect(pane.selection.cursor == nil)
    #expect(pane.selection.anchor == ExactName("docs"))
}

/// The tree holds its list pane weakly: a pane with folders expanded, dropped without
/// `close()`, is released.
@MainActor @Test func aPaneWithAnExpandedTreeIsReleased() async {
    weak var released: Pane?
    do {
        let fixture = await loadedPane()
        fixture.pane.expand("docs")
        await settle { tree(fixture.pane).count == 5 }
        released = fixture.pane
    }

    await settle { released == nil }
}

// MARK: - Filters and reloads

/// A filter on the list shows its matching rows flat, and the expanded folders come back as
/// they were once it clears.
@MainActor @Test func aFilterShowsTheRootsRowsFlatAndTheTreeComesBackWhenItClears() async {
    let fixture = await loadedPane()
    let pane = fixture.pane
    pane.expand("docs")
    await settle { tree(pane).count == 5 }
    branchPane("docs", in: pane, of: pane).expand("sub")
    await settle { tree(pane).count == 6 }

    pane.setFilter("zzz")
    await settle { tree(pane).count == 0 }
    // `docs` matches and stays a flat row: the tree shows no folder's rows while filtered.
    pane.setFilter("o")
    await settle { shown(tree(pane)) == ["docs", "other"] }
    await drainMainQueue()
    #expect(shown(tree(pane)) == ["docs", "other"])
    // A filtered list expands nothing.
    pane.expand("other")
    #expect(tree(pane).branch(named: "other", in: pane) == nil)

    pane.setFilter("")

    await settle {
        shown(tree(pane)) == ["a.txt", "docs", "  sub", "    deep.txt", "  x.txt", "other"]
    }
    #expect(agreesBothWays(tree(pane)))
}

/// A folder removed while the list is filtered is forgotten once the filter clears and the full
/// rows lack it, so a folder made later by that name isn't expanded.
@MainActor @Test func aFolderRemovedWhileFilteredIsForgottenOnceTheFilterClears() async {
    let fixture = await loadedPane()
    let pane = fixture.pane
    pane.expand("docs")
    await settle { tree(pane).count == 5 }
    pane.setFilter("o")
    await settle { shown(tree(pane)) == ["docs", "other"] }

    pane.apply(.patches([.remove(name: "docs")]), at: pane.location)
    await settle { shown(tree(pane)) == ["other"] }
    pane.setFilter("")
    await settle { shown(tree(pane)) == ["a.txt", "other"] }
    pane.apply(.patches([.update(folder("docs"))]), at: pane.location)

    await settle { shown(tree(pane)) == ["a.txt", "docs", "other"] }
    await drainMainQueue()
    #expect(shown(tree(pane)) == ["a.txt", "docs", "other"])
}

enum Reload: CaseIterable {
    case owner, branch, volumeMount, sort, slow, offline, partialListingIt
}

/// A reload keeps the rows the pane shows until new ones land, so no expanded folder closes:
/// the same branch panes stay open, as Finder keeps a refreshed window's tree.
@MainActor @Test(arguments: Reload.allCases)
func aReloadKeepsTheTreeOpen(way: Reload) async throws {
    let root = "/tv1-reload-\(way)"
    let fixture = await threeLevels(at: root)
    let pane = fixture.pane
    let docs = branchPane("docs", in: pane, of: pane)
    let sub = branchPane("sub", in: docs, of: pane)
    let before = shown(tree(pane))
    let listing = try #require(pane.state.listing)

    switch way {
    case .owner:
        pane.reload()
    case .branch:
        docs.reload()
    case .volumeMount:
        VolumeEvents.didMount(at: root)
    case .sort:
        pane.setSort(.kind, ascending: true)
    case .slow:
        pane.state = .slow(.init(listing: listing, listedAt: Date(), isComplete: true))
        pane.reportChange()
    case .offline:
        pane.goOffline()
        pane.reportChange()
    case .partialListingIt:
        pane.state = .partial(listing)
        pane.reportChange()
    }

    await settle { tree(pane).count == before.count && !pane.loadIsRunning }
    await drainMainQueue()
    #expect(shown(tree(pane)) == before)
    #expect(branchPane("docs", in: pane, of: pane) === docs && !docs.isClosed)
    #expect(branchPane("sub", in: docs, of: pane) === sub && !sub.isClosed)
}

enum Incomplete: CaseIterable {
    case loading, failed, partialLackingIt, cachedLackingIt
}

/// Rows that can't tell whether an expanded folder is still there (none, a failure, a first
/// batch or cached rows without it) close its branch but keep it expanded: full rows that list
/// it expand it again, with the folders below it.
@MainActor @Test(arguments: Incomplete.allCases)
func rowsThatCantTellKeepTheFoldersExpanded(way: Incomplete) async {
    for inBranch in [false, true] {
        let fixture = await threeLevels(at: "/tv1-incomplete-\(way)-\(inBranch)")
        let pane = fixture.pane
        let before = shown(tree(pane))
        let target = inBranch ? branchPane("docs", in: pane, of: pane) : pane
        let lacking = await Task.detached { Listing([folder("other")]) }.value
        let held = inBranch ? branchPane("sub", in: target, of: pane) : target

        switch way {
        case .loading:
            target.state = .loading
        case .failed:
            target.state = .failed(ListingError(path: target.location.folderPath, code: EACCES))
        case .partialLackingIt:
            target.state = .partial(lacking)
        case .cachedLackingIt:
            target.state = .cachedRefreshing(lacking, listedAt: Date())
        }
        target.reportChange()
        await settle { held.isClosed || (!inBranch && tree(pane).count < before.count) }
        await drainMainQueue()
        target.reload()

        await settle { shown(tree(pane)) == before }
        #expect(agreesBothWays(tree(pane)), "\(way), in a branch: \(inBranch)")
    }
}

// MARK: - Random edits against the test's own model

/// A four-level tree with hidden files and folders in it.
private let deepFolders: [String: [DirectoryEntry]] = [
    "/q": [folder("a"), folder("b"), file("f1"), file("m2")],
    "/q/a": [folder("c"), folder("d"), file("g1")],
    "/q/a/c": [folder("e"), folder(".hid"), file("h1")],
    "/q/a/c/e": [file("i1"), file("i2")],
    "/q/a/c/.hid": [file("y")],
    "/q/a/d": [file("j1")],
    "/q/b": [file("k1"), folder(".hb")],
    "/q/b/.hb": [file("z")],
]

/// The names a random step adds.
private let addedPrefixes = ["0", "g", "n", "zz"]
private let randomSteps = 150

/// Every branch of `tree`, the root's included.
@MainActor
private func allBranches(_ tree: ListTree) -> [TreeBranch] {
    var all: [TreeBranch] = []
    var waiting = [tree.root]
    while let branch = waiting.popLast() {
        all.append(branch)
        waiting += branch.children
    }
    return all
}

/// Whether every pane of the tree has listed, sorted and patched its rows and the tree has
/// mapped them.
@MainActor
private func isSettled(_ tree: ListTree) -> Bool {
    allBranches(tree).allSatisfy { branch in
        let pane = branch.pane
        guard pane.state.isLoaded, let listing = pane.state.listing else { return false }
        return pane.isArranged(listing) && !pane.loadIsRunning && !pane.patchIsRunning
            && pane.waitingPatches.isEmpty && pane.runningSorts == 0
            && branch.mappedVersion == pane.stateVersion && !branch.remapIsRunning
    }
}

/// The test's account of what the tree should show, kept from the steps alone: what each
/// folder holds, which folders are expanded (open or remembered), the hidden-files setting, the
/// filter and the sort, as each name's place in it.
private struct TreeModel {
    var disk: [String: [DirectoryEntry]]
    var expanded: Set<String> = []
    var showsHidden = false
    var filter = NameFilter()
    var rank: [String: Int]

    static let root = "/q"

    static func path(of name: String, in folder: String) -> String { "\(folder)/\(name)" }

    /// `folder`'s rows: its entries the hidden-files setting shows, in the sort.
    func rows(of folder: String) -> [DirectoryEntry] {
        (disk[folder] ?? []).filter { showsHidden || !$0.name.hasPrefix(".") }
            .sorted { rank[$0.name]! < rank[$1.name]! }
    }

    /// The folders whose rows show: the root, and each expanded folder its parent shows, while
    /// nothing is filtered.
    var openFolders: [String] {
        guard filter.isEmpty else { return [Self.root] }
        var open: [String] = []
        var waiting = [Self.root]
        while let folder = waiting.popLast() {
            open.append(folder)
            for entry in rows(of: folder) where entry.type == .directory {
                let path = Self.path(of: entry.name, in: folder)
                if expanded.contains(path) { waiting.append(path) }
            }
        }
        return open
    }

    func isOpen(_ path: String) -> Bool { openFolders.contains(path) }

    mutating func forget(under path: String) {
        expanded = expanded.filter { !isPath($0, atOrUnder: path) }
    }

    /// Forgets each expanded folder that the full, unfiltered rows of its open parent don't
    /// list, top down.
    mutating func forgetUnlisted() {
        guard filter.isEmpty else { return }
        var waiting = [Self.root]
        while let folder = waiting.popLast() {
            let listed = Set(rows(of: folder).filter { $0.type == .directory }.map(\.name))
            for path in expanded where Location(path: path).parent?.path == folder {
                let name = Location(path: path).name
                if listed.contains(name) {
                    waiting.append(path)
                } else {
                    forget(under: path)
                }
            }
        }
    }

    /// The rows the tree should show, as each one's path and depth.
    func flatRows() -> [String] {
        guard filter.isEmpty else {
            return rows(of: Self.root).filter {
                filter.matches(foldedName: NameSortKey.fold($0.name))
            }.map { Self.path(of: $0.name, in: Self.root) }
        }
        var flat: [String] = []
        func walk(_ folder: String, _ depth: Int) {
            for entry in rows(of: folder) {
                let path = Self.path(of: entry.name, in: folder)
                flat.append(String(repeating: "  ", count: depth) + path)
                if entry.type == .directory, expanded.contains(path) { walk(path, depth + 1) }
            }
        }
        walk(Self.root, 0)
        return flat
    }
}

/// Each name's row in a listing of every name the test uses, in each sort.
private func ranks() async -> [String: [String: Int]] {
    var entries: [String: DirectoryEntry] = [:]
    for entry in deepFolders.values.joined() { entries[entry.name] = entry }
    for prefix in addedPrefixes {
        for step in 0..<randomSteps { entries["\(prefix)\(step)"] = file("\(prefix)\(step)") }
    }
    let all = Array(entries.values)
    return await Task.detached {
        var ranks: [String: [String: Int]] = [:]
        for column in [SortColumn.name, .kind] {
            for ascending in [true, false] {
                let listing = Listing(all, column: column, ascending: ascending)
                ranks["\(column) \(ascending)"] = Dictionary(
                    uniqueKeysWithValues: (0..<listing.count).map { (listing[$0].name, $0) })
            }
        }
        return ranks
    }.value
}

@MainActor @Test(arguments: Array(1...8) as [UInt64])
func randomEditsShowWhatTheModelSays(seed: UInt64) async {
    var random = SeededGenerator(seed: seed)
    let ranks = await ranks()
    var model = TreeModel(disk: deepFolders, rank: ranks["\(SortColumn.name) true"]!)
    let lister = StubLister(deepFolders)
    let pane = Pane(
        location: Location(path: TreeModel.root), service: ListingService(lister: lister),
        systemActions: StubSystemActions(), settings: untouchedSettings())
    let tab = Tab(pane: pane)
    await settle { pane.state.isLoaded }
    pane.expand("a")
    model.expanded.insert("/q/a")
    let tree = tree(pane)
    var log: [String] = []

    /// The pane of the open folder `path`.
    func openPane(at path: String) -> Pane? {
        allBranches(tree).first { $0.pane.location == Location(path: path) }?.pane
    }

    for step in 0..<randomSteps {
        await settle { isSettled(tree) }
        let folder = model.openFolders.randomElement(using: &random)!
        guard let target = openPane(at: folder) else {
            Issue.record("no pane at \(folder); seed \(seed), steps: \(log)")
            return
        }
        let folders = model.rows(of: folder).filter { $0.type == .directory }
        var reloaded: Set<ObjectIdentifier>?
        switch Int.random(in: 0..<11, using: &random) {
        case 0, 1, 2:
            guard let entry = folders.randomElement(using: &random) else { continue }
            let path = TreeModel.path(of: entry.name, in: folder)
            log.append("expand \(path)")
            target.expand(entry.name)
            if model.filter.isEmpty { model.expanded.insert(path) }
        case 3:
            guard let entry = folders.randomElement(using: &random) else { continue }
            let path = TreeModel.path(of: entry.name, in: folder)
            let all = Bool.random(using: &random)
            log.append("collapse \(path) all: \(all)")
            // A collapse forgets the folder whether it is open or closed by a filter.
            if all {
                model.forget(under: path)
            } else {
                model.expanded.remove(path)
            }
            target.collapse(entry.name, all: all)
        case 4:
            let name = addedPrefixes.randomElement(using: &random)! + "\(step)"
            log.append("add \(name) in \(folder)")
            let entry = file(name)
            model.disk[folder] = (model.disk[folder] ?? []).filter { $0.name != name } + [entry]
            lister.set(folder, to: model.disk[folder]!)
            target.apply(.patches([.update(entry)]), at: target.location)
        case 5:
            guard let entry = model.disk[folder]?.randomElement(using: &random) else { continue }
            log.append("remove \(entry.name) in \(folder)")
            model.disk[folder]?.removeAll { $0.name == entry.name }
            lister.set(folder, to: model.disk[folder]!)
            target.apply(.patches([.remove(name: entry.name)]), at: target.location)
        case 6:
            guard
                let entry = deepFolders[folder]?.filter({ $0.type == .directory })
                    .randomElement(using: &random)
            else { continue }
            log.append("add back \(entry.name) in \(folder)")
            model.disk[folder] =
                (model.disk[folder] ?? []).filter { $0.name != entry.name } + [entry]
            lister.set(folder, to: model.disk[folder]!)
            target.apply(.patches([.update(entry)]), at: target.location)
        case 7:
            let column = [SortColumn.name, .kind].randomElement(using: &random)!
            let ascending = Bool.random(using: &random)
            log.append("sort \(column) ascending: \(ascending)")
            model.rank = ranks["\(column) \(ascending)"]!
            pane.setSort(column, ascending: ascending)
        case 8:
            log.append("hidden files \(!model.showsHidden)")
            model.showsHidden.toggle()
            pane.settings.showHidden = model.showsHidden
        case 9:
            let text = ["", "", "a", "1", "zz"].randomElement(using: &random)!
            log.append("filter \"\(text)\"")
            model.filter = NameFilter(text)
            pane.setFilter(text)
        default:
            log.append("reload \(folder)")
            reloaded = Set(allBranches(tree).map { ObjectIdentifier($0.pane) })
            target.reload()
        }
        await settle { isSettled(tree) }
        model.forgetUnlisted()
        let context = "seed \(seed), steps: \(log.joined(separator: "; "))"
        let expected = model.flatRows()
        let rows = (0..<tree.count).map { flat in
            let item = tree.item(atRow: flat)
            let name = tree.listing(of: item.pane).map { $0[item.row].name } ?? "?"
            return String(repeating: "  ", count: item.depth)
                + TreeModel.path(of: name, in: item.pane.location.folderPath)
        }
        guard rows == expected else {
            Issue.record("rows \(rows), expected \(expected); \(context)")
            return
        }
        guard agreesBothWays(tree) else {
            Issue.record("lookups disagree; \(context)")
            return
        }
        if let reloaded {
            #expect(
                Set(allBranches(tree).map { ObjectIdentifier($0.pane) }) == reloaded,
                "a reload closed a branch; \(context)")
        }
    }
    _ = tab
}

#if DEBUG
    /// `count` files `w0000` on.
    private func wideEntries(_ count: Int, prefix: String = "w") -> [DirectoryEntry] {
        (0..<count).map { file(String(format: "\(prefix)%04d", $0)) }
    }

    @MainActor @Test func aPatchInOneBranchDoesNoPerEntryWorkInAnother() async {
        let fixture = PaneFixture(
            at: "/r",
            folders: [
                "/r": [folder("docs"), folder("other")], "/r/docs": wideEntries(4_000),
                "/r/other": wideEntries(4_000),
            ])
        let pane = fixture.pane
        await settle { pane.state.isLoaded }
        pane.expand("docs")
        pane.expand("other")
        await settle { tree(pane).count == 8_002 }
        let docs = branchPane("docs", in: pane, of: pane)
        let other = branchPane("other", in: pane, of: pane)
        other.select(
            Selection(
                Set((0..<2_000).map { ExactName(String(format: "w%04d", $0)) }),
                cursor: ExactName("w1999")))
        let work = other.mainSelectionWork
        let version = other.stateVersion
        let treeWork = tree(pane).mainWork

        docs.apply(.patches([.update(file("a-new"))]), at: docs.location)

        await settle { tree(pane).count == 8_003 }
        #expect(other.mainSelectionWork == work)
        #expect(other.stateVersion == version)
        #expect(tree(pane).mainWork - treeWork < 100)
        #expect(agreesBothWays(tree(pane)))
    }

    /// B6 and B9, the model part: with 20 branches of 1,000 rows under 2,000 rows of their own,
    /// a row lookup either way costs a binary search per level, nothing per entry.
    @MainActor @Test func aRowLookupWithTwentyBranchesDoesNoWorkPerEntry() async throws {
        let names = (0..<20).map { String(format: "f%02d", $0) }
        var folders: [String: [DirectoryEntry]] = [
            "/w2": names.map(folder) + wideEntries(2_000)
        ]
        for name in names { folders["/w2/\(name)"] = wideEntries(1_000, prefix: name) }
        let fixture = PaneFixture(at: "/w2", folders: folders)
        let pane = fixture.pane
        await settle { pane.state.isLoaded }
        for name in names { pane.expand(name) }
        await settle { tree(pane).count == 22_020 }

        let work = tree(pane).mainWork
        var lookups = 0
        for flat in stride(from: 0, to: 22_020, by: 97) {
            let item = tree(pane).item(atRow: flat)
            #expect(tree(pane).flatRow(of: item.pane, row: item.row) == flat)
            lookups += 1
        }

        // A binary search over 20 branches is 5 steps; each lookup searches at most two levels
        // each way.
        #expect(tree(pane).mainWork - work <= lookups * 30)
    }
#endif
