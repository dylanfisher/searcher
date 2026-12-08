# 0080. Restore at launch: save on a quiet moment, rebuild from the session

- **Date:** 2026-10-23
- **Status:** accepted

## Context

M5a.2 saves every workspace change through `WorkspaceStore` ([0078](0078-workspace-store.md))
and reopens the session's windows at launch. `Tab.state` costs work per selected row (Select All
in W2 names 100k rows), and a pane changes on every load batch, sort and selection, so reading
the state on each change would put that work on the main thread many times a second. B1 (500 ms)
runs from a cold launch to every restored window on screen with the key window's focused pane
showing rows, and the store's read is inside it. A restored folder may be gone, or on a disk or
share that isn't mounted; nothing may wait on it. The store reports problems through a closure,
from its load and from writes in the background, and they must reach the user.

## Decision

- **Changes.** `Pane` reports each change to its tab as well as to its view (`onTabChange`),
  `Tab` reports its layout and panes' changes, and `Workspace.onChange` passes on those and its
  own tab strip's. `WorkspaceWindows` also counts its windows' moves, resizes and key changes,
  and the windows opening, closing and merging. A change only marks the workspace unsaved.
- **Saves.** Once no change has come for `saveDelay` (500 ms), or 5 s after the first unsaved
  change while they keep coming (folder sizes trickling in, a long drag), `WorkspaceWindows`
  reads the state of each unsaved workspace and the session once and hands the store what
  differs from what it last handed it. The store then writes a second later ([0078](0078-workspace-store.md)).
  Each batch is handed over after the one before it, so an older state can't land after a newer
  one. The session lists the windows most recently active first; the first is the key window.
- **Quitting** saves what is unsaved and flushes the store first, inside the shared 2 s quit
  deadline ([0065](0065-operation-queue.md), [0075](0075-ask-before-quitting.md)), then cancels
  file operations and flushes the listing cache as before. Saving first means a copy that is
  slow to cancel can't cost the windows. The three waits share one race helper,
  `FirstToFinish.run`.
- **Launch.** The app delegate starts `WorkspaceStore.load()` as it is made; the store's actor
  reads the files while AppKit finishes launching. Once launched, it waits for that read and
  calls `WorkspaceWindows.restore`, which builds the windows from the session, front window
  first in the list, skipping each ID whose workspace didn't load. The key window's panes are
  made first and its workspace made active, so its focused pane's load is asked for first. No
  session, or none of its workspaces, opens the home window as before. Until `restore` runs,
  nothing is saved (`holdSavesUntilRestore`): a quit in that moment writes nothing, so the
  session on disk stays for the next launch, and a Dock click waits for the restore instead of
  opening a home window. The session as restored is taken as saved, so the first save after
  launch doesn't write it again.
- **Panes** start as saved: folder, view mode, sort, Back and Forward, and the selection by
  name, which the existing load path resolves as the rows arrive; a full listing drops names
  that are gone. A column-mode pane restores one column at its folder with the saved selection
  and cursor, as `TabState` keeps only that folder; several rows selected open no column to
  their right, as in [0041](0041-column-model.md), and neither does a cursor with nothing
  selected. (Amended 2026-10-27: it restored the cursor alone, so a multi-selection came back
  as one row. A split's copy and a switch of view mode carry the whole selection the same
  way.) A folder that isn't there is the missing state (`ListingState.missingFolder`: a
  failed listing with ENOENT or ENOTDIR), shown with its path, and the pane stays at that path.
  An unmounted share's folder lists as missing until M5a.3.
- **Frames.** A saved frame is kept while at least 100 × 22 pt of its title bar is on an
  attached display, so the window can still be dragged; otherwise it is centered on the main
  display and shrunk to fit it.
- **Problems.** Every `StoreProblem` is logged and shown in one `Dialog.alert` as a sheet on the
  front window, its sentence per problem and an OK button, once a window is up. Problems that
  come while it shows, or while no window can take a sheet, wait and show together after.
  It uses `beginSheetModal`, unlike [0076](0076-dialogs.md)'s question sheets: it has one
  button and nothing to keep it up for.

## Alternatives considered

- **Save on every change** — rejected: `Tab.state` per load batch or key press is main-thread
  work proportional to the selection.
- **Save only at quit** — rejected: a crash or a forced quit would lose the whole session.
- **The quit question's app-modal alert for problems** — rejected: at launch it would hold the
  windows behind a modal session, and in the background it would interrupt whatever the user is
  doing in every window.
- **Restore in `applicationWillFinishLaunching`, reading the files there** — rejected: that
  reads on the main thread, which the app never does.

## Consequences

A crash loses the changes of the last 1.5 s, or up to 6 s while changes keep coming: the save
wait plus the store's write delay. Closing the last window and then quitting saves an empty
session, so the next launch opens the home window. The `restored-session` UI bench scenario
times B1 with 3 windows × 2 tabs × 4 panes; it writes the fixture in the same launch, unsynced,
so it times slightly more than a real launch.

## Amendment: the restored session in CI (2026-10-24)

The CI run (`./scripts/bench --ui`) now makes the `restored-session` scenario's 20 launches after
its own 20 and keeps their samples in the same `.build/bench-ui.json`, under their own field
(`UIBenchRecord.restoredSessionLaunch`) and case, "launch → restored windows, key window's
focused pane rows frame", which the scenario run names the same way. `compare-ui` therefore
judges it under the same history as every other UI case: report-only until its p95 stays within
10% across three runs on one branch, then failing over B1's 500 ms. The cold launch's own B1 case
keeps only the CI run's launches.

- **Alternatives considered.** A separate workflow step that runs the scenario and a `compare-ui`
  that merges a second record — rejected: a second file to download, upload and check for
  completeness, and a second argument to `compare-ui`, for the same history. A separate history
  for the scenario — rejected: two histories would need two artifacts or a merged format.
- **Cost.** About a minute more in the bench-ui job: a restored-session launch takes 1 to 3 s,
  as the bench window's launches do ([0022](0022-ui-bench-mode.md)), plus a cold process start.
  The job keeps its 20-minute timeout. Running `--ui` locally costs the same minute more.

## Amendment: a session that didn't load, and the folder history at quit (2026-10-27)

- **A session that didn't load is rebuilt.** Before, a `session.json` that was missing,
  unreadable or discarded for its shape left `restore` with no session, and it deleted every
  window file as a crash's leftover: one bad file cost every window. Now `WorkspaceStore.load()`
  rebuilds the session from the window files that loaded whenever there is no session file or
  it didn't load: the window whose file was written last first, as the key window, and a window
  saved but not yet written before them all; equal dates go by ID, so the order doesn't depend
  on the folder's. The rebuilt session is saved, so the store writes it with its next flush, and
  `restore` opens every window. A file whose date can't be read, though it was just read, counts
  as the oldest and is reported (`undated`); its window is restored either way. The discard or
  read failure is still reported. The same rule covers a crash between a flush's workspace
  writes and its session write, which used to delete the windows just written. Accepted edge: a
  closed window whose file couldn't be deleted (reported as `unforgotten`) comes back in the
  rebuilt session if the session file is lost as well; it takes both failures, each reported.
  - **Alternatives considered.** Keep the window files and open the home window — rejected: the
    files would sit unused until a later save deleted them, so the windows would still be lost.
    Store the window order in each workspace file — rejected: a second copy of the session's one
    fact.
- **Quitting waits for the folder history.** `saveBeforeQuit` waits for `FolderVisits` to hand
  the store its last save before it flushes, so a folder visited just before quitting is in the
  folder history the quit writes.

## Amendment: each restored window laid out once (2026-10-31)

The `restored-session` launch measured 731 ms median, 770 ms p95, over B1's 500 ms, where it was
351 ms on 2026-10-27. Linking the current SDK ([0134](0134-link-against-the-current-sdk.md))
lays AppKit's controls out through SwiftUI view graphs, so each layout pass costs more, and a
sample of the launch showed two passes for every restored window inside `restore`: one when
`BrowserWindowController` sized the window for a new one (`setContentSize`, then `center`), one
when `WorkspaceWindows` moved it to its saved frame. Setting the window's content view
controller resized it a third time, to the split view's own size.

- **A restored window is made at its frame.** `BrowserWindowController` takes the frame, placed
  on the displays as **Frames** says, and the window is made at it before anything is in it. The
  split view is given the window's content size before it goes in, so setting it as the content
  view controller leaves the window's size alone. The window is not resized again before it
  shows, so its toolbar, sidebar and panes are laid out once, in the first display cycle, at the
  size they show at. A new window is made at `Settings.newWindowSize` and centered as before,
  then placed by `WorkspaceWindows` as [0057](0057-windows-and-tear-out.md) says, and is not
  resized while it is built either. The sidebar still collapses only after the window takes the
  split view ([0136](0136-sidebar-glass-to-the-top.md)).
- **Path bar segments are made without `NSButton(title:target:action:)`.** That initializer
  sizes a bordered push button to fit its title, a layout of a view graph for each segment, which
  the bar throws away: it makes the segment borderless and `layout` sizes it. Each restored
  pane with views builds its bar when its rows land: 52 ms of the sampled launch. A segment is now made with `init(frame:)` and
  given the title, target, action and image scaling the initializer gives; a test checks its
  intrinsic size, baseline and cell against a button made the old way.
- **Measured** with `./scripts/bench --ui --scenario restored-session` on an idle machine, 20
  launches each: before, median 731 ms, p95 770 ms; after, median 605 ms, p95 627 ms (605 and
  626 in an earlier run), still over budget. What is left is mostly the first display cycle's
  layout of the three windows, the making of the panes' views, and the windows' toolbars.
- **Alternatives considered.** Making the panes of windows that aren't key lazily — not done:
  it changes what a restored window holds before it shows, which is Dylan's call. Building the
  windows at the default size and deferring the move to their frames until after the first
  display — rejected: the first frame would show them at the wrong size.

## Amendment: a list's expanded folders (TV.6, 2026-12-08)

A list pane's state also keeps the folders expanded in it, by path, the names selected in each
by folder, and the folder holding the cursor; each Back and Forward entry keeps the expanded
folders and its cursor's folder. All are left out when empty, so a pane with no tree stores
what it did. A restored list expands each folder as its parent's rows list it and selects its
saved names as its rows bring them; a folder gone since is dropped and the rest show
([0148](0148-list-tree.md), TV.6 amendment). Finder keeps expansion with each folder on disk;
here it is the pane's, saved with the window.
