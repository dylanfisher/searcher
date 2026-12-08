import AppKit
import Base
import BrowserTestSupport
import Foundation
import TestSupport
import Testing

@testable import Browser
@testable import Interface

// Compress from the row menu, through a real window (`TaggingWindow`): its pane and list over a
// real temporary folder watched by FSEvents, its table's commands, the app's queue with the real
// ditto, and the undo history that follows it (docs/decisions/0146-compress.md).

@MainActor @Test func theRowMenusCompressZipsTheSelectionAndSelectsTheArchive() async throws {
    let window = try await TaggingWindow(
        [("a.txt", []), ("b.txt", []), ("c.txt", [])], monitorsFolders: true)
    window.pane.select(
        Selection([ExactName("a.txt"), ExactName("b.txt")], cursor: ExactName("b.txt")))

    let menu = try window.list.contextMenu(forRow: try window.row(of: "b.txt"))
    let titles = menu.items.map(\.title)
    let compress = try #require(menu.items.first { $0.title == FileCommands.compress.title })
    #expect(titles.firstIndex(of: "Compress") == titles.firstIndex(of: "Duplicate").map { $0 + 1 })
    #expect(compress.image != nil)
    let table = try window.list.tableView
    #expect(table.validateMenuItem(compress))

    table.runMenuCommand(compress)

    // The pane lists the archive once FSEvents reports it, and selects it, as Duplicate's copy.
    await settle { window.pane.selectedEntries.map(\.name) == ["Archive.zip"] }
    #expect(window.history.undoTitle == "Undo Compress")
    let out = try TemporaryFolder("RowMenuCompressTests")
    try await unzip(window.path("Archive.zip"), into: out.url.path)
    #expect(Set(try TreeManifest(out.url.path).items.keys) == ["a.txt", "b.txt"])
}
