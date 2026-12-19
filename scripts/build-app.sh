#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release "$@"
product="$(swift build -c release --show-bin-path "$@")/InkRelay"
bundle=.build/InkRelay.app
icons=.build/InkRelay.iconset
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$icons"
install -m 755 "$product" "$bundle/Contents/MacOS/InkRelay"
cp scripts/Info.plist "$bundle/Contents/"
cp LICENSE NOTICE "$bundle/Contents/Resources/"
swift -module-cache-path "$PWD/.build/icons-cache" scripts/Icon.swift "$icons" "$bundle/Contents/Resources/InkRelay.icns"
plutil -lint "$bundle/Contents/Info.plist"
# Finder may tag a freshly generated bundle inside iCloud Drive.
if xattr -p com.apple.FinderInfo "$bundle" >/dev/null 2>&1; then
    xattr -d com.apple.FinderInfo "$bundle"
fi
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
echo "Built $bundle"
