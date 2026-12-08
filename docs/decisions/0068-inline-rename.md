# 0068. Inline rename: a field beside the table, commit on focus loss, New Folder after select

- **Date:** 2026-10-22
- **Status:** accepted

## Context

M4.7 adds the field Rename opens over the selected row, in the list and in a column
([0066](0066-file-commands.md) left the command and its `editName` hook). The plan says Return
commits through the queue and Esc cancels, but not where the field lives, which part of the name
it selects, what happens when the keys move elsewhere, what the row shows while the rename runs,
or how New Folder knows when to open the field on the folder it made, whose name it learns only
once the operation ends.

## Decision

- **The field sits in the table's clip view**, over the name cell, not in the table. A subview
  of the table would put the table's `runMenuCommand` in the field's responder chain, so
  Cmd-Delete in the field would trash the file being renamed. Beside it, the file commands' menu
  items are off while the field has the keys, as 0066 expects of a text field. The clip view
  scrolls it with the rows.
- **It looks as Finder's does** (amended 2026-10-26, from Dylan's screenshots of Finder's list
  and column views; it replaces a thin plain border, [0076](0076-dialogs.md)). The field is a
  box in the text background color, white in light mode and dark in dark mode, with no bezel,
  border or focus ring. It starts at the name label's origin, in its font and height, so the
  text stays where the name was drawn, and it is as wide as the text plus the editor's padding
  at both ends (2 pt each, as Finder's box), growing as the user types up to the room the name
  has before a badge or chevron; the label under it hides, as the old name would show through.
  The name is in the label color with the system's text selection, light blue under the
  selected base name. Around the box the row keeps its selection in the accent color while the
  field has the keys of the key window: AppKit emphasizes a selection only while the table has
  them, so the list's row views (`ListingRowView`) also emphasize it while the table's
  `keepsSelectionEmphasized` is set. In a window that isn't key, or once the keys have left,
  the row turns grey and the box stays as it is. The field edits in an editor of its own,
  apart from the window's editor that every other text field in it uses. That editor outlives
  each edit, so the window's undo manager, which holds only text fields' typing, is emptied as
  an edit ends and as the next begins: Undo in a rename never replays another rename's typing.
  (Amended again 2026-10-26, RN.2: the first amendment drew the name white on the accent row
  with no box, from a misread of the screenshots; Finder draws the white box over the accent
  row.)
- **What is selected:** a file's name up to the extension `UniqueName.split` finds, so it splits
  as Finder's copy names do ("song.flac" selects "song", "archive.tar.gz" selects "archive.tar");
  a folder's whole name. `split` is now public for this.
- **Checks:** `FileNameRule` before anything is queued; its reason shows under the field and
  the field stays open. A rename the queue fails, such as onto a taken name, reopens the field
  with the typed name and the reason. An unchanged name closes the field with nothing queued.
- **While the rename runs** the field stays over the old row, showing the new name and not
  editable, and the table takes the keys back. It closes once the rows no longer list the old
  name, which is when the monitor's patch brings the new one; `FileCommands.rename` then selects
  it. If the old name is still listed 2 s after the rename is done, the pane lists the folder
  again and the field closes when that listing lands, or after another 2 s. Return in these
  states does nothing: the row still shows a name that no longer exists.
- **Keys moving elsewhere** (a click, Tab) rename as Return does, as Finder does; Esc still
  closes the field with nothing renamed (amended 2026-10-23, at Dylan's ask to match Finder). The
  keys stay where they went while the rename runs. An unchanged name closes the field. As in
  Finder, an emptied name puts the old one back. A name `FileNameRule` refuses, and a rename the
  queue fails, take the keys back to the field with the reason under it: Finder shows the reason
  in an alert and, once it is dismissed, edits the name again, so both end with the user editing
  the name they typed. The field shows it inline, as on Return, rather than in an alert.
  - **Re-entrancy:** Return, Esc and closing the field each move the keys themselves after
    leaving the editing state, so the end of editing that causes is ignored. A focus-loss commit
    doesn't move the keys back to the table, since the window is in the middle of handing them
    to the view clicked; taking them back for a refused name waits a turn of the main actor for
    the same reason, as a first responder set mid-hand-off is replaced by the view clicked.
  - **A click that also changes folder** closes the field before the rename starts; the rename is
    then dropped rather than run in the new folder, since `FileCommands.rename` names the entry
    in the pane's folder. (Amended 2026-10-26, from SB.4's review: a click in the sidebar
    renamed nothing once the sidebar stopped taking the keys, where Finder commits.) A press
    on the sidebar gives the keys from the field to the pane's list at the mouse down, and
    opens its row a turn of the main actor later, so the rename starts first and lands even
    when the row takes the pane to another folder
    ([0107](0107-sidebar-favorites.md)).
- **New Folder** edits the new folder's name through the context's `editName`, once the pane
  selects it. `Pane.select(_:whenListedAtSelectionVersion:then:)` runs the closure only when it
  selects the names, so a New Folder that makes nothing, or whose names the user's selection
  overrides, opens nothing. (Amended 2026-10-26, Dylan: "creating a new folder should
  automatically highlight the new folder name". In a column the field closed as it opened: the
  pane's change that lists the folder handed the keys back to the table. The focused column's
  field now keeps them, and New Folder into a selected folder opens the field in that folder's
  column; [0111](0111-column-view-target-folder.md).)

## Alternatives considered

- **Edit the cell's own text field with `editColumn(_:row:with:select:)`** — rejected: a patch
  refills cells in place and reused cells show other rows, so the text being typed could be
  overwritten; and the cell is in the table's responder chain.
- **Close the field with nothing renamed when the keys move elsewhere** — the first choice,
  since a commit with no Return could rename a file the user only meant to look at. Replaced by
  Finder's behavior on 2026-10-23.
- **An alert for a refused name on focus loss, as Finder shows** — rejected: the reason already
  shows under the field, and an alert would be a second way to say the same thing.
- **Open the field on any single new name selected after a change** — rejected: Duplicate also
  selects a new name, and Finder doesn't rename after Duplicate.
- **Watch the selection in Interface after New Folder runs** — rejected: Interface can't see the
  operation end, so a New Folder that failed left a watch that opened the field on a file another
  app made later.
- **A field with a white background and a border over the row** — the first look, shown at once
  so no focus ring animated in. Replaced by Finder's look on 2026-10-26: the white box sat wider
  than the name and off the label's position, and the row turned grey under it.
- **Pass the queue to the field when the context is built** — the context's `editName` takes no
  arguments, so the pane's hook reads the queue from its own context when Rename runs.

## Consequences

The field's frame comes from the table's cell geometry (`ListingViewController.nameFrame`), which
shares with the cells where a name ends before a badge or chevron, so a change to the name
cell's layout moves the field with it. Every row of a list or column is a `ListingRowView`, made
through `makeView(withIdentifier:)` so the table can reuse it. The window passes the app's queue
([0067](0067-operations-panel.md)); a pane without one has Rename and New Folder off, so the
field can't be reached, and the tests run the commands with a queue of their own. If the old
row vanishes while the rename runs, the field closes and a failure then isn't shown in the
field; the operations panel shows it. On a volume that reports no changes the field shows the
new name over the old row for up to 4 s.

Amendment (TV.4, 2026-12-07): the field opens on the one selected entry of `Pane.commandPane`,
which for a row of an expanded folder is that folder's pane, and renames in it; it finds its
row through the list's tree and hides that pane's label only. `nameFrame(atRow:)` adds the
row's disclosure room and indent, so the field sits over a nested row's name
([0148](0148-list-tree.md)).
