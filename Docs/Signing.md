# 签名和升级校验

macOS 通过代码的指定要求（Designated Requirement，DR）识别已授权的应用。临时签名的 DR 依赖当前构建的 `cdhash`，升级后容易失效。正式版使用固定应用标识 `local.pinshot.mac` 和同一 Apple 开发团队的 Developer ID Application 签名。续签证书时可以更换证书指纹，前提是新旧版本仍能通过双向检查。详见 [Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)。

## 构建

1. 在 `Resources/Info.plist` 递增版本号和构建号。使用 Apple Silicon 构建当前的 arm64 包。
2. 用 `security find-identity -v -p codesigning` 确认钥匙串中有目标团队的 **Developer ID Application** 证书及私钥。仅将该条目的 40 位指纹传给脚本。私钥留在钥匙串，不要提交证书备份或口令。
3. 运行：

```sh
./Scripts/check-signing.sh
swift run -c release PinShotChecks
PINSHOT_SIGN_IDENTITY='替换为证书指纹' ./Scripts/build.sh --versioned
```

正式构建启用强化运行时和安全时间戳。缺失证书、证书类型不符、签名失败或应用标识改变都会中止构建。开发版只能用 `./Scripts/package-brew.sh --local` 创建本地安装源。

## 公证与打包

公开分发前请按 [Apple 公证说明](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) 配置 `notarytool` 的钥匙串凭据。以下命令中的 `PinShot` 是已配置的凭据名称。**仅 `notarytool submit` 会把待公证的安装包提交给 Apple**，请确认返回 `Accepted` 后再继续。公证处理首次启动的信任检查；跨版本录屏权限取决于签名身份。

```sh
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
app="dist/$version/PinShot.app"
ditto -c -k --keepParent "$app" "dist/$version/for-notarization.zip"
xcrun notarytool submit "dist/$version/for-notarization.zip" --keychain-profile PinShot --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
```

首次从公开版 **0.4.0** 迁移时运行 `./Scripts/package-brew.sh --migrate-from-0.4.0`。该选项只接受已知 SHA-256 的原始 0.4.0 安装包作为上一版，新版仍须通过全部正式签名检查。发布说明应提醒用户首次升级可能需要重新授权录屏，并链接到[授权说明](../README.md#启动与授权)。

后续版本运行：

```sh
./Scripts/package-brew.sh
```

脚本通过已登录的 `gh` 查询 `DoChaoing/PinShot` 最新公开 Release，用 GitHub 返回的 SHA-256 核对上一版 ZIP，优先读取 `dist/上一版本/`，缺失时下载。脚本解压新旧归档，用 `codesign --verify --strict -R` 在两个方向验证 DR。查询失败、归档不匹配、版本未递增、签名不兼容或重复使用迁移选项均会停止打包。

校验成功后，在 `dist/版本号/` 生成 `PinShot-版本号-arm64.zip` 和对应 `.sha256`。只上传这两个文件，使用同一哈希更新公开 Homebrew Cask。脚本不自动发布、安装、上传公证或修改隐私权限。上传前如更换归档，需重新打包；可用 `./Scripts/verify-release.sh 安装包.zip` 单独复核（首次迁移时追加相同选项）。

## 临时签名发布

没有 Apple Developer Program 会员或 Developer ID Application 证书时，可以显式选择临时签名（ad hoc）发布：

```sh
./Scripts/build.sh --versioned --ad-hoc
./Scripts/package-brew.sh --ad-hoc
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
./Scripts/verify-release.sh "dist/$version/PinShot-$version-arm64.zip" --ad-hoc
```

临时签名发布仍使用正式应用标识 `local.pinshot.mac`，校验版本顺序、上一公开版归档的 SHA-256 和签名、最终 ZIP 应用标识与 `arm64` 架构，不做 Apple 公证，也不要求 Developer ID。发布说明必须提示用户：临时签名指纹随构建变化，升级后可能需要重新授权录屏。`--migrate-from-0.4.0` 仅用于上一公开版为 0.4.0 时的首次迁移。未加 `--ad-hoc` 时，临时签名包仍会被拒绝。

## 实机验证

`./Scripts/check-signing.sh` 使用系统自带应用的签名和临时测试包离线检查发布规则。它不申请录屏权限。首次迁移完成后，在独立测试环境中给正式签名版授权，退出后升级到下一正式签名版，点击「设置与使用帮助 → 录屏权限…」并手动试截。双向签名校验通过表示签名身份兼容，系统策略仍可能要求用户确认。
