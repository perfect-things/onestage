# OneWindow

A macOS window manager: one active window fills the screen's content area, and every other
window waits as a thumbnail in a glass sidebar. Click a tile to swap.

macOS 27.3+, Apple Silicon. Stage Manager must be off.

## Build

```sh
scripts/make-signing-identity.sh   # once: stable local signing, so permissions survive rebuilds
scripts/build.sh
open OneWindow.app
```

On first launch OneWindow asks for two permissions:
- **Control other apps:** System Settings › Privacy & Security › System & App Protection
  Override › add OneWindow › Bypass System Protections.
- **Screen Recording:** for thumbnails.

Then relaunch it from its window.
