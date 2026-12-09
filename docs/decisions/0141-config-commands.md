# 0141. Commands in the config file

- **Date:** 2026-10-31
- **Status:** accepted
- **Amends:** [0123](0123-config-is-the-settings.md) and [0126](0126-config-comments.md) (one
  more key, `commands`, and what a new file holds),
  [0067](0067-operations-panel.md) (the panel lists command runs too)

## Context

Dylan, 2026-10-31, after asking what user scripts would be for: "simple config commands, mark the
JS scripts as not scheduled". The uses he named: convert selected FLACs with ffmpeg, `beets
import` a folder, rsync the selection to the NAS, open the selection in an editor, git pull in
the folder, copy a path variant. None needs a scripting language or a shell, only a program, its
arguments and the selection.

## Decision

- **The shape.** `config.json` has a `"commands"` list, `[]` by default:

  ```jsonc
  "commands": [
    {"title": "Convert to ALAC", "run": ["~/bin/to-alac", "$selection"]},
    {"title": "Pull", "run": ["git", "-C", "$folder", "pull"]}
  ]
  ```

  Each entry has a `title`, a string that isn't empty, and `run`, a non-empty list of strings,
  and nothing else: any other key is an error, as an unknown key is anywhere in the file (0123).
  Errors name their place: `commands[2].run must be a non-empty list of strings, not []`. A file
  with an error in a command sets nothing, as for any error.
- **One declaration.** `commands` is declared beside `shortcuts` in `ConfigFile`
  (`commandsKey`, `commandsComment`), which is where the file's keys that aren't preferences
  live; it isn't a `Settings.preferences` entry because its value is a list, not a scalar with
  a default. `ConfigFile.parse` reads it, `ConfigFile.data` writes it into a new file with its
  comment (0126), and `Settings.commands` holds it. The app never patches it: no `ConfigPatch`
  touches it. A new file holds the commands the settings have, so a move to a new place keeps
  them; a file made from nothing has `"commands": []`.
- **The ID** is `user.` and the title lowercased, each run of characters that aren't letters or
  digits one `-`, none at either end: "Convert to ALAC" is `user.convert-to-alac`. A title with
  no letter or digit is an error, and two entries with one ID are an error naming both. Built-in
  IDs have no `user.` prefix, so a user command never replaces one.
- **Shortcuts** are not a field of the entry. They go in `"shortcuts"` by the ID, like any
  command's, so the Shortcuts pane lists the user's commands (in a Commands section after the
  menus' sections) and records them, and the file's reserved and fixed chord checks apply. A
  shortcut is accepted for a user ID only when the same file defines that command. User
  commands have no default chords.
- **Placeholders**, in any argument: `$folder` is the pane's folder, `$other` the other pane's
  folder, `$$` a `$`. `$selection` must be a whole argument; it becomes one argument per selected
  item in display order, or the pane's folder with nothing selected, read from the rows' names
  with no file-system call, as Copy Path reads them (0035). Any other `$`, `$file` or a lone `$`
  or `$5`, is an error: a placeholder misspelt would otherwise reach the program as text. A `~`
  or `~/` at the start of an argument is the home folder.
- **When a command is off.** At a server, which has no folder (0114); with no other pane, for a
  command that names `$other`; while a selected row has no location (an unmounted share); and in
  a window with no `CommandRuns`, as the UI bench opens. A key runs its command whether or not
  it is enabled, so the run checks again.
- **The program.** An `argv[0]` with a `/` is a path, relative to the pane's folder when it
  doesn't start with one. One without is looked for in the login shell's `PATH`: an app started
  from the Finder gets launchd's `PATH`, which has none of Homebrew's folders. The shell is the
  user's from `getpwuid`, run at the first run that needs it, off the main thread, as
  `<shell> -l -c 'printf "\n__SEARCHER_PATH__%s" "$PATH"'`; what follows the last marker is the
  `PATH`, so a startup file that prints something doesn't spoil it. A good read is kept for the
  app's life; a failed one fails the runs waiting for it, loudly, and the next run reads again,
  so a startup file the user fixes takes effect without a relaunch. A shell that takes more than
  `CommandRuns.pathTimeout` (10 s) is stopped and the run fails saying so; the time bounds the
  read even when the shell has exited and something its startup files started in the
  background holds its output open, since after `terminate()` a `ChildProcess` waits for its
  process's exit and no longer for its pipes. A program not found fails naming it and the `PATH`
  searched; nothing falls back. A pane's folder that is gone fails naming the folder, and a
  script whose `#!` names a program that isn't there fails naming that program, both checked
  just before the launch, since the launch would blame the script for either. The child gets
  that `PATH` too, so a script's `#!/usr/bin/env python3` finds what the user's Terminal finds.
  Tests pass the search path or a stand-in shell (`CommandRuns.SearchPath`).
- **Running.** No shell. Each run is a `ChildProcess`, the plumbing `SmbutilShares` had, moved
  to Base so both use one copy (the second occurrence, shared because it lifted out whole): stdin
  `/dev/null`, the working folder the pane's, stdout and stderr each drained to the end on a
  thread of its own (stdout read and none of it kept, stderr's last 4 KB kept), the end waited
  for with a semaphore the termination handler signals, on `BlockingCallThread`s with
  `requireCurrent` first (0038, 0115). Runs start at once, beside each other and beside the file
  operations: a command isn't queued behind a copy, and `FileOperationQueue` isn't involved.
- **Shown in the operations panel**, one row per run, in the window that started it (0067):
  the title and a moving bar while it runs, with Stop; a failure (a launch error, a status other
  than 0, a signal) stays as "“Convert to ALAC” exited with status 1" with the last six lines of
  stderr under it, until Clear. A run that ends well leaves the panel. The panel shows itself
  for a run still going after `OperationsViewController.attentionDelay` (1 s), once, and for a
  failure, once, as for a file operation: a run that brought the panel up and then fails asks
  again, so the failure shows if the user closed the panel meanwhile. A command that copies a
  path never flashes the panel. The runs live in `CommandRuns`, one for the app, beside the
  queue rather than in it: the queue's lanes, plans, conflicts and undo records describe file
  operations, and a run has none of them. Each run carries its window's workspace ID;
  `WorkspaceWindows` gives each panel its window's runs, a run with no window of its own to the
  most recently active window, and a closed window's runs to the most recently active window
  (`CommandRuns.handOver`), as 0067 does for operations.
- **Stopping.** Stop sends `SIGTERM`, then `SIGKILL` `CommandRuns.killDelay` (2 s) later if it
  is still running; the run is always waited for, so it is reaped, and leaves the panel when it
  has ended. A run stopped before its process started, as while the `PATH` is read, leaves at
  once, and a process that starts for it after is ended at once. A stopped run is no failure.
  Quitting calls `CommandRuns.stopAll()` from `applicationWillTerminate`, beside
  `ServerShares.stop()`, which sends `SIGTERM` and doesn't wait; a program that ignores it
  outlives the app and is reaped by launchd. A command that leaves a process in the background
  holding its stdout or stderr open stays running until that process exits or Stop is pressed,
  since a run ends when both pipes are drained.
- **No undo.** A command does what its program does, which the app can't see or reverse. Its
  results show as the folder's watch reports them. It isn't in the undo history.
- **Registered with the built-ins.** `AppCommands.keyBindings(settings:…)` registers
  `Settings.commands` after the command sets, so the palette, `KeyBindings`, the menus and the
  Shortcuts pane take them from the one registry; `PaneViewController` finds a user command's
  binding from the settings. There is no second registry. Every command has a menu item (0060):
  a Commands submenu at the end of the File menu lists them, or Open Config File while there are
  none, and a row's context menu has a Commands submenu when there are any.
- **Live reload** (as 0122's). A read that changes the commands tells the settings' observers
  once; `PaneViewController.keyBindings(for:)` keys its cache on them too, so the bindings are
  made again once, and the tables, palette and Shortcuts pane follow. The Commands submenus are
  filled again only when the commands' IDs or titles change.

## Alternatives considered

- **A shell string, `"run": "ffmpeg -i $selection …"`** — rejected: quoting a selection with
  spaces, quotes or `$` in its names for a shell is where scripts go wrong, and Dylan asked for
  no shell.
- **A `shortcut` field in each entry** — rejected: a second way to give a command a chord, which
  the Shortcuts pane would have to write somewhere other than `shortcuts`.
- **`commands` as a `Settings.preferences` entry** — rejected: a preference is one scalar with a
  default and a patch; a list the app never writes would add a kind used once.
- **Queue runs in `FileOperationQueue`** — rejected: its lanes would hold a command behind a copy
  to the same disk, and its snapshots, conflicts and undo records don't describe a run.
- **The app's launch `PATH`, or a fixed list with `/opt/homebrew/bin`** — rejected: the first has
  no Homebrew, and the second guesses where the user's tools are instead of asking their shell.

## Consequences

Launch only parses the list (B1 unchanged); the login shell runs at the first command that names
a program without a `/`, off the main thread. A user command whose program hangs holds two
threads until it is stopped. A command renamed in the file gets a new ID, so its shortcut under
the old ID becomes an error that names it.

## Amendment: runs whose work outlives a stop (2026-12-07, QA.1)

`CommandRuns.start(…, outlivesStop: true)` is for a program that hands its work to a process
outside the run, as `automator` hands a Quick Action to Automator's runner. Stopped and ended,
such a run doesn't leave the panel: it stays `stopped`, reading "Stopped waiting for “x”" over
"It may still finish.", until it is cleared. Config commands don't use it: their stop ends
their program ([0147](0147-quick-actions.md)).
