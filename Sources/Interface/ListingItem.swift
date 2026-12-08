import Base
import Browser

/// What a row of the list shows: the pane whose listing holds it, that listing as the list shows
/// it, the row's place in it, and how deep the row sits below the list's own folder. Each row is
/// one of `ListingViewController.pane`'s at depth 0 today; a list showing expanded folders gives
/// some rows to the panes of those folders. Built for every cell that scrolls in, so it holds
/// references and integers and allocates nothing (0017-list-view-columns.md).
struct ListingItem {
    let pane: Pane
    /// The listing of `pane` that the rows on screen were built from, which the table's row count
    /// matches; `pane.state` may already hold a newer one.
    let listing: Listing
    let row: Int
    let depth: Int

    var entry: DirectoryEntry { listing[row] }
}
