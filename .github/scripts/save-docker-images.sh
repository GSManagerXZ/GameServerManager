#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

fail() { printf 'Docker 镜像归档失败：%s\n' "$*" >&2; exit 1; }

revision=${GSM_IMAGE_REVISION:?缺少 GSM_IMAGE_REVISION。}
build_id=${GSM_IMAGE_BUILD_ID:?缺少 GSM_IMAGE_BUILD_ID。}
suite_sha256=${GSM_SUITE_SHA256:?缺少 GSM_SUITE_SHA256。}
full_id=${GSM_FULL_ID:?缺少 GSM_FULL_ID。}
panel_id=${GSM_PANEL_ID:?缺少 GSM_PANEL_ID。}
source_run_id=${GSM_SOURCE_RUN_ID:?缺少 GSM_SOURCE_RUN_ID。}
[[ $revision =~ ^[0-9a-f]{40}$ ]] || fail 'GSM_IMAGE_REVISION 必须是 40 位小写提交 SHA。'
[[ $build_id =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] ||
    fail 'GSM_IMAGE_BUILD_ID 必须是标准小写 UUID。'
[[ $suite_sha256 =~ ^[0-9a-f]{64}$ ]] || fail 'GSM_SUITE_SHA256 必须是 64 位小写 SHA-256。'
[[ $full_id =~ ^sha256:[0-9a-f]{64}$ && $panel_id =~ ^sha256:[0-9a-f]{64}$ ]] ||
    fail 'GSM_FULL_ID 与 GSM_PANEL_ID 必须是有效的镜像 ID。'
[[ $source_run_id =~ ^[1-9][0-9]*$ ]] || fail 'GSM_SOURCE_RUN_ID 必须是正整数。'
for tool in docker gzip jq sha256sum stat; do
    command -v "$tool" >/dev/null || fail "缺少 $tool，无法保存两镜像归档。"
done

mkdir -p docker-output
archive=docker-output/gsmanager4-docker-images.tar.gz
docker save \
    xiaozhu674/gameservermanager:latest \
    xiaozhu674/gameservermanager:panel-latest | gzip -1 > "$archive"
gzip -t "$archive"
bytes=$(stat -c '%s' "$archive")
archive_sha256=$(sha256sum "$archive" | cut -d ' ' -f 1)
jq -n \
    --arg revision "$revision" \
    --arg buildId "$build_id" \
    --arg suiteSha256 "$suite_sha256" \
    --arg runId "$source_run_id" \
    --arg archiveSha256 "$archive_sha256" \
    --arg bytes "$bytes" \
    --arg fullId "$full_id" \
    --arg panelId "$panel_id" \
    '{
      revision: $revision,
      buildId: $buildId,
      suiteSha256: $suiteSha256,
      sourceRunId: ($runId | tonumber),
      archive: {
        file: "gsmanager4-docker-images.tar.gz",
        sha256: $archiveSha256,
        bytes: ($bytes | tonumber)
      },
      images: {
        full: { reference: "xiaozhu674/gameservermanager:latest", id: $fullId },
        panel: { reference: "xiaozhu674/gameservermanager:panel-latest", id: $panelId }
      }
    }' > docker-output/docker-metadata.json
printf '已保存 Docker 镜像归档 %s（SHA-256 %s，来源运行 %s）。\n' "$archive" "$archive_sha256" "$source_run_id"
