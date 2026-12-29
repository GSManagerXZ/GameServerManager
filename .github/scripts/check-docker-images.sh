#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

fail() { printf 'Docker 镜像复核失败：%s\n' "$*" >&2; exit 1; }

full_ref=xiaozhu674/gameservermanager:latest
panel_ref=xiaozhu674/gameservermanager:panel-latest
agent_ref=xiaozhu674/gameservermanager:agent-latest
revision=${GSM_IMAGE_REVISION:?缺少 GSM_IMAGE_REVISION。}
build_id=${GSM_IMAGE_BUILD_ID:?缺少 GSM_IMAGE_BUILD_ID。}
[[ $revision =~ ^[0-9a-f]{40}$ ]] || fail 'GSM_IMAGE_REVISION 必须是 40 位小写提交 SHA。'
[[ $build_id =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] ||
    fail 'GSM_IMAGE_BUILD_ID 必须是标准小写 UUID。'
command -v docker >/dev/null || fail '缺少 docker，无法复核镜像。'

if docker image inspect "$agent_ref" >/dev/null 2>&1; then
    fail "不应存在或构建 $agent_ref。"
fi

field() { docker image inspect --format "$2" "$1" 2>/dev/null; }
label() { field "$1" '{{index .Config.Labels "'"$2"'"}}'; }

for ref in "$full_ref" "$panel_ref"; do
    [[ $(field "$ref" '{{.Id}}') =~ ^sha256:[0-9a-f]{64}$ ]] || fail "缺少镜像 $ref，或其镜像 ID 无效。"
    [[ $(field "$ref" '{{.Os}}/{{.Architecture}}') == linux/amd64 ]] || fail "$ref 不是本批构建的 linux/amd64 镜像。"
    [[ $(label "$ref" org.opencontainers.image.source) == https://github.com/GSManagerXZ/GameServerManager ]] ||
        fail "$ref 的 OCI source 标记不是本仓。"
    [[ $(label "$ref" org.opencontainers.image.revision) == "$revision" ]] ||
        fail "$ref 的 OCI revision 标记与本批提交不一致。"
done

full_id=$(field "$full_ref" '{{.Id}}')
panel_id=$(field "$panel_ref" '{{.Id}}')
[[ $full_id != "$panel_id" ]] || fail '一体版与仅面板标签不应指向同一个镜像。'
[[ $(label "$full_ref" org.opencontainers.image.title) == 'GSManager 4 Panel + Agent' ]] ||
    fail 'latest 不是 Panel + Agent 一体镜像。'
[[ $(label "$panel_ref" org.opencontainers.image.title) == 'GSManager 4 Panel' ]] ||
    fail 'panel-latest 不是仅面板镜像。'
[[ $(label "$full_ref" io.gsmanager.image.build-id) == "$build_id" ]] ||
    fail '一体镜像的 io.gsmanager.image.build-id 与本批构建标识不一致。'

if [[ -n ${GITHUB_OUTPUT-} ]]; then
    printf 'full_id=%s\npanel_id=%s\n' "$full_id" "$panel_id" >> "$GITHUB_OUTPUT"
fi
printf '已复核 %s（%s）与 %s（%s），提交 %s，构建 %s。\n' "$full_ref" "$full_id" "$panel_ref" "$panel_id" "$revision" "$build_id"
