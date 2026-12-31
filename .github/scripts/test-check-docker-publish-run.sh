#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$PATH" GITHUB_REF=refs/heads/main GITHUB_REPOSITORY=fixture/project
export GITHUB_SERVER_URL=https://example.invalid GITHUB_SHA=1111111111111111111111111111111111111111
export RUN_ID=100 GITHUB_OUTPUT="$tmp/output" FIXTURE=release
cat > "$tmp/gh" <<'SH'
#!/usr/bin/env bash
case "${*:2}" in
    */actions/runs/100)
        event=release branch=v4.0.0 workflow=2 conclusion=failure
        case $FIXTURE in
            manual) event=workflow_dispatch branch=main workflow=1 conclusion=success ;;
            rc) branch=v4.0.0-rc.1 ;;
        esac
        printf '{"event":"%s","head_branch":"%s","workflow_id":%s,"conclusion":"%s","head_repository":{"full_name":"fixture/project"},"status":"completed","head_sha":"%s"}\n' "$event" "$branch" "$workflow" "$conclusion" "$GITHUB_SHA"
        ;;
    *package-docker.yml*) echo 1 ;;
    *package-release.yml*) echo 2 ;;
    *releases/tags/v4.0.0) echo '{"tag_name":"v4.0.0","draft":false,"prerelease":false}' ;;
    *'/jobs?filter=all&per_page=100')
        state=success
        [[ $FIXTURE != build_failed ]] || state=failure
        printf '[{"jobs":[{"name":"构建 Docker 镜像","conclusion":"%s"}]}]\n' "$state"
        ;;
    *) exit 1 ;;
esac
SH
cat > "$tmp/git" <<'SH'
#!/usr/bin/env bash
case $1 in
    merge-base) exit 0 ;;
    ls-remote)
        sha=$GITHUB_SHA
        [[ $FIXTURE != moved ]] || sha=2222222222222222222222222222222222222222
        printf '%s\trefs/tags/v4.0.0\n' "$sha"
        ;;
    *) exit 1 ;;
esac
SH
chmod +x "$tmp/gh" "$tmp/git"
bash "$here/check-docker-publish-run.sh"
grep -Fxq 'tag=v4.0.0' "$GITHUB_OUTPUT"
grep -Fxq "tag_oid=$GITHUB_SHA" "$GITHUB_OUTPUT"
grep -Fxq "commit=$GITHUB_SHA" "$GITHUB_OUTPUT"
: > "$GITHUB_OUTPUT"
FIXTURE=manual bash "$here/check-docker-publish-run.sh"
[[ $(<"$GITHUB_OUTPUT") == "commit=$GITHUB_SHA" ]]
for fixture in rc moved build_failed; do
    : > "$GITHUB_OUTPUT"
    if FIXTURE=$fixture bash "$here/check-docker-publish-run.sh" 2> "$tmp/error"; then
        printf '不应接受该补发来源：%s\n' "$fixture" >&2
        exit 1
    fi
    [[ ! -s $GITHUB_OUTPUT ]]
done
printf 'Docker 补发来源回归通过。\n'
