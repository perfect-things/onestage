# What OneStage can borrow from KiwiDesk

A review of [KiwiCanopy/KiwiDesk](https://github.com/KiwiCanopy/KiwiDesk) (commit `ac347c3`, 2026-12-20), done for the
TODO item "optimization & improvements".

## Licence first: borrow ideas, not code

KiwiDesk 1.3.0 and later are under the **Business Source License 1.1**, not an open-source licence. Each version
becomes MIT four years after it is published. BSL code can't be copied into OneStage, which is GPL-3.0-or-later.
What follows are ideas and measured facts about macOS, to be reimplemented in our own code. Versions before 1.3.0
are MIT, but there is no reason to dig them up.

## How the two compare

KiwiDesk is a tiling window manager about 25 times OneStage's size: around 140,000 lines of Swift against our 5,300,
plus a Lua config, a CLI, an MCP server, Sparkle updates, menu-bar "bars" and profiles. Most of it solves problems
OneStage doesn't have: tiling layouts, many displays, macOS Desktops, configuration. The parts that overlap are
reading windows through Accessibility (AX), following focus, restoring windows on quit, and outside control.

## Worth doing

Ordered by value for effort. Items 1–5 are done; item 6 was left (see there).

### 1. Open at login (small)
OneStage has no login item; Wicher already has one (`SMAppService.mainApp`, its status cached because each read is an
XPC round trip). KiwiDesk keeps the plain login item in Settings and leaves crash restarts (a LaunchAgent with
`KeepAlive`) to advanced users, because a deterministic crash would otherwise relaunch forever. Copy Wicher's toggle
into General.

### 2. Recover after a crash or force-quit (small)
On Quit, Pause and SIGTERM OneStage restores what it hid or minimized, but a crash or `kill -9` leaves those apps
hidden until the user finds them. KiwiDesk writes a crash snapshot and uses it at the next start. For us: keep the set
of apps and windows OneStage hid in UserDefaults, update it as we hide and restore, and at launch unhide or
un-minimize whatever is still listed before managing again. KiwiDesk's rule for this case is also worth keeping:
a launch only *reads* the frontmost window and never takes the focus from what the user is doing.

### 3. Refuse a second copy (small)
`open -n OneStage.app` (which the `--dump-windows` diagnostics use) or a Homebrew copy next to a build can start two
managers that fight over the same windows. KiwiDesk has a `SingleInstanceGuard`. For us: at launch, if another
process with our bundle ID is running, activate it and quit, except in `--dump-windows` mode.

### 4. Warn about other window managers (small)
KiwiDesk warns when another known window manager is running, with an "I know what I'm doing" choice that's
remembered. Stage Manager is already a gate for us; add Rectangle, Magnet, Amethyst, yabai, AeroSpace and KiwiDesk
itself as a dismissible warning (any of them moving windows would fight "Keep maximised").

### 5. Sleep, wake and screen changes (medium)
KiwiDesk re-reads apps after the window server wakes, because AX notifications are lost while the Mac sleeps and
some apps come back with stale windows. OneStage listens to screen-parameter changes but not to
`NSWorkspace.didWakeNotification` or `screensDidWakeNotification`. After wake: rescan (per app, debounced, as now),
re-place the active window, and refresh the thumbnails.

### 6. Chromium windows that AX doesn't list (small; check first)
KiwiDesk sets `AXManualAccessibility` on Chromium-family browsers (Chrome, Brave, Edge, Arc) because until it is set
their `AXWindows` list can stay empty, so their windows are never found. It sets it once per process, and uses
`AXEnhancedUserInterface` instead for Electron and WebKit apps. Worth checking with a freshly launched Chrome and nothing else
running that uses AX: if OneStage misses its windows, set it at app attach. That is a documented attribute, not a
hack. **Left for now:** no Chromium browser but Cra is installed, testing it means quitting Cra, and OneStage
already lists the windows of Chromium and Electron apps launched while it runs. Setting the attribute also makes
Chromium build its full accessibility tree, which costs the browser memory and speed, so only add it if a window
is ever missed.

### 7. Moving AX reads off the main thread (larger; profile first)
KiwiDesk measured what slow apps cost: System Settings took 100–750 ms to list its windows and a Finder close cost up
to 930 ms, all while blocking the main thread. They moved focus, activation, close and hide handling to reads off the
main thread, with rules for results that arrive late (a window closed during the read must not be re-adopted from
it). OneStage keeps AX on the main thread with short messaging timeouts (0.25–0.5 s). That fits our 70 ms switch
path, but a hung app can still freeze the sidebar for up to half a second. If profiling shows stalls, move *rescans*
(not the click path) off the main thread first. This belongs to the refactoring task.

### 8. Learning a window's minimum size (later, for groups)
Apps don't publish minimum widths, which is why `takesHalf` asks for half and reads back what it got. KiwiDesk keeps a
per-app ledger (`SizeBoundLearner`): a refused size becomes a believed bound, confirmed by a second ask before it is
trusted. For us, a simpler version would do: remember per bundle ID the narrowest width each app accepted and refused,
so a group can decide at once instead of after a failed resize.

## For the API & command palette task

KiwiDesk's outside control is a good template, and answers questions in our TODO:

- **One binary is both the app and the CLI.** `kiwidesk <command> [args]` sends to the running app; no argument runs
  the window manager. Homebrew links the executable onto the `PATH` (`binary` stanza in the cask); `.dmg` users link
  it once. Linking keeps the signature valid, a copy doesn't.
- **Transport: a UNIX domain socket** in `~/Library/Application Support/<app>/`, newline-delimited JSON
  (`{"command": "...", "args": [...]}` → `{"status": "success"}` or `{"status": "error", "error": "..."}`). Anything
  can drive it, `nc -U` included. A URL scheme is still worth adding for Shortcuts and links, but as a thin layer on the
  same commands.
- **Output:** JSON with sorted keys, indented on a terminal and one line when piped; exit code 0 or 1; data on stdout,
  errors on stderr. `list_commands` and `help <name>` come from the same command table as the dispatcher, so the help
  can't go stale, and unknown commands get a did-you-mean.
- **Event stream:** `subscribe` streams one JSON event per line (focus changes, windows opened and closed), which lets
  scripts react instead of polling `list`.
- **AI apps:** `kiwidesk mcp` is an MCP server over the same commands. Cheap to add once the commands exist.
- **Command palette:** KiwiDesk's "Jump to window" panel searches windows and lists the commands with their shortcuts
  in one panel. That suggests one command registry behind the socket, the palette and keyboard shortcuts, which is
  how our TODO already describes it.

## Not worth taking

- Lua configuration, profiles, bars, borders, tiling layouts and macOS Desktop management: other products' concerns.
- The private SkyLight paths KiwiDesk keeps as fast paths beside public ones: OneStage already uses the window
  server's capture, and keeps a public fallback (ScreenCaptureKit).
- Sparkle in-app updates: Homebrew handles updates, and Sparkle needs notarized builds and an appcast to be worth it.
- KiwiDesk's process: hundreds of seam and census tests, rule files per subsystem, measured performance tables per
  release. Its idea of a fixed benchmark (a set desk of windows, AX calls and main-thread time per switch, compared
  release to release) is worth keeping in mind for the refactoring.
