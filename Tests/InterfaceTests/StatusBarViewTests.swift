import AppKit
import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

/// A free-space read for tests: records each call and the thread it ran on, and holds it while
/// `holds` until `release`, then returns `bytes`.
private final class HeldRead: @unchecked Sendable {
    private let condition = NSCondition()
    private let bytes: Int64
    private var holds: Bool
    private var callThreads: [Bool] = []

    init(bytes: Int64, holds: Bool = false) {
        self.bytes = bytes
        self.holds = holds
    }

    var calls: Int { condition.withLock { callThreads.count } }
    /// Whether every read ran on a `BlockingCallThread`, off the main thread.
    var ranOffMain: Bool { condition.withLock { callThreads.allSatisfy { $0 } } }

    func release() {
        condition.withLock {
            holds = false
            condition.broadcast()
        }
    }

    func read(_ path: String) throws -> Int64? {
        condition.lock()
        defer { condition.unlock() }
        callThreads.append(BlockingCallThread.isCurrent && !Thread.isMainThread)
        while holds { condition.wait() }
        return bytes
    }
}

/// A `StubLister` whose `/root/locked` can't be read.
private final class LockedLister: Lister, @unchecked Sendable {
    private let lister: StubLister

    init(_ folders: [String: [DirectoryEntry]]) {
        lister = StubLister(folders)
    }

    func list(_ path: String, onBatch: ([DirectoryEntry]) throws -> Void) throws {
        if path == "/root/locked" { throw ListingError(path: path, code: EACCES) }
        try lister.list(path, onBatch: onBatch)
    }
}

/// A browser window at `/root` that is never shown, with its first pane loaded and its table
/// first responder, and its free space read by `read`.
@MainActor
private struct Fixture {
    let controller: BrowserWindowController
    let window: NSWindow
    let read: HeldRead

    init(
        settings: Settings = untouchedSettings(), folders: [String: [DirectoryEntry]] = folders,
        read: HeldRead = HeldRead(bytes: 789_740_000_000),
        volume: VolumeIdentity = ListingService.listerVolume
    ) async throws {
        self.read = read
        controller = BrowserWindowController(
            location: Location(path: "/root"),
            service: ListingService(
                lister: LockedLister(folders), rootVolumeName: { "Test Disk" },
                volumeOf: { _ in volume }),
            systemActions: StubSystemActions(), settings: settings,
            favorites: Favorites(settings: settings), volumes: StubSidebarVolumes().list(),
            freeSpace: FreeSpace(read: read.read))
        window = try #require(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let workspace = controller.workspace
        await settle { workspace.selectedTab.focusedPane.state.isLoaded }
    }

    static let folders = [
        "/root": [folder("docs"), file("a.txt"), file("b.txt"), file(".hidden"), folder("empty")],
        "/root/docs": [file("inside.txt")],
        "/root/empty": [],
        "/": [folder("root")],
    ]

    var tab: Tab { controller.workspace.selectedTab }
    var text: String { controller.statusBar.text }

    var keyTable: ListingTableView {
        get throws { try #require(window.firstResponder as? ListingTableView) }
    }

    /// Waits until the bar says `expected`; fails the test on the caller's line if it never
    /// does.
    func waitForText(_ expected: String, line: Int = #line) async {
        await settle(line: line) { controller.statusBar.text == expected }
    }

    /// `view`'s frame in the window.
    func frame(of view: NSView) -> NSRect {
        view.convert(view.bounds, to: nil)
    }
}

/// The item that runs command `id`, anywhere in `menu`.
@MainActor
private func menuItem(_ id: CommandID, in menu: NSMenu) -> NSMenuItem? {
    for item in menu.items {
        if item.representedObject as? CommandID == id { return item }
        if let found = item.submenu.flatMap({ menuItem(id, in: $0) }) { return found }
    }
    return nil
}

private let available = ", 789.74 GB available"

/// A key that leaves the counts and the space as they were builds no new line; one that
/// changes the number selected does (0131).
@MainActor @Test func theBarBuildsItsLineOnlyWhenItsCountsChange() async throws {
    let fixture = try await Fixture()
    let pane = fixture.tab.focusedPane
    await fixture.waitForText("4 items" + available)
    pane.select(Selection([ExactName("a.txt")], cursor: ExactName("a.txt")))
    #expect(fixture.text == "1 of 4 selected" + available)
    let builds = fixture.controller.statusTextCount
    let selection = pane.selection

    try fixture.keyTable.keyDown(
        with: try keyEvent(functionKey(NSDownArrowFunctionKey), modifiers: arrowFlags))

    #expect(pane.selection != selection)
    #expect(fixture.text == "1 of 4 selected" + available)
    #expect(fixture.controller.statusTextCount == builds)

    try fixture.keyTable.keyDown(
        with: try keyEvent(
            functionKey(NSUpArrowFunctionKey), modifiers: arrowFlags.union(.shift)))

    #expect(fixture.text == "2 of 4 selected" + available)
    #expect(fixture.controller.statusTextCount == builds + 1)
}

/// The bar counts the rows the list shows, hidden files only while they show, and the
/// selection, as Finder's status bar does.
@MainActor @Test func theBarCountsTheRowsAndTheSelectionTheListShows() async throws {
    let fixture = try await Fixture()
    let pane = fixture.tab.focusedPane
    await fixture.waitForText("4 items" + available)

    pane.select(Selection([ExactName("a.txt")], cursor: ExactName("a.txt")))
    #expect(fixture.text == "1 of 4 selected" + available)

    pane.select(
        Selection([ExactName("a.txt"), ExactName("b.txt")], cursor: ExactName("b.txt")))
    #expect(fixture.text == "2 of 4 selected" + available)

    pane.select(Selection())
    pane.settings.showHidden = true
    await fixture.waitForText("5 items" + available)

    pane.settings.showHidden = false
    await fixture.waitForText("4 items" + available)

    pane.navigate(to: Location(path: "/root/docs"))
    await fixture.waitForText("1 item" + available)

    pane.navigate(to: Location(path: "/root/empty"))
    await fixture.waitForText("0 items" + available)
}

/// In column view the bar counts the folder the window is titled after: the folder selected in
/// the focused column, once its column lists, else the focused column's own, with its selection.
@MainActor @Test func inColumnViewTheBarCountsTheFolderTheTitleNames() async throws {
    let fixture = try await Fixture()
    try fixture.keyTable.keyDown(with: try keyEvent("3", modifiers: .command))
    let pane = fixture.tab.focusedPane
    await settle { pane.commandPane !== pane && pane.commandPane.state.isLoaded }
    let trail = try #require(pane.columnTrail)
    let rootColumn = pane.commandPane
    await fixture.waitForText("4 items" + available)

    rootColumn.select(Selection([ExactName("docs")], cursor: ExactName("docs")))

    #expect(fixture.window.title == "docs")
    await settle { trail.selectedFolderColumn?.state.isLoaded == true }
    await fixture.waitForText("1 item" + available)

    rootColumn.select(Selection([ExactName("a.txt")], cursor: ExactName("a.txt")))

    #expect(fixture.window.title == "root")
    #expect(fixture.text == "1 of 4 selected" + available)

    rootColumn.select(Selection([ExactName("empty")], cursor: ExactName("empty")))

    await settle { trail.selectedFolderColumn?.state.isLoaded == true }
    await fixture.waitForText("0 items" + available)
}

/// With two panes the bar is the focused pane's, its path and its line, and follows the focus.
@MainActor @Test func theBarFollowsTheFocusedPane() async throws {
    let fixture = try await Fixture()
    let path = fixture.controller.statusBar.pathBar
    let left = fixture.tab.layout.focused
    try fixture.keyTable.keyDown(with: try keyEvent("T", modifiers: [.command, .shift]))
    let right = fixture.tab.layout.focused
    #expect(right != left)
    let rightPane = try #require(fixture.tab.panes[right])
    rightPane.navigate(to: Location(path: "/root/docs"))
    await fixture.waitForText("1 item" + available)
    #expect(path.location == Location(path: "/root/docs"))
    #expect(path.segments.map(\.title) == ["Test Disk", "root", "docs"])

    let leftView = try #require(fixture.controller.paneViewController(for: left))
    #expect(fixture.window.makeFirstResponder(leftView.keyView))

    #expect(fixture.text == "4 items" + available)
    #expect(path.location == Location(path: "/root"))
    #expect(path.segments.map(\.title) == ["Test Disk", "root"])
}

/// In a split, a click on a folder in the bar's path navigates the focused pane, and a
/// Cmd-click opens a tab from it; the other pane stays where it was.
@MainActor @Test func aClickOnThePathNavigatesTheFocusedPane() async throws {
    let fixture = try await Fixture()
    let left = fixture.tab.focusedPane
    try fixture.keyTable.keyDown(with: try keyEvent("T", modifiers: [.command, .shift]))
    let right = fixture.tab.focusedPane
    #expect(right !== left)
    right.navigate(to: Location(path: "/root/docs"))
    await fixture.waitForText("1 item" + available)
    let path = fixture.controller.statusBar.pathBar

    // The volume, then `root`, then `docs`.
    path.segments[1].performClick(nil)

    await settle { right.location == Location(path: "/root") && right.state.isLoaded }
    #expect(left.location == Location(path: "/root"))
    #expect(right.selection.cursor == ExactName("docs"))
    #expect(fixture.tab.focusedPane === right)
    #expect(try fixture.keyTable.isDescendant(of: fixture.controller.paneViewController.view))
    await settle { path.segments.count == 2 }

    path.currentModifierFlags = { .command }
    path.segments[0].performClick(nil)

    #expect(fixture.controller.workspace.tabs.count == 2)
    #expect(fixture.tab.focusedPane.location == Location(path: "/"))
}

/// A folder deep enough that its path shrinks in a narrow window.
private let deepPath =
    "/root/a folder with quite a long name/another folder with a long name/the folder shown"

/// `Fixture.folders` with the folders down to `deepPath`.
@MainActor
private var deepFolders: [String: [DirectoryEntry]] {
    Fixture.folders.merging([
        "/root": [folder("a folder with quite a long name")],
        "/root/a folder with quite a long name": [folder("another folder with a long name")],
        "/root/a folder with quite a long name/another folder with a long name": [
            folder("the folder shown")
        ],
        deepPath: [file("a.txt")],
    ]) { $1 }
}

/// The path sits at the bar's left and the line at its right, and the path never reaches the
/// line: in a narrow window it shrinks its middle folders and the line stays whole, and only
/// once the path is as narrow as it goes does the line truncate at its tail
/// (docs/decisions/0144-path-in-the-status-bar.md).
@MainActor @Test func thePathShrinksBeforeTheLineTruncates() async throws {
    let fixture = try await Fixture(folders: deepFolders)
    fixture.tab.focusedPane.navigate(to: Location(path: deepPath))
    await fixture.waitForText("1 item" + available)
    let bar = fixture.controller.statusBar
    let path = bar.pathBar
    let label = bar.label
    #expect(path.location == Location(path: deepPath))
    fixture.window.contentView?.layoutSubtreeIfNeeded()
    // The window is wide enough for the whole row: its width is the row's longest.
    #expect(path.segments.allSatisfy { $0.toolTip == nil })
    let fullRow = try #require(path.segments.last).frame.maxX + Margin.standard
    let narrowest = path.intrinsicContentSize.width
    let line = label.intrinsicContentSize.width
    #expect(narrowest < fullRow - 40)
    /// Resizes the window so the bar is `width` wide.
    func barWidth(_ width: CGFloat) {
        let size = fixture.window.contentRect(forFrameRect: fixture.window.frame).size
        fixture.window.setContentSize(
            NSSize(width: size.width + width - fixture.frame(of: bar).width, height: size.height))
        fixture.window.contentView?.layoutSubtreeIfNeeded()
    }
    /// The line's place in the window: its alignment rect, which the constraints place, inside
    /// the frame the text field pads.
    func lineRect() -> NSRect {
        bar.convert(label.alignmentRect(forFrame: label.frame), to: nil)
    }
    let around = StatusBarView.pathGap + Margin.standard

    // Between the path's narrowest and its whole row, beside the line.
    barWidth(around + line + (narrowest + fullRow) / 2)

    let pathFrame = fixture.frame(of: path)
    let labelFrame = lineRect()
    #expect(pathFrame.minX == fixture.frame(of: bar).minX)
    #expect(pathFrame.maxX + StatusBarView.pathGap <= labelFrame.minX + 0.5)
    #expect(abs(labelFrame.maxX - (fixture.frame(of: bar).maxX - Margin.standard)) <= 0.5)
    #expect(labelFrame.width >= line - 0.5)
    #expect(pathFrame.width > narrowest + 10)
    #expect(path.segments.contains { $0.toolTip != nil })

    // Too narrow for the path's narrowest and the whole line.
    barWidth(around + narrowest + line / 2)

    let tightPath = fixture.frame(of: path)
    let tightLabel = lineRect()
    #expect(abs(tightPath.width - narrowest) <= 0.5)
    #expect(tightPath.maxX + StatusBarView.pathGap <= tightLabel.minX + 0.5)
    #expect(tightLabel.width < line - 10)
    #expect(label.lineBreakMode == .byTruncatingTail)

    // Narrower than the path's narrowest, the gap and the margin: the line has no width, and
    // the path gives way below its narrowest, still clear of the line.
    barWidth((around + narrowest) / 2)

    let barFrame = fixture.frame(of: bar)
    #expect(abs(barFrame.width - (around + narrowest) / 2) <= 0.5)
    let squeezedPath = fixture.frame(of: path)
    let squeezedLabel = lineRect()
    #expect(squeezedLabel.width >= 0)
    #expect(squeezedLabel.width <= 0.5)
    #expect(squeezedPath.minX == barFrame.minX)
    #expect(squeezedPath.width < narrowest)
    #expect(abs(squeezedPath.maxX + StatusBarView.pathGap - squeezedLabel.minX) <= 0.5)
    #expect(abs(squeezedLabel.maxX - (barFrame.maxX - Margin.standard)) <= 0.5)
}

/// Cmd-/ hides the bar and writes the setting to the config file, and the panes take its
/// place; Cmd-/ again shows it. The menu item says which it would do.
@MainActor @Test func cmdSlashTogglesTheBarThroughTheConfig() async throws {
    let config = try await ConfigFixture("StatusBarViewTests")
    let fixture = try await Fixture(settings: config.settings)
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())
    let item = try #require(menuItem(ViewCommands.toggleStatusBar.id, in: menu))
    let bar = fixture.controller.statusBar
    let paneView = fixture.controller.paneViewController.view
    #expect(fixture.controller.validateMenuItem(item))
    #expect(item.title == "Hide Status Bar")
    #expect(fixture.frame(of: bar).minY == 0)
    #expect(fixture.frame(of: paneView).minY == StatusBarView.height)
    let slash = try keyEvent("/", modifiers: .command, keyCode: 44)

    try fixture.keyTable.keyDown(with: slash)
    fixture.window.contentView?.layoutSubtreeIfNeeded()

    #expect(!config.settings.showsStatusBar)
    #expect(fixture.frame(of: paneView).minY == 0)
    #expect(fixture.frame(of: bar).maxY <= 0)
    #expect(fixture.controller.validateMenuItem(item))
    #expect(item.title == "Show Status Bar")
    await config.settings.flushConfigBounded()
    let text = try String(contentsOf: config.file, encoding: .utf8)
    #expect(configLoad(text).values[.showsStatusBar] == .bool(false))

    try fixture.keyTable.keyDown(with: slash)
    fixture.window.contentView?.layoutSubtreeIfNeeded()

    #expect(config.settings.showsStatusBar)
    #expect(fixture.frame(of: bar).minY == 0)
    #expect(fixture.frame(of: paneView).minY == StatusBarView.height)
    await fixture.waitForText("4 items" + available)
    await config.settings.flushConfigBounded()
}

/// The space shows once its read lands. A share that doesn't answer never holds the bar: the
/// count shows at once, the read runs off the main thread, and the space joins it when the
/// read returns.
@MainActor @Test func theSpaceShowsOnceKnownAndAShareThatDoesntAnswerNeverBlocks() async throws {
    let read = HeldRead(bytes: 7_000_000_000, holds: true)
    let share = VolumeIdentity(
        device: "//me@nas/share", mountPoint: "/Volumes/share", kind: .network)
    let fixture = try await Fixture(read: read, volume: share)

    #expect(fixture.text == "4 items")
    await settle { read.calls == 1 }
    fixture.tab.focusedPane.select(Selection([ExactName("a.txt")], cursor: ExactName("a.txt")))
    #expect(fixture.text == "1 of 4 selected")
    #expect(read.calls == 1)

    read.release()

    await fixture.waitForText("1 of 4 selected, 7 GB available")
    #expect(read.ranOffMain)
}

/// The bar sits along the window's bottom edge under the panes, with the path in it, so the
/// list's last row stays above it, scrolled to the end.
@MainActor @Test func theLastRowStaysAboveTheBarWithThePathInIt() async throws {
    let names = (0..<80).map { file(String(format: "f%02d.txt", $0)) }
    let fixture = try await Fixture(folders: ["/root": names, "/": [folder("root")]])
    let table = try fixture.keyTable
    let paneController = fixture.controller.paneViewController
    let bar = fixture.frame(of: fixture.controller.statusBar)
    #expect(bar.minY == 0)
    #expect(bar.width == fixture.frame(of: paneController.view).width)

    table.scrollRowToVisible(names.count - 1)
    fixture.window.contentView?.layoutSubtreeIfNeeded()

    let lastRow = table.convert(table.rect(ofRow: names.count - 1), to: nil)
    let visible = table.convert(table.visibleRect, to: nil)
    #expect(visible.contains(lastRow))
    #expect(lastRow.minY >= bar.maxY)
    // The list runs to the bar, with no path bar row over its end.
    #expect(fixture.frame(of: paneController.listingViewController.view).minY == bar.maxY)
    #expect(fixture.controller.statusBar.pathBar.isDescendant(of: fixture.controller.statusBar))
}

/// With a filter the bar counts the rows the filter keeps, as the list shows them, and the
/// first of them, which the filter selects.
@MainActor @Test func theBarCountsTheRowsAFilterKeeps() async throws {
    let fixture = try await Fixture()
    let pane = fixture.tab.focusedPane
    await fixture.waitForText("4 items" + available)

    pane.setFilter("txt")

    await fixture.waitForText("1 of 2 selected" + available)

    pane.setFilter("")

    await fixture.waitForText("1 of 4 selected" + available)
}

/// In column view several rows selected in the focused column count as a selection there, and
/// the count follows the keys from column to column.
@MainActor @Test func inColumnViewTheBarFollowsTheSelectionAndTheFocusedColumn() async throws {
    let fixture = try await Fixture()
    try fixture.keyTable.keyDown(with: try keyEvent("3", modifiers: .command))
    let pane = fixture.tab.focusedPane
    await settle { pane.commandPane !== pane && pane.commandPane.state.isLoaded }
    let trail = try #require(pane.columnTrail)
    let rootColumn = pane.commandPane
    await fixture.waitForText("4 items" + available)

    rootColumn.select(
        Selection([ExactName("a.txt"), ExactName("b.txt")], cursor: ExactName("b.txt")))

    #expect(fixture.text == "2 of 4 selected" + available)

    rootColumn.select(Selection([ExactName("docs")], cursor: ExactName("docs")))
    await settle { trail.selectedFolderColumn?.state.isLoaded == true }
    try fixture.keyTable.run(ColumnCommands.intoFolder.id)
    await settle { trail.focused.pane.location == Location(path: "/root/docs") }

    await fixture.waitForText("1 of 1 selected" + available)

    try fixture.keyTable.run(ColumnCommands.toParent.id)

    #expect(trail.focused.pane === rootColumn)
    await fixture.waitForText("1 item" + available)
}

/// A folder that can't be listed has no count, and no old count stays in its place.
@MainActor @Test func aFolderThatFailsToListShowsNoCount() async throws {
    var folders = Fixture.folders
    folders["/root"]?.append(folder("locked"))
    let fixture = try await Fixture(folders: folders)
    let pane = fixture.tab.focusedPane
    await fixture.waitForText("5 items" + available)

    pane.navigate(to: Location(path: "/root/locked"))

    await settle {
        if case .failed = pane.state { true } else { false }
    }
    #expect(fixture.text == "")
}

/// A click on a folder's row in column view counts that folder once its column lists, though
/// the click's selection isn't settled when the column opens and the bar asks which pane to
/// count (0131).
@MainActor @Test func aClickOnAFolderInColumnViewCountsItBeforeItsSelectionSettles() async throws {
    let fixture = try await Fixture()
    try fixture.keyTable.keyDown(with: try keyEvent("3", modifiers: .command))
    let pane = fixture.tab.focusedPane
    await settle { pane.commandPane !== pane && pane.commandPane.state.isLoaded }
    let rootColumn = pane.commandPane
    let listing = try #require(rootColumn.state.listing)
    let table = try fixture.keyTable
    await fixture.waitForText("4 items" + available)

    table.selectRowIndexes(
        [try #require(listing.row(named: "docs"))], byExtendingSelection: false)

    #expect(!rootColumn.selection.isSettled)
    #expect(fixture.window.title == "docs")
    await fixture.waitForText("1 item" + available)

    table.selectRowIndexes(
        [try #require(listing.row(named: "empty"))], byExtendingSelection: false)

    #expect(!rootColumn.selection.isSettled)
    #expect(fixture.window.title == "empty")
    await fixture.waitForText("0 items" + available)
}
