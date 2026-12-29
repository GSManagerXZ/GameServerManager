#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

fail() { printf 'Docker 滚动发布保护失败：%s\n' "$*" >&2; exit 1; }

target=${GSM_IMAGE_REVISION:?缺少 GSM_IMAGE_REVISION。}
[[ $target =~ ^[0-9a-f]{40}$ ]] || fail '本次提交必须是 40 位小写提交 SHA。'
for tool in curl jq git mktemp; do
    command -v "$tool" >/dev/null || fail "缺少 $tool，无法确认线上滚动标签的新旧顺序。"
done

repo=xiaozhu674/gameservermanager
expected_source=https://github.com/GSManagerXZ/GameServerManager
tmp=$(mktemp -d) || fail '无法创建本地保护检查临时目录。'
trap 'rm -rf -- "$tmp"' EXIT

token=$(curl -fsSLG 'https://auth.docker.io/token' \
    --data-urlencode 'service=registry.docker.io' \
    --data-urlencode "scope=repository:$repo:pull" | jq -er '.token') ||
    fail '无法获取 Docker Hub 只读拉取令牌；未改动线上标签，可稍后重试。'

fetch_manifest() {
    curl -sSL -o "$2" -w '%{http_code}' \
        -H "Authorization: Bearer $token" \
        -H 'Accept: application/vnd.oci.image.index.v1+json' \
        -H 'Accept: application/vnd.docker.distribution.manifest.list.v2+json' \
        -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
        -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
        "https://registry-1.docker.io/v2/$repo/manifests/$1"
}

# 只看两个滚动标签当前指向的镜像配置；任一无法确认或比本次新，都停止推送。
for tag in latest panel-latest; do
    manifest=$tmp/$tag.manifest
    code=$(fetch_manifest "$tag" "$manifest") ||
        fail "读取线上 :$tag 的清单失败；未改动线上标签，可稍后重试。"
    if [[ $code == 404 ]]; then
        printf '线上 %s:%s 尚无镜像，允许首次写入。\n' "$repo" "$tag"
        continue
    fi
    [[ $code == 200 ]] || fail "读取线上 :$tag 的清单返回 HTTP $code，无法确认不会回滚，已停止推送。"
    jq -e 'type == "object"' "$manifest" >/dev/null || fail "线上 :$tag 的清单不是有效 JSON。"
    if jq -e '(.manifests | type) == "array"' "$manifest" >/dev/null; then
        digest=$(jq -er '
            [.manifests[] | select(.platform.os == "linux" and .platform.architecture == "amd64")]
            | if length == 1 then .[0].digest else error("not one amd64 manifest") end
        ' "$manifest") || fail "线上 :$tag 不是唯一的 linux/amd64 清单，无法确认版本。"
        manifest=$tmp/$tag.child
        code=$(fetch_manifest "$digest" "$manifest") ||
            fail "读取线上 :$tag 的 linux/amd64 清单失败；未改动线上标签，可稍后重试。"
        [[ $code == 200 ]] || fail "读取线上 :$tag 的 linux/amd64 清单返回 HTTP $code，已停止推送。"
        jq -e 'type == "object"' "$manifest" >/dev/null || fail "线上 :$tag 的 linux/amd64 清单不是有效 JSON。"
    fi
    config_digest=$(jq -er '.config.digest | select(test("\\Asha256:[0-9a-f]{64}\\z"))' "$manifest") ||
        fail "线上 :$tag 缺少有效的镜像配置摘要。"
    config=$tmp/$tag.config
    code=$(curl -sSL -o "$config" -w '%{http_code}' \
        -H "Authorization: Bearer $token" \
        "https://registry-1.docker.io/v2/$repo/blobs/$config_digest") ||
        fail "读取线上 :$tag 的镜像配置失败；未改动线上标签，可稍后重试。"
    [[ $code == 200 ]] || fail "读取线上 :$tag 的镜像配置返回 HTTP $code，已停止推送。"
    source=$(jq -r '.config.Labels["org.opencontainers.image.source"] // ""' "$config") ||
        fail "线上 :$tag 的镜像配置不是有效 JSON。"
    revision=$(jq -r '.config.Labels["org.opencontainers.image.revision"] // ""' "$config") ||
        fail "线上 :$tag 的镜像配置不是有效 JSON。"
    [[ $source == "$expected_source" ]] ||
        fail "线上 :$tag 的 OCI source 不是本仓，无法确认新旧顺序，已停止推送。"
    [[ $revision =~ ^[0-9a-f]{40}$ ]] ||
        fail "线上 :$tag 缺少有效的 OCI revision，无法确认新旧顺序，已停止推送。"
    if [[ $revision == "$target" ]]; then
        printf '线上 :%s 已是本次提交 %s，允许重推同步。\n' "$tag" "$target"
        continue
    fi
    git cat-file -e "$revision^{commit}" 2>/dev/null ||
        fail "线上 :$tag 的提交 $revision 不在当前仓库完整历史中，无法确认新旧顺序，已停止推送。"
    if git merge-base --is-ancestor "$revision" "$target"; then
        printf '线上 :%s 的提交 %s 是本次 %s 的祖先，允许更新。\n' "$tag" "$revision" "$target"
    elif git merge-base --is-ancestor "$target" "$revision"; then
        fail "线上 :$tag 已更新到后代提交 $revision；本次较旧的 $target 会回滚滚动标签，已停止推送。"
    else
        fail "线上 :$tag 的提交 $revision 与本次 $target 无祖先关系，无法确认不会回滚，已停止推送。"
    fi
done

printf '线上滚动标签均不晚于本次提交 %s，允许推送。\n' "$target"
