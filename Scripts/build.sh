#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/signing.sh
identity="${PINSHOT_SIGN_IDENTITY:-}"
if [[ $# -eq 0 ]]; then
    mode=development
    output="$PWD/$development_dir"
elif [[ "$1" == "--versioned" && $# -le 2 ]]; then
    case "${2:-}" in
        "") mode=developer-id ;;
        --self-signed)
            mode=self-signed
            identity="${identity:-$self_signed_identity}" ;;
        --ad-hoc) fail "已停用临时签名发布，请使用 --versioned --self-signed。" ;;
        *) fail "用法：$0 [--versioned [--self-signed]]" ;;
    esac
    version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
    output="$PWD/$release_dir/$version"
else
    echo "用法：$0 [--versioned [--self-signed]]" >&2
    exit 2
fi
check_identity "$identity" "$mode"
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
if [[ "$mode" == development ]]; then
    codesign --force --sign "${identity:--}" --timestamp=none "$bundle"
else
    timestamp=--timestamp
    if [[ "$mode" == self-signed ]]; then timestamp=--timestamp=none; fi
    codesign --force --options runtime "$timestamp" --sign "$identity" "$bundle"
    verify_release_signature "$bundle" "$mode"
fi
codesign --verify --strict --verbose=2 "$bundle"
if [[ -e "$dest" ]]; then
    existing="$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")"
    [[ "$existing" == "$release_id" || "$existing" == "$development_id" ]]
    mv "$dest" "$stage/previous.app"
fi
mv "$bundle" "$dest"
echo "已生成 $dest"
