# 0145. Open on several items: one open per app, folders in new tabs

- **Date:** 2026-12-07
- **Status:** accepted
- **Amends:** [0035](0035-system-commands.md) (how files go to the system)

## Context

Dylan, 2026-12-07: "opening multiple files should work like finder (like open all on a bunch of
zip files unzips all those files)".

Open (Cmd-O, Cmd-↓, a double-click, the row menu) on several items sent each file to
`SystemActions.openFile` alone: one `NSWorkspace.open(url)` per file, each on a GCD global queue.
Ten zips reached Archive Utility as ten events, and it dropped some while it started or quit.
Every folder of a selection of several was skipped. Finder sends each app one open event holding
all of its files, and opens each selected folder (in a tab, with Open folders in tabs on).

## Decision

- **`SystemActions.openFiles(_:)` replaces `openFile`.** It takes the files in row order.
  Favorites and Open Config File pass one file.
- **One file** opens as before: `NSWorkspace.open(url)`, with no lookup.
- **Several files.** `WorkspaceSystemActions` asks `NSWorkspace.urlForApplication(toOpen:)` for
  each, groups the files by app (`fileOpens`), and calls `open(_:withApplicationAt:)` once per
  app with all of that app's files in the order given. The apps open in the order of their first
  files. A file with no default app opens alone with `NSWorkspace.open(url)`, which shows the
  system's own alert, once per file, as before.
- **Apps open alone.** Launch Services names an app as its own default app. Handing an app to
  itself as a document isn't launching it, so a file whose default app is itself, or whose
  extension is an application type, opens alone with `NSWorkspace.open(url)`, which launches it.
  Other packages (an `.rtfd`, a `.pages`) are grouped with their app as files are
  ([0093](0093-packages-are-files.md)).
- **Threads.** The lookups read each file's type, which blocks on a share that stopped
  answering, so they run on one `BlockingCallThread` for the whole selection
  ([0038](0038-slow-volumes.md)). The opens in an app go back to the main thread, as 0035 has
  them. A file opened alone opens on a `BlockingCallThread` of its own; before this it ran on a
  GCD global queue, which 0038 rules out for a call that can block on a share.
- **Folders in new tabs.** With several items selected, each selected folder opens in a new tab
  of the window, in row order, made from the selected tab's focused pane with
  `Pane.newPane(at:)`, as Open in New Tab makes one ([0056](0056-open-in-new-tab.md)). The pane
  stays where it is. `Pane.openSelection(inNewTabs:)` hands the folders back in one call;
  `NavigationCommands.open` passes `WindowCommands.openInNewTabs`, which Open in New Tab also
  runs, so both add tabs on one route. Each tab goes right after the one before, so they read in
  row order after the window's tab, and the last one added is selected. A pane outside a window
  has no tabs, and opening several folders there traps.
- **Links and packages** in a selection of several go to the system with the files, unresolved,
  as before. A selected unmounted share among others still leaves Open off (`canOpen`,
  [0115](0115-server-shares.md)); mounted shares of a server are folders and open in tabs.
- **One item** opens exactly as before: a folder moves the pane (a column moves into its column),
  a link is checked and opens as what it points to, a file goes to the system.
- **Column view** opens the folders of a selection of several in column view tabs, at each
  folder, and the trail keeps its columns.
- **Open in Other Pane** opens one folder or link only, so it never reaches the several-items
  path; it traps if it does.

## Alternatives considered

- **Keep one open per file, on one thread, in order** — rejected: it's still one event per file,
  and Archive Utility drops events while it starts.
- **`NSWorkspace.open(_:withApplicationAt:)` with every file and no app named** — not possible:
  the call needs an app, and the default app is per file.
- **Group in Browser** — rejected: the lookup is `NSWorkspace`'s, and Browser can't import AppKit.
  The grouping is a static function of the lookup, tested without `NSWorkspace`.
- **Tell an app from its bundle on disk** — rejected: Interface makes no file-system call. The
  extension and the lookup's answer tell an app without one.
- **Select the first new tab** — not done: each tab is added and selected in turn, as Open in New
  Tab does, so the last one ends up selected.
- **Open the folders as windows** — not done: tabs are this app's way to open a folder beside
  another, and 0056 already opens a Cmd-double-clicked folder in a tab.

## Consequences

A selection of several files on a hung share waits on one thread until every lookup returns, and
nothing opens until then. A link to an app whose own name has no `.app` extension, such as one
Homebrew makes, is handed to its app as a document in a selection of several; alone, it launches
as before. Whether Finder selects the first or the last of several new tabs is for Dylan to
check by hand.
