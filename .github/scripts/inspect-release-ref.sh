#!/usr/bin/env bash
set -euo pipefail

fail() { printf '发行预检失败：%s\n' "$*" >&2; exit 1; }

commit=$(git rev-parse --verify 'HEAD^{commit}')
if [[ ${GITHUB_EVENT_NAME:?} == workflow_dispatch ]]; then
    [[ ${GITHUB_REF:?} == refs/heads/main ]] || fail '手动构建只接受 main；请切到 main 后重试。'
    printf 'commit=%s\n' "$commit" >> "${GITHUB_OUTPUT:?}"
    exit
fi

[[ $GITHUB_EVENT_NAME == release ]] || fail '只接受用户发布非草稿预发行 Release，或手动在 main 触发。'
event=${GITHUB_EVENT_PATH:?}
jq -e '.action == "published" and .release.draft == false and .release.prerelease == true' "$event" >/dev/null ||
    fail '只处理已发布且非草稿的预发行 Release。'
tag=$(jq -er '.release.tag_name | select(type == "string")' "$event") || fail '无法从发布事件读取标签名。'
release_id=$(jq -er '.release.id | select(type == "number" and . > 0 and floor == .)' "$event") || fail '无法从发布事件读取 Release ID。'
n='(0|[1-9][0-9]*)'
[[ $tag =~ ^v$n\.$n\.$n(-rc\.[1-9][0-9]*)?$ ]] || fail '标签只能使用 v主.次.修订 或 v主.次.修订-rc.序号。'

oid=$(git rev-parse --verify "refs/tags/$tag^{object}") || fail '找不到发行标签；请创建标签后重试。'
tag_commit=$(git rev-parse --verify "refs/tags/$tag^{commit}") || fail '发行标签没有指向提交。'
[[ $tag_commit == "$commit" ]] || fail '当前检出提交与发布标签指向不同；请核对标签。'
git merge-base --is-ancestor "$commit" refs/remotes/origin/main || fail '标签必须指向已经推送到 main 的提交。'
[[ $commit == "${GITHUB_SHA:?}" ]] || fail '当前检出提交与触发 Release 的提交不同；标签可能在排队期间移动。'

if [[ $tag =~ ^v$n\.$n\.$n$ ]]; then stable=true; else stable=false; fi
printf 'commit=%s\ntag_oid=%s\ntag=%s\nrelease_id=%s\nstable=%s\n' \
    "$commit" "$oid" "$tag" "$release_id" "$stable" >> "${GITHUB_OUTPUT:?}"
