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
reject "用法" ./Scripts/build.sh --self-signed
reject "已停用临时签名" ./Scripts/build.sh --versioned --ad-hoc
reject "不能更换签名身份" env PINSHOT_SIGN_IDENTITY=0000000000000000000000000000000000000000 \
    ./Scripts/build.sh --versioned --self-signed
(
    # Exercise missing and matching identities without reading a real keychain.
    security() { echo '0 identities found'; }
    reject "找不到 PinShot 固定签名证书和私钥" check_identity "$self_signed_identity" self-signed
    security() { echo "  1) $self_signed_identity \"PinShot Release Signing\" (CSSMERR_TP_NOT_TRUSTED)"; }
    check_identity "$self_signed_identity" self-signed
    reject "未找到匹配的有效 Developer ID" check_identity "$self_signed_identity" developer-id
)
reject "已停用临时签名" ./Scripts/package-brew.sh --ad-hoc
reject "重复的签名选项" parse_release_options --self-signed --self-signed
reject "重复的迁移选项" parse_release_options --migrate-from-0.6.1 --migrate-from-0.6.1
reject "无效的发布选项" parse_release_options --migrate-from-0.4.0
parse_release_options --self-signed --migrate-from-0.6.1
[[ "$signing_mode" == self-signed && "$migration" == --migrate-from-0.6.1 ]]
parse_release_options
[[ "$signing_mode" == developer-id && -z "$migration" ]]
check_version_order 0.9.9 0.10.0
reject "必须高于" check_version_order 0.4.0 0.4.0
reject "必须高于" check_version_order 1.0.0 0.99.99
reject "三段数字" check_version_order "" 0.5.0

sha=80cd6b7f106bd327b8f1dda6d7d81b9d9ff3169e0c323ac4e3d13a09ad594a70
check_migration 0.6.1 "$sha" --migrate-from-0.6.1
reject "需明确传入" check_migration 0.6.1 "$sha" ""
reject "SHA-256 不匹配" check_migration 0.6.1 invalid --migrate-from-0.6.1
reject "不能使用" check_migration 0.6.2 "$sha" --migrate-from-0.6.1
check_migration 0.6.2 "$sha" ""

# Let macOS evaluate genuine designated requirements, without signing a test certificate.
calculator=/System/Applications/Calculator.app
verify_continuity "$calculator" "$calculator"
reject "新版不满足" verify_continuity "$calculator" /System/Applications/TextEdit.app
reject "SHA-256 不匹配" verify_fixed_certificate "$calculator"

# Test the package entry point, including the migration flag, in an isolated project.
mkdir "$stage/Scripts"
cp Scripts/*.sh "$stage/Scripts/"
cp -R Resources "$stage/"
cd "$stage"
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
app="$release_dir/$version/PinShot.app"
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$app/Contents/"
echo 'print("signing test")' > test.swift
swiftc -target arm64-apple-macos14 test.swift -o "$app/Contents/MacOS/PinShot"
codesign --force --sign - --timestamp=none "$app" 2>/dev/null
reject "签名要求不稳定" verify_continuity "$app" "$app"
reject "拒绝发布临时签名" ./Scripts/package-brew.sh
reject "拒绝发布临时签名" ./Scripts/package-brew.sh --self-signed --migrate-from-0.6.1
reject "不能与发布选项同时使用" ./Scripts/package-brew.sh --local --self-signed
[[ ! -e "dist/$version/PinShot-$version-arm64.zip" ]] || fail "输出了不合规的发布包。"

plutil -replace CFBundleIdentifier -string "$development_id" "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app" 2>/dev/null
reject "正式版必须保留应用标识" verify_release_signature "$app" self-signed
reject "应用标识不符" ./Scripts/package-brew.sh
mkdir -p "$development_dir"
mv "$app" "$development_dir/PinShot.app"
./Scripts/package-brew.sh --local >/dev/null
reject "正式版必须保留应用标识" ./Scripts/verify-release.sh dist/homebrew-pinshot/*-local-arm64-*.zip
echo "PinShot 签名检查通过：开发版隔离、固定证书校验、临时签名拦截、首次迁移、版本顺序和双向签名校验。"
