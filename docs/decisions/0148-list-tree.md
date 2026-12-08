# 0148. List tree: expanded folders are branch panes, mapped to flat rows by running totals

- **Date:** 2026-12-07
- **Status:** accepted
- **Amends:** [0017](0017-list-view-columns.md) (rows come from the tree)

## Context

Dylan, 2026-12-07: "enable tree view when in list view, like mac os finder does it".

Finder's list view shows a disclosure triangle on each folder row; expanding one shows the
folder's rows under it, indented, in the list's sort. TV.1 builds the model, with no key, menu or
view reaching it yet. Column view already keeps one `Pane` per open folder in a `ColumnTrail`
([0041](0041-column-model.md), [0046](0046-column-view.md)), so loads, patches, sorts, slow and
offline states and folder monitors are a pane's. The list is a plain `NSTableView` over flat rows
([0004](0004-listing-view.md), [0017](0017-list-view-columns.md)), which TV.3 reads through
`ListingViewController.item(atRow:)`.

## Decision

- **An expanded folder is a `Pane`.** `ListTree` belongs to the list pane (`Pane.listTree`) and
  is nil until the first `Pane.expand`, and in column mode, so a list with nothing expanded
  shows its own rows by the path it always had. Each expanded folder is a `TreeBranch` holding a
  pane made by `Pane(branchAt:of:)`: the owner's service, settings, system actions and list
  sort, unfocused, so its load runs at `ListingLoad.Priority.visible` (`.hidden` in a hidden tab,
  as the owner's would). The branch's pane knows its tree (`containingTree`), as a column's knows
  its trail. Its `onChange` belongs to the tree, which reports through the owner's. The owner
  holds the tree; the tree and its root branch hold the owner unowned, so a pane dropped
  without `close()` is still released. So nothing outside the owner may hold a `ListTree`
  strongly: TV.4's view reaches it through the pane (`Pane.listTree`) each time.
- **The row map.** The tree's root is a `TreeBranch` over the owner's own pane. Each branch
  keeps its expanded children in row order and running totals of the rows each shows beneath its
  folder row. `item(atRow:)` is a binary search over the children's start rows per level, down
  from the root; `flatRow(of:row:)` is a binary search per level, up from the pane's branch.
  There is no flat array, so a change in one folder moves the totals of its ancestors only, a
  step per child at each level, never a step per row. A loading, denied or failed branch has no
  rows.
- **The rows the tree maps are its own.** Each branch keeps the listing it last mapped
  (`ListTree.listing(of:)`) with the pane's `stateVersion` then. When a pane's rows change (a
  load, patch, sort or settings change), the expanded folders' rows are found by name off the main
  thread, on `ListTree.remapQueue`, in that listing, and the branch takes the listing and the rows
  together on the main thread, so `count`, `item(atRow:)` and `flatRow(of:row:)` always agree
  with the rows they count. A branch with no expanded or remembered folders takes its rows at
  once, since there is nothing to find. The view reads the listing from the tree, as TV.3's
  `ListingItem` carries one.
- **Closing.** A branch closes and is forgotten, with every branch below it, when its parent's
  rows tell that it went: a whole, unfiltered listing, or a server's rows, that doesn't list it
  as a folder (removed, renamed or hidden), as a removed folder's column closes
  ([0103](0103-column-trail-from-the-root.md)). Rows that can't tell (none while loading, a
  failure, a first batch or cached rows without it) close its branch but keep it expanded, as a
  collapse of the parent does, and the rows that tell expand it again. A reload keeps the rows
  shown until new ones land, slow and offline keep them too, so a refresh, a remount or a sort
  closes nothing, as Finder keeps a refreshed window's tree. It also closes when its volume goes
  (`VolumeEvents.didUnmount` closes the branch, not the owner,
  [0140](0140-unmount-goes-to-the-root.md)); and the whole tree closes when the owner navigates
  or switches to columns. Closing a branch closes its pane (`Pane.close`), so its load is
  cancelled and its monitor stopped.
- **A filter shows flat rows.** Filtered rows show no folder's rows, as TV.2 shows the list's
  filtered rows flat: while the list's filter has text, every branch closes but stays
  expanded, a name the filter hides counts as still there, and expand does nothing. Clearing
  the filter expands them again as the rows land, and forgets any that the whole rows then
  don't list. Closing the branches rather than keeping them open but unshown keeps the row map
  to one rule (a branch is open only under a row it is shown under) and stops their loads and
  monitors while hidden; the cost is that they list again when the filter clears, from
  `RecentListings` when it keeps them.
- **Collapse keeps what is below.** `collapse` closes the branch and the branches below it but
  keeps the folders expanded below it, by folder and name; expanding it again expands each of
  them as its parent's rows list it. `collapse(_:all:)` with `all` (Collapse All) forgets them,
  on an expanded folder or a collapsed one alike, so Option-← on a collapsed folder and then a
  plain expand shows its rows alone. A branch closing because its row or volume went forgets
  them too, and so does a remembered folder that its parent's rows no longer list once they
  show the whole folder: removed, renamed or hidden while collapsed is the same as while open.
  `expand(_:all:)` with `all` (Expand All) expands every folder row each branch's rows bring,
  until they show the whole folder; a collapse in that branch stops it there.
- **Settings.** The owner's `setSort` sorts every branch. Hidden files and folders first are
  app-wide `Settings`, which every branch's pane observes as any pane does.

## Alternatives considered

- **One `Listing` holding nested entries with a depth** — rejected in the plan: it breaks name
  lookup, the index sort and selection by name ([0015](0015-listing-model.md),
  [0025](0025-sort-off-main.md), [0028](0028-folded-names.md)), and a change in a 20-row
  child shifts a 100k-row array.
- **A flat array of `(pane, row, depth)`** — rejected: every patch or sort in any branch rebuilds
  it, which is work per row on the main thread.
- **Find the children's rows on the main thread** with `Listing.row(named:)` as each state lands:
  two binary searches per expanded folder, no work per row, and no snapshot. Rejected for Expand
  All, where one branch's folder rows are found by a walk of its rows, which has to run off the
  main thread, and one path for both is simpler than two.
- **Hook the pane's own load, patch and sort workers** to find the children's rows with the
  listing: no extra thread hop, but five places in `Pane` and its folder sizes would each carry
  the tree's names.

## Consequences

For a moment after a pane in the tree changes, the tree still shows that pane's previous rows:
until the off-main search lands, one queue hop. A view that reads rows through the tree never
sees a mismatch, but one that reads `pane.state.listing` directly can, so TV.4 reads
`listing(of:)`. The owner's selection is still resolved against `pane.state.listing`; TV.2 maps
it through the tree.

A branch's pane has no tab, no folder visits and no folder sizes. Nothing starts its monitor
yet: TV.4 does, in `PaneViewController`, on a `BlockingCallThread`
([0038](0038-slow-volumes.md)). A branch's navigation, Back, Forward and view mode aren't routed
to the owner yet; TV.2 does that at the `containingTrail` sites.

Expand All opens a pane, a load and, from TV.4, a folder monitor per folder; TV.7 measures it.
No bench was run for this step: the lookups are a binary search per level, which the test
`aRowLookupWithTwentyBranchesDoesNoWorkPerEntry` counts with `ListTree.mainWork`. Benches to
run once TV.4 shows the tree: B2, B6, B9 and B10 (TV.7).

## Amendment: selection, keys and commands (TV.2, 2026-12-07)

- **Each pane keeps its own selection; the tree says which count.** A branch's pane selects in
  its own rows with its own `Selection`, so load, patch, sort and settling resolve it as they
  resolve any pane's ([0025](0025-sort-off-main.md)). The tree holds the branch whose pane has
  the cursor, the one whose pane has the anchor, and the branches whose panes may hold part of
  the selection. `Pane.moveSelection`, `selectFirstRow`, `selectLastRow` and `selectAll` go to
  the tree whenever the pane is in one. A move finds the cursor's and the anchor's flat rows
  (`flatRow(of:row:)`), the target's pane and row (`item(atRow:)`), and the flat rows whose
  selection changes, as `Selection.moved` finds them in one folder; each changed row is looked
  up and only the panes holding changed rows, the cursor or the anchor change
  (`Selection.changed`). A plain move empties the other panes' selections. So a move costs the
  rows that change plus a step per pane that had a selection, nothing per entry: B6, counted
  by `aMoveAcrossBranchesCostsTheRowsThatChange` with `Pane.mainSelectionWork` and
  `ListTree.mainWork`. Page Up and Down move by the list pane's `visibleRowCount`. Select All
  selects each pane's rows as the tree maps them, so a row that arrived a queue hop ago, unseen,
  isn't taken in, and a patch's new row after it isn't either (`Selection.Members.allExcept`).
  Type-to-select walks the tree's rows in display order (`TypeSelect.firstItem`).
- **A selection made in one pane is that pane's alone.** `Pane.set` tells the tree
  (`paneDidSelect`) of any selection it didn't make itself: a click, Go to Item, type-to-select,
  a command selecting what it made, a step of Undo Selection. The other panes' selections go.
  Go to Item in a branch centers the list pane's row (`centeringRequest`).
- **Commands act on the pane holding the whole selection.** `Pane.commandPane` is the tree's
  `selectionPane`: the one pane with rows selected, or the list pane with none. So every
  `selectedEntries`, `childLocation`, `selectedURLs` and `selectedPaths` caller reads a
  selection inside one folder from that folder's pane, in its own rows: Trash on one nested
  file queues its path. While the selection spans folders it is the list pane, and
  `Pane.selectsAcrossFolders` is true ([0115](0115-server-shares.md), amended). Rename is the
  exception: the name field edits the list's own rows, so Rename is off for a row of an
  expanded folder until TV.5 gives the field the row's pane.
  A click that gives a pane the rows it already has is a choice of that pane's rows alone too,
  and navigating to the list's own folder selects the names among the list's rows.
- **A branch's navigation is the list's.** On a branch's pane, `navigate`,
  `navigateSelectingFirstRow`, `goToFolder`, Back, Forward, their `canGo` checks, Go to Parent,
  Open of a folder, a link or a package, and `setFilter` go to the list pane; the sort and view
  mode commands act on `Pane.listPane`; its `tab` is the list pane's, and the tab names it by
  the list pane's leaf. A spring through a branch's folder row springs the list pane. New
  Folder, Paste and Move Items Here put items in the list pane's folder
  (`FileCommands.destination`), as Finder makes them in the window's folder; Same Folder in
  Other Pane shows the list pane's folder. History and `TabState` keep the list pane's own
  cursor and selection, never a branch's names under the list's folder: TV.6 keeps a tree's.
  Open Terminal, a user command's folder and Calculate Sizes act on the command pane, as they
  act on the focused column in column view: the folder holding the selection.
- **No selection step in a tree.** A pane with a tree, or in one, records no step of the
  selection history ([0077](0077-selection-history.md)) until TV.6 keeps a step per folder.
  Undo Selection still restores the steps recorded before the first expand, into the list
  pane, which makes the selection the list pane's alone.
- **Rows that go take their selection.** A branch that closes, by a collapse, a filter, its row
  or its volume going, drops the part of the selection in its rows and the rows below, as
  Finder's collapse deselects what it hides. A cursor or anchor in them moves to the branch's
  folder row, unselected, so ↓ goes on from there and the folder isn't selected, as in Finder.
  So typing a filter deselects the rows inside a branch: they go as the filter closes it
  ([0037](0037-type-to-filter.md), amended). The tree comes back when the filter clears with
  nothing selected in it.
- **Open items of TV.1, decided.** *A collapse of a folder that is expanded but closed*, as
  under a filter or while its parent's rows can't tell, forgets it, so it doesn't open again
  when the filter clears; the folders expanded below it are kept, as any collapse keeps them,
  and `all` forgets them too. *Expand All stops at the first filter:* a filter closes every
  branch, and with them the Expand All they were running; the folders it reached are expanded
  again when the filter clears, and their folder rows stay as they are. A branch's own rows
  are never filtered, so the filter clause that guarded the end of Expand All went. *Which rows
  tell a folder went:* a whole, unfiltered listing, or a server's own listing
  (`.serverListed`); a server's rows kept while slow or offline don't, as kept rows of a folder
  that aren't complete don't (`ListTree.decides`).

Off until TV.5: Copy, Cut, Trash, Rename, Duplicate, Compress, tags, Open, Open With, Show
Package Contents, Open in Other Pane, Copy and Move to Other Pane, Copy Path, Reveal in Finder,
Get Info, Quick Look, services, user commands and drags of the selection, for a selection
spanning folders. `shiftDownAcrossABorderTurnsOffEveryCommandOnTheSelection` checks every
command in `AppCommands` through a window: those on across folders are exactly those on with
nothing selected, less Copy Path, Reveal in Finder, Get Info and Open, which take the selection
when there is one. Nothing in Interface shows the tree yet, so its status bar, filter field,
path and Quick Look read `commandPane` or the list pane as before; TV.4 shows the tree.
