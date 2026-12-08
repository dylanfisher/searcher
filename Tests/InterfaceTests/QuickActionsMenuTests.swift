import AppKit
import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

/// A browser window with the real listing service, menus and command runs, at a folder of the
/// test's own holding `song.mp3` and `notes.txt`, whose Quick Actions are found in a Services
/// folder of the test's own holding a workflow for `public.audio`. A script stands in for
/// `automator` and writes down the arguments it was given
/// (docs/decisions/0147-quick-actions.md).
@MainActor
private struct Fixture {
    let folder: TemporaryFolder
    let files: URL
    let workflow: URL
    let runs = CommandRuns(searchPath: .fixed("/usr/bin:/bin"))
    let windows: WorkspaceWindows
    let controller: BrowserWindowController

    init() async throws {
        folder = try TemporaryFolder("QuickActionsMenuTests")
        files = folder.url.appending(path: "files")
        let services = folder.url.appending(path: "Services")
        try makeFolder(files)
        try makeFolder(services)
        for name in ["song.mp3", "notes.txt"] {
            try Data().write(to: files.appending(path: name))
        }
        workflow = try makeWorkflow(titled: "Mark", types: ["public.audio"], in: services)
        let automator = folder.url.appending(path: "automator")
        try Data(#"#!/bin/sh\#nprintf '%s\n' "$@" > "$(dirname "$0")/marks"\#n"#.utf8)
            .write(to: automator)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: automator.path)
        windows = WorkspaceWindows(
            service: ListingService(), mountTable: MountTable(),
            systemActions: StubSystemActions(), settings: untouchedSettings(), folderSizes: nil,
            clipboard: MemoryClipboard(), store: nil, commandRuns: runs,
            quickActions: QuickActions(
                folders: [services.path], automator: automator.path,
                log: { Issue.record("\($0)") }))
        windows.showsWindows = false
        controller = windows.open(at: Location(path: files.path))
        try #require(controller.window).contentView?.layoutSubtreeIfNeeded()
        let pane = self.pane
        await settle { pane.state.listing?.count == 2 }
    }

    var pane: Pane { controller.workspace.selectedTab.focusedPane }

    /// The Quick Actions submenu of the menu a right-click on `name` gets once the actions are
    /// read, with the row menu's items.
    func quickActions(onRowOf name: String) async throws -> (row: NSMenu, actions: NSMenu) {
        let list = controller.paneViewController.listingViewController
        let row = try #require(pane.state.listing?.row(named: name))
        let menu = list.contextMenu(forRow: row)
        let item = try #require(menu.items.first { $0.title == QuickActions.menuTitle })
        let submenu = try #require(item.submenu)
        await settle { submenu.items.first?.title != QuickActionsMenu.loadingTitle }
        return (menu, submenu)
    }

    /// What the stand-in for `automator` was last given, a line to each argument.
    var marks: String? {
        try? String(contentsOf: folder.url.appending(path: "marks"), encoding: .utf8)
    }
}

/// Whether `item`'s target turns it on, as AppKit asks when it shows the menu.
@MainActor
private func validates(_ item: NSMenuItem) -> Bool {
    (item.target as? NSMenuItemValidation)?.validateMenuItem(item) == true
}

@MainActor @Test func theRowMenuListsAnAudioActionForAnMP3AndRunsItOnTheFile() async throws {
    let fixture = try await Fixture()

    let (menu, actions) = try await fixture.quickActions(onRowOf: "song.mp3")

    // Where Finder has it: after the tag dots.
    let index = try #require(menu.items.firstIndex { $0.title == QuickActions.menuTitle })
    #expect(menu.items[index - 1].isSeparatorItem)
    #expect(menu.items[index - 2].view is TagDotsView)
    #expect(validates(menu.items[index]))
    #expect(actions.items.map(\.title) == ["Mark"])
    let item = try #require(actions.items.first)
    #expect(validates(item))

    #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))

    #expect(fixture.runs.runs.map(\.title) == ["Mark"])
    let run = try #require(fixture.runs.runs.first)
    #expect(run.workspace == fixture.controller.workspace.id)
    if let task = fixture.runs.task(of: run.id) { _ = await bounded(task) }
    let song = fixture.files.appending(path: "song.mp3").path
    #expect(fixture.marks == "-i\n\(song)\n\(fixture.workflow.path)\n")
}

@MainActor @Test func anMP3AndATextFileHaveNoAudioAction() async throws {
    let fixture = try await Fixture()
    fixture.pane.select(
        Selection([ExactName("song.mp3"), ExactName("notes.txt")], cursor: ExactName("song.mp3")))

    let (_, actions) = try await fixture.quickActions(onRowOf: "song.mp3")

    #expect(actions.items.map(\.title) == [QuickActionsMenu.noneTitle])
    #expect(actions.items.first?.action == nil)
}

@MainActor @Test func aWindowWithoutQuickActionsHasNoSubmenu() async throws {
    let window = try await TaggingWindow([("song.mp3", [])])

    let menu = try window.list.contextMenu(forRow: try window.row(of: "song.mp3"))

    #expect(!menu.items.contains { $0.title == QuickActions.menuTitle })
}
