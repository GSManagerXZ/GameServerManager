#!/usr/bin/env bash
set -euo pipefail

script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/inspect-release-ref.sh
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd -- "$scratch"
export GITHUB_OUTPUT=$scratch/output GITHUB_EVENT_PATH=$scratch/event.json
export GITHUB_EVENT_NAME=release
git init -q -b main
git -c user.name=fixture -c user.email=fixture@example.test commit -qm '锁定发行提交' --allow-empty
commit=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/main "$commit"
for tag in v4.0.0-rc.1 v4.0.0; do
    git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a -m "$tag" "$tag"
done

event() {
    printf '{"action": "%s", "release": {"id": %s, "tag_name": "%s", "draft": %s, "prerelease": %s}}\n' \
        "$1" "$2" "$3" "$4" "$5" > "$GITHUB_EVENT_PATH"
}
rejected() {
    if GITHUB_REF=$2 bash "$script" 2>error.log; then
        echo "发布预检回归失败：不合法的触发被接受（$1）。" >&2
        exit 1
    fi
    grep -Fq -- "$1" error.log || {
        echo "发布预检回归失败：错误信息缺少「$1」。" >&2
        cat error.log >&2
        exit 1
    }
}

event published 101 v4.0.0-rc.1 false true
GITHUB_REF=refs/tags/v4.0.0-rc.1 bash "$script"
grep -Fxq "commit=$commit" "$GITHUB_OUTPUT"
grep -Fxq "tag_oid=$(git rev-parse refs/tags/v4.0.0-rc.1)" "$GITHUB_OUTPUT"
grep -Fxq 'tag=v4.0.0-rc.1' "$GITHUB_OUTPUT"
grep -Fxq 'release_id=101' "$GITHUB_OUTPUT"
grep -Fxq 'stable=false' "$GITHUB_OUTPUT"

event published 102 v4.0.0 false true
GITHUB_REF=refs/tags/v4.0.0 bash "$script"
grep -Fxq 'tag=v4.0.0' "$GITHUB_OUTPUT"
grep -Fxq 'release_id=102' "$GITHUB_OUTPUT"
grep -Fxq 'stable=true' "$GITHUB_OUTPUT"

event edited 101 v4.0.0-rc.1 false true
rejected '只处理已发布且非草稿的预发行 Release' refs/tags/v4.0.0-rc.1
event published 101 v4.0.0-rc.1 true true
rejected '只处理已发布且非草稿的预发行 Release' refs/tags/v4.0.0-rc.1
event published 101 v4.0.0 false false
rejected '只处理已发布且非草稿的预发行 Release' refs/tags/v4.0.0
event published 0 v4.0.0-rc.1 false true
rejected 'Release ID' refs/tags/v4.0.0-rc.1

git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag v4.0.1
event published 103 v4.0.1 false true
rejected '附注标签' refs/tags/v4.0.1
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a -m '非法标签' v4.0.0-test
event published 104 v4.0.0-test false true
rejected '标签只能使用' refs/tags/v4.0.0-test
event published 105 v4.0.2 false true
rejected '附注标签' refs/tags/v4.0.2

git -c user.name=fixture -c user.email=fixture@example.test commit -qm '未进入主分支' --allow-empty
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a -m 'v4.0.3' v4.0.3
event published 106 v4.0.3 false true
rejected '已经推送到 main' refs/tags/v4.0.3
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a -m 'v4.0.4' v4.0.4 "$commit"
event published 107 v4.0.4 false true
rejected '当前检出提交与发布标签指向不同' refs/tags/v4.0.4

GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main bash "$script"
grep -Fxq "commit=$(git rev-parse HEAD)" "$GITHUB_OUTPUT"
GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/other rejected '只接受 main' refs/heads/other
echo '发行发布预检回归通过。'
