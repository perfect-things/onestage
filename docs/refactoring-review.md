# Refactoring review

A review of OneStage for performance, usability and architecture, done for the TODO item "Refactoring" (December
2026, at about 5,600 lines). What was changed is marked **Done**; the rest is open, with a suggestion.

## Architecture

The code was already in good health: pure geometry and models (`LayoutEngine`, `WindowSorting`, `WindowPairs`,
`ManualOrder`, `WindowFilter`) with tests, and the AppKit and AX work around them. The problem was one file.

- **Done: `WindowManager` split by concern.** It was 1,100 lines: state, switching, focus, closing, placement and
  the sidebar in one type. It now has five files (`+Switching`, `+Lifecycle`, `+Placement`, `+Sidebar`, plus the
  existing `+Drag`), with every function name kept. Members other files need lost `private`; everything else kept it.
- **Done: helpers moved out.** `AppIcons`, `DebugShots`, `DesktopHit` and `Duration.ms` have their own files.
- **Done: decisions as pure, tested functions** (`WindowRules`): whether an active window has settled, needs
  correcting, or has outgrown its half; which windows a relayout puts away (with the frontmost-app exception); when
  a window is put away by hiding its app. These were only checkable in the app before.
- **Done: one place for the waits** (`Timings`): the click grace, "just shown", "just launched", the frame checks,
  the settled-picture delay and others, each documented with where it is used.
- **Done: put-away bookkeeping in one type** (`PutAwayLedger`, tested). It replaces three properties and two
  methods on `WindowManager`.
- Open: `WindowManager+Drag.swift` (600 lines) and `SidebarPanel.swift` (600 lines) are the next largest. Both are
  cohesive; split them only when a change makes them harder to work in.
- Open: much of `WindowManager`'s state is now module-wide. If it grows, group the drag state and the switch state
  (`clicked`, `pendingShow`, `lastOutgoing`, `shownAt`) into small structs.

## Performance

Switching must take about 70 ms from click to visible. Nothing below was changed without a measurement.

- **Done: saving the put-away record on the click path.** Each switch changed it several times, and each change
  encoded JSON and wrote to UserDefaults synchronously. It is now written at most once per run-loop turn.
- **Done: the picture-in-picture check** copied the whole on-screen window list for every window put away by
  hiding its app, including inside an animated switch. It is asked last, and `PictureInPicture` reads the list once
  per run-loop turn.
- **Done: `targetFrame` no longer recomputes the layout** as a side effect. `updateLayout()` runs in `placeActive`
  (every switch and relayout) and in `reconcile` (so a Dock or menu bar size change is still caught).
- Open: AX reads run on the main thread with 0.25–0.5 s timeouts. A hung app can hold up the sidebar that long.
  If it shows up in practice, move rescans (not the click path) off the main thread; see the KiwiDesk review.
- **Done: the `AppIcons` cache** drops an app's entry when it quits, so a reused process ID can't show the wrong
  icon.

## Usability

- **Done: paused shows** as a dimmed menu-bar icon.
- Open: with the menu-bar icon hidden, the only way to Settings is to open the app again. Settings says so; a
  shortcut belongs to the command palette task.
- **Done: "How it works"** in About explains switching, folding, groups, the split button, full size and dragging
  a window out. A first-run tip could point there.
- Open: Settings has grown to 17 options. The "Simplify Settings" TODO item should look at "Show the active window",
  "Switch to the most recent window" and the margins first, which overlap the most.
- **Done: the other-window-manager warning** says that tools that only move windows when used (Swish, Rectangle,
  Magnet…) work alongside OneStage, and keeps the stronger wording for tiling managers (Amethyst, AeroSpace, yabai,
  OmniWM, KiwiDesk).

## How it was checked

All unit tests pass (76 after the follow-ups), and the app builds and launches. The
refactor changes no timing on purpose: the same functions run in the same order. Switch times were not compared
with a baseline, because none had been logged; measure with `log stream --predicate 'subsystem == "dev.onestage"'`
while clicking tiles (look for `on screen after`).
