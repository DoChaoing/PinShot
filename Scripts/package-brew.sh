#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/signing.sh

local_mode=0
adhoc=0
migrate=""
for arg in "$@"; do
    case "$arg" in
        --local) local_mode=1 ;;
        --ad-hoc) adhoc=1 ;;
        --migrate-from-0.4.0) migrate="$arg" ;;
        *) fail "用法：$0 [--local | [--ad-hoc] [--migrate-from-0.4.0]]" ;;
    esac
done
[[ "$local_mode" == 0 || ( "$adhoc" == 0 && -z "$migrate" ) ]] ||
    fail "--local 不能与发布选项同时使用。"

version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
app="$PWD/dist/$version/PinShot.app"
expected_id="$release_id"
if [[ "$local_mode" == 1 ]]; then
    app="$PWD/dist/PinShot.app"
    expected_id="$development_id"
fi
info="$app/Contents/Info.plist"
[[ -f "$info" ]] || fail "缺少 ${app}。正式构建用 ./Scripts/build.sh --versioned [--ad-hoc]，本地测试用 ./Scripts/build.sh。"
[[ "$(plutil -extract CFBundleIdentifier raw "$info")" == "$expected_id" ]] ||
    fail "应用标识不符，请重新构建。"
[[ "$(plutil -extract CFBundleShortVersionString raw "$info")" == "$version" ]]
[[ "$(plutil -extract LSMinimumSystemVersion raw "$info")" == 14.0 ]]
lipo -verify_arch arm64 "$app/Contents/MacOS/PinShot"
codesign --verify --strict "$app"

stage="$(mktemp -d "$PWD/dist/brew.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
if [[ "$expected_id" == "$release_id" ]]; then
    if [[ "$adhoc" == 1 ]]; then
        verify_ad_hoc_release "$app"
    else
        verify_release_signature "$app"
    fi
    name="PinShot-$version-arm64.zip"
    ditto -c -k --keepParent "$app" "$stage/$name"
    verify_args=()
    [[ "$adhoc" == 1 ]] && verify_args+=(--ad-hoc)
    [[ -n "$migrate" ]] && verify_args+=("$migrate")
    ./Scripts/verify-release.sh "$stage/$name" "${verify_args[@]}"
    (cd "$stage" && shasum -a 256 "$name" > "$name.sha256")
    mv "$stage/$name" "$stage/$name.sha256" "$PWD/dist/$version/"
    cat "$PWD/dist/$version/$name.sha256"
    exit 0
fi

# Homebrew clones this self-contained tap. It has no remote or project history.
tap="$PWD/dist/homebrew-pinshot"
if [[ ! -e "$tap" ]]; then
    git init -q --initial-branch=main "$tap"
    git -C "$tap" config --local pinshot.generated true
elif [[ ! -d "$tap/.git" || -L "$tap" ||
        "$(git -C "$tap" config --local --get pinshot.generated)" != true ||
        -n "$(git -C "$tap" status --porcelain)" ]]; then
    echo "目标目录不是 PinShot 生成的干净 tap，请先检查：$tap" >&2
    exit 1
fi

# Keep modes and symlinks, omit access times which change on signature checks.
(
    cd "$(dirname "$app")"
    TZ=UTC ZIPOPT= /usr/bin/zip -qryX "$stage/PinShot.zip" PinShot.app
)
sha="$(shasum -a 256 "$stage/PinShot.zip" | awk '{print $1}')"
archive="PinShot-$version-local-arm64-${sha:0:12}.zip"
cat > "$stage/pinshot.rb" <<EOF
cask "pinshot" do
  version "$version"
  sha256 "$sha"

  root = "file://#{File.dirname(__dir__)}"
  url "#{root}/$archive"
  name "PinShot"
  desc "菜单栏截图、贴图与图片编辑工具"
  homepage "#{root}/README.md"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "PinShot.app"
end
EOF

mkdir -p "$tap/Casks"
git -C "$tap" rm -q --ignore-unmatch -- 'PinShot-*-arm64-*.zip'
mv "$stage/PinShot.zip" "$tap/$archive"
mv "$stage/pinshot.rb" "$tap/Casks/pinshot.rb"
cat > "$tap/README.md" <<'EOF'
# PinShot 本地安装源

适用于 Apple Silicon、macOS 14 及以上。安装包在此目录内，Homebrew 会核对 SHA-256。

在源目录中执行 `brew tap local/pinshot "$PWD"`，再用 `brew install --cask local/pinshot/pinshot` 安装。
开发版使用独立的应用标识。它和正式版使用相同的安装路径，请勿同时安装。

先保存贴图并退出 PinShot，再用 `brew uninstall --cask pinshot` 卸载，`brew untap local/pinshot` 移除安装源。
EOF
git -C "$tap" add -- Casks/pinshot.rb README.md "$archive"
if ! git -C "$tap" diff --cached --quiet; then
    git -C "$tap" -c user.name=PinShot -c user.email=build@pinshot.invalid \
        commit -q --no-gpg-sign -m "PinShot $version ($archive)"
fi
echo "本地安装源已生成。首次安装："
echo "brew tap local/pinshot \"$tap\" && brew install --cask local/pinshot/pinshot"
