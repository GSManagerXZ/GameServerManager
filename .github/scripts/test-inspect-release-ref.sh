#!/usr/bin/env bash
set -euo pipefail

script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/inspect-release-ref.sh
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd -- "$scratch"
export GITHUB_OUTPUT=$scratch/output GITHUB_EVENT_PATH=$scratch/event.json
export GITHUB_EVENT_NAME=push
git init -q -b main
git -c user.name=fixture -c user.email=fixture@example.test commit -qm '锁定发行提交' --allow-empty
commit=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/main "$commit"
printf '## 本次更新\n\n- 首次发行。\n\n## 如何更新\n\n- 下载完整套件。\n' > source-note.md
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a --cleanup=verbatim -F source-note.md v4.0.0-rc.1
GITHUB_REF=refs/tags/v4.0.0-rc.1
export GITHUB_REF
oid=$(git rev-parse "$GITHUB_REF")
event() {
    printf '{"created": %s, "deleted": false, "forced": %s, "before": "%s", "after": "%s"}\n' \
        "$1" "$2" '0000000000000000000000000000000000000000' "$3" > "$GITHUB_EVENT_PATH"
}
rejected() {
    if bash "$script" note.md 2>error.log; then
        echo '标签预检回归失败：不合法的触发被接受。' >&2
        exit 1
    fi
    grep -Fq -- "$1" error.log
}

event true false "$oid"
bash "$script" note.md
cmp source-note.md note.md
grep -Fxq "commit=$commit" "$GITHUB_OUTPUT"
grep -Fxq "tag_oid=$oid" "$GITHUB_OUTPUT"
event false true "$oid"
rejected '不是初次推送'
event true false "$oid"
git tag v4.0.0
GITHUB_REF=refs/tags/v4.0.0 rejected '附注标签'
GITHUB_REF=refs/tags/v4.0.0-test rejected '标签只能使用'

printf '## 本次更新\n\n- 缺少升级说明。\n' > missing.md
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a --cleanup=verbatim -F missing.md v4.0.1
event true false "$(git rev-parse refs/tags/v4.0.1)"
GITHUB_REF=refs/tags/v4.0.1 rejected '缺少「如何更新」'

git -c user.name=fixture -c user.email=fixture@example.test commit -qm '未进入主分支' --allow-empty
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a --cleanup=verbatim -F source-note.md v4.0.2
event true false "$(git rev-parse refs/tags/v4.0.2)"
GITHUB_REF=refs/tags/v4.0.2 rejected '已经推送到 main'

GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main bash "$script"
GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/other rejected '只接受 main'
echo '发行标签预检回归通过。'
