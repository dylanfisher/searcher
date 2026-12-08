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
