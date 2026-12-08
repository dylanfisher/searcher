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

// MARK: - Random edits against a naive flattening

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

/// The tree's rows walked one by one: each pane's rows, each expanded folder's rows after its
/// row.
@MainActor
private func naiveRows(_ tree: ListTree, in pane: Pane, depth: Int = 0) -> [ListTree.Item] {
    guard let listing = tree.listing(of: pane) else { return [] }
    var rows: [ListTree.Item] = []
    for row in 0..<listing.count {
        rows.append(ListTree.Item(pane: pane, row: row, depth: depth))
        if let branch = tree.branch(named: listing[row].name, in: pane) {
            rows += naiveRows(tree, in: branch.pane, depth: depth + 1)
        }
    }
    return rows
}

@MainActor @Test(arguments: Array(1...8) as [UInt64])
func randomEditsKeepTheRowMapEqualToANaiveFlattening(seed: UInt64) async {
    var random = SeededGenerator(seed: seed)
    let fixture = PaneFixture(at: "/q", folders: deepFolders)
    let pane = fixture.pane
    await settle { pane.state.isLoaded }
    pane.expand("a")
    let tree = tree(pane)
    var log: [String] = []
    for step in 0..<150 {
        await settle { isSettled(tree) }
        let branches = allBranches(tree)
        let target = branches.randomElement(using: &random)!
        let rows =
            tree.listing(of: target.pane).map { listing in
                (0..<listing.count).map { listing[$0] }
            } ?? []
        switch Int.random(in: 0..<9, using: &random) {
        case 0, 1, 2:
            let folders = rows.filter {
                $0.type == .directory && tree.branch(named: $0.name, in: target.pane) == nil
            }
            guard let name = folders.randomElement(using: &random)?.name else { continue }
            log.append("expand \(name) in \(target.pane.location.folderPath)")
            target.pane.expand(name)
        case 3:
            guard let parent = target.parent else { continue }
            let all = Bool.random(using: &random)
            log.append("collapse \(target.name) all: \(all)")
            parent.pane.collapse(target.name, all: all)
        case 4:
            let name = ["0", "g", "n", "zz"].randomElement(using: &random)! + "\(step)"
            log.append("add \(name) in \(target.pane.location.folderPath)")
            target.pane.apply(.patches([.update(file(name))]), at: target.pane.location)
        case 5:
            guard let entry = rows.randomElement(using: &random) else { continue }
            log.append("remove \(entry.name) in \(target.pane.location.folderPath)")
            target.pane.apply(.patches([.remove(name: entry.name)]), at: target.pane.location)
        case 6:
            guard case .folder(let path) = target.pane.location,
                let folder = deepFolders[path]?.filter({ $0.type == .directory })
                    .randomElement(using: &random)
            else { continue }
            log.append("add back \(folder.name) in \(path)")
            target.pane.apply(.patches([.update(folder)]), at: target.pane.location)
        case 7:
            let column = [SortColumn.name, .kind].randomElement(using: &random)!
            let ascending = Bool.random(using: &random)
            log.append("sort \(column) ascending: \(ascending)")
            pane.setSort(column, ascending: ascending)
        default:
            log.append("hidden files \(!pane.settings.showHidden)")
            pane.settings.showHidden.toggle()
        }
        await settle { isSettled(tree) }
        let naive = naiveRows(tree, in: pane)
        let context = "seed \(seed), steps: \(log.joined(separator: "; "))"
        guard tree.count == naive.count else {
            Issue.record("count \(tree.count), walked \(naive.count); \(context)")
            return
        }
        for (flat, item) in naive.enumerated() {
            let found = tree.item(atRow: flat)
            guard found.pane === item.pane, found.row == item.row, found.depth == item.depth,
                tree.flatRow(of: item.pane, row: item.row) == flat
            else {
                Issue.record("row \(flat) disagrees; \(context)")
                return
            }
        }
        for branch in allBranches(tree) {
            #expect(
                tree.listing(of: branch.pane)?.count == branch.pane.state.listing?.count,
                "\(context)")
        }
    }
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
