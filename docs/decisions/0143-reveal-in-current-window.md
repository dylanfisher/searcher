# 0143. A reveal from another app goes to the current window's focused pane, as a setting

- **Date:** 2026-11-04
- **Status:** proposed
- **Amends:** [0137](0137-default-file-viewer.md): "Receiving a reveal", which opens a window for
  each folder that no window's focused pane shows.

## Context

Dylan, 2026-11-04: "if another app reveals an item in searcher, it should use existing searcher
window, the active pane, if possible. - but, this should be a setting you can configure".

0137 opens a new window for each reveal whose folder no window shows, so a run of Show in Finder
from a browser's downloads leaves a pile of windows. Finder does the same, but Searcher's windows
hold tabs and split panes worth keeping in one place.

## Decision

- **The setting.** `reveal-in-current-window` in the config file, a bool, on by default, declared
  in `Settings.preferences` with the comment "Show files from other apps in the current window's
  focused pane, not a new window." `Settings.revealsInCurrentWindow` reads it. The General pane
  shows a checkbox under the file viewer's, "Show files from other apps in the current window",
  with the note "Show in Finder, Open With and Dock drops use the front window's focused pane."
  It works whether or not Searcher is the file viewer: Open With and a drop on the Dock icon
  arrive through `application(_:open:)` as a reveal does, and 0137 already treats them alike.
  The General pane grows to 590 points tall for it.
- **Which window.** The most recently active window that isn't minimized: the first workspace in
  `WorkspaceList.workspaces` whose window `isMiniaturized` doesn't hold. The list already moves a
  workspace first as its window becomes key, so no second record of the order is kept. A window
  in the Dock is skipped because moving its pane would change a window the user put away; with no
  other window, a new one opens, as with the setting off.
- **What moves.** The focused pane of that window's selected tab navigates to the item's folder
  with `Pane.navigate(to:selection:)`, which puts the folder it leaves in the pane's Back history
  like any other navigation, and in column view starts the trail again at the folder. As with any
  navigation, the pane's filter is cleared, and a rename open in it closes without renaming. The
  window is brought to the front and the app activates, as 0137 says.
- **A window already showing the folder still wins.** As in 0137, a window whose focused pane
  shows the folder, the most recently active one first, selects the items and lists the folder
  again, so nothing moves that doesn't have to. That holds for a minimized one too, which comes
  out of the Dock: it already shows the folder, and 0137 brought it forward.
- **Several folders.** One reveal can name items in several folders. Which window's focused
  pane shows each folder is read once, before any pane moves, and those folders are shown first,
  each in its window. Of the rest, in the order the reveal names them, the first goes to the
  current window's focused pane, unless that pane shows one of the reveal's folders, which it
  keeps; each other one opens in a new tab of the same window, the last one selected, with its
  items selected. So the current pane is never moved off a folder the same reveal names. The
  window is chosen once per reveal, so a folder shown elsewhere, which brings that window
  forward, doesn't change where the other folders go. With no window to use, the first folder
  opens a window and the others become its tabs. A new tab opens in list view, sorted by Name,
  as a reveal's new window does, not in the view and sort of the pane beside it.
- **During the restore.** A reveal that arrives while the last session is read still waits for
  `restore` (0137). The restore makes its key window's workspace active first, so the held reveal
  moves that window's focused pane.
- **Setting off.** Reveals work as 0137 says: reuse a window whose focused pane shows the folder,
  or open a new window per folder.

## Alternatives considered

- **Open the reveal in a new tab of the current window** rather than moving its focused pane —
  rejected: Dylan asked for the active pane, and a tab per reveal piles up the way windows did.
- **A separate window per extra folder**, as 0137 does — rejected with the setting on: it opens
  the windows the setting exists to avoid.
- **Skip minimized windows when looking for one that shows the folder** — rejected: a window that
  already shows the folder moves nothing, and 0137 already brings it forward.

## Consequences

- With the setting on, a reveal changes the folder of a pane the user was working in. Back
  returns it, and the setting turns it off.
- Tests replace `WorkspaceWindows.windowIsMinimized`, so no test minimizes a window into the Dock.
