# CLAUDE.md

OneStage: a macOS window manager in the spirit of Stage Manager. One active window fills a
configurable content area; every other window is a tile in a glass sidebar. Spec: `specs.md`.
Spike results and the decisions they led to: `spikes/FINDINGS.md`. Read its TL;DR and
"Decisions" before changing how windows are hidden, captured or permissioned.

## Build & run

```sh
scripts/build.sh          # swift build -c release + assemble + vtool SDK stamp + sign OneStage.app
open OneStage.app        # or: just run
swift test                # unit tests (OneStageCoreTests, Swift Testing)
```

- Signing: `build.sh` signs with the self-signed "OneStage Development" identity
  (`scripts/make-signing-identity.sh`, once) so TCC grants survive rebuilds. Ad-hoc builds lose them.
- `vtool -set-build-version` rewrites the SDK stamp: SwiftPM writes the deployment target there,
  and AppKit would then skip macOS 27 behaviour (Liquid Glass controls).
- Deployment target is macOS 27.3. The per-app AX trust API
  (`kAXTrustedCheckOptionTargetBundleIdentifier`) starts there.
- Icon: `Resources/OneStage.icon` (Icon Composer). After editing it run `just icon`, which rebuilds `Resources/Assets.car`
  and the previews; `build.sh` only copies the result.
- Releases: `just release x.y.z`; see the `release` skill.
- `spikes/` is a standalone test harness (its own `build.sh`), not part of the package.

## Architecture (`Sources/OneStageCore`)

- `App/AppController`: menu-bar item, runs the launch gates, then starts `WindowManager`.
- `Gates/`: Stage Manager must be off (OneStage refuses to run otherwise). Permissions:
  control of other apps (27.3 "System & App Protection Override", **no system prompt**: the
  user adds the app in Settings) and Screen Recording. New grants only reach a fresh process,
  so the gate offers a relaunch. Other window managers (`OtherWindowManagers`, by bundle ID, and yabai by process
  name) get a warning in the same window, also when one starts later; "Continue Anyway" (or closing it) remembers
  them in `ignoredWindowManagers`. A second copy (`SingleInstance`) waits 3 s for the first to quit (the
  relaunch overlaps it), then asks it to show Settings and quits.
- `App/WindowManager`: the orchestrator, split by concern: `WindowManager` (state, start/stop, wake), `+Switching`
  (clicks, focus, folding, the animation), `+Lifecycle` (putting away, closing, the active window gone, broken
  pairs), `+Placement` (placing and reconciling the active windows), `+Sidebar`, `+Drag`. Its decisions live as pure,
  tested functions in `Windows/WindowRules` (frame verdicts, what a relayout puts away, when an app is hidden); its
  waits in `App/Timings`, each with where it is used. The active window is placed in the content area. Every
  other managed window is put away: its app is hidden, or, if it belongs to the active window's
  app (macOS can't hide a single window), it is minimized; so are windows of menu-bar (accessory) apps, which macOS won't hide, and of apps
  showing a picture-in-picture video (`WindowFilter.isPictureInPicture`): browsers own that window, so hiding them would hide it. No backdrop, and nothing is stacked
  behind the active window (the user's call). What OneStage hid or minimized is restored on
  Pause and on Quit. It is also saved as it changes (`PutAwayLedger` writes a `PutAwayRecord`, `putAway.v1`, at most once per
  run-loop turn): after a crash the next run takes
  over what is still valid, so its Pause and Quit restore that too. After a wake (system or display) every app is
  rescanned and the active window re-placed (`woke`). `SidebarPanel` floats above everything.
- **Switching must feel instant** (the user's hard requirement; measured about 70 ms click to
  visible). The click path never waits: show, focus, place from the cached `knownFrame`, and
  update the sidebar synchronously. Snapshotting and putting away the outgoing window happen
  afterwards. Rules learned the hard way:
  - Activation is cooperative on macOS 14+. Only the *active* app can activate another, and
    sidebar clicks don't activate OneStage. So `bringBack` first activates OneStage
    (`activate(ignoringOtherApps:)`, like Wicher), then `activate(from: .current)` on the target.
    AX `kAXFrontmostAttribute` and a plain `activate()` from the background never took effect.
  - Hiding the frontmost app sends focus to the next app (Finder). Wait until the target is
    frontmost before hiding the outgoing app.
  - Right after a click, the previous app still posts focus notifications. They are ignored for
    0.7 s, or they would switch back.
    One ignored that way may have been the user's (⌘Tab into a pair and straight out again: `showPartner` starts a
    grace too), so `recheckFocus` looks at the real focus once it ends, if that switch's app did come to the front.
    A *new* window is reported only once, so it is never ignored: `newWindowFocused` takes it over at once if its app has
    no part in the switch. An app launched in the last 3 s wins even if the clicked window, shown half a second late,
    has taken the front again (`windowsChanged`).
  - Cached hidden/minimized flags lag behind reality. `bringBack` and `putAway` act
    unconditionally, since both are no-ops when there's nothing to undo.
  - Never scan everything on the switch path. Rescans are per app, debounced 0.25 s, and agent
    apps without a plausible window aren't asked (their helper processes time out on AX).
  - AppKit sends every click of a multi-click sequence to the view that got the first one, so
    rapid clicks moving across tiles all went to the first tile. `SidebarNSPanel.sendEvent` hit-tests
    each press itself and calls that tile at the release (the log says how long it was held). Don't move tile clicks back into `mouseDown`.
    It hit-tests against `destinations`, not the tile views: a view that slid (or is sliding)
    can report a stale frame, which sent clicks to the mirrored tile.
    The panel sets `ignoresMouseEvents = false` explicitly: a transparent window otherwise lets
    clicks through its clear pixels, and a tile whose picture is hidden during a flight is clear.
  - The switch animation (`SwitchAnimator`) uses Apple's spring (stiffness 289, damping 34, as
    measured by eugene-tea/stage-manager). The incoming window is held back until about 60 % of the
    settle time, then shown under its picture, and the overlay is removed 80 ms later.
  - The overlay's root layer is the view's backing layer: AppKit undoes `isGeometryFlipped`, which
    mirrored every picture vertically (pictures flew to the wrong tiles and landed too low).
    `SwitchAnimator` converts AX rects to bottom-left layer space itself. `OverlayPanel` may cover
    the menu bar.
  - Sidebar order "Like Stage Manager" (default): the active window has no tile, and the window
    left takes the clicked slot (`WindowSorting.swapIn`), so nothing else moves. While a tile
    slides, its view reports its *old* frame, so flights aim at `SidebarPanel.destinations`.
  - Judge animations by their look, not their logs. With
    `defaults write dev.onestage.app debugHooks -bool true`, post the distributed notification
    `dev.onestage.debug.switch` with object `"N"` (the N-th tile) or `"prev"` (the window the last switch left; the sandboxed shell can't post it) or `"N|/dir"` (also saves
    full-display screenshots during the switch into /dir).
  - Timings: `log stream --predicate 'subsystem == "dev.onestage"'`.
- Folding (like Stage Manager's click on the wallpaper): a click on the bare desktop (a global
  mouse-down monitor; `DesktopHit` checks the topmost window under the point is Finder's
  desktop, skipping the Dock's transparent full-screen window, and AX says the element there is
  the wallpaper (subrole `AXDesktop`), not a desktop or Dock icon) or on the sidebar's empty space
  folds the active window into its tile (`WindowManager.fold`). No window is active then, and
  Finder gets the focus. Another such click brings the folded window back (`foldedID`).
- Closing, minimizing or hiding the active window leaves the main area empty (the user's call; `activeWindowGone`): no window is
  active and the app stays frontmost, so ⌘N works. If its app quit, Finder gets the focus. A minimized or hidden one comes
  back with a click on the desktop, like a folded one (`foldedID`). One of a pair: the other expands. The "Switch to the
  most recent window" setting (Main Window, off by default) brings the most recent one forward instead.
  `finishSwitch` always puts away the app's other windows, also when nothing was active before; one left visible would
  come up on the next close.
- `Windows/WindowTracker`: lists the windows `WindowFilter` accepts on the current Space:
  standard windows of every non-prohibited app (so menu-bar apps' Settings count), minimized
  ones, and windows of hidden apps (their subrole reads `AXDialog` while hidden, so a size floor
  is used instead). OneStage's own windows come from `NSApp.windows` and are driven with AppKit,
  not AX. Debug with `open -n OneStage.app --args --dump-windows /tmp/w.txt`, which lists
  accepted and skipped windows and then quits. Windows are keyed by `CGWindowID` via the
  private `_AXUIElementGetWindow` (same as Wicher), with a frame-match fallback.
- `Capture/ThumbnailService`: takes a still before a window is put away and about 0.6 s after
  it becomes active, and once on hover. It uses the window server's capture
  (`WindowServerCapture`, private `SLSHWCaptureWindowList`), which also captures hidden and
  minimized windows, with ScreenCaptureKit as fallback. A hidden window can come back black (Safari
  video): `FrameCheck` rejects near-black frames only. No live thumbnails (removed).
- `Layout/LayoutEngine`: pure geometry in AX coordinates (top-left origin). Unit-tested.
- `Settings/`: `Settings` (Codable, decoded per field so new keys never reset old ones),
  `SettingsStore` (UserDefaults), and the Settings window, laid out like Wicher's (pane
  sidebar + grouped column; `SettingsRows.swift` is copied from Wicher). Panes: General
  (open at login via `SMAppService`, animations, menu bar icon), Sidebar (position, width in pixels, 100–600 in steps of 10, padding, gap between
  tiles, order, icons, badges), Main Window (keep maximised, margins), About. Number boxes with steppers are
  clamped to 0–100.
- Keeping the sidebar's space free: macOS has no API to reserve screen space (`visibleFrame`
  only excludes the menu bar and Dock). The tracker reports the active window's AX moved and
  resized notifications. Once the mouse is released (polled, so the user's drag isn't fought),
  `WindowManager.reconcile` puts the window back in the main area at once. That also covers
  zoom, tiling and app-initiated moves. Electron apps apply a resize asynchronously and can undo
  the correction, so it is re-checked after 0.2, 0.3, 0.4, 0.5 and 0.6 s and redone until it holds;
  notifications during that run are left to the checks. Frames within 2 pt count as placed
  (Finder settles at 1009 of 1010). OneStage's own windows report moves and resizes through AppKit
  (`didMove`/`didResize`), not AX.
- A launching app refuses AX observer registration (`cannotComplete`) until it is ready. The failed
  observer is dropped and retried every 0.3 s (up to ~12 s); keeping it left the app unwatched for
  good. Once a retried registration succeeds the app is rescanned (at 0.5 and 1.5 s): windows it
  made meanwhile sent no notice. A newly listed visible window of the frontmost app becomes active
  (`windowsChanged`), the focused one first: Safari reports no focused window while it starts.
- Menu-bar (agent) apps' windows, like Wicher's Settings, can come to the front without their app
  becoming frontmost (the menu bar keeps the previous app). A focus notice from a non-frontmost app
  counts when its focused window is managed and is the topmost layer-0 window on screen.
- "Keep maximised" (Main Window, on by default; `placesWindows`). Off, OneStage never moves or resizes a window, grouped or
  not (the user's call): `targetFrame` is the window's own `knownFrame`, and `placeActive`, `reconcile`, `arrange`, `takesHalf`,
  `placeHidden` and `stay` leave frames alone. The commands that would change them (full size, zoom, move left/right) return an error. Two
  exceptions, both through `pendingOrigins` (position only, repeated until it holds): a tile dropped in the main area opens
  centred at the drop, outlined during the drag, and a window dragged into the sidebar goes back to where it was before
  the drag, or it would reopen under the sidebar. A pair's left and right then follow from where its windows are (`orderPairByPlace`).
- Window groups (`docs/window-groups.md`): two windows side by side, one sidebar tile. `WindowPairs` is the
  pure model; a pair's tile goes by its left window's ID, so `stripOrder` stays a list of window IDs.
  `activeID` is the focused window, `activeIDs` everything in the main area: use the latter to decide what to put away.
  - Drags (`WindowManager+Drag`): a pressed tile moved more than 4 pt (the user's call: tiles therefore switch on
    release, not on press; a drag that never left the sidebar and ends on its own tile counts as a click), or an active
    window by its title bar (moved without resizing while the button is down). A timer polls the pointer and
    button; while `drag` is set, rescans, focus reports and frame corrections are ignored.
  - A tile dropped on another tile groups the two in that tile's place (`dragOverTiles`, `offerGroup`, `dropOnTile`), offered after
    the pointer rests there for 150 ms. In the Manual order only the middle half of a tile groups; its ends reorder. Both inactive:
    the group stays in the sidebar and the hidden windows take their halves at once. One active: the other joins it.
  - A window dragged over the sidebar leaves its pair at once (`Drag.partner` remembers it). In the Manual order it has an empty
    tile there that follows the pointer.
  - A hidden Chromium window takes a move but drops a resize sent right after it. `placeHidden` re-checks until the frame holds;
    never note a `knownFrame` that wasn't read back for a window out of sight. `finishSwitch` also reconciles once shown.
  - Its tile shows the picture from before it was grouped (`ThumbnailService.willGroup`, `didLeaveGroup`) until it is next shown.
    No new one can be taken: the window server keeps the dragged place and half width of a hidden window until then.
  - `preview` overrides where active windows go during a drag. Real windows are resized once and slid with AX
    (`WindowSlider`), not replaced by pictures: a visible window can't be held back behind its picture.
  - Minimum widths aren't published. `takesHalf` asks for half the width and reads back what the window took.
    A dragged window that is too wide replaces the active ones; beside an active one that is too wide nothing can be dropped.
  - A window dragged over the sidebar has its app hidden and a picture takes over; macOS keeps moving the
    hidden window along with the drag. Same-app, Finder and menu-bar windows slide under the sidebar instead.
  - Cra, Claude and VS Code have `AXEnhancedUserInterface` on, which makes AppKit animate AX resizes and put the window back
    at its old position meanwhile. Resize only inside `AX.unanimated` (`AX.setFrame` does), which turns it off for the call.
  - Un-minimizing a same-app partner takes the focus a moment later: `keepFocus` gives it back.
  - Full size (`toggleFullSize`, the `fullSize` command, default shortcut ⌃⌥↩, the user's call): the focused window
    of the active group takes the whole main area over its partner (`fullSizeID`, honoured by `targetFrame`). It ends
    when the focus leaves that window (`activeID`'s `didSet`), so switching away and back shows the pair side by side.
    Its picture isn't refreshed meanwhile (wrong shape for its half of the tile).
  - Moving the focus inside a group needs `bringBack`: `refocus` doesn't activate the app, so a partner from another app stayed behind.
  - To drive it: `spikes` mode `drag` (`--path`, `--option`, `--clicks`, `--slip`, `--cmdtab`, `--shots`) with Ticker windows.
    It clicks whatever is on screen, so check that OneStage is running first.
- Commands (`Commands/`, run by `WindowManager+Commands`): every command is defined once in `CommandRegistry` (name,
  title, arguments, default target, whether it is for outside callers and/or the palette), for the CLI, shortcuts and
  the palette to share. `perform` goes through the gestures' own code (`activate`, `dropOnTile`, `split`, `closeWindow`,
  `toggleFullSize`), never `pairs`/`stripOrder`/`manualOrder` alone, and returns an error where a gesture would do
  nothing. A group is addressed by either window's ID. Focus next/previous walks down the sidebar (`SidebarWalk`, with
  `walkCursor` for an active window without a tile); reorder and Move up/down switch to the Manual order (the user's
  calls).
- CLI (`CLI/OneStageCLI`, `App/CommandServer`, `Commands/CommandWire`): the app's binary is the CLI. `main.swift` hands a
  command line with a command, `help` or `--version` to `OneStageCLI` before AppKit starts; no arguments or the app's own
  flags (`--dump-windows`) run the app. The app listens on `~/Library/Application Support/OneStage/OneStage.sock` (0600),
  one JSON line each way per connection, snake_case keys. Usage errors are answered without the app. The cask links the
  binary as `onestage`. Reference: `docs/cli.md`.
- Shortcuts (Settings › Shortcuts, `Settings.shortcuts` by command name; the old `fullSizeShortcut` key is carried
  over): any command in `CommandRegistry.shortcuttable` (palette commands that need nothing picked) can have a global
  shortcut; a press runs it through `perform` and beeps on an error. Wicher's `HotKeyCenter` (Carbon
  `RegisterEventHotKey`) and `ShortcutRecorder`, in `Shortcuts/`; a chord another command uses is refused.
  A default added in a later version reaches existing settings once (`shortcutDefaultsGiven`); a removed one stays removed.
- Command palette (`UI/CommandPalette`, items in `Commands/PaletteItems`, tested): the `palette` command (default ⌃⌥P,
  the menu-bar item, `onestage palette`; again closes it). A non-activating panel, like Spotlight, so the window you
  were in keeps the keyboard when it closes; a click elsewhere closes it. Windows then commands with no query, fuzzy
  matched together with one. A command with `defaultTarget == .ask` (Group With…) lists windows to pick, under a
  heading with a back button, and so does its shortcut. Settings, Pause (reads "Resume" while paused) and Quit are
  `AppController`'s (`WindowManager.appCommands`) and run before `perform`'s paused check. `activate` isn't listed (the palette lists the windows); as "Find
  Window…" its shortcut opens a list of only the windows. Esc goes back, then closes. The panel's view is clipped to
  its rounded shape, or the square window's corners show.
- "Manual" order (`Windows/ManualOrder`, pure and tested): the user's own order, kept apart from `stripOrder` and saved in
  UserDefaults (`manualOrder.v1`). Every window has a place, the active ones too, so switching never changes the order. An
  app keeps one place after its last window is gone, since window IDs don't survive a relaunch. A pair's windows are
  neighbours. Dragging a tile inside the sidebar reorders live (`WindowManager.reorder`, only in this order); Esc restores
  `Drag.orderBefore`. A pair's tile can be dragged too: in the main area it opens like a click.
- "Show the active window" (Sidebar, off by default; `showsActive`): active windows keep their tile, outlined. Then `stripOrder`
  holds them too and `swapIn` isn't used, so in the Stage Manager order no tile moves on a switch; `WindowSorting.tiles` maps
  a pair that changed sides to its new tile ID. Flights don't empty a tile that was there all along. The active tile can
  be dragged only in the Manual order, and only within the sidebar.
- `Windows/DockBadges`: the Dock's badges by bundle ID, read from the Dock's AX tree (`AXStatusLabel`) every 3 s off the
  main thread, since the Dock sends no notice. Drawn by `BadgeView` in each picture's top right corner; every window of an
  app shows its badge. Changes go through `SidebarPanel.setBadge`, not a relayout, which would cut tile slides short.
- Tile buttons (`TileButton`, `TileAction`): a group's tile has a split button between its pictures (`WindowManager.split`; an
  active group keeps the focused window in the main area). Close buttons: shown on the picture under the pointer (`SidebarPanel.updateHover`, recomputed when tiles move or scroll).
  `AX.close` presses the window's own close button, which works while hidden or minimized. A closed window's AX element turns
  invalid within ~25 ms; one still open (a sheet, or after 1.5 s) is asking something and is made active. The panel routes
  these clicks too, and ignores the second click of a double-click, since the tiles have moved by then.
  "Quit app if its last window is closed" (Sidebar, off by default) then quits the app. `WindowTracker.hasWindows` decides: AX
  sees only the current Space, so windows on others come from the window server (`SpacesPrivate`, as in Wicher); a closed
  window its app keeps alive is on no Space. In doubt the app keeps running.
- The picture under the pointer grows by 6 % (`TileView.hoverGrowth`), but never past the sidebar's edges, where it would be
  cut off: with no sidebar padding it doesn't grow. An empty tile (a picture is flying into it) isn't enlarged, so flights land
  on the normal size and it grows at the reveal; flights that start from a tile use `tileFrame(asShown:)`.
- While a setting is changed with the mouse down only the sidebar follows (`settingsChanged`); windows are placed at the release.
  Moving the Settings window under the pointer made the width slider jump.
- Sidebar geometry: an edge strip (`sidebarThickness`, 100–600 pt), tiles inside `sidebarPadding`, with
  `tileGap` only *between* tiles. The main window's four `mainMargins` are the only space around
  it; the margin on the sidebar's side is the gap to the sidebar.
  A left/right sidebar spans the display's full height, behind the menu bar and the Dock (its level
  is below theirs). `Layout.covered`, their heights, is kept free before the first and after the
  last tile, so tiles scroll to the screen's edges but every one can be scrolled clear of both.

Done since the scaffold: minimized and hidden windows and menu-bar apps' Settings windows are listed;
OneStage's own Settings is managed too.

Not done yet (TODOs in code): other Spaces, a "turn Stage Manager off for me" button (unverified whether
writing the pref takes effect), multiple displays.

Reference implementation for window enumeration, Spaces and badges: `~/Projects/wicher`.
