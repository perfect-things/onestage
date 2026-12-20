<img src="Resources/preview/onestage-light.png" alt="OneStage icon" width="128">

# OneStage

A macOS window manager: one active window fills the screen's content area, and every other
window waits as a thumbnail in a glass sidebar. Click a tile to swap.

macOS 27.3+, Apple Silicon. Stage Manager must be off.

## Install

```sh
brew install --cask perfect-things/tap/onestage
```

Or grab the `.dmg` from [Releases](https://github.com/perfect-things/onestage/releases).
OneStage is self-signed, not notarized: the first launch of a downloaded copy needs
**System Settings › Privacy & Security › Open Anyway** (Homebrew installs skip this).

## Command palette

Press ⌃⌥P (or choose Command Palette… in the menu-bar menu) to search your windows and OneStage's commands; Enter runs
the selected one. Every command can also have its own shortcut in Settings › Shortcuts.

## Command line

The app's binary is also a command-line tool for scripts, Shortcuts and other apps. Homebrew puts it on
your `PATH` as `onestage`; with the `.dmg`, link it once:

```sh
sudo ln -sf /Applications/OneStage.app/Contents/MacOS/OneStage /usr/local/bin/onestage
```

```sh
onestage list                 # every window and group: id, * if active, group's windows, app, title
onestage activate 1234        # show a window (with its group)
onestage group 1234 5678      # side by side, the first on the left
onestage find mail --json     # the best match, as JSON
onestage help                 # all commands
```

It talks to the running app over a socket in `~/Library/Application Support/OneStage/`, one JSON line each way:
`{"command": "activate", "args": ["1234"]}`. See [docs/cli.md](docs/cli.md).

## Build

```sh
scripts/make-signing-identity.sh   # once: stable local signing, so permissions survive rebuilds
scripts/build.sh
open OneStage.app
```

On first launch OneStage asks for two permissions:
- **Control other apps:** System Settings › Privacy & Security › System & App Protection
  Override › add OneStage › Bypass System Protections.
- **Screen Recording:** for thumbnails.

Then relaunch it from its window.

## License

[GPL-3.0-or-later](LICENSE)
