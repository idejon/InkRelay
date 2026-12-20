#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release "$@"
product="$(swift build -c release --show-bin-path "$@")/InkRelay"

# iCloud Drive can add Finder metadata while codesign is reading the
# bundle. Assemble and sign in a private temporary directory instead.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
bundle="$scratch/InkRelay.app"
icons="$scratch/InkRelay.iconset"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$icons"
install -m 755 "$product" "$bundle/Contents/MacOS/InkRelay"
cp -X scripts/Info.plist "$bundle/Contents/"
cp -X LICENSE NOTICE "$bundle/Contents/Resources/"
swift -module-cache-path "$PWD/.build/icons-cache" scripts/Icon.swift "$icons" "$bundle/Contents/Resources/InkRelay.icns"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"

output=.build/InkRelay.app
if [[ -L .build || -L "$output" ]]; then
    echo "Refusing to build through a symlink." >&2
    exit 1
fi
if [[ -e "$output" ]]; then
    if [[ $(plutil -extract CFBundleIdentifier raw "$output/Contents/Info.plist") != io.github.idejon.InkRelay ]] ||
        ! codesign --verify "$output"; then
        echo "Unexpected build path. Check $output." >&2
        exit 1
    fi
    # Replacing the entire bundle prevents stale resources on repeat builds.
    mv "$output" "$scratch/previous"
fi
mv "$bundle" "$output"
# After moving, verify the signed contents even if Finder tagged the folder.
codesign --verify "$output"
echo "Built $output"
