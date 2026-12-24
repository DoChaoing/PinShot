#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="$PWD/dist"
if [[ "${1:-}" == "--versioned" ]]; then
    version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
    output="$output/$version"
elif [[ $# -ne 0 ]]; then
    echo "用法：$0 [--versioned]" >&2
    exit 2
fi
swift build -c release --product PinShot
bin="$(swift build -c release --show-bin-path)"
stage="$(mktemp -d "$PWD/.build/bundle.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/PinShot.app"
dest="$output/PinShot.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$stage/PinShot.iconset" "$output"
install -m 755 "$bin/PinShot" "$bundle/Contents/MacOS/PinShot"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
plutil -lint "$bundle/Contents/Info.plist"
swift Scripts/Icon.swift "$stage/PinShot.iconset"
iconutil -c icns "$stage/PinShot.iconset" -o "$bundle/Contents/Resources/PinShot.icns"
codesign --force --sign - --timestamp=none "$bundle"
codesign --verify --strict --verbose=2 "$bundle"
if [[ -e "$dest" ]]; then
    [[ "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" == local.pinshot.mac ]]
    mv "$dest" "$stage/previous.app"
fi
mv "$bundle" "$dest"
echo "已生成 $dest"
