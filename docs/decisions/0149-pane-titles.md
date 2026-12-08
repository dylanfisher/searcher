# 0149. A title row at the top of every pane; the window titled with its workspace

- **Date:** 2026-12-07
- **Status:** accepted
- **Amends:** [0128](0128-finder-window-chrome.md) (what the window's title shows),
  [0133](0133-flat-translucent-bars.md) (what covers the list's top),
  [0144](0144-path-in-the-status-bar.md) ("No row, no inset")

## Context

Dylan, 2026-12-07: "each window/panel gets its own title that is always visible, at the top of
each panel. right now only the overall window title updates when a panel is focused, but this is
confusing. then, the overall window title can probably be used for somthine else".

The window was titled with the focused pane's `Pane.titleLocation` (0128), so a split showed one
pane's folder and the other's nowhere but in its rows; 0144 had moved the path to the status bar
and taken away the per-pane row along each pane's bottom, and with it the pane's last place that
named its folder. The ring marks the focused pane only while another pane shows.

## Decision

- **A title row per pane.** `PaneViewController.titleView`, a `PaneTitleView`, sits at the top
  of every pane, one pane too: at the pane's safe area's top, so below the toolbar and the tab
  strip, the pane's full width, `PaneTitleView.height` (28 points, `PathBarView.height`, as
  0133's row and the filter bar). It is a flat `NSVisualEffectView` in 0133's material,
  `.headerView` blending within the window, square, drawing no line. It shows the icon and the
  name of `Pane.titleLocation`, the source the window's title and the tab strip use: in column
  view the folder selected alone in the focused column, else the focused column's folder. It
  changes in the same `paneDidChange` that reports `onTitleChange`, so a folder selected in a
  column titles its pane at once, before its column opens (0128).
- **The icon** is the generic folder's type icon from `TypeIconCache`, for any folder, and a
  volume's for a server. The window's title had no icon to reuse, and a folder's own icon (a
  special folder's, a volume's at its mount point) would need a read; the type icon reads
  nothing from the disk. **Dylan to say whether special folders should show their own icons.**
- **The name** is one line, truncated in the middle, and gives way before the pane widens. It
  starts `Margin.standard` from the pane's leading edge after a 16-point icon and a 4-point gap.
- **Emphasis.** The focused pane's title is `labelColor` in semibold and its icon opaque; every
  other pane's is `secondaryLabelColor` in regular with its icon at `Opacity.dimmed`. It follows
  `tab.layout.focused` only, so it holds in a window in the background, under the palette or a
  sheet, and while the sidebar has the keys, where the ring hides: the pane named in bold is the
  one the commands act on. The weight tells the panes apart without the color. The window sets
  it in `markFocusedPane`, with the ring.
- **Accessibility.** The name is a static text element whose value is the name; the icon is not
  an element, as a row's type icon isn't (0040).
- **The list starts below it.** `PaneViewController.topCover` is the safe area's top plus the
  title row's height while the filter bar is hidden, so the list's header and scroller, its
  first row, each column and the preview start below the row, and the rows scroll under it as
  under the toolbar (0133). A pane below another in a split has a cover of the row's height
  alone. With the filter bar shown, the bar sits under the title row and the list under the bar,
  uncovered, as before.
- **Drags and presses.** The row's content is a `StatusBadgeContent`, which hands a drag over
  the row on to the list or column under it, with spring loading, as the badge does (0144); over
  the title row each update scrolls the list up a row instead of down (`scrollsUp`). A press on
  the row takes no press itself and reaches the pane's container, whose `onPress` gives the keys
  to the pane, and the window focuses it as for a press on its rows.
- **The window's title** is the window's saved workspace's name (`Workspace.name`) while it has
  one, and the focused pane's title location otherwise, as before. It changes on each change the
  window shows and when the list of saved workspaces changes (`WorkspaceList.observeSaved`),
  which a save or rename from the name sheet causes with no command in the window. Dylan hasn't
  chosen what the window's title shows now that each pane has its own; this is the default
  taken. **Dylan to choose.**
- **`PaneStatusView`'s badge** stays in the pane's bottom-right corner.

## Alternatives considered

- **Keep the title in the window and mark the focused pane harder** — rejected: Dylan asked for
  a title per pane, always shown.
- **Show the title only with two panes or more** — rejected: Dylan asked for it with one pane
  too, and a row that comes and goes moves the rows each split.
- **The path bar per pane again (0026's row)** — rejected: 0144 chose one path in the status bar.
  The title is one name, not the ancestors.
- **A focus mark by color alone** — rejected: the weight is the system's other standard
  emphasis, costs nothing, and reads without color.
- **A view with a drag-through class of its own** — rejected: `StatusBadgeContent` already hands
  drags on, through the same list clips; one flag picks the scroll's direction.

## Consequences

- Every pane's rows start 28 points lower than with 0144, at rest.
- B6: a selection change that moves the title location sets the label's string and the icon
  view's image from the cache, both only when they differ. The label's width changes, which lays
  out the title row; nothing ties the list's or the columns' frames to it, so the list isn't laid
  out again and no file-system call runs. A focus move sets two rows' color, font and opacity.
  B2's scroll draws one more material view over each list's top.
- Tests check the titles of a split, a column selection retitling its pane alone, the emphasis
  following focus, the row's frame under the toolbar with the header and first row below it, a
  press on the title focusing its pane, a drag over the row scrolling the list up, and the
  window titled with its workspace's name. The material, the weight against Finder's and the
  row's height need a look by hand.
