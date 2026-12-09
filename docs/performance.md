# Performance

Budgets every change is measured against, the workloads they run on, and how they're checked.
`Sources/Bench/Budget.swift` holds the same numbers for the harness, and a test fails if the two
differ. A budget with one number per workload has one ID per workload there, such as `B2.W1`.

## Reference workloads

| ID | Workload | Where | Source | In CI |
|---|---|---|---|---|
| W1 | Typical folder, ~300 entries (Desktop/Downloads shape) | local | generated | yes |
| W2 | Flat folder, 100k entries: files plus 1% dot files and 1% folders; 20 of the folders hold W1's entries, the rest are empty | local | generated | yes |
| W3 | Deep tree, node_modules shape (~60k files, ~8k dirs) | local | generated | yes |
| W4 | Music library, 3.1k dirs (artist/album/tracks) | SMB, wired 1 GbE | Dylan's NAS | manual |
| W5 | `/` with hidden files shown | local | real | yes |
| W6 | W4 with the share slowed or pulled mid-listing | SMB | Dylan's NAS | manual |
| W7 | External USB disk (exFAT and APFS) | external | real | manual |
| W8 | Copy load, 10 GB: 4 × 2 GB files plus 20k files of ~100 KB | local, to an attached disk image | generated | 2 GB variant |

Generated workloads are built by a script from a fixed seed in a temp folder, so runs repeat.
SMB and external numbers are checked by hand at milestones; CI can't reach the NAS.

## Budgets per interaction

Warm cache unless noted. The budget is the p95 of the runs.

- **B1 cold:** a new app process, not running before; the file-system cache is left warm.
- **B3 cold:** each run opens a different never-opened folder
  (`./scripts/bench --cold-children <dir>`, or to the first rows frame with
  `--ui --scenario cold --path <dir>`), or the share is remounted between runs. The report says
  which.
- **B9:** the process's `phys_footprint` after the listing is loaded, minus before. A second
  case loads W2 in a list pane with its 20 W1-shaped folders expanded, and counts the pane, the
  expanded folders' panes and rows, and the tree's row map.

| ID | Interaction | Workload | Budget |
|---|---|---|---|
| B1 | Cold launch → restored windows visible | — | 500 ms |
| B2 | Open folder → first rows visible | W1 / W2 | 50 ms / 100 ms |
| B3 | Open SMB folder → first rows (cold, album of ~20 entries) | W4 | 150 ms |
| B4 | Revisit SMB folder → cached rows visible | W4 | 16 ms |
| B5 | Fully listed and sorted | W2 / W3 (recursive, for folder sizes) | 500 ms / 2 s |
| B6 | Key → selection moved | W2 | 16 ms |
| B7 | Type-to-filter keystroke → list updated | W2 | 50 ms |
| B8 | Sort column change → redrawn | W2 | 150 ms |
| B9 | Memory per 100k entries | W2 | 60 MB |
| B10 | Main thread blocked while a share is slow or gone | W6 | never > 50 ms |
| B11 | Palette keystroke → list updated, 50k candidates | W3 paths | 50 ms |

No budget or bench covers a folder revisited in the same launch, local or on a share, which
shows its last rows in the move's own frame ([0109](decisions/0109-recent-local-listings.md)):
the UI bench's service keeps no recent listings, so B2 and B6 time real loads and B4 times the
listing cache's rows.

## Regression rule

| Gate | Runs bench | Fails on |
|---|---|---|
| `./scripts/check` | no | — |
| CI | yes | harness p95 over budget; UI bench p95 over budget once its p95s stay within 10% across three consecutive runs (reported until then); a harness case >10% slower than the last run on the same branch, else `main`, is reported, not failed |
| Milestone | manual W4, W6, W7 | any budget miss |

## Measurement

| Budgets | How | Command |
|---|---|---|
| B2–B5, B7–B9, B11 (model part) | In-house harness, release build, W1–W3 and W5, median and p95 of 20 runs | `./scripts/bench` → `.build/bench.json` |
| B1, B6, B10; B2 (open → first rows frame); B7, B8, B11 (key → frame) | In-app timing in a bench mode: launch → first frame committed; open → frame with first rows committed; `NSEvent` timestamp → frame committed over 500 synthetic ↓ presses, 200 of each other row command, 100 Cmd-A presses, 100 patches and 20 reloads landing with every row selected, 100 patches adding a row under Select All, 100 clicks selecting half the rows, 100 patches landing after a Shift-↓ sent while they run, 20 reloads with Cmd-A pressed on the first batch, and the keys of two 12-character type-to-select queries, each its own B6 case; a sort column change, Cmd-Shift-. on and off, Folders First on and off, and two sort keys, each its own B8 case; the five keys of a filter query and the Esc that clears it, one B7 case; in column view on W2 sorted with Folders First, 500 ↓ presses through folder rows, sent faster than the column-open pause as a held key sends them, so each times the selection's frame with the stale column dropped and only the last opens its folder's column ([0094](decisions/0094-column-open-delay.md)), and 100 each of → and ←, three more B6 cases; 500 ↓ presses in the focused pane of a two-pane split and of a 4-pane grid on W2, two more B6 cases, failing if an unfocused pane needs drawing during them; up to 500 ↓ presses on W2 with the operations panel open while the queue copies W8 to an attached APFS disk image (the 2 GB variant in CI), stopping when the copy finishes and keeping only presses whose frame lands before that, at least 50 or the run fails, a B6 case, and the copy's longest stall from its start to its end, a B10 case that passes only with none; 500 ↓ presses on W2 with the workspace sidebar shown, listing five saved workspaces, a B6 case; ten panes opening W2 at once, the focused pane's load asked last, to the frame with the focused pane's first rows, once per launch, a B2.W2 case, with the stalls of the ten-pane load counted (the listing service keeps its last load slot for the focused pane, so this case doesn't wait for a background listing); a main run loop observer times stalls > 50 ms and the watchdog thread captures their stacks | `./scripts/bench --ui` → `.build/bench-ui.json` |
| B1 with restored windows | The UI bench mode's `restored-session` scenario, 20 launches: each writes a saved session of 3 windows × 2 tabs × 4 panes on W1, one pane of the key window's selected tab on W2, each window holding the most Back and Forward steps of its own a window keeps ([0125](decisions/0125-workspace-open-is-a-back-step.md)), into a store in its temporary root, reads it through the app's `WorkspaceStore` off the main actor and rebuilds it with `WorkspaceWindows.restore`; timed from the process start to the frame in which every window is on screen and the key window's focused pane shows rows ([0080](decisions/0080-restore-at-launch.md)); the CI run makes the same 20 launches after its own and keeps them as a B1 case of its record | `./scripts/bench --ui --scenario restored-session` → `.build/bench-ui-restored-session.json`; in CI, `./scripts/bench --ui` → `.build/bench-ui.json` |
| Copy rate, against spike S7 | A 1 GB file copied through `FileCopier` from $TMPDIR to an attached APFS disk image, 10 runs, one untimed warm-up copy first, and the copy removed and the image flushed (`F_FULLFSYNC`) after each, untimed; MB/s at the median time, failing under S7's rate (`CopyFloor.s7`, itself a median) except on CI, where it is reported only; the p95 is printed for information | `./scripts/bench` → `.build/bench.json` |
| B4 for a restored pane on a share | The UI bench mode's `restored-network-pane` scenario, 20 launches on a `--path` folder that has no default: each lists the folder once, untimed, through a listing cache over a store in its temporary root and writes the store's file, then reads a saved session of one window on the folder and the cache's volume file for it off the main actor, as a launch does, and rebuilds the window with `WorkspaceWindows.restore`; timed from the window shown to the frame with its cached rows, the first frame of a fresh process, so it includes setting up the table, its cells and the window's backing store; a pane with no rows as its window is shown fails the launch, and rows of the folder's own listing that beat that frame count ([0081](decisions/0081-restored-network-panes.md)) | `./scripts/bench --ui --scenario restored-network-pane --path <dir>` → `.build/bench-ui-restored-network-pane.json` |
| B2, B6, B8 and B10 with folders expanded in the list | The UI bench mode's `tree` scenario, one launch: W2 in list view with its 20 W1-shaped folders expanded by →, each selected alone first and timed from the key to the frame with its first rows (B2.W1); with them open, 500 ↓ presses in runs of 12 and 13 placed so each crosses into or out of one expanded folder's rows halfway, each key to its frame, and 100 Cmd-A presses, each after an untimed ↓, each to the frame with every row of every folder selected (B6); 20 sort column changes, each to the frame with W2's and every expanded folder's rows re-sorted (B8); it prints how many expanded folders started a folder watch. The `tree-expand-all` scenario, one launch: W3's top folder and the folders in it expanded, untimed, printing their folder watches, then Collapse All, then Option-→ on the top folder, a span from the key to its frame and a second until every folder below is expanded and listed; the longest stall in the two is a B10 case that passes only with none; it prints the folders expanded, how long that took, and the folder watches started ([0148](decisions/0148-list-tree.md)) | `./scripts/bench --ui --scenario tree` → `.build/bench-ui-tree.json`; `./scripts/bench --ui --scenario tree-expand-all` → `.build/bench-ui-tree-expand-all.json` |
| B11 key → frame | The UI bench mode's `palette` scenario, one launch: the palette opened over the bench window with 50,000 synthetic folders shaped like W3's package tree added to its items (made off the main thread, untimed, since the app can't read the bench's W3 list), then five six-letter queries typed a key at a time into the emptied field, each key timed from its timestamp to the frame showing that query's results ([0087](decisions/0087-palette-window.md)) | `./scripts/bench --ui --scenario palette` → `.build/bench-ui-palette.json` |
| B3 cold, B4, B6 and B10 on a share | The UI bench mode, one launch per scenario, on a `--path` folder that has no default: `cold` opens 20 never-opened subfolders once each to their first rows frame (B3, the same subfolders as `--cold-children`; once per mount; run before revisit, since a second run on the same mount passes with warm numbers); `revisit` opens them, then opens each again to the frame with its cached rows (B4); `column-walk` walks the folder in column view with ↓, → and ←, each key to its frame (B6), and fails on any stall after the launch warm-up (B10) | `./scripts/bench --ui --scenario <name> --path <dir>` → `.build/bench-ui-<name>.json`; `--help` lists the scenarios |
| W4, W6, W7 | Same bench modes pointed at the NAS and external disk, run by hand | at milestones |

The stall watchdog also runs in debug builds, so hangs show up in daily use. OSSignposter marks
sit on the same intervals, so Instruments shows them if Xcode is installed later. Rationale:
[0002-performance-measurement](decisions/0002-performance-measurement.md); how the UI bench
launches the app and where its spans end: [0022-ui-bench-mode](decisions/0022-ui-bench-mode.md).
