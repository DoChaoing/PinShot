#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/signing.sh
identity="${PINSHOT_SIGN_IDENTITY:-}"
mode=development
adhoc=0
output="$PWD/dist"
if [[ $# -eq 0 ]]; then
    :
elif [[ $# -eq 1 && "$1" == "--versioned" ]]; then
    mode=release
    version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
    output="$output/$version"
elif [[ $# -eq 2 && "$1" == "--versioned" && "$2" == "--ad-hoc" ]]; then
    mode=release
    adhoc=1
    version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
    output="$output/$version"
else
    echo "用法：$0 [--versioned [--ad-hoc]]" >&2
    exit 2
fi
if [[ "$adhoc" == 1 ]]; then
    [[ -z "$identity" ]] || fail "--ad-hoc 临时签名发布不能同时指定 PINSHOT_SIGN_IDENTITY。"
else
    check_identity "$identity" "$mode"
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
if [[ "$mode" == development ]]; then
    # Development builds have their own privacy grants, preferences and login item.
    plutil -replace CFBundleIdentifier -string "$development_id" "$bundle/Contents/Info.plist"
    plutil -replace CFBundleDisplayName -string "PinShot 开发版" "$bundle/Contents/Info.plist"
fi
plutil -lint "$bundle/Contents/Info.plist"
swift Scripts/Icon.swift "$stage/PinShot.iconset"
iconutil -c icns "$stage/PinShot.iconset" -o "$bundle/Contents/Resources/PinShot.icns"
if [[ "$mode" == release && "$adhoc" == 0 ]]; then
    codesign --force --options runtime --timestamp --sign "$identity" "$bundle"
    verify_release_signature "$bundle"
elif [[ "$mode" == release ]]; then
    codesign --force --sign - --timestamp=none "$bundle"
    verify_ad_hoc_release "$bundle"
else
    codesign --force --sign "${identity:--}" --timestamp=none "$bundle"
fi
codesign --verify --strict --verbose=2 "$bundle"
if [[ -e "$dest" ]]; then
    existing="$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")"
    [[ "$existing" == "$release_id" || "$existing" == "$development_id" ]]
    mv "$dest" "$stage/previous.app"
fi
mv "$bundle" "$dest"
echo "已生成 $dest"
