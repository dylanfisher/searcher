# 0129. Row icons at Finder's 18 points, and folders drawn as Finder draws them

- **Date:** 2026-10-28
- **Status:** accepted; list view's row and icon size amended by
  [0135](0135-list-rows-as-finder.md); a refused folder's ask amended 2026-10-31 (below)
- **Builds on:** [0004](0004-listing-view.md) (one type icon per type in rows),
  [0102](0102-thumbnails.md) (Quick Look thumbnails in rows on local volumes),
  [0046](0046-column-view.md) (the icon 16 points in from the column's edge)

## Context

Dylan, 2026-10-28: "make sure we use same directory icons as finder (and same size). finder is on
right." `tmp/shots/fb-1028b-1.jpg` has Searcher's column view on the left and Finder's on the
right, the same six folders, at 2×; `fb-1028b-2.jpg` is a whole Finder window in column view,
with a grey folder, `_example_files`, that has a grey tag.

## What Finder draws, and how it was measured

The shots were read pixel by pixel (a script over `sips` BMP conversions), counting a pixel as
the icon's when its lowest channel is under 235, and compared with icons drawn by a scratch
program at 2× on white with the same rule. The rows are 48 pixels, 24 points, in both apps, and
the names are the same font and size (the word "audio" is 64 × 19 pixels in both).

| | Searcher before | Finder | Searcher after (computed) |
|---|---|---|---|
| Icon frame | 16 pt | 18 pt | 18 pt |
| Folder drawn, pixels | 30 × 26 | 36–37 × 29–30 | 36 × 28 |
| Icon's left edge from the column's | 16 pt | 16 pt (15.5–16.5 across shots) | 16 pt |
| Name's first glyph from the column's | 38 pt | 39.5 pt (both shots, three columns) | 39.5 pt |
| Gap from the icon frame to the name's field | 4 pt | 3.5 pt | 3.5 pt |
| Icon's vertical middle | the name's | the name's | the name's |

A folder drawn at 16 points comes out 30 × 26 pixels, Searcher's exactly; at 18 points 36 × 28,
and at 19 points 36 × 30. The system's folder icon has an 18-point representation beside 16, 24
and 32, and an 18-point frame draws it. The "after" column is worked out from the layout and
these drawings, not read from a new screenshot.

The look differs too. Down the middle of each folder, Finder's has a near-white band, (223, 255,
255), between a light back flap and the front; Searcher's has a dark back flap, (56, 160, 208),
and no band. The band is a sheet of paper: macOS 26 draws a folder with items in it with a sheet
of paper between its flaps (CoreTypes' `Assets.car` holds `FolderComponent_BackFlap`,
`FolderComponent_PaperSheet` and `FolderComponent_FrontFlap`), a tagged folder in its tag's
color, and a folder with a custom icon in that icon. Measured on this Mac:

- `NSWorkspace.icon(for: .folder)`, `icon(forFile:)` on a plain, a full or a tagged folder,
  `NSImage(named: NSImage.folderName)`, the `effectiveIcon` resource value, the old `'fldr'` file
  type and CoreTypes' `GenericFolderIcon.icns` all draw without the paper, and none tints a
  tagged folder. `icon(forFile:)` gives the `public.folder` type icon's representations.
- Quick Look's `.icon` representation of the folder (`QLThumbnailGenerator`) draws Finder's: the
  paper in a folder with an item, none in an empty one, grey for a grey tag. Its `.thumbnail`
  representation, which rows ask for, has none for a folder.
- Cost, local APFS, one at a time: the first `.icon` of each of 37 folders in `/usr/share`, median
  0.57 ms, at most 41 ms; of 124 in `~/projects`, median 0.81 ms, at most 24 ms. Asked again,
  0.05–0.3 ms.

## Decision

- **18-point icons, the name 3.5 points after them.** `ListingCellLayout.iconSize` is 18 and
  `nameX` is 2 + 18 + 3.5, so the icon's left edge stays where it was and the name moves 1.5
  points right. Rows stay 24 points, as Finder's are, so the tag dots (0124) and the eject button
  (0118), which are placed from the cell's trailing edge and centered in its height, don't move.
  The cell layout is shared, so list view gets the same icon and name position. Thumbnails are
  asked for at the icon's size, 36 pixels at 2×.
- **A folder's row shows Quick Look's icon of it.** `ThumbnailService.shows` takes a folder that
  isn't dataless, and `QuickLookThumbnailer` asks for `.icon` for a directory, which it already
  `lstat`s, in place of `.thumbnail`. Everything else is 0102's: only rows on screen ask, off the
  main thread on a `BlockingCallThread`, in the volume's slots, cached, given up after 5 s, never
  on a network volume, and never for rows the volume hasn't answered with. Until it lands, and on
  a share, the row shows the type icon, as before.
- **Tags are part of the cache key.** A folder's icon follows its tag colors, which change no
  modification date, so `ThumbnailCache.Key` holds the entry's `tagLabels`. A folder whose items
  come or go has a new modification date, so it is asked for again too.
- **The folder's watch reads a child folder again when its items come or go.** FSEvents names
  the item, `parent/sub/f.txt`, never `parent/sub`, so `FolderMonitor.change(for:in:)` takes an
  event one level inside a child whose flags include created, removed or renamed as a change of
  that child, by the path's first component, and reads its entry through the usual patch: once
  per batch however many of its items had events. An event there that is only modified, as a log
  appended to or a download being written (`foo/x.part`), changes neither the child's date nor
  its icon, and is dropped, so it starts no patch, which would copy the listing, refresh every
  row on screen and restart a running sort or load. Direct children keep every flag. Deeper
  events change neither the child's entry nor its date, and are dropped as before. The new
  entry's date is a new cache key, so the row asks again and its icon follows.
- **A child folder is walked for its size once at a time.** With folder sizes on, a child whose
  items come and go has a new date at each batch, and a new date is walked again
  (`Pane.startSizeScan`). A folder whose walk is pending isn't asked for again; the dates that
  come meanwhile mark it (`Pane.trailingSizes`), and once the walk lands the folder is walked
  once more, at the date it has then. So an install into `node_modules` under the folder shown
  has one walk of it running and at most one waiting, back to back, and the size shown ends at
  the latest date, as Finder's does. No minimum gap between walks: one at a time already bounds
  them to the disk's pace. The mark is the walk itself (`Pane.walkingSizes` keeps each folder's
  `FolderSizeService.Walk`), and a folder counts as walking only while its walk `isPending`:
  not finished, cancelled or left. A walk stopped without a result, by the pane or by the
  service, as `VolumeEvents` stops the walks under a volume at an unmount or an eject, delivers
  nothing and the pane isn't told, but each scan drops marks whose walks aren't pending, so no
  cancel can leave a folder that is never walked again.
- **No icon for a volume mounted in a local folder**, as a share in `/Volumes` is: the folder's
  volume says local, but Quick Look would read the share. A row skips a folder its service's
  `MountTable` has a volume mounted at, and asks for no folder before the table's first read,
  which asks again once it lands. Without a table, as in tests, `QuickLookThumbnailer` gives none
  to a directory on another device than its parent. 0118's eject code knows only the volumes the
  sidebar can eject, so the mount table, which knows every mount, decides here.
- **A folder refused an icon isn't kept as having none.** Quick Look has an icon for every
  folder, so a folder answered with none was refused, as by the device check for a volume
  mounted there before the mount table read it. `ThumbnailService` keeps no "none" for a folder,
  so once the volume is unmounted the folder asks again and gets its icon, where a kept "none"
  would show the type icon until the folder's date changed. It keeps the refusal until the mount
  table next changes, so the row doesn't ask again at every scroll (amended 2026-10-31, below).
- **Packages, links, volumes and shares keep their type icons**, as 0093 and 0114 have them; an
  alias is a file and gets the thumbnail 0102 gives it.

## Alternatives considered

- **Keep the shared type icon, at 18 points** — rejected: right size, but every folder is the
  empty one, and a tagged folder stays blue, where Finder's isn't.
- **`NSWorkspace.icon(forFile:)` per folder** — rejected: it gives the type icon, without paper
  or tint, measured above.
- **Compose the folder from CoreTypes' flap and paper assets** — rejected: private asset names,
  and it would still need each folder read for items, tags and a custom icon.
- **19 or 20 points** — rejected: 19 draws the same 36-pixel-wide artwork as 18, scaled, and 20
  draws a 38-pixel folder, wider than Finder's.

## Consequences

- A folder on a network volume shows the empty folder at 18 points: asking Quick Look for its
  icon reads the folder over the share, which 0004 and 0102 keep rows from doing.
- A folder whose items change, or that is retagged, shows the type icon for the moment between
  its row's refresh and its new icon landing, as a file saved again does with its thumbnail.
- The first time a folder is shown in a launch, its row draws the plain folder, then pops to
  Finder's icon when Quick Look's lands: the icons are kept in memory only, so each launch asks
  again, from Quick Look's own cache after the first time.
- The cost figures above are for a warm internal APFS disk only. Cold, external and spinning
  disks weren't measured, nor a scroll through a folder of 10,000 folders.
- The Trash folder draws as a plain folder, as it did before.
- A custom icon set on or taken off a folder shows only because that changes the folder's
  modification date (the `Icon\r` file inside it comes or goes); a tool that set only the
  attribute would leave the old icon until the folder next changes.
- List view's numbers weren't measured from a Finder list view shot; it shares column view's
  cell layout, and Dylan should compare it by hand.
- 0004's "Folders with custom icons show the generic folder icon" and 0102's "custom folder
  icons stay out of scope" no longer hold on local volumes.

## Amendment: a refusal is kept until the mount table changes (2026-10-31)

A performance audit (2026-10-31) found that a refused folder was asked again at every scroll
tick. A row's request is dropped when it ends, `updateThumbnails()` runs at every change of the
clip view's bounds, and a folder answered with none had nothing kept, so each such row on screen
started a task, a `BlockingCallThread` and two `lstat`s per tick, and got none again. The
audit's guess at the trigger, firmlinked folders at `/` such as `/Users` (0009), is wrong on
this Mac: `lstat` gives `/`, `/Users`, `/Applications` and `/Library` the same `st_dev`, since
the system and data volumes of a volume group share one, and Quick Look gave every one an icon.
What `QuickLookThumbnailer` still refuses is a folder on another device than its parent at a
path the mount table doesn't list as a mount point, as a volume mounted under a folder reached
through a link can be, and a folder gone or evicted between its listing and the ask.

- **A refusal is kept per cache key until the mount table changes.** `MountTable.changeCount`
  counts the reads that changed its volumes. A row passes it with each ask, and
  `ThumbnailService` keeps a folder answered with none as refused at that count: `cached` gives
  `.some(nil)` and `thumbnail` returns none without asking while the count is the same. A newer
  count drops the older refusals. The rows already ask again when a read changes the table, so
  after a mount or an unmount each refused folder on screen asks once more, and an unmounted
  volume's folder gets its icon. A caller without a mount table, as some tests make, keeps no
  refusal, as before. A folder refused while it was gone or evicted, then brought back with the
  same date and tags, as Put Back, an iCloud download or a restore from a backup can, keeps its
  type icon until the next mount change or relaunch. That is accepted: the ask has to land in
  the moment the folder is missing, and a listed folder that comes back normally has a new date,
  so a new cache key that asks again.
- **The mount-point check is a set lookup.** `MountTable` keeps its mount points in
  `FileOperation.comparable` form as a set, built when a read lands, so `isMountPoint` folds the
  path once and looks it up, where it scanned every mount. A row checks
  `ThumbnailService.shows` before it builds its file's path, so a row that shows no thumbnail,
  as a text file, a package or a link, builds none.
- **Threads stay per call.** 0038 keeps one `BlockingCallThread` per call; a pool would change
  that, and the churn that mattered was the repeated asks.
