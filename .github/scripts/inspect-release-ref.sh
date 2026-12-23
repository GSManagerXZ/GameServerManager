#!/usr/bin/env bash
set -euo pipefail

fail() { printf '发行预检失败：%s\n' "$*" >&2; exit 1; }

commit=$(git rev-parse --verify 'HEAD^{commit}')
if [[ ${GITHUB_EVENT_NAME:?} == workflow_dispatch ]]; then
    [[ ${GITHUB_REF:?} == refs/heads/main ]] || fail '手动构建只接受 main；请切到 main 后重试。'
    printf 'commit=%s\n' "$commit" >> "${GITHUB_OUTPUT:?}"
    exit
fi

[[ $GITHUB_EVENT_NAME == push && ${GITHUB_REF:?} == refs/tags/* ]] || fail '仅接受推送发布标签。'
tag=${GITHUB_REF#refs/tags/}
n='(0|[1-9][0-9]*)'
[[ $tag =~ ^v$n\.$n\.$n(-rc\.[1-9][0-9]*)?$ ]] || fail '标签只能使用 v主.次.修订 或 v主.次.修订-rc.序号。'
jq -e '.created == true and .deleted == false and .forced == false and (.before | test("^0{40}$"))' \
    "${GITHUB_EVENT_PATH:?}" >/dev/null || fail '标签不是初次推送；禁止移动、删除或重新指向发布标签。'

oid=$(git rev-parse --verify "$GITHUB_REF^{tag}") || fail '请创建包含已审核发行说明的附注标签。'
tag_commit=$(git rev-parse --verify "$GITHUB_REF^{commit}")
after=$(jq -er '.after' "$GITHUB_EVENT_PATH")
[[ $tag_commit == "$commit" && ( $after == "$oid" || $after == "$commit" ) ]] ||
    fail '当前标签与原推送事件不一致。'
git merge-base --is-ancestor "$commit" refs/remotes/origin/main || fail '标签必须指向已经推送到 main 的提交。'

notes=${1:?请提供发行说明输出路径}
git cat-file tag "$oid" | sed '1,/^$/d; /^-----BEGIN .*SIGNATURE-----$/,$d' > "$notes"
[[ $(wc -c < "$notes") -le 65536 ]] || fail '发行说明不能超过 64 KiB。'
for heading in '## 本次更新' '## 如何更新'; do
    grep -Fxq -- "$heading" "$notes" || fail "发行说明缺少「${heading#\#\# }」。"
done

printf 'commit=%s\ntag_oid=%s\n' "$commit" "$oid" >> "${GITHUB_OUTPUT:?}"
