#!/usr/bin/env bash
#
# Builds OneStage and assembles OneStage.app around the SwiftPM-produced binary.
# Run from anywhere: scripts/build.sh

set -euo pipefail
cd "$(dirname "$0")/.."

APP="OneStage.app"
CONFIG="${CONFIG:-release}"

echo "▸ Compiling (swift build -c $CONFIG)…"
swift build -c "$CONFIG"
BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/OneStage"
[[ -x "$BIN_PATH" ]] || { echo "✗ Build product not found at $BIN_PATH" >&2; exit 1; }

echo "▸ Assembling ${APP}…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_PATH" "$APP/Contents/MacOS/OneStage"
cp Info.plist "$APP/Contents/Info.plist"
# SwiftPM stamps the binary with the deployment target as its SDK version, so AppKit would
# treat OneStage as built against an older SDK and skip macOS 27 behaviours (Liquid Glass
# controls among them). Record the SDK it was really built against.
SDK_VERSION="$(xcrun --show-sdk-version)"
MIN_OS="$(otool -l "$APP/Contents/MacOS/OneStage" | awk '/LC_BUILD_VERSION/{f=1} f&&/minos/{print $2; exit}')"
vtool -set-build-version macos "$MIN_OS" "$SDK_VERSION" -replace -output "$APP/Contents/MacOS/OneStage" "$APP/Contents/MacOS/OneStage"
# Icon: prebuilt by scripts/make-icon.sh from Resources/OneStage.icon (needs Xcode).
cp Resources/Assets.car "$APP/Contents/Resources/"

# Sign with a stable identity when one exists, so TCC grants (control + Screen Recording)
# survive rebuilds (see scripts/make-signing-identity.sh). Ad-hoc signatures change the
# cdhash on every build and macOS drops the grants.
IDENTITY="${ONESTAGE_SIGN_IDENTITY:-OneStage Development}"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  echo "▸ Code signing with \"$IDENTITY\"…"
  codesign --force --sign "$IDENTITY" "$APP"
else
  echo "▸ Ad-hoc code signing (run scripts/make-signing-identity.sh for a stable identity)…"
  codesign --force --sign - "$APP"
fi
echo "✓ Built $PWD/$APP"
