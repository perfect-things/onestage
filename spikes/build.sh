#!/bin/zsh
# Builds OneWindowSpike.app and Ticker.app into spikes/build, ad-hoc signed.
# Signs with the stable "OneWindow Development" identity (scripts/make-signing-identity.sh) so TCC grants survive rebuilds.
set -euo pipefail
cd "${0:A:h}"
mkdir -p build

bundle() { # name exe bundleid srcdir uielement
  local app="build/$1.app"
  rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
  swiftc -O -swift-version 5 -target arm64-apple-macosx27.3 "$4/main.swift" -o "$app/Contents/MacOS/$2"
  cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$3</string>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundleExecutable</key><string>$2</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>27.3</string>
  <key>LSUIElement</key><$5/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
EOF
  local id="${ONEWINDOW_SIGN_IDENTITY:-OneWindow Development}"
  if security find-certificate -c "$id" >/dev/null 2>&1; then codesign --force --sign "$id" "$app"
  else echo "ad-hoc signing (run scripts/make-signing-identity.sh)"; codesign --force --sign - "$app"; fi
}

bundle OneWindowSpike OneWindowSpike com.onewindow.spike1 spike true
bundle Ticker Ticker com.onewindow.ticker ticker false
echo "built: $(ls build)"
