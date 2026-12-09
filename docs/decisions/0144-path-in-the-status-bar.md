# 0144. The focused pane's path in the status bar, the count on its right

- **Date:** 2026-11-04
- **Status:** accepted; amended by [0149](0149-pane-titles.md) (a title row at each pane's top,
  and the top inset it brings back)
- **Amends:** [0026](0026-path-bar.md) (where the bar lives, and which bar is emphasized),
  [0052](0052-pane-status.md) (where the status sits), [0131](0131-status-bar.md) (what the bar
  shows), [0132](0132-glass-path-bar.md) and [0133](0133-flat-translucent-bars.md) (the path
  bar's row over each pane)

## Context

Dylan, 2026-11-04: "lets try putting the breadcrumbs in the status bar area, and move the 1 of
338 selected text to the right. make sure breadcrumbs can't expand over the status text on
right". He chose the focused pane's path only, with no path bar per pane.

Until now each pane had its own 28-point translucent row along its bottom (0133) holding its
`PathBarView` and its `PaneStatusView`, and the list, the columns and the preview kept their last
row and scrollers above it (`pathBarCover`). The window's status bar (0131) was one centered line
under the panes, the focused pane's.

## Decision

- **One path bar per window, in the status bar.** `StatusBarView` holds a `PathBarView` from its
  leading edge and the line right-aligned `Margin.standard` from its trailing edge. Segments,
  clicks, Cmd-clicks, the hover, pressed and focus looks ([0110](0110-interaction-states.md)),
  shrinking and the expanding segment are the bar's own and unchanged.
- **The path never reaches the line.** The path's trailing edge is `StatusBarView.pathGap`
  (`Margin.standard`) before the line's leading edge. The path's intrinsic width is its row with
  every segment at its narrowest (32 points, or less for a shorter title), and it resists
  compression more than the line does, so in a narrow window the path shrinks its middle
  segments first, as 0026 orders them, and the line keeps its width. Only once the path is at its
  narrowest does the line truncate at its tail. Both priorities stay under the window's own size
  (`dragThatCannotResizeWindow`, 490, for the path; `defaultLow` for the line), so neither sets
  how narrow the window can go. A bar narrower than the path's narrowest, the gap and the margin
  gives the line no width (its width has a required floor of 0) and the path the rest, below its
  narrowest, where it clips its row at its trailing edge.
- **The pane keeps the path's timing; the window shows it.** `PaneViewController.path` is the
  pane's place and the root volume's name, moved on as 0026's bar moved: when the place has
  something on screen, never while it loads, and in column view the focused column's folder
  (0052). The window writes the focused pane's into its bar in `showStatus`
  (`PaneViewController.showPath(in:)`), which runs from the pane's `onStatusChange` in the same
  `paneDidChange` that shows the rows, so the bar and the rows still change on one frame, and
  after every command and focus move. `showPath(in:)` also points the bar's clicks at that pane.
  Before a pane's first update lands the bar keeps what it showed and the clicks it had, as the
  line keeps its line: a click in it acts on the pane whose path it shows, which then takes the
  focus, never on the new pane, which has no path to show yet. Clearing the bar instead would
  blank it on every Cmd-Shift-T and new tab until the first rows land. A focus move between
  panes rebuilds the segments once; a move between columns, as before, changes them when the
  column's folder differs.
- **Emphasis.** The bar is always the focused pane's, so `isEmphasized` no longer tells panes
  apart: the bar's titles are `labelColor` while the window is key or main, by 0026's rule, and
  `secondaryLabelColor` otherwise, as other chrome dims in a window in the background. The line
  stays secondary. The pane ring still marks the focused pane in a split.
- **The status goes to a badge per pane.** `PaneStatusView`, the spinner and the slow, offline,
  server or unreadable-names note, stays the pane's own, since each pane of a split can be slow on
  its own share. It sits in `PaneViewController.statusBadge`, a 24-point `.headerView` material
  with 6-point corners, 6 points in from the pane's bottom-right corner over the list's end,
  at most 60% of the pane's width, and hidden whenever the status shows neither spinner nor note
  (`PaneStatusView.isReporting`, `onReportChange`). Drags over it go on to the list or column under
  it, with spring loading and the row-at-a-time scroll, through the same content view the row had
  (`StatusBadgeContent`, 0132's `PathBarGlassContent` renamed), as 0132 and 0133 made them pass
  through the row.
- **No row, no inset.** `pathBarGlass` and `pathBarCover` are gone. The list's, the columns' and
  the preview's last rows scroll to `Margin.standard` above the pane's bottom, their scrollers run
  to it, and Go to Item and the access and error messages center below the header and the bars
  over the list. (2026-12-07: [0149](0149-pane-titles.md) puts a title row over each pane's
  top; the list, the columns and the preview start below it, and the top cover counts it.)
- **Cmd-/ hides the path with the line.** Finder has a separate Show Path Bar (Option-Cmd-P) in
  its View menu; Searcher has no such item, since the path has no other home.

## Alternatives considered

- **Move each pane's own `PathBarView` into the status bar as the focus moves** — rejected:
  reparenting a view on each focus change leaves its hover state behind and needs care when a
  pane moves to another window. One bar fed by the pane's `path` has neither.
- **A path bar per pane in the status bar, side by side** — rejected: Dylan chose the focused
  pane's alone.
- **Keep the line centered and let the path run under it** — rejected: Dylan asked that the path
  never cover the text.
- **Truncate the line before the path shrinks** — rejected: the count is short and read often;
  the path already has a narrow form and tooltips.
- **Keep the per-pane row for the status only** — rejected: a 28-point row across the pane for a
  spinner shown now and then gives back the room the change frees.
- **A separate Show Path Bar setting** — not now: one bar, one toggle, as Dylan asked. Finder's
  item is recorded above if he wants it.

## Consequences

- A split no longer shows the unfocused pane's folder anywhere but its title and its rows; the
  ring and the bar's path say which pane the commands act on.
- The status badge covers the list's bottom-right corner while it shows, the end of the last
  row's Date or Size column included; it shows only while a folder loads past 150 ms, is slow or
  offline, or has a note.
- B6: a focus move between panes rebuilds the bar's segments once, a few buttons. B2's scroll is
  unchanged, with one material view fewer over each list.
- Tests check the frames, the priorities' effect at two widths, the bar following focus between
  panes and columns, clicks and the badge's states. The badge's look, the bar's spacing against
  Finder's and the path's dimming in a background window need a look by hand.
