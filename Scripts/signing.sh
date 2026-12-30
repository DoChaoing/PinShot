#!/bin/bash
# Shared by the build and the independent release archive check. Use codesign's
# default designated requirement; never replace it with a bundle-ID-only rule.
release_id=local.pinshot.mac
development_id=local.pinshot.mac.dev
# Keep unpacked build products out of Spotlight.
development_dir=dist/Development.noindex
release_dir=dist/Release.noindex

# Public fingerprints of the PinShot Release Signing certificate. codesign uses
# the 40-digit fingerprint for lookup and in its default designated requirement.
readonly self_signed_identity=ffe3f91de5da641ff86fb9726f84b404796f227d
readonly self_signed_sha256=43da83896002fe097153d41f78045c6d9b6a89a3cfec185717c49b48825ae10b

fail() {
    echo "PinShot：$*" >&2
    exit 1
}

check_identity() {
    local identity="$1" mode="$2"
    if [[ -z "$identity" && "$mode" == development ]]; then return; fi
    if [[ "$mode" == self-signed ]]; then
        [[ "$(tr '[:upper:]' '[:lower:]' <<< "$identity")" == "$self_signed_identity" ]] ||
            fail "固定签名必须使用 PinShot 的原始证书，不能更换签名身份。"
        # A self-signed certificate is not a system trust anchor. Look for the
        # exact identity without requiring (or modifying) Keychain trust settings.
        security find-identity -p codesigning |
            awk -v fingerprint="$self_signed_identity" 'tolower($2) == fingerprint { found=1 } END { exit !found }' ||
            fail "找不到 PinShot 固定签名证书和私钥。请恢复原有签名身份，不要重新生成。"
        return
    fi
    [[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]] ||
        fail "请用 PINSHOT_SIGN_IDENTITY 指定钥匙串中签名证书的 40 位指纹。正式构建禁止临时签名。"
    if [[ "$mode" == developer-id ]]; then
        security find-identity -v -p codesigning |
            awk -v fingerprint="$identity" '
                toupper($2) == toupper(fingerprint) && $3 == "\"Developer" && $4 == "ID" && $5 == "Application:" { ok=1 }
                END { exit !ok }
            ' || fail "未找到匹配的有效 Developer ID Application 证书和私钥，已停止构建。"
    fi
}

parse_release_options() {
    local arg
    signing_mode=developer-id
    migration=""
    for arg in "$@"; do
        case "$arg" in
            --self-signed)
                [[ "$signing_mode" != self-signed ]] || fail "重复的签名选项：$arg"
                signing_mode=self-signed ;;
            --migrate-from-0.6.1)
                [[ -z "$migration" ]] || fail "重复的迁移选项：$arg"
                migration="$arg" ;;
            --ad-hoc) fail "已停用临时签名发布，请使用 --self-signed。" ;;
            *) fail "无效的发布选项：${arg}。可用选项：[--self-signed] [--migrate-from-0.6.1]" ;;
        esac
    done
}

designated_requirement() {
    local dr
    dr="$(codesign --display -r- "$1" 2>/dev/null)" || fail "无法读取签名要求：$1"
    [[ "$dr" == "designated => "* && "$dr" != *cdhash* ]] ||
        fail "签名只适用于当前构建或缺少稳定的签名要求：$1"
    printf '%s\n' "${dr#designated => }"
}

verify_fixed_certificate() (
    local dir
    dir="$(mktemp -d "${TMPDIR:-/tmp}/pinshot-cert.XXXXXXXX")" || fail "无法创建证书校验目录。"
    trap 'rm -rf "$dir"' EXIT
    codesign --display --extract-certificates="$dir/cert" "$1" 2>/dev/null ||
        fail "无法提取签名证书。"
    [[ -f "$dir/cert0" && ! -e "$dir/cert1" &&
       "$(shasum -a 256 "$dir/cert0" | awk '{print $1}')" == "$self_signed_sha256" ]] ||
        fail "签名证书与 PinShot 固定证书的 SHA-256 不匹配。"
    /usr/bin/openssl x509 -inform DER -in "$dir/cert0" -checkend 0 -noout >/dev/null ||
        fail "固定签名证书已过期或无效。"
)

verify_release_signature() {
    local app="$1" mode="$2" details dr team
    [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$release_id" ]] ||
        fail "正式版必须保留应用标识 ${release_id}。"
    codesign --verify --strict "$app" || fail "签名无效：$app"
    details="$(codesign --display -vvv "$app" 2>&1)" || fail "无法读取签名：$app"
    [[ "$details" != *"Signature=adhoc"* ]] || fail "拒绝发布临时签名的 PinShot。"
    grep -Eq '^CodeDirectory .*flags=.*[(,]runtime[,)]' <<< "$details" ||
        fail "发布版需要启用强化运行时。"
    dr="$(designated_requirement "$app")" || fail "签名要求不稳定。"
    if [[ "$mode" == self-signed ]]; then
        verify_fixed_certificate "$app" || fail "固定签名校验失败。"
        [[ "$dr" == "identifier \"$release_id\" and certificate root = H\"$self_signed_identity\"" ]] ||
            fail "固定签名要求必须同时绑定 PinShot 应用标识和原始证书。"
        return
    fi
    [[ "$mode" == developer-id ]] || fail "未知签名模式：$mode"
    team="$(sed -n 's/^TeamIdentifier=//p' <<< "$details")"
    [[ "$team" =~ ^[A-Z0-9]{10}$ && "$details" == *$'\nTimestamp='* ]] ||
        fail "Developer ID 发布需要有效的团队标识和安全时间戳。"
    # Check the actual Apple certificate chain, not just the signer's display name.
    codesign --verify --strict -R="identifier \"$release_id\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\"" "$app" ||
        fail "签名必须来自 Apple 签发的 Developer ID Application 证书。"
    [[ "$dr" == *"identifier \"$release_id\""* && "$dr" == *"anchor apple generic"* &&
       "$dr" == *"certificate leaf[subject.OU]"* && "$dr" == *"$team"* ]] ||
        fail "签名要求未绑定应用和开发团队。"
}

verify_continuity() {
    local previous="$1" candidate="$2" old_dr new_dr
    old_dr="$(designated_requirement "$previous")" || fail "上一版签名要求不稳定。"
    new_dr="$(designated_requirement "$candidate")" || fail "新版签名要求不稳定。"
    # Apple TN3127: check both directions, including when a certificate is renewed.
    codesign --verify --strict -R="$old_dr" "$candidate" ||
        fail "新版不满足上一版的签名要求，升级可能导致录屏授权失效。"
    codesign --verify --strict -R="$new_dr" "$previous" ||
        fail "上一版不满足新版的签名要求，请检查签名身份或团队是否变化。"
}

check_version_order() {
    local pattern='^[0-9]+\.[0-9]+\.[0-9]+$'
    [[ "$1" =~ $pattern && "$2" =~ $pattern ]] || fail "发布版本号必须为三段数字。"
    awk -v previous="$1" -v candidate="$2" 'BEGIN {
        split(previous, a, "[.]"); split(candidate, b, "[.]")
        for (i = 1; i <= 3; i++)
            if (a[i]+0 != b[i]+0) exit (b[i]+0 > a[i]+0 ? 0 : 1)
        exit 1
    }' || fail "新版 $2 必须高于当前公开版 ${1}。"
}

check_migration() {
    local previous_version="$1" previous_sha="$2" option="$3"
    if [[ "$previous_version" == 0.6.1 ]]; then
        # Only the last public ad hoc ZIP may transition to a stable identity.
        [[ "$previous_sha" == 80cd6b7f106bd327b8f1dda6d7d81b9d9ff3169e0c323ac4e3d13a09ad594a70 ]] ||
            fail "0.6.1 安装包与已发布的 SHA-256 不匹配。"
        [[ "$option" == --migrate-from-0.6.1 ]] ||
            fail "从 0.6.1 首次迁移需明确传入 --migrate-from-0.6.1，并在发布说明中提醒重新授权。"
    elif [[ -n "$option" ]]; then
        fail "当前公开版为 ${previous_version}，不能使用 0.6.1 迁移选项。"
    fi
}
