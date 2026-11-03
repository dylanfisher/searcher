# 0142. Dialog palette: ⌘K in other apps' Open and Save dialogs, through Accessibility

- **Date:** 2026-11-02
- **Status:** proposed

## Context

Dylan, 2026-11-02: "is it possible to change the default finder view in windows like when
opening or selecting a file from within an app (e.g. press cmd+O to open a item, and show searcher
window instead)", then "i mostly just want cmd+k style features in the dialogs, is that
possible?". The rows he wants: visited folders, Searcher's open folders and the sidebar favorites,
not Searcher's selection. Choosing one moves the dialog there, and he presses Open or Save.

No API replaces the system Open and Save panel. In a sandboxed app the panel is drawn out of
process, by `com.apple.appkit.xpc.openAndSavePanelService`. `NSFileViewer`
([0137](0137-default-file-viewer.md)) covers reveals only. Steering the real panel through
Accessibility is what Default Folder X does.

A probe on macOS 26, 2026-11-02, drove TextEdit (sandboxed) and Script Editor (not sandboxed)
from a process with Accessibility and Input Monitoring:

- **The dialog is the app's focused window, with AXIdentifier `open-panel`** and AXSubrole
  AXStandardWindow, in both apps. In TextEdit its contents belong to the panel service's pid, and
  Accessibility still reads them through TextEdit's app element.
- **The dialog has no path for its folder.** `AXDocument` is nil, and the `where popup`
  (AXPopUpButton) value is a display name ("Downloads", "⁨TextEdit⁩ — iCloud", with Unicode
  directional isolates around the app's name). Go to Item over the dialog's folder is therefore
  out.
- **⌘⇧G** opens an AXSheet `GoToWindow` holding an AXTextField `PathTextField`, which takes the
  focus. A posted ⌘⇧G works only with ⌘ and ⇧ posted as key downs of their own (key codes 55 and
  56) around G (5); flags on the G alone do nothing. The field opens holding the last path,
  selected.
- **Setting `AXValue` on `PathTextField`** to an absolute path, then Return (36), moves the
  dialog, and `where popup` then names the folder. From ⌘K to a moved dialog took 750–1,340 ms,
  almost all of it the probe waiting up to 1 s for the user's ⌘ to come up.
- **A `.defaultTap` CGEventTap** on key down at `.cgSessionEventTap` swallowed ⌘K only while the
  front app's focused window was a panel, and passed it in Searcher and Chrome. The check (the
  app's focused window and its identifier) took 0–24 ms inside the callback.
- **Not checked by the probe:** a Save dialog (identifier presumably `save-panel`); a dialog shown
  as a sheet on a document window (TextEdit's Save: the focused window is the document, the panel
  an AXSheet child of it); whether the active tap needs Input Monitoring besides Accessibility;
  and a non-activating panel taking the keys over another app's dialog. The hand checks of DP.2
  and DP.3 answer these and amend this record.

Dylan's hand check of DP.2, 2026-11-02, with TextEdit's Open dialog and Chrome, the chord wired
straight to `go`:

- **Accessibility alone is enough.** With Searcher off under Input Monitoring the active tap
  started, and `CGPreflightListenEventAccess()` read true.
- ⌘K moved TextEdit's Open dialog to Downloads in 206–1,119 ms, and ⇧⌘P selected a file in it.
  ⌘K in Chrome and in Searcher went on to the app.
- With `go` run at the moment of the chord, the 1 s wait for the modifiers to come up timed out
  about half the time. The palette runs `go` after its panel closes on Return, when the
  modifiers are up, so the wait stays as it is.
- Twice `go` failed at pressing Return with "the dialog's app is no longer in front", once with
  an Accessibility error -25204 (`cannotComplete`) logged on the hotkey's thread just after. The
  cause isn't known; a read of the front app that ran out of time would give it. Nothing was
  changed for it.
- Not checked yet: TextEdit's Save sheet, Script Editor, and a non-Latin input source.

Dylan's hand check of the palette, 2026-11-02, in TextEdit's Open dialog with the real ⌘K
palette, and a probe that drove the same dialog from Terminal on macOS 26 the same day (DP.5):

- **A beep each time, though the dialog moved.** The log had "stopped pressing Return: the
  dialog's app is no longer in front" six times, once "stopped waiting for the dialog to be in
  front: Accessibility error -25204", and on the hotkey's thread "A chord went on to the front
  app: Accessibility error -25204". The driver read the front app before every stroke, Return's
  key up included. Once Return's key down lands, the app is busy going to the folder, and the
  system-wide `AXFocusedApplication` read, which the focused app answers, times out
  (`cannotComplete`) or names no app. That read before the key up stopped a press whose key had
  already done its work.
- **Sometimes Return had to be pressed again.** Setting `AXValue` on `PathTextField` doesn't move
  the dialog by itself: the sheet stayed up for the 1.5 s watched, with TextEdit in front
  throughout by both `AXFocusedApplication` and `NSWorkspace`. Return moves it (Downloads landed
  about 2 s after Return in a slow moment). The sheet holds an AXStaticText (the path), a
  `CloseButton`, `PathTextField` (actions AXShowMenu and AXConfirm) and an AXScrollArea with an
  AXTable of suggestions: a first row "Go to:", and a second holding an AXList identified by a
  path, its components AXStaticText with AXOpen. A set `AXValue` doesn't refresh that list: with
  the field set to ~/Documents the list still showed ~/Downloads. Return acts on the list's
  selection, so it could go to the stale suggestion, or nowhere.
- **`AXConfirm` on the field** returns success and does nothing.
- **The sheet flashes**, showing its suggestion list with a subfolder selected. Dylan would rather
  see no in-between state. No other way into the panel moves it to a path: the dialog exposes no
  path to set, and Go to Folder is the panel's only path entry. So the sheet stays for most
  paths, on screen as briefly as the steps allow: Searcher's steps take about 10 ms of the 0.5 to
  1 s the sheet shows, the rest being the sheet's own opening and closing.
- **The sidebar moves the panel without a sheet.** Its outline, AXDescription `sidebar`, has a row
  per favorite and location, each named by an AXStaticText; section headings carry the identifier
  `xSidebarHeader`. Setting a row's `AXSelected` moves the panel to it, in about 70 ms. Rows have
  no URL or path attribute, only the name the sidebar shows.
- TextEdit sometimes answers Accessibility slowly, single reads taking seconds.

## Decision

- **An opt-in setting.** One config key, `"dialog-palette": false`, declared in
  `Settings.preferences` ([0123](0123-config-is-the-settings.md)) with its comment
  ([0126](0126-config-comments.md)) and read as `Settings.dialogPalette`. The plan named it
  `dialogPalette`; every other key in the file is lower case with hyphens, so this one is too.
  In the General pane, under "Use Searcher instead of Finder to show files": a checkbox "Use ⌘K
  in Open and Save dialogs", with the note "Jump other apps' Open and Save dialogs to your
  folders. Searcher must be running." The chord shown is Open Quickly's primary
  ([0106](0106-primary-and-alternate-shortcuts.md)), so it follows the user's shortcuts; with
  both of its chords removed the checkbox names Open Quickly instead. The General pane grows to
  540 points tall, room for every note and problem it can show at once. Built in DP.4.
- **Accessibility.** Checking the box calls `AXIsProcessTrustedWithOptions` with the prompt.
  While the setting is on and the app isn't trusted, the pane shows "Searcher needs Accessibility
  access to use ⌘K in dialogs." with an Open Privacy Settings button
  (`x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`). Trust sends no
  notification, so it is read again when the app becomes active and when Settings shows, as
  0137's key is, and the hotkey starts as soon as it reads true. Outside an app bundle the
  checkbox is off and disabled, with the note "Searcher can use your shortcuts in other apps'
  dialogs only when it runs from its app bundle.", as 0137's is; the test is the one
  `MainAppLoginItem.isAvailable` makes, and a config file that turns the setting on there starts
  nothing. The grant follows the code signature, so an ad hoc build loses it at each rebuild.
  `AccessibilityTrust` is what the setting asks (available, trusted, prompt, open System
  Settings); `SystemAccessibilityTrust` asks macOS, and tests pass a stub, so no test shows the
  prompt.
- **Running it.** `DialogPaletteSetting`, one per app, made by the app delegate once the config
  file is read, starts `WorkspaceWindows.dialogPalette` while the setting is on and the app is
  trusted, and stops it when either goes; a launch with the setting off makes no palette. It
  watches `Settings` for the setting and Open Quickly's chords, and starts the hotkey again when Open
  Quickly's chords change. The chords are those `MainMenuBuilder.menuChords` gives Open Quickly
  in `PaneViewController.registry(for:)`, the registry the menus use: a chord with no ⌘, ⌃ or ⌥
  that the user gave it, which a menu can't show, would take a plain key from every dialog. With
  both of Open Quickly's chords removed there are none, and the hotkey stays stopped, as with
  the setting off: a tap would watch every key and match none. It also starts the running hotkey again when the keyboard input source changes, which
  `kTISNotifySelectedKeyboardInputSourceChanged` tells through `DistributedNotificationCenter`
  with `.deliverImmediately`: AppKit holds distributed notifications while the app is inactive,
  and the user changes the input source in other apps, the ones whose dialogs the hotkey is for.
  A `start` that throws shows `DialogHotkeyFailed.description` in red under the checkbox, is
  announced to VoiceOver and logged as an error under `keys`, and stays until OK or a start that
  works, as 0137's failures do, or until the setting goes off. A failed start is tried again
  when the app becomes active, and when the setting or Open Quickly's chords change, not at a
  change of any other setting; the same failure is not announced twice.
- **The hotkey.** `DialogHotkey` starts with a list of chords and a handler that gets an app's
  pid, and stops. The chords are Open Quickly's, primary and alternate as the user's shortcuts
  give them (⌘K and ⇧⌘P by default), read from the registry when the setting turns on and when
  shortcuts change, and handed in; the callback never reads the registry. The real one,
  `EventTapDialogHotkey`, is an active (`.defaultTap`) key-down tap at `.cgSessionEventTap`:
  - **Matching.** Each chord becomes a key code and modifier flags once, at start, in
    `KeyChord.keyCodeChord` (`KeyChord+KeyCode.swift`). A named key has a fixed key code; a
    character takes the key that types it on the layout macOS matches Command shortcuts on, as
    the app's own menus do, so ⌘K is the same key in a dialog as in Searcher, on any layout. That
    layout is the current keyboard layout when it is ASCII-capable, and otherwise, as under
    Russian, where no key types "k", the current ASCII-capable layout
    (`TISCopyCurrentASCIICapableKeyboardLayoutInputSource`) alone (`KeyChord.commandLayout`). The
    layout is read with `UCKeyTranslate`, from Carbon's HIToolbox, a system framework. A key
    event matches when its key code is a chord's and its Control,
    Option, Command and Shift are exactly the chord's; Caps Lock, Fn and the numeric pad flag
    don't count. A chord that no key on the layout types is left out.
  - **Deciding.** A matching key down that isn't an autorepeat, in a front app other than
    Searcher, whose focused window is a dialog (`DialogDriver.isDialogFocused`), is swallowed and
    its app's pid goes to the handler on the main actor. Every other key goes on untouched. Only a
    matching key asks Accessibility anything. The front app is the system-wide element's
    `AXFocusedApplication`, read when the key comes, not `NSWorkspace.frontmostApplication`: that
    one is refreshed on the main run loop, so the tap's thread could read the app from before a
    fast ⌘Tab. Searcher's own windows are never asked about, so its own ⌘K stays its own.
  - **One deadline per chord.** Every read for one chord, the front app and then its focused
    window and sheets, ends 0.1 s after the key came (`DialogHotkeyDecision.checkTime`): each
    read's messaging timeout is what is left of the 0.1 s, and a read with nothing left fails
    without asking the app. A chord whose answer isn't in by then goes on to the app.
  - **Failures.** An Accessibility error or timeout passes the key and logs at debug level under
    `keys`. Refused access (`.apiDisabled`, trust revoked) logs an error when it starts and a
    notice when it ends, not at every chord; DP.4 shows trust in Settings.
  - **Thread.** The tap's run loop runs on a `Thread` of its own at user-interactive QoS, never
    the main run loop: the callback calls Accessibility, which waits up to 0.1 s on the other app,
    and a main thread busy with a listing would hold every key the user types. It is a plain
    `Thread` rather than `BlockingCallThread.start`: `BlockingCallThread` is for one call that can
    block on the file system and ends with it ([0038](0038-slow-volumes.md)), while this thread
    lives as long as the setting is on and runs a run loop. The tap is made on the main actor, so
    a tap macOS refuses throws `DialogHotkeyFailed` from `start`; `stop` disables and invalidates
    it and stops the run loop. `stop` marks the tap stopped under a lock before it invalidates
    the port, and the thread makes the port's run loop source under the same lock, only if the
    tap isn't stopped: a source made from an invalidated port is NULL, and adding it crashes,
    which a setting turned on and off at once would do. Nothing under the lock waits:
    `CFMachPortInvalidate`, `CGEvent.tapEnable` and `CFRunLoopStop` run after it is released, so
    the lock can't deadlock with the thread. A port that gives no source anyway is logged as an
    error and the thread ends. The thread runs its run loop in 0.5 s slices and looks at whether
    the tap was stopped before each, so a `stop` that lands before the loop first runs, when
    `CFRunLoopStop` has nothing to stop, still ends the thread; a slice that finds no source left
    ends it too.
  - **Staying on.** `tapDisabledByTimeout` and `tapDisabledByUserInput` turn the tap back on,
    unless it was stopped.
- **Going there.** `DialogDriver.go(to:isFolder:home:pid:)` runs the steps of `DialogGoTo` on a
  `BlockingCallThread` (`BlockingCallThread.run`), never on the main actor, after reading ⌘⇧G's
  key code from the current layout on the main actor. The real driver is
  `AccessibilityDialogDriver`, which sets `AXUIElementSetMessagingTimeout` to 0.1 s on every
  element before it reads it. "Frontmost" is the same `AXFocusedApplication` read as the
  hotkey's. The steps:
  1. Wait up to 1 s for ⌘, ⇧, ⌥ and ⌃ to be up, then, within the same second, for the app to be
     frontmost and its focused window a dialog: AXIdentifier `open-panel` or `save-panel` on the
     focused window, or on an AXSheet child of it.
  1a. **Through the sidebar, when it lists the folder.** For a folder that is `home`, or directly
     in `home`, `/` or `/Volumes` (`DialogGoTo.sidebarName`), find the dialog's sidebar (the
     AXOutline described `sidebar`, not looking into the file list's outline, list, browser or
     table) and its rows' names, headings left out. When exactly one row has the folder's name,
     set its `AXSelected` and go to step 5; no key is posted and no sheet shows. Otherwise, and
     for a file, which only Go to Folder selects, go on to step 2.
  2. Unless the focused element is the `PathTextField`, post ⌘↓ ⇧↓ G↓ G↑ ⇧↑ ⌘↑ and wait up to 2 s
     for `PathTextField` to have the focus.
  3. **Fill the field so the suggestion list follows it.** Set its `AXValue` to all of the
     absolute path but its last character, and its `AXSelectedTextRange` to an insertion point
     at the end (the field opens with its last path selected, which a typed character would
     replace). Then post the last character as a typed key: a key event with key code 0 whose
     text is the character (`CGEvent.keyboardSetUnicodeString`), so it types the same on every
     layout. A typed character is what makes the sheet list suggestions for the path, as the
     user's own typing does, so Return goes to the path rather than to a stale suggestion. Wait
     up to 0.5 s for the field to read the whole path. A field still reading all but the last
     character is not yet. Any other text, an inline completion appended or a slash added among
     them, stops the step with `pathFieldDiffers` before Return: setting the path again can't
     help, since a set value doesn't refresh the list, and Return would go where the list points.
     The path is typed as `Location` gives it, with no trailing slash except for `/`, which is
     set as nothing and typed as its one character; only that exact text counts, so a field that
     adds a slash fails loudly rather than going to a suggestion inside the folder.
  4. Post Return.
  5. Wait up to 3 s for the AXPopUpButton identified `where popup`, its directional isolates
     left out, to show the folder's name (`Location.name`; for a file, its parent folder's). The
     search for it reads at most 400 elements and skips scroll areas, which hold the file list
     and the sidebar.

  **The front check.** Before each press, ⌘⇧G, the typed character and Return, the driver reads
  the front app once, and never between a key's down and its up: once a key is down the app may
  be busy acting on it, and the read is answered through that app. A read that times out
  (`cannotComplete`) or names no app is not an answer: it is made again, at the 5 ms poll, for
  up to 1 s, and a press whose read has no answer by then fails with the last read's error, or
  timed out, before any key goes down. Only a read that names another app (`notFrontmost`), or
  fails with another error, stops the press at once. That keeps keys out of another app while
  a busy dialog can't stop its own press. A key event that can't be made stops the press and
  posts the key ups for the keys it put down, so no modifier stays held. The hotkey's check
  keeps its own 0.1 s deadline: it decides whether a chord goes on to the app, not whether to
  post one.

  **The sheet on screen.** No step waits on the clock between the sheet coming up and Return:
  each waits only for a condition, reading at once and pausing 5 ms between reads. In the normal
  case the sheet shows for the 5 ms poll that sees `PathTextField` take the focus, about ten
  Accessibility round trips (the field's focus and identifier, two sets, two front reads, one or
  two reads of the field's text) and one or two more 5 ms polls while the typed character
  lands, then the app's own handling of Return; tens of milliseconds when the app answers
  promptly. By the bounds, a slow app can hold it before Return for up to about 1 s for each of
  the two front reads, 0.5 s for the typed character and 0.1 s for each other read, after which
  the step fails and the sheet stays up with the path typed.

  A read that fails while a step waits counts as not yet, since the dialog changes under it; a
  step that runs out of time fails with the last read's error, if it had one. Any failure throws
  `DialogGoFailed`, naming the step and the reason; nothing is tried again. The caller beeps and
  logs it. The user presses Open or Save.
- **The dialog palette.** The ⌘K panel ([0087](0087-palette-window.md)) with a dialog's sources,
  in Searcher's palette place: `FolderSource` (visited, then open panes' folders), `PathSource` (a
  typed path) and a new `FavoriteSource` (sidebar favorites by `Favorite.path`, no bookmark
  resolved, in sidebar order, frecency 0). Duplicates collapse to the first source's item
  (`Palette.unique`). No commands, no saved workspaces. Label "Go to in Dialog", placeholder "Go
  to a folder in the dialog". The panel is non-activating (`.nonactivatingPanel`): it takes the
  keys while the dialog's app stays active, as Spotlight does, so closing it leaves the keys in
  the dialog. It closes on Esc, a chosen row, the chord again, or losing the keys, as 0087's
  does, and doesn't count a visit. Built in DP.3:
  - **`DialogPalette`**, one per app, is `WorkspaceWindows.dialogPalette`, made on first use
    beside the favorites and the folder visits it lists, with the real hotkey and driver. It
    watches for chords between `start(chords:)`, which throws `DialogHotkeyFailed` when macOS
    makes no tap, and `stop()`, which also closes the panel. DP.4 calls them from the setting
    with Open Quickly's chords.
  - **The chord toggles.** While the panel shows, the dialog's app is still the active app and
    its dialog its focused window, so the hotkey's tap sees the chord before the panel does and
    hands it over again: a chord closes a panel that shows and opens one that doesn't. The
    panel also closes on the started chords as key equivalents, for a chord the tap passed on.
  - **The panel.** The same `PaletteWindowController` and `PaletteViewController` as ⌘K's,
    made `nonactivating`: style `.nonactivatingPanel`, `hidesOnDeactivate` off, since Searcher
    isn't the active app while it shows, and the modal panel level, the level of a modal Open
    panel, which it shows over. It is ordered in with `orderFrontRegardless` and made key, not
    `makeKeyAndOrderFront`. It has no opener window: closing it gives no window of Searcher's
    the keys, so they stay with the active app, the dialog's.
  - **The dialog's screen.** The panel shows at `Settings.palettePlace`, as 0087 places it, on
    the screen of the dialog's app's front window: the first on-screen window of its pid below
    the menu bar's level in `CGWindowListCopyWindowInfo`, front to back, which is the dialog or
    the document window a Save sheet hangs from (`DialogScreen`). The window server answers
    without asking the app, so the main actor doesn't wait on it, and a window's bounds need no
    Screen Recording access (only its title does). With no such window, the screen with the
    pointer. Rejected: `NSScreen.main`, which follows Searcher's own key window or the menu
    bar's screen, not another app's dialog; and the dialog's Accessibility frame, read on the
    tap's thread within the chord's deadline and handed over with the pid, which would add a
    read to the 0.1 s every matching chord may cost and change `DialogHotkey`'s handler.
  - **Command keys stay in the panel.** A key the key window doesn't take goes on to the main
    menu, and Searcher's app items, Quit, Hide, Settings and New Window among them, run even
    though Searcher isn't the active app: ⌘Q over a dialog would quit Searcher, and ⌘N would
    activate it and take the user out of the dialog. So the nonactivating panel takes every
    Command key itself. Its closing chords close it and its switching chords switch palettes.
    The Edit menu's keys (`actionsRunningCommands`: undo, redo, cut, copy, paste, select all)
    are sent up from the keys as their items would send them. Any other goes to the field's
    editor, as AppKit would hand it on once the menu declined it, so ⌘← and the other bound
    moves and deletions work and the rest do nothing, without a beep, as 0087 has it for ⌘K's
    panel. ⌘K's own panel still offers its keys to the menu.
  - **Folder or file.** A row of `FolderSource` or `PathSource` is a folder: one lists folders
    the panes visited or show, the other only the folders in a typed path. A favorite can be a
    file. Choosing one finds it with `Favorite.resolve`, the sidebar's own read, on a
    `BlockingCallThread` ([0038](0038-slow-volumes.md)), so the main thread makes no
    file-system call: a folder moves the dialog into it, and a file or a package, which the
    sidebar opens as a file ([0093](0093-packages-are-files.md)), moves it to the file's folder
    with the file selected. The read follows the favorite's bookmark, so a favorite moved since
    the sidebar last looked goes to where it is now. A favorite not found beeps and logs, as a
    failed move does. A typed path to a file has no row, since `PathSource` lists folders.
  - **Failures.** `DialogGoFailed.description` is logged as an error under `keys`, with the
    beep. It names the step and the reason, and no path.
- **Sources take what choosing does.** `FolderSource` and `PathSource` take an
  `open: @MainActor (Location) -> Void` in place of `focusedPane`; the browser window passes
  `{ focusedPane().navigateSelectingFirstRow(to: $0) }`, so ⌘K in Searcher doesn't change.
  `FavoriteSource` takes the same. Built in DP.1.
- **Behind protocols.** Tests pass stubs for `DialogDriver` and `DialogHotkey`, so no test sends
  keys to another app, watches the user's keys or needs Accessibility. `DialogGoTo` reads and
  acts through `DialogUI`, so its steps run in tests against a scripted dialog with a clock that
  moves only when a step waits. The real Accessibility and event tap paths are checked by hand, as
  0137's global key is.
- **Tier.** All of it in Interface except `FavoriteSource` (Browser). Accessibility and event
  taps are ApplicationServices and CoreGraphics, UI automation, not Base material, and
  `scripts/arch` has no rule against them: they make no file-system call.
- **Budget.** Opening the dialog palette and typing in it fall under B11 (keystroke to list,
  50 ms) like ⌘K. The hotkey's check costs the other app's key latency only for a matching chord,
  and at most 0.1 s in all, by the one deadline. No new budget.

## Alternatives considered

- **Replace the system dialog with a Searcher window** — not possible: no API swaps the panel,
  and in a sandboxed app it is drawn by another process.
- **Go to Item over the dialog's folder** — rejected: the dialog exposes no path for its folder,
  only a display name.
- **Set the path flags on the posted G alone** — rejected by the probe: the panel ignores it.
- **Set the whole path and press Return** — rejected by DP.5's probe: a set value leaves the
  suggestion list on its last path, and Return follows the list.
- **`AXConfirm` on `PathTextField`** — rejected: it returns success and does nothing.
- **Type the whole path as key events** — rejected: the sheet would list suggestions at each
  character, longer on screen, for what one typed character already gives.
- **Skip the Go to Folder sheet for every folder** — not possible: the panel exposes no path for
  its folder, and its sidebar only the folders listed there, by name.
- **Choose any sidebar row whose name matches** — rejected: rows have names, not paths, so
  `~/projects/app/Documents` would go to the sidebar's Documents. Only the home folder and the
  folders directly in it, in `/` or in `/Volumes` are chosen there, as the sidebar lists them,
  and only when one row alone has the name.
- **Open each folder down the path from a sidebar row** — not tried: each folder on the way
  would show in the panel, another in-between state.
- **Read the front app before every stroke** — rejected after Dylan's hand check: the read before
  Return's key up timed out while the app went to the folder, and the press beeped though it
  worked.
- **Run the tap on the main run loop** — rejected: the callback waits on another app, and the
  main thread may be busy, so every key typed anywhere would wait for it.
- **Match key events by a fixed US key code table** — rejected: on another layout ⌘K would be a
  different key in a dialog than in Searcher.
- **Turn the event into an `NSEvent` in the callback and match it with
  `KeyChord.candidates(for:)`** — rejected: reading a key's characters asks the keyboard layout,
  which AppKit reads on the main thread, and the callback runs on the tap's thread.
- **A 0.1 s messaging timeout on each read of the check** — rejected: the check makes three reads
  and one per child of the focused window, so a slow app could hold a chord for several tenths of
  a second.
- **`NSWorkspace.frontmostApplication` for the front app** — rejected: see Deciding.
- **Retry a step that fails** — rejected: the dialog may be in any state after a failed step, and
  more keys could land somewhere the user didn't mean. Fail loudly instead.
- **Press Open or Save for the user** — rejected: Dylan confirms himself, and Save may ask to
  replace a file.
- **Searcher's selection as a row** — Dylan said no.

## Consequences

- The feature needs Accessibility access, and stops at each ad hoc rebuild until it is granted
  again.
- `AXIsProcessTrusted` asks `tccd` on the main thread each time the app becomes active and each
  time Settings shows; it reads no file, as 0137's reads of the global key don't.
- A sidebar row named as a folder in home, `/` or `/Volumes` but pointing elsewhere, as a favorite
  for another volume's `Documents` with `~/Documents` not in the sidebar, takes the panel there;
  the Where pop-up shows the same name, so it confirms. A non-English system's sidebar is
  described in its language and isn't found, and every go uses the sheet.
- A dialog that moves to a folder whose Where pop-up name differs from the folder's last path
  component still moves, but fails to confirm and beeps: `/`, which the pop-up names by its
  volume, and folders with localized display names on a non-English system.
- The panel's identifiers, `PathTextField` and `where popup` are AppKit internals. A macOS update
  can rename them; going there then fails at the step that looks for one, and the hotkey passes
  ⌘K through.
- A hung app costs a matching chord up to 0.1 s before the key goes on to it.
- The key codes are read when the hotkey starts, so `DialogPaletteSetting` starts it again on
  each change of input source.
- `EventTapDialogHotkey` keeps running until `stop`; its owner stops it before letting it go.
