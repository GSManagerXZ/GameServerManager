#!/usr/bin/env bash
set -euo pipefail

prefix=gsm-smoke-$(< /proc/sys/kernel/random/uuid)
created=()
cleanup() {
    local status=$? container
    for container in "${created[@]}"; do
        if (( status != 0 )); then docker logs --tail 30 "$container" >&2 || true; fi
        docker stop -t 90 "$container" >/dev/null || status=1
        docker rm -v "$container" >/dev/null || status=1
    done
    exit "$status"
}
trap cleanup EXIT

for tag in panel-latest latest; do
    container=$prefix-$tag
    docker run --detach --pull never --name "$container" --network none \
        "xiaozhu674/gsmanager4:$tag" >/dev/null
    created+=("$container")
    ready=0
    for ((i=0; i<60; i++)); do
        if docker exec "$container" gsm-container health >/dev/null 2>&1; then ready=1; break; fi
        if [[ $(docker inspect --format '{{.State.Running}}' "$container") != true ]]; then break; fi
        sleep 1
    done
    (( ready )) || { printf '镜像 %s 未通过正式入口就绪检查。\n' "$tag" >&2; exit 1; }
    docker stop -t 90 "$container" >/dev/null
    [[ $(docker inspect --format '{{.State.ExitCode}}' "$container") == 0 ]] \
        || { printf '镜像 %s 未正常停机。\n' "$tag" >&2; exit 1; }
    printf '镜像 %s 已通过独立容器启动、健康检查与停机。\n' "$tag"
done
