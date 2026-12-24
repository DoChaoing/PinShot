#!/bin/bash
# Offline regression checks. No certificates, keychain writes, app launches or TCC requests.
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/signing.sh
stage="$(mktemp -d "${TMPDIR:-/tmp}/pinshot-signing.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

reject() {
    local message="$1"
    shift
    if ( "$@" ) > "$stage/result" 2>&1; then
        fail "误接受了应当拒绝的情形：$*"
    fi
    grep -Fq "$message" "$stage/result" || {
        cat "$stage/result" >&2
        fail "没有按预期拒绝：$*"
    }
}

check_identity "" development
reject "禁止临时签名" env -u PINSHOT_SIGN_IDENTITY ./Scripts/build.sh --versioned
reject "禁止临时签名" env PINSHOT_SIGN_IDENTITY=- ./Scripts/build.sh --versioned
reject "用法" env -u PINSHOT_SIGN_IDENTITY ./Scripts/build.sh --ad-hoc
reject "不能同时指定" env PINSHOT_SIGN_IDENTITY=0000000000000000000000000000000000000000 \
    ./Scripts/build.sh --versioned --ad-hoc
check_version_order 0.9.9 0.10.0
reject "必须高于" check_version_order 0.4.0 0.4.0
reject "必须高于" check_version_order 1.0.0 0.99.99
reject "三段数字" check_version_order "" 0.5.0

sha=4a15b3c19bc5c3d60bc43c9e7912fb722197b532b4897c31b3d414d4790610e7
check_migration 0.4.0 "$sha" --migrate-from-0.4.0
reject "需明确传入" check_migration 0.4.0 "$sha" ""
reject "SHA-256 不匹配" check_migration 0.4.0 invalid --migrate-from-0.4.0
reject "不能使用" check_migration 0.5.0 "$sha" --migrate-from-0.4.0
check_migration 0.5.0 "$sha" ""

# Let macOS evaluate genuine designated requirements, without signing a test certificate.
calculator=/System/Applications/Calculator.app
verify_continuity "$calculator" "$calculator"
reject "新版不满足" verify_continuity "$calculator" /System/Applications/TextEdit.app

# Test the package entry point, including the migration flag, in an isolated project.
mkdir "$stage/Scripts"
cp Scripts/*.sh "$stage/Scripts/"
cp -R Resources "$stage/"
cd "$stage"
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
app="dist/$version/PinShot.app"
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$app/Contents/"
echo 'print("signing test")' > test.swift
swiftc -target arm64-apple-macos14 test.swift -o "$app/Contents/MacOS/PinShot"
codesign --force --sign - --timestamp=none "$app" 2>/dev/null
verify_ad_hoc_release "$app"
reject "拒绝发布临时签名" ./Scripts/package-brew.sh
reject "拒绝发布临时签名" ./Scripts/package-brew.sh --migrate-from-0.4.0
reject "不能与发布选项同时使用" ./Scripts/package-brew.sh --local --ad-hoc
[[ ! -e "dist/$version/PinShot-$version-arm64.zip" ]] || fail "输出了不合规的发布包。"

plutil -replace CFBundleIdentifier -string "$development_id" "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app" 2>/dev/null
reject "正式版必须保留应用标识" verify_ad_hoc_release "$app"
reject "应用标识不符" ./Scripts/package-brew.sh
mv "$app" dist/PinShot.app
./Scripts/package-brew.sh --local >/dev/null
reject "正式版必须保留应用标识" ./Scripts/verify-release.sh dist/homebrew-pinshot/*-local-arm64-*.zip
echo "PinShot 签名检查通过：开发版隔离、临时签名拦截与显式发布、首次迁移、版本顺序和双向签名校验。"
