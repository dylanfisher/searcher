import AppKit
import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

/// The config file's commands run in browser windows through the real listing service, menus,
/// palette and keys, on files in a folder of the test's own: a script stands in for the
/// program and writes down the arguments it was given (docs/decisions/0141-config-commands.md).
@MainActor
private struct Fixture {
    let scripts: TemporaryFolder
    /// The folder the window shows, holding `a.txt` and `b.txt`.
    let files: URL
    let config: ConfigFixture
    /// Times the kill after a stop; no test moves it, since a stopped script ends at SIGTERM.
    let runClock = ManualClock()
    let runs: CommandRuns
    let windows: WorkspaceWindows
    let controller: BrowserWindowController

    /// Windows whose config file holds `commands`, the JSON of the list, given `scripts` to
    /// name the scripts in, and `shortcuts`, the JSON of the object.
    init(commands: (URL) -> String, shortcuts: String = "{}") async throws {
        runs = CommandRuns(searchPath: .fixed("/usr/bin:/bin"), clock: runClock)
        scripts = try TemporaryFolder("WorkspaceWindowsCommandsTests")
        files = scripts.url.appending(path: "files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: false)
        for name in ["a.txt", "b.txt"] {
            try Data().write(to: files.appending(path: name))
        }
        try Self.script(
            "mark", #"printf '%s\n' "$@" > "$(dirname "$0")/marks""#, in: scripts.url)
        try Self.script(
            "fail", "echo 'something went wrong' >&2; exit 3", in: scripts.url)
        try Self.script("wait", "exec sleep 600", in: scripts.url)
        config = try await ConfigFixture(
            "WorkspaceWindowsCommandsTests",
            text: #"{"commands": \#(commands(scripts.url)), "shortcuts": \#(shortcuts)}"#)
        try #require(config.settings.configErrors.isEmpty, "\(config.settings.configErrors)")
        windows = WorkspaceWindows(
            service: ListingService(), mountTable: MountTable(),
            systemActions: StubSystemActions(), settings: config.settings, folderSizes: nil,
            clipboard: MemoryClipboard(), store: nil, commandRuns: runs)
        windows.showsWindows = false
        controller = windows.open(at: Location(path: files.path))
        try #require(controller.window).contentView?.layoutSubtreeIfNeeded()
        let pane = controller.workspace.selectedTab.focusedPane
        await settle { pane.state.listing?.count == 2 }
    }

    @discardableResult
    static func script(_ name: String, _ body: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    var pane: Pane { controller.workspace.selectedTab.focusedPane }

    /// The table with the window's keys.
    func keyTable() throws -> ListingTableView {
        try #require(controller.window?.firstResponder as? ListingTableView)
    }

    /// What the mark script was last given, a line to each argument.
    var marks: String? {
        try? String(contentsOf: scripts.url.appending(path: "marks"), encoding: .utf8)
    }

    /// The menu bar as the app builds it from the settings, following them.
    func menuBar() throws -> NSMenu {
        NSMenuItem.usesUserKeyEquivalents = false
        let bar = try MainMenuBuilder.build(
            appName: "Searcher", registry: PaneViewController.registry(for: config.settings))
        MainMenuBuilder.follow(config.settings, in: bar)
        return bar
    }

    /// Waits for every run to end.
    func endOfRuns() async {
        for run in runs.runs {
            if let task = runs.task(of: run.id) { _ = await bounded(task) }
        }
    }
}

/// The File menu's Commands submenu in `bar`.
@MainActor
private func commandsMenu(in bar: NSMenu) throws -> NSMenu {
    let file = try #require(bar.items.first { $0.title == "File" }?.submenu)
    return try #require(file.items.first { $0.title == UserCommand.menuTitle }?.submenu)
}

/// Runs `item` as the menu would, through the table with the keys, once it validates.
@MainActor
private func choose(_ item: NSMenuItem, in fixture: Fixture) throws {
    let table = try fixture.keyTable()
    #expect(table.validateMenuItem(item))
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: table, from: item))
}

private func markCommand(_ scripts: URL) -> String {
    #"[{"title": "Mark", "run": ["\#(scripts.appending(path: "mark").path)", "$selection"]}]"#
}

@MainActor @Test func fileCommandsRunsACommandOnTheSelectedFile() async throws {
    let fixture = try await Fixture(commands: markCommand)
    let name = ExactName("b.txt")
    fixture.pane.select(Selection([name], cursor: name))
    let bar = try fixture.menuBar()
    let item = try #require(try commandsMenu(in: bar).items.first { !$0.isHidden })
    #expect(item.title == "Mark")

    try choose(item, in: fixture)
    await fixture.endOfRuns()

    #expect(fixture.marks == fixture.files.appending(path: "b.txt").path + "\n")
    #expect(fixture.runs.runs.isEmpty)
}

@MainActor @Test func aFailingCommandShowsItsStatusAndErrorsInItsWindow() async throws {
    let fixture = try await Fixture(commands: { scripts in
        #"[{"title": "Fail", "run": ["\#(scripts.appending(path: "fail").path)"]}]"#
    })

    try fixture.keyTable().run(CommandID("user.fail"))
    await fixture.endOfRuns()

    let run = try #require(fixture.runs.runs.first)
    let row = try #require(fixture.controller.operations.commandRow(for: run.id))
    #expect(row.titleLabel.stringValue == "“Fail” exited with status 3")
    #expect(row.detailLabel.stringValue == "something went wrong")
    #expect(!fixture.controller.operations.view.isHidden)

    row.stopButton.performClick(nil)
    #expect(fixture.runs.runs.isEmpty)
    #expect(fixture.controller.operations.commandRow(for: run.id) == nil)
}

@MainActor @Test func stopInTheRowEndsARunningCommand() async throws {
    let fixture = try await Fixture(commands: { scripts in
        #"[{"title": "Wait", "run": ["\#(scripts.appending(path: "wait").path)"]}]"#
    })

    try fixture.keyTable().run(CommandID("user.wait"))
    let run = try #require(fixture.runs.runs.first)
    await settle { fixture.runs.process(of: run.id) != nil }
    let pid = try #require(fixture.runs.process(of: run.id)).pid
    let row = try #require(fixture.controller.operations.commandRow(for: run.id))
    #expect(row.titleLabel.stringValue == "Running “Wait”")

    row.stopButton.performClick(nil)
    await fixture.endOfRuns()

    #expect(fixture.runs.runs.isEmpty)
    #expect(fixture.controller.operations.commandRow(for: run.id) == nil)
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
}

@MainActor @Test func aSaveThatAddsACommandAddsItsMenuItemAndPaletteEntryOnce() async throws {
    let fixture = try await Fixture(commands: { _ in "[]" })
    let bar = try fixture.menuBar()
    let menu = try commandsMenu(in: bar)
    #expect(menu.items.map(\.title) == [SystemCommands.openConfigFile.title])

    try fixture.config.save(#"{"commands": \#(markCommand(fixture.scripts.url))}"#)
    await settle { !fixture.config.settings.commands.isEmpty }

    let items = menu.items
    #expect(items.filter { !$0.isHidden }.map(\.title) == ["Mark"])
    let table = try fixture.keyTable()
    #expect(table.registry.command(for: CommandID("user.mark"))?.title == "Mark")
    var listed: [PaletteItem] = []
    CommandSource(registry: { table.registry }, run: { _ in }).gather("") { listed = $0 }
    #expect(listed.contains { $0.id == .command(CommandID("user.mark")) })
    // Another change leaves the items as they are.
    fixture.config.settings.showHidden = true
    #expect(menu.items.map(ObjectIdentifier.init) == items.map(ObjectIdentifier.init))
    await fixture.config.settings.flushConfigBounded()
}

@MainActor @Test func aShortcutForAUserCommandRunsIt() async throws {
    let fixture = try await Fixture(
        commands: markCommand, shortcuts: #"{"user.mark": {"primary": "ctrl+opt+cmd+j"}}"#)
    let bar = try fixture.menuBar()
    let item = try #require(try commandsMenu(in: bar).items.first { !$0.isHidden })
    #expect(item.keyEquivalent == "j")
    #expect(item.keyEquivalentModifierMask == [.control, .option, .command])

    try fixture.keyTable().keyDown(
        with: try keyEvent("j", modifiers: [.control, .option, .command]))
    await fixture.endOfRuns()

    // Nothing selected: the folder.
    #expect(fixture.marks == fixture.files.path + "\n")
}

@MainActor @Test func aRowsMenuHasTheCommandsAndTheyRunOnIt() async throws {
    let fixture = try await Fixture(commands: markCommand)
    let list = fixture.controller.paneViewController.listingViewController
    let row = try #require(fixture.pane.state.listing?.row(named: "a.txt"))

    let menu = list.contextMenu(forRow: row)
    let commands = try #require(menu.items.first { $0.title == UserCommand.menuTitle }?.submenu)
    let item = try #require(commands.items.first)
    #expect(item.title == "Mark")
    let table = try #require(item.target as? ListingTableView)
    #expect(table.validateMenuItem(item))
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: table, from: item))
    await fixture.endOfRuns()

    #expect(fixture.marks == fixture.files.appending(path: "a.txt").path + "\n")
}

private func waitCommand(_ scripts: URL) -> String {
    #"[{"title": "Wait", "run": ["\#(scripts.appending(path: "wait").path)"]}]"#
}

/// A run is listed only by the window that started it; one with no window of its own, by the
/// most recently active window; and when its window closes, the most recently active window
/// takes it over (docs/decisions/0067-operations-panel.md).
@MainActor @Test func aRunIsListedByItsOwnWindowAndHandedOverWhenItCloses() async throws {
    let fixture = try await Fixture(commands: waitCommand)
    let first = fixture.controller
    let second = fixture.windows.open(at: Location(path: fixture.files.path))
    try #require(second.window).contentView?.layoutSubtreeIfNeeded()
    try #require(fixture.windows.list.workspaces.first === second.workspace)

    try fixture.keyTable().run(CommandID("user.wait"))
    let run = try #require(fixture.runs.runs.first)
    #expect(run.workspace == first.workspace.id)
    #expect(first.operations.commandRow(for: run.id) != nil)
    #expect(second.operations.commandRow(for: run.id) == nil)

    let windowless = fixture.runs.start(
        title: "Loose", arguments: ["/bin/sleep", "600"], in: fixture.files.path, workspace: nil)
    #expect(second.operations.commandRow(for: windowless) != nil)
    #expect(first.operations.commandRow(for: windowless) == nil)

    try #require(first.window).close()

    #expect(fixture.runs.runs.first { $0.id == run.id }?.workspace == second.workspace.id)
    #expect(second.operations.commandRow(for: run.id) != nil)
    #expect(second.operations.commandRow(for: windowless) != nil)

    for id in fixture.runs.runs.map(\.id) { fixture.runs.stop(id) }
    await fixture.endOfRuns()
    #expect(fixture.runs.runs.isEmpty)
    #expect(second.operations.isEmpty)
}

/// Deleting the config file sets everything to its default once the deletion is confirmed, the
/// commands among them, and their menu items go (docs/decisions/0123-config-is-the-settings.md).
@MainActor @Test func aDeletedConfigFileTakesTheCommandsAndTheirItemsAway() async throws {
    let fixture = try await Fixture(commands: markCommand)
    let bar = try fixture.menuBar()
    let menu = try commandsMenu(in: bar)
    #expect(menu.items.filter { !$0.isHidden }.map(\.title) == ["Mark"])

    try FileManager.default.removeItem(at: fixture.config.file)
    fixture.config.watch.change()
    await settle { fixture.config.clock.waitingSleeps == 1 }
    fixture.config.clock.advance(by: ConfigStore.confirmDelay)
    await settle { fixture.config.settings.commands.isEmpty }

    #expect(menu.items.map(\.title) == [SystemCommands.openConfigFile.title])
    #expect(try fixture.keyTable().registry.command(for: CommandID("user.mark")) == nil)
}
