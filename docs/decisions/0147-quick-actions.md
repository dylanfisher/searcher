# 0147. Quick Actions: the Services folders' workflows, run by `automator` as a command run

- **Date:** 2026-12-07
- **Status:** accepted
- **Amends:** [0070](0070-context-menus-and-services.md) (the row menu has a Quick Actions
  submenu)

## Context

QA.1. Dylan: "if a user registers quick actions in finder, those should be available in
searcher (like my convert mp3 320 action)". 0070's M4.16 amendment left Quick Actions out: no
public API lists them, and listing Automator's meant parsing `document.wflow`, the workflow's
private format. But a workflow saved as a Quick Action is a Services bundle, and its
`Contents/Info.plist` carries the documented Services keys: `NSServices`, each entry's
`NSMessage`, `NSMenuItem` and `NSSendFileTypes`. Reading those is reading a service's
declaration, not the workflow. What was left open was running one outside Finder.

### What real workflows hold (macOS 27.2, build 26B123)

`~/Library/Services` is empty on the build Mac and `/Library/Services` doesn't exist, so
Dylan's "convert mp3 320" action wasn't there to read; whether it is an Automator workflow or a
Shortcut isn't known. `/System/Library/Services` has five workflows:

- `Encode Selected Audio Files` and `Encode Selected Video Files`: `NSSendFileTypes`
  `public.audio` and `public.movie`, `NSRequiredContext` `NSApplicationIdentifier` =
  `com.apple.finder`, the shape Automator saves for "Workflow receives files or folders in
  Finder".
- `Set Desktop Picture`: `NSSendFileTypes` `public.image`, no required context.
- `Add to Music as a Spoken Track` and `Show Map`: `NSSendTypes` `public.utf8-plain-text`, which
  take text, not files.

Each `NSMenuItem` has only `default`; the system workflows translate it in
`Resources/<lang>.lproj/ServicesMenu.strings`, keyed by that default. None has `NSIconName`.

### Probe: running a workflow outside Finder

On a workflow kept as a test fixture (`makeWorkflow` in TestSupport): `Info.plist` for
`public.audio` with Finder's required context, and a `document.wflow` written by hand, since
making one needs Automator's editor, which shows a window. It holds one Run Shell Script action
(`com.apple.RunShellScript`, input as arguments) that appends each file's path to `<file>.ran`,
and exits 3 with "failed on <path>" on stderr for a file named with "fail". The keys are the
fewest the runner needs, copied from the system workflows' layout. Each route ran with the
screen locked:

| Route | Files as files | Errors back | Main thread | Stoppable | Result |
|---|---|---|---|---|---|
| `/usr/bin/automator -i <paths, a line each> <workflow>` | yes: a line is coerced to a path for an action that takes paths | stderr: "The action “Run Shell Script” encountered an error: “failed on …”", exit 255 | a child process | SIGTERM ends it | ran, 0.4 s |
| `automator -i -` with the paths on stdin | as above | as above | as above | as above | ran; needs a stdin, which `ChildProcess` doesn't take |
| `automator -i a -i b` | only one `-i` is used | — | — | — | one file ran |
| `AMWorkflow.run(at:withInput:)` on a thread of its own, URLs as input | yes | `NSError` code -212 with the same text | in-process, blocks its thread | no cancel | ran, 0.4 s |
| `NSPerformService("Probe Action", pasteboard)` | — | — | — | — | returned `NO`: the fixture isn't registered with `pbs`, being outside the Services folders |

Files arrive as files through `automator`: a two-action fixture whose first action is Get
Folder Contents, which takes only `public.directory`, listed the contents of folders given as
lines. A name with a line break would split into two lines.

`NSPerformService` was not tried on a registered workflow: putting the fixture in
`~/Library/Services` would install a service in Dylan's account, which the probe's permission
refused, and the registered Finder-only system ones would show their window if they ran. 0070
expects `NSRequiredContext` to refuse them, and nothing here contradicts it.

Nothing prompted for automation or privacy consent: Run Shell Script and Get Folder Contents
send no Apple events. `Encode Selected Audio Files` on an AIFF didn't end: its action shows
its options when run (`ShowWhenRun`), a window the locked screen kept anyone from answering.
SIGTERM to `automator` ended it, and `com.apple.automator.runner`, the XPC service that runs the
actions, exited on its own shortly after.

## Decision

- **The list.** `QuickActions` (Browser) reads each `*.workflow` in `~/Library/Services`,
  `/Library/Services` and `/System/Library/Services`, in that order, on a
  `BlockingCallThread` ([0038](0038-slow-volumes.md)). Each `NSServices` entry whose
  `NSMessage` is `runWorkflowAsService` and that has `NSSendFileTypes` is a `QuickAction`: its
  title is `NSMenuItem`'s `default`, looked up in the bundle's `ServicesMenu.strings`; its types
  are the `NSSendFileTypes` UTIs. An entry that takes text is left out, and so is any bundle
  that isn't a `.workflow`. `NSRequiredContext` is not read: it limits where AppKit offers the
  service, and Searcher doesn't run it as a service. A folder that isn't there has none; one
  that can't be listed, and a workflow whose Info.plist can't be read, are logged under
  `quick-actions` and left out. The actions are sorted by title, then path. `document.wflow`
  is never read.
- **Which are listed.** An action is listed when each selected item's type conforms to one of
  its types, the types coming from the rows' kinds as Open With finds them
  (`OpenWith.types(in:)`), so no file is read. `public.item` takes everything. The conformance
  checks run on the same thread as the read.
- **Read at each menu.** The row menu is built at each right-click, and building it starts the
  read; nothing is cached. The submenu shows Loading… (off) until the read lands, then the
  actions, or No Quick Actions Apply (off) when none takes the selection, replacing what it
  showed while the menu is open, as Open With's list lands ([0073](0073-open-with.md)). The
  menu never waits on the read. A workflow saved a moment before the right-click is listed.
- **Where.** The row menu has Quick Actions after the tag dots, heading the group Reveal in
  Finder and Commands are in, where Finder's row menu has it after its Tags. Finder's own
  order wasn't checked on this macOS: the screen was locked. The submenu always shows, as
  Finder's does on the macOS versions it was seen on (it wasn't seen here), where it ends with
  Customize…, which opens the Extensions settings for action extensions and Shortcuts.
  Searcher lists neither, so it has no Customize….
- **When it is off.** The Quick Actions item and each action are off with nothing selected, at
  a server, while a selected row has no location (an unmounted share), in a window with no
  `CommandRuns`, and when a selected name holds a line break, since `automator` takes the files
  as lines (`QuickActions.files(in:)`). A window with no `QuickActions`, as the UI bench opens,
  has no submenu.
- **The run** is a command run ([0141](0141-config-commands.md)): `CommandRuns.start` with
  `/usr/bin/automator -i "<path>\n<path>…" <workflow>`, titled by the action, in the pane's
  folder, listed by the window that started it. So it is a `ChildProcess` on
  `BlockingCallThread`s ([0115](0115-server-shares.md), "The subprocess, exactly"), shows in
  the operations panel with a moving bar and Stop, and a failure stays there with `automator`'s
  stderr, which names the action and the workflow's error. Stop sends SIGTERM, then SIGKILL.
  As for any command run, the first run reads the login shell's `PATH`, which the child gets.
- **No undo.** A Quick Action is the user's program: it does what it does, which the app can't
  see or reverse, as for a config command. The pane learns of the files it changes from
  `FolderMonitor`, as for any change.
- **Not built.** Action extensions (Markup, Rotate, Trim, Create PDF) and Shortcuts marked "Use
  as Quick Action" still have no public list (0070's amendment); `pbs`'s `FinderActive` and
  `FinderOrdering` preferences name them but are private. A Shortcut that is also marked for
  the Services menu shows among the services AppKit appends to the row menu, if it takes files,
  not in Quick Actions: it is registered by Shortcuts, not as a `.workflow` in a Services
  folder. A Shortcut marked only as a Quick Action shows nowhere. A service turned off in
  System Settings (Keyboard ▸ Keyboard Shortcuts ▸ Services, stored in `pbs`'s
  `NSServicesStatus`) is still listed: that preference is private too.

## Alternatives considered

- **`AMWorkflow.run(at:withInput:)`** — rejected: it runs in the app's process, on a thread it
  blocks, with no way to stop it, and needs Automator.framework, which Browser can't import
  (AppKit-level) and Interface would link for one call. A workflow that shows a window would
  hang that thread for good.
- **`NSPerformService`** — rejected: the Finder-only `NSRequiredContext` Automator writes
  limits the service to Finder, it runs only registered services, and it reports only a
  `BOOL`, not the workflow's error.
- **`automator -i -` with the files on stdin** — rejected: it needs a stdin on `ChildProcess`,
  which takes `/dev/null`; one `-i` argument with a line per file does the same.
- **Cache the list and refresh it in the background, as Open With does** — rejected: a dozen
  small plists read in milliseconds, before the pointer reaches the submenu; a cache would show
  a workflow deleted since.
- **Hide the submenu when no action applies** — rejected: Finder always shows it, and the read
  hasn't landed when the row menu is built, so hiding would make the menu change under the
  pointer.

## Consequences

A selection whose paths together pass the argument limit (about 1 MB) fails to launch, and the
failure shows in the panel. A workflow that shows a window (an action with Show When Run, Ask
for Confirmation) runs in `com.apple.automator.runner` and waits for an answer; its run stays
in the panel until it is answered or stopped. A workflow whose actions send Apple events asks
for automation consent on its first run, for whichever process macOS holds responsible; that
wasn't seen in the probe. Titles in `ServicesMenu.strings` go through `Bundle`, which keeps a
bundle per path for the process, so a changed translation in a workflow at the same path shows
after a relaunch; Automator's own Quick Actions have no strings file. Types come from names, as
the Kind column's do, so a file whose extension doesn't say what it is may be listed for the
wrong actions. Dylan checks his own action by hand.
