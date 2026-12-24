#!/bin/bash
# Builds build/RefBoard.app for Apple silicon and Intel Macs.
# Usage: ./build.sh [--install] [--dmg]   (--install copies it to ~/Applications, --dmg also makes build/RefBoard-macOS.dmg)
set -euo pipefail
cd "$(dirname "$0")"
APP=build/RefBoard.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
pids=()
for arch in arm64 x86_64; do
  swiftc -O -wmo -swift-version 5 -target "$arch-apple-macos13.0" Sources/*.swift -o "build/RefBoard-$arch" & pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done
lipo -create build/RefBoard-arm64 build/RefBoard-x86_64 -output "$APP/Contents/MacOS/RefBoard"
rm build/RefBoard-arm64 build/RefBoard-x86_64
cp Icon.icns "$APP/Contents/Resources/"
cp Info.plist "$APP/Contents/"
codesign --force --sign - "$APP" 2>/dev/null
codesign --verify --strict "$APP"
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
echo "Built $APP ($(du -sh "$APP" | cut -f1))"
for arg in "$@"; do
  case "$arg" in
    --install)
      mkdir -p ~/Applications && rm -rf ~/Applications/RefBoard.app && cp -R "$APP" ~/Applications/
      "$LSREG" -f ~/Applications/RefBoard.app   # refresh the .refb type (it's a package since format v2)
      echo "Installed to ~/Applications/RefBoard.app" ;;
    --dmg)
      STAGE=$(mktemp -d)
      cp -R "$APP" "$STAGE/" && ln -s /Applications "$STAGE/Applications"
      hdiutil create -quiet -ov -volname RefBoard -srcfolder "$STAGE" -format UDZO build/RefBoard-macOS.dmg
      rm -rf "$STAGE"
      echo "Built build/RefBoard-macOS.dmg ($(du -h build/RefBoard-macOS.dmg | cut -f1))" ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done
