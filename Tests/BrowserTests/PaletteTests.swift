import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser

private let home = "/Users/me"
private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// A palette over every source: a saved workspace "Project 1" whose focused pane is at `/root`,
/// a folder history, a registry the test can add to, and a home folder listed by a stub lister.
@MainActor
private final class PaletteFixture {
    let pane: Pane
    let lister: GatedLister
    let workspace: Workspace
    let list = WorkspaceList()
    let state = State()
    let ran = EventLog<CommandID>()
    let palette: Palette

    /// What the sources read on every query.
    @MainActor final class State {
        var history = FolderHistory()
        var registry = CommandRegistry()
    }

    /// A `heldHome` listing of the home folder waits until the test releases it.
    init(homeFolder: [DirectoryEntry] = [], heldHome: Bool = false) throws {
        lister = GatedLister([
            "/root": .batches([[file("a.txt")]]),
            "\(home)/projects": .batches([[file("b.txt"), file("a.txt")]]),
            home: .batches([homeFolder]),
        ])
        lister.release("/root")
        lister.release("\(home)/projects")
        if !heldHome { lister.release(home) }
        let service = ListingService(lister: lister)
        pane = Pane(
            location: Location(path: "/root"), service: service,
            systemActions: StubSystemActions(), settings: untouchedSettings())
        workspace = Workspace(tab: Tab(pane: pane))
        list.add(workspace)
        try list.save(workspace, as: "Project 1", frame: Rect(x: 0, y: 0, width: 900, height: 600))
        state.registry = try AppCommands.registry()
        var sources: [any PaletteSource] = []
        let list = list
        let workspace = workspace
        let state = state
        sources.append(
            WorkspaceSource(
                list: list,
                open: { id in
                    list.open(id) { _ in preconditionFailure("only open workspaces here") }
                }))
        let open: @MainActor @Sendable (Location) -> Void = { location in
            workspace.selectedTab.focusedPane.navigateSelectingFirstRow(to: location)
        }
        let history: @MainActor @Sendable () -> FolderHistory = { state.history }
        sources.append(
            FolderSource(history: history, workspaces: list, open: open, home: home, now: { now }))
        sources.append(
            PathSource(service: service, history: history, open: open, home: home, now: { now }))
        let ran = ran
        sources.append(
            CommandSource(registry: { state.registry }, run: { ran.append($0) }))
        palette = Palette(sources: sources)
    }

    func visit(_ path: String, times: Int = 1, at date: Date = now) {
        for _ in 0..<times {
            state.history.visit(path, at: date)
        }
    }

    /// Sets the query and waits until its results are ranked.
    func search(_ query: String) async {
        palette.setQuery(query)
        await settle { !palette.isRanking }
    }

    var titles: [String] { palette.results.map(\.item.title) }

    func result(titled title: String) throws -> Palette.Result {
        try #require(palette.results.first { $0.item.title == title })
    }
}

@MainActor @Test func aSavedWorkspaceRanksAboveARecentFolderOfTheSameScore() async throws {
    let fixture = try PaletteFixture()
    // As often and lately as the frecency bonus counts, so only the workspace bonus is left.
    fixture.visit("\(home)/projects", times: 10)

    await fixture.search("proj")

    let titles = fixture.titles
    let workspace = try #require(titles.firstIndex(of: "Project 1"))
    let folder = try #require(titles.firstIndex(of: "~/projects"))
    #expect(workspace < folder)
    #expect(workspace == 0)
}

@MainActor @Test func atEqualScoreTheMoreVisitedFolderRanksFirst() async throws {
    let fixture = try PaletteFixture()
    // "ss" scores "Sessions" and "Screenshots" alike; the matcher alone puts the shorter first.
    fixture.visit("\(home)/Sessions")
    fixture.visit("\(home)/Screenshots", times: 10)

    await fixture.search("ss")

    let titles = fixture.titles
    let often = try #require(titles.firstIndex(of: "~/Screenshots"))
    let once = try #require(titles.firstIndex(of: "~/Sessions"))
    #expect(often < once)
}

@MainActor @Test func anEmptyQueryListsWorkspacesThenFoldersThenCommands() async throws {
    let fixture = try PaletteFixture()
    fixture.visit("/once")
    fixture.visit("/often", times: 5)

    await fixture.search("")

    let kinds = fixture.palette.results.map(\.item.kind)
    #expect(kinds.first == .workspace)
    #expect(kinds.contains(.folder) && kinds.contains(.command))
    #expect(kinds == kinds.sorted())
    let folders = fixture.palette.results.filter { $0.item.kind == .folder }.map(\.item.title)
    // The most frecent first; the open pane's folder, never visited, last.
    #expect(folders == ["/often", "/once", "/root"])
    #expect(fixture.palette.results.count == Palette.limit)
}

/// A pane at a server shows no folder, so the folders ⌘K lists leave it out
/// (0114-server-location.md).
@MainActor @Test func aPaneAtAServerIsNoFolderOfThePalette() async throws {
    let fixture = try PaletteFixture()
    let server = await PaneFixture.atServer()
    fixture.list.add(Workspace(tab: server.tab))
    let source = FolderSource(
        history: { FolderHistory() }, workspaces: fixture.list,
        open: { _ in preconditionFailure("nothing is chosen") }, home: home, now: { now })

    let items = EventLog<[String]>()
    source.gather("") { items.append($0.map(\.title)) }

    #expect(items.all == [["/root"]])
}

@MainActor @Test func choosingAFolderHandsItsLocationToOpen() throws {
    var history = FolderHistory()
    history.visit("\(home)/projects", at: now)
    let opened = EventLog<Location>()
    let source = FolderSource(
        history: { history }, workspaces: WorkspaceList(), open: { opened.append($0) },
        home: home, now: { now })

    let items = EventLog<[PaletteItem]>()
    source.gather("") { items.append($0) }
    try #require(items.all.first?.first).action()

    #expect(opened.all == [Location(path: "\(home)/projects")])
}

@MainActor @Test func aTypedPathListsItsParentsMatchingFolders() async throws {
    let fixture = try PaletteFixture(homeFolder: [
        folder("Documents"), folder("Downloads"), folder("Music"), file("Doc.txt"),
    ])

    fixture.palette.setQuery("~/Do")
    await settle {
        fixture.titles.contains("~/Documents") && fixture.titles.contains("~/Downloads")
    }

    #expect(!fixture.titles.contains("~/Music"))
    #expect(!fixture.titles.contains("~/Doc.txt"))
    let documents = try fixture.result(titled: "~/Documents")
    #expect(documents.ranges.map { String(documents.item.title[$0]) } == ["Do"])
    #expect(fixture.lister.calls.filter { $0.path == home }.allSatisfy { !$0.onMainThread })
}

@MainActor @Test func aCommandItemRunsItsCommand() async throws {
    let fixture = try PaletteFixture()

    await fixture.search("rename workspace")
    fixture.palette.run(try fixture.result(titled: WorkspaceCommands.rename.title))

    #expect(fixture.ran.all == [WorkspaceCommands.rename.id])
}

@MainActor @Test func aFolderItemNavigatesTheFocusedPane() async throws {
    let fixture = try PaletteFixture()
    fixture.visit("\(home)/projects")

    await fixture.search("projects")
    fixture.palette.run(try fixture.result(titled: "~/projects"))

    #expect(fixture.pane.location == Location(path: "\(home)/projects"))
    // Its first row is selected once listed (Pane.navigateSelectingFirstRow).
    await settle { fixture.pane.selection.cursor == ExactName("a.txt") }
}

@MainActor @Test func aTypedPathsFolderSelectsItsFirstRowOnceListed() async throws {
    let fixture = try PaletteFixture(homeFolder: [folder("projects")])

    fixture.palette.setQuery("~/pro")
    await settle { fixture.titles.contains("~/projects") }
    fixture.palette.run(try fixture.result(titled: "~/projects"))

    #expect(fixture.pane.location == Location(path: "\(home)/projects"))
    await settle { fixture.pane.selection.cursor == ExactName("a.txt") }
}

@MainActor @Test func aWorkspaceItemOpensIt() async throws {
    let fixture = try PaletteFixture()
    let other = Workspace(tab: Tab(pane: fixture.pane.newPane(at: Location(path: "/root"))))
    fixture.list.add(other)
    #expect(fixture.list.workspaces.first === other)

    await fixture.search("project 1")
    fixture.palette.run(try fixture.result(titled: "Project 1"))

    #expect(fixture.list.workspaces.first === fixture.workspace)
}

@MainActor @Test func aCommandRegisteredWhileThePaletteIsOpenShowsAtTheNextKey() async throws {
    let fixture = try PaletteFixture()
    await fixture.search("zebra")
    #expect(!fixture.titles.contains("Zebra Crossing"))

    try fixture.state.registry.register(
        Command(id: CommandID("test.zebra"), title: "Zebra Crossing", chords: []))
    await fixture.search("zebra")

    #expect(fixture.titles.first == "Zebra Crossing")
}

/// A source that hands over its items only when the test says, as a listing would.
@MainActor
private final class HeldSource: PaletteSource {
    var delivers: [@MainActor ([PaletteItem]) -> Void] = []

    func gather(_ query: String, deliver: @escaping @MainActor ([PaletteItem]) -> Void) {
        delivers.append(deliver)
    }

    func cancel() {}
}

@MainActor @Test func itemsGatheredForAnEarlierQueryAreDropped() async throws {
    let source = HeldSource()
    let palette = Palette(sources: [source])
    let item = { (title: String) in
        PaletteItem(id: .command(CommandID("test.\(title)")), title: title, action: {})
    }

    palette.setQuery("a")
    palette.setQuery("ab")
    source.delivers[0]([item("abc")])
    await settle { !palette.isRanking }
    #expect(palette.results.isEmpty)

    source.delivers[1]([item("abd")])
    await settle { !palette.isRanking }
    #expect(palette.results.map(\.item.title) == ["abd"])
}

@MainActor @Test func aCommandItemShowsItsFirstChord() async throws {
    let fixture = try PaletteFixture()

    await fixture.search("go to folder")

    let goTo = try fixture.result(titled: NavigationCommands.goToFolder.title)
    #expect(goTo.item.chord == NavigationCommands.goToFolder.chords.first)
}

@MainActor @Test func frecencyLiftsAFolderPastASlightlyBetterMatch() async throws {
    let fixture = try PaletteFixture()
    // "gh" scores 18 in "GitHub" by initials and 16 in "ghost" by a run.
    let github = try #require(FuzzyMatcher("gh").score(FuzzyMatcher.Candidate("~/GitHub")))
    let ghost = try #require(FuzzyMatcher("gh").score(FuzzyMatcher.Candidate("~/ghost")))
    #expect((1...4).contains(github - ghost))
    fixture.visit("\(home)/GitHub", at: now - 30 * 86_400)
    fixture.visit("\(home)/ghost", times: 10)

    await fixture.search("gh")

    let titles = fixture.titles
    #expect(
        try #require(titles.firstIndex(of: "~/ghost")) < #require(titles.firstIndex(of: "~/GitHub"))
    )
}

@Test func inABucketTheMoreFrecentFolderOfAnEqualMatchRanksFirst() {
    // Both get the largest frecency bonus and score alike; they are handed over least frecent
    // first.
    let item = { (name: String, frecency: Double) in
        PaletteItem(id: .folder(path: "/\(name)"), title: "~/\(name)", frecency: frecency) {}
    }
    let results = Palette.rank([[item("alpha", 20), item("alphb", 30)]], for: "alp", limit: 10)

    #expect(results.map(\.item.title) == ["~/alphb", "~/alpha"])
}

@MainActor @Test func dotFoldersShowOnlyOnceADotIsTypedButFlagHiddenOnesAlways() async throws {
    let library = DirectoryEntry(
        name: "Library", type: .directory, size: nil, modified: testDate, isHidden: true,
        isDataless: false)
    let fixture = try PaletteFixture(homeFolder: [folder(".config"), folder("config"), library])

    fixture.palette.setQuery("~/c")
    await settle { fixture.titles.contains("~/config") }
    #expect(!fixture.titles.contains("~/.config"))

    fixture.palette.setQuery("~/.c")
    await settle { fixture.titles.contains("~/.config") }

    fixture.palette.setQuery("~/Li")
    await settle { fixture.titles.contains("~/Library") }
}

@MainActor @Test func closingThePaletteStopsAPathListing() async throws {
    let fixture = try PaletteFixture(homeFolder: [folder("Documents")], heldHome: true)

    await fixture.search("~/Do")
    await settle { fixture.lister.calls.contains { $0.path == home } }
    fixture.palette.close()
    fixture.lister.release(home)
    await settle { fixture.lister.batchesDelivered >= 1 }
    await drainMainQueue()
    await drainMainQueue()

    #expect(!fixture.titles.contains("~/Documents"))
}

@MainActor @Test func anotherQueryStopsAPathListing() async throws {
    let fixture = try PaletteFixture(homeFolder: [folder("Documents")], heldHome: true)

    await fixture.search("~/Do")
    await settle { fixture.lister.calls.contains { $0.path == home } }
    await fixture.search("Do")
    fixture.lister.release(home)
    await settle { fixture.lister.batchesDelivered >= 1 }
    await drainMainQueue()
    await drainMainQueue()

    // Back to the path: its folder is listed again rather than handed over from the stopped load.
    #expect(!fixture.titles.contains("~/Documents"))
    fixture.palette.setQuery("~/Do")
    await settle { fixture.titles.contains("~/Documents") }
    #expect(fixture.lister.calls.filter { $0.path == home }.count == 2)
}

@Test func aSlowOrGivenUpLoadKeepsThePathsFolders() {
    let maker = PathSource.ItemMaker(
        location: Location(path: home), typed: "~/", history: FolderHistory(), now: now,
        open: { _ in preconditionFailure("nothing is chosen") })

    #expect(maker.items(for: .slow(rootVolumeName: "Mac", volumeName: "Mac")) == nil)
    #expect(maker.items(for: .gaveUp(rootVolumeName: "Mac", volumeName: "Mac")) == nil)
}

@Test func choosingATypedPathsFolderHandsItsLocationToOpen() async throws {
    let opened = EventLog<Location>()
    let maker = PathSource.ItemMaker(
        location: Location(path: home), typed: "~/", history: FolderHistory(), now: now,
        open: { opened.append($0) })
    let listing = await Task.detached { Listing([folder("projects")]) }.value

    let item = try #require(maker.items(for: .full(listing, rootVolumeName: "Mac"))?.shown.first)
    await item.action()

    #expect(opened.all == [Location(path: "\(home)/projects")])
}

@Test func aFullListingReusesTheItemsOfItsFirstBatch() async {
    let maker = PathSource.ItemMaker(
        location: Location(path: home), typed: "~/", history: FolderHistory(), now: now,
        open: { _ in preconditionFailure("nothing is chosen") })
    let listing = { (names: [String]) in
        await Task.detached { Listing(names.map(folder) + [file("x.txt")]) }.value
    }
    let first = await listing(["a", "b"])
    let full = await listing(["a", "b", "c", "d"])

    let firstItems = maker.items(for: .firstBatch(first, rootVolumeName: "Mac"))
    let fullItems = maker.items(for: .full(full, rootVolumeName: "Mac"))

    #expect(firstItems?.shown.map { $0.title } == ["~/a", "~/b"])
    #expect(fullItems?.shown.map { $0.title } == ["~/a", "~/b", "~/c", "~/d"])
    #expect(maker.madeCount == 4)
}

@MainActor @Test func aFolderPastTheHistorysCapIsNotListed() async throws {
    let fixture = try PaletteFixture()
    fixture.visit("/stale-folder", at: now - 30 * 86_400)
    for index in 0..<FolderHistory.mostFolders {
        fixture.visit("/kept\(index)")
    }

    await fixture.search("stale-folder")
    #expect(!fixture.titles.contains("/stale-folder"))
    await fixture.search("kept999")
    #expect(fixture.titles.first == "/kept999")
}

@MainActor @Test func aNewQueryCancelsTheRankingItReplaces() async throws {
    let fixture = try PaletteFixture()

    fixture.palette.setQuery("a")
    let first = fixture.palette.ranking
    fixture.palette.setQuery("ab")

    #expect(first?.isCancelled == true)
    await settle { !fixture.palette.isRanking }
}

@MainActor @Test func closingThePaletteCancelsItsRankingAndKeepsItsResults() async throws {
    let fixture = try PaletteFixture()
    await fixture.search("a")
    let titles = fixture.titles
    var changes = 0
    fixture.palette.onChange = { changes += 1 }

    fixture.palette.setQuery("ab")
    let ranking = fixture.palette.ranking
    fixture.palette.close()
    await settle { !fixture.palette.isRanking }

    #expect(ranking?.isCancelled == true)
    #expect(fixture.titles == titles)
    #expect(changes == 0)
}

@Test func aCancelledRankingStopsBetweenBuckets() {
    let items = [
        PaletteItem(id: .workspace(UUID()), title: "abc") {},
        PaletteItem(id: .folder(path: "/abc"), title: "/abc") {},
        PaletteItem(id: .command(CommandID("test.abc")), title: "abc") {},
    ]
    let checks = EventLog<Int>()

    let results = Palette.rank(
        [items], for: "abc", limit: 10,
        isCancelled: {
            checks.append(checks.all.count)
            return checks.all.count > 1
        })

    #expect(results.isEmpty)
    #expect(checks.all.count == 2)
}

@MainActor @Test func commandsThatCantRunFromThePaletteAreLeftOutOfIt() throws {
    let registry = try AppCommands.registry()
    var listed: [PaletteItem] = []

    CommandSource(registry: { registry }, run: { _ in }).gather("") { listed = $0 }

    let ids = Set(
        listed.compactMap { item -> CommandID? in
            guard case .command(let id) = item.id else { return nil }
            return id
        })
    #expect(ids == Set(registry.commands.map(\.id)).subtracting(CommandSource.unlisted))
    typealias Rows = SelectionCommands
    let rowKeys = [
        Rows.selectNext, Rows.selectPrevious, Rows.selectFirst, Rows.selectLast, Rows.extendDown,
        Rows.extendUp, Rows.tenRowsDown, Rows.tenRowsUp, Rows.pageDown, Rows.pageUp,
    ]
    #expect(
        CommandSource.unlisted
            == Set(
                ([WindowCommands.openInNewTab, WindowCommands.showPalette] + rowKeys).map(\.id)))
}

/// Workspaces, folders of every frecency bonus and commands, with titles drawn from a few
/// words so that most queries match many of them, and a batch that hands some folders over
/// again, as a typed path's folders can be visited ones.
private func seededCorpus() -> [[PaletteItem]] {
    var generator = SeededGenerator(seed: 85)
    let words = ["pro", "Project", "projects", "pr", "jo", "docs", "src", "o", "p", "j", "pjr"]
    let separators = ["/", " ", "-", ""]
    func title(using generator: inout SeededGenerator) -> String {
        var title = ""
        for _ in 0..<Int.random(in: 1...4, using: &generator) {
            title += separators.randomElement(using: &generator)!
            title += words.randomElement(using: &generator)!
        }
        return title
    }
    let frecencies: [Double] = [0, 0.5, 1, 2, 4, 9, 16, 40]
    let workspaces = (0..<20).map { _ in
        PaletteItem(id: .workspace(UUID()), title: title(using: &generator)) {}
    }
    let folders = (0..<3_000).map { index in
        PaletteItem(
            id: .folder(path: "/\(index)"), title: "~/" + title(using: &generator),
            frecency: frecencies.randomElement(using: &generator)!
        ) {}
    }
    let commands = (0..<100).map { index in
        PaletteItem(id: .command(CommandID("test.\(index)")), title: title(using: &generator)) {}
    }
    return [workspaces, folders, commands, Array(folders.prefix(500))]
}

/// Ranks `gathered` for each of `queries` in turn, each after the last's ranking, and expects
/// what a ranking of everything gives.
private func expectEachRankingAfterTheLastIsTheFullOne(
    _ gathered: [[PaletteItem]], for queries: [String], limit: Int = Palette.limit
) throws {
    var narrowing: Palette.Narrowing?
    for query in queries {
        let ranked = try #require(
            Palette.ranking(of: gathered, for: query, limit: limit, after: narrowing))
        let full = Palette.rank(gathered, for: query, limit: limit)
        #expect(!full.isEmpty || query.hasSuffix("x"), "\(query)")
        #expect(ranked.results.map(\.item.id) == full.map(\.item.id), "\(query)")
        #expect(ranked.results.map(\.score) == full.map(\.score), "\(query)")
        #expect(ranked.results.map(\.ranges) == full.map(\.ranges), "\(query)")
        narrowing = ranked.narrowing
    }
}

/// A query that extends the last scores only the last's matches; a shorter one, one that
/// changes a letter or a blank one scores every item again (0085-palette-ranking.md).
@Test func aRankingAfterTheLastRanksAsAFullOneAsTheQueryGrowsAndShrinks() throws {
    try expectEachRankingAfterTheLastIsTheFullOne(
        seededCorpus(),
        for: [
            "p", "pr", "pro", "proj", "proje", "proj", "pro", "pro ", "pro j", "pro jx", "pro j",
            "", "o", "oj", "ojd", "Ojd", "ojds", "jo", "pjr", "pjrx",
        ])
}

@Test func aTypedPathsRankingAfterTheLastRanksAsAFullOne() throws {
    let names = ["Documents", "Downloads", "Desktop", "dev", "docs", "Dropbox", "data", "Ödön"]
    let folders = names.map { name in
        PaletteItem(id: .folder(path: "/Users/me/\(name)"), title: "~/" + name, matchOffset: 2) {}
    }

    try expectEachRankingAfterTheLastIsTheFullOne(
        [folders], for: ["~/d", "~/do", "~/doc", "~/do", "~/dw", "~/o", "~/od", "~/odo"])
}

@Test func aQueryThatExtendsTheLastScoresOnlyTheLastsMatches() throws {
    let items = ["docs", "Documents", "dictionary"].map { title in
        PaletteItem(id: .command(CommandID("test.\(title)")), title: title) {}
    }
    let first = try #require(Palette.ranking(of: [items], for: "d", limit: 10, after: nil))
    #expect(first.results.count == 3)
    // As if "dictionary" hadn't matched "d".
    let narrowing = Palette.Narrowing(
        query: first.narrowing.query, gathered: first.narrowing.gathered,
        items: first.narrowing.items, matches: [0, 1], offsets: first.narrowing.offsets)

    let extended = try #require(
        Palette.ranking(of: [items], for: "di", limit: 10, after: narrowing))
    let shorter = try #require(Palette.ranking(of: [items], for: "", limit: 10, after: narrowing))

    #expect(extended.results.isEmpty)
    #expect(shorter.results.count == 3)
}

/// New items handed over between keys, as a listing's next batch or a command registered while
/// the palette is open, are scored though the query extends the last.
@Test func itemsHandedOverAfterTheLastRankingAreScored() throws {
    var gathered = seededCorpus()
    let first = try #require(
        Palette.ranking(of: gathered, for: "pr", limit: 10_000, after: nil))
    gathered[1].append(PaletteItem(id: .folder(path: "/new"), title: "~/new-pro") {})

    let ranked = try #require(
        Palette.ranking(of: gathered, for: "pro", limit: 10_000, after: first.narrowing))

    #expect(ranked.results.contains { $0.item.id == .folder(path: "/new") })
    let full = Palette.rank(gathered, for: "pro", limit: 10_000)
    #expect(ranked.results.map(\.item.id) == full.map(\.item.id))
}

/// Where `items` keeps its elements: the same for an array handed over again unchanged.
private func storage(of items: [PaletteItem]) -> UnsafeRawPointer? {
    items.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) }
}

/// What `source` hands over for `query`, synchronously.
@MainActor
private func gathered(from source: some PaletteSource, for query: String = "") -> [PaletteItem] {
    var items: [PaletteItem]?
    source.gather(query) { items = $0 }
    guard let items else { preconditionFailure("a sync source handed over nothing") }
    return items
}

/// The commands' items are made again only when the registry's commands or chords change, so
/// the palette can keep its matches while the query grows (0085-palette-ranking.md).
@MainActor @Test func theCommandSourceMakesItsItemsAgainOnlyWhenTheCommandsChange() throws {
    var registry = CommandRegistry()
    try registry.register(
        Command(
            id: CommandID("test.a"), title: "Alpha", chords: [KeyChord("a", modifiers: .command)]))
    let source = CommandSource(registry: { registry }, run: { _ in })
    let first = gathered(from: source)
    #expect(storage(of: gathered(from: source, for: "al")) == storage(of: first))

    // The same command with another chord, as the user's shortcuts give it.
    registry = CommandRegistry()
    try registry.register(
        Command(
            id: CommandID("test.a"), title: "Alpha", chords: [KeyChord("b", modifiers: .command)]))
    let rebound = gathered(from: source)
    #expect(rebound.map(\.chord) == [KeyChord("b", modifiers: .command)])

    try registry.register(Command(id: CommandID("test.b"), title: "Beta", chords: []))
    #expect(gathered(from: source).map(\.title) == ["Alpha", "Beta"])
}

/// The saved workspaces' items are made again only when one is saved, renamed, opened, closed
/// or deleted.
@MainActor @Test func theWorkspaceSourceMakesItsItemsAgainOnlyWhenTheWorkspacesChange() throws {
    let fixture = try PaletteFixture()
    let source = WorkspaceSource(list: fixture.list, open: { _ in })
    let first = gathered(from: source)
    #expect(first.map(\.title) == ["Project 1"])
    #expect(storage(of: gathered(from: source, for: "pro")) == storage(of: first))

    try fixture.list.rename(fixture.workspace, as: "Project 2")

    #expect(gathered(from: source).map(\.title) == ["Project 2"])
}
