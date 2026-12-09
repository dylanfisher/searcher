import AppKit
import Testing

@testable import Interface

extension ListingViewController {
    /// The cell the table's delegate makes for `row` in `column`. A row the controller doesn't
    /// have fails the test instead: the delegate traps on it, which ends the whole test process,
    /// and a `settle` that timed out records its issue and goes on with the rows not loaded.
    func cell(row: Int, column: NSTableColumn) throws -> NSTableCellView {
        try #require(item(atRow: row) != nil, "no row \(row): the rows aren't loaded")
        return try #require(tableView(tableView, viewFor: column, row: row) as? NSTableCellView)
    }
}
