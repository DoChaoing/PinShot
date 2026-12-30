# 签名和升级校验

macOS 通过代码的指定要求（Designated Requirement，DR）识别已授权的应用。0.6.1 的临时签名只认这次构建的 `cdhash`。切换到固定自签名后，`codesign` 默认生成的 DR 同时要求应用标识 `local.pinshot.mac` 和同一张证书。这样，即使二进制内容变化，系统仍有依据识别同一个应用。详见 [Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)。

## 固定自签名发布

发布用的 `PinShot Release Signing` 证书及其私钥保存在维护者的登录钥匙串中，证书有效期至 2036-12-27（UTC）。`Scripts/signing.sh` 只保存公开指纹：`codesign` 用 40 位指纹选择身份，打包时另行核对签名中证书的 SHA-256。请妥善保管原有签名身份，换机前做好加密备份，不要将私钥、备份或口令放入仓库。重新创建同名证书会改变签名身份。

自签名没有 Apple 公证，首次打开仍可能受到 Gatekeeper 拦截。用户无需安装证书或修改系统信任设置。维护者可用 `security find-identity -p codesigning` 查找证书；未添加信任的自签名证书可能显示 `CSSMERR_TP_NOT_TRUSTED`，因此只查询有效受信身份的 `-v` 选项会漏掉它。

在 `Resources/Info.plist` 递增版本号和构建号，在 Apple Silicon 上执行：

```sh
./Scripts/check-signing.sh
./Scripts/build.sh
swift Scripts/Smoke.swift
swift Scripts/CheckUpgrade.swift ffe3f91de5da641ff86fb9726f84b404796f227d
swift run -c release PinShotChecks
./Scripts/build.sh --versioned --self-signed
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
archive="dist/$version/PinShot-$version-arm64.zip"
```

`CheckUpgrade.swift` 只在 `dist/Development.noindex` 的临时目录中签名、启动和替换开发版副本。它模拟安装路径暂时消失、降级、签名不符以及同一签名下的构建号递增，核对旧进程退出并且新版以菜单栏模式运行。运行中的正式版不参与测试。

**仅当最新公开版为 0.6.1**，使用以下命令打包和复核。脚本只接受已知 SHA-256 的原始 0.6.1 归档作为迁移起点。发布说明中应提醒用户首次升级可能需要[重新授权录屏](../README.md#启动与授权)。

```sh
./Scripts/package-brew.sh --self-signed --migrate-from-0.6.1
./Scripts/verify-release.sh "$archive" --self-signed --migrate-from-0.6.1
```

**后续固定签名版本**使用以下命令。脚本会拒绝再次使用迁移选项。

```sh
./Scripts/package-brew.sh --self-signed
./Scripts/verify-release.sh "$archive" --self-signed
```

`--self-signed` 启用强化运行时，缺少原证书或私钥时停止构建。`--ad-hoc` 已停用。日常开发用 `./Scripts/build.sh`，使用独立标识 `local.pinshot.mac.dev`；开发版只能用 `./Scripts/package-brew.sh --local` 创建本地安装源。

## 上传前检查

脚本通过已登录的 `gh` 查询 `DoChaoing/PinShot` 最新公开 Release，用 GitHub 返回的 SHA-256 核对上一版 ZIP，优先读取 `dist/上一版本/`，缺失时下载。首次迁移后，每次都解压新旧归档，用 `codesign --verify --strict -R` 双向验证 DR。查询失败、归档不匹配、版本未递增或签名不兼容都会停止打包。

未压缩的发布应用放在 `dist/Release.noindex/版本号/PinShot.app`，避免 Spotlight 显示重复图标。校验成功后，只上传 `dist/版本号/` 下的 ZIP 和 `.sha256`，用同一哈希更新公开 Homebrew Cask。打包脚本不自动发布、安装、提交公证或修改隐私权限。

## Developer ID 与公证

不带 `--self-signed` 的发布命令要求 **Developer ID Application** 证书、强化运行时和安全时间戳。此模式用于同一 Apple 开发团队持续签名的版本。固定自签名版和 Developer ID 版的签名要求不同，切换前需单独规划迁移，不能复用 0.6.1 的迁移选项。

使用 `security find-identity -v -p codesigning` 确认签名身份。按 [Apple 公证说明](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) 配置 `notarytool` 的钥匙串凭据。以下命令中的 `PinShot` 是已配置的凭据名称。**`notarytool submit` 会将待公证的安装包上传到 Apple**，确认返回 `Accepted` 后再继续。

```sh
PINSHOT_SIGN_IDENTITY='替换为证书指纹' ./Scripts/build.sh --versioned
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
app="dist/Release.noindex/$version/PinShot.app"
ditto -c -k --keepParent "$app" "dist/Release.noindex/$version/for-notarization.zip"
xcrun notarytool submit "dist/Release.noindex/$version/for-notarization.zip" --keychain-profile PinShot --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
./Scripts/package-brew.sh
```

## 实机验证

`./Scripts/check-signing.sh` 使用系统自带应用的签名和临时测试包离线检查发布规则。它不申请录屏权限。首次迁移完成后，在独立测试环境中给正式签名版授权，退出后升级到下一正式签名版，点击「设置与使用帮助 → 录屏权限…」并手动试截。双向签名校验通过表示签名身份兼容，系统策略仍可能要求用户确认。
