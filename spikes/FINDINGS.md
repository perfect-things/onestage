# OneWindow – spike findings (2026-12-18)

Measured on an M4 Pro (14 cores), macOS 27.3 (26C62), Xcode 27.3 / Swift 6.4, one 1728×1117 display, Stage Manager off.

**Code:**
- `spikes/spike/main.swift`: test app. Modes: perm, permprompt, axprompt, list, thumbs, shot, hidetest, occlude, park, fstest.
- `spikes/ticker/main.swift`: windows that redraw at N fps, standing in for a video.
- `spikes/build.sh`, `spikes/bench.sh`.

Raw logs are in `spikes/out/`.

**How liveness is measured:** a thumbnail counts as live when consecutive frames are *distinct*, meaning 8 sampled pixels changed. Counting delivered frames isn't enough. ScreenCaptureKit (SCK) repeats unchanged frames for visible windows: content changing at 1 fps and captured at 10 fps gave 10 delivered but 1 distinct frame per second.

## TL;DR
- **The spec is buildable.** These all worked: listing windows, moving and resizing them with AX, live thumbnails, and un-fullscreening.
- **Adopted model (revised after the scaffold):** inactive windows are **hidden (their app is hidden) or minimized** (when they share the active window's app). Nothing is stacked behind the active window and there is no backdrop. Thumbnails are taken before a window is put away. Hidden and minimized windows can't be captured, so hover refresh and live modes only matter for on-screen windows.
  - Measured: a fully covered window stops updating within 5–10 s (Safari video, Safari canvas, a plain AppKit app). Minimizing it or hiding its app stops capture immediately.
  - A one-shot snapshot of a covered window always succeeds, but the content is frozen. Safari video comes back black.
  - Off-screen "parking" (leaving a 1 px sliver visible) kept windows live. It was measured, then **rejected as a hack**.
- **Live thumbnails, as an option, are affordable but not free.** Cost depends on captured windows × capture fps, not on content changes.
- **Permissions on 27.3:** no automatic prompt appeared for control. Onboarding must send the user to System Settings and relaunch after the grant. A menu-bar indicator stays visible the whole time OneWindow runs.
- **Spaces:** only windows on the current Space can be controlled or captured. Fullscreen windows can be brought back with `AXFullScreen = false`.
- **Stack:** Swift. AppKit and Core Animation handle panels, window control and thumbnails; SwiftUI with Liquid Glass handles Settings. Rust buys nothing here.

## 1. Permissions (macOS 27.3)
What the SDK says (`HIServices/AXUIElement.h`, new in 27.3):
- `kAXTrustedCheckOptionTargetBundleIdentifier` checks access to a specific app or list of apps.
- `kAXTrustedCheckTargetAllApplications` asks whether the process is trusted for all apps.
- `AXIsProcessTrusted()` returns true if **even one** app is allowed, so it is useless for a window manager.
- The result is advisory. Any AX call can still fail with `kAXErrorAPIDisabled` (-25211), and access can change at any time.

What happened in practice, with a fresh bundle ID, so no grandfathered grant:
| Step | Result |
|---|---|
| `AXIsProcessTrustedWithOptions(prompt + all apps)` | returned false, **no dialog appeared** |
| Same, scoped to a single app (Ticker) | no dialog |
| `tccutil reset All <bundle>`, then retried | no dialog |
| User added the **ad-hoc signed** build manually (Settings › Privacy & Security › System & App Protection Override) | still `false` after a relaunch with no rebuild. That grant never took effect |
| Same, after re-signing with a self-signed identity, then reset and re-added | worked: advisory check true, AX calls succeed |
| `CGRequestScreenCaptureAccess()` | dialog appeared |
| Grant noticed by the running process | **no**: polled for about 2 min with no change. Correct only after relaunch |
| Ad-hoc rebuild | Screen Recording grant lost (TCC pins the cdhash) |
| Self-signed "OneWindow Development" identity (`scripts/make-signing-identity.sh`, copied from Wicher) | grants survive rebuilds |

**Not tested:** a Developer ID-signed, notarized build. Prompt behaviour may differ there, so test it before shipping.

What this means for the app:
- Onboarding is a guided flow:
  1. Explain why control is needed.
  2. Open Privacy & Security (no deep link to the new pane is known yet).
  3. Show the exact path and the "Bypass System Protections" choice.
  4. Detect the grant and **offer to relaunch** automatically.
- Check access with `kAXTrustedCheckTargetAllApplications`. If the user picked "Choose Apps" instead, check each app with `kAXTrustedCheckOptionTargetBundleIdentifier` and mark tiles of disallowed apps. Treat `-25211` on any call as "not allowed".
- Screen Recording uses the normal prompt, then a relaunch.
- Warn users about the permanent "app is controlling other apps" menu-bar indicator.
- Test onboarding on a clean user account. A dev Mac with a pre-27.3 grant hides the real flow.

## 2. Hiding inactive windows (Hide + live thumbnails)
Each test captured at 30 fps and measured distinct fps, either over 60 s (`occlude` mode) or for each step (`hidetest` mode).

| Method | Result |
|---|---|
| Fully covered by another window (60 s) | **stale within 5–10 s**: Ticker 30→7→2→0, Safari canvas 30→0.6→0, Safari video muted 21→0, unmuted 20→0. Live again when uncovered |
| `NSRunningApplication.hide()` | 0 fps immediately, and stayed at 0 for 4 s after unhide |
| AX minimize | 0 fps, resumes after unminimize |
| **AX move to the bottom-right corner (60 s)** | **live the whole time**: Ticker about 31, Safari video about 21 (its real rate) |
| **5 windows parked, staggered 1 px apart (30 s)** | **all 5 live**, about 30 distinct fps each |

When a window is moved off-screen through AX, AppKit clamps it: x can go to the last pixel column, but the title bar must stay on screen vertically. A parked window therefore shows a strip **1 px wide × about 100 px tall** in the bottom-right corner. Even that strip keeps the app rendering. A covered window is "occluded" and gets throttled by the app and the system. AX calls take 0.3–27 ms each.

**Parking: measured, then rejected.** Parking windows at the screen edge with a 1 px sliver keeps them live, but the user rejected it as a hack. **Adopted (revised):** inactive windows are hidden (their app) or minimized (same app as the active window). The interim "covered behind the active window, with a backdrop below fixed-size windows" model was built and then rejected.

**Not tested:** Dock clicks and ⌘Tab. ⌘Tab brings forward **all** of an app's windows, so OneWindow must notice activations and restore the stacking order.

## 3. Live thumbnail cost
ScreenCaptureKit, one `SCStream` per window, 240 px, `queueDepth 3`, IOSurface put straight into `CALayer.contents` (no CGImage). The 20 Ticker windows were cascaded, so each was partly visible and live. CPU is % of one core, averaged over 12 s with `top`. **WindowServer is counted** because most of the cost lands there.

The WindowServer baseline varied from 15% to 30% between runs. Treat differences under about ±7% as noise, which covers the "≈ +0%" cells.

Extra WindowServer CPU on top of the no-capture baseline, plus OneWindow's own CPU:

| Captured windows | 2 fps | 10 fps | 30 fps |
|---|---|---|---|
| 5 | noise / 0.6% | +7% / 2.7% | +20% / 6.7% |
| 10 | noise / 1.1% | +20% / 4.9% | +43% / 9.8% |
| 20 | +6% / 2.2% | +39% / 7.3% | +54% / 16.4% |

Memory:
- WindowServer grew from about 1195 MB to 1259 MB at 20 × 10 fps, and to 1303 MB at 20 × 30 fps. That is **about 3–5 MB per stream**.
- OneWindow's own memory: 12–13 MB (`top`, current) and 31–33 MB peak (`getrusage` maxrss), whatever the window count.

Other measurements:
- **Static content costs the same.** With content changing at 1 fps, a 10 fps capture of 20 windows still delivered 10 fps and cost +44% WindowServer / 7.5% OneWindow. Visible windows get duplicate frames.
- A covered or stale window delivers almost no frames, so it costs little, but it also shows nothing new.
- Starting a stream takes about 50 ms. One-shot `SCScreenshotManager` captures take 13–28 ms per window.

Recommendations:
- Default (decided): **cached thumbnail, refreshed once on hover**.
- Optional live modes: visible tiles only, at 2–5 fps (Low) or 10 fps (Smooth).
- Stop streams for tiles scrolled out of the sidebar, while the sidebar is hidden, and while displays sleep or the screen is locked. Run a hovered tile at a higher fps.
- Update stream size on resize with `SCStream.updateConfiguration`. Thumbnails keep their original size otherwise.

## 4. Spaces, fullscreen, window discovery
- SCK `SCShareableContent(onScreenWindowsOnly: false)` lists windows on **all** Spaces, but most entries are noise: menu-bar strips, helper windows, invisible overlays. It needs Wicher-style filtering (Wicher's `WindowEnumerator` handles this, including `_AXUIElementGetWindow` for Space membership).
- Windows not on screen, whether on another Space or ordered out, **can't be captured**: the stream gives 0 fps and a screenshot gives `-3811`.
- AX only lists windows on the current Space. For example, cra showed 0 AX windows and 17 SCK windows.
- Moving windows between Spaces needs private SkyLight calls. They are widely reported as unreliable on recent macOS. That report is secondhand and untested here, and I don't recommend relying on them.
- **Fullscreen:** setting `AXFullScreen = false` on a held AX element brings the window back to its normal desktop. It can then be moved and resized (verified with Ticker). One that started fullscreen on another Space is invisible to AX until the user visits it.
- **v1 proposal:** manage windows on the current Space. Show windows from other Spaces with the app icon and the last cached thumbnail; clicking one activates the app, which makes macOS switch Space. Alternatively, hide them, which is a decision for you.
- **Stage Manager** was on here. It shrinks windows into its strip (SCK then reports 97×112 frames) and fights any window manager. OneWindow must detect `com.apple.WindowManager GloballyEnabled` and ask the user to turn it off.

## 5. Swift vs Rust
All the heavy lifting is in Apple frameworks: AX (C API), ScreenCaptureKit, Core Animation, and Liquid Glass (SwiftUI/AppKit only). Measured cost sits in WindowServer, not in our process: about 0.35% CPU per 10 fps stream. Rust would mean FFI bindings for every one of those frameworks and give no measurable speedup, and Liquid Glass Settings would still need Swift. → **Swift 6, AppKit for panels and window control, Core Animation for thumbnails, SwiftUI for Settings.**

## 6. Reusable from Wicher (`~/Projects/wicher`)
Self-signed dev identity (done), window enumeration and filtering, Space membership, AX observers, Dock badge reading (`DockBadges`, polling the Dock's AX tree), and the Liquid Glass panel work.

## Decisions (2026-12-18, after review)
1. Windows from other Spaces: wanted. Drop from the MVP if costly. Wicher already detects them, so this is integration work, not research.
2. Thumbnails: the default mode keeps the last captured thumbnail and refreshes it once on hover. Live Low and Smooth fps modes are available in Settings.
3. If Stage Manager is on, OneWindow doesn't run. It tells the user, then waits for Stage Manager to be turned off, offers to turn it off, or quits.
4. **No off-screen parking.** Revised later: no covering either. Inactive windows are hidden or minimized.

### Follow-up checks for these decisions
| Check | Result |
|---|---|
| One-shot snapshot of a window covered for 20 s (`coveredshot`) | always succeeds, 40–76 ms. Ticker: fresh content. Safari canvas: frozen last frame. **Safari video: black** (mean luminance 5 vs 270) |
| Our panel ordered `.below` another app's window (`order`) | lands directly below it and above all other windows, and keeps its place when the target app is activated |

What this means:
- Take the thumbnail **when a window is deactivated**, while it is still visible.
- On hover refresh, discard near-black or near-uniform frames and keep the cached image.
- When the active window doesn't fill the content area (non-resizable), put a backdrop panel `.below` it to hide the covered windows.

## Further spikes (only if needed)
1. ~~Parking at scale~~ (parking rejected).
2. ⌘Tab and Dock activation of an inactive (covered) window: detect it, swap it into the content area, restore the stacking order, and measure flicker. To be verified while building, not as a separate spike.
3. A Developer ID-signed, notarized build: permission prompt behaviour.

## Open questions (answered, see Decisions)
1. Windows on other Spaces: show them in the sidebar (icon plus cached thumbnail; click switches Space), or hide them?
2. Default thumbnail mode: Low (2 fps), Smooth (10 fps), or Off?
3. If Stage Manager is on: refuse to run until it's off, or offer to turn it off?
4. ~~Parking strip~~: rejected. Stale inactive windows are acceptable.

## Prior art: eugene-tea/stage-manager (Rust, MIT), reviewed 2026-12-18
A Stage Manager replacement of about 188k lines. Its docs (`docs/ARCHITECTURE.md`, `STRATEGIES.md`, `MODES.md`) record many measurements. What matters for OneWindow:

- **How it hides windows:** never by hiding apps. Its default engine parks windows in a screen corner, behind a patch drawn from the desktop (the parking approach we rejected). Its "Spaces" engine (opt-in) creates a private window-server Space per stage with `SLSSpaceCreate`, then moves windows in and out with the bridged `SLSSpaceAddWindowsAndRemoveFromSpaces` operation. That takes about 2 ms a window, asks the app nothing, hides one window at a time, and plays no Dock animation. The Space belongs to their process, so after a crash the windows reappear by themselves. It is undocumented SkyLight API, checked at launch and by health checks, with a fallback to the corner engine.
- **How hover refresh works:** "Card thumbnails are taken at events, no timer": when a window lands on a card, when the strip comes into view, and when the pointer reaches a card. Before a switch, they capture each outgoing window whose picture is older than 2 s, waiting 160 ms at most. Pointer movement towards the Dock, or a hotkey's modifiers, also trigger pre-captures.
- **Capture:** they use the window server's private `SLSHWCaptureWindowList(cid, &wid, 1, (1<<8)|(1<<11))` first, about 12–20 ms a window, off the main thread and one window per call. ScreenCaptureKit is only the fallback, used when the symbol is missing or the result is blank (three blanks rest the route for 30 min).
- **Speed:** they measure about 850 ms from a card click until the windows land, including their animation. OneWindow's ~70 ms to visible is faster.
- **Same quirk found independently:** while an app is hidden, AX can report its windows as `AXDialog`. They never hide Finder, because it owns the Desktop.

### Our check: window-server capture of hidden and minimized windows (`hwcap` mode)
| Window | Visible | App hidden | Minimized |
|---|---|---|---|
| Ticker (keeps drawing) | fresh, 19–35 ms | **fresh** (hash changes each shot, still after 6 s) | **fresh** |
| Safari canvas page | fresh | frozen last frame (real content) | frozen last frame |
| Safari video | fresh | black (mean 6) | black |

`CGWindowListCreateImage` returns nothing for hidden or minimized windows. ScreenCaptureKit fails on them outright (`-3811`). So `SLSHWCaptureWindowList` is what makes hover refresh possible with OneWindow's hide/minimize model: fresh content for apps that keep drawing, the last frame for apps that throttle, and black for video (rejected by `FrameCheck`, so the cached still is kept).

## Window groups (`groups` mode, 2026-12-19)
Two Ticker processes at floating level, so the running OneWindow ignored them. Synthetic mouse events. Test apps only: real apps resize more slowly. Plan: `docs/window-groups.md`.

| Check | Result |
|---|---|
| AX resize, 20 times | call 3 ms median; new size in the window server after 16 ms median, 24 ms worst |
| AX move at 60 Hz, 60 steps | 0.9 ms median, 2.6 ms worst |
| Both apps hidden, then shown as a pair (12 runs) | both on screen within 50 ms; focus on the intended window 12/12, in either order |
| Partner unhidden after the other app was already frontmost (as after ⌘Tab) | on screen in 21 ms; focus stayed 6/6 |
| Same-app partner un-minimized | on screen in 36 ms, but it **took the focus 4/4**. Setting `AXMain` on the other window gets it back 4/4 |
| Another app's title-bar drag, seen by a global mouse monitor | 60 of 60 drag events and the release; only 6 AX "moved" notices |
| Dragged window resized mid-drag | keeps the new size and keeps following the pointer |
| Dragged window's app hidden mid-drag | the remaining 30 drag events and the release still arrive |
| Drag starting in our non-activating panel | all events arrive, 25 of 30 of them outside the panel; the front app doesn't change |
| Minimum width found by asking for 600 pt and reading back (window minimum 800; `minwidth` mode) | read back 800 while visible (23 ms), app hidden (10 ms) and minimized (4 ms); the original width was restored each time. AX has no minimum-size attribute |
| `AXEnhancedUserInterface` (`enhanced` mode) | on in Cra, Claude and VS Code, off in Finder and Things. While on, AX resizes are animated and undo a move made meanwhile: Cra shrank to the left half instead of the right. Off during the resize, it lands right at once |
| Cra: move, then a resize to the size it already has | ends 2 pt short of the move; a move alone is exact |
| Close button pressed through AX (`close` mode): visible, app hidden, minimized | works in all three; the AX element is invalid (-25202) at the first check, 24–31 ms later |
| The same when the app shows a "save changes?" sheet | the press returns after 0.3–0.7 s, the element stays valid with a sheet among its children, and a hidden app unhides itself |
| The same when the app orders the window out instead of closing it | gone like a closed one, except while minimized: then nothing happens and it stays listed |
| Cra hidden, moved by a point and then resized at once | took the move, dropped the resize: it stayed half as wide and reported so. Retried 150 ms later it took the size |

Not tested: real apps' minimum widths, macOS edge tiling (off on this Mac), a minimized window's real ⌘Tab.
