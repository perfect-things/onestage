# CLAUDE.md

OneWindow: a macOS window manager in the spirit of Stage Manager. One active window fills a
configurable content area; every other window is a tile in a glass sidebar. Spec: `specs.md`.
Spike results and the decisions they led to: `spikes/FINDINGS.md`. Read its TL;DR and
"Decisions" before changing how windows are hidden, captured or permissioned.

## Build & run

```sh
scripts/build.sh          # swift build -c release + assemble + vtool SDK stamp + sign OneWindow.app
open OneWindow.app        # or: just run
swift test                # unit tests (OneWindowCoreTests, Swift Testing)
```

- Signing: `build.sh` signs with the self-signed "OneWindow Development" identity
  (`scripts/make-signing-identity.sh`, once) so TCC grants survive rebuilds. Ad-hoc builds lose them.
- `vtool -set-build-version` rewrites the SDK stamp: SwiftPM writes the deployment target there,
  and AppKit would then skip macOS 27 behaviour (Liquid Glass controls).
- Deployment target is macOS 27.3. The per-app AX trust API
  (`kAXTrustedCheckOptionTargetBundleIdentifier`) starts there.
- `spikes/` is a standalone test harness (its own `build.sh`), not part of the package.

## Architecture (`Sources/OneWindowCore`)

- `App/AppController`: menu-bar item, runs the launch gates, then starts `WindowManager`.
- `Gates/`: Stage Manager must be off (OneWindow refuses to run otherwise). Permissions:
  control of other apps (27.3 "System & App Protection Override", **no system prompt**: the
  user adds the app in Settings) and Screen Recording. New grants only reach a fresh process,
  so the gate offers a relaunch.
- `App/WindowManager`: the orchestrator. Every managed window is moved into the content area.
  The active one is raised on top; inactive ones stay covered behind it and **may go stale**
  (accepted, no off-screen tricks). A fixed-size active window gets `BackdropPanel` ordered
  directly below it. `SidebarPanel` floats above everything.
- `Windows/WindowTracker`: AX enumeration of standard, non-minimized windows on the current
  Space, plus AX observers and NSWorkspace events. Windows are keyed by `CGWindowID` via the
  private `_AXUIElementGetWindow` (same as Wicher), with a frame-match fallback.
- `Capture/ThumbnailService`: default mode takes a still on deactivation and about 0.6 s after
  activation, and refreshes once on hover. A covered window can come back black (Safari video):
  `FrameCheck` rejects near-black frames only. Live modes run one `SCStream` per visible tile.
- `Layout/LayoutEngine`: pure geometry in AX coordinates (top-left origin). Unit-tested.
- `Settings/`: `Settings` (Codable, decoded per field so new keys never reset old ones),
  `SettingsStore` (UserDefaults), and the SwiftUI Settings window.

Not done yet (TODOs in code): slide animation, drag-to-reorder, Dock badges (reuse Wicher's
`DockBadges`), other Spaces, a "turn Stage Manager off for me" button (unverified whether
writing the pref takes effect), multiple displays.

Reference implementation for window enumeration, Spaces and badges: `~/Projects/wicher`.
