#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

fail() { printf 'Docker 手动发布预检失败：%s\n' "$*" >&2; exit 1; }
[[ ${GITHUB_REF:?} == refs/heads/main ]] || fail '只允许从 main 手动发布。'
[[ -z ${RELEASE_FROM_RUN-} ]] || fail '不能同时指定 Docker 发布和 GitHub 附件补发。'
[[ ${RUN_ID-} =~ ^[1-9][0-9]*$ ]] || fail '请输入 Docker 工作流 URL 中的运行 ID，而不是页面序号。'
api="repos/${GITHUB_REPOSITORY:?}"
run=$(gh api "$api/actions/runs/$RUN_ID") || fail "无法读取运行 $RUN_ID。"
commit=$(jq -er --arg repo "$GITHUB_REPOSITORY" '
    select(.head_repository.full_name == $repo and .status == "completed") |
    .head_sha | select(test("^[a-f0-9]{40}$"))' <<<"$run") ||
    fail '只接受本仓已结束的可信构建运行。'
git merge-base --is-ancestor "$commit" "${GITHUB_SHA:?}" ||
    fail '镜像来源提交不在这次发布工作流的 main 历史中。'
case $(jq -er '.event' <<<"$run") in
    workflow_dispatch)
        workflow_id=$(gh api "$api/actions/workflows/package-docker.yml" --jq '.id') ||
            fail '无法读取 Docker 构建工作流。'
        jq -e --arg workflow "$workflow_id" '
            (.workflow_id | tostring) == $workflow and .head_branch == "main" and .conclusion == "success"' <<<"$run" >/dev/null ||
            fail '只接受本仓 main 上成功完成的 Docker 构建运行。'
        ;;
    release)
        workflow_id=$(gh api "$api/actions/workflows/package-release.yml" --jq '.id') ||
            fail '无法读取正式打包工作流。'
        [[ $(jq -er '.workflow_id' <<<"$run") == "$workflow_id" ]] || fail '运行不属于正式打包工作流。'
        tag=$(jq -er '.head_branch' <<<"$run")
        [[ $tag =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail '只允许补发稳定版，不能用 RC 更新滚动标签。'
        gh api "$api/releases/tags/$tag" | jq -e --arg tag "$tag" '
            .tag_name == $tag and .draft == false and .prerelease == false' >/dev/null ||
            fail '原标签没有已转正的 Release；不补发 Docker。'
        gh api --paginate --slurp "$api/actions/runs/$RUN_ID/jobs?filter=all&per_page=100" |
            jq -e 'any(.[].jobs[]; .name == "构建 Docker 镜像" and .conclusion == "success")' >/dev/null ||
            fail '原发行运行没有成功的 Docker 构建任务；不补发。'
        refs=$(git ls-remote --exit-code "${GITHUB_SERVER_URL:?}/$GITHUB_REPOSITORY.git" "refs/tags/$tag" "refs/tags/$tag^{}") ||
            fail '无法核对原发行标签。'
        tag_oid= peeled=
        while IFS=$'\t' read -r sha ref; do
            [[ $sha =~ ^[0-9a-f]{40}$ ]] || fail '原发行标签引用无效。'
            case $ref in
                "refs/tags/$tag") tag_oid=$sha ;;
                "refs/tags/$tag^{}") peeled=$sha ;;
                *) fail '收到非预期的标签引用。' ;;
            esac
        done <<<"$refs"
        [[ -n $tag_oid && ${peeled:-$tag_oid} == "$commit" ]] || fail '现有标签已不再指向原运行提交；不补发。'
        printf 'tag=%s\ntag_oid=%s\n' "$tag" "$tag_oid" >> "${GITHUB_OUTPUT:?}"
        ;;
    *) fail '仅支持手动镜像构建或稳定版发行运行。' ;;
esac
printf 'commit=%s\n' "$commit" >> "${GITHUB_OUTPUT:?}"
