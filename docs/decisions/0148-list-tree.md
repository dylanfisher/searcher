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
  `Pane.selectsAcrossFolders` is true ([0115](0115-server-shares.md), amended). Rename was
  the exception: the name field edited the list's own rows, so Rename was off for a row of an
  expanded folder. TV.4 gives the field the row's pane and turns it on (below).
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
  cursor and selection, and each expanded folder's under its own folder (TV.6 amendment).
  Open Terminal, a user command's folder and Calculate Sizes act on the command pane, as they
  act on the focused column in column view: the folder holding the selection.
- **Selection steps in a tree.** A step in a tree holds each folder's part of the selection
  ([0077](0077-selection-history.md), TV.6 amendment). Undo Selection restores a step
  recorded before the first expand into the list pane, which makes the selection the list
  pane's alone.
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

## Amendment: triangles, indented rows and the expand keys (TV.4, 2026-12-07)

- **The list reads the tree.** `ListingViewController` reads `pane.listTree` each time, never
  keeping it. Its row count is the tree's `count`, and each `ListingItem` is
  `ListTree.item(atRow:)` with that pane's rows from `listing(of:)`. It reloads when the
  tree's `version` moves, not when the list pane's `stateVersion` does, so the table's rows are
  always the ones the tree maps. The highlighted rows are `ListTree.selectedRows`: each pane's
  selected rows, mapped a run at a time between expanded folders, so Select All costs a step
  per run; a pane whose rows changed in the queue hop before the tree maps them finds its rows
  by name. The cursor's row, for scrolling and for Go to Item's centering, is
  `ListTree.cursorRow`.
- **A click goes to the rows' own panes.** `ListTree.select(rows:cursorRow:keepsAnchor:as:)`
  splits the table's rows by pane, a run at a time. Rows of one pane are that pane's own choice
  (`Pane.select(rows:)`), which empties the others; a Shift-click across a border gives each
  pane its part, the cursor's pane the cursor and the anchor's pane the anchor. The row menu,
  a double-click, Rename, Quick Look, services and Copy act on the clicked row's pane, or on
  `Pane.commandPane`: a nested row is never looked up among the list's own rows.
- **Triangles.** A folder row in a folder shows a disclosure triangle; a package, a link, a
  server's share and every row of filtered rows show none. Every list row leaves the triangle's
  16 points before its icon, as Finder leaves them on a file's row too, and each level moves the
  triangle, icon and name 16 points in ([0135](0135-list-rows-as-finder.md), amended). A click
  on the triangle expands or collapses its folder and leaves the selection as it was: the press
  goes to the button, not the table, as an eject button's does, and the button refuses first
  responder, so the keys stay with the list. Option-click expands or collapses the subtree.
  Accessibility reads it as a disclosure triangle named "Show contents"
  ([0040](0040-list-accessibility.md), amended).
- **The keys.** → expands the selected folders, in every folder of the tree, and keeps them
  selected; ← collapses the selected expanded folders and does nothing on a row inside one,
  which is from memory of Finder (listed below). Option-→ and Option-← are Expand All and Collapse All
  (`ViewCommands.expandAll`, `collapseAll`), View menu items, on the selected folders; off in
  column view ([0027](0027-key-dispatch.md), amended).
- **No expand animation.** The rows appear in the pass the tree maps them. Animating needs the
  inserted and removed rows of each change, which the tree's running totals don't hand out, and
  a load that lands later would insert again; Finder slides them in.
- **Each branch is watched.** `PaneViewController` starts a monitor for each branch's pane when
  it opens and again when its `monitorGeneration` moves, as a volume mounting again moves it,
  on a `BlockingCallThread` as the list's and the columns' start
  ([0038](0038-slow-volumes.md)); a branch that closes stops the monitor handed to it. It looks
  over the branches at each of the list's changes, a step per expanded folder.
- **Rename on a nested row.** The name field opens on `commandPane`'s one selected entry and
  renames in that pane ([0068](0068-inline-rename.md), amended), so `FileCommands.canRename` no
  longer asks for the list pane. A selection spanning folders still has Rename off.
- **Drops.** A drop on a folder row of an expanded folder goes into that folder; a drop on any
  other of its rows is refused until TV.5 puts it in the containing folder.
- **What follows the list pane.** The filter field, the status badge, the path and the
  type-select query follow `commandPane.listPane`, so a query whose first letter lands in an
  expanded folder goes on, and an expanded folder's load shows no spinner in the badge. The
  status bar counts the list's own rows and the rows selected in every folder
  (`ListTree.selectedCount`). Thumbnail requests are kept by path, since a nested row can share
  a name with a row of the list's own.

Finder's behavior taken from memory, for Dylan to check by hand: the triangle's room and the
indent per level (16 points each); ← on a row inside an expanded folder does nothing; Option-←
forgets what was expanded below; the status bar's item count is the window folder's rows
alone; a collapse deselects the rows it hides and doesn't select the folder; a drop on a nested
file is refused here, where Finder puts it in its folder (TV.5).

No bench was run for this step; TV.7 measures B2 (expand to child rows, W1), B6 and B10 with a
tree open. The scroll path adds a binary search per level to each row filled, and a
`branch(named:in:)` lookup per folder row for its triangle; nothing per entry.

## Amendment: commands on a selection spanning folders (TV.5, 2026-12-07)

- **One source for the selection.** `ListTree.selectedItems(outermost:)` gives the rows
  selected in every pane, in the order the list shows them, each with its pane and its entry
  read from the rows the tree shows (`listing(of:)`), so no command looks up a flat row in a
  pane's rows a queue hop newer. `Pane.selectedItems(outermost:)` gives it for a pane in a tree
  and the pane's own rows otherwise, and every command that takes the selection reads it there:
  `FileCommands.selectedPaths`, `ClipboardCommands.selectedURLs` and so services, drags, Open,
  Open With, Copy Path, Reveal in Finder, Get Info, tags, Quick Actions, user commands and
  Quick Look. The status bar counts the same rows (`selectedCount`). `selectsAcrossFolders`
  went, and with it every gate that read it ([0115](0115-server-shares.md), amended); a
  one-item command (Rename, Show Package Contents, Open in Other Pane) is off for more than one
  row by `Pane.selectedItemCount`, whichever folders hold them. A menu that only asks whether
  anything is selected reads `hasSelection`, which reads no row.
- **A folder holds its rows.** With `outermost`, a row inside a selected expanded folder is
  left out: Move to Trash, Duplicate, Compress, Copy and Move to Other Pane, Copy and Cut queue
  the folder only, since acting on both would trash or move the row twice, or copy it twice
  over. A drag leaves such a row out too (`isInsideSelectedFolder`). The commands that hand
  each item to someone else, not to the queue (tags, Open, Open With, Get Info, Copy Path,
  Reveal in Finder, Quick Look, services, Quick Actions, user commands), take every row.
- **Where a command acts.** Item commands act on each item's own path: Duplicate puts each copy
  beside its item, as Finder does. Folder commands act in the list pane's folder, the window's,
  as TV.2 decided for a selection in one expanded folder: New Folder, Paste and Move Items Here
  (`FileCommands.destination`). Open Terminal, a user command's `$folder` and working folder,
  and Calculate Sizes act on `commandPane`'s folder, which for a selection spanning folders is
  the list pane's too. Compress of items of several folders makes one "Archive.zip" in the
  first item's folder, in row order ([0146](0146-compress.md), amended), and selects it there;
  Duplicate of items of several folders selects nothing, since no one pane lists every copy.
- **Undo.** Operations hold paths ([0072](0072-undo.md)), so the undo of a trash, move or copy
  of rows in several folders puts back exactly the paths it changed, as for any operation;
  `trashTakesARootAndANestedFileAndUndoBringsBothBack` and
  `aFolderAndItsChildSelectedTrashOneItem` check it through a window on a disk image.
- **The cursor after a trash** goes to the next flat row that stays, or the last one before the
  cursor's run when none after does (`ListTree.moveCursorPastSelectionOnceGone`), as
  `Pane+CursorAfterTrash` does in one folder ([0077](0077-selection-history.md)): a row inside a
  selected expanded folder goes with it, so a trashed folder's rows are passed over. It waits
  until the cursor's entry has left its rows, or its folder has closed, and nothing is left
  selected in any folder; a selection made in the tree since cancels it, and a collapse that
  drops rows doesn't count as one. Removing a folder that holds the cursor counts as removing
  the cursor.
- **Drops on nested rows.** A drop on a file of an expanded folder, or between its rows, goes
  into that folder, and the table highlights that folder's row (`folderRow(of:)`), as Finder
  highlights the folder the drop goes into; what it drops is selected there. A drop on a nested
  folder goes into it, and one on a nested app opens with it, as at the top level
  ([0071](0071-drag-and-drop.md), amended).
- **Renaming an expanded folder keeps it expanded**, in every window, announced before it runs.
  The queue hands each operation, as it starts and before it changes anything, to the undo
  history (`FileOperationQueue`'s `willRun`, `UndoHistory.willRun(_:id:)`), the one place a
  rename, its Undo and its Redo all pass: the history tells each window the renames it is about
  to make (`FileOperation.renames`, `reportRenames(to:_:)`, which each `BrowserWindowController`
  follows), and each window tells every list's tree (`ListTree.willRename(_:to:)`). A folder
  remembered as expanded is remembered under its new name in place of its old one, with the
  folders expanded below it at their new paths; its branch, when open, takes the new name and
  keeps the old one among its pending names (`TreeBranch.pendingNames`). Once the history takes
  the operation in, a rename it didn't make, failed, cancelled or refused, is announced the
  other way, latest first, so a chain goes back the way it came, and every rename announced is
  reported ended (`ListTree.renameEnded(_:to:made:)`). A chain of renames is several
  announcements. A rename onto a name that is expanded, remembered, or listed by another item is
  not announced, since it will fail. External renames, by another app, are announced by no one
  and keep nothing.
- **Which rows show a renamed folder.** A branch stays while its folder's rows list its name or
  a pending name. Its pending names go once rows list its name that are newer than its last
  announced rename, with none of its renames still running (`TreeBranch.isSettled(at:)`), and a
  branch at the new path then takes its place: rows from before a rename back, or during one,
  list a name the folder had as its name, so only newer rows can tell. When none of its renames
  was made, nothing on disk changed, so its pending names go as the last one ends. Rows read
  during a rename can miss the folder under every name, as many times as the renames run, before
  or after one ends, so no count tells them from rows of a folder that went: when rows that
  decide miss a renamed folder, the remap looks on disk, off the main thread, under each of its
  names. Rows that miss a folder that is there, or whose rename is running, which the look can
  race, aren't taken (`TreeBranch.skippedVersion`), and the change the rename made, or its end,
  brings newer ones; a folder that is under none of them, with no rename running, went, and is
  forgotten. A rename drops a remap begun before it, as an expand or collapse does, so every
  remap that finishes looked for the names the branch has.
- **Renames only.** A move into another folder keeps nothing, whether it is a drop, a paste,
  Move to Other Pane, or the undo or redo of one, so an expanded folder moved within the tree
  shows collapsed where it lands. The rule is renames only because a rename's old and new names
  are in the same folder's rows, which list one or the other as they catch up; a move's two
  folders have rows of their own, which catch up separately, so keeping a moved folder expanded
  would need a version per folder's rows to tell its arrival from stale rows.
- **Invariants.** The tree holds no rename state of its own: pending names, and the count of
  renames running, live on the branch they belong to, and go with it. A branch's pending names
  are empty once rows newer than its renames list its current name. A collapsed folder is never
  expanded by a rename, an undo or a redo, since only a folder remembered as expanded is
  announced. The announcement path holds windows and trees weakly: the history holds each
  follower weakly, and the queue the history.
- **Known limits.** Each shows a renamed folder collapsed, or its rows late; none loses data.
  A folder remembered as expanded whose rows haven't listed it yet has no branch, so no pending
  names, and rows from before its rename forget it. A server share's location has no path, so
  the look on disk finds nothing there, and rows that miss a renamed folder forget it unless a
  rename is running. A match of an ended rename is by name, so the end of a rename the tree
  refused can lower the count of another rename of the same folder early. Not reproduced, from
  review: a hidden folder renamed, with hidden files then turned off before newer rows list its
  new name, is on disk and never listed, so its folder's rows may be skipped until the next
  rename or collapse; TV.6 tests it. (TV.6 reproduced it, with every later listing skipped,
  and fixed it: see its amendment.)
- **The cursor inside a selected folder.** A cursor on a row inside a selected expanded folder,
  itself unselected, goes past the folder's rows after a trash, as it would from the folder's
  row.
- **Items of one name into one folder.** A copy or move of items of one name from several
  folders into one folder asks the conflict question for each later one, about the earlier
  item that will be there by then (`OperationPlan.transfer`), with Keep Both, Replace and Skip
  as for an item already there, and Undo and Redo exact, since each answer makes the same
  records an item already there does. Only names spelled alike clash so: two that differ only
  by case, on a volume that doesn't tell case apart, still fail the later one as `exists` when
  it runs, as before: telling them apart would need the destination volume's case sensitivity
  read while planning, which this step leaves out.

For Dylan to check by hand against Finder: a drop on a nested file highlights the containing
folder's row (from memory); the archive of items of several folders goes in the first item's
folder (not checked: Finder may pick the window's folder or the common folder), and two items
of one name are refused; Duplicate of items of several folders selects nothing here, where
Finder is believed to select every copy; Copy of a folder and a row inside it puts the folder
alone on the clipboard; the cursor after trashing a whole expanded folder lands on the row
after its rows; an expanded folder dragged into another folder of the same window shows
collapsed there, and after Undo, where only a rename keeps it expanded; two items of one name
moved into one folder ask about the second; an expanded folder renamed several times quickly,
then undone and redone, stays expanded with its expanded folders, in both of two windows; a
folder renamed by another app shows collapsed.

## Amendment: expanded folders remembered, and Undo Selection in a tree (TV.6, 2026-12-08)

- **What is kept.** `TabState.PaneState.expanded` and `History.Entry.expanded` hold the
  folders the tree remembers as expanded, by path: open or closed, the ones kept below a
  collapsed folder among them, and nothing about branches. `TabState` also keeps the names
  selected in each expanded folder's rows, by folder (`nestedSelection`), and the folder whose
  rows hold the cursor (`cursorFolder`, nil for the list's own rows); a Back entry keeps its
  cursor's entry with its folder the same way. Each is stored sorted and left out when empty,
  so a tab with no tree stores what it stored before ([0080](0080-restore-at-launch.md),
  amended). A folder stored twice, among the expanded folders or the nested selections, fails
  to decode.
- **Restoring them is the remembered-folder path.** A restore at launch, Back and Forward make
  the list's tree as the pane starts listing and remember each saved folder under its parent
  folder (`ListTree.restore(expanded:selecting:)`). Each expands as its parent's rows list it,
  and rows that tell forget the rest, as they forget a remembered folder that went or hid, so a
  restore whose folder is gone shows the others, and one that is a file now is forgotten. There
  is no second path. A saved folder not under the list's folder is dropped. Rows the pane has
  in the turn it moves, the recent listings' kept rows on Back, are mapped at once, so the
  folders expand from them before the listing lands. Each folder's saved selection waits for
  its branch and is that pane's selection from the start, so its rows resolve it as they
  resolve any restored selection, dropping names a whole listing lacks; the part with the
  cursor gives the tree its cursor. A selection made in the tree before a folder opens drops
  what is still waiting.
- **A server's own shares** expanded in the server's rows aren't kept: a share's row is named
  for the share, and the path of its mount point doesn't give that name back. The folders kept
  below such a share come back as kept below a collapsed folder.
- **Per pane, not per folder.** Finder keeps a folder's expansion with the folder on disk, so
  every window showing it shows the folder expanded, and it outlasts the window. Here it is the
  pane's: another tab or window at the same folder shows it collapsed, and closing the pane
  forgets it. Keeping it per folder would need a store shared by every pane, with its own rule
  for forgetting; the pane's state already goes through `TabState`.
- **Undo Selection keeps a step per tree selection.** A step in a tree is the tree's whole
  selection: the list's own part, and each expanded folder's part by folder
  (`SelectionHistory.Position.nested`), with the cursor and the anchor only in the parts of
  the panes the tree says hold them. Each choice in the tree's rows, a row key, Home, End,
  Select All, a click, Go to Item, type-to-select or a command's selection, runs in
  `ListTree.choose(by:_:)`, which keeps the selection before it as a step when the choice
  changed a pane's selection or moved the cursor or anchor to another pane. Runs join as
  [0077](0077-selection-history.md) says, with the list's folder as their place, so a held
  Shift-↓ across levels is one step. Restoring resolves each part against its folder's rows
  (`ListTree.restorable`); a part whose folder isn't open, collapsed since or gone, is left out,
  and a cursor or anchor in it goes with it, as a cursor goes with its entry in one folder. A
  step that would then select nothing shown with no cursor shown, or just what is selected
  now, is skipped and dropped. A step from before the first expand restores into the list
  pane alone.
- **A renamed hidden folder hidden before its new name lists.** TV.5's known limit was real,
  and worse than noted: every later listing of the folder's parent missed the folder under
  each of its names while it was on disk, so each was skipped, not only until the next rename.
  Rows that have the folder's entry under its current name but give it no row now count as
  telling: the folder is there and hidden, so it is forgotten as any folder that hides is.
  Rows that still have it under an old name are from before the rename, and its change brings
  newer ones, so they are still skipped
  (`aRenamedHiddenFolderHiddenBeforeItsNewNameListsIsForgotten`).

Known limits: a step names its folders by path, so after a folder in it is renamed, its part
is left out, as a step's entries renamed since are left out in one folder. A split's copy, a
switch to columns and back, and the return from a drag's spring-loaded folders showed the list
with nothing expanded until TV.6b (its amendment).

No bench was run for this step. B1 (`restored-session`) has no tree in its fixture, so it
measures what it did; a restored tree adds a remap off the main thread per expanded folder
and a branch load at `ListingLoad.Priority.visible`, behind the focused pane's.

For Dylan to check by hand against Finder: quit and relaunch with folders expanded two deep
and a nested file selected; Back to a folder left with folders expanded; Finder shows a
folder expanded in a second window too, which this doesn't.

## Amendment: the tree through a view switch, a split and a spring back (TV.6b, 2026-12-08)

A switch to columns, a split and a drag's spring-loaded folders each closed the list's tree, so
the list came back with nothing expanded. Finder keeps a list's expanded folders through a
switch to another view and back. Each now carries the tree as plain values (`Pane.KeptTree`:
the folders remembered as expanded, the names selected in each and the cursor's folder) and
gives it to `Pane.restoreTree`, the path a restore at launch and Back take. There is no second
path. `TabState` reads the same values (`Pane.keptTree`).

- **A switch to columns** keeps the tree in the pane while it is in column mode
  (`Pane.columnKeptTree`), with the list's folder and its own selection at the switch. It is
  the pane's because the list comes back as the same pane; the column trail has no place for
  it, and nothing else outlives the switch. The switch back gives the folders to the restore,
  which keeps those under the list's folder as its rows list them, so a list that comes back at
  another folder keeps only those below it, kept below a collapsed folder when its parent
  isn't expanded. The list takes back its whole selection as it left it, its own rows', its
  expanded folders', the cursor and the anchor, only when it comes back at the folder it left
  with the names selected the columns opened on; the names alone are compared, since the
  columns place their own cursor and anchor. Otherwise the columns' selection is the list's
  alone, so no stale part joins it.
- **Quitting in column mode** saves the kept folders as the pane's expanded folders, without
  the selection in them, and a pane restored in column mode keeps them for the switch to the
  list. Before, they were lost.
- **A split's new pane** restores its source's tree over the rows it copies, so its folders
  expand at once from those rows as their branches list.
- **A spring back** keeps the tree with where the pane was at the first spring
  (`SpringOrigin.tree`) and restores it after the move back, before the filter.
- **The anchor comes back too.** `KeptTree` keeps the anchor and its folder as it keeps the
  cursor, so a selection made with Shift-↓ across levels extends from where it did after a
  switch to columns and back, a split or a spring back. `TabState` and Back keep no anchor, as
  before.

Known limits: a split of a pane in column mode doesn't copy the kept folders, so the copy
switched to the list shows nothing expanded. A navigation in column mode keeps them, so a list
that comes back at a folder above the one it left shows them kept below its collapsed folder.
The names alone decide whether the columns' selection is the one they opened on, so a
selection the user clears inside an expanded folder's column, leaving the list's own names
as they were, comes back with the list. A folder renamed while its pane is in column mode
shows collapsed back in the list: no rename changes the kept tree, so it keeps the old path,
which the restore forgets as its parent's rows don't list it. The rest of the tree comes back.
Moving the kept tree on a rename was cut after three review failures: the kept tree has no
rows to tell an announced rename from a made one, and a switch can fall between the two.

For Dylan to check by hand against Finder: switch a list with folders expanded two deep to
columns and back, with and without changing the selection in between; split such a list; drag
a file over a folder until it springs open, then cancel the drag; quit in column view and switch
to the list after relaunch.

## Amendment: a sort under Select All, and the monitors of Expand All (TV.11, 2026-12-08)

- **The selected rows through a remap.** A pane reports its new rows a queue hop before the
  tree maps them, and the list and the status bar read `ListTree.selectedRows` at that report.
  Each branch keeps the rows its pane had selected in the rows the tree shows, read while those
  were the pane's own rows, with the pane's `selectionVersion` then
  (`TreeBranch.mappedSelection`). While the pane's rows are newer, a selection unchanged since
  that selects as many rows in them shows the kept rows: a sort keeps the entries and the names,
  so they are the same rows. Otherwise, a selection changed since or rows lost to a patch or a
  load, the rows are found by name, work per selected row, as before. Finding them off the main
  thread in the remap doesn't help: the report that reads them comes first. With Select All
  over W2 and 20 folders expanded, the name lookups were most of each sort change's 680 ms
  stall.
- **Monitors for the folders the tree hands out.** The tree keeps the panes that want a folder
  monitor, each branch's as it opens and again when its `monitorGeneration` moves, and
  `PaneViewController` takes only those at each change (`ListTree.takePanesToWatch()`). It
  passed over every expanded folder at each change before, and Expand All brings a change per
  folder, so Expand All on W3's 8,853 folders didn't list in 90 s in the app. A folder whose
  watch fails to start, past the 512 FSEvents streams of a process, lists and shows its rows
  unwatched until TV.9.

Known: Expand All on W3 still stalls the main thread for seconds (TV.8). A sample after this
change puts most of its main-thread time in the list's `refreshRows`, once per branch remap's
report, each re-reading the rows on screen.

## Amendment: ← on a row inside an expanded folder (2026-12-08)

Dylan checked Finder: ← on a row inside an expanded folder selects that folder's row, and a
second ← on that row collapses the folder. This replaces TV.4's "does nothing", which came
from memory. With an expanded folder among the selected rows, ← collapses only the selected
expanded folders, as before. With none, the selection becomes the rows of the expanded
folders holding the selected rows, with the cursor on the first, and nothing collapses
(`ListTree.collapseSelectedFolders(all:)`). So holding ← on a deep row walks it up to the
list's own rows, selecting and then collapsing each folder on the way. Option-← does the same,
and also forgets what was expanded below each collapsed folder it selects or collapses.
