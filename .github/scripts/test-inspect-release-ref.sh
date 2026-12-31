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
export GITHUB_SHA=$commit
git update-ref refs/remotes/origin/main "$commit"
for tag in v4.0.0-rc.1 v4.0.0; do
    git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a -m "$tag" "$tag"
done
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag v4.0.1
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag v4.0.0-rc.2
tree=$(git rev-parse 'HEAD^{tree}')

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

: > "$GITHUB_OUTPUT"
event published 103 v4.0.1 false true
GITHUB_REF=refs/tags/v4.0.1 bash "$script"
grep -Fxq "commit=$commit" "$GITHUB_OUTPUT"
grep -Fxq "tag_oid=$commit" "$GITHUB_OUTPUT"
grep -Fxq 'tag=v4.0.1' "$GITHUB_OUTPUT"
grep -Fxq 'release_id=103' "$GITHUB_OUTPUT"
grep -Fxq 'stable=true' "$GITHUB_OUTPUT"

: > "$GITHUB_OUTPUT"
event published 108 v4.0.0-rc.2 false true
GITHUB_REF=refs/tags/v4.0.0-rc.2 bash "$script"
grep -Fxq "commit=$commit" "$GITHUB_OUTPUT"
grep -Fxq "tag_oid=$commit" "$GITHUB_OUTPUT"
grep -Fxq 'tag=v4.0.0-rc.2' "$GITHUB_OUTPUT"
grep -Fxq 'release_id=108' "$GITHUB_OUTPUT"
grep -Fxq 'stable=false' "$GITHUB_OUTPUT"

event edited 101 v4.0.0-rc.1 false true
rejected '只处理已发布且非草稿的预发行 Release' refs/tags/v4.0.0-rc.1
event published 101 v4.0.0-rc.1 true true
rejected '只处理已发布且非草稿的预发行 Release' refs/tags/v4.0.0-rc.1
event published 101 v4.0.0 false false
rejected '只处理已发布且非草稿的预发行 Release' refs/tags/v4.0.0
event published 0 v4.0.0-rc.1 false true
rejected 'Release ID' refs/tags/v4.0.0-rc.1

event published 112 v4.0.0 false true
if GITHUB_SHA=$(printf 'f%.0s' {1..40}) GITHUB_REF=refs/tags/v4.0.0 bash "$script" 2>error.log; then
    echo '发布预检回归失败：触发 Release 的提交与检出提交不同却被接受。' >&2
    exit 1
fi
grep -Fq '触发 Release 的提交不同' error.log || {
    echo '发布预检回归失败：错误信息缺少「触发 Release 的提交不同」。' >&2
    cat error.log >&2
    exit 1
}

git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a -m '非法标签' v4.0.0-test
event published 104 v4.0.0-test false true
rejected '标签只能使用' refs/tags/v4.0.0-test
event published 105 v4.0.2 false true
rejected '找不到发行标签' refs/tags/v4.0.2

# 标签必须解析到提交；lightweight 标签直接指向 tree 也须拒绝。
git update-ref refs/tags/v4.0.5 "$tree"
event published 109 v4.0.5 false true
rejected '发行标签没有指向提交' refs/tags/v4.0.5
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a -m '非提交目标' v4.0.6 "$tree"
event published 110 v4.0.6 false true
rejected '发行标签没有指向提交' refs/tags/v4.0.6

git -c user.name=fixture -c user.email=fixture@example.test commit -qm '未进入主分支' --allow-empty
export GITHUB_SHA=$(git rev-parse HEAD)
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a -m 'v4.0.3' v4.0.3
event published 106 v4.0.3 false true
rejected '已经推送到 main' refs/tags/v4.0.3
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag -a -m 'v4.0.4' v4.0.4 "$commit"
event published 107 v4.0.4 false true
rejected '当前检出提交与发布标签指向不同' refs/tags/v4.0.4
git -c user.name=fixture -c user.email=fixture@example.test -c tag.gpgSign=false tag v4.0.7 "$commit"
event published 111 v4.0.7 false true
rejected '当前检出提交与发布标签指向不同' refs/tags/v4.0.7

GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main bash "$script"
grep -Fxq "commit=$(git rev-parse HEAD)" "$GITHUB_OUTPUT"
GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/other rejected '只接受 main' refs/heads/other
echo '发行发布预检回归通过。'
