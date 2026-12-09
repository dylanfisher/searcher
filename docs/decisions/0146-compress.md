# 0146. Compress: ditto as Finder's Compress, written in a hidden folder, undone to the Trash

- **Date:** 2026-12-07
- **Status:** accepted; amended by [0150](0150-copying-read-only-folders.md) (a copy takes a
  read-only folder, so several items holding one compress off APFS)

## Context

ZP.1. Dylan: "right click needs a zip button (use the best archive method the machine has
access to)". That means the facility macOS ships, so the archive is the one Finder's Compress
makes, which Archive Utility and Finder open: no third-party tool, no zip writer of our own and
no new dependency. The command runs in the operation queue
([0065](0065-operation-queue.md)), is cancellable, and undoes as a made item
([0072](0072-undo.md)).

### Probe (macOS 27.2, build 26B123, M1 Max, 2026-12-07)

Inputs: a folder `Folder A` holding `nested/inner.txt` (with an extended attribute) and `link`
(a symlink to it), `Café notes.txt` (with an extended attribute), and `run.sh` (mode 755).
Each archive was expanded with `ditto -x -k` and compared item by item: names, kind and mode,
bytes, link target and extended attributes.

| Tool | One folder | Three items | Links | Modes | `__MACOSX` | Expands to equal items |
|---|---|---|---|---|---|---|
| `ditto -c -k --sequesterRsrc --keepParent` | `Folder A/…` | refused: "Can't archive multiple sources" | kept | kept | yes | yes |
| same, on a file | puts the file under its parent's name (`in/Café notes.txt`) | — | — | — | yes | wrong entry name |
| `ditto -c -k --sequesterRsrc` (no `--keepParent`) on a file | `Café notes.txt` | — | — | kept | yes | yes |
| `ditto -c -k --sequesterRsrc` on a folder holding copies of the items | — | items at the top | kept | kept | yes | yes |
| `bsdtar --format zip` (`--mac-metadata` too) | `Folder A/…` | items at the top | kept | kept | no | extended attributes lost |
| `zip -r -y` | `Folder A/…` | items at the top | kept | kept | no | extended attributes lost |
| `ditto --bom` over the parent folder | — | a BOM keeps only the paths it lists, so it needs every path under every item | — | — | — | not usable |

Other findings:

- ditto follows a top-level link it is given: `ditto -c -k --sequesterRsrc --keepParent lnk`
  archives the folder the link points to, named after that folder.
- With `--keepParent`, a folder's own extended attributes are left out: the copies-in-a-folder
  route wrote `__MACOSX/._Folder A`, `--keepParent` didn't.
- ditto writes UTF-8 names without the zip's UTF-8 flag, as Archive Utility's archives do.
- On SIGTERM ditto leaves the partial archive (58 MB of an 800 MB input after 1 s).
- An unwritable destination: exit 1, "ditto: <path>: Permission denied". A missing source:
  exit 1, "Cannot get the real path for source".

Archive Utility itself wasn't run for a reference archive. It isn't a UI element
(`LSUIElement` unset), so launching it shows a Dock icon, and its compress format is a
preference whose default isn't zip; rule 7 rules that out. The comparison stands on the
documented equivalence instead: ditto's manual says `ditto -c -k --sequesterRsrc --keepParent
src archive.zip` "will create a PKZip archive similarly to the Finder's Compress functionality".
Both ditto and Archive Utility link Bom.framework, and Archive Utility's binary holds Bom's
`sequesterResources` option. Automator's Create Archive action runs `/usr/bin/zip`, so it isn't
Finder's either.

### Names

Finder names an archive of one item after the whole name with ".zip" added
("report.pdf.zip", "Photos.zip") and one of several "Archive.zip"; a taken name gets " 2", " 3"
before ".zip". These come from Finder as Dylan uses it and from the 0063 Keep Both rule; Finder
wasn't run here. `UniqueName.keepingBoth` always adds a number, so it doesn't fit as is.

### Symbol

Finder's binary names `doc.zipper` and `zipper.page` (that symbol's name since macOS 15) next
to the other row-menu symbols, so its Compress item shows the zipper page.

## Decision

- **The tool.** `ZipArchiver` (Base) runs `/usr/bin/ditto -c -k --sequesterRsrc` as a
  `ChildProcess` ([0115](0115-server-shares.md), "The subprocess, exactly"), with
  `--keepParent` for a folder. Its wait runs on a `BlockingCallThread`, as the queue's other work
  does ([0038](0038-slow-volumes.md)). `cancel` terminates the run through `ChildProcess`
  (SIGTERM, SIGKILL 2 s later) and keeps later runs from starting. A failure is
  `FileOperationError.Reason.archiveFailed` with ditto's last line of stderr, or how it ended.
- **One item or several.** One file or folder is archived from where it is. Several items, or
  a link alone, are copied into a folder that is then archived without `--keepParent`, which
  puts the items at the top of the archive and keeps a link a link. Each copy is a
  `clonefile(2)` of the whole item (`FileCopier.clone`) where the volume can clone, and a
  `FileCopier` copy where it can't (`ENOTSUP`, `EXDEV`). A clone writes no data. Both keep a
  read-only folder whole with its contents. (Amended 2026-12-07, CP.1, 0150: `FileCopier`'s
  recursive `copyfile` set a folder's mode before filling it, so the copy failed on a read-only
  folder that held anything.)
- **Hidden and whole.** Everything is written in a new `.searcher-compress-<UUID>` folder beside
  the items: the copies, and the archive as `Archive.zip`. Once ditto exits 0 the name is picked
  (`UniqueName.archive`) and the archive moves out with `FileMover.move`, which never replaces
  anything; the folder is then deleted. A cancel or a failure deletes the folder, so nothing is
  left; one that can't be deleted is `leftBehind`, or the failure. The copies keep their
  sources' modes and lock flags, so the folder is deleted with `Trasher.deleteMadeItem`, which
  first gives the owner write and search on each folder in it and takes `UF_IMMUTABLE` and
  `UF_APPEND` off each item, walking with `fts` without following links or entering another
  volume, then removes it; `FileManager.removeItem` alone fails with `EACCES` on a read-only
  folder that holds a file, and left a full copy of the items behind. The prefix is swept as
  0065's staging and drop folders are, `rmdir` only, before each compress makes its folder.
  An unwritable folder fails with the folder's own path, not the hidden name.
- **The operation.** `FileOperation.compress([String])`, items of one folder. The plan looks for
  each item with `inspect` and fails the whole compress when one is gone or unreadable, since
  an archive without it isn't the one asked for; it plans one item, the folder, in that folder's
  volume's lane, since it writes there (0065). It reads its items, so a move or trash of one,
  or of their folder, is refused while it runs; its name is picked when it runs, as a
  duplicate's is. It is settled from the start for an undo press, as a copy is. Pause holds
  before the next copy and before ditto starts; a running ditto isn't paused. The panel says
  "Compressing “x”", shows a moving bar while it runs (ditto reports nothing until it ends) and
  "“x” couldn't be compressed: <ditto's line>" on a failure.
- **Undo.** The archive is `.created(path, from: .compress(of: items))`. Undo trashes it after
  0072's check; Redo compresses the same items again to the exact path, archiving what is at
  each path now, as a copy's redo copies it: an item that became a folder is archived as that
  folder. `UndoStep.source` became `sources`, so the check and the refusals see every item a
  redo reads. 0072's edge cases apply as for a copy: an item gone at redo fails `sourceGone`
  naming it and drops the entry (12); the archive moved, replaced or rewritten since fails
  `sourceGone` or `notTheSameItem` (7); a volume without a Trash fails `noTrash` and deletes
  nothing (17); the path taken at redo is `exists`, kept once (13).
- **Command.** `FileCommands.compress`, "Compress", no chord (Finder's has none), on when the
  selection can change (`canChangeSelection`). It is in the row menu after Duplicate, with
  `doc.zipper`, and in File after Duplicate. The archive is selected when the pane lists it, as
  Duplicate's copy is.

## Alternatives considered

- **`bsdtar --format zip` or `zip -r -y`** — rejected: both drop extended attributes and write
  no `__MACOSX`, so tags and quarantine don't come back on expanding.
- **Always archive from copies, one item too** — rejected: off APFS a copy of a large folder
  doubles the time and space. One file or folder takes ditto's documented Finder command.
- **A BOM listing the selection** — rejected: a BOM filters each path, so it would need every
  path under each folder, a full walk and a temporary file.
- **Move the items into the hidden folder and back** — rejected: a crash would leave the user's
  items hidden.
- **Name the archive before ditto runs** — rejected: a name taken while it runs would fail the
  move; it is picked once the archive is whole.
- **Part of the selection when an item is gone** — rejected: a smaller "Archive.zip" than asked
  for, quietly.
- **Drive Archive Utility for the reference archive** — not done: it shows a Dock icon (rule 7).

## Consequences

(Amended 2026-12-07, CP.1, 0150: off APFS, several items holding a read-only folder with
anything in it failed the compress with `permissionDenied`, since `FileCopier` couldn't copy
such a folder. It can now.)

A crash or a quit past the 2 s deadline while ditto runs leaves a hidden `.searcher-compress-*`
folder holding a partial archive; the sweep leaves it, since it isn't empty. A one-folder
archive leaves out the folder's own extended attributes, as ditto's `--keepParent` does; one
of several items keeps them. Whether Finder's own archive keeps them too, the exact names
Finder picks, and its `Archive.zip` for several items weren't checked against Finder on this
machine. Off APFS, several items cost a copy each before archiving.
Undoing a compress fills the Trash with archives, and redo archives again. A new kind of item
for the queue to make goes in `Origin`, as this one did.

## Amendment: items of several folders (TV.5, 2026-12-07)

[0148](0148-list-tree.md): a list's tree can select items of several folders. Compress of them
makes one "Archive.zip" in the first item's folder, in the order the list shows them, written
in a hidden folder there as for items of one folder, and the items sit side by side at the
archive's top. Two items of one name, compared without case as `FileOperation.comparable`
does, fail the plan as `exists`, naming the second, before anything is made: they would take
one place in the archive. Where Finder puts such an archive wasn't checked; the first item's
folder needs no new field in `FileOperation.compress` or `Origin.compress`, whose redo already
takes the folder from the archive's path.
