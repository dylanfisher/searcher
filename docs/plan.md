# Searcher build plan

Built by the process in `tmp/planning-plan.md`. Budgets: `docs/performance.md`. Decisions:
`docs/decisions/`. Features: `tmp/features.md`. Behavior and keys:
`tmp/behavior.md`.

## Budgets

Workloads W1–W8, budgets B1–B11, the regression rule and measurement live in
[docs/performance.md](../docs/performance.md).

## Spike results

Spike code lives in `tmp/spikes/<name>/` (gitignored); raw output sits next to it.

### S1 — Enumeration

Apple M5 Max, macOS 26.6, internal SSD, warm cache; release build; median / p95 of 20 runs.
Attributes read: name, type, size, mtime.

| Method | W1 full | W2 first 500 | W2 full | W2 footprint Δ | W3 walk |
|---|---|---|---|---|---|
| `FileManager` paths + `attributesOfItem` | 4.5 ms | 165 ms | 1,677 ms | 6 MB | — |
| `FileManager` URLs + resource keys | 0.83 ms | 165 ms | 348 ms | 69 MB | 341 ms (enumerator) |
| `readdir` + `fstatat` (Swift) | 0.25 ms | 0.9 ms | 155 ms | ~0 | 155 ms (`fts`) |
| `getattrlistbulk` (Swift) | 0.12 ms | 2.8 ms | 99 ms | ~0 | 142 ms |
| `getattrlistbulk` (C) + Swift strings | 0.12 ms | 2.7 ms | 98 ms | 1 MB | — |
| `getattrlistbulk` (C), no strings | 0.11 ms | 2.7 ms | 96 ms | ~0 | — |

- Swift `getattrlistbulk` is within 2% of C. **No C target for enumeration.**
- `FileManager` URL listing returns nothing until the whole folder is read, and holds 69 MB for
  100k entries. Not usable for B2/B9.
- `getattrlistbulk` first batch arrives after one 256 KB buffer (~2k entries); a smaller first
  buffer would get first rows sooner if needed.
- Correctness: all methods agree on W1, W2 and W3. Two differences at `/`: symlink size (fixed:
  size only for regular files), and firmlinked folders (`/Applications`, `/Users`) report the
  System volume stub's mtime, where `FileManager` and `fstatat` report the Data volume folder's.
  The lister must `stat` firmlinked entries at the volume root.

SMB, `/Volumes/music` on HAL9000, wired 1 GbE. Album folders: 15 distinct, never-opened folders
per method. Library root: 3,179 entries, 5 runs.

| Method | Cold album median / p95 | Library root full | Library root after 150 s idle |
|---|---|---|---|
| `FileManager` paths + `attributesOfItem` | 17.7 / 60.8 ms | 82 ms | 78 ms |
| `FileManager` URLs + resource keys | 4.3 / 10.0 ms | 9.5 ms | 11 ms |
| `readdir` + `fstatat` | 4.7 / 22.4 ms | 2.9 ms | 3.7 ms |
| `getattrlistbulk` (Swift) | 3.6 / 5.8 ms | 1.5 ms | 1.7 ms |

Recursive walk of `library-tagged` (16,349 entries, 503 GB): `FileManager` 12.6 s, `fts` 10.7 s,
`getattrlistbulk` 11.1 s.

- Listing is not what makes Finder slow on this share: the 3.2k-entry root lists in under 2 ms
  and a cold album in under 6 ms (p95), against budgets of 150 ms (B3) and 16 ms (B4).
  Suspects for the slowness: per-file icons, thumbnails, extended attributes and `.DS_Store`
  reads, each a round trip. S2 measures those.
- The library root couldn't be measured fully cold: the smbfs client cache survived 150 s idle.
  A cold number needs a remount; left for the W4 manual check at Milestone 0.
- Recursive walks over SMB cost ~0.7 ms per entry whatever the method, so they're bound by round
  trips. Folder sizes on shares (item 23) have to be background, cancelable and cached. S4 tests
  whether walking several folders at once helps.

**Decision:** enumerate with `getattrlistbulk` in Swift, in Base. No C target. Record:
`docs/decisions/0003-enumeration.md`.

### S2 — Listing view

View-based `NSTableView`, plain data source, 4 columns (name with icon, date, size, kind), W2
(100k rows), 1100×800 window, release build. Per-key numbers are main-thread work including
layout, draw and `CATransaction.flush`.

| Measure | Result | Budget |
|---|---|---|
| ↓ ×500, per key median / p95 / max | 1.6 / 1.9 / 6.1 ms | B6 16 ms ✓ |
| 10 rows ×200, per step median / p95 | 4.1 / 4.5 ms | B6 ✓ |
| Held ↓ for 300 real frames at 120 Hz | 0–2 dropped, work p95 0.8 ms | B6 ✓ |
| Jump to last / first row | 11 / 10 ms | B6 ✓ |
| `reloadData` → first frame | 38 ms | — |
| Sort by size / date, incl. redraw | 57 / 49 ms | B8 150 ms ✓ |
| Sort by name, `localizedStandardCompare`, incl. redraw | 370 ms | B8 ✗ |
| Same, 16-way parallel + merge | 489 ms (slower; compares contend) | B8 ✗ |
| Sort by name, precomputed folded key: build / sort / incl. redraw | 42 / 30 / 90 ms | B8 ✓ |
| Folded-key order vs. `localizedStandardCompare` on W2 names | 0 of 99,999 pairs differ | — |
| Footprint: row models / models + table | 16.5 / 28 MB | B9 60 MB ✓ |

Per-row extras, per row median / p95 (W1 local; SMB `library` root, 300 distinct folders per
method; SMB album of 16 audio files):

| Per row | Local | SMB folders | SMB album |
|---|---|---|---|
| Icon per file (`NSWorkspace.icon(forFile:)`) + draw | 0.10 / 6.6 ms | 0.06 / 0.10 ms | 0.07 / 1.9 ms |
| Icon per type (cached `UTType`) + draw | 0.03 / 0.06 ms | 0.03 / 0.03 ms | 0.03 / 0.06 ms |
| Kind via URL `localizedTypeDescription` | 0.04 ms | 0.04 ms | 0.04 / 0.53 ms |
| `listxattr` / FinderInfo / Finder tags | ≤ 0.03 ms | ≤ 0.03 ms | ≤ 0.04 ms |
| Quick Look thumbnail, 64 pt | 10 / 14 ms | — | **85 / 125 ms** |

- A plain data source on view-based `NSTableView` meets B6 with a 10× margin. No custom view.
- Name sort needs a sort key built once per entry, off the main thread, when the listing
  arrives. The folded key matched Finder's order on W2, but W2 names are mostly ASCII; Milestone 0
  needs a test corpus with non-Latin scripts, emoji, punctuation and long digit runs.
- On the share, icons, kind, xattrs and tags cost about as much as on local disk once the folder is
  listed. Thumbnails are the expensive part: 85 ms each, because Quick Look reads file data over
  the network. Finder's list view shows thumbnail icons by default, which is the likeliest cause
  of its slowness on this share.
- **Decision:** list and column views use per-type icons only. Thumbnails appear only in Quick
  Look and the gallery (later), loaded off the main thread, cancelable, cached. Record:
  `docs/decisions/0004-listing-view.md`.
- Listing W2 inside the app process took 162 ms vs. 99 ms in S1's CLI. Still within B5; S4
  looks at why.

### S3 — Change watching

FSEvents with file-level events (latency 0 and 100 ms) vs. one `DispatchSource` (vnode) per
folder. Local: internal SSD. SMB: `/Volumes/main/searcher-spike`, changes made from this Mac.

| Measure | FSEvents 0 ms | FSEvents 100 ms | vnode per folder |
|---|---|---|---|
| Create → event, local, median / p95 | 11.0 / 11.5 ms | 11.3 / 11.5 ms | 0.18 / 0.25 ms |
| Create → event, SMB (this Mac), median / p95 | 15.0 / 15.6 ms | 14.6 / 15.1 ms | 3.1 / 3.9 ms |
| Burst of 1,000 creates, local: callbacks / paths | 61 / 1,001 | 36 / 1,001 | 973 / 973 (folder only) |
| What the event names | the file and change kind | the file and change kind | only the folder |
| Open fds for 100 folders | 0 | 0 | 100 |
| 100 folders, one change each: CPU, local / SMB | — | 6.9 / 16.7 ms | 11.4 / 18.2 ms |

- Both deliver every change made from this Mac, locally and on SMB.
- FSEvents names each changed file, so a pane can patch its listing instead of re-listing; vnode
  only says "this folder changed", which on a 100k folder means a 100 ms re-list per burst.
  FSEvents also costs no file descriptors, which matters with many panes and tabs restored.
- FSEvents adds ~11 ms of latency; well under anything a user sees.

Changes made **on the NAS** (over SSH to HAL9000), Synology SMB, watched from this Mac:

| Setup | Remote changes seen |
|---|---|
| vnode on the folder, alone or alongside FSEvents | yes, ~1 s after the change; names only the folder |
| FSEvents on the same folder while a vnode watcher was also open | yes, same timing |
| FSEvents alone: one stream on the parent, one per folder (50), or one on a single folder | **no events at all** |
| vnode, 50 folders watched at once | 50 / 50 |
| Re-listing the folder after an event | 0.4 ms (small folder); 1.5 ms for the 3.2k `library` root (S1) |

- smbfs asks the server for change notifications only for folders with a kqueue/vnode watch.
  FSEvents alone never sees changes made by other machines; the earlier "FSEvents works" result
  only happened because a vnode watcher was open on the same folder.
- **Decision:** local volumes use FSEvents (file-level paths, no fds). Network volumes use one
  vnode `DispatchSource` per folder shown in a pane, and re-list the folder on each event. A pane
  also re-lists when it regains focus, for servers that don't send change notifications. Record:
  `docs/decisions/0005-change-watching.md`.
- Untested: a server without change-notify support, and how smbfs behaves with hundreds of
  watched folders. Both go into the W6 manual check.

### S4 — Concurrency shape

The first runs overlapped with another app using ~470% CPU; the tables below are from the rerun
on an idle machine (S1's W2 listing back at 105 ms), window on the 60 Hz secondary display.
Watchdog numbers are from the loaded run; they don't depend on load.

| Measure (one pane, W2, userInitiated) | Result |
|---|---|
| List (`getattrlistbulk`) | 108 ms |
| Sort keys, one thread / 8 chunks in parallel | 40 / 8.1 ms |
| Sort indexes by key | 33 ms |
| Keys (parallel) + sort + build rows | 44 ms |
| First rows, no first batch / 200-entry first batch | 163 ms / 7–9 ms (B2 100 ms: needs the first batch) |
| All rows sorted and shown | 159–173 ms (B5 500 ms ✓) |
| Main-thread apply per batch | ≤ 0.7 ms |
| Listing at background QoS vs. userInitiated (no load) | ~2× slower (348 vs. 181 ms) |

Ten panes loading W2 at once (100k entries each, 200-entry first batch, two runs each):

| Shape | First rows median / max | All sorted median / max | Dropped frames (60 Hz) | CPU |
|---|---|---|---|---|
| Actor per pane, unbounded (any priority) | 21–50 / 56–86 ms | 607–714 / 625–725 ms | 0–1 per run, up to 54 ms | 2.5 s |
| At most 4 at once, userInitiated | 340–399 / 687–719 ms | 681–707 / 893–910 ms | 0 | 2.1 s |
| At most 2 at once | 520–567 / 1,043–1,060 ms | 773–799 / 1,255–1,322 ms | 0 | 2.2 s |
| One shared service actor (serial) | 755–770 / 1,360–1,432 ms | 893–929 / 1,510–1,573 ms | 0 | 2.1 s |

Stall watchdog (background thread pings the main queue every 5 ms; no reply in 50 ms = stall):

| Measure | Result |
|---|---|
| Stalls detected | 14 of 20 |
| Main-thread stack capture (suspend, walk frame pointers, resume) | 0.03 ms median, 0.07 ms max |
| Stack names the stalling function | busy stall 5 of 10; sleep stall 0 of 10 (tail call into `usleep` drops the frame, but the caller's timer closure shows) |
| Process CPU over 5 s idle with the watchdog running | 4.6 ms (0.1%) |

- A small sorted first batch, then the full sorted listing, meets B2 with a wide margin. The
  rows reorder once when the full listing arrives.
- Unbounded parallel loading drops an occasional frame with 10 huge folders; a limit of 4 removes
  the drops at the same total time but delays first rows for queued panes. Task priority made no
  measurable difference. Ten 100k folders at once is the extreme case; typical folders (W1) list
  in 0.1 ms, so the limit only matters at restore time.
- Key building is parallel; sorting indexes, not rows.
- Background QoS is too slow for listing; use userInitiated.
- In-process stack capture is cheap enough to leave on in debug builds. Detection missed 6 of 20;
  Milestone 0 should time stalls with a main run loop observer (before/after waiting), and use
  the watchdog thread only to capture the stack of a stall in progress.
- Benchmark fixture folders need `.metadata_never_index`, so Spotlight indexing doesn't skew runs.

Recursive walks over SMB, 300 distinct artist folders per level (~4k entries each):

| Concurrent walks | 1 | 4 | 8 | 16 |
|---|---|---|---|---|
| Entries / s | 1,115 | 1,980 | 1,941 | 2,035 |

- Four concurrent walks are 1.8× faster than one; more adds nothing. Folder sizes on shares
  use 4 walks at once.

**Decision:** one listing service with a work queue, at most 4 loads at once, userInitiated
QoS; the focused pane's load jumps the queue. Each load sends a sorted 200-entry first batch, then
the full sorted listing; sort keys are built in parallel. Folder-size walks are a separate,
cancelable queue at utility QoS, 4 at once. Record: `docs/decisions/0006-concurrency-shape.md`.

### S5 — Layout tree

`Layout` is a value type in a Foundation-only target (stands in for Browser): binary split tree,
focused pane, focus history, zoom. Operations: split, close, focus/move by direction, resize,
set ratio, equalize, zoom; `frames(in:gap:)` and `dividers(in:gap:)` compute all geometry.

- 14 Swift Testing tests pass without a window, including 200 random 12–41-edit sequences that
  check every pane appears once, focus and history stay valid, and frames tile the rect.
- Focus by direction works from model geometry alone (2×2 grid, L-shape, ties broken by recency).
- JSON round trip works; a 4-pane layout is 334 bytes.
- Foundation alone doesn't expose `CGRect`'s members; the model uses its own `Rect`, and Interface
  converts. Keeps Browser free of CoreGraphics.

Rendering, 200 random layouts, compared with the model's frames (1 pt dividers):

| Panes | `NSSplitView` tree: apply / max error / after resize | Frame view: apply / max error / after resize |
|---|---|---|
| 2 | 2.0 ms / 0.1 / 250 pt | 0.34 ms / 0 / 0 pt |
| 5 | 5.9 ms / 0.4 / 250 pt | 0.52 ms / 0 / 0 pt |
| 8 | 10.6 ms / 0.4 / 350 pt | 0.61 ms / 0 / 0 pt |
| 9+ | 17.5 ms (max 40) / 473 / 393 pt | 0.87 ms / 2 / 2 pt |

- Nested `NSSplitView`s don't hold the model's ratios: a window resize gives the extra space to
  one subview, deep trees don't take their positions, and AppKit logs ambiguous layout. Re-applying
  ratios in `layout()` didn't fix it.
- A single view that sets each pane's frame from `frames(in:)`, draws dividers from
  `dividers(in:)` and handles divider drags itself matches the model exactly, applies in under
  1 ms, and a drag updates the model ratio exactly.
- The 2 pt error at 9+ panes is from panes with negative size: random splits produced 6 negative
  frames in 200 layouts. The model needs a minimum pane size; split and resize take the container
  size and refuse or clamp below it.
- Losing `NSSplitView` means writing divider cursors and divider accessibility elements by hand.

**Decision:** the layout tree lives in Browser as a pure value type that computes all geometry.
Interface renders it with one frame-based view, not nested `NSSplitView`s. Record:
`docs/decisions/0007-layout-tree.md`.

### S6 — Default folder handler

A stub app claiming `public.folder` as Viewer, registered with Launch Services; each request
logged. Baseline before and after: `public.folder` viewer = Archive Utility, editor = Finder, no
explicit user entry; `NSFileViewer` unset.

| Request | Launch Services default for `public.folder` set to stub | `NSFileViewer` set to stub |
|---|---|---|
| `LSSetDefaultRoleHandlerForContentType` | refused, `-50`; nothing changed | — |
| `NSWorkspace.activateFileViewerSelecting` (most apps' "Show in Finder") | Finder | **stub**, as open-documents with the file |
| `open -R <file>` | Finder | **stub**, same |
| `open <folder>` | Finder | Finder |
| `NSWorkspace.open(<folder>)` | Finder | Finder |

- macOS won't hand folders to another app. Opening a folder from the Dock, Terminal or another
  app always goes to Finder.
- "Reveal" can go to Searcher: `defaults write -g NSFileViewer -string <bundle id>`, the setting
  Path Finder and ForkLift use. Searcher receives it as an open-documents event for the file and
  should show its folder with the file selected. Apps that script Finder directly still get
  Finder.
- **Decision:** 18c becomes "Reveal in Finder from other apps opens Searcher", an opt-in setting
  that writes `NSFileViewer` and removes it when turned off. Opening folders from elsewhere stays
  with Finder. Tag stays **later**; Phase 5 can move it.

### Carried into Milestone 0 (no spike needed)

| Unknown | Where it's settled |
|---|---|
| Cold listing of the 3.2k `library` root (needs a remount) | W4 manual check |
| SMB server without change notifications; hundreds of watched folders | W6 manual check |
| Sort-key order vs. Finder on non-Latin, emoji and punctuation names | Test corpus in the sort-key step |
| Stall timing with a run loop observer instead of pings | Watchdog step |
| Minimum pane size in the layout model | Layout step |
| Divider cursors and accessibility without `NSSplitView` | Layout view step |

### S7 — Copy engine and trash

Mac17,6 (M5 Max, 48 GB, macOS 26.6.2), 2026-10-22, 3 runs each at full scale, from the boot
volume to an attached 64 GB APFS sparse image, source warm in the page cache
(`tmp/spikes/s7-file-ops/run.sh 3`; tables in `results-20261022-152412.md` there).

| Method | 2 GiB file MB/s | 20k small MB/s | W8 MB/s | progress step | cancel ms (2 GiB) | partial on cancel |
|---|---|---|---|---|---|---|
| copyfile ALL | 1175 | 487 | 453 | 1 MiB | 1.9 | removed |
| copyfile ALL + CLONE | 1197 | 191 | 407 | 1 MiB | 1.1 | removed |
| copyfile ALL, 8 MiB blocks | 1250 | 132 | 426 | 8 MiB | 2.6 | removed |
| FileManager.copyItem | 1206 | 135 | 411 | per item (2.87 s longest gap on W8) | not possible | — |
| read/write loop, 1 MiB | 1351 | 131 | 657 | 1 MiB | 12.6 | left |

- Pause: blocking in the progress callback for 2 s paused every copyfile variant and the loop with
  no growth; the file completed intact. FileManager can't pause within a file.
- Same-volume clone: copyfile CLONE and FileManager clone a 2 GiB file in under 1 ms with all of it
  shared; 20k files in about 1.6 s. copyfile without CLONE copies the bytes.
- Metadata: every method kept xattrs, Finder tags, quarantine, ACLs, mtime, mode, the hidden flag,
  symlinks, dangling symlinks and packages. None kept birthtime.
- Trash, 1,000 files: FileManager.trashItem 0.21 s, NSWorkspace.recycle 0.22–0.23 s, on the boot
  volume and the image. Every result URL exists (`~/.Trash`, `<volume>/.Trashes/501`); Put Back
  data is on 1 of 20 at once and 20 of 20 after 3 s. Cleanup left nothing in the Trash.
- 5-run copy pass (16:18): W8 copyfile ALL 801 MB/s (414–1119), loop 388 (366–883); the image
  swings about 2× between runs, so the 3-run loop lead isn't real. Engine: copyfile.
- Not measured yet (Dylan): W7 APFS and exFAT, the share (W4 album, 2 GB folder, server-side copy,
  60 s pause on SMB, trash on SMB and exFAT), and Finder's Put Back by hand.

## Milestones

Each milestone ships something usable day to day and has to meet the budgets it names. Item
numbers refer to `tmp/features.md`.

| M | Name | Musts | Shoulds | Budgets (new or re-checked) | Try it on |
|---|---|---|---|---|---|
| 0 | Base: one pane, one window | 1, 19, 17a, 30, listing engine, watching, harness | — | B1 (launch → first window), B2, B3, B5 (W2), B6, B8, B9 | Browsing local folders with the mouse and Cmd-↓/↑ |
| 1 | Keyboard browsing (local) | 8, 9, 10, 24, 25, 15a, 16 | 29, 31, 33 (list view) | B6 (row keys, type-to-select), B7, B8 (folders-first, hidden toggle) | Projects, Downloads, Desktop by keyboard, Quick Look |
| 2 | Music library | 2, 22, 6 | 23, 33 (column view) | B3, B4, B10 on W4/W6 by hand; W7 by hand; B5 (W3) for folder sizes | `/Volumes/music/library` in column view, share pulled mid-listing |
| 3 | Panes and tabs | 5a, 5b | tear-out commands | B2 for the focused pane while 10 panes load; B6 with a split open; B9 per pane | Two folders side by side, tiled project layouts |
| 4 | File operations | 13, 26, 27, 18a | 28, 18b, F-key preset | B10 during a 10 GB copy; B6 while the queue runs | Sorting downloads into the library, copying to the NAS |
| 5a | Workspaces and palette | 3, 4, 12 | — | B1 in full (restored windows); B4 for restored SMB panes; B11 | Daily driver: saved project workspaces, Cmd-K for everything |
| 5b | Settings, search and scripts | — | 32, 11, 15b, 17b, 20 | none new; B1, B10, B11 re-checked with config, scripts and search | Own config file and rebound keys, a script (search on hold) |

Budgets are cumulative: CI re-runs every earlier budget at each milestone. M5b starts after a
week of real restores on M5a.

Later, not scheduled: 7 gallery view, 14 batch rename, 18c reveal from other apps, 20 user
scripts in JavaScript (M5b.6; CC.1's config commands instead, 2026-10-31), 21 built-in
integrations.

## Steps

One block per step: goal, tiers, files, dependencies, the test that proves it, the budget it
checks, and done criteria beyond `./scripts/check`. Keys are in `tmp/behavior.md`; steps name the
table instead of restating it where they can.

Rules for every step:

- **Keys are commands.** Every key is a registered command in `CommandRegistry` (M0.8). A command
  that needs AppKit declares a protocol in Browser and gets its AppKit side in Interface. Menus are
  built only by `MainMenuBuilder` (M1.1), row context menus only by `ContextMenuBuilder` (M4.10).
  While a text field is first responder, its editing keys (Cmd-C/V/X/A/Z and arrows) go to the
  field editor, not the registry (M1.1).
- **Command sets.** Every command set is listed once in `Sources/Browser/AppCommands.swift`
  (M0.12). `AppCommandsTests` registers all of them and fails on a duplicate ID or chord, so every
  step that adds a command runs it.
- **Budgets.** Code reads budget numbers only from `Sources/Bench/Budget.swift` (M0.1a); `BudgetTests` keeps it equal to `docs/performance.md`. Harness cases go
  in `Sources/Bench/`, UI cases in `Sources/Searcher/UIBench.swift` (M0.15). Benches run alone:
  nothing else is in flight while one runs. A bench step (Runs says "alone (bench step)") is one
  whose Done when needs a bench run; it starts only with no other step in flight, and its brief
  lets its builder and reviewer run `./scripts/bench`. Otherwise builders and reviewers don't run
  benches, and the orchestrator runs a step's bench after its commit, with no other step in flight.
- **Settings.** Read only in `Sources/Browser/Settings.swift` (M1.4). From M5b.1 it reads both the
  config file and the in-app toggles in `UserDefaults`. The app never edits an existing config
  file.
- **Test support.** `Sources/TestSupport/` is a library target that only test targets depend on
  (M0.5 creates it and adds it to `docs/map.md`). It holds `GatedLister` (M0.5, extended in M2.1),
  the lister stub for slow, hung and failing loads; `ManualClock` (M1.7), which tests advance
  instead of sleeping; and `DiskImage` (M2.4), which attaches a 10 MB APFS image at a temp mount
  point (never under `/Volumes`) for unmount and cross-volume cases and runs in the normal test run.
- **Dylan's real state is never touched.** Store roots (`StoreRoots`, M2.2) and the `UserDefaults`
  suite (M1.4) are injected; tests and bench mode pass a temp root and suite. Bench mode gets both
  from `Sources/Base/TempRoot.swift` (M0.15), so `Sources/Searcher` and `Sources/Interface` make no
  file-system call. Trash tests trash on a `DiskImage` volume.
- **Timing in unit tests.** A suite that asserts wall-clock or CPU time is `.serialized` and uses a
  loose upper bound (about 5× the expected time). Tight numbers belong in the bench.
- **Decision records.** Each milestone's table says which step follows, amends or writes which
  record. Records 0002–0007 are in `docs/decisions/` on `main` once Dylan merges `planning`
  (before M0). A step writes a new record as `docs/decisions/NNNN-<name>.md`; the orchestrator
  replaces NNNN with the next free number at commit.
- **Files overlap.** Steps whose Files share a path never run in the same wave or at the same time;
  a folder in Files (`Sources/Bench/`) counts as one path. The orchestrator checks this before
  starting steps in parallel. Within a milestone, a later step that shares a path with an earlier
  one depends on it (directly or through other steps), so their order is fixed.
- **tmp/ is the orchestrator's.** Subagents never write the main checkout's `tmp/`. A step that
  produces `tmp/` content (spike notes, results) reports it, and the orchestrator writes it. M4.1's
  spike code goes in its worktree's own gitignored `tmp/spikes/`, and the orchestrator copies it to
  the main checkout before removing the worktree.
- **No file-system call on the main actor**, including rename and new folder; panes learn about
  file-op results through `FolderMonitor`, not by re-listing. File-op tests use temp folders made
  per test.

### M1 steps — Keyboard browsing (local)

#### M1.13 — Milestone check
- **Goal:** every M0 and M1 budget passes on Dylan's machine, and Dylan uses Searcher by keyboard for daily browsing.
- **Tiers:** —
- **Files:** results appended to `docs/plan.md` under M1
- **Depends on:** M1.1–M1.12
- **Test:** — (manual)
- **Budget:** B6 W2 (all row commands, type-to-select, ↓ held with Quick Look open, watchdog log empty), B7 W2, B8 W2 (column change, folders-first, hidden toggle), W5 hidden toggle reported; M0 budgets re-run
- **Done when:** both benches pass idle, numbers recorded with machine and date; Dylan pushes the milestone branch and CI is green on it; Dylan works in Projects, Downloads and Desktop by keyboard for at least two days, and every friction note becomes a step before M2 or a line in a later milestone.
- **Runs:** Dylan

### M2 steps — Music library

#### M2.12 — Milestone check
- **Goal:** Dylan measures the network and external-disk budgets by hand and uses the music library in column view.
- **Tiers:** —
- **Files:** results appended to `docs/plan.md` under M2
- **Depends on:** M2.4, M2.8, M2.10, M2.11
- **Test:** — (manual)
- **Budget:** W4: B3 cold album 150 ms (`--cold-children` or a remount; say which), B4 revisit 16 ms, `--scenario column-walk` over 50 artist folders. W6: pull the share mid-listing (unplug Ethernet, then stop SMB on the NAS): B10 never > 50 ms, panes keep cached rows with a spinner then the offline note, other panes respond, reconnect re-lists; eject the share while panes watch it. W7 exFAT and APFS: both views, changes appear, eject not blocked, unplug without eject shows offline. B5 W3 by the bench. `library` root folder sizes complete.
- **Done when:** numbers recorded with machine and date; Dylan pushes the milestone branch and CI is green on it; any miss becomes a step before M3.
- **Runs:** Dylan

### M3 steps — Panes and tabs

#### M3.8 — Milestone check
- **Goal:** Dylan uses side-by-side and tiled layouts for real work and checks what tests can't reach.
- **Tiers:** —
- **Files:** results appended to `docs/plan.md` under M3
- **Depends on:** M3.6a, M3.6b, M3.7, M2.12
- **Test:** — (manual)
- **Budget:** M3 budgets by the bench; B9 per pane from M3.4; by hand, B6 in a split with one pane on W4 and one local
- **Done when:** every key in the Dual pane, Tiling and Windows, tabs, panes tables works; cursors change over every divider in a 4-pane grid and VoiceOver announces and moves each one; tear-out both ways keeps scroll and selection; pulling the share (W6) in one pane leaves other panes and tabs responding; Dylan pushes the milestone branch and CI is green on it; misses become steps before M4.
- **Runs:** Dylan

### M4 steps — File operations

#### M4.13 — Milestone check
- **Goal:** Dylan sorts downloads into the library and copies to and from the NAS, and checks what tests can't reach.
- **Tiers:** —
- **Files:** results appended to `docs/plan.md` under M4
- **Depends on:** M4.7, M4.9, M4.11a, M4.11b, M4.12
- **Test:** — (manual)
- **Budget:** M4 budgets by the bench; by hand, B10 and B6 during a W4 album copy to local, a W8 copy to W7 (APFS and exFAT) and to `/Volumes/main/searcher-m4`; B10 with the share pulled mid-copy (W6)
- **Done when:** every M4 key works from the keyboard and the menus; a pulled share fails the copy with a clear error, removes the partial item, and other panes keep working; trash and replace on the share ask before deleting if it has no trash (the real no-trash case); undo restores a move into the library, a trash and a replace; Put Back in Finder works on an item Searcher trashed (if M4.1 says it should); `/Volumes/main/searcher-m4` removed; Dylan pushes the milestone branch and CI is green on it; misses become steps before M5a.
- **Runs:** Dylan

### M5a steps — Workspaces and palette

#### M5a.9 — M5a check
- **Goal:** Dylan uses saved workspaces and Cmd-K as his daily driver for a week of real restores before M5b starts.
- **Tiers:** —
- **Files:** results appended to `docs/plan.md` under M5a
- **Depends on:** M5a.2, M5a.3, M5a.7, M5a.8
- **Test:** — (manual)
- **Budget:** B1 by the bench and by hand with his real session; B4 by hand on W4 restored panes; B11 by the bench; W6: share pulled, then relaunch meets B1 and B10; W7: a pane on the USB disk, disk ejected, relaunch shows the missing state
- **Done when:** a week of quit/relaunch and reboots loses no window, tab, split or selection; Dylan pushes the milestone branch and CI is green on it; misses become steps before M5b.
- **Runs:** Dylan

### M5b steps — Settings, search and scripts

#### M5b.3 — Recursive and Spotlight search — ON HOLD
- **Hold (Dylan 2026-10-23):** a separate feature. Never build, plan into a wave or start autonomously; only when Dylan explicitly says to. Nothing else depends on it.
- **Goal:** Cmd-Shift-F (or `?` typed first in the palette) opens the palette in search mode for the focused folder, using Spotlight on indexed volumes and a recursive walk elsewhere, streaming results; Return reveals the file in the focused pane.
- **Tiers:** browser
- **Files:** `Sources/Browser/SpotlightSource.swift` (`NSMetadataQuery` on a background queue, scoped to the folder), `Sources/Browser/RecursiveSearchSource.swift` (M0.2 lister, cancelable, result cap, 4 walks at once on network volumes), `Sources/Browser/SearchScope.swift`, `Sources/Browser/Palette.swift` (search mode), `Sources/Browser/WindowCommands.swift` (Cmd-Shift-F opens the palette in search mode), `Tests/BrowserTests/WindowCommandsTests.swift`, `Tests/BrowserTests/RecursiveSearchSourceTests.swift`, `Tests/BrowserTests/SpotlightSourceTests.swift` (query adapter stub), `Tests/BrowserTests/SearchScopeTests.swift`, `Sources/Searcher/UIBench.swift` (palette keystroke while a W3 walk streams), `Sources/Bench/` (compare it to B11)
- **Depends on:** M5a.7, M0.2
- **Test:** on a temp tree with `.metadata_never_index`, "report" finds a match four levels down and streams it before the walk ends; a new query cancels the old walk; the cap stops the walk; network and unindexed volumes get the walk, an indexed local one Spotlight; Cmd-Shift-F and a leading `?` both enter search mode; running a result navigates the pane to its parent and selects it.
- **Budget:** B11 while a W3 walk streams; B10 during a search on W4 (by hand)
- **Done when:** Dylan finds a file in his home folder via Spotlight and on the NAS via the walk.
- **Runs:** subagent + Dylan

#### M5b.7 — Milestone check
- **Goal:** Dylan runs the full build for real work and checks what CI can't.
- **Tiers:** —
- **Files:** results appended to `docs/plan.md` under M5b
- **Depends on:** M5a.9, M5b.5, CC.1, M5b.9
- **Test:** — (manual)
- **Budget:** B1–B11 by the bench; by hand B1 with his real session, scripts and config; B4 on W4 restored panes; W7 eject with Get Info open
- **Done when:** his own config file and at least one script he wrote are in daily use; every changed shortcut works in menus, palette and keys; Dylan pushes the milestone branch and CI is green on it; misses become steps before the plan closes.
- **Runs:** Dylan

## Orchestrator rules

| Rule | Decision |
|---|---|
| Parallelism | Up to 3 independent steps at once, each a subagent in its own git worktree on its own step branch. Steps whose Files overlap never run at once. Benches run alone, on an idle machine: a bench step runs with no other step in flight and its builder and reviewer may run `./scripts/bench`; any other step's bench is run by the orchestrator after its commit, with no other step in flight. |
| Checkpoints | Stops for Dylan steps and at each milestone end; runs on its own within a milestone. A "subagent + Dylan" step is built, reviewed and committed first, then waits for Dylan before it ticks. |
| Verification | A fresh reviewer subagent reads the step block and diff, confirms the new test fails without the change, runs `./scripts/check`, checks Done when. It runs `./scripts/bench` only for a bench step. Commit only on pass. |
| Commits | Commit after every step: one step = one commit, or a few logical ones. Never batch steps; never stop with a passed step uncommitted. Builders commit on a step branch in their worktree; the orchestrator cherry-picks those commits onto the milestone branch in the main checkout, assigns any `NNNN` record number by renaming the file and amending that cherry-picked commit, then removes the worktree. Each milestone is built on branch `m<id>-<name>`, created from `main`, and merges into `main` with `--no-ff` after Dylan's yes. |
| Push | Never pushes on its own. At each milestone check it asks Dylan to push the milestone branch; CI must be green on that push before the merge into `main`. After the merge it asks Dylan to push `main`, so CI has a `main` baseline. |

## Orchestrator prompt

Paste this into a fresh session in `/Users/dylanfisher/projects/searcher` to build the next steps.

```
You are the orchestrator for the Searcher build. You don't write code yourself: subagents
build and review each step, and you pick steps, merge, commit and keep the state.

Read first: AGENTS.md, docs/map.md, docs/writing.md, docs/performance.md, docs/decisions/,
docs/plan.md (Milestones, Steps, Orchestrator rules, Open for Dylan), and in this checkout
tmp/behavior.md and the Decisions log at the end of tmp/planning-plan.md. tmp/ is
gitignored, so worktrees don't have it: always give subagents the absolute path
/Users/dylanfisher/projects/searcher/tmp/… and tell them it is read-only for them. Every write
to this checkout's tmp/ (results, spike notes) and every tick in docs/plan.md is yours, made
from a subagent's report.

State lives in docs/plan.md. A finished step's heading ends with "✓ <short sha>". The current
milestone is the first one with an unticked step. Tell Dylan in one line where you are.

Before M0: check that `git log main` contains docs/performance.md (Dylan merges branch
`planning`, which holds it and docs/decisions/0002–0007, into main). If it doesn't, stop and
ask Dylan.

Branches: each milestone is built on branch `m<id>-<name>` (e.g. m0-base), created from main.
The main checkout stays on the milestone branch for the whole milestone, so every worktree
branches from it. Each builder commits on its own step branch `m<id>-<step id>` (e.g.
m0-0.1a) in its worktree. The milestone branch merges into main only after CI is green on it
and Dylan says yes. Never push on your own; ask Dylan to push.

Loop:
1. Pick: unticked steps in the current milestone whose "Depends on" are all ticked, lowest
   wave first, at most 3 at once. Before starting steps together, compare each one's Files
   with every step in flight; any shared path (a folder such as Sources/Bench/ counts as one
   path) means they run one after another. A bench step (Runs says "alone (bench step)")
   starts only when nothing is in flight, and nothing else starts until it is committed. A
   step with "Runs: Dylan": stop, tell Dylan exactly what to do or check, and wait for the
   answer before ticking it.
2. Build: one subagent per step, `isolation: "worktree"`. Give it the step block verbatim
   plus: write the test first and show it fails; follow AGENTS.md (no new dependencies, no
   file-system I/O on the main thread, map.md naming, no TODOs); read any docs/decisions/
   record the step follows or amends; write a new record as docs/decisions/NNNN-<name>.md
   with NNNN literal; never write the main checkout's tmp/ (M4.1's spike goes in the
   worktree's own tmp/spikes/s7-file-ops/); don't run ./scripts/bench unless the brief says
   this is a bench step, in which case run it as Done when needs; run ./scripts/check;
   app windows open on the secondary display and never take focus; commit on step branch
   m<id>-<step id> following docs/writing.md. It reports the branch, the diff summary, test
   names, and anything meant for tmp/.
3. Review: a fresh subagent that didn't build it reads the step block and the step branch's
   diff against the milestone branch. It confirms the new test fails with the change
   reverted, runs ./scripts/check, checks each "Done when" item and the tier rules, and
   returns pass or a list of findings. It runs ./scripts/bench only for a bench step, and
   the brief says so.
4. On findings: send them back to the builder (SendMessage), who commits the fix on the step
   branch, then review again. After two failed rounds, stop that step and report to Dylan:
   let steps already in flight finish, pass review and commit, and start no step that
   depends on the failed one. A budget miss is a finding; never loosen a budget or edit
   Budget.swift to pass.
5. Commit after every step: as soon as a step passes review, cherry-pick its step branch's
   commits onto the milestone branch in the main checkout (never rebase a branch that is
   checked out in a worktree). If a new decision record has NNNN, rename it to the next free
   number in docs/decisions/, fix references to it, and amend that cherry-picked commit;
   write the number into later step blocks in docs/plan.md that name it. Copy any spike
   folder from the worktree's tmp/spikes/ to this checkout's tmp/spikes/. Run
   ./scripts/check, then remove the worktree and delete the step branch, and finish before
   picking the next step. If the cherry-pick conflicts, abort it and send the builder the
   new milestone-branch head to rebase its step branch onto in its worktree; never resolve
   a conflict yourself. One step is one commit, or a few when the work splits into
   separate logical changes (e.g. a tier promotion or a decision record on its own). Never batch steps into one commit, and never stop for Dylan with a passed
   step uncommitted. Commits follow docs/writing.md (Conventional Commits, tier scope, body
   says why; no Claude or Anthropic attribution). Add a line to the Decisions log for any
   decision made along the way.
6. Bench and tick: if the step's Budget line names a B-ID (not "—" or "reported") and it
   isn't a bench step, wait until no other step is in flight, run ./scripts/bench
   --check-idle (if it reports a busy process, tell Dylan and wait), then run the bench the
   step names. A miss goes back
   to the builder as a finding, and the fix is a new commit. Then tick the step in
   docs/plan.md with the sha. For "subagent + Dylan", tell Dylan exactly what to check after
   the commit and tick only on his yes; anything he finds goes back to the builder.
7. Repeat until the milestone's last step (the milestone check), then run all benches on an
   idle machine, show Dylan a short table of budgets vs. results and what can now be tried,
   and ask him to push the milestone branch. When CI is green on that push and Dylan says
   yes, merge the milestone branch into main with `git merge --no-ff`, so each milestone is
   one point in history, ask Dylan to push main too (so CI has a main baseline), and start
   the next milestone.

Stop and ask Dylan whenever a step needs a decision the plan doesn't make, a dependency, a
change to the plan's scope, or anything on /Volumes.
```

## Open for Dylan

Defaults taken without Dylan during Phase 7. Each is in the plan as written; say if one should
change.

- **Before M0.14:** create a self-signed code-signing certificate in Keychain Access and set
  `SEARCHER_SIGN_ID` to its name, so the Full Disk Access grant survives rebuilds. Without it
  `scripts/bundle` signs ad hoc and the grant must be renewed after each rebuild.
- **Push policy (#2):** the orchestrator never pushes; at each milestone check it asks Dylan to
  push the milestone branch, and CI must be green on it before the merge into `main`; after
  the merge it asks Dylan to push `main`.
- **Config persistence (#25):** the app never edits an existing config file ("Open config
  file" creates one from a commented template only when none exists); in-app toggles are
  stored in `UserDefaults` and override config values. A key toggled in the app keeps
  overriding the file; v1 has no command to clear overrides.
- **Runaway scripts (#26):** scripts run in-process, one thread per script file; a script that
  doesn't return is shown busy with a warning and its thread is abandoned until relaunch. No
  helper process.
- **Stall threshold (#35):** the watchdog has no threshold of its own; `scripts/dev` and
  `scripts/bench --ui` pass B10 from `Budget.swift` as a launch argument, and a debug build
  launched any other way runs without the watchdog and logs that.
- **Command list (#34):** every command set is listed in `AppCommands.swift`, so steps adding a
  new set can't run in parallel; M3.3 and M4.8 each moved a wave later.
- **Menus (#22):** M1.1 adds the app, Edit and Window menus, and a Dock click with no window
  open opens a new one.
- **Bundle ID (#1):** `com.dylanfisher.searcher`, written only in `Sources/Searcher/Info.plist`;
  caches and application support live under it.

### Column view, Finder parity (Dylan 2026-10-24: "it should work more like default finder in how it expands items out to the right and shows the metadata for them")
Gap list drafted 2026-10-24 against ColumnTrail/ColumnViewController and records 0041, 0046, 0053, 0004. Steps, most valuable first; each is one builder's commit-sized step.

#### CV.6b — Chevron on links to folders — SHELVED 2026-10-24 (branch shelved/cv6b-link-chevrons, def5682)
- **Shelved:** failed 3 reviews, each a spelling that let a link target reach a share by string match (autofs firmlink, case, then ẞ/ss and /.vol). Dylan's rule: shelve after a 3rd failure. If revived: decide volumes by identity (fsid / ATTR_DIR_MOUNTSTATUS from the parent, never entering a mount), not by path text; add a link-heavy workload for B2. See the last review notes in tmp/progress.md.
- **Goal:** a symlink (and alias, if cheap) to a folder shows the CV.6 chevron, as in Finder. Resolve at list time off main: the lister stats a link's target and records whether it is a folder on DirectoryEntry (broken link → no chevron; a link to a package → none, per 0093). No main-thread I/O; one extra stat per link only.
- **Found by:** CV.6 review 2026-10-24.
- **Budget:** B2, B5 (listing).

#### CV.6c — A link to a folder opens its column
- **Blocked on CV.6b** (needs isLinkToFolder).
- **Goal:** in column view, selecting a link whose target is a folder (DirectoryEntry.isLinkToFolder, 0097) opens the target's column after the CV.2 pause, as Finder does; → moves into it. Links onto other volumes keep 0097's no-read rule. The path bar shows Finder's choice (the link's path or the target's); check and record.
- **Found by:** CV.6b report 2026-10-24 (selecting a link to a folder opens no column).

### Carried over from finished steps (open questions, 2026-11-02)

Finished steps were cleared from this plan on 2026-11-02; their commits and records hold the
detail. These questions were still open in them:

- **PF.B1:** restored-session launch is 605/627 ms against B1's 500. Getting under it needs lazy
  panes (only the visible ones load at launch); Dylan's call.
- **CC.1:** config commands still need Dylan's hand check (tmp/progress.md).
- **UN.1:** Undo of Copy, Duplicate or New Folder on a volume with no Trash (exFAT, shares): what
  does Finder do?
- **AU.1:** cancelling a cross-volume move after its copy now keeps both source and copy, where
  0065 said the delete finishes. Dylan to confirm.
- **FL.1b:** keep the old rows ~100 ms before showing an empty folder (amend 0019/0045)?
- **FL.2:** quick taps (under 120 ms apart) onto kept folders still wait and blank.
- **SB.2:** Finder's sidebar Tags rows open a tag search, which is Spotlight (on hold); not built.
- **SB.5:** a click below the sidebar rows clears its selection. Does Finder keep it?
- **RN.3:** our column trail starts at home (HM.1), so ~/Desktop shows the square band in the
  home column; Finder's trail starts at the sidebar item clicked.

### Finder out of the way (Dylan 2026-11-02, design first)

#### FV.1 — Folders opened from anywhere open in Searcher
- **Goal:** an opt-in setting in the General pane, beside 0137's Show in Finder setting, makes
  Searcher the default app for folders, so `open .` and `open ~/Downloads` in Terminal and
  folders opened from other apps show in Searcher. Use Default gives folders back to Finder.
- **Needs:** `CFBundleDocumentTypes` in `Sources/Searcher/Info.plist` with
  `LSItemContentTypes = [public.folder]`, role Viewer, rank Alternate (none is declared today);
  `NSWorkspace.setDefaultApplication(at:toOpenContentType: .folder)` behind the setting, its
  status read back as 0137's is; `application(_:open:)` opening a folder that is being opened
  instead of selecting it in its parent.
- **Probe first:** reveals (`NSFileViewer`) and folder opens both arrive at
  `application(_:open:)`, and 0137 rejected opening folders there because the event can't tell
  them apart. Log the raw open Apple event for Chrome's Show in Finder, `open .`, `open -R` and
  Open With, and look for a field that differs. If none does, Dylan picks one behavior for both.
- **Limits to record:** the Desktop, Dock stacks' Open in Finder, Spotlight's Show in Finder and
  Finder's own windows stay Finder's. Volumes come too (`public.volume` conforms to
  `public.folder`); apps and packages don't (`com.apple.package` isn't `public.folder`). Launch
  Services picks the last-registered bundle with the ID (0137's development note).
- **Amends:** 0137 ("Folders opened, not revealed, stay Finder's").

#### AS.1 — An optional ⌘Tab switcher that leaves Finder out
- **Goal:** an opt-in setting, off by default, replaces the system ⌘Tab switcher with Searcher's
  own: close to the system one in look and keys, with Finder left out of the list, so ⌘Tab never
  lands on Finder. Turning it off, or Searcher quitting, gives ⌘Tab back to the system at once.
- **Behavior to match** (check each against macOS 26 by hand before building): ⌘Tab shows a
  centered row of running apps' icons in most-recently-used order with the next app selected,
  after the same short hold as the system's; a quick ⌘Tab with no panel switches to the previous
  app; Tab, ⇧Tab, ←/→ and ⌘` move; releasing ⌘ activates; Esc cancels; Q quits and H hides the
  selected app; hover selects and click activates; an app with every window minimized or hidden
  brings one back.
- **How:** an event tap for ⌘Tab and ⇧⌘Tab on its own thread, reusing 0142's
  `EventTapDialogHotkey` and its Accessibility trust; consumed events never reach the Dock. Apps
  from `NSWorkspace.runningApplications` with `activationPolicy == .regular`, minus
  `com.apple.finder`; icons from `NSRunningApplication.icon`. MRU order from `NSWorkspace`'s
  did-activate notifications, kept from launch (there's no public API for the system's order;
  record what the list shows before Searcher has seen apps activate). A non-activating panel like
  DP.3's, so the front app keeps focus until release.
- **Risks for the design:** the tap thread decides what to consume without the main thread, or a
  stall delays every app switch; the system disables a tap that times out, and the switcher must
  fall back to the system's then; Secure Input (password fields) blocks the tap, so the system
  switcher shows; a budget for panel-shown time, named in the record.
- **New record.**

### Reveal and status bar (Dylan 2026-11-04)

#### RV.1 — Reveals use the current window's focused pane, as a setting
- **Dylan, 2026-11-04:** "if another app reveals an item in searcher, it should use existing
  searcher window, the active pane, if possible. - but, this should be a setting you can
  configure".
- **Goal:** with the new setting on, which is the default, another app's Show in Finder that reaches
  Searcher (0137) shows the item in the focused pane of the window that was active most recently.
  The pane navigates to the item's folder with the items selected, and the move goes into its
  Back history like any other. With the setting off, reveals work as 0137 says: reuse a window
  whose focused pane already shows the folder, or else open a new one.
- **Rules:** a window whose focused pane already shows the folder still wins, so nothing moves
  that doesn't have to. Minimized windows are skipped, and with no other window a new one opens.
  When one reveal names items in more than one folder, the first folder goes to the focused pane
  and each of the others opens in a new tab of the same window. A reveal that arrives during the
  restore still waits for it, then uses the restored key window. Column view navigates the
  column trail, as `navigate(to:selection:)` already does.
- **Setting:** `reveal-in-current-window` (bool, default true) in `Settings.preferences` with its
  comment. The General pane shows a checkbox under the file viewer setting: "Show files from
  other apps in the current window". It works whether or not Searcher is the file viewer, since
  Open With and Dock drops arrive the same way.
- **Files:** `Sources/Browser/Settings.swift`, `Sources/Interface/WorkspaceWindows.swift`,
  `Sources/Interface/GeneralSettingsView.swift`, their tests, and the new record.
- **Test:** a window-level test: two windows open, with the most recently active one showing
  another folder. A reveal moves that window's focused pane, and Back returns it. With the
  setting off, a new window opens. Further tests cover the minimized-only case and a two-folder
  reveal.
- **Amends:** 0137 (Receiving a reveal). **New record.**
- **Runs:** subagent

#### SP.1 — The path in the status bar, the count on its right
- **Dylan, 2026-11-04:** "lets try putting the breadcrumbs in the status bar area, and move the 1
  of 338 selected text to the right. make sure breadcrumbs can't expand over the status text on
  right". He chose: the focused pane's path only, with no per-pane path bars.
- **Goal:** the window's status bar (0131) shows the focused pane's `PathBarView` on the left,
  with the same segments, clicks, Cmd-clicks, hover and shrinking as today, and the status line
  ("1 of 338 selected, 789.74 GB available") right-aligned on its right. The path never reaches
  under or over the status text: it gets the width left over after the text and a gap, and
  shrinks its middle segments as it already does. Only when the path is at its narrowest does the
  status text truncate at its tail. The path follows focus moves between panes and between
  columns, as the pane's own bar did (0052: column view shows the focused column's folder).
- **Panes:** each pane's path bar row (`pathBarGlass`, 0133) goes away, and the list and columns
  lose the `pathBarCover` inset. `PaneStatusView`, the spinner and the slow or offline note,
  stays per pane: a small translucent badge in the pane's bottom-right corner, shown only while
  there is something to report. Drags over the badge pass to the list, as 0132 and 0133 made
  them pass through the row.
- **Toggle:** Cmd-/ hides the path along with the status bar. Record that Finder has a separate
  Show Path Bar.
- **Files:** `Sources/Interface/StatusBarView.swift`, `PaneViewController.swift`,
  `BrowserWindowController.swift`, `ListingViewController.swift`, `ColumnViewController.swift`,
  `PathBarView.swift` and `PathBarGlassContent.swift` as needed, and their tests.
- **Test:** a window-level test: at a narrow window width the path bar's frame ends before the
  status label's, and the label is untruncated while the path can still shrink. Focusing the
  other pane of a split shows that pane's path. A click on a segment navigates the focused pane.
- **Budget:** B6 (a focus move rewrites the bar); B2 scroll is unchanged since the row is gone.
- **Amends:** 0026, 0131, 0132/0133 (the path bar's row). **New record.**
- **Runs:** subagent + Dylan (a look by hand)

### Finder parity: open, compress, Quick Actions, tree (Dylan 2026-12-07)

Built on branch `finder-parity`, made from `main` at 7cac1c1. The local `m1-base` is an older,
unrelated history, so builders use `finder-parity` wherever `docs/agent-rules.md` says `m1-base`.

#### OP.1 — Open on several items works as Finder's
- **Dylan, 2026-12-07:** "opening multiple files should work like finder (like open all on a
  bunch of zip files unzips all those files)".
- **Today:** `Pane.openSelection(foldersIn:)` sends each file to `SystemActions.openFile` alone,
  one `NSWorkspace.open(url)` per file, and skips every folder of a selection of several. Ten
  zips reach Archive Utility as ten events, and it drops some while it starts or quits.
- **Goal:** Open (Cmd-O, Cmd-↓, double-click, the row menu) on several items does what Finder
  does. The files go to their default apps as one open per app, each with all of that app's
  files in the selection's row order, so ten zips are one event to Archive Utility. Each selected
  folder opens in a new tab of the window, in row order, with the pane left where it is
  (0056's `Pane.newPane(at:)` route). Packages go to the system as files do. A link in a
  selection of several goes to the system with the files. A file no app opens gets the system's
  own alert, once per file, as today.
- **How:** `SystemActions.openFiles(_:)` replaces `openFile`. `WorkspaceSystemActions` asks
  `NSWorkspace.urlForApplication(toOpen:)` for each URL off the main thread (it reads the file's
  type, 0035 "Main thread"), groups by app, and calls `open(_:withApplicationAt:)` once per app.
  One selected file keeps today's path. Column view opens folders of a selection of several in
  tabs too.
- **Files:** `Sources/Browser/SystemActions.swift`, `Pane.swift`,
  `Sources/Interface/WorkspaceSystemActions.swift`, `Sources/BrowserTestSupport/StubSystemActions.swift`,
  `Sources/Bench/BenchCase+ViewSettings.swift` (its stub), their tests.
- **Test:** a window-level test: three files of one type and two of another selected, Open sends
  two opens whose URL lists are in row order; two folders and a file selected, Open adds two tabs
  and opens the file, and the pane's folder is unchanged.
- **Amends:** 0035. **New record:** 0145.
- **Runs:** subagent

#### ZP.1 — Compress
- **Dylan, 2026-12-07:** "right click needs a zip button (use the best archive method the
  machine has access to)".
- **Goal:** `FileCommands.compress`, "Compress", in the row menu after Duplicate and in the File
  menu, makes a zip of the selection beside it, as Finder's Compress does: one item makes an archive named
  after it (check Finder's exact name for a file with an extension and for a folder, and match
  it); several items make `Archive.zip`; a taken name gets Finder's ` 2`, ` 3`. The archive opens in
  Finder and Archive Utility to the same items, with links kept as links and extended attributes
  and resource forks kept the way Archive Utility keeps them (`__MACOSX`).
- **Probe first, and record it:** which tool on the Mac makes that archive for one item and for
  several: `ditto -c -k --sequesterRsrc --keepParent` (what Archive Utility's output matches for
  one item; it takes one source), `bsdtar --format zip`, `/usr/bin/zip -r -y`, a staging folder.
  Compare each with Archive Utility's own archive of the same items: entry list, links, modes,
  `__MACOSX` entries, and that Archive Utility expands it back to equal items. Pick the one that
  matches for both cases; no third-party tool, and no zip writer of our own.
- **How:** a `FileOperation.compress([String])` that runs in the queue (0065) as a `ChildProcess`
  (0115, "The subprocess, exactly") on a `BlockingCallThread`, writing to a hidden temporary name
  in the destination folder and renaming once whole, so a cancel or failure leaves nothing.
  Cancel stops the process. The operations panel shows it; progress can be indeterminate. The
  archive is a made item: Undo trashes it and Redo makes it again (0072, "Made items record how
  they were made"). The pane learns of it through `FolderMonitor`, and the new archive is
  selected when it lands, as Finder selects it. A folder that can't be written fails loudly in
  the panel.
- **Files:** `Sources/Browser/FileCommands.swift`, `FileOperation.swift`, `FileOperationQueue.swift`,
  `OperationPlan.swift`, `OperationRecord.swift`, a new Base or Browser file for the archiver,
  `Sources/Interface/ContextMenuBuilder.swift`, `MainMenuBuilder.swift`, their tests.
- **Test:** on a temp folder, Compress of one folder and of three items makes archives that
  `ditto -x -k` expands to equal trees (names, bytes, a link, an extended attribute); a second
  run makes ` 2`; a cancel leaves no file; Undo trashes the archive on a `DiskImage`; a
  window-level test runs it from the row menu.
- **Amends:** 0065, 0070, 0072. **New record:** 0146.
- **Runs:** subagent

#### QA.1 — Quick Actions from `~/Library/Services` in the row menu
- **Dylan, 2026-12-07:** "if a user registers quick actions in finder, those should be available
  in searcher (like my convert mp3 320 action)".
- **Goal:** the row menu has a Quick Actions submenu, where Finder has it, listing the Automator
  Quick Action workflows whose file types every selected item conforms to. Choosing one runs it
  on the selection.
- **Listing:** read `Contents/Info.plist` of each `*.workflow` in `~/Library/Services`,
  `/Library/Services` and `/System/Library/Services`, off the main thread, through Browser. Each
  `NSServices` entry with `NSMessage` `runWorkflowAsService` and `NSSendFileTypes` is an action:
  its title is `NSMenuItem.default`, its types are the `NSSendFileTypes` UTIs. These are the
  documented Services keys, not the workflow's private format (0070's M4.16 amendment rejected
  parsing `document.wflow`; this doesn't). The list is read again when the menu opens, so a
  workflow saved a moment ago shows; the menu never waits on the read.
- **Probe first, and record it:** how to run one from outside Finder, on a fixture workflow kept
  in the test bundle: `AMWorkflow.run(at:withInput:)` in Automator.framework off the main thread,
  `/usr/bin/automator -i`, and `NSPerformService` (which 0070 expects `NSRequiredContext` to
  refuse). The run must pass the files as files, give the workflow's errors back, and not block
  the main thread. Prefer a child process, shown and stoppable in the panel as `CommandRuns`
  shows config commands (0141).
- **Not built, and recorded:** action extensions (Markup, Rotate, Create PDF) and Shortcuts
  marked Use as Quick Action still have no public list (0070). Say in the record what would show
  for a Shortcut that is also in the Services menu.
- **Files:** new Browser files for the list and the run, `Sources/Interface/ContextMenuBuilder.swift`,
  `ListingViewController.swift`, their tests.
- **Test:** a fixture workflow folder with an Info.plist for `public.audio`: an mp3 selection
  lists it, an mp3 and a text file don't; a window-level test builds the row menu with the
  submenu and runs the item through a stub runner; the real runner runs the fixture workflow on
  a temp file.
- **Amends:** 0070 (Quick Actions). **New record:** 0147.
- **Runs:** subagent + Dylan (his own action; it is on no Mac the builder can reach)

#### Tree view in the list (TV steps)

**Dylan, 2026-12-07:** "enable tree view when in list view, like mac os finder does it".

Design, 2026-12-07: a `ListTree` of branch panes, as `ColumnTrail` is a trail of column panes
(0041, 0046). Each expanded folder is a child `Pane`, so load, patches, sort, slow and offline
states and `FolderMonitor` are reused. The table stays a plain `NSTableView` (0004, 0017).
Rejected: one `Listing` holding nested entries with a depth, which breaks name lookup, the index
sort and selection by name (0015, 0025, 0028), and shifts a 100k-row array for a change in a
20-row child. Order: TV.1, then TV.2; TV.3 can run beside either; then TV.4, TV.5, TV.6, TV.7
one at a time.

Finder's behavior taken from memory, for Dylan to check by hand at TV.4: ← on a child row does
nothing; a collapse deselects the rows it hides and doesn't select the folder; New Folder and
Paste with a nested row selected act in the window's folder; a drop on a nested file goes into
its containing folder. Open for Dylan: Option-→ on a deep folder opens a pane and an FSEvents
stream per folder, and a cap would differ from Finder; TV.7 measures it first.

#### TV.1 — `ListTree`: expanded folders as branch panes, and the row map
- **Goal:** the model of Finder's disclosure triangles, with no way to reach it yet. A list pane
  can expand a folder row into a branch, a child `Pane` listing that folder in the owner's sort
  and hidden-files setting, and collapse it. The tree maps a flat row to `(pane, row, depth)` and
  back.
- **How:** `Pane.listTree`, nil until the first expand and in column mode, so the flat list keeps
  today's path. `TreeBranch` wraps a pane made by `Pane(branchAt:)`, as `Column` does (0041),
  with `containingTree` beside `containingTrail`. Each branch keeps its expanded children sorted
  by row with running totals of the rows shown beneath each; a lookup is a binary search per
  level, with no flat array. A branch's patch or sort finds its children's rows by name off the
  main thread and updates its ancestors' totals only. Loads run at `ListingLoad.Priority.visible`.
  The owner's `setSort` and hidden-files change reach every branch. A branch closes when its
  parent's rows that listed it lose it (0103), when its volume goes, and when the owner
  navigates or leaves list mode. Collapse closes the panes, so loads and monitors stop, and
  keeps the expanded paths below it; `collapseAll` forgets them. `expandAll` expands each level
  as its rows land. A loading, denied or failed branch has no rows.
- **Files:** `Sources/Browser/ListTree.swift`, `TreeBranch.swift`, `Pane.swift`, their tests.
- **Test:** with `GatedLister`: expand shows the child's rows after its parent's row at depth 1;
  row lookups agree both ways after a patch, a re-sort and a nested expand; removing an expanded
  folder closes its branch and load; collapse then expand restores a nested branch;
  `Selection.work` shows a patch in one branch does no per-entry work in another.
- **Budget:** B6 and B9, model part: a row lookup with 20 branches on W2 does no work per entry.
- **New record:** 0148. Follows 0041, 0103; amends 0017 (rows come from the tree).
- **Depends on:** OP.1 (`Pane.swift`).
- **Runs:** subagent

#### TV.2 — Selection, keys and commands across a tree
- **Goal:** selection works over the tree's rows, and no command can act on the wrong file. ↑,
  ↓, Shift-↑/↓, pages, Home, End, Cmd-A and type-to-select move over flat rows across levels. A
  selection inside one folder is that branch pane's own, and commands act on it.
- **How:** the tree holds the cursor's pane, the anchor's pane and the panes with a selection.
  `Pane.moveSelection`, `selectFirstRow`, `selectLastRow`, `selectAll` and `jump(to:)` send to
  the tree. `Pane.commandPane` returns `ListTree.selectionPane`, the one pane holding the whole
  selection, so every `childLocation`, `selectedEntries`, `selectedURLs` and `selectedPaths`
  caller is right for a selection inside one folder. On a branch pane, navigate, Back, Forward,
  Go to Parent, open folder, sort, filter, view mode and `tab` go to the owner, at the
  `containingTrail` sites. `FileCommands.destination` is the owner's folder. **Off until TV.5:**
  a selection spanning folders sets `selectsAcrossFolders`, which every `selectsUnmountedShare`
  gate also reads, so Copy, Cut, Trash, Rename, Duplicate, Compress, tags, Open, Open With, Quick
  Look, Quick Actions, services, drags and dual-pane copy are off for it. A non-empty filter
  shows the root's filtered rows flat, and the tree comes back when it clears. A selection change
  in a tree records no selection-history step until TV.6. Collapse deselects the rows it hides.
- **Files:** `Sources/Browser/ListTree.swift`, `Pane.swift`, `Pane+Selection.swift`,
  `Selection.swift`, `FileCommands.swift`, `ClipboardCommands.swift`, `NavigationCommands.swift`,
  `DualPaneCommands.swift`, `OpenWith.swift`, `TypeSelect.swift`, their tests.
- **Test:** ↓ from a folder's last child lands on the parent's next row; Shift-↓ across a border
  selects in two panes, and a loop over `AppCommands` finds every gated command off; Trash on one
  nested file queues that file's path; New Folder with a nested row selected targets the owner's
  folder; Cmd-A then a patch adding a child row leaves it unselected.
- **Budget:** B6: a move costs the rows that change.
- **Amends:** 0037, 0115 (the gate), 0148.
- **Depends on:** TV.1, ZP.1 (`FileCommands.swift`).
- **Runs:** subagent

#### TV.3 — The list reads each row through one accessor
- **Goal:** no behavior change. Every place in the list that turns a row into an entry or a path
  asks `ListingViewController.item(atRow:)`, which answers `(pane, row, depth 0)` today.
- **How:** move the `listing[row]`, `pane.location.folderChild(named:)` and `pane.childLocation`
  uses in cells, labels, the row menu, drags, drops, spring loading, thumbnails, cut dimming,
  folder sizes, Quick Look, the rename field and accessibility labels to the accessor and its
  pane. Column view's tables use the same code.
- **Files:** `Sources/Interface/ListingViewController.swift`, `ListingViewController+Drop.swift`,
  `ListingViewController+Thumbnails.swift`, `QuickLookController.swift`,
  `RenameFieldController.swift`, `scripts/arch` and its fixture, their tests.
- **Test:** existing window-level tests pass unchanged; a `scripts/arch` rule with its fixture
  fails on a direct `pane.location.folderChild` in those files.
- **Budget:** B2, B6 unchanged.
- **Runs:** subagent; not beside QA.1 (`ListingViewController.swift`)

#### TV.4 — Triangles, indented rows, and the expand keys
- **Goal:** list view shows a disclosure triangle on each folder row (not packages, links or
  shares). A click toggles it without changing the selection; Option-click does the subtree. →
  expands the selected folders, ← collapses them, Option-→ and Option-← do the subtree. Children
  show indented one step per level, sorted by the list's column.
- **How:** `item(atRow:)` reads the tree; `numberOfRows` is its count. `ListingCellLayout` takes
  a depth: triangle, icon and name shift by it, and `nameFrame(atRow:)` with them, so inline
  rename lines up. `ColumnCommands.intoFolder` and `toParent` expand and collapse in list mode;
  new `ViewCommands` Expand All and Collapse All take Option-→/← and get View menu items (0010,
  0060). `PaneViewController.startMonitor(for:)` starts each branch's monitor on a
  `BlockingCallThread` (0038). A drop on a nested folder row goes into it; a drop anywhere else
  on nested rows is refused until TV.5. Rows report their disclosure level and state to
  accessibility (0040). No expand animation; record that.
- **Files:** `Sources/Interface/ListingViewController.swift`, `ListingCellLayout.swift`,
  `ListingNameCellView.swift`, `ListingTableView.swift`, `PaneViewController.swift`,
  `MainMenuBuilder.swift`, `Sources/Browser/ColumnCommands.swift`, `ViewCommands.swift`, their
  tests.
- **Test:** window-level, on a temp folder through the real listing service and icon cache: → on
  a folder adds its children indented; a file made in it on disk appears through the monitor; ←
  removes them; a click on the triangle keeps the selection; Rename on a nested row renames the
  nested file; a click on a row right after a patch in a branch above it selects that row;
  switching to column view and back shows a flat list.
- **Budget:** B2 (expand → child rows, W1), B6, B10.
- **Amends:** 0017, 0027, 0040, 0068, 0135, 0148.
- **Depends on:** TV.2, TV.3.
- **Runs:** subagent + Dylan (the Finder cases above)

#### TV.5 — Commands on a selection spanning folders
- **Goal:** every command TV.2 turned off works on a selection across levels, on each item's
  own path, in row order. Drops on nested rows target the containing folder. Renaming an
  expanded folder keeps it expanded.
- **How:** `ListTree.selectedItems` is the one source for `ClipboardCommands.selectedURLs`,
  `FileCommands.selectedPaths`, Open, Open With, Quick Look, services, drags and the status
  count; `selectsAcrossFolders` goes. A selected folder and its selected descendant queue the
  folder only. Operations hold paths, so Undo needs no change (0072). Cursor after trash picks
  the next flat row. Rename re-keys the expanded paths under the old name.
- **Files:** `Sources/Browser/ListTree.swift`, `Pane.swift`, `Pane+CursorAfterTrash.swift`,
  `FileCommands.swift`, `ClipboardCommands.swift`, `OpenWith.swift`, `SystemCommands.swift`,
  `Sources/Interface/ListingViewController+Drop.swift`, `QuickLookController.swift`,
  `BrowserWindowController.swift`, their tests.
- **Test:** window-level on a `DiskImage`: a root file and a nested file selected, Trash trashes
  exactly those two and Undo restores both; Copy writes both URLs; a folder and its child
  selected trashes one item; a drop on a nested file lands in its folder; Rename of an expanded
  folder, then Undo, keeps it expanded both times.
- **Amends:** 0066, 0069, 0071, 0072, 0115.
- **Depends on:** TV.4.
- **Runs:** subagent

#### TV.6 — Expanded folders are remembered
- **Goal:** a pane's expanded folders survive quit, Back and Forward, and Undo Selection covers
  tree selections.
- **How:** `TabState.PaneState.expanded` and `History.Entry.expanded` hold folder paths, omitted
  when empty; a restore expands each as its parent's rows list it and drops the rest.
  `SelectionHistory.Position` holds the selection per folder; a step naming a collapsed folder
  restores the part still shown, and is skipped when that changes nothing.
- **Files:** `Sources/Browser/TabState.swift`, `History.swift`, `SelectionHistory.swift`,
  `Pane+SelectionUndo.swift`, `Pane.swift`, `ListTree.swift`, their tests.
- **Test:** an encode and decode round trip; a window-level restore shows two levels expanded
  with a nested row selected; a restore whose expanded folder is gone shows the rest; Back
  restores the tree; Undo Selection after a Shift-↓ across levels. From TV.5's review
  ([0148](decisions/0148-list-tree.md), known limits): an expanded hidden folder renamed, with
  hidden files turned off before newer rows list its new name, must not leave its folder's rows
  skipped for good; fix it if the test shows it.
- **Budget:** B1.
- **Amends:** 0077, 0080. Record that Finder remembers per folder on disk and this is per pane.
- **Depends on:** TV.5.
- **Runs:** subagent

#### TV.6b — The tree survives a view switch, a split and a spring back
- **Found:** 2026-12-08, TV.6's review. `setViewMode(.column)`, `Pane.copy` (a split) and
  `springBack` each close the list's tree, so the list comes back with nothing expanded. Finder
  keeps a list's expanded folders through a switch to another view and back.
- **Goal:** a list switched to column view and back to the same folder shows the folders it had
  expanded, with its selection; a split's new pane shows the folders its source shows expanded;
  a spring-loaded drag that returns shows the list as it was left.
- **How:** carry `ListTree.expandedFolders` and the nested selection through each, restored by
  `Pane.restoreTree` as TV.6 restores a Back entry; no second restore path.
- **Test:** one window-level test for each of the three.
- **Amends:** 0148.
- **Depends on:** TV.6.
- **Runs:** subagent

#### TV.7 — Tree bench cases
- **Goal:** the budgets are measured with a tree open.
- **How:** UI bench cases on W2 with 20 folders of W1 shape expanded: 500 ↓ presses crossing
  branch borders and 100 Cmd-A (B6), a sort change (B8), expand to child rows (B2, W1), Option-→
  on W3's root with stalls counted (B10), footprint (B9). `docs/performance.md` lists them.
- **Files:** `Sources/Searcher/UIBench.swift`, `Sources/Bench/`, `docs/performance.md`.
- **Budget:** B2, B6, B8, B9, B10.
- **Depends on:** TV.6.
- **Runs:** alone (bench step)
- **Open:** the UI scenarios `tree` and `tree-expand-all` and the no-tree rerun of B2, B6 and
  B10 have no numbers. The bench refuses a locked screen. Run them unlocked on a quiet machine
  and record the numbers, then add the tree scenarios to CI.

#### TV.8 — Expand All on a deep tree meets B10
- **Found:** 2026-12-08, in TV.7. Option-→ on W3's root expands 8,853 folders in about 1 s on
  the model alone, with five main-thread passes over 50 ms and the longest near 270 ms.
- **Known:** the main thread's time goes to `Pane.startLoad`, where `BlockingCallThread.start`
  makes one thread per branch load, to autorelease-pool releases, and to `restartStallTimers`
  and task creation.
- **After TV.11:** in the app, W3's 8,853 folders list in 17.8 s with a longest stall of 5.1 s
  (60 Hz screen-sharing display). Most of the main thread's time is in
  `ListingViewController.refreshRows`, run once for each branch remap's report.
- **How:** refresh the list once per run-loop pass. Then load the branches of one Expand All in
  batches, or on reused threads.
- **Also:** the tree reuses its kept selected rows when the selection's version and count are
  unchanged (TV.11). A selection holding a name not yet listed can keep its count while a patch
  removes one selected row and lists that name. Reuse the kept rows only for a selection with
  no such name, with a test.
- **Test:** the `tree-expand-all` scenario's longest stall.
- **Budget:** B10.
- **Depends on:** TV.11, for a run that finishes.
- **Runs:** alone (bench step)

#### TV.11 — A sort change with a tree meets B8, and Expand All's bench finishes
- **Found:** 2026-12-08, first unlocked run of TV.7's scenarios, over screen sharing (a 60 Hz
  virtual display; `main` misses B2 and B6 there too, so only these two results are the
  tree's own).
- **Sort:** `tree`'s sort change takes 728 ms median and 752 ms p95 against B8's 150 ms, with a
  main-thread stall near 680 ms each time. Without a tree the same change takes 39 ms.
- **Expand All:** `tree-expand-all` fails with "the expanded folders did not all list in 90 s":
  801 folders expanded on W3, 511 folder watches. The model alone lists them in about 1 s.
- **How:** profile both with `sample` first. Fix the cause, not the bench's wait.
- **Test:** a test that fails without each fix; both scenarios rerun.
- **Budget:** B8, B10.
- **Depends on:** TV.7.
- **Runs:** alone (bench step)

#### TV.9 — One watch for the whole tree
- **Found:** 2026-12-08, in TV.7. FSEvents allows 512 streams in one process. With 801 folders
  expanded, 289 go unwatched, and each failure logs an error. With 8,853 expanded, starting the
  streams takes 3.5 to 11 s and 60 MB or more.
- **How:** needs a design and a decision record first. Either one stream that takes many paths,
  or one recursive stream at the tree's root that hands each event to the branch of its parent
  folder.
- **Test:** 600 folders expanded, a file made in the last one shows in its rows.
- **Depends on:** TV.7.

#### TV.10 — Quick Look's items in a large tree
- **Found:** 2026-12-08, in TV.7. With the Quick Look panel open and 105,000 tree rows
  selected, `treeItems` takes about 300 ms on each selection change, against B6's 16 ms.
- **How:** build the URLs from the rows when the panel asks for them, as `listItems` does.
- **Test:** a bench case for Cmd-A with the panel open.
- **Budget:** B6.
- **Depends on:** TV.7.

#### TS.1 — The press and key-focus tests fail on this Mac
- **Found:** 2026-12-07. 17 Interface tests fail every run on `finder-parity`, on 06f1907, on
  `main` 7cac1c1, and on 9c42aaa and 371aea7 from October, whose gate was logged green on
  2026-10-24 under macOS 27.0.1. The Mac has run macOS 27.2 since 2026-10-31, and no green gate
  is logged after it. The screen lock is not the cause: they fail unlocked.
- **The tests:** the `RealPress` ones (`reposted == nil`), the key-focus and `BeepGuard` ones
  (`theSidebarKeepsItsOwnKeys`, `ctrlTabWithOneTabMovesTheKeyViewLikeAppKitDoes`,
  `tabFromTheSidebarGivesTheFocusedPaneTheKeysAndTheRing`, `escapeInTheLastColumnChangesNothing`,
  the preview-text ones), the sidebar glass frames, the sidebar glyph colour, the eject press
  through the window, and the server share icon.
- **Known:** the test process is never active and no window is key (`activationPolicy`
  `.prohibited`), from a background session and from an Aqua `launchctl` job alike. In a bare
  window with two table views, a Tab `keyDown` beeps and moves nothing, while
  `selectNextKeyView` moves the focus. The accent colour resolves right; the selected glyph
  isn't drawn in it. Event-posting and Accessibility permissions are off and unused.
- **Not known:** whether macOS 27.2 changed AppKit, or this Mac's state did. Dylan to run
  `./scripts/test --filter theSidebarKeepsItsOwnKeys` from Terminal.app at the Mac's own screen:
  a pass there means a test process started remotely can't take the keys.
- **Goal:** the 17 pass in the gate as agents run it, or each tests the same behavior by a route
  that needs no active app, and a canary at `BeepGuard`'s install fails the run with one message
  naming the condition (app not active, Tab inert, macOS and SDK versions) before 17 tests do.
- **Files:** `Tests/InterfaceTests/RealPress.swift`, `BeepGuard`, the tests named, `TestSupport`.
- **Runs:** subagent + Dylan (the run at the Mac)

#### SI.1 — A share's icon on macOS 27.2
- **Found:** 2026-12-08, by TS.1's builder and confirmed by its reviewer on 7be3a21.
- **Today:** `TypeIconCache.shareIcon` reads `GenericSharepoint.icns` from `CoreTypes.bundle` by
  name (`TypeIconCache.swift:14`). macOS 27.2 ships no such file, so a server's share rows show
  the volume icon, and `aWindowAtAServerReadsTheShareIconFromTheSystem` fails for that reason.
- **Goal:** a share row shows the icon Finder shows for it on every supported macOS, read from a
  source that doesn't name a file the system may drop; a missing source fails loudly once.
- **Probe first, and record it:** what Finder draws for a share row on 27.2 and on macOS 14;
  whether `NSWorkspace` gives it for the share's URL or type; `SidebarServerDrive.icns` and
  `GenericNetworkIcon.icns` are the nearest files left in the bundle.
- **Files:** `Sources/Interface/TypeIconCache.swift`, `ServerListingTests.swift`.
- **Runs:** subagent + Dylan (Finder's share rows on 27.2)

#### TS.2 — Tests that bound real time fail in a parallel run
- **Found:** 2026-12-08, hunting `cancelAllReturnsAtOnceWhenOnlyAPlanningCopyIsLeft`, which
  failed once in the gate on 4e6513c and passes alone. A sample 12 s into a parallel run showed
  all 15 cooperative threads running synchronous test bodies that do disk work (`FileCopierTests`
  `makeFile`, `TrasherTests`, `FileOperationQueueDiskTests`, `FileMoverTests`,
  `UndoHistoryDiskImageTests`) and 620 live `BlockingCallThread`s. A `Task` start or actor hop
  then waits behind them: the same `cancelAll` took 30 ms to 800 ms within one run, and dozens of
  fast tests reported about 10 s.
- **Done:** 146dfde took the 500 ms bound out of `cancelAllFinishesAtOnce`; its callers hold
  their operation back, so a cancel-all that waited runs into the deadline.
- **Left:** the same shape in `FileEventStreamTests.stopSilencesTheStream`,
  `StallWatchdogTests.blockUnderTheThresholdIsNotReported` and
  `aFlushWritesAnInsertStartedJustBeforeIt`, each seen failing once under load.
- **Goal:** no test's result depends on how long the pool takes: each of the three proves its
  point by an injected clock or by an event, as 146dfde does. Then decide, with a measurement,
  whether the disk-bound test bodies move their blocking work to `BlockingCallThread` or run
  serialized as InterfaceTests do (0064), so they stop holding the pool.
- **Files:** the three tests and their helpers; `TestSupport`.
- **Runs:** subagent

#### TS.3 — Window tests list folders as the app does
- **Found:** 2026-12-08, TV.6's review. `Sources/Searcher/main.swift` builds its
  `ListingService` with `RecentListings()`; the window fixtures in InterfaceTests build it
  without, so a pane in a test never gets kept rows in the turn it starts loading. TV.6 as first
  built crashed the app on Back over kept rows and no window test saw it. 122804e gave
  `ListTreeViewTests` the app's setup.
- **Goal:** one shared helper builds the service as `main.swift` does, and every window fixture
  uses it: first `ListTreeAcrossFoldersTests` and `ListTreeCommandsTests`, then
  `BrowserWindowControllerTests`, `WorkspaceWindowsTests`, `WorkspaceWindowsRestoreTests`,
  `WorkspaceWindowsHistoryTests`, `PaneViewControllerTests`, `ListingViewControllerTests`,
  `ColumnViewControllerTests` and `SpringLoaderTests`. A test that needs no kept rows says so.
- **Test:** the suites pass; any test that fails with kept rows is a finding to fix or record.
- **Runs:** subagent

#### CP.1 — Copy and Duplicate of a read-only folder that holds something
- **Found:** 2026-12-07, by ZP.1's builder and confirmed by its reviewer on 06f1907.
- **Today:** `FileCopier.copy` fails `permissionDenied` at the first item inside a folder whose
  mode has no owner write bit (0555 `sub` holding `file`). The recursive `copyfile` sets the
  folder's mode before it fills it. Copy, Duplicate, a drop that copies, and Compress off APFS
  (0146) all fail on such a tree. Finder copies it.
- **Goal:** a tree with read-only folders copies whole, each folder ending with its own mode,
  flags and dates. A cancel or failure partway leaves nothing, read-only copies included
  (`Trasher.deleteMadeItem`, 0146). Undo of the copy trashes it.
- **Probe first, and record it:** what Finder leaves for a 0555 folder, a `uchg` folder and a
  0000 folder (which can't be read at all); whether `clonefile` first, as Compress does, is the
  route for one volume, and what the copy does across volumes.
- **Files:** `Sources/Base/FileCopier.swift`, `Sources/Browser/FileOperationQueue.swift`, their
  tests.
- **Test:** on a temp folder and on a non-APFS `DiskImage`: a tree with a 0555 folder holding a
  file copies to an equal tree with the mode kept; a cancel partway leaves nothing; Undo trashes
  the copy; Compress of several items holding it works off APFS, and 0146's consequence goes.
- **Amends:** 0146, and the copy record `FileCopier` follows.
- **Runs:** subagent

#### PT.1 — A title at the top of every pane
- **Dylan, 2026-12-07:** "each window/panel gets its own title that is always visible, at the
  top of each panel. right now only the overall window title updates when a panel is focused,
  but this is confusing. then, the overall window title can probably be used for somthine else".
- **Goal:** every pane shows its own title in a row at its top, always, with one pane too: the
  folder's icon and name, as the window title shows them today, updated as soon as the pane's
  title location changes (0128, "selecting a directory should update the title right away").
  Column view shows the focused column's folder, as the path does (0052). The focused pane's
  title is emphasized and the others are dimmed, in an inactive window too, so the title also
  says which pane has the keys. A click on a title focuses its pane. The name truncates in the
  middle and never wraps.
- **Layout:** the row sits below the toolbar and tab strip, over the pane's top edge, as a flat
  translucent bar in 0133's style. The list's header, the columns and the placeholder views
  start below it; this brings back a top inset that 0144 removed with the path row, so read
  0144's "No row, no inset" and 0133 first. Drags over the row pass to the list, as they do for
  the status badge. `PaneStatusView`'s badge stays where it is.
- **The window title:** shows the saved workspace's name when the window has one
  (`Workspace.name`), and otherwise the focused pane's folder as today. Dylan hasn't chosen what
  it shows; this is the default taken, and the record says so.
- **Files:** a new `Sources/Interface/PaneTitleView.swift`, `PaneViewController.swift`,
  `BrowserWindowController.swift`, `ListingViewController.swift`, `ColumnViewController.swift`,
  their tests.
- **Test:** a window-level test: a split shows two titles naming each pane's folder; selecting
  a folder in one changes that title only; focusing the other pane swaps the emphasis; the
  list's first row starts below the title row; a window with a named workspace is titled with
  its name.
- **Budget:** B6 (a selection change rewrites a title), B2 unchanged.
- **Amends:** 0128 (the title), 0133, 0144. **New record:** 0149.
- **Depends on:** TV.3 (`ListingViewController.swift`).
- **Runs:** subagent + Dylan (a look by hand)

### Ideas to explore
- More ways to show which pane in Searcher is active (mute other panes, optional focus outline, etc)
