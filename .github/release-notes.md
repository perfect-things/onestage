## Install

```sh
brew install --cask perfect-things/tap/onestage
```

Or download `OneStage-*.dmg` below and drag OneStage to Applications. OneStage is self-signed, not
notarized, so macOS blocks the first launch of a downloaded copy: open it once, then allow it
in **System Settings → Privacy & Security → Open Anyway** (or run
`xattr -dr com.apple.quarantine /Applications/OneStage.app`). The Homebrew install does this for you.

Apple Silicon, macOS 27.3 or later. Stage Manager must be off. OneStage asks for two permissions on
first launch, under **System Settings → Privacy & Security**: **System & App Protection Override**
(add OneStage, then Bypass System Protections) and **Screen Recording**.
