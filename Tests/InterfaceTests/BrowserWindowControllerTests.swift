import AppKit
import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

/// A browser window at `path`, `/root` unless given, that is never shown, with its first pane
/// loaded and its table first responder.
@MainActor
private struct Fixture {
    let controller: BrowserWindowController
    let window: NSWindow

    /// `lister`, when given, lists in place of a `StubLister` of `folders`, on `clock`. Files open
    /// through `systemActions`.
    init(
        settings: Settings = untouchedSettings(),
        folders: [String: [DirectoryEntry]] = Self.folders, at path: String = "/root",
        lister: (any Lister)? = nil, clock: ManualClock = ManualClock(),
        systemActions: any SystemActions = StubSystemActions()
    ) async throws {
        controller = BrowserWindowController(
            location: Location(path: path),
            service: lister.map {
                ListingService(lister: $0, clock: clock, rootVolumeName: { "Test Disk" })
            } ?? ListingService(lister: StubLister(folders)) { "Test Disk" },
            systemActions: systemActions, settings: settings,
            favorites: Favorites(settings: settings), volumes: StubSidebarVolumes().list())
        window = try #require(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let workspace = controller.workspace
        await settle { workspace.selectedTab.focusedPane.state.isLoaded }
    }

    static let folders = [
        "/root": [folder("docs"), file("a.txt")],
        "/root/docs": [file("inside.txt")],
        "/": [folder("root")],
    ]

    var workspace: Workspace { controller.workspace }
    var tab: Tab { workspace.selectedTab }

    /// The table with the window's keys.
    var keyTable: ListingTableView {
        get throws { try #require(window.firstResponder as? ListingTableView) }
    }

    /// Sends `event` to the table with the window's keys, as a key press would.
    func press(_ event: NSEvent) throws {
        try keyTable.keyDown(with: event)
    }

    func paneController(_ id: PaneID) throws -> PaneViewController {
        try #require(controller.paneViewController(for: id))
    }

    var layoutView: PaneLayoutView {
        get throws { try #require(controller.layoutView(for: tab.id)) }
    }

    /// Splits the focused pane right with its key and returns the new pane's ID.
    func splitRight() throws -> PaneID {
        let before = Set(tab.layout.panes)
        try press(try keyEvent("T", modifiers: [.command, .shift]))
        return try #require(Set(tab.layout.panes).subtracting(before).first)
    }
}

@MainActor
private func arrow(_ code: Int, _ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
    try keyEvent(functionKey(code), modifiers: arrowFlags.union(modifiers))
}

/// Cmd-Shift-] or Cmd-Shift-[ as a US keyboard types them.
@MainActor
private func shiftedBracket(_ typed: String, keyCode: UInt16) throws -> NSEvent {
    try keyEvent(typed, modifiers: [.command, .shift], keyCode: keyCode)
}

@MainActor @Test func theWindowTurnsOffSystemTabbing() async throws {
    let fixture = try await Fixture()

    #expect(!NSWindow.allowsAutomaticWindowTabbing)
    #expect(fixture.window.tabbingMode == .disallowed)
}

@MainActor @Test func aNewWindowIsMadeAtTheNewWindowSizeCenteredAndNeverResized() throws {
    let settings = untouchedSettings()
    let resized = EventLog<ObjectIdentifier>()
    let observer = NotificationCenter.default.addObserver(
        forName: NSWindow.didResizeNotification, object: nil, queue: nil
    ) { note in
        if let window = note.object as? NSWindow { resized.append(ObjectIdentifier(window)) }
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    let controller = BrowserWindowController(
        location: Location(path: "/root"),
        service: ListingService(lister: StubLister(Fixture.folders)) { "Test Disk" },
        systemActions: StubSystemActions(), settings: settings,
        favorites: Favorites(settings: settings), volumes: StubSidebarVolumes().list())

    let window = try #require(controller.window)
    #expect(window.contentRect(forFrameRect: window.frame).size == settings.newWindowSize)
    let centered = NSWindow(
        contentRect: window.contentRect(forFrameRect: window.frame), styleMask: window.styleMask,
        backing: .buffered, defer: true)
    centered.isReleasedWhenClosed = false
    centered.center()
    #expect(window.frame == centered.frame)
    // Each resize lays the toolbar, the sidebar and the panes out again.
    #expect(!resized.all.contains(ObjectIdentifier(window)))
}

@MainActor @Test func splittingShowsTwoPaneViewsAtTheLayoutsFrames() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab.layout.focused

    let second = try fixture.splitRight()

    let view = try fixture.layoutView
    let frames = fixture.tab.layout.frames(in: Rect(view.bounds))
    #expect(frames.count == 2)
    #expect(view.subviews.count == 2)
    for id in [first, second] {
        let paneView = try fixture.paneController(id).view
        #expect(paneView.superview === view)
        #expect(paneView.frame == CGRect(try #require(frames[id])))
    }
    #expect(try fixture.keyTable === fixture.paneController(second).keyView)
}

@MainActor @Test func clickingAPanesTableFocusesItAndAFocusKeyMovesTheKeys() async throws {
    let fixture = try await Fixture()
    let left = fixture.tab.layout.focused
    let right = try fixture.splitRight()
    let leftPane = try #require(fixture.tab.panes[left])
    let rightPane = try #require(fixture.tab.panes[right])
    #expect(rightPane.isFocused && !leftPane.isFocused)

    // A click in a table makes it first responder.
    #expect(fixture.window.makeFirstResponder(try fixture.paneController(left).keyView))

    #expect(fixture.tab.layout.focused == left)
    #expect(leftPane.isFocused && !rightPane.isFocused)
    // Menu validation builds a context on the clicked pane, which must now be the focused one.
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())
    let otherPane = try #require(menuItem(DualPaneCommands.focusOtherPane.id, in: menu))
    #expect(try fixture.keyTable.validateMenuItem(otherPane))

    try fixture.press(try arrow(NSRightArrowFunctionKey, [.command, .option, .shift]))

    #expect(fixture.tab.layout.focused == right)
    #expect(try fixture.keyTable === fixture.paneController(right).keyView)
    #expect(rightPane.isFocused && !leftPane.isFocused)
}

@MainActor @Test func zoomShowsOnePaneAndRestoresTheOthersAfter() async throws {
    let fixture = try await Fixture()
    let left = fixture.tab.layout.focused
    let right = try fixture.splitRight()
    let view = try fixture.layoutView
    let leftView = try fixture.paneController(left).view
    let rightView = try fixture.paneController(right).view

    try fixture.press(try keyEvent("z", modifiers: [.command, .option, .shift]))

    #expect(fixture.tab.layout.isZoomed)
    #expect(leftView.isHidden)
    #expect(!rightView.isHidden && rightView.frame == view.bounds)

    try fixture.press(try keyEvent("z", modifiers: [.command, .option, .shift]))

    let frames = fixture.tab.layout.frames(in: Rect(view.bounds))
    let leftFrame = try #require(frames[left])
    let rightFrame = try #require(frames[right])
    #expect(!leftView.isHidden && leftView.frame == CGRect(leftFrame))
    #expect(!rightView.isHidden && rightView.frame == CGRect(rightFrame))
}

@MainActor @Test func cmdTAddsASelectedTabAtTheFocusedFolderAndViewMode() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab
    first.focusedPane.navigate(to: Location(path: "/root/docs"))
    try fixture.press(try keyEvent("3", modifiers: .command))
    #expect(first.focusedPane.viewMode == .column)
    let firstLayoutView = try fixture.layoutView
    let firstController = try fixture.paneController(first.layout.focused)

    try fixture.press(try keyEvent("t", modifiers: .command))

    #expect(fixture.workspace.tabs.count == 2)
    let added = fixture.tab
    #expect(added !== first)
    #expect(added.focusedPane.location == Location(path: "/root/docs"))
    #expect(added.focusedPane.viewMode == .column)
    let addedController = try fixture.paneController(added.layout.focused)
    #expect(addedController.view.window === fixture.window)
    #expect(try fixture.keyTable.isDescendant(of: addedController.view))
    // The hidden tab keeps its views, out of the window.
    #expect(firstLayoutView.superview == nil)
    #expect(try fixture.paneController(first.layout.focused) === firstController)
    #expect(firstController.view.superview === firstLayoutView)
}

/// A Cmd-click in the status bar's path opens a tab from the focused pane, in its view mode.
@MainActor @Test func cmdClickInThePathOpensANewTabFromTheFocusedPane() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab
    try fixture.press(try keyEvent("3", modifiers: .command))
    let path = fixture.controller.statusBar.pathBar
    await settle { path.location == Location(path: "/root") }
    path.currentModifierFlags = { .command }

    // The bar shows the volume, then `root`.
    path.segments[0].performClick(nil)

    #expect(fixture.workspace.tabs.count == 2)
    let added = fixture.tab
    #expect(added !== first)
    #expect(added.focusedPane.location == Location(path: "/"))
    #expect(added.focusedPane.viewMode == .column)
    #expect(
        try fixture.keyTable.isDescendant(of: fixture.paneController(added.layout.focused).view))
}

/// In column view the status bar's path names the focused column's folder and follows the keys
/// from column to column (docs/decisions/0052-pane-status.md); a click on a folder whose column
/// shows closes the columns right of it and gives the pane the keys.
@MainActor @Test func inColumnViewThePathFollowsTheFocusedColumnAndAClickGoesBackToOne()
    async throws
{
    let fixture = try await Fixture()
    let first = fixture.tab
    let controller = try fixture.paneController(first.layout.focused)
    let pane = first.focusedPane
    try fixture.press(try keyEvent("3", modifiers: .command))
    #expect(pane.viewMode == .column)
    pane.navigate(to: Location(path: "/root/docs"))
    let trail = try #require(pane.columnTrail)
    let path = fixture.controller.statusBar.pathBar
    await settle {
        path.location == Location(path: "/root/docs")
            && trail.columns.allSatisfy { $0.pane.state.isLoaded }
    }

    try fixture.keyTable.run(ColumnCommands.toParent.id)

    #expect(trail.focused.pane.location == Location(path: "/root"))
    #expect(path.location == Location(path: "/root"))

    try fixture.keyTable.run(ColumnCommands.intoFolder.id)

    #expect(path.location == Location(path: "/root/docs"))

    // The volume, then `root`, then `docs`.
    path.segments[1].performClick(nil)

    await settle { trail.columns.last?.pane.location == Location(path: "/root") }
    #expect(path.location == Location(path: "/root"))
    #expect(try fixture.keyTable.isDescendant(of: controller.view))
}

@MainActor @Test func aTablesOpenInNewTabRunsTheCommandOnItsPane() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab

    try fixture.keyTable.openInNewTab(Location(path: "/root/docs"))

    #expect(fixture.workspace.tabs.count == 2)
    #expect(fixture.tab !== first)
    #expect(fixture.tab.focusedPane.location == Location(path: "/root/docs"))
    #expect(
        try fixture.keyTable.isDescendant(
            of: fixture.paneController(fixture.tab.layout.focused).view))
}

@MainActor @Test func aColumnsTableOpensAFolderInANewColumnViewTab() async throws {
    let fixture = try await Fixture()
    try fixture.press(try keyEvent("3", modifiers: .command))
    let pane = fixture.tab.focusedPane
    await settle { pane.commandPane !== pane && pane.commandPane.state.isLoaded }
    let column = try fixture.keyTable
    let list = try fixture.paneController(fixture.tab.layout.focused).listingViewController
    #expect(column !== list.tableView)

    column.openInNewTab(Location(path: "/root/docs"))

    #expect(fixture.workspace.tabs.count == 2)
    #expect(fixture.tab.focusedPane.location == Location(path: "/root/docs"))
    #expect(fixture.tab.focusedPane.viewMode == .column)
}

// MARK: Open on several items

/// `/root` with three zips, two text files and two folders, and the folders' contents.
private let openFolders = [
    "/root": [
        file("a.zip"), file("b.txt"), file("c.zip"), folder("docs"), file("d.txt"),
        file("e.zip"), folder("more"),
    ],
    "/root/docs": [file("inside.txt")],
    "/root/more": [file("other.txt")],
    "/": [folder("root")],
]

/// Selects `names` in the pane the window's commands act on and presses Cmd-O.
@MainActor
private func open(_ names: [String], in fixture: Fixture) throws {
    let pane = fixture.tab.focusedPane.commandPane
    pane.select(Selection(Set(names.map(ExactName.init)), cursor: ExactName(names[0])))
    try #require(pane.selectedEntries.count == names.count)
    try fixture.press(try keyEvent("o", modifiers: .command))
}

private func rootURL(_ name: String) -> URL {
    URL(fileURLWithPath: "/root/" + name, isDirectory: false)
}

/// Cmd-O on three zips and two text files sends two opens, one per app, each with its files in
/// row order, as Finder sends Archive Utility one event for all the zips.
@MainActor @Test func openOnSeveralFilesSendsOneOpenPerAppInRowOrder() async throws {
    let opens = RecordedOpens()
    let fixture = try await Fixture(folders: openFolders, systemActions: opens.actions())

    try open(["e.zip", "d.txt", "c.zip", "b.txt", "a.zip"], in: fixture)

    await settle { opens.openedInApps.count == 2 }
    #expect(
        opens.openedInApps == [
            OpenedWithApp(
                urls: ["a.zip", "c.zip", "e.zip"].map(rootURL),
                application: RecordedOpens.archiveUtility),
            OpenedWithApp(
                urls: ["b.txt", "d.txt"].map(rootURL), application: RecordedOpens.textEdit),
        ])
    #expect(fixture.workspace.tabs.count == 1)
}

/// Cmd-O on two folders and a file adds a tab for each folder, in row order, right after the
/// window's tab, the last one selected, and opens the file. The pane stays where it was.
@MainActor @Test func openOnTwoFoldersAndAFileAddsTwoTabsAndOpensTheFile() async throws {
    let opens = RecordedOpens()
    let fixture = try await Fixture(folders: openFolders, systemActions: opens.actions())
    let first = fixture.tab

    try open(["more", "b.txt", "docs"], in: fixture)

    #expect(fixture.workspace.tabs.count == 3)
    #expect(fixture.workspace.tabs.first === first)
    #expect(
        fixture.workspace.tabs.map(\.focusedPane.location.path) == [
            "/root", "/root/docs", "/root/more",
        ])
    #expect(fixture.tab === fixture.workspace.tabs.last)
    #expect(first.focusedPane.location == Location(path: "/root"))
    #expect(await opens.openedAlone.wait { $0 == [rootURL("b.txt")] })
    #expect(opens.openedInApps.isEmpty)
    #expect(
        try fixture.keyTable.isDescendant(
            of: fixture.paneController(fixture.tab.layout.focused).view))
}

/// In column view the folders of a selection of several open in column view tabs too, and the
/// trail keeps its columns.
@MainActor @Test func openOnTwoFoldersInAColumnAddsTwoColumnViewTabs() async throws {
    let opens = RecordedOpens()
    let fixture = try await Fixture(folders: openFolders, systemActions: opens.actions())
    try fixture.press(try keyEvent("3", modifiers: .command))
    let pane = fixture.tab.focusedPane
    await settle { pane.commandPane !== pane && pane.commandPane.state.isLoaded }
    let trail = try #require(pane.columnTrail)
    let columns = trail.columns.map(\.pane.location.path)
    let first = fixture.tab

    try open(["docs", "more"], in: fixture)

    #expect(fixture.workspace.tabs.count == 3)
    #expect(
        fixture.workspace.tabs.dropFirst().map(\.focusedPane.location.path) == [
            "/root/docs", "/root/more",
        ])
    #expect(fixture.workspace.tabs.dropFirst().allSatisfy { $0.focusedPane.viewMode == .column })
    #expect(trail.columns.map(\.pane.location.path) == columns)
    #expect(first.focusedPane.location == Location(path: "/root"))
    #expect(opens.lookups.all.isEmpty)
}

@MainActor @Test func tabKeysSwitchTabsAndEachTabKeepsItsLayout() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab
    let left = first.layout.focused
    let right = try fixture.splitRight()
    try fixture.press(try arrow(NSLeftArrowFunctionKey, [.control, .command]))
    try fixture.press(try arrow(NSLeftArrowFunctionKey, [.command, .option, .shift]))
    try fixture.press(try keyEvent("z", modifiers: [.command, .option, .shift]))
    let kept = first.layout
    #expect(kept.isZoomed && kept.focused == left)
    try fixture.press(try keyEvent("t", modifiers: .command))
    let second = fixture.tab
    try #require(second !== first)

    try fixture.press(try keyEvent("\t", modifiers: .control))
    #expect(fixture.tab === first)
    try fixture.press(try keyEvent("\t", modifiers: .control))
    #expect(fixture.tab === second)
    try fixture.press(try keyEvent("\u{19}", modifiers: [.control, .shift]))
    #expect(fixture.tab === first)
    try fixture.press(try shiftedBracket("}", keyCode: 30))
    #expect(fixture.tab === second)
    try fixture.press(try shiftedBracket("{", keyCode: 33))
    #expect(fixture.tab === first)

    #expect(first.layout == kept)
    let view = try fixture.layoutView
    #expect(view.superview != nil)
    #expect(try fixture.paneController(right).view.isHidden)
    #expect(try fixture.paneController(left).view.frame == view.bounds)
    #expect(try fixture.keyTable === fixture.paneController(left).keyView)
    #expect(first.panes[left]?.isFocused == true)
    #expect(second.focusedPane.isFocused == false)
}

@MainActor @Test func cmdWClosesPanesThenTheTabThenTheWindow() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab
    let kept = first.layout.focused
    let closing = try fixture.splitRight()
    let closingView = try fixture.paneController(closing).view

    try fixture.press(try keyEvent("w", modifiers: .command))

    #expect(first.layout.panes == [kept])
    #expect(closingView.superview == nil)
    #expect(fixture.controller.paneViewController(for: closing) == nil)
    #expect(try fixture.keyTable === fixture.paneController(kept).keyView)

    try fixture.press(try keyEvent("t", modifiers: .command))
    try fixture.press(try keyEvent("w", modifiers: .command))
    #expect(fixture.workspace.tabs.map(\.id) == [first.id])
    #expect(fixture.tab === first)
    #expect(try fixture.keyTable === fixture.paneController(kept).keyView)

    let closed = Flag()
    let observer = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: fixture.window, queue: nil
    ) { _ in MainActor.assumeIsolated { closed.isSet = true } }
    defer { NotificationCenter.default.removeObserver(observer) }
    try fixture.press(try keyEvent("w", modifiers: .command))

    #expect(closed.isSet)
}

@MainActor @Test func theTitleIsTheFocusedPanesFolderName() async throws {
    let fixture = try await Fixture()
    #expect(fixture.window.title == "root")
    let right = try fixture.splitRight()
    let rightPane = try #require(fixture.tab.panes[right])

    rightPane.navigate(to: Location(path: "/root/docs"))
    await settle { rightPane.state.isLoaded }
    #expect(fixture.window.title == "docs")

    try fixture.press(try arrow(NSLeftArrowFunctionKey, [.command, .option, .shift]))
    #expect(fixture.window.title == "root")

    try fixture.press(try keyEvent("t", modifiers: .command))
    #expect(fixture.controller.tabStrip.tabStripView.titles == ["root", "root"])
    fixture.tab.focusedPane.navigate(to: Location(path: "/root/docs"))
    await settle { fixture.tab.focusedPane.state.isLoaded }
    #expect(fixture.controller.tabStrip.tabStripView.titles == ["root", "docs"])
    #expect(fixture.window.title == "docs")
}

/// Each pane shows its own folder in a title row at its top, the focused pane's emphasized; the
/// list starts below the row, a click on the row focuses its pane, and a window with a saved
/// workspace is titled with the workspace's name (0149-pane-titles.md).
@MainActor @Test func eachPaneShowsItsTitleInARowAtItsTop() async throws {
    let fixture = try await Fixture()
    let left = fixture.tab.layout.focused
    let right = try fixture.splitRight()
    let leftTitle = try fixture.paneController(left).titleView
    let rightTitle = try fixture.paneController(right).titleView
    #expect(leftTitle.title == "root" && rightTitle.title == "root")
    #expect(rightTitle.isFocusedPane && !leftTitle.isFocusedPane)
    #expect(rightTitle.label.font != leftTitle.label.font)

    // A folder selected in the right pane's column titles that pane at once, before its column
    // opens.
    try fixture.press(try keyEvent("3", modifiers: .command))
    let trail = try #require(fixture.tab.panes[right]?.columnTrail)
    await settle { trail.focused.pane.state.isLoaded }
    trail.focused.pane.select(Selection([ExactName("docs")], cursor: ExactName("docs")))
    #expect(rightTitle.title == "docs")
    #expect(leftTitle.title == "root")
    #expect(fixture.window.title == "docs")

    try fixture.press(try arrow(NSLeftArrowFunctionKey, [.command, .option, .shift]))
    #expect(leftTitle.isFocusedPane && !rightTitle.isFocusedPane)

    // The left pane's list: the row sits under the toolbar, and the header and the first row
    // below the row.
    fixture.window.contentView?.layoutSubtreeIfNeeded()
    let row = leftTitle.convert(leftTitle.bounds, to: nil)
    #expect(row.height == PaneTitleView.height)
    #expect(row.maxY <= fixture.window.contentLayoutRect.maxY + 0.5)
    let table = try fixture.paneController(left).listingViewController.tableView
    let header = try #require(table.headerView)
    let headerFrame = header.convert(header.bounds, to: nil)
    #expect(headerFrame.maxY <= row.minY + 0.5)
    #expect(table.convert(table.rect(ofRow: 0), to: nil).maxY <= headerFrame.minY + 0.5)

    // A click on the right pane's title gives it the focus.
    rightTitle.label.mouseDown(
        with: try mouseEvent(.leftMouseDown, at: NSPoint(x: row.midX, y: row.midY), in: nil))
    #expect(fixture.tab.layout.focused == right)
    #expect(rightTitle.isFocusedPane && !leftTitle.isFocusedPane)

    try fixture.controller.saveWorkspace(as: "Photos")
    #expect(fixture.window.title == "Photos")
    fixture.tab.panes[left]?.navigate(to: Location(path: "/root/docs"))
    #expect(leftTitle.title == "docs")
    #expect(fixture.window.title == "Photos")
}

/// A volume that unmounts sends every pane on it to `/`, in a background tab too and in column
/// view, and leaves a split's other pane where it is (0140-unmount-goes-to-the-root.md).
@MainActor @Test func panesOnAnUnmountedVolumeGoToTheRootAndTheWindowFollows() async throws {
    let mountPoint = "/window-volume-\(UUID().uuidString)"
    let music = Location(path: mountPoint + "/music")
    var folders = Fixture.folders
    folders[mountPoint] = [folder("music")]
    folders[music.folderPath] = [file("a")]
    let fixture = try await Fixture(folders: folders, at: mountPoint)
    let background = fixture.tab
    let onVolume = background.focusedPane
    let right = try fixture.splitRight()
    let elsewhere = try #require(background.panes[right])
    elsewhere.navigate(to: Location(path: "/root"))
    try fixture.press(try keyEvent("t", modifiers: .command))
    let selected = fixture.tab
    try #require(selected !== background)
    selected.focusedPane.navigate(to: music)
    selected.focusedPane.setViewMode(.column)
    await settle { fixture.window.title == "music" }
    await settle { elsewhere.state.isLoaded }

    VolumeEvents.didUnmount(at: mountPoint)

    let root = Location(path: "/")
    #expect(onVolume.location == root)
    #expect(elsewhere.location == Location(path: "/root"))
    #expect(selected.focusedPane.location == root)
    #expect(selected.focusedPane.columnTrail?.columns.map(\.pane.location) == [root])
    #expect(fixture.window.title == root.name)
    #expect(fixture.controller.tabStrip.tabStripView.titles == ["root", root.name])
    await settle { fixture.controller.statusBar.text.hasPrefix("1 item") }
    let saved = fixture.workspace.state(frame: Rect(x: 0, y: 0, width: 800, height: 600))
    #expect(
        saved.tabs.map { Set($0.panes.values.map(\.location)) } == [
            [root, Location(path: "/root")], [root],
        ])
}

/// A window and a tab at a server are titled by the server's name (0114-server-location.md).
@MainActor @Test func aWindowAndATabAtAServerAreTitledByItsName() async throws {
    let settings = untouchedSettings()
    let service = ListingService(
        lister: StubLister(Fixture.folders),
        mounts: StubMounts([mountedShare("main"), mountedShare("music")]).table())
    let serverPane = Pane(
        location: .server(testServer), service: service, systemActions: StubSystemActions(),
        settings: settings, isFocused: true)
    let folderPane = Pane(
        location: Location(path: "/root"), service: service, systemActions: StubSystemActions(),
        settings: settings)
    let workspace = Workspace(
        id: UUID(), name: nil, tabs: [Tab(pane: serverPane), Tab(pane: folderPane)],
        selectedTab: 0, showsSidebar: false, history: WorkspaceHistory())
    let controller = BrowserWindowController(
        workspace: workspace, workspaces: WorkspaceList(), favorites: Favorites(settings: settings),
        volumes: StubSidebarVolumes().list(), settings: settings,
        takePaneController: { _, pane in
            PaneViewController(
                pane: pane, iconCache: TypeIconCache { _ in NSImage() }, formatter: .init(),
                tableView: ListingTableView(), monitorsFolders: false)
        })
    let window = try #require(controller.window)
    window.contentView?.layoutSubtreeIfNeeded()
    await settle { folderPane.state.isLoaded }

    #expect(window.title == "HAL9000")
    #expect(controller.tabStrip.tabStripView.titles == ["HAL9000", "root"])
}

@MainActor @Test func tabInTheTableOrTheFilterFocusesTheOtherPane() async throws {
    let fixture = try await Fixture()
    let left = fixture.tab.layout.focused
    let right = try fixture.splitRight()

    try fixture.press(try keyEvent("\t"))

    #expect(fixture.tab.layout.focused == left)
    #expect(try fixture.keyTable === fixture.paneController(left).keyView)

    try fixture.press(try keyEvent("f", modifiers: .command))
    let editor = try #require(fixture.window.firstResponder as? NSTextView)
    let field = try fixture.paneController(left).filterBar.field
    #expect(editor.delegate === field)
    editor.doCommand(by: #selector(NSResponder.insertTab(_:)))

    #expect(fixture.tab.layout.focused == right)
    #expect(try fixture.keyTable === fixture.paneController(right).keyView)
}

@MainActor @Test func aColumnModeTabBuildsItsContextOnTheFocusedColumn() async throws {
    let fixture = try await Fixture()
    try fixture.press(try keyEvent("3", modifiers: .command))
    let pane = fixture.tab.focusedPane
    await settle { pane.commandPane !== pane && pane.commandPane.state.isLoaded }
    let column = try fixture.keyTable
    let list = try fixture.paneController(fixture.tab.layout.focused).listingViewController
    #expect(column !== list.tableView)
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())
    // Off with one pane; checking builds the context on the focused column's pane.
    let otherPane = try #require(menuItem(DualPaneCommands.focusOtherPane.id, in: menu))
    #expect(!column.validateMenuItem(otherPane))

    column.keyDown(with: try keyEvent("T", modifiers: [.command, .shift]))

    #expect(fixture.tab.layout.panes.count == 2)
}

@MainActor @Test func theFocusedPaneIsMarkedOnlyWhileAnotherPaneShows() async throws {
    let fixture = try await Fixture()
    let left = fixture.tab.layout.focused
    #expect(try !fixture.paneController(left).showsFocus)

    let right = try fixture.splitRight()
    #expect(try fixture.paneController(right).showsFocus)
    #expect(try !fixture.paneController(left).showsFocus)

    try fixture.press(try keyEvent("z", modifiers: [.command, .option, .shift]))
    #expect(try !fixture.paneController(right).showsFocus)
}

@MainActor
private final class Flag {
    var isSet = false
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

/// The responder AppKit would send `item`'s action to: the first one up the chain from the
/// window's first responder that implements it.
@MainActor
private func receiver(of item: NSMenuItem, in window: NSWindow) throws -> NSResponder? {
    let action = try #require(item.action)
    var responder = window.firstResponder
    while let current = responder {
        if current.responds(to: action) { return current }
        responder = current.nextResponder
    }
    return nil
}

@MainActor @Test func cmdWFromTheFilterFieldClosesThePane() async throws {
    let fixture = try await Fixture()
    let kept = fixture.tab.layout.focused
    let closing = try fixture.splitRight()
    try fixture.press(try keyEvent("f", modifiers: .command))
    #expect(fixture.window.firstResponder is NSTextView)
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())
    let closePane = try #require(menuItem(TilingCommands.closePane.id, in: menu))
    let back = try #require(menuItem(NavigationCommands.back.id, in: menu))
    let action = try #require(closePane.action)

    let taker = try #require(try receiver(of: closePane, in: fixture.window))
    let validation = try #require(taker as? NSMenuItemValidation)
    #expect(validation.validateMenuItem(closePane))
    // Only the window and tab commands reach the pane from outside its table.
    #expect(!validation.validateMenuItem(back))
    #expect(NSApplication.shared.sendAction(action, to: taker, from: closePane))

    #expect(fixture.tab.layout.panes == [kept])
    #expect(fixture.controller.paneViewController(for: closing) == nil)
}

@MainActor @Test func cmdShiftWClosesTheTabThenTheWindow() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab
    try fixture.press(try keyEvent("t", modifiers: .command))
    let second = fixture.tab
    let secondView = try fixture.layoutView

    try fixture.press(try keyEvent("w", characters: "W", modifiers: [.command, .shift]))

    #expect(fixture.workspace.tabs.map(\.id) == [first.id])
    #expect(secondView.superview == nil)
    #expect(fixture.controller.layoutView(for: second.id) == nil)
    #expect(try fixture.keyTable.isDescendant(of: fixture.layoutView))

    let closed = Flag()
    let observer = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: fixture.window, queue: nil
    ) { _ in MainActor.assumeIsolated { closed.isSet = true } }
    defer { NotificationCenter.default.removeObserver(observer) }
    try fixture.press(try keyEvent("w", characters: "W", modifiers: [.command, .shift]))

    #expect(closed.isSet)
}

@MainActor @Test func clickingATabInTheStripShowsIt() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab
    try fixture.press(try keyEvent("t", modifiers: .command))
    let second = fixture.tab

    fixture.controller.tabStrip.tabStripView.click(0)

    #expect(fixture.tab === first)
    let firstView = try #require(fixture.controller.layoutView(for: first.id))
    #expect(firstView.superview != nil)
    #expect(fixture.controller.layoutView(for: second.id)?.superview == nil)
    #expect(try fixture.keyTable.isDescendant(of: firstView))
    #expect(first.focusedPane.isFocused && !second.focusedPane.isFocused)
}

/// The x on a tab in the strip closes that tab, drops its views and shows the one left.
@MainActor @Test func theCloseButtonOnATabInTheStripClosesIt() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab
    try fixture.press(try keyEvent("t", modifiers: .command))
    let second = fixture.tab
    let strip = fixture.controller.tabStrip

    strip.tabStripView.tabs[1].closeButton.performClick(nil)

    #expect(fixture.workspace.tabs.map(\.id) == [first.id])
    #expect(fixture.controller.layoutView(for: second.id) == nil)
    let firstView = try #require(fixture.controller.layoutView(for: first.id))
    #expect(firstView.superview != nil)
    #expect(try fixture.keyTable.isDescendant(of: firstView))
    #expect(strip.view.isHidden)
    #expect(!fixture.controller.isClosed)
}

@MainActor @Test func movingADividerSetsTheRatioOnTheTab() async throws {
    let fixture = try await Fixture()
    _ = try fixture.splitRight()
    let view = try fixture.layoutView
    let splitter = try #require(
        (view.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
            .first { $0.accessibilityRole() == .splitter })
    let before = fixture.tab.layout

    #expect(splitter.accessibilityPerformIncrement())

    #expect(fixture.tab.layout != before)
    #expect(fixture.tab.layout == view.layout)
}

@MainActor @Test func nextAndPreviousTabWrapAcrossThreeTabs() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab
    try fixture.press(try keyEvent("t", modifiers: .command))
    let second = fixture.tab
    try fixture.press(try keyEvent("t", modifiers: .command))
    let third = fixture.tab
    #expect(fixture.workspace.tabs.map(\.id) == [first.id, second.id, third.id])
    let next = try keyEvent("\t", modifiers: .control)
    let previous = try keyEvent("\u{19}", modifiers: [.control, .shift])

    try fixture.press(next)
    #expect(fixture.tab === first)
    try fixture.press(next)
    #expect(fixture.tab === second)
    try fixture.press(previous)
    #expect(fixture.tab === first)
    try fixture.press(previous)
    #expect(fixture.tab === third)
    try fixture.press(previous)
    #expect(fixture.tab === second)
}

@MainActor @Test func unzoomPaneIsOffUntilTheTabIsZoomed() async throws {
    let fixture = try await Fixture()
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())
    let item = try #require(menuItem(TilingCommands.unzoom.id, in: menu))
    #expect(item.title == "Unzoom Pane")
    #expect(try !fixture.keyTable.validateMenuItem(item))

    try fixture.press(try keyEvent("z", modifiers: [.command, .option, .shift]))
    #expect(fixture.tab.layout.isZoomed)
    #expect(try fixture.keyTable.validateMenuItem(item))

    try fixture.press(try keyEvent("a", modifiers: [.command, .option, .shift]))
    #expect(!fixture.tab.layout.isZoomed)
    #expect(try !fixture.keyTable.validateMenuItem(item))
}

@MainActor @Test func nextAndPreviousTabAreOffWithOneTab() async throws {
    let fixture = try await Fixture()
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())
    let next = try #require(menuItem(WindowCommands.nextTab.id, in: menu))
    let previous = try #require(menuItem(WindowCommands.previousTab.id, in: menu))
    #expect(try !fixture.keyTable.validateMenuItem(next))
    #expect(try !fixture.keyTable.validateMenuItem(previous))

    try fixture.press(try keyEvent("t", modifiers: .command))

    #expect(try fixture.keyTable.validateMenuItem(next))
    #expect(try fixture.keyTable.validateMenuItem(previous))
}

@MainActor @Test func onlyTheKeyWindowsFocusedPaneHasTheFocus() async throws {
    let one = try await Fixture()
    let two = try await Fixture()
    let onePane = one.tab.focusedPane
    let twoPane = two.tab.focusedPane

    one.controller.windowDidResignKey(
        Notification(name: NSWindow.didResignKeyNotification, object: one.window))
    two.controller.windowDidBecomeKey(
        Notification(name: NSWindow.didBecomeKeyNotification, object: two.window))
    #expect(!onePane.isFocused && twoPane.isFocused)

    two.controller.windowDidResignKey(
        Notification(name: NSWindow.didResignKeyNotification, object: two.window))
    one.controller.windowDidBecomeKey(
        Notification(name: NSWindow.didBecomeKeyNotification, object: one.window))
    #expect(onePane.isFocused && !twoPane.isFocused)

    // A focus change in a window that isn't key focuses nothing there.
    _ = try two.splitRight()
    #expect(!two.tab.focusedPane.isFocused)
}

@MainActor @Test func movingAPaneUpThenDownSwapsBackAndTheKeysStayOnIt() async throws {
    let fixture = try await Fixture()
    let top = fixture.tab.layout.focused
    try fixture.press(try keyEvent("T", characters: "ˇ", modifiers: [.option, .shift]))
    let bottom = try #require(fixture.tab.layout.panes.first { $0 != top })
    let original = fixture.tab.layout.root
    #expect(fixture.tab.layout.focused == bottom)

    try fixture.press(try arrow(NSUpArrowFunctionKey, [.control, .option, .shift]))

    #expect(fixture.tab.layout.root != original)
    #expect(fixture.tab.layout.focused == bottom)
    #expect(try fixture.keyTable === fixture.paneController(bottom).keyView)

    try fixture.press(try arrow(NSDownArrowFunctionKey, [.control, .option, .shift]))

    #expect(fixture.tab.layout.root == original)
    #expect(fixture.tab.layout.focused == bottom)
    #expect(try fixture.keyTable === fixture.paneController(bottom).keyView)
}

@MainActor @Test func movingAPaneDownThenUpSwapsBackAndTheKeysStayOnIt() async throws {
    let fixture = try await Fixture()
    let top = fixture.tab.layout.focused
    try fixture.press(try keyEvent("T", characters: "ˇ", modifiers: [.option, .shift]))
    let bottom = try #require(fixture.tab.layout.panes.first { $0 != top })
    try fixture.press(try arrow(NSUpArrowFunctionKey, [.command, .option, .shift]))
    #expect(fixture.tab.layout.focused == top)
    let original = fixture.tab.layout.root

    try fixture.press(try arrow(NSDownArrowFunctionKey, [.control, .option, .shift]))

    #expect(fixture.tab.layout.root != original)
    #expect(fixture.tab.layout.focused == top)
    #expect(try fixture.keyTable === fixture.paneController(top).keyView)

    try fixture.press(try arrow(NSUpArrowFunctionKey, [.control, .option, .shift]))

    #expect(fixture.tab.layout.root == original)
    #expect(fixture.tab.layout.focused == top)
    #expect(try fixture.keyTable === fixture.paneController(top).keyView)

    try fixture.press(try arrow(NSDownArrowFunctionKey, [.command, .option, .shift]))

    #expect(fixture.tab.layout.focused == bottom)
    #expect(try fixture.keyTable === fixture.paneController(bottom).keyView)
}

@MainActor @Test func movingAPaneRightThenLeftSwapsBackAndAFocusKeyStillWorks() async throws {
    let fixture = try await Fixture()
    let left = fixture.tab.layout.focused
    let right = try fixture.splitRight()
    let original = fixture.tab.layout.root

    try fixture.press(try arrow(NSLeftArrowFunctionKey, [.control, .option, .shift]))
    #expect(fixture.tab.layout.root != original)
    try fixture.press(try arrow(NSRightArrowFunctionKey, [.control, .option, .shift]))

    #expect(fixture.tab.layout.root == original)
    #expect(fixture.tab.layout.focused == right)
    #expect(try fixture.keyTable === fixture.paneController(right).keyView)

    try fixture.press(try arrow(NSLeftArrowFunctionKey, [.command, .option, .shift]))

    #expect(fixture.tab.layout.focused == left)
    #expect(try fixture.keyTable === fixture.paneController(left).keyView)
}

// MARK: Split state, grid keys and Ctrl-Tab

@MainActor @Test func splitOpensOnTheSameSelectionAndScrollPosition() async throws {
    let names = (0..<300).map { "file\(1000 + $0).txt" }
    let settings = untouchedSettings()
    let controller = BrowserWindowController(
        location: Location(path: "/big"),
        service: ListingService(
            lister: StubLister(["/big": names.map { file($0) }, "/": [folder("big")]])
        ) { "Test Disk" },
        systemActions: StubSystemActions(), settings: settings,
        favorites: Favorites(settings: settings), volumes: StubSidebarVolumes().list())
    let window = try #require(controller.window)
    window.contentView?.layoutSubtreeIfNeeded()
    let tab = controller.workspace.selectedTab
    let source = tab.focusedPane
    await settle { source.state.isLoaded }
    source.select(Selection([ExactName("file1150.txt")], cursor: ExactName("file1150.txt")))
    let sourceList = try #require(controller.paneViewController(for: tab.layout.focused))
        .listingViewController
    let sourceScroll = try #require(sourceList.view as? NSScrollView)
    // Scrolled away from the cursor, so the new pane can't match by scrolling to it.
    sourceScroll.contentView.scroll(to: NSPoint(x: 0, y: 2000))
    sourceScroll.reflectScrolledClipView(sourceScroll.contentView)
    let origin = sourceScroll.contentView.bounds.origin
    try #require(origin.y == 2000)

    let table = try #require(window.firstResponder as? ListingTableView)
    table.keyDown(with: try keyEvent("T", modifiers: [.command, .shift]))
    // The table scrolls to a new folder's cursor a pass after it shows the rows.
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }

    let newID = tab.layout.focused
    #expect(tab.panes.count == 2)
    let newPane = try #require(tab.panes[newID])
    #expect(newPane !== source)
    #expect(newPane.selection == source.selection)
    let newList = try #require(controller.paneViewController(for: newID)).listingViewController
    #expect(newList.tableView.selectedRowIndexes == [150])
    let newScroll = try #require(newList.view as? NSScrollView)
    #expect(newScroll.contentView.bounds.origin.y == origin.y)
}

@MainActor @Test func gridKeysAsAUSKeyboardTypesThemMakeAnEvenGrid() async throws {
    let fixture = try await Fixture()
    let first = fixture.tab.layout.focused

    // Option-3 types "£"; Option-Shift-2 types "€", and Shift-2 alone "@".
    try fixture.press(
        try keyEvent("3", characters: "£", modifiers: [.command, .option], keyCode: 20))
    try fixture.press(
        try keyEvent("@", characters: "€", modifiers: [.command, .option, .shift], keyCode: 19))

    #expect(fixture.tab.layout.columnCount == 3 && fixture.tab.layout.rowCount == 2)
    #expect(fixture.tab.panes.count == 6)
    #expect(fixture.tab.layout.focused == first)
    let view = try fixture.layoutView
    #expect(view.subviews.count == 6)
    #expect(try fixture.keyTable === fixture.paneController(first).keyView)
}

@MainActor @Test func optShiftTSplitsDownThroughTheTableAndTheWindowAsAUSKeyboardTypesIt()
    async throws
{
    let fixture = try await Fixture()

    // Option-Shift-T types "ˇ".
    try fixture.press(
        try keyEvent("T", characters: "ˇ", modifiers: [.option, .shift], keyCode: 17))
    #expect(fixture.tab.panes.count == 2 && fixture.tab.layout.rowCount == 2)

    fixture.window.sendEvent(
        try keyEvent("T", characters: "ˇ", modifiers: [.option, .shift], keyCode: 17))
    #expect(fixture.tab.panes.count == 3)

    // Command is no part of the key now, so no command takes it and the table beeps.
    var beeps = 0
    try fixture.keyTable.beep = { beeps += 1 }
    try fixture.press(
        try keyEvent("T", characters: "ˇ", modifiers: [.command, .option, .shift], keyCode: 17))
    #expect(fixture.tab.panes.count == 3)
    #expect(beeps == 1)
}

@MainActor @Test func ctrlTabSwitchesTabsThroughTheWindowFromTheTableAndTheFilterField()
    async throws
{
    let fixture = try await Fixture()
    let first = fixture.tab
    try fixture.press(try keyEvent("t", modifiers: .command))
    let second = fixture.tab
    try #require(second !== first)
    let next = try keyEvent("\t", characters: "\t", modifiers: .control, keyCode: 48)
    let previous = try keyEvent(
        "\u{19}", characters: "\u{19}", modifiers: [.control, .shift], keyCode: 48)

    // The window, not the table, sees the key first, as AppKit delivers it.
    fixture.window.sendEvent(next)
    #expect(fixture.tab === first)
    #expect(try fixture.keyTable === fixture.paneController(first.layout.focused).keyView)
    fixture.window.sendEvent(previous)
    #expect(fixture.tab === second)

    try fixture.press(try keyEvent("f", modifiers: .command))
    #expect(fixture.window.firstResponder is NSTextView)
    fixture.window.sendEvent(next)
    #expect(fixture.tab === first)

    fixture.window.sendEvent(try shiftedBracket("}", keyCode: 30))
    #expect(fixture.tab === second)
    fixture.window.sendEvent(try shiftedBracket("{", keyCode: 33))
    #expect(fixture.tab === first)
}

@MainActor @Test func ctrlTabWithOneTabMovesTheKeyViewLikeAppKitDoes() async throws {
    let fixture = try await Fixture()
    KeyWindowStandIn.begin(fixture.window)
    defer { KeyWindowStandIn.end() }
    // A second pane gives the key view loop somewhere to go.
    try fixture.press(try keyEvent("T", modifiers: [.command, .shift]))
    let only = fixture.tab
    try #require(only.panes.count == 2)
    fixture.window.recalculateKeyViewLoop()
    let before = try #require(fixture.window.firstResponder)

    fixture.window.sendEvent(try keyEvent("\t", characters: "\t", modifiers: .control, keyCode: 48))

    #expect(fixture.tab === only)
    #expect(fixture.window.firstResponder !== before)
}

@MainActor @Test func aSplitsCopyForgetsItsSourceOnceItIsScrolledLikeIt() async throws {
    let fixture = try await Fixture()
    try fixture.press(try keyEvent("T", modifiers: [.command, .shift]))

    #expect(fixture.tab.panes.count == 2)
    #expect(fixture.tab.focusedPane.copiedFrom == nil)
}

@MainActor @Test func cmdOptLShowsAndHidesTheOperationsPanel() async throws {
    let fixture = try await Fixture()
    let panel = fixture.controller.operations.view
    #expect(panel.isHidden)
    let table = try fixture.keyTable

    // Option-L types "¬" on a US keyboard.
    try fixture.press(try keyEvent("l", characters: "¬", modifiers: [.command, .option]))
    fixture.window.contentView?.layoutSubtreeIfNeeded()
    #expect(!panel.isHidden)
    #expect(panel.frame.height > 0)
    #expect(try fixture.keyTable === table)

    try fixture.press(try keyEvent("l", characters: "¬", modifiers: [.command, .option]))
    #expect(panel.isHidden)
}

@MainActor @Test func anOperationNeedingAttentionShowsThePanel() async throws {
    let fixture = try await Fixture()
    let panel = fixture.controller.operations.view

    fixture.controller.operations.onNeedsAttention?()

    #expect(!panel.isHidden)
}

private func copySnapshot(_ id: Int, _ phase: OperationState.Phase) -> FileOperationQueue.Snapshot {
    FileOperationQueue.Snapshot(
        id: FileOperationQueue.ID(id), operation: .copy(["/root/a.txt"], into: "/root/docs"),
        state: OperationState(
            phase: phase,
            progress: OperationState.Progress(
                itemsDone: 0, itemCount: 1, copied: CopyProgress(bytes: 0, files: 0), total: nil),
            errors: [], record: OperationRecord()))
}

@MainActor @Test func thePanelHidesWhenItsLastOperationLeavesByDefault() async throws {
    let fixture = try await Fixture()
    let panel = fixture.controller.operations.view
    fixture.controller.showOperations([copySnapshot(1, .running)])
    fixture.controller.operations.onNeedsAttention?()
    #expect(!panel.isHidden)

    fixture.controller.showOperations([copySnapshot(1, .done)])
    fixture.window.contentView?.layoutSubtreeIfNeeded()

    #expect(panel.isHidden)
    let host = try #require(fixture.controller.layoutView(for: fixture.tab.id)?.superview)
    // Down to the status bar.
    #expect(host.frame.minY == StatusBarView.height)

    // Cmd-Opt-L still shows the empty panel.
    try fixture.press(try keyEvent("l", characters: "¬", modifiers: [.command, .option]))
    #expect(!panel.isHidden)
}

@MainActor @Test func withTheSettingOffTheEmptyPanelStays() async throws {
    let folder = try TemporaryFolder("BrowserWindowControllerTests")
    let settings = storedSettings(in: folder)
    settings.hideEmptyOperationsPanel = false
    let fixture = try await Fixture(settings: settings)
    let panel = fixture.controller.operations.view
    fixture.controller.showOperations([copySnapshot(1, .running)])
    fixture.controller.operations.onNeedsAttention?()

    fixture.controller.showOperations([copySnapshot(1, .done)])

    #expect(!panel.isHidden)
    #expect(!fixture.controller.operations.emptyLabel.isHiddenOrHasHiddenAncestor)

    settings.hideEmptyOperationsPanel = true
    #expect(panel.isHidden)
}

@MainActor @Test func aPanelTheUserOpenedStaysWhenAnotherWindowsCopyEnds() async throws {
    let copying = try await Fixture()
    let watching = try await Fixture()
    let panel = watching.controller.operations.view
    try watching.press(try keyEvent("l", characters: "¬", modifiers: [.command, .option]))
    #expect(!panel.isHidden)

    for fixture in [copying, watching] {
        fixture.controller.showOperations([copySnapshot(1, .running)])
    }
    copying.controller.operations.onNeedsAttention?()
    for fixture in [copying, watching] {
        fixture.controller.showOperations([copySnapshot(1, .done)])
    }

    #expect(!panel.isHidden)
    #expect(copying.controller.operations.view.isHidden)
}

@MainActor @Test func aPanelTheUserOpenedStaysWhenItsOwnCopyEnds() async throws {
    let fixture = try await Fixture()
    let panel = fixture.controller.operations.view
    try fixture.press(try keyEvent("l", characters: "¬", modifiers: [.command, .option]))

    fixture.controller.showOperations([copySnapshot(1, .running)])
    fixture.controller.operations.onNeedsAttention?()
    fixture.controller.showOperations([copySnapshot(1, .done)])

    #expect(!panel.isHidden)
}

// MARK: Workspace sidebar

/// Control-Command-S.
@MainActor
private func sidebarKey() throws -> NSEvent {
    try keyEvent("s", modifiers: [.command, .control])
}

@MainActor @Test func theSidebarKeyShowsAndHidesTheSidebarAndTheWorkspaceKeepsIt() async throws {
    let fixture = try await Fixture()
    var changes = 0
    fixture.workspace.onChange = { changes += 1 }
    #expect(!fixture.controller.showsSidebar && !fixture.workspace.showsSidebar)

    try fixture.press(try sidebarKey())

    #expect(fixture.controller.showsSidebar && fixture.workspace.showsSidebar)
    #expect(changes == 1)
    // The keys stay in the pane.
    #expect(try fixture.keyTable === fixture.controller.paneViewController.keyView)

    try fixture.press(try sidebarKey())

    #expect(!fixture.controller.showsSidebar && !fixture.workspace.showsSidebar)
    #expect(changes == 2)
}

@MainActor @Test func aWindowOpensWithItsWorkspacesSidebarShown() throws {
    let pane = Pane(
        location: Location(path: "/root"),
        service: ListingService(lister: StubLister(Fixture.folders)) { "Test Disk" },
        systemActions: StubSystemActions(), settings: untouchedSettings())
    let workspace = Workspace(
        id: UUID(), name: nil, tabs: [Tab(pane: pane)], selectedTab: 0, showsSidebar: true,
        history: WorkspaceHistory())
    let list = WorkspaceList()
    list.add(workspace)

    let settings = untouchedSettings()
    let controller = BrowserWindowController(
        workspace: workspace, workspaces: list, favorites: Favorites(settings: settings),
        volumes: StubSidebarVolumes().list(),
        settings: settings)

    #expect(controller.showsSidebar)
}

@MainActor @Test func focusSidebarMovesTheKeysThereAndEscapeGivesThemBackToThePane()
    async throws
{
    let fixture = try await Fixture()
    let paneTable = try fixture.keyTable

    paneTable.run(WorkspaceCommands.focusSidebar.id)

    #expect(fixture.controller.showsSidebar && fixture.workspace.showsSidebar)
    let outline = fixture.controller.sidebar.outlineView
    #expect(fixture.window.firstResponder === outline)

    outline.keyDown(with: try keyEvent("\u{1B}"))

    #expect(fixture.window.firstResponder === paneTable)
    // Esc hands the keys back and leaves the sidebar showing, as Finder's does.
    #expect(fixture.controller.showsSidebar)
}

/// Command-0 shows a hidden sidebar and moves the keys into it; pressed there, from its menu
/// item as the menu bar runs it, it gives them back to the pane and leaves the sidebar showing.
@MainActor @Test func commandZeroMovesTheKeysToTheSidebarAndBack() async throws {
    let fixture = try await Fixture()
    let paneTable = try fixture.keyTable
    #expect(!fixture.controller.showsSidebar)

    try fixture.press(try keyEvent("0", modifiers: .command))

    let outline = fixture.controller.sidebar.outlineView
    #expect(fixture.controller.showsSidebar && fixture.window.firstResponder === outline)

    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())
    let item = try #require(menuItem(WorkspaceCommands.focusSidebar.id, in: menu))
    #expect(item.keyEquivalent == "0" && item.keyEquivalentModifierMask == .command)
    #expect(fixture.controller.validateMenuItem(item))
    fixture.controller.runMenuCommand(item)

    #expect(fixture.window.firstResponder === paneTable)
    #expect(fixture.controller.showsSidebar)

    fixture.controller.runMenuCommand(item)

    #expect(fixture.window.firstResponder === outline)
}

@MainActor @Test func hidingTheSidebarWhileItHasTheKeysGivesThemToThePane() async throws {
    let fixture = try await Fixture()
    let paneTable = try fixture.keyTable
    paneTable.run(WorkspaceCommands.focusSidebar.id)
    #expect(fixture.window.firstResponder === fixture.controller.sidebar.outlineView)

    paneTable.run(WorkspaceCommands.toggleSidebar.id)

    #expect(!fixture.controller.showsSidebar)
    #expect(fixture.window.firstResponder === paneTable)
}

@MainActor @Test func theSidebarCommandsWorkFromTheMenuWhileTheSidebarHasTheKeys() async throws {
    let fixture = try await Fixture()
    try fixture.keyTable.run(WorkspaceCommands.focusSidebar.id)
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())
    let item = try #require(menuItem(WorkspaceCommands.toggleSidebar.id, in: menu))
    #expect(fixture.controller.validateMenuItem(item))
    #expect(item.title == "Hide Sidebar")

    fixture.controller.runMenuCommand(item)

    #expect(!fixture.controller.showsSidebar)
}

@MainActor @Test func collapsingTheSidebarByItsDividerHidesItInTheWorkspace() async throws {
    let fixture = try await Fixture()
    try fixture.press(try sidebarKey())

    fixture.controller.sidebarItem.isCollapsed = true
    fixture.window.contentView?.layoutSubtreeIfNeeded()

    #expect(!fixture.workspace.showsSidebar)
}

/// Collapses the sidebar as a command in a window on screen does, with the animation stepped by
/// hand: the split view resizes while the item still reads open, then again once the animator
/// has set it, then the animation ends.
@MainActor @Test func theResizesOfACommandsAnimatedCollapseLeaveTheSidebarHidden() async throws {
    let fixture = try await Fixture()
    try fixture.press(try sidebarKey())
    var change: (@MainActor () -> Void)?
    var finish: (@MainActor () -> Void)?
    fixture.controller.animateSidebar = {
        change = $0
        finish = $1
    }
    let split = try #require(fixture.controller.contentViewController as? NSSplitViewController)
    let resize = { @MainActor in
        NotificationCenter.default.post(
            name: NSSplitView.didResizeSubviewsNotification, object: split.splitView)
    }

    fixture.workspace.showsSidebar = false
    fixture.controller.setSidebarCollapsed(true, animated: true)
    #expect(!fixture.controller.sidebarItem.isCollapsed)
    resize()

    #expect(!fixture.workspace.showsSidebar && !fixture.controller.showsSidebar)

    let runChange = try #require(change)
    runChange()
    resize()
    #expect(!fixture.workspace.showsSidebar)

    fixture.controller.sidebarItem.isCollapsed = true
    let runFinish = try #require(finish)
    runFinish()

    #expect(!fixture.workspace.showsSidebar && !fixture.controller.showsSidebar)
    // A drag after the animation is the user's, and the workspace follows it.
    fixture.controller.sidebarItem.isCollapsed = false
    resize()
    #expect(fixture.workspace.showsSidebar)
}

@MainActor @Test func tabAndShiftTabMoveBetweenTheSidebarAndTheFocusedPane() async throws {
    let fixture = try await Fixture()
    try fixture.press(try sidebarKey())
    let outline = fixture.controller.sidebar.outlineView
    let first = try fixture.keyTable

    #expect(outline.nextKeyView === first)
    #expect(first.previousKeyView === outline)

    let second = try fixture.paneController(try fixture.splitRight()).keyView

    #expect(outline.nextKeyView === second)
    #expect(second.previousKeyView === outline)
    #expect(first.nextKeyView !== outline)
}

// MARK: Palette

/// A text field in `fixture`'s window outside every pane, to move the window's keys to while the
/// palette shows: on screen they stay where they were, but a test must see them come back.
@MainActor
private func strayField(in fixture: Fixture) throws -> NSTextField {
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
    try #require(fixture.window.contentView).addSubview(field)
    return field
}

/// Shows the palette over `fixture`'s window, moves the window's keys to a stray field, and
/// presses Esc in the palette's field.
@MainActor
private func escapePalette(in fixture: Fixture) throws {
    let panel = try #require(fixture.controller.palette?.window)
    let editor = try #require(panel.firstResponder as? NSTextView)
    #expect(editor.isFieldEditor)
    #expect(fixture.window.makeFirstResponder(try strayField(in: fixture)))

    editor.keyDown(with: try keyEvent("\u{1B}"))

    #expect(fixture.controller.palette == nil)
}

@MainActor @Test func escInThePaletteGivesTheKeysBackToTheTableThatHadThem() async throws {
    let fixture = try await Fixture()
    let table = try fixture.keyTable
    try fixture.press(try keyEvent("k", modifiers: .command))

    try escapePalette(in: fixture)

    #expect(fixture.window.firstResponder === table)
}

@MainActor @Test func escInThePaletteGivesTheKeysBackToTheSidebarThatHadThem() async throws {
    let fixture = try await Fixture()
    try fixture.press(try sidebarKey())
    let outline = fixture.controller.sidebar.outlineView
    #expect(fixture.window.makeFirstResponder(outline))
    fixture.controller.showPalette()

    try escapePalette(in: fixture)

    #expect(fixture.window.firstResponder === outline)
}

@MainActor @Test func escInThePaletteGivesTheKeysBackToTheFilterFieldThatHadThem() async throws {
    let fixture = try await Fixture()
    try fixture.press(try keyEvent("f", modifiers: .command))
    let filter = fixture.controller.paneViewController.filterBar.field
    // The menu item runs Open Quickly with the keys in the field.
    fixture.controller.showPalette()

    try escapePalette(in: fixture)

    let editor = try #require(fixture.window.firstResponder as? NSTextView)
    #expect(editor.delegate === filter)
}

@MainActor @Test func cmdKCmdShiftPAndCmdWInThePaletteCloseItAsKeyEquivalents() async throws {
    for chord in [
        ("k", NSEvent.ModifierFlags.command), ("p", [.command, .shift]), ("w", .command),
    ] {
        let fixture = try await Fixture()
        let table = try fixture.keyTable
        fixture.controller.showPalette()
        let panel = try #require(fixture.controller.palette?.window)

        #expect(panel.performKeyEquivalent(with: try keyEvent(chord.0, modifiers: chord.1)))

        #expect(fixture.controller.palette == nil, "\(chord)")
        #expect(fixture.window.firstResponder === table)
        #expect(fixture.workspace.tabs.count == 1)
    }
}

/// A plain chord the user gives Open Quickly is typed in the palette's field, not taken to close
/// it; a closing chord set while the palette is open closes it.
@MainActor @Test func aPlainOpenQuicklyChordIsTypedInThePaletteNotTakenToCloseIt() async throws {
    let folder = try TemporaryFolder("BrowserWindowControllerTests")
    let settings = storedSettings(in: folder)
    settings.shortcuts = [
        WindowCommands.showPalette.id: ShortcutOverride(alternate: .chord(KeyChord("j")))
    ]
    let fixture = try await Fixture(settings: settings)
    fixture.controller.showPalette()
    let panel = try #require(fixture.controller.palette?.window)

    #expect(!panel.performKeyEquivalent(with: try keyEvent("j")))
    #expect(fixture.controller.palette != nil)

    let cmdJ = KeyChord("j", modifiers: .command)
    settings.shortcuts = [WindowCommands.showPalette.id: ShortcutOverride(alternate: .chord(cmdJ))]

    #expect(panel.performKeyEquivalent(with: try keyEvent("j", modifiers: .command)))
    #expect(fixture.controller.palette == nil)
}

@MainActor @Test func anotherCommandKeyInThePaletteDoesNothingAndDoesntBeep() async throws {
    let fixture = try await Fixture()
    fixture.controller.showPalette()
    let panel = try #require(fixture.controller.palette?.window)
    let editor = try #require(panel.firstResponder as? NSTextView)
    let newTab = try keyEvent("t", modifiers: .command)

    // The menu takes it next, where the item is off; then the field's editor gets it.
    #expect(!panel.performKeyEquivalent(with: newTab))
    editor.keyDown(with: newTab)

    #expect(fixture.controller.palette != nil)
    #expect(fixture.workspace.tabs.count == 1)
}

@MainActor @Test func thePaletteClosesWhenItLosesTheKeys() async throws {
    let fixture = try await Fixture()
    fixture.controller.showPalette()
    let palette = try #require(fixture.controller.palette)

    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: palette.window)

    #expect(fixture.controller.palette == nil)
}

@MainActor @Test func closingTheWindowClosesItsPalette() async throws {
    let fixture = try await Fixture()
    fixture.controller.showPalette()
    #expect(fixture.controller.palette != nil)

    fixture.window.close()

    #expect(fixture.controller.palette == nil)
}

/// Settings over `defaults` connected to a config file in `folder`, with the menus' reserved and
/// fixed chords checked as the app checks them, and the watch that reports its saves.
@MainActor
private func configuredSettings(
    in folder: TemporaryFolder, defaults: UserDefaults? = nil
) async -> (Settings, URL, ManualWatch) {
    let file = folder.url.appending(path: ConfigFile.name)
    let watch = ManualWatch()
    let settings = Settings(
        defaults: defaults ?? temporarySuite(in: folder.url.path), log: unexpectedSettingsLog)
    await settings.connectTestConfig(
        file, watch: watch, reserved: MainMenuBuilder.reservedChords,
        fixed: MainMenuBuilder.fixedChords)
    return (settings, file, watch)
}

/// A shortcut the config file gives in a save after launch runs its command from the window's
/// keys, shows in the palette and in Settings ▸ Shortcuts, with the menus' rules checked as the
/// app checks them.
@MainActor @Test func aShortcutFromASavedConfigFileRunsAndShows() async throws {
    let folder = try TemporaryFolder("BrowserWindowControllerTests")
    let (settings, file, watch) = await configuredSettings(in: folder)
    let fixture = try await Fixture(settings: settings)
    let chord = KeyChord("t", modifiers: [.control, .option, .command])
    #expect(PaneViewController.registry(for: settings).command(for: chord) == nil)

    try Data(#"{"shortcuts": {"window.newTab": {"primary": "ctrl+opt+cmd+t"}}}"#.utf8).write(
        to: file, options: .atomic)
    watch.change()
    await settle { !settings.shortcuts.isEmpty }

    try fixture.press(try keyEvent("t", modifiers: [.control, .option, .command]))
    #expect(fixture.workspace.tabs.count == 2)

    fixture.controller.showPalette()
    _ = try await typeInPalette("New Tab", in: fixture)
    let results = try #require(fixture.controller.palette).viewController.palette.results
    let newTab = try #require(results.first { $0.item.id == .command(WindowCommands.newTab.id) })
    #expect(newTab.item.chord == chord)
    fixture.controller.palette?.close()

    let settingsWindow = SettingsWindowController(
        settings: settings, loginItem: StubLoginItem(), fileViewer: StubFileViewerSetting(),
        dialogPalette: idleDialogPalette(settings), systemActions: StubSystemActions())
    settingsWindow.shortcuts.postAccessibility = { _, _, _ in }
    let row = try #require(
        settingsWindow.shortcuts.sections.flatMap(\.rows).first {
            $0.id == WindowCommands.newTab.id
        })
    #expect(row.chords.primary == chord)
    #expect(row.isChanged)

    // A reserved chord in the file is an error, and the shortcut from before stays.
    try Data(#"{"shortcuts": {"window.newTab": {"alternate": "cmd+q"}}}"#.utf8).write(
        to: file, options: .atomic)
    watch.change()
    await settle { !settings.configErrors.isEmpty }
    #expect(settings.configErrors.map(\.key) == ["shortcuts.window.newTab.alternate"])
    #expect(
        PaneViewController.registry(for: settings).command(for: chord)?.id
            == WindowCommands.newTab.id)

    // The sidebar passes the file's chord on to the pane.
    let outline = try #require(try keysToSidebar(in: fixture) as? SidebarOutline)
    #expect(outline.passKey(try keyEvent("t", modifiers: [.control, .option, .command])))
    #expect(fixture.workspace.tabs.count == 3)
}

/// The user's report: "appearance": "dark" saved in the file turns a real window dark at once,
/// with no relaunch, and "light" turns it light; the app gives NSApp the setting the same way.
/// Their preferences held "appearance" = "auto" from the app, which won over the file while the
/// app's values overrode it; it is no longer read.
@MainActor @Test func anAppearanceSavedInTheConfigFileReachesTheWindow() async throws {
    let folder = try TemporaryFolder("BrowserWindowControllerTests")
    let defaults = temporarySuite(in: folder.url.path)
    defaults.set("auto", forKey: "appearance")
    let (settings, file, watch) = await configuredSettings(in: folder, defaults: defaults)
    let fixture = try await Fixture(settings: settings)
    settings.applyAppearance(to: fixture.window)
    #expect(fixture.window.appearance == nil)

    try Data(#"{"appearance": "dark"}"#.utf8).write(to: file, options: .atomic)
    watch.change()
    await settle {
        fixture.window.effectiveAppearance.isDark
    }

    try Data(#"{"appearance": "light"}"#.utf8).write(to: file, options: .atomic)
    watch.change()
    await settle {
        !fixture.window.effectiveAppearance.isDark
            && fixture.window.appearance?.name == .aqua
    }
}

/// Replaces the text in the palette's field with `query`, as typing would, waits until its rows
/// show, and returns the field's editor.
@MainActor
private func typeInPalette(_ query: String, in fixture: Fixture) async throws -> NSTextView {
    let palette = try #require(fixture.controller.palette)
    let editor = try #require(palette.window?.firstResponder as? NSTextView)
    editor.insertText(
        query, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    let content = palette.viewController
    await settle { content.shownQuery == query }
    return editor
}

@MainActor
private func paletteTitles(in fixture: Fixture) throws -> [String] {
    try #require(fixture.controller.palette).viewController.palette.results.map(\.item.title)
}

@MainActor @Test func cmdPAndCmdShiftKShowGoToItemOverTheFocusedPanesRowsAlone() async throws {
    for chord in [("p", NSEvent.ModifierFlags.command), ("k", [.command, .shift])] {
        let fixture = try await Fixture()
        try fixture.press(try keyEvent(chord.0, modifiers: chord.1))
        let palette = try #require(fixture.controller.palette, "\(chord)")

        #expect(palette.viewController.field.placeholderString == "Go to Item in root")
        _ = try await typeInPalette("", in: fixture)
        #expect(try paletteTitles(in: fixture) == ["a.txt", "docs"])
        _ = try await typeInPalette("inside", in: fixture)
        #expect(try paletteTitles(in: fixture) == [])
    }
}

@MainActor @Test func cmdShiftPShowsOpenQuicklyAsCmdKDoes() async throws {
    let fixture = try await Fixture()

    try fixture.press(try keyEvent("p", modifiers: [.command, .shift]))

    let palette = try #require(fixture.controller.palette)
    #expect(
        palette.viewController.field.placeholderString
            == PaletteViewController.openQuicklyPlaceholder)
}

@MainActor @Test func returnInGoToItemSelectsAFolderWithoutOpeningIt() async throws {
    let fixture = try await Fixture()
    let table = try fixture.keyTable
    let pane = fixture.tab.focusedPane
    try fixture.press(try keyEvent("p", modifiers: .command))

    let editor = try await typeInPalette("docs", in: fixture)
    editor.keyDown(with: try keyEvent("\r"))

    #expect(fixture.controller.palette == nil)
    #expect(pane.selection == Selection([ExactName("docs")], cursor: ExactName("docs")))
    #expect(pane.location == Location(path: "/root"))
    #expect(fixture.window.firstResponder === table)
}

/// With the keys in the filter field, the menu bar runs ⌘P's item, which opens Go to Item over
/// the filtered rows and gives the keys back to the field on Esc.
@MainActor @Test func cmdPFromTheFilterFieldShowsGoToItem() async throws {
    let fixture = try await Fixture()
    try fixture.press(try keyEvent("f", modifiers: .command))
    let filter = fixture.controller.paneViewController.filterBar.field
    #expect(fixture.controller.keysAreInText)
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())
    let item = try #require(menuItem(WindowCommands.goToItem.id, in: menu))
    #expect(item.keyEquivalent == "p" && item.keyEquivalentModifierMask == .command)

    #expect(fixture.controller.validateMenuItem(item))
    fixture.controller.runMenuCommand(item)

    let palette = try #require(fixture.controller.palette)
    #expect(palette.viewController.field.placeholderString == "Go to Item in root")
    try escapePalette(in: fixture)
    let editor = try #require(fixture.window.firstResponder as? NSTextView)
    #expect(editor.delegate === filter)
}

/// Open Quickly's alternate, Cmd-Shift-P, is a hidden item, which the menu bar runs while the
/// filter field has the keys, through the window controller's validation, as it runs Cmd-K.
@MainActor @Test func theMenuBarRunsOpenQuicklysAlternateFromTheFilterField() async throws {
    let fixture = try await Fixture()
    try fixture.press(try keyEvent("f", modifiers: .command))
    #expect(fixture.controller.keysAreInText)
    let app = NSApplication.shared
    let (mainMenu, windowsMenu, helpMenu) = (app.mainMenu, app.windowsMenu, app.helpMenu)
    defer { (app.mainMenu, app.windowsMenu, app.helpMenu) = (mainMenu, windowsMenu, helpMenu) }
    NSMenuItem.usesUserKeyEquivalents = false
    try MainMenuBuilder.install(in: app, appName: "Searcher", settings: untouchedSettings())
    let menu = try #require(app.mainMenu)
    let alternate = try #require(
        allMenuItems(menu).first {
            $0.isHidden && $0.representedObject as? CommandID == WindowCommands.showPalette.id
        })
    // AppKit sends an item with no target to the key window's chain; the unshown test window is
    // never key, so the item gets the receiver that chain would give it.
    #expect(try receiver(of: alternate, in: fixture.window) === fixture.controller)
    #expect(fixture.controller.validateMenuItem(alternate))
    alternate.target = fixture.controller
    // A made-up event matches a menu's Shift chord only with the unshifted key as
    // `charactersIgnoringModifiers`; a real one carries what AppKit reads it from.
    let cmdShiftP = try keyEvent("p", characters: "P", modifiers: [.command, .shift])

    #expect(fixture.controller.palette == nil)

    #expect(menu.performKeyEquivalent(with: cmdShiftP))

    #expect(fixture.controller.palette != nil)
}

/// Every item in `menu` and its submenus, depth first.
@MainActor
private func allMenuItems(_ menu: NSMenu) -> [NSMenuItem] {
    menu.items.flatMap { [$0] + ($0.submenu.map(allMenuItems) ?? []) }
}

@MainActor @Test func goToItemChosenInOpenQuicklyShowsGoToItem() async throws {
    let fixture = try await Fixture()
    try fixture.press(try keyEvent("k", modifiers: .command))

    let editor = try await typeInPalette("Go to Item", in: fixture)
    #expect(try paletteTitles(in: fixture).first == WindowCommands.goToItem.title)
    editor.keyDown(with: try keyEvent("\r"))

    let palette = try #require(fixture.controller.palette)
    #expect(palette.viewController.field.placeholderString == "Go to Item in root")
    _ = try await typeInPalette("", in: fixture)
    #expect(try paletteTitles(in: fixture) == ["a.txt", "docs"])
}

@MainActor @Test func escInGoToItemLeavesTheSelectionAsItWas() async throws {
    let fixture = try await Fixture()
    let pane = fixture.tab.focusedPane
    pane.select(Selection([ExactName("a.txt")], cursor: ExactName("a.txt")))
    let selection = pane.selection
    try fixture.press(try keyEvent("p", modifiers: .command))

    let editor = try await typeInPalette("docs", in: fixture)
    editor.keyDown(with: try keyEvent("\u{1B}"))

    #expect(fixture.controller.palette == nil)
    #expect(pane.selection == selection)
}

@MainActor @Test func inColumnViewGoToItemListsAndSelectsInTheFocusedColumn() async throws {
    let fixture = try await Fixture()
    let pane = fixture.tab.focusedPane
    pane.setViewMode(.column)
    let trail = try #require(pane.columnTrail)
    await settle { trail.columns.allSatisfy { $0.pane.state.isLoaded } }
    trail.focused.pane.select(Selection([ExactName("docs")], cursor: ExactName("docs")))
    await settle { trail.columns.count == 3 && trail.columns[2].pane.state.isLoaded }
    trail.focus(trail.columns[2])
    fixture.controller.showWorkspace()
    try fixture.press(try keyEvent("p", modifiers: .command))
    let palette = try #require(fixture.controller.palette)
    #expect(palette.viewController.field.placeholderString == "Go to Item in docs")

    let editor = try await typeInPalette("", in: fixture)
    #expect(try paletteTitles(in: fixture) == ["inside.txt"])
    editor.keyDown(with: try keyEvent("\r"))

    let column = trail.columns[2].pane
    #expect(
        column.selection == Selection([ExactName("inside.txt")], cursor: ExactName("inside.txt")))
    #expect(trail.columns[1].pane.selection.cursor == ExactName("docs"))
}

@MainActor @Test func inColumnViewGoToItemAlsoListsTheSelectedFolderAndMovesIntoIt() async throws {
    let fixture = try await Fixture()
    let pane = fixture.tab.focusedPane
    pane.setViewMode(.column)
    let trail = try #require(pane.columnTrail)
    await settle { trail.columns.allSatisfy { $0.pane.state.isLoaded } }
    trail.focused.pane.select(Selection([ExactName("docs")], cursor: ExactName("docs")))
    await settle { trail.columns.count == 3 && trail.columns[2].pane.state.isLoaded }
    fixture.controller.showWorkspace()
    try fixture.press(try keyEvent("p", modifiers: .command))
    let palette = try #require(fixture.controller.palette)
    #expect(palette.viewController.field.placeholderString == "Go to Item in root and docs")

    _ = try await typeInPalette("", in: fixture)
    #expect(try paletteTitles(in: fixture) == ["a.txt", "docs", "inside.txt"])
    let editor = try await typeInPalette("inside", in: fixture)
    editor.keyDown(with: try keyEvent("\r"))

    let column = trail.columns[2].pane
    #expect(trail.focused.pane === column)
    #expect(
        column.selection == Selection([ExactName("inside.txt")], cursor: ExactName("inside.txt")))
    #expect(
        try fixture.keyTable === fixture.paneController(fixture.tab.layout.focused).keyView)
}

@MainActor @Test func aFolderChosenInOpenQuicklyOverTheSidebarGivesItsPaneTheKeys() async throws {
    let fixture = try await Fixture()
    let (first, _) = try twoPanes(.horizontal, in: fixture)
    _ = try keysToSidebar(in: fixture)
    fixture.controller.showPalette()

    let editor = try await typeInPalette("/root/do", in: fixture)
    await settle { (try? paletteTitles(in: fixture).first) == "/root/docs" }
    editor.keyDown(with: try keyEvent("\r"))

    let pane = try #require(fixture.tab.panes[first])
    #expect(pane.location == Location(path: "/root/docs"))
    #expect(fixture.window.firstResponder === (try fixture.paneController(first).keyView))
    #expect(try ringed(first, in: fixture))
}

/// In column view, going to a folder rebuilds the columns: the keys end in the new focused
/// column's table, not in a column the move closed.
@MainActor @Test func aFolderChosenInOpenQuicklyInColumnViewGivesTheNewColumnTheKeys() async throws
{
    let fixture = try await Fixture()
    let pane = fixture.tab.focusedPane
    pane.setViewMode(.column)
    let trail = try #require(pane.columnTrail)
    await settle { trail.columns.allSatisfy { $0.pane.state.isLoaded } }
    _ = try keysToSidebar(in: fixture)
    fixture.controller.showPalette()

    let editor = try await typeInPalette("/root/do", in: fixture)
    await settle { (try? paletteTitles(in: fixture).first) == "/root/docs" }
    editor.keyDown(with: try keyEvent("\r"))
    // Going to a folder builds the pane a new trail.
    await settle {
        guard let trail = pane.columnTrail else { return false }
        return trail.focused.pane.location == Location(path: "/root/docs")
            && trail.columns.allSatisfy { $0.pane.state.isLoaded }
    }

    let table = try #require(fixture.window.firstResponder as? ListingTableView)
    #expect(table === (try fixture.paneController(fixture.tab.layout.focused).keyView))
    #expect(table.window === fixture.window)
}

@MainActor @Test func aRowChosenInGoToItemOverTheSidebarGivesItsPaneTheKeys() async throws {
    let fixture = try await Fixture()
    let (first, _) = try twoPanes(.horizontal, in: fixture)
    _ = try keysToSidebar(in: fixture)
    fixture.controller.showItemPalette()

    let editor = try await typeInPalette("docs", in: fixture)
    editor.keyDown(with: try keyEvent("\r"))

    let pane = try #require(fixture.tab.panes[first])
    #expect(pane.selection == Selection([ExactName("docs")], cursor: ExactName("docs")))
    #expect(fixture.window.firstResponder === (try fixture.paneController(first).keyView))
    #expect(try ringed(first, in: fixture))
}

@MainActor @Test func anOpenQuicklyCommandOverTheSidebarLeavesTheKeysThere() async throws {
    let fixture = try await Fixture()
    let outline = try keysToSidebar(in: fixture)
    fixture.controller.showPalette()

    let editor = try await typeInPalette(ViewCommands.toggleHidden.title, in: fixture)
    #expect(try paletteTitles(in: fixture).first == ViewCommands.toggleHidden.title)
    editor.keyDown(with: try keyEvent("\r"))

    #expect(fixture.controller.palette == nil)
    #expect(fixture.window.firstResponder === outline)
}

/// With one palette open, the other's chords, as the user's shortcuts give them, close it and
/// open the other, which gives the keys back where the first would have.
@MainActor @Test func theOtherPalettesChordSwitchesPalettesAndKeepsWhereTheKeysGoBack()
    async throws
{
    let folder = try TemporaryFolder("BrowserWindowControllerTests")
    let settings = storedSettings(in: folder)
    let cmdJ = KeyChord("j", modifiers: .command)
    settings.shortcuts = [WindowCommands.goToItem.id: ShortcutOverride(alternate: .chord(cmdJ))]
    let fixture = try await Fixture(settings: settings)
    let outline = try keysToSidebar(in: fixture)
    let goToItem = "Go to Item in root"
    let openQuickly = PaletteViewController.openQuicklyPlaceholder
    fixture.controller.showPalette()

    for (chord, placeholder) in [
        (try keyEvent("p", modifiers: .command), goToItem),
        (try keyEvent("p", modifiers: [.command, .shift]), openQuickly),
        (try keyEvent("j", modifiers: .command), goToItem),
        (try keyEvent("k", modifiers: .command), openQuickly),
    ] {
        let panel = try #require(fixture.controller.palette?.window)
        #expect(panel.performKeyEquivalent(with: chord))
        let palette = try #require(fixture.controller.palette, "\(chord)")
        #expect(palette.window !== panel)
        #expect(!panel.isVisible)
        #expect(palette.viewController.field.placeholderString == placeholder, "\(chord)")
        #expect(fixture.window.firstResponder === outline)
    }

    try escapePalette(in: fixture)
    #expect(fixture.window.firstResponder === outline)
}

/// Two panes side by side with the right one focused, and a press on the left pane's second row.
@MainActor
private struct PressFixture {
    let fixture: Fixture
    let leftPane: Pane
    let rightPane: Pane
    let table: ListingTableView

    init(lister: (any Lister)? = nil, clock: ManualClock = ManualClock()) async throws {
        let fixture = try await Fixture(lister: lister, clock: clock)
        let left = fixture.tab.layout.focused
        let right = try fixture.splitRight()
        let leftPane = try #require(fixture.tab.panes[left])
        let rightPane = try #require(fixture.tab.panes[right])
        await settle { leftPane.state.isLoaded && rightPane.state.isLoaded }
        #expect(rightPane.isFocused && !leftPane.isFocused)
        self.fixture = fixture
        self.leftPane = leftPane
        self.rightPane = rightPane
        table = try #require(try fixture.paneController(left).keyView as? ListingTableView)
    }

    /// A mouse down on the left table's `row`.
    func mouseDown(
        on row: Int, modifiers: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .leftMouseDown
    ) throws -> NSEvent {
        let point = table.convert(NSPoint(x: 20, y: table.rect(ofRow: row).midY), to: nil)
        return try mouseEvent(type, at: point, in: fixture.window, modifiers: modifiers)
    }

    /// Orders the window in on the second display, which a real press needs: a window that isn't
    /// shown drops the events sent to it.
    func show() {
        SecondDisplay.orderFront(fixture.window)
        fixture.window.contentView?.layoutSubtreeIfNeeded()
    }

    /// Whether the left pane has the focus and its table the keys, which is what AppKit draws a
    /// selection emphasized by (a window that is shown and key aside).
    var isFocusedWithKeys: Bool {
        leftPane.isFocused && !rightPane.isFocused && fixture.window.firstResponder === table
    }
}

@MainActor @Test func aMouseDownInTheOtherPaneSelectsAndFocusesBeforeMouseUp() async throws {
    let press = try await PressFixture()

    press.table.selectOnPress(try press.mouseDown(on: 1))

    #expect(press.isFocusedWithKeys)
    #expect(press.table.selectedRowIndexes == [1])
    let listing = try #require(press.leftPane.state.listing)
    #expect(press.leftPane.selection.rows(in: listing) == [1])
}

@MainActor @Test(arguments: [NSEvent.ModifierFlags.shift, .command, .control])
func aModifiedPressInTheOtherPaneFocusesItAndLeavesTheSelectionToAppKit(
    modifiers: NSEvent.ModifierFlags
) async throws {
    let press = try await PressFixture()

    press.table.selectOnPress(try press.mouseDown(on: 1, modifiers: modifiers))

    #expect(press.isFocusedWithKeys)
    #expect(press.table.selectedRowIndexes.isEmpty)
}

@MainActor @Test func aPressOnASelectedRowLeavesTheSelectionForADrag() async throws {
    let press = try await PressFixture()
    press.table.selectRowIndexes([0, 1], byExtendingSelection: false)

    press.table.selectOnPress(try press.mouseDown(on: 1))

    #expect(press.isFocusedWithKeys)
    #expect(press.table.selectedRowIndexes == [0, 1])
}

@MainActor @Test func aPressInTheFocusedPaneSelectsItsRowBeforeMouseUpToo() async throws {
    let press = try await PressFixture()
    #expect(press.fixture.window.makeFirstResponder(press.table))

    press.table.selectOnPress(try press.mouseDown(on: 1))

    #expect(press.table.selectedRowIndexes == [1])
}

/// The cases below press with a real `NSTableView.mouseDown` (`ListingTableView.realPress`) and
/// read the table at each change of its selection, with whether the button was still down.
@MainActor @Test func aRealPressInTheOtherPaneSelectsItsRowWhileTheButtonIsDown() async throws {
    let press = try await PressFixture()
    press.show()
    defer { press.fixture.window.orderOut(nil) }

    let shots = try press.table.realPress(onRow: 1)

    let held = try #require(shots.filter(\.buttonIsDown).last)
    #expect(held.hasKeys)
    #expect(held.rows == [1])
    #expect(held.drawnRows == [1])
    let listing = try #require(press.leftPane.state.listing)
    #expect(press.leftPane.selection.rows(in: listing) == [1])
}

@MainActor @Test func aRealPressReplacesTheOtherPanesOldSelectionWhileTheButtonIsDown() async throws
{
    let press = try await PressFixture()
    press.show()
    defer { press.fixture.window.orderOut(nil) }
    press.leftPane.select(Selection([ExactName("docs")], cursor: ExactName("docs")))
    await settle { press.leftPane.selection.isSettled }
    press.table.selectRowIndexes([0], byExtendingSelection: false)

    let shots = try press.table.realPress(onRow: 1)

    let held = try #require(shots.filter(\.buttonIsDown).last)
    #expect(held.rows == [1])
    #expect(held.drawnRows == [1])
}

/// The press selects its row at mouse down, before AppKit sets the table's `clickedRow` for this
/// press, so the pane must take the cursor from the row pressed and not from the row of the
/// press before.
@MainActor @Test func aRealPressAfterAnotherPutsTheCursorOnItsOwnRow() async throws {
    let press = try await PressFixture()
    press.show()
    defer { press.fixture.window.orderOut(nil) }
    let listing = try #require(press.leftPane.state.listing)
    let names = (0..<listing.count).map { listing[$0].name }

    for row in [0, 1, 0, 1, 1, 0, 1, 0] {
        _ = try press.table.realPress(onRow: row)
        await settle { press.leftPane.selection.isSettled }

        #expect(
            press.leftPane.selection.cursor == ExactName(names[row]), "after a press on row \(row)")
        #expect(
            press.leftPane.selection.anchor == ExactName(names[row]), "after a press on row \(row)")
    }
}

@MainActor @Test func aRealPressInsideTheSelectionLeavesItsRowsForADrag() async throws {
    let press = try await PressFixture()
    press.show()
    defer { press.fixture.window.orderOut(nil) }
    press.table.selectRowIndexes([0, 1], byExtendingSelection: false)

    let shots = try press.table.realPress(onRow: 1)

    #expect(shots.filter(\.buttonIsDown).allSatisfy { $0.rows == [0, 1] })
    #expect(press.table.window?.firstResponder === press.table)
}

@MainActor @Test func aRealShiftPressInTheOtherPaneLeavesTheRowsToAppKit() async throws {
    let press = try await PressFixture()
    press.show()
    defer { press.fixture.window.orderOut(nil) }

    let shots = try press.table.realPress(onRow: 1, modifiers: .shift)

    #expect(shots.filter(\.buttonIsDown).isEmpty)
    #expect(press.table.window?.firstResponder === press.table)
}

// MARK: Keys while the sidebar has them

/// Focuses the sidebar from the focused pane, as View ▸ Focus Sidebar does, and returns its list.
@MainActor
private func keysToSidebar(in fixture: Fixture) throws -> NSOutlineView {
    try fixture.keyTable.run(WorkspaceCommands.focusSidebar.id)
    let outline = fixture.controller.sidebar.outlineView
    #expect(fixture.window.firstResponder === outline)
    return outline
}

/// The Edit menu item that sends `action`.
@MainActor
private func standardItem(_ action: Selector?, in menu: NSMenu) throws -> NSMenuItem {
    try #require(
        menu.items.lazy.compactMap(\.submenu).flatMap(\.items).first { $0.action == action })
}

/// Validates `item` where AppKit would, from the window's first responder, and sends it there.
@MainActor
private func choose(_ item: NSMenuItem, in window: NSWindow) throws -> NSResponder {
    let taker = try #require(try receiver(of: item, in: window))
    #expect(try #require(taker as? NSMenuItemValidation).validateMenuItem(item))
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: taker, from: item))
    return taker
}

/// Names the window's workspace "Alpha" and adds a second, "Beta", so the sidebar lists two rows
/// with Alpha selected.
@MainActor
private func addSidebarRows(to fixture: Fixture) throws {
    let other = Workspace(
        tab: Tab(
            pane: Pane(
                location: Location(path: "/root"),
                service: ListingService(lister: StubLister(Fixture.folders)) { "Test Disk" },
                systemActions: StubSystemActions(), settings: untouchedSettings())))
    fixture.controller.workspaces.add(other)
    let frame = Rect(x: 0, y: 0, width: 900, height: 600)
    try fixture.controller.workspaces.save(fixture.workspace, as: "Alpha", frame: frame)
    try fixture.controller.workspaces.save(other, as: "Beta", frame: frame)
}

@MainActor @Test func withTheKeysInTheSidebarPaneChordsActOnTheFocusedPane() async throws {
    let fixture = try await Fixture()
    let first = try #require(fixture.tab.panes[fixture.tab.layout.focused])
    let secondID = try fixture.splitRight()
    let second = try #require(fixture.tab.panes[secondID])
    await settle { second.state.isLoaded }
    let outline = try keysToSidebar(in: fixture)
    let system = try #require(second.systemActions as? StubSystemActions)

    // Selection: Command-A.
    outline.keyDown(with: try keyEvent("a", modifiers: .command))
    #expect(second.selection.contains(ExactName("a.txt")) && first.selection.isEmpty)
    // A file command: Option-Command-C, Copy Path.
    outline.keyDown(with: try keyEvent("c", characters: "ç", modifiers: [.option, .command]))
    #expect(system.copiedTexts.last?.contains("/root/a.txt") == true)
    // Navigation: Command-↑.
    outline.keyDown(with: try arrow(NSUpArrowFunctionKey, .command))
    #expect(second.location.path == "/" && first.location.path == "/root")
    // View mode: Command-3.
    outline.keyDown(with: try keyEvent("3", modifiers: .command))
    #expect(second.viewMode == .column && first.viewMode == .list)

    #expect(fixture.window.firstResponder === outline)
    #expect(fixture.tab.focusedPane === second)
}

@MainActor @Test func withTheKeysInTheSidebarWindowAndSplitChordsActOnTheFocusedPane()
    async throws
{
    let fixture = try await Fixture()
    let firstTab = fixture.tab
    let outline = try keysToSidebar(in: fixture)

    // Window: Command-T.
    outline.keyDown(with: try keyEvent("t", modifiers: .command))
    #expect(fixture.workspace.tabs.count == 2 && fixture.tab !== firstTab)
    // Split: Command-Shift-T.
    outline.keyDown(with: try keyEvent("T", modifiers: [.command, .shift]))
    #expect(fixture.tab.layout.panes.count == 2)
    #expect(fixture.window.firstResponder === outline)
    // Close Pane: Command-W, then the tab's last pane closes the tab.
    outline.keyDown(with: try keyEvent("w", modifiers: .command))
    outline.keyDown(with: try keyEvent("w", modifiers: .command))
    #expect(fixture.workspace.tabs.map(\.id) == [firstTab.id])

    #expect(fixture.window.firstResponder === outline)
}

@MainActor @Test func withTheKeysInTheSidebarAChordActsOnThePaneLeftWhenTheFocusedOneCloses()
    async throws
{
    let fixture = try await Fixture()
    let first = try #require(fixture.tab.panes[fixture.tab.layout.focused])
    _ = try fixture.splitRight()
    let outline = try keysToSidebar(in: fixture)

    outline.keyDown(with: try keyEvent("w", modifiers: .command))
    outline.keyDown(with: try arrow(NSUpArrowFunctionKey, .command))

    #expect(fixture.tab.focusedPane === first)
    #expect(first.location.path == "/")
    #expect(fixture.window.firstResponder === outline)
}

@MainActor @Test func theSidebarKeepsItsOwnKeys() async throws {
    let fixture = try await Fixture()
    KeyWindowStandIn.begin(fixture.window)
    defer { KeyWindowStandIn.end() }
    let pane = fixture.tab.focusedPane
    let paneTable = try fixture.keyTable
    // Rows to move to and type-select, so the list has no cause to beep.
    try addSidebarRows(to: fixture)
    let outline = try keysToSidebar(in: fixture)
    let before = pane.selection

    // ↓ and a letter move the list's selection, not the pane's, which has a.txt to type-select.
    outline.keyDown(with: try arrow(NSDownArrowFunctionKey, []))
    outline.keyDown(with: try keyEvent("a"))
    #expect(pane.selection == before)
    #expect(fixture.window.firstResponder === outline)

    // Tab moves the keys along the key view loop, to the pane.
    outline.keyDown(with: try keyEvent("\t"))
    #expect(fixture.window.firstResponder === paneTable)
}

@MainActor @Test func withTheKeysInTheSidebarThePanesMenuItemsAreOnAndActOnIt() async throws {
    let fixture = try await Fixture()
    let pane = fixture.tab.focusedPane
    let outline = try keysToSidebar(in: fixture)
    outline.keyDown(with: try arrow(NSUpArrowFunctionKey, .command))
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())

    // A command item: Back.
    _ = try choose(try #require(menuItem(NavigationCommands.back.id, in: menu)), in: fixture.window)
    #expect(pane.location.path == "/root")
    await settle { pane.state.isLoaded }

    // An Edit menu item: Select All, which the list would otherwise take for itself.
    let taker = try choose(
        try standardItem(MainMenuBuilder.selectAll.action, in: menu), in: fixture.window)
    #expect(taker !== outline)
    #expect(pane.selection.contains(ExactName("a.txt")))
    // The other Edit menu items that run commands reach the window, which validates them as the
    // pane's table does: off here, with no clipboard or undo history.
    let paneTable = try #require(fixture.controller.paneViewController.keyView as? ListingTableView)
    for action in [
        MainMenuBuilder.undo, MainMenuBuilder.redo, MainMenuBuilder.cut, MainMenuBuilder.copy,
        MainMenuBuilder.paste,
    ] {
        let item = try standardItem(action.action, in: menu)
        let taker = try #require(try receiver(of: item, in: fixture.window))
        #expect(taker === fixture.window || taker === fixture.controller, "\(action.title)")
        let validation = try #require(taker as? NSMenuItemValidation)
        #expect(validation.validateMenuItem(item) == paneTable.validateMenuItem(item))
    }

    // A size command with no key: Calculate All Sizes.
    _ = try choose(
        try #require(menuItem(SizeCommands.calculateAllSizes.id, in: menu)), in: fixture.window)
    #expect(pane.settings.folderSizes)

    // Quick Look previews from the list with the keys, so it is off here.
    let quickLook = try #require(menuItem(ViewCommands.toggleQuickLook.id, in: menu))
    #expect(!fixture.controller.validateMenuItem(quickLook))

    #expect(fixture.window.firstResponder === outline)
}

/// The window passes the sidebar only the chords a pane command takes. Option-Q is no command's,
/// so the list keeps it, as before; the list's own handling of it plays the alert sound, which a
/// test can't silence, so this asks the window directly.
@MainActor @Test func aChordNoPaneCommandTakesStaysWithTheSidebar() async throws {
    let fixture = try await Fixture()
    let paneTable = try fixture.keyTable
    var paneBeeps = 0
    paneTable.beep = { paneBeeps += 1 }
    let outline = try #require(try keysToSidebar(in: fixture) as? SidebarOutline)

    #expect(!outline.passKey(try keyEvent("q", characters: "œ", modifiers: .option)))
    #expect(outline.passKey(try keyEvent("t", modifiers: .command)))

    #expect(paneBeeps == 0)
    #expect(fixture.workspace.tabs.count == 2)
    #expect(fixture.window.firstResponder === outline)
}

private typealias SidebarOutline = WorkspaceSidebarViewController.SidebarOutlineView

@MainActor @Test func withTheKeysInTheFilterFieldOnlyTheWindowCommandsReachThePane() async throws {
    let fixture = try await Fixture()
    let pane = fixture.tab.focusedPane
    try fixture.press(try keyEvent("f", modifiers: .command))
    let editor = try #require(fixture.window.firstResponder as? NSTextView)
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())

    // The Edit menu's items stay the field's.
    for action in MainMenuBuilder.actionsRunningCommands {
        let item = try standardItem(action.action, in: menu)
        #expect(try receiver(of: item, in: fixture.window) !== fixture.controller)
        #expect(!fixture.controller.validateMenuItem(item), "\(action.title)")
    }
    // A pane command's item is off; a window command's is on.
    let back = try #require(menuItem(NavigationCommands.back.id, in: menu))
    let newTab = try #require(menuItem(WindowCommands.newTab.id, in: menu))
    #expect(!fixture.controller.validateMenuItem(back))
    #expect(fixture.controller.validateMenuItem(newTab))
    // An Option chord types its character.
    editor.keyDown(with: try keyEvent("c", characters: "ç", modifiers: .option))
    #expect(editor.string == "ç")
    #expect(pane.selection.isEmpty)
}

@MainActor @Test func cmd0InTheSidebarGivesTheKeysBackAndCmdSIsOnThere() async throws {
    let fixture = try await Fixture()
    let paneTable = try fixture.keyTable
    let outline = try keysToSidebar(in: fixture)
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())
    let save = try #require(menuItem(WorkspaceCommands.save.id, in: menu))

    #expect(fixture.controller.validateMenuItem(save))

    outline.keyDown(with: try keyEvent("0", modifiers: .command))

    #expect(fixture.window.firstResponder === paneTable)
    #expect(fixture.controller.showsSidebar)
}

/// Whether `id`'s pane is the only one ringed, or with `id` nil, whether none is.
@MainActor
private func ringed(_ id: PaneID?, in fixture: Fixture) throws -> Bool {
    try fixture.tab.layout.panes.allSatisfy {
        try fixture.paneController($0).showsFocus == ($0 == id)
    }
}

/// Whether the status bar's path, the focused pane's, is emphasized with `id` the focused pane,
/// or with `id` nil, whether it isn't emphasized.
@MainActor
private func emphasizesPath(_ id: PaneID?, in fixture: Fixture) throws -> Bool {
    let bar = fixture.controller.statusBar.pathBar
    guard let id else {
        return !bar.isEmphasized
            && bar.segments.allSatisfy { $0.contentTintColor == .secondaryLabelColor }
    }
    return bar.isEmphasized && fixture.tab.layout.focused == id
        && bar.segments.allSatisfy { $0.contentTintColor == .labelColor }
}

/// The status bar's path, the focused pane's, is emphasized, alone or in a split, with the keys
/// in the sidebar too, and moves with the focus; a window that isn't key emphasizes none
/// (docs/decisions/0026-path-bar.md, docs/decisions/0144-path-in-the-status-bar.md).
@MainActor @Test func theFocusedPanesPathBarIsEmphasizedWhileTheWindowIsKey() async throws {
    let fixture = try await Fixture()
    let only = fixture.tab.layout.focused
    #expect(try emphasizesPath(only, in: fixture))

    let (left, right) = try twoPanes(.horizontal, in: fixture)
    #expect(left == only)
    #expect(try emphasizesPath(left, in: fixture))

    #expect(fixture.window.makeFirstResponder(try fixture.paneController(right).keyView))
    #expect(try emphasizesPath(right, in: fixture))

    _ = try keysToSidebar(in: fixture)
    #expect(try emphasizesPath(right, in: fixture))

    fixture.controller.windowDidResignKey(
        Notification(name: NSWindow.didResignKeyNotification, object: fixture.window))
    #expect(try emphasizesPath(nil, in: fixture))
    fixture.controller.windowDidBecomeKey(
        Notification(name: NSWindow.didBecomeKeyNotification, object: fixture.window))
    #expect(try emphasizesPath(right, in: fixture))

    #expect(fixture.window.makeFirstResponder(try fixture.paneController(right).keyView))
    try fixture.press(try keyEvent("w", modifiers: .command))
    #expect(fixture.tab.layout.panes == [left])
    #expect(try emphasizesPath(left, in: fixture))
}

/// The focused pane's path bar stays emphasized while the window is main but not key, as under
/// the palette it opened, and goes unemphasized once it isn't main either, as when another
/// window or app comes forward (docs/decisions/0026-path-bar.md).
@MainActor @Test func theFocusedPanesPathBarStaysEmphasizedUnderThePalette() async throws {
    let fixture = try await Fixture()
    let focused = fixture.tab.layout.focused
    fixture.controller.windowDidBecomeMain(
        Notification(name: NSWindow.didBecomeMainNotification, object: fixture.window))
    fixture.controller.windowDidBecomeKey(
        Notification(name: NSWindow.didBecomeKeyNotification, object: fixture.window))
    #expect(try emphasizesPath(focused, in: fixture))

    // The palette's panel takes the keys and leaves the window main.
    fixture.controller.showPalette()
    #expect(fixture.controller.palette != nil)
    fixture.controller.windowDidResignKey(
        Notification(name: NSWindow.didResignKeyNotification, object: fixture.window))
    #expect(try emphasizesPath(focused, in: fixture))

    // Another window becomes key and main.
    fixture.controller.windowDidResignMain(
        Notification(name: NSWindow.didResignMainNotification, object: fixture.window))
    #expect(try emphasizesPath(nil, in: fixture))
}

/// Splits the window's pane in two along `axis` and returns the first pane and the second, with
/// the first focused and its table the window's first responder.
@MainActor
private func twoPanes(_ axis: Axis, in fixture: Fixture) throws -> (PaneID, PaneID) {
    let first = fixture.tab.layout.focused
    switch axis {
    case .horizontal: try fixture.press(try keyEvent("T", modifiers: [.command, .shift]))
    case .vertical:
        try fixture.press(try keyEvent("T", characters: "ˇ", modifiers: [.option, .shift]))
    }
    let second = try #require(fixture.tab.layout.panes.first { $0 != first })
    #expect(fixture.window.makeFirstResponder(try fixture.paneController(first).keyView))
    return (first, second)
}

@MainActor @Test func withTheKeysInTheSidebarNoPaneIsRingedAndEscRingsTheFocusedOneAgain()
    async throws
{
    let fixture = try await Fixture()
    let (left, _) = try twoPanes(.horizontal, in: fixture)
    #expect(try ringed(left, in: fixture))

    let outline = try keysToSidebar(in: fixture)

    #expect(try ringed(nil, in: fixture))
    #expect(fixture.tab.layout.focused == left)

    outline.keyDown(with: try keyEvent("\u{1B}"))

    #expect(fixture.window.firstResponder === (try fixture.paneController(left).keyView))
    #expect(try ringed(left, in: fixture))
}

/// The ring stays off while a command that redraws the window runs from the sidebar.
@MainActor @Test func aCommandFromTheSidebarThatKeepsTheKeysThereLeavesNoPaneRinged() async throws {
    let fixture = try await Fixture()
    _ = try twoPanes(.horizontal, in: fixture)
    let outline = try keysToSidebar(in: fixture)

    outline.keyDown(with: try keyEvent("T", modifiers: [.command, .shift]))

    #expect(fixture.tab.layout.panes.count == 3)
    #expect(fixture.window.firstResponder === outline)
    #expect(try ringed(nil, in: fixture))
}

@MainActor @Test func tabFromTheSidebarGivesTheFocusedPaneTheKeysAndTheRing() async throws {
    let fixture = try await Fixture()
    KeyWindowStandIn.begin(fixture.window)
    defer { KeyWindowStandIn.end() }
    // The first pane has the focus, not the one the split added.
    let (left, _) = try twoPanes(.horizontal, in: fixture)
    let outline = try keysToSidebar(in: fixture)
    #expect(try ringed(nil, in: fixture))

    outline.keyDown(with: try keyEvent("\t"))

    #expect(fixture.window.firstResponder === (try fixture.paneController(left).keyView))
    #expect(try ringed(left, in: fixture))
}

/// Each Focus Pane chord pressed in the sidebar focuses the pane that way and gives it the keys.
@MainActor @Test(arguments: Direction.allCases)
func aFocusPaneChordFromTheSidebarGivesThePaneItFocusesTheKeys(_ direction: Direction)
    async throws
{
    let fixture = try await Fixture()
    let (first, second) = try twoPanes(direction.axis, in: fixture)
    let (from, to) = direction == .left || direction == .up ? (second, first) : (first, second)
    #expect(fixture.window.makeFirstResponder(try fixture.paneController(from).keyView))
    let outline = try keysToSidebar(in: fixture)
    let code =
        switch direction {
        case .left: NSLeftArrowFunctionKey
        case .right: NSRightArrowFunctionKey
        case .up: NSUpArrowFunctionKey
        case .down: NSDownArrowFunctionKey
        }

    outline.keyDown(with: try arrow(code, [.command, .option, .shift]))

    #expect(fixture.tab.layout.focused == to)
    #expect(fixture.window.firstResponder === (try fixture.paneController(to).keyView))
    #expect(try ringed(to, in: fixture))
}

@MainActor @Test func focusOtherPaneFromTheMenuWithTheKeysInTheSidebarGivesThatPaneTheKeys()
    async throws
{
    let fixture = try await Fixture()
    let (_, right) = try twoPanes(.horizontal, in: fixture)
    _ = try keysToSidebar(in: fixture)
    let menu = try MainMenuBuilder.build(appName: "Searcher", registry: AppCommands.registry())

    _ = try choose(
        try #require(menuItem(DualPaneCommands.focusOtherPane.id, in: menu)), in: fixture.window)

    #expect(fixture.tab.layout.focused == right)
    #expect(fixture.window.firstResponder === (try fixture.paneController(right).keyView))
    #expect(try ringed(right, in: fixture))
}

@MainActor @Test func focusOtherPaneFromThePaletteOverTheSidebarGivesThatPaneTheKeys() async throws
{
    let fixture = try await Fixture()
    let (_, right) = try twoPanes(.horizontal, in: fixture)
    _ = try keysToSidebar(in: fixture)
    fixture.controller.showPalette()

    let editor = try await typeInPalette(DualPaneCommands.focusOtherPane.title, in: fixture)
    #expect(try paletteTitles(in: fixture).first == DualPaneCommands.focusOtherPane.title)
    editor.keyDown(with: try keyEvent("\r"))

    #expect(fixture.tab.layout.focused == right)
    #expect(fixture.window.firstResponder === (try fixture.paneController(right).keyView))
    #expect(try ringed(right, in: fixture))
    #expect(try emphasizesPath(right, in: fixture))
}

/// Cmd-U pressed in the sidebar gives the keys back to the pane they left, with its selection,
/// and that pane takes the focus (docs/decisions/0112-position-history.md).
@MainActor @Test func commandUFromTheSidebarGivesThePaneItRestoresTheKeys() async throws {
    let fixture = try await Fixture()
    let (left, right) = try twoPanes(.horizontal, in: fixture)
    let leftPane = try #require(fixture.tab.panes[left])
    leftPane.select(Selection([ExactName("docs")], cursor: ExactName("docs")))
    leftPane.select(Selection([ExactName("a.txt")], cursor: ExactName("a.txt")))
    #expect(fixture.window.makeFirstResponder(try fixture.paneController(right).keyView))
    #expect(fixture.tab.layout.focused == right)
    let outline = try keysToSidebar(in: fixture)

    outline.keyDown(with: try keyEvent("u", modifiers: .command))

    #expect(fixture.tab.layout.focused == left)
    #expect(leftPane.selection.cursor == ExactName("a.txt"))
    #expect(fixture.window.firstResponder === (try fixture.paneController(left).keyView))
    #expect(try ringed(left, in: fixture))
    #expect(try emphasizesPath(left, in: fixture))
}

// MARK: A press anywhere in a pane focuses it

extension PressFixture {
    /// Puts the left pane in column mode with `a.txt` selected, so its preview shows, in a window
    /// that is shown. Returns the left pane's controller.
    func showPreviewInLeftPane() async throws -> PaneViewController {
        let controller = try fixture.paneController(fixture.tab.layout.panes[0])
        // The preview shows once its info is read, not once `ColumnTrail.previewHold` of real
        // time has passed, which a loaded machine can spend before the read lands.
        leftPane.previewHoldClock = ManualClock()
        leftPane.setViewMode(.column)
        let trail = try #require(leftPane.columnTrail)
        await settle { trail.focused.pane.state.isLoaded }
        trail.focused.pane.select(Selection([ExactName("a.txt")], cursor: ExactName("a.txt")))
        await settle {
            trail.shownPreview != nil && trail.shownPreview == trail.preview
                && controller.columnViewController.previewView?.isHidden == false
        }
        show()
        fixture.window.contentView?.layoutSubtreeIfNeeded()
        // The pane is narrower than its columns: scroll the preview into view.
        let scroll = try #require(controller.columnViewController.view as? NSScrollView)
        let preview = try #require(controller.columnViewController.previewView)
        ColumnViewController.moveClip(
            scroll.contentView, toX: max(preview.frame.maxX - scroll.contentView.bounds.width, 0),
            animated: false)
        return controller
    }

    /// Gives the right pane the focus again, after a press focused the left.
    func focusRightPane() throws {
        fixture.tab.focus(fixture.tab.layout.panes[1])
        let right = try fixture.paneController(fixture.tab.layout.panes[1])
        #expect(fixture.window.makeFirstResponder(right.keyView))
        #expect(rightPane.isFocused && !leftPane.isFocused)
    }

    /// The middle of the part of `view` that `container` shows, in `container`'s coordinates:
    /// a pane is narrower than its columns, so the middle of a view may lie outside it.
    func shownCenter(of view: NSView, in container: NSView) -> NSPoint {
        let shown = container.convert(view.bounds, from: view).intersection(container.bounds)
        return NSPoint(x: shown.midX, y: shown.midY)
    }

    /// A press at `point`, in `view`'s coordinates, sent to the view hit there, as
    /// `NSWindow.sendEvent` does, with its mouse up queued first so any tracking ends at once.
    /// `selectsText` says the press lands on selectable text, a text field, which takes a press
    /// only through the window (`sendThroughTheQueue`), so it goes that way.
    /// The up is stamped 50 ms after the down, as a real click's is. What matters is that it is
    /// not 0: `NSTextView` takes the up before its tracking starts when the press lands in the
    /// field's selection, as on a value no wider than its text, and an up with a zero timestamp
    /// hangs the press (0090-preview-column.md).
    func press(at point: NSPoint, in view: NSView, selectsText: Bool = false) throws {
        let window = fixture.window
        let location = view.convert(point, to: nil)
        let now = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try mouseEvent(
                type, at: location, in: window,
                timestamp: type == .leftMouseUp ? now + 0.05 : now)
        }
        let content = try #require(window.contentView)
        let frameView = try #require(content.superview)
        let hit = try #require(content.hitTest(frameView.convert(location, from: nil)))
        if selectsText {
            try #require(hit is NSTextField, "the press hits \(hit), not selectable text")
            try sendThroughTheQueue(
                try event(.leftMouseDown), releasedBy: try event(.leftMouseUp))
            return
        }
        nonisolated(unsafe) let down = try event(.leftMouseDown)
        try performRealPress(releasedBy: try event(.leftMouseUp)) {
            hit.mouseDown(with: down)
        }
    }
}

@MainActor @Test func aPressOnThePreviewsEmptySpaceFocusesItsPaneAndKeepsTheFocusedColumn()
    async throws
{
    let press = try await PressFixture()
    defer { press.fixture.window.orderOut(nil) }
    let controller = try await press.showPreviewInLeftPane()
    try press.focusRightPane()
    let preview = try #require(controller.columnViewController.previewView)
    let focusedColumn = try #require(controller.columnViewController.focusedController).tableView
    let before = press.leftPane.columnTrail?.focusedIndex
    let rowsBefore = focusedColumn.selectedRowIndexes
    #expect(!rowsBefore.isEmpty)

    // Below the fields, at the right of the part of the preview the pane shows.
    let container = controller.view
    let shown = container.convert(preview.bounds, from: preview).intersection(container.bounds)
    try press.press(
        at: NSPoint(x: shown.maxX - 4, y: shown.minY + PathBarView.height + 10), in: container)

    #expect(press.leftPane.isFocused && !press.rightPane.isFocused)
    #expect(press.fixture.window.firstResponder === focusedColumn)
    #expect(press.leftPane.columnTrail?.focusedIndex == before)
    #expect(focusedColumn.selectedRowIndexes == rowsBefore)
}

/// Dylan: "the text in finder's preview is selectable - ours should be too." The name, the kind
/// line and the Information values select their text on a press, as Finder's do, and
/// can't be edited; the press takes the keys into the text and focuses its pane. A press on the
/// image or a title, which aren't selectable, gives the focused column the keys.
@MainActor @Test func aPressOnEveryFieldOfThePreviewFocusesItsPane() async throws {
    let press = try await PressFixture()
    defer { press.fixture.window.orderOut(nil) }
    let controller = try await press.showPreviewInLeftPane()
    let preview = try #require(controller.columnViewController.previewView)
    let container = controller.view
    let selectable = [preview.nameField, preview.summaryField] + preview.rows.map(\.value)
    let plain: [NSView] = [preview.iconView] + preview.rows.map(\.titleField)
    for field in selectable {
        #expect(field.isSelectable && !field.isEditable, "\(field.stringValue)")
    }
    for title in preview.rows.map(\.titleField) {
        #expect(!title.isSelectable, "\(title.stringValue)")
    }

    // A value no wider than its text, which a press stamped like its down hung on.
    preview.lastOpenedField.stringValue = ColumnPreviewView.noDate
    container.layoutSubtreeIfNeeded()
    #expect(preview.lastOpenedField.frame.width < 20)

    for field in plain {
        try press.focusRightPane()

        try press.press(at: press.shownCenter(of: field, in: container), in: container)

        #expect(press.leftPane.isFocused, "a press on \(type(of: field)) at \(field.frame)")
        #expect(press.fixture.window.firstResponder === controller.keyView, "\(field)")
    }
    for field in selectable where !field.stringValue.isEmpty {
        try press.focusRightPane()

        try press.press(
            at: press.shownCenter(of: field, in: container), in: container, selectsText: true)

        #expect(press.leftPane.isFocused, "a press on \(field.stringValue)")
        #expect(field.currentEditor() != nil, "\(field.stringValue)")
        #expect(press.fixture.window.firstResponder === field.currentEditor())
    }
}

/// Text selected in the preview has the keys; a press on the preview's empty space gives them
/// back to the focused column, and ↓ moves its selection again.
@MainActor @Test func aPressPastThePreviewsTextGivesTheColumnItsArrowsBack() async throws {
    let press = try await PressFixture()
    defer { press.fixture.window.orderOut(nil) }
    let controller = try await press.showPreviewInLeftPane()
    let preview = try #require(controller.columnViewController.previewView)
    let container = controller.view
    let column = try #require(controller.columnViewController.focusedController)
    try press.press(
        at: press.shownCenter(of: preview.nameField, in: container), in: container,
        selectsText: true)
    #expect(preview.nameField.currentEditor() != nil)

    let shown = container.convert(preview.bounds, from: preview).intersection(container.bounds)
    try press.press(
        at: NSPoint(x: shown.maxX - 4, y: shown.minY + PathBarView.height + 10), in: container)

    #expect(press.fixture.window.firstResponder === column.tableView)
    #expect(preview.nameField.currentEditor() == nil)
    column.tableView.keyDown(with: try arrow(NSDownArrowFunctionKey, []))
    #expect(column.pane.selection.cursor == ExactName("docs"))
}

extension PressFixture {
    /// Selects the left pane's preview name's text with a press, so its field editor has the
    /// keys, and returns the editor and the focused column.
    func selectPreviewText(
        in controller: PaneViewController
    ) throws -> (NSTextView, ListingViewController) {
        let preview = try #require(controller.columnViewController.previewView)
        let column = try #require(controller.columnViewController.focusedController)
        try press(
            at: shownCenter(of: preview.nameField, in: controller.view), in: controller.view,
            selectsText: true)
        let editor = try #require(fixture.window.firstResponder as? NSTextView)
        #expect(editor === preview.nameField.currentEditor())
        return (editor, column)
    }
}

/// Text selected in the preview has the keys, but Esc, Tab and Shift-Tab give them back to the
/// focused column, leaving its selection as it was.
@MainActor @Test func escAndTabInThePreviewsTextGiveTheColumnItsKeys() async throws {
    let press = try await PressFixture()
    defer { press.fixture.window.orderOut(nil) }
    let controller = try await press.showPreviewInLeftPane()
    let keys: [(String, NSEvent)] = [
        ("Esc", try keyEvent("\u{1B}")), ("Tab", try keyEvent("\t")),
        ("Shift-Tab", try keyEvent("\u{19}", modifiers: .shift)),
    ]

    for (name, key) in keys {
        let (editor, column) = try press.selectPreviewText(in: controller)

        editor.keyDown(with: key)

        #expect(press.fixture.window.firstResponder === column.tableView, "\(name)")
        #expect(column.pane.selection.cursor == ExactName("a.txt"), "\(name)")
    }
}

/// ↓ in the preview's text gives the focused column the keys and moves its selection, as ↓
/// there does; Shift-↓ extends the text's selection and keeps the keys in the text, and the
/// selected text can be copied.
@MainActor @Test func arrowsInThePreviewsTextMoveTheColumnsSelection() async throws {
    let press = try await PressFixture()
    defer { press.fixture.window.orderOut(nil) }
    let controller = try await press.showPreviewInLeftPane()
    let (editor, column) = try press.selectPreviewText(in: controller)

    editor.keyDown(with: try arrow(NSDownArrowFunctionKey, .shift))
    #expect(press.fixture.window.firstResponder === editor)
    editor.selectAll(nil)
    #expect(
        editor.attributedSubstring(forProposedRange: editor.selectedRange(), actualRange: nil)?
            .string == "a.txt")
    // Cmd-C's Copy reaches the text that has the keys, which takes it; the window controller
    // leaves it alone.
    let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    #expect(editor.validateMenuItem(copy))
    #expect(!press.fixture.controller.validateMenuItem(copy))

    editor.keyDown(with: try arrow(NSDownArrowFunctionKey, []))

    #expect(press.fixture.window.firstResponder === column.tableView)
    #expect(column.pane.selection.cursor == ExactName("docs"))
}

@MainActor @Test func aPressInAColumnViewsGapsAndBarsFocusesItsPane() async throws {
    let press = try await PressFixture()
    defer { press.fixture.window.orderOut(nil) }
    let controller = try await press.showPreviewInLeftPane()
    let container = controller.view
    let table = try #require(controller.columnViewController.focusedController).tableView
    let belowRows = press.shownCenter(of: table, in: container)
    #expect(table.row(at: table.convert(belowRows, from: container)) == -1)
    let spots: [(String, NSPoint)] = [
        ("the empty area below a column's rows", belowRows)
    ]

    for (name, point) in spots {
        try press.focusRightPane()
        try press.press(at: point, in: container)
        #expect(press.leftPane.isFocused, "a press on \(name)")
        #expect(press.fixture.window.firstResponder === controller.keyView, "\(name)")
    }
}

/// A press on an unfocused pane's status badge, shown while its folder is slow, focuses that
/// pane and gives its table the keys, as a press on the path bar's row did
/// (docs/decisions/0144-path-in-the-status-bar.md).
@MainActor @Test func aPressOnAnUnfocusedPanesStatusBadgeFocusesIt() async throws {
    let lister = GatedLister([
        "/root": .batches([Fixture.folders["/root"] ?? []]),
        "/root/docs": .blockForever,
    ])
    lister.release("/root")
    let clock = ManualClock()
    let press = try await PressFixture(lister: lister, clock: clock)
    defer { press.fixture.window.orderOut(nil) }
    let controller = try press.fixture.paneController(press.fixture.tab.layout.panes[0])
    #expect(controller.pane === press.leftPane)
    let sleeps = clock.waitingSleeps
    press.leftPane.navigate(to: Location(path: "/root/docs"))
    #expect(await lister.waitForCall("/root/docs"))
    await settle { clock.waitingSleeps > sleeps }
    clock.advance(by: LoadTimeouts.slow)
    await settle {
        if case .slow = press.leftPane.state { true } else { false }
    }
    let badge = controller.statusBadge
    await settle { !badge.isHidden }
    #expect(!press.leftPane.isFocused)
    press.show()

    try press.press(at: NSPoint(x: badge.bounds.midX, y: badge.bounds.midY), in: badge)

    #expect(press.leftPane.isFocused && !press.rightPane.isFocused)
    #expect(press.fixture.window.firstResponder === controller.keyView)
}

/// While the focused pane has no path yet, as a pane a split just made in column view, whose
/// columns are still listing, the status bar keeps the path it showed and its clicks still act
/// on the pane whose path that is: the click navigates that pane and gives it the focus, and the
/// new pane is left as it was (docs/decisions/0144-path-in-the-status-bar.md).
@MainActor @Test func aPathClickBeforeTheFocusedPanesFirstRowsActsOnThePaneItShows()
    async throws
{
    let lister = GatedLister(Fixture.folders.mapValues { .batches([$0]) })
    for path in Fixture.folders.keys { lister.release(path) }
    let fixture = try await Fixture(lister: lister)
    let left = fixture.tab.focusedPane
    try fixture.press(try keyEvent("3", modifiers: .command))
    let path = fixture.controller.statusBar.pathBar
    await settle {
        path.location == Location(path: "/root")
            && left.columnTrail?.columns.allSatisfy { $0.pane.state.isLoaded } == true
    }
    for path in Fixture.folders.keys { lister.hold(path) }

    let right = try fixture.splitRight()

    let rightPane = try #require(fixture.tab.panes[right])
    #expect(fixture.tab.focusedPane === rightPane)
    #expect(try fixture.paneController(right).path == nil)
    #expect(path.location == Location(path: "/root"))
    #expect(path.segments.map(\.title) == ["Test Disk", "root"])

    // The volume, then `root`.
    path.segments[0].performClick(nil)

    #expect(left.columnTrail?.focused.pane.location == Location(path: "/"))
    #expect(fixture.tab.focusedPane === left)
    #expect(rightPane.location == Location(path: "/root"))
    for path in Fixture.folders.keys { lister.release(path) }
}

/// A path bar segment held down with a real press draws the pressed fill behind it, and the
/// hover fill again once the button is up with the mouse still over it
/// (docs/decisions/0110-interaction-states.md).
@MainActor @Test func aHeldPathBarSegmentShowsThePressedFillUntilTheMouseUp() async throws {
    let press = try await PressFixture()
    press.show()
    defer { press.fixture.window.orderOut(nil) }
    let window = press.fixture.window
    let bar = press.fixture.controller.statusBar.pathBar
    let segment = try #require(bar.segments.last)
    let point = bar.convert(NSPoint(x: segment.frame.midX, y: segment.frame.midY), to: nil)
    let content = try #require(window.contentView)
    #expect(content.hitTest(try #require(content.superview).convert(point, from: nil)) === segment)
    let now = ProcessInfo.processInfo.systemUptime
    func event(_ type: NSEvent.EventType, at time: Double = 0) throws -> NSEvent {
        try mouseEvent(
            type, at: point, in: window, timestamp: time,
            clickCount: type == .mouseMoved ? 0 : 1)
    }
    #expect(bar.highlightFill == nil)
    bar.mouseMoved(with: try event(.mouseMoved))
    #expect(bar.highlightFill == HoverButton.hoverFill)
    var held: (fill: NSColor?, frame: NSRect?)?

    try sendThroughTheQueue(
        try event(.leftMouseDown, at: now), releasedBy: try event(.leftMouseUp, at: now + 0.05),
        whileDown: { held = (bar.highlightFill, bar.highlightFrame) })

    let shot = try #require(held)
    #expect(shot.fill == HoverButton.pressedFill)
    #expect(shot.frame == segment.frame.insetBy(dx: 0, dy: -2))
    #expect(bar.highlightFill == HoverButton.hoverFill)
}

/// A regression guard: a list's table already took this press, and must keep taking it.
@MainActor @Test func aPressBelowTheRowsOfAListFocusesItsPane() async throws {
    let press = try await PressFixture()
    press.show()
    defer { press.fixture.window.orderOut(nil) }

    try press.press(at: NSPoint(x: 20, y: press.table.bounds.maxY - 1), in: press.table)

    #expect(press.isFocusedWithKeys)
}

// MARK: A press that moves the keys is one selection step

extension PressFixture {
    /// A press on `row` of `table`, sent to the table itself, as `NSWindow.sendEvent` sends a
    /// press there, with its mouse up queued first so the tracking ends at once. The row needn't
    /// be scrolled into the pane's view.
    func press(row: Int, of table: ListingTableView) throws {
        let location = table.convert(NSPoint(x: 10, y: table.rect(ofRow: row).midY), to: nil)
        let now = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try mouseEvent(
                type, at: location, in: fixture.window,
                timestamp: type == .leftMouseUp ? now + 0.05 : now)
        }
        nonisolated(unsafe) let down = try event(.leftMouseDown)
        try performRealPress(releasedBy: try event(.leftMouseUp)) {
            table.mouseDown(with: down)
        }
    }
}

/// A press on a row of the other pane moves the keys there and selects the row, one step of the
/// selection history: Cmd-U gives the keys back to the pane they left, with its selection
/// (docs/decisions/0112-position-history.md).
@MainActor @Test func aPressInTheOtherPaneIsOneSelectionStep() async throws {
    let press = try await PressFixture()
    press.show()
    defer { press.fixture.window.orderOut(nil) }
    let tab = press.fixture.tab
    press.rightPane.select(Selection([ExactName("a.txt")], cursor: ExactName("a.txt")))
    tab.selectionHistory = SelectionHistory()

    try press.press(row: 1, of: press.table)

    #expect(press.isFocusedWithKeys)
    #expect(press.leftPane.selection.cursor == ExactName("docs"))
    tab.undoSelection()
    #expect(press.rightPane.isFocused && !press.leftPane.isFocused)
    #expect(press.rightPane.selection.cursor == ExactName("a.txt"))
    #expect(press.leftPane.selection.cursor == ExactName("docs"))
    #expect(!tab.canUndoSelection)
}

/// A press on a row of another column moves the keys there and selects the row, closing the
/// column the keys were in, one step of the selection history: Cmd-U opens that column again
/// and gives it the keys back, with its selection (docs/decisions/0112-position-history.md).
@MainActor @Test func aPressInAnotherColumnIsOneSelectionStep() async throws {
    let press = try await PressFixture()
    let tab = press.fixture.tab
    let left = tab.layout.panes[0]
    let controller = try press.fixture.paneController(left)
    press.leftPane.setViewMode(.column)
    let trail = try #require(press.leftPane.columnTrail)
    await settle { trail.columns.allSatisfy { $0.pane.state.isLoaded } }
    let root = trail.focused
    #expect(root.pane.location == Location(path: "/root"))
    root.pane.select(Selection([ExactName("docs")], cursor: ExactName("docs")))
    await settle { trail.columns.count == 3 && trail.columns[2].pane.state.isLoaded }
    trail.moveRight()
    #expect(trail.focused.pane.selection.cursor == ExactName("inside.txt"))
    // Room for every column and the preview in the left pane, so moving the keys to the
    // pressed column scrolls nothing out from under the press.
    press.fixture.window.setContentSize(
        NSSize(width: Settings.defaultColumnWidth * 12, height: 600))
    press.show()
    defer { press.fixture.window.orderOut(nil) }
    press.fixture.window.contentView?.layoutSubtreeIfNeeded()
    #expect(press.fixture.window.makeFirstResponder(controller.keyView))
    #expect(tab.layout.focused == left)
    tab.selectionHistory = SelectionHistory()
    let rootTable = try #require(
        controller.columnViewController.columnControllers.first { $0.pane === root.pane }
    )
    .tableView

    try press.press(row: 0, of: rootTable)

    #expect(trail.focused === root)
    #expect(root.pane.selection.cursor == ExactName("a.txt"))
    #expect(trail.columns.count == 2)
    tab.undoSelection()
    // The trail starts again at the closed column's folder, keeping the columns above it.
    let restarted = try #require(press.leftPane.columnTrail)
    #expect(restarted.columns.map(\.pane.location.path) == ["/", "/root", "/root/docs"])
    #expect(restarted.columns[1] === root)
    #expect(restarted.focusedIndex == 2)
    await settle {
        restarted.focused.pane.state.isLoaded && restarted.focused.pane.selection.isSettled
    }
    #expect(restarted.focused.pane.selection.cursor == ExactName("inside.txt"))
    #expect(!tab.canUndoSelection)
}

/// A press in the margin under a list's rows, where the table doesn't reach, goes to the table
/// as a press on the space below the rows, and its pane takes the focus.
@MainActor @Test func aPressInTheMarginUnderAListsRowsGoesToItsTable() async throws {
    let press = try await PressFixture()
    press.show()
    defer { press.fixture.window.orderOut(nil) }
    let scrollView = try #require(press.table.enclosingScrollView)
    // Just above the list's bottom edge.
    let margin = NSPoint(x: 20, y: scrollView.contentView.frame.maxY - 2)
    #expect(press.table.row(at: press.table.convert(margin, from: scrollView)) == -1)
    let presses = press.table.pressCount

    try press.press(at: margin, in: scrollView)

    #expect(press.table.pressCount > presses)
    #expect(press.isFocusedWithKeys)
}

/// Text selected in the preview has the keys; switching the pane to list view moves them to the
/// list's table, as after any switch of view mode (0046), not into a field editor that is gone.
@MainActor @Test func switchingToListViewMovesTheKeysFromThePreviewsTextToTheList() async throws {
    let press = try await PressFixture()
    defer { press.fixture.window.orderOut(nil) }
    let controller = try await press.showPreviewInLeftPane()
    let (editor, _) = try press.selectPreviewText(in: controller)
    #expect(press.fixture.window.firstResponder === editor)

    controller.pane.setViewMode(.list)

    #expect(press.fixture.window.firstResponder === controller.keyView)
    #expect(
        controller.listingViewController.tableView.window?.firstResponder === controller.keyView)
}

@MainActor @Test func aVolumeOpenedFromTheSidebarShowsInTheFocusedPane() async throws {
    let fixture = try await Fixture()

    fixture.controller.sidebar.openLocation(Location(path: "/root/docs"))

    #expect(fixture.tab.focusedPane.location.path == "/root/docs")
    await settle { fixture.tab.focusedPane.state.isLoaded }
}

/// A window whose sidebar lists HAL9000 for its shares `main` and `music`, with its one pane at
/// `/root` in `viewMode`, its rows drawn with `iconCache`: by default the app's own, which reads
/// the share icon from CoreTypes (0114-server-location.md).
@MainActor
private func serverWindow(
    viewMode: ViewMode, iconCache: TypeIconCache = .shared
) async throws -> (BrowserWindowController, Pane) {
    let settings = untouchedSettings()
    let shares = ["main", "music"].map { name in
        SidebarVolume(
            mountPoint: "/Volumes/\(name)", name: name, kind: .network, server: testServer)
    }
    let volumes = StubSidebarVolumes(shares).list()
    let service = ListingService(
        lister: StubLister(
            Fixture.folders.merging([
                "/Volumes/main": [file("n.txt")], "/Volumes/music": [file("m.txt")],
            ]) { $1 }),
        mounts: StubMounts([mountedShare("main"), mountedShare("music")]).table())
    let workspaces = WorkspaceList()
    let workspace = Workspace(
        tab: Tab(
            pane: Pane(
                location: Location(path: "/root"), service: service,
                systemActions: StubSystemActions(), settings: settings)))
    workspaces.add(workspace)
    let controller = BrowserWindowController(
        workspace: workspace, workspaces: workspaces, favorites: Favorites(settings: settings),
        volumes: volumes, settings: settings,
        takePaneController: { _, pane in
            PaneViewController(
                pane: pane, iconCache: iconCache, formatter: .init(),
                tableView: ListingTableView(), monitorsFolders: true)
        })
    let window = try #require(controller.window)
    window.contentView?.layoutSubtreeIfNeeded()
    let pane = controller.workspace.selectedTab.focusedPane
    pane.setViewMode(viewMode)
    await settle { listed(pane) && volumes.volumes.count == 2 }
    return (controller, pane)
}

/// Whether every column of `pane`, or its list, shows its listing.
@MainActor
private func listed(_ pane: Pane) -> Bool {
    guard let trail = pane.columnTrail else { return pane.state.isLoaded }
    return trail.columns.allSatisfy { $0.pane.state.isLoaded }
}

/// The sidebar row showing `name`.
@MainActor
private func sidebarRow(_ name: String, in controller: BrowserWindowController) throws -> Int {
    let outline = controller.sidebar.outlineView
    return try #require(
        (0..<outline.numberOfRows).first { row in
            (outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?
                .textField?.stringValue == name
        })
}

/// A click on a server's sidebar row lists its shares in the focused pane, each with the share
/// icon once its read lands. The cache is a real one; only its read of the CoreTypes file is a
/// stub, which answers at once, so a loaded run doesn't redraw rows for a slow disk read
/// (`aWindowAtAServerReadsTheShareIconFromTheSystem` reads the real file).
@MainActor @Test func aServerClickedInTheSidebarListsItsSharesWithTheShareIcon() async throws {
    let data = try redSquareData(side: 40)
    let cache = TypeIconCache(readIcons: { _ in [TypeIconCache.shareIconName: data] })
    let (controller, pane) = try await serverWindow(viewMode: .list, iconCache: cache)
    let id = controller.workspace.selectedTab.layout.focused

    controller.sidebar.openClicked(row: try sidebarRow("HAL9000", in: controller))

    await settle { pane.location == .server(testServer) && pane.state.isLoaded }
    let listing = try #require(pane.state.listing)
    #expect((0..<listing.count).map { listing[$0].name } == ["main", "music"])
    let list = try #require(controller.paneViewController(for: id)).listingViewController
    let table = list.tableView
    let name = try #require(table.tableColumns.first { $0.title == "Name" })
    let standIn = cache.icon(for: .volume)
    let icon = {
        (list.tableView(table, viewFor: name, row: 0) as? NSTableCellView)?.imageView?.image
    }
    await settle { icon() != nil && icon() !== standIn }
    let shareIcon = cache.shareIcon(for: list) {}
    #expect(shareIcon !== standIn)
    #expect(icon() === shareIcon)
    #expect(shareIcon.size == NSSize(width: 40, height: 40))
}

/// In column view a click or Return on a server's sidebar row shows the server's column alone,
/// its rows the shares.
@MainActor @Test func aServerOpenedFromTheSidebarInColumnViewShowsItsColumn() async throws {
    let (controller, pane) = try await serverWindow(viewMode: .column)
    let row = try sidebarRow("HAL9000", in: controller)
    let serverColumn = {
        guard let trail = pane.columnTrail, trail.columns.count == 1 else { return false }
        let column = trail.columns[0].pane
        guard column.location == .server(testServer), let listing = column.state.listing
        else { return false }
        return (0..<listing.count).map { listing[$0].name } == ["main", "music"]
    }

    controller.sidebar.openClicked(row: row)
    await settle { serverColumn() }

    pane.navigate(to: Location(path: "/root"))
    await settle { listed(pane) && !serverColumn() }
    let outline = controller.sidebar.outlineView
    outline.selectRowIndexes([row], byExtendingSelection: false)
    outline.keyDown(with: try keyEvent("\r"))
    await settle { serverColumn() }
    #expect(pane.location == .server(testServer))
}

/// `/root/a/b/c/d`, each folder holding the next, and `d` the file `e.txt`.
private let nestedFolders: [String: [DirectoryEntry]] = [
    "/": [folder("root")],
    "/root": [folder("a")],
    "/root/a": [folder("b")],
    "/root/a/b": [folder("c")],
    "/root/a/b/c": [folder("d")],
    "/root/a/b/c/d": [file("e.txt")],
]

/// A window over `nestedFolders` in column view at `/root/a/b/c/d` with `e.txt` selected and
/// previewed, every column loaded and the last one's table with the keys.
@MainActor
private func nestedColumns() async throws -> (Fixture, ColumnTrail) {
    let fixture = try await Fixture(folders: nestedFolders)
    let pane = fixture.tab.focusedPane
    try fixture.press(try keyEvent("3", modifiers: .command))
    pane.navigate(to: Location(path: "/root/a/b/c/d"), selecting: "e.txt")
    await settle {
        guard let trail = pane.columnTrail else { return false }
        return trail.columns.count == 6 && trail.focusedIndex == 5 && trail.preview != nil
            && trail.columns.allSatisfy { $0.pane.state.isLoaded }
    }
    let trail = try #require(pane.columnTrail)
    #expect(try fixture.keyTable === columnTable(5, in: fixture))
    return (fixture, trail)
}

/// The table of the focused pane's column at `index`.
@MainActor
private func columnTable(_ index: Int, in fixture: Fixture) throws -> ListingTableView {
    let columns = try fixture.paneController(fixture.tab.layout.focused).columnViewController
    return columns.columnControllers[index].tableView
}

/// Escape after ← ← in column view closes the columns past the one the focused column's
/// selection opens, and the preview, and clears that column's selection; the focused column
/// keeps its selection and the keys (docs/decisions/0119-escape-closes-columns.md).
@MainActor @Test func escapeAfterLeftArrowsClosesTheColumnsPastTheSelectedFolders() async throws {
    let (fixture, trail) = try await nestedColumns()
    let pane = fixture.tab.focusedPane
    try fixture.press(try arrow(NSLeftArrowFunctionKey, []))
    try fixture.press(try arrow(NSLeftArrowFunctionKey, []))
    #expect(trail.focusedIndex == 3)
    #expect(trail.columns.count == 6)
    let back = pane.history.backEntries

    try fixture.press(try keyEvent("\u{1B}"))

    #expect(
        trail.columns.map(\.pane.location.folderPath) == [
            "/", "/root", "/root/a", "/root/a/b", "/root/a/b/c",
        ])
    #expect(trail.columns[4].pane.selection.isEmpty)
    #expect(trail.preview == nil)
    #expect(trail.focusedIndex == 3)
    #expect(trail.focused.pane.selection == Selection([ExactName("c")], cursor: ExactName("c")))
    #expect(try fixture.keyTable === columnTable(3, in: fixture))
    #expect(pane.location == Location(path: "/root/a/b"))
    #expect(pane.history.backEntries == back)
}

/// Escape in the last column, with only a file's preview right of it, changes nothing.
@MainActor @Test func escapeInTheLastColumnChangesNothing() async throws {
    let (fixture, trail) = try await nestedColumns()
    KeyWindowStandIn.begin(fixture.window)
    defer { KeyWindowStandIn.end() }
    let table = try fixture.keyTable
    let preview = trail.preview

    try fixture.press(try keyEvent("\u{1B}"))

    #expect(trail.columns.count == 6)
    #expect(trail.focusedIndex == 5)
    #expect(
        trail.focused.pane.selection
            == Selection([ExactName("e.txt")], cursor: ExactName("e.txt")))
    #expect(trail.preview == preview)
    #expect(try fixture.keyTable === table)
}

/// New Folder pressed right after a click on a folder's row in column view, before the click's
/// selection settles, makes the folder in the highlighted folder, as it does once it settles
/// (0111-column-view-target-folder.md).
@MainActor @Test func newFolderRightAfterAClickInColumnViewGoesIntoTheClickedFolder() async throws {
    let folder = try TemporaryFolder("BrowserWindowControllerTests")
    try FileManager.default.createDirectory(
        at: folder.url.appending(path: "docs"), withIntermediateDirectories: false)
    let settings = untouchedSettings()
    let controller = BrowserWindowController(
        location: Location(path: folder.url.path), service: ListingService(),
        systemActions: StubSystemActions(), settings: settings,
        favorites: Favorites(settings: settings), volumes: StubSidebarVolumes().list(),
        fileOperations: FileOperationQueue(prompts: .unexpected) { _ in })
    let window = try #require(controller.window)
    window.contentView?.layoutSubtreeIfNeeded()
    let pane = controller.workspace.selectedTab.focusedPane
    await settle { pane.state.isLoaded }
    let keys = { try #require(window.firstResponder as? ListingTableView) }
    try keys().keyDown(with: try keyEvent("3", modifiers: .command))
    await settle { pane.commandPane !== pane && pane.commandPane.state.isLoaded }
    let column = pane.commandPane
    let docs = try #require(column.state.listing?.row(named: "docs"))
    let table = try keys()

    table.selectRowIndexes([docs], byExtendingSelection: false)
    #expect(!column.selection.isSettled)
    table.keyDown(with: try keyEvent("N", modifiers: [.command, .shift]))

    let made = folder.url.appending(path: "docs/untitled folder").path
    await settle { FileManager.default.fileExists(atPath: made) }
    let outside = folder.url.appending(path: "untitled folder").path
    #expect(!FileManager.default.fileExists(atPath: outside))
    for column in pane.columnTrail?.columns ?? [] {
        column.pane.monitor?.stop()
    }
}
