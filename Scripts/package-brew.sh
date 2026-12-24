#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
app="$PWD/dist/$version/PinShot.app"
info="$app/Contents/Info.plist"
if [[ ! -f "$info" ]]; then
    echo "请先运行 ./Scripts/build.sh --versioned 生成 $app" >&2
    exit 1
fi
[[ "$(plutil -extract CFBundleIdentifier raw "$info")" == local.pinshot.mac ]]
[[ "$(plutil -extract CFBundleShortVersionString raw "$info")" == "$version" ]]
[[ "$(plutil -extract LSMinimumSystemVersion raw "$info")" == 14.0 ]]
lipo -verify_arch arm64 "$app/Contents/MacOS/PinShot"
codesign --verify --strict "$app"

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

stage="$(mktemp -d "$PWD/dist/brew.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
# Keep modes and symlinks, omit access times which change on signature checks.
(
    cd "$(dirname "$app")"
    TZ=UTC ZIPOPT= /usr/bin/zip -qryX "$stage/PinShot.zip" PinShot.app
)
sha="$(shasum -a 256 "$stage/PinShot.zip" | awk '{print $1}')"
release="$PWD/dist/$version/PinShot-$version-arm64.zip"
cp "$stage/PinShot.zip" "$release"
echo "$sha  $release"
archive="PinShot-$version-arm64-${sha:0:12}.zip"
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
该版本使用本地临时签名，未经 Apple 公证。首次启动时 macOS 可能要求确认。

先保存贴图并退出 PinShot，再用 `brew uninstall --cask pinshot` 卸载，`brew untap local/pinshot` 移除安装源。
EOF
git -C "$tap" add -- Casks/pinshot.rb README.md "$archive"
if ! git -C "$tap" diff --cached --quiet; then
    git -C "$tap" -c user.name=PinShot -c user.email=build@pinshot.invalid \
        commit -q --no-gpg-sign -m "PinShot $version ($archive)"
fi
echo "本地安装源已生成。首次安装："
echo "brew tap local/pinshot \"$tap\" && brew install --cask local/pinshot/pinshot"
