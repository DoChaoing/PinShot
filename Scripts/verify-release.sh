#!/bin/bash
# Inspect the actual ZIP, including when run again before uploading a release.
set -euo pipefail
archive="${1:-}"
[[ -f "$archive" ]] || { echo "用法：$0 安装包.zip [--self-signed] [--migrate-from-0.6.1]" >&2; exit 2; }
shift
[[ "$archive" == /* ]] || archive="$PWD/$archive"
cd "$(dirname "$0")/.."
source Scripts/signing.sh
parse_release_options "$@"
stage="$(mktemp -d "${TMPDIR:-/tmp}/pinshot-release.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto -x -k "$archive" "$stage/new"
candidate="$stage/new/PinShot.app"
verify_release_signature "$candidate" "$signing_mode"
info="$candidate/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$info")"
[[ "$version" == "$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)" ]] ||
    fail "归档版本与项目版本不符。"
lipo -verify_arch arm64 "$candidate/Contents/MacOS/PinShot"

# A local copy in /Applications could be old, modified, or a test build. Use
# GitHub's current release and asset digest even if the ZIP is already cached.
release="$(gh api repos/DoChaoing/PinShot/releases/latest --jq '
    .tag_name[1:] as $v | .assets[] |
    select(.name == ("PinShot-" + $v + "-arm64.zip")) | [$v, .digest] | @tsv
')" || fail "无法查询 GitHub 上的当前公开版，已停止打包。"
read -r previous digest <<< "$release"
[[ "$release" != *$'\n'* && "$digest" =~ ^sha256:[a-f0-9]{64}$ ]] ||
    fail "未找到唯一的公开安装包及 SHA-256。"
check_version_order "$previous" "$version"
check_migration "$previous" "${digest#sha256:}" "$migration"
name="PinShot-$previous-arm64.zip"
baseline="$PWD/dist/$previous/$name"
if [[ ! -f "$baseline" ]]; then
    baseline="$stage/previous.zip"
    curl -fsSL --proto '=https' --max-time 90 -o "$baseline" \
        "https://github.com/DoChaoing/PinShot/releases/download/v$previous/$name"
fi
[[ "$(shasum -a 256 "$baseline" | awk '{print $1}')" == "${digest#sha256:}" ]] ||
    fail "上一版归档校验失败：$baseline"
ditto -x -k "$baseline" "$stage/old"
old="$stage/old/PinShot.app"
[[ "$(plutil -extract CFBundleShortVersionString raw "$old/Contents/Info.plist")" == "$previous" ]] ||
    fail "上一版安装包版本与 GitHub 标签不符。"
if [[ "$previous" == 0.6.1 ]]; then
    codesign --verify --strict "$old"
    echo "已确认 $previous → $version 首次签名迁移。请提示用户升级后可能需要重新授权录屏。"
else
    verify_release_signature "$old" "$signing_mode"
    verify_continuity "$old" "$candidate"
    echo "已验证 $previous 与 $version 双向满足对方的签名要求。"
fi
