# Window groups

Built 2026-12-19, steps 1–4, with the split tile (A). Not done: step 5 (see "Still open"). Measurements: `spikes/FINDINGS.md`, "Window groups".

![Mock-ups](window-groups.png)

Two windows share the main area side by side and act as one entry: one sidebar tile, one click, one switch.

## Verdict

Feasible: the risky mechanisms worked in a PoC with test apps. Two things still need checking with real apps
(steps 1 and 2): whether they shrink to half the main area, and ⌘Tab itself (the PoC only imitated it).

Grouping uses a **plain drag** on a tile (decided 2026-12-19, after a first version with ⌥), so tiles switch on release instead of on press.

## Behaviour

### Making a group (sidebar → main area)
1. Press a tile and move more than 4 pt: a drag starts. The window's picture follows the pointer; its tile's slot stays, empty.
2. Pointer enters the main area: the active window shrinks to half; the free half is outlined.
3. The free half is the one under the pointer. Crossing the middle swaps the sides (animated), with
   about 24 pt of slack so it doesn't flicker at the line.
4. Drop: the picture flies into the free half, the real window appears there, and it gets the focus.
   The dragged window's slot leaves the sidebar.
5. Drop anywhere else, or press Esc: the picture flies back and the active window grows back.

### Making a group in the sidebar
- Drag a tile onto another one and rest there a moment: the picture shrinks and the half it would take is outlined. Drop: the group
  takes that tile's place. It stays in the sidebar, unless one of the two is the active window; then the other joins it.
- In the "Manual" order this is the middle half of a tile. Its top and bottom ends move the dragged tile before or after it.
- Not offered if either window is too wide for half the main area, or on a tile that is already a group.

### Using a group
- Click its tile: both windows come back, focus on the one used last. Click another tile: both go to the sidebar, into the clicked slot.
- ⌘Tab, Dock or an app raising itself: focusing any member brings the whole group.
- Clicking between the two members only moves the focus. Nothing switches.
- Folding (a click on the desktop) folds and restores the whole group.

### Splitting it with one click
- Pointer on a group's tile: a split button appears between the two pictures. It makes two tiles in the group's place, left before
  right. If the group is active, the focused window fills the main area and the other goes to the sidebar.

### Breaking it up (main area → sidebar)
- Drag a member by its title bar inside the main area: the sides swap at the middle, as above. On release it settles into its half.
- Pointer over the sidebar: the other window expands at once, and the dragged one shrinks to a picture under the pointer. Release: it becomes a tile. Back into the main area: the split returns.
  In the "Manual" order the other tiles make room, so it can be dropped in any place.

## Missing from the request, with proposed answers

| Case | Proposal |
|---|---|
| A window dropped on an existing pair | Decided: it swaps places with the window under the pointer, which takes the dragged tile's slot. Two windows at most for now |
| A group tile dragged to the main area | Same as clicking it |
| A single active window dragged onto the sidebar | Decided: folds it (today it snaps back) |
| Tile dragged while nothing is active | The window opens alone |
| One member closed, minimized, or its app hidden or quit | Decided: the other expands to fill the main area; the group is gone |
| ⌘H when both members are from one app | The group folds as a whole |
| A new window opens while a group is active | It becomes active alone; the group goes to the sidebar |
| The dragged window won't shrink to half | Decided: no split; dropping it replaces whatever is active (one window or a pair), like a click |
| The active window won't shrink to half | Decided: no split is offered; the dropped picture flies back |
| Fixed-size window | Centred in its half if it fits, else treated like the two rows above |
| "Keep maximised" off | Decided 2026-12-25: groups aren't tiled. Both windows keep their size and place; one dragged in opens where it is dropped |
| Dragging the edge between the two windows | Snaps back to 50/50. An adjustable divider can follow |
| Sidebar hidden | No way to make groups by dragging |
| Top or bottom sidebar | Same; the split stays left/right |
| OneStage's own Settings window | Treated like any other window; not tried |
| Restart | Groups are forgotten, like the sidebar order (window IDs don't survive) |
| Pause and Quit | Both windows are restored, as single ones are now |

Reordering tiles by dragging inside the sidebar uses the same drag code ("Manual" order).

## Sidebar tile

- **A. Split tile (recommended).** The normal tile, with both pictures side by side as in the main area, both app
  icons and "Safari + Code" below. Same size as other tiles, so switching never moves the rest, and
  the pictures fly straight to where they will be drawn.
- **B. Overlapping stack**, like Stage Manager. Same size too, but one window is partly covered and left/right is less clear.
- **C. Framed pair.** Two full tiles in a frame. Biggest pictures, but twice as tall, so every switch to or from a group moves the other tiles.

## Tile drag

- A press records the tile and waits: moving more than 4 pt drags it, releasing before that switches to it. The switch
  therefore starts later by as long as the button is held. The log has it for every click ("tile held for N ms").
- A click whose pointer slips becomes a drag. If it never left the sidebar and is released on its own tile, it still switches.
- A group's tile can be dragged as well: dropped in the main area it opens, as with a click. In the "Manual" order, dragging any tile inside the sidebar moves it.
- The first version (commit `97d2a3d`) needed ⌥ at the press and switched on press without it. Dropped after trying both:
  the user's clicks are held for about 0.1 s, which is fast enough. Its side effect was that on a **title bar**, macOS uses ⌥-drag for its own tiling. Someone who holds ⌥
  there by habit gets that, and OneStage puts the window back about a second later. Tiles aren't affected.
- `SidebarNSPanel.sendEvent` stays the only router (it must also handle dragged and released), so the fix for rapid clicks keeps working.
- Dragging a window in the main area by its title bar needs no key.

## Minimum widths

Apps don't publish a minimum width, but it can be found: ask for half the width, read back what the window took, and restore
it. In the PoC this also worked while the app was hidden or the window minimized, in 4–23 ms.
The dragged window is checked when its tile first leaves the sidebar; it is hidden, so nothing shows. The active window is visible, so it is
checked only when the pointer enters the main area, where it has to shrink anyway. The outline appears only if both fit. The answer is
remembered per window and checked again if the main area changes size.

Electron apps may answer before they have really resized. After a split the frame is checked again; if the window turns out too wide,
the split is undone by the same two rules.

## Design

- **Model.** `WindowPairs` (`left`, `right`; no ratio yet). `activeID` stays as the focused window and `activeIDs` is
  everything in the main area: far fewer changes to single-window switching than replacing it. A pair's tile and
  strip slot go by its left window's ID.
- **Layout.** `LayoutEngine` gets a function that splits `content` into two frames with a gap, given the ratio. New setting: Main Window › "Gap between windows", 0–100, default 8.
- **Switching.** Show the partner first, then the focused window. Up to four pictures fly instead of two. When
  the partner is from the **same app** and was minimized, un-minimizing it steals the focus, so the focus is set again afterwards.
- **Putting away.** Hide an app only if **neither** active window belongs to it; otherwise minimize. Both outgoing members go.
- **Keeping windows in place.** `reconcile` runs per window instead of for the single active one.
- **Focus.** A focus report for any member of the active entry never switches. The 0.7 s guard after a click covers both members.
- **Drag overlay.** A separate click-through panel for the dragged picture and the outline. `SwitchAnimator.clear()` would wipe them.
- **Resizing.** Real windows are resized once, when the split opens or closes, at once, and then slide to their side. They are not resized on every frame, and no picture covers them.
- **Dragging a real window.** A title-bar drag is a press inside an active window followed by a "moved" notice without a
  "resized" one. From then on a timer polls the pointer and the button, so a missed event can't leave a drag hanging. AX notices are too sparse (6 for 60 mouse events).
  Over the sidebar the app is hidden and a picture takes over. If its app can't be hidden (same app as
  the partner, Finder, menu-bar apps), the real window slides under the sidebar until release.

## Risks

1. **Minimum widths in real apps.** Half the main area is about 745 pt here. Detection works on a test app; how many real apps are too wide is unknown.
2. **Slow or asynchronous resizing** (Electron). The content may visibly jump.
3. **macOS edge tiling** ("Drag windows to screen edges to tile"). It is off on this Mac. Where it is on, dragging a window
   to a left sidebar could trigger it too. Decided: ignored for now.
4. **Same-app pairs** play the Dock's minimize animation, as same-app switches do now.
5. **Regressions in single-window switching**: every path that uses `activeID` changes. Step 1 therefore changes nothing visible.

## Steps

Each one leaves a working app.

1. **Entries instead of `activeID`**, the split layout, the gap setting and tests. Groups can only be made through the
   debug hook. Check: single switching is as fast as before, and real apps' minimum widths are recorded.
2. **Groups in the sidebar**: the tile, switching, ⌘Tab, folding, closing and quitting. Check: focus is right for pairs from two apps and from one app.
3. **Sidebar → main**: the drag, the minimum-width check, the split preview, the drop, replacing a half, cancelling. Check: rapid clicks across tiles still hit the right ones.
4. **Main → sidebar**: swapping sides, dragging out, folding a single window by dragging.
5. **Polish**: animation look, top and bottom sidebars, `CLAUDE.md`.

Later: adjustable divider, three or more windows, remembering groups, our own ⌘Tab.

## Still open

- Tested in the running app with test windows only. Real apps' minimum widths are written to the log when one is dragged.
- Not tried: top and bottom sidebars, OneStage's Settings in a pair.
- A window dropped from the sidebar is drawn squeezed while it flies into its half.
