# 0150. Copy a read-only folder by opening it while copyfile fills it

- **Date:** 2026-12-07
- **Status:** accepted
- **Amends:** [0062](0062-file-copier.md): "On a failure or a cancel, the copier removes what it
  wrote at the destination with `removefile(3)`", and its consequence "A partial tree with a
  locked file in it can't be removed". [0146](0146-compress.md): "`FileCopier`'s recursive
  `copyfile` sets a folder's mode before filling it, so it fails on a read-only folder that
  holds anything", and its consequence "Off APFS, several items holding a read-only folder with
  anything in it fail the compress with `permissionDenied`". [0065](0065-operation-queue.md):
  "Each item is copied, then its source deleted with `Trasher.deletePermanently`".

## Context

CP.1. `FileCopier.copy` failed with `permissionDenied` at the first item inside a folder whose
mode has no owner write bit, such as a 0555 `sub` holding `file`. Copy, Duplicate, a drop that
copies, Compress off APFS and the staged copy of a replace all copy with it, so all of them
failed on such a tree. Finder copies it.

### Probe (macOS 27.2, build 26B123, M1 Max, 2026-12-07)

**`copyfile` with a status callback**, `COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_NOFOLLOW |
COPYFILE_RECURSIVE`, the flags 0062 uses, on `tree/sub/file`:

- At `COPYFILE_RECURSE_DIR`/`COPYFILE_FINISH` the new folder already has its source's mode
  (0555) and flags (`uchg`). The first file then fails with `EACCES` for 0555 and `EPERM` for
  `uchg`.
- At `COPYFILE_RECURSE_DIR_CLEANUP`/`COPYFILE_FINISH`, after the folder's entries, `copyfile`
  sets the folder's mode and flags again from the source.
- So a callback that, at `RECURSE_DIR`/`FINISH`, takes `uchg` off the new folder and adds owner
  write and search lets the entries in, and the folder ends as 0555, or `uchg`, with them in
  it. Checked on the boot volume (APFS) and on an HFS+ disk image.
- A 0000 folder fails at `RECURSE_DIR`/`ERR` with `EACCES` before anything is written into it.

**Finder**, driven by `osascript` telling Finder to `duplicate`, on three trees, each a folder
holding `sub` holding `file`:

| `sub` | Duplicate on one volume (APFS) | Duplicate to an HFS+ disk image |
|---|---|---|
| 0555 | whole; `sub` 0555 with `file` | whole; `sub` 0555 with `file` |
| `uchg` | whole; `sub` locked with `file` | whole; `sub` locked with `file` |
| 0000 | fails; nothing left | fails; leaves an empty folder carrying Finder's resumable-copy attributes (`com.apple.finder.copy.checkpoint#N`, `com.apple.finder.copy.source`, `kMDItemResumableCopy`) |

On a 0000 folder the AppleScript error is "An item with the same name already exists in this
location" (-15267), though no such item exists. A folder holding a readable `a`, a 0000 `m`
and a readable `z` fails the same way with nothing of `a` copied, so Finder checks
readability before it copies. What Finder's own window shows on a 0000 folder, and whether it
offers Skip, wasn't seen: its UI can't be driven from here. Finder's `move` to another volume
by AppleScript copied and kept the source, so how Finder deletes the source of a cross-volume
move of a read-only tree wasn't seen either.

**`clonefile` first, as Compress does.** `clonefile(2)` of a whole tree of 500 folders with 10
small files each took 0.037-0.052 s; `copyfile` of the same tree, which clones each file,
took 0.70-0.81 s (5 runs each, warm cache, boot volume). A clone keeps a read-only folder
whole. It is one call: nothing reports progress until it returns and a cancel can't stop it.
It returns `EXDEV` across volumes and `ENOTSUP` off APFS, so copies there still need
`copyfile`, read-only folders included.

## Decision

- **Open the folder while it fills.** `FileCopier`'s callback, at `RECURSE_DIR`/`FINISH`,
  takes `UF_IMMUTABLE` off the new folder and adds owner write and search to its mode, each
  only where missing, with `lchflags` and `fchmodat(AT_SYMLINK_NOFOLLOW)`. `copyfile` sets the
  source's mode and flags again at `RECURSE_DIR_CLEANUP`, before 0062's creation date, so the
  copy ends as its source is. A failure to open the folder stops the copy with its error, on
  the new folder's path.
- **Remove what a stopped copy wrote with `Trasher.deleteMadeItem`** (0146), not `removefile`.
  A finished folder of a stopped copy has its source's mode and flags again, so `removefile`
  failed with `EACCES` on a read-only one holding anything and `EPERM` on a locked item, and
  left the partial copy. `deleteMadeItem` opens each folder and unlocks each item inside the
  copy, without following links or leaving the volume, and then deletes it.
- **A replace takes away a staged copy with `deleteMade`.** The copy staged for a replace
  (0065) is ours, and keeps its source's modes, so a cancel, a declined delete or a failure
  before it is in place deletes it as Compress deletes its folder.
- **A move to another volume deletes its source whole or not at all** (`Trasher.deleteWhole`).
  Once copies take read-only folders, the source's delete is reached with them in it, and
  `FileManager.removeItem` deleted part of such a tree and then failed: a probe of `tree`
  holding `a.txt`, a 0555 `sub` with `file`, and `z.txt` removed `z.txt` only, with `EACCES`.
  Undo then trashed the copy, and the only `z.txt` was in the Trash. So before anything is
  deleted, `deleteWhole` walks the source with `fts`, not following links or leaving the
  volume, and checks that it can all go: no entry carries `UF_IMMUTABLE`, `SF_IMMUTABLE`,
  `UF_APPEND` or `SF_APPEND`; every folder can be read, so a 0000 or 0300 folder is refused;
  every folder without owner read, write or search belongs to the user, so it can be opened; no
  other volume is mounted inside, since `FTS_XDEV` lists a mount point without entering it and
  the delete would empty the rest and then fail there; and the folder holding the source can be
  written and isn't locked. If it can, each closed folder is opened, outermost first, with
  `fchmodat(AT_SYMLINK_NOFOLLOW)` (no flag is cleared, since the check found none), and the
  source deleted: the move is a move, and Undo moves the tree back with its modes. If it can't,
  nothing in the source changes, the copy is kept and recorded as a copy (0116), and the item
  fails with the error on what blocked it: `EPERM` on a locked item, `EACCES` on an unreadable
  folder or a closed folder of another user's, `EXDEV` (`crossVolume`) on a mount point, and
  the holding folder's own error on it. The refusal of another user's closed folder isn't
  tested: it needs a second user. `deleteWhole` and `deleteMadeItem` share one walk and one
  folder-opening helper in `Trasher`.
  Finder moves a read-only folder the user owns to another volume when the move is asked for,
  and copies a locked item rather than moving it. That comes from general knowledge of Finder,
  not a probe: AppleScript's `move` to another volume copies, so Finder's move couldn't be
  watched from here.
- **A folder that can't be read fails the copy** with `permissionDenied` on that folder and
  leaves nothing, as Finder's copy on one volume does. Finder's resumable-copy remains across
  volumes have no counterpart here.
- **Copy stays on `copyfile`.** Clone-first for one volume isn't taken here: it isn't needed for
  read-only folders once `copyfile` handles them, and it would drop progress and cancel for
  the length of the call, which 0062 decided on. Compress keeps clone-first (0146), since its
  copies show no progress of their own.

## Alternatives considered

- **Clone first in `copy`, as Compress does** — not taken in this step: it would fix only one
  volume, and drop 0062's progress and cancel during the clone. It is 15-20 times faster on
  many small files, so it is a question for Dylan, not a rejection.
- **Copy each folder's mode after the whole copy, with a walk of our own** — rejected: a second
  walk of the tree, and `copyfile` already sets each folder's mode and flags again once it is
  full.
- **Open the source's folders instead** — rejected: it changes the user's items, and fails on
  folders the user doesn't own.
- **Skip the folder's mode and keep it writable** — rejected: the copy wouldn't be its
  source's, and Finder keeps the mode.

## Consequences

Copy, Duplicate, a drop that copies, the copy of a cross-volume move, the staged copy of a
replace and Compress off APFS all take read-only and locked folders. Each folder costs one more
`lstat` in the callback, and an `lchflags` or `fchmodat` only where it is closed; on the 5,500
entry tree above the `lstat` measured within run-to-run noise (0.68-0.80 s with it, 0.70-0.81 s
without). A cancel of a copy holding locked files now removes it instead of leaving it.

A move to another volume walks its source once more before the delete, one `lstat` per entry.
On the 5,500 entry tree above an `fts` walk with an `lstat` of each entry (`find -x -ls`) took
0.03 s, against 0.70-0.81 s for `copyfile` of the same tree on one volume; a copy to another
volume writes every byte and takes longer still. A move within a volume is a rename and never
reaches the check.

A delete that fails despite the check can still leave part of a moved source, and fails the
item loudly with what stopped it. The check covers flags, modes, ownership of closed folders,
unreadable folders, mounts inside and the holding folder. It doesn't read ACLs or the sticky
bit, so an entry whose ACL denies `delete` or `delete_child`, a sticky folder holding another
user's item, or a change made between the check and the delete can do that.

A folder whose ACL denies `add_file`, and an append-only (`UF_APPEND`) folder, still fail a copy
of what holds them, and the copy leaves nothing. Both are as they were before this record.
