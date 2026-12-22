#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

fail() { printf 'Docker 手动发布预检失败：%s\n' "$*" >&2; exit 1; }
[[ ${GITHUB_REF:?} == refs/heads/main ]] || fail '只允许从 main 手动发布。'
[[ -z ${RELEASE_FROM_RUN-} ]] || fail '不能同时指定 Docker 发布和 GitHub 附件补发。'
[[ ${RUN_ID-} =~ ^[1-9][0-9]*$ ]] || fail '请输入 Docker 工作流 URL 中的运行 ID，而不是页面序号。'
api="repos/${GITHUB_REPOSITORY:?}"
workflow_id=$(gh api "$api/actions/workflows/package-docker.yml" --jq '.id') ||
    fail '无法读取 Docker 构建工作流。'
run=$(gh api "$api/actions/runs/$RUN_ID") || fail "无法读取运行 $RUN_ID。"
commit=$(jq -er --arg repo "$GITHUB_REPOSITORY" --arg workflow "$workflow_id" '
    select((.workflow_id | tostring) == $workflow and .head_repository.full_name == $repo and
        .head_branch == "main" and .event == "workflow_dispatch" and .status == "completed" and
        .conclusion == "success") | .head_sha | select(test("^[a-f0-9]{40}$"))' <<<"$run") ||
    fail '只接受本仓 main 上成功完成的 Docker 构建运行。'
git merge-base --is-ancestor "$commit" "${GITHUB_SHA:?}" ||
    fail '镜像来源提交不在这次发布工作流的 main 历史中。'
printf 'commit=%s\n' "$commit" >> "${GITHUB_OUTPUT:?}"
