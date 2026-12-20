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
- Open: `showsPictureInPicture` copies the whole on-screen window list for every window put away by hiding its
  app, including the put-away inside an animated switch. It is now asked last, so it no longer runs for windows the
  other rules already decide. If a profile shows it, read the list once per pass and pass it down.
- Open: `targetFrame` recomputes the whole layout (reading `NSScreen`) on every call and writes it to `layout` as a
  side effect. Cheap, but surprising: compute the layout once per pass.
- Open: AX reads run on the main thread with 0.25–0.5 s timeouts. A hung app can hold up the sidebar that long.
  If it shows up in practice, move rescans (not the click path) off the main thread; see the KiwiDesk review.
- Open: the `AppIcons` cache is keyed by process ID and never cleared, so a reused process ID would show the wrong
  icon. Clear an entry when its app terminates.

## Usability

- Paused looks the same as running: only the menu item says "Resume". Show it in the menu-bar icon (a dimmed or
  slashed symbol).
- With the menu-bar icon hidden, the only way to Settings is to open the app again. Settings says so, but a
  keyboard shortcut would help; it belongs to the command palette task.
- The gate window is the only onboarding. Once running, nothing explains clicking the desktop to fold, dragging
  tiles to group, or the split button. A short "How it works" section in About (or a first-run tip) would cover it.
- Settings has grown to 16 options. The "Simplify Settings" TODO item should look at "Show the active window",
  "Switch to the most recent window" and the margins first, which overlap the most.
- The other-window-manager warning lists Swish, which only acts on gestures: worth a softer wording for such apps.

## How it was checked

All 72 unit tests pass (10 new ones for `WindowRules`, `PutAwayLedger`), and the app builds and launches. The
refactor changes no timing on purpose: the same functions run in the same order. Switch times were not compared
with a baseline, because none had been logged; measure with `log stream --predicate 'subsystem == "dev.onestage"'`
while clicking tiles (look for `on screen after`).
