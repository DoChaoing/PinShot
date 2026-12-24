#!/bin/bash
# Shared by the build and the independent release archive check. Use codesign's
# default designated requirement; never replace it with a bundle-ID-only rule.
release_id=local.pinshot.mac
development_id=local.pinshot.mac.dev

fail() {
    echo "PinShot：$*" >&2
    exit 1
}

check_identity() {
    local identity="$1" mode="$2"
    if [[ -z "$identity" && "$mode" == development ]]; then return; fi
    [[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]] ||
        fail "请用 PINSHOT_SIGN_IDENTITY 指定钥匙串中签名证书的 40 位指纹。正式构建禁止临时签名。"
    if [[ "$mode" == release ]]; then
        security find-identity -v -p codesigning |
            awk -v fingerprint="$identity" '
                toupper($2) == toupper(fingerprint) && $3 == "\"Developer" && $4 == "ID" && $5 == "Application:" { ok=1 }
                END { exit !ok }
            ' || fail "未找到匹配的有效 Developer ID Application 证书和私钥，已停止构建。"
    fi
}

designated_requirement() {
    local dr
    dr="$(codesign --display -r- "$1" 2>/dev/null)" || fail "无法读取签名要求：$1"
    [[ "$dr" == "designated => "* && "$dr" != *cdhash* ]] ||
        fail "签名只适用于当前构建或缺少稳定的签名要求：$1"
    printf '%s\n' "${dr#designated => }"
}

verify_release_signature() {
    local app="$1" details dr team
    [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$release_id" ]] ||
        fail "正式版必须保留应用标识 ${release_id}。"
    codesign --verify --strict "$app" || fail "签名无效：$app"
    details="$(codesign --display -vvv "$app" 2>&1)" || fail "无法读取签名：$app"
    [[ "$details" != *"Signature=adhoc"* ]] || fail "拒绝发布临时签名的 PinShot。"
    team="$(sed -n 's/^TeamIdentifier=//p' <<< "$details")"
    [[ "$team" =~ ^[A-Z0-9]{10}$ && "$details" == *$'\nTimestamp='* ]] &&
        grep -Eq '^CodeDirectory .*flags=.*[(,]runtime[,)]' <<< "$details" ||
        fail "正式版需要有效的团队标识、安全时间戳和强化运行时。"
    # Check the actual Apple certificate chain, not just the signer's display name.
    codesign --verify --strict -R="identifier \"$release_id\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\"" "$app" ||
        fail "签名必须来自 Apple 签发的 Developer ID Application 证书。"
    dr="$(designated_requirement "$app")"
    [[ "$dr" == *"identifier \"$release_id\""* && "$dr" == *"anchor apple generic"* &&
       "$dr" == *"certificate leaf[subject.OU]"* && "$dr" == *"$team"* ]] ||
        fail "签名要求未绑定应用和开发团队。"
}

verify_ad_hoc_release() {
    local app="$1" details
    [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$release_id" ]] ||
        fail "正式版必须保留应用标识 ${release_id}。"
    codesign --verify --strict "$app" || fail "签名无效：$app"
    details="$(codesign --display -vvv "$app" 2>&1)" || fail "无法读取签名：$app"
    [[ "$details" == *"Signature=adhoc"* ]] || fail "临时签名发布需要 ad hoc 签名。"
}

verify_continuity() {
    local previous="$1" candidate="$2" old_dr new_dr
    old_dr="$(designated_requirement "$previous")"
    new_dr="$(designated_requirement "$candidate")"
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
    if [[ "$previous_version" == 0.4.0 ]]; then
        # The original Brew archive has a cdhash-only DR. This one transition
        # cannot preserve its authorization. Never accept a generic skip flag.
        [[ "$previous_sha" == 4a15b3c19bc5c3d60bc43c9e7912fb722197b532b4897c31b3d414d4790610e7 ]] ||
            fail "0.4.0 安装包与已发布的 SHA-256 不匹配。"
        [[ "$option" == --migrate-from-0.4.0 ]] ||
            fail "从 0.4.0 首次迁移需明确传入 --migrate-from-0.4.0，并在发布说明中提醒重新授权。"
    elif [[ -n "$option" ]]; then
        fail "当前公开版为 ${previous_version}，不能使用 0.4.0 迁移选项。"
    fi
}
