#!/bin/bash
set -euo pipefail
umask 077
here=$(cd -P -- "$(dirname -- "$0")" && pwd -P)
t=$(mktemp -d /tmp/gsm-release-login.XXXXXXXX)
trap 'if [[ $t == /tmp/gsm-release-login.???????? && -O $t && ! -L $t ]]; then rm -rf -- "$t"; fi' EXIT
job=$t/gsm-manual.abcdefghijkl project=$t/project
mkdir -p "$job" "$project/dist"
declare -A text=()
while read -r k v; do text[$k]=$v; done < "$here/login.zh"
msg() { printf '%s\n' "${text[$1]}"; }
fail() { msg "$1" >&2; exit 2; }
stable='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'
. "$here/release-login.sh"
(
    unset AWS_PROFILE AWS_DEFAULT_PROFILE AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
    flock() { return 0; }
    aws() {
        [[ ! ${AWS_ACCESS_KEY_ID:-}${AWS_SECRET_ACCESS_KEY:-} ]] || return 8
        case $* in
            's3api put-object --generate-cli-skeleton input') printf '{"IfMatch":"","IfNoneMatch":""}\n';;
            'configure get aws_access_key_id --profile gsmanager-rains3') [[ $scenario == auto ]];;
            'configure get aws_access_key_id'|'configure get aws_secret_access_key')
                [[ ${AWS_PROFILE:-${AWS_DEFAULT_PROFILE:-}} == "$expected_profile" && $scenario != missing ]];;
            *) return 99;;
        esac
    }
    expected_profile=gsmanager-rains3 scenario=auto release_preflight
    [[ $AWS_PROFILE == gsmanager-rains3 ]]
    unset AWS_PROFILE
    export AWS_DEFAULT_PROFILE=custom
    expected_profile=custom scenario=explicit release_preflight
    [[ ! ${AWS_PROFILE:-} && $AWS_DEFAULT_PROFILE == custom ]]
    unset AWS_DEFAULT_PROFILE
    expected_profile='' scenario=default release_preflight
    [[ ! ${AWS_PROFILE:-} ]]
    AWS_ACCESS_KEY_ID=fixture AWS_SECRET_ACCESS_KEY=fixture expected_profile='' scenario=default release_preflight
    [[ ! ${AWS_PROFILE:-}${AWS_ACCESS_KEY_ID:-}${AWS_SECRET_ACCESS_KEY:-} ]]
    if (expected_profile='' scenario=missing; release_preflight); then exit 1; fi
)
(
    project=$t/source here=$t tag=v4.0.0 action=submit
    mkdir -p "$project"/{cache,GSM-agent,GSM-panel,main}
    for repo in "$project"/{GSM-agent,GSM-panel,main}; do
        ( cd "$repo"
          git init -q
          git symbolic-ref HEAD refs/heads/main
          git -c user.name=fixture -c user.email=fixture@example.test -c commit.gpgSign=false commit -qm initial --allow-empty )
    done
    a=$(cd "$project/GSM-agent" && git rev-parse HEAD); p=$(cd "$project/GSM-panel" && git rev-parse HEAD)
    ( cd "$project/main"
      git update-index --add --cacheinfo 160000 "$a" GSM-agent
      git update-index --add --cacheinfo 160000 "$p" GSM-panel
      git -c user.name=fixture -c user.email=fixture@example.test -c commit.gpgSign=false commit -qm components
      git -c tag.gpgSign=false tag "$tag" )
    release_git() {
        local verb=$1 arg; shift
        local -a args=()
        for arg in "$@"; do
            case $arg in
                https://github.com/GSManagerXZ/GameServerManager.git) args+=("$project/main");;
                https://github.com/GSManagerXZ/GSM-agent.git) args+=("$project/GSM-agent");;
                https://github.com/GSManagerXZ/GSM-panel.git) args+=("$project/GSM-panel");;
                *) args+=("$arg");;
            esac
        done
        git "$verb" "${args[@]}"
    }
    release_source
    [[ $tag_oid == "$main" && $agent == "$a" && $panel == "$p" ]]
)
printf 'Release login credential and independent tag source fixtures passed.\n'

upload_batch() {
    [[ $tag == v4.0.0 && $agent == $(printf '%040d' 2) ]]
    touch "$t/uploaded"
}
(
    cd "$job"
    printf '%s\nfull\nboth\nlatest\n%040d\n%040d\n' "$project" 2 3 > request
    printf '%s\n%040d\n%040d\n' v4.0.0 1 4 > release.ref
    printf '%s\n' 'Release: <https://github.com/GSManagerXZ/GameServerManager/releases/tag/v4.0.0>' > release-notes.md
    sha256sum request release.ref release-notes.md > source.sha256
    sha256sum source.sha256 > inputs.sha256
    sha256sum inputs.sha256 > approved.sha256
)
publish_release
[[ -f $t/uploaded ]]
rm -- "$t/uploaded"
printf 'modified\n' >> "$job/release-notes.md"
if (publish_release); then exit 1; fi
[[ ! -e $t/uploaded ]]
printf 'Release upload provenance fixture passed.\n'

. "$here/release-login.sh"
tag=v4.0.0 main=$(printf '%040d' 1) agent=$(printf '%040d' 2) panel=$(printf '%040d' 3) tag_oid=$(printf '%040d' 4)
export t tag main agent panel
here=$t
cat > "$here/publish-rains3.sh" <<'SH'
set -eu
[[ $2 == "$tag" && $3 == "$main" && $4 == "$agent" && $5 == "$panel" && $TAG_OID == $(printf '%040d' 4) ]]
jq -e '.layoutVersion == 2 and (.plugins | map(.id)) == ["common", "lin"]' "$1/linux-x86_64/inventory.json"
jq -e '.layoutVersion == 2 and (.plugins | map(.id)) == ["common"]' "$1/windows-x86_64/inventory.json"
touch "$t/staged"
SH
mkdir -p "$t/GSM-agent/plugins" "$job/release-batch/plugins/"{linux,windows}-x86_64
printf '%s\n' '{"plugins":[{"id":"common","version":"1.0.0+build"},{"id":"lin","version":"1.0.0","supportedTargets":[{"os":"linux","arch":"x86_64"}]}]}' > "$t/GSM-agent/plugins/build-manifest.json"
tar -cf "$job/agent.tar" -C "$t" GSM-agent/plugins/build-manifest.json
(
    cd "$job/release-batch"
    printf 'https://github.com/GSManagerXZ/GSM-agent/tree/%s\nhttps://github.com/GSManagerXZ/GSM-panel/tree/%s\n' "$agent" "$panel" > SOURCE.txt
    printf 'license\n' > LICENSE-GSM-agent.txt
    for file in gsmanager-{linux,windows}-x86_64.zip plugins/linux-x86_64/gsm-plugin-{common-1.0.0-build,lin-1.0.0}-linux-x86_64.tar.gz plugins/windows-x86_64/gsm-plugin-common-1.0.0-build-windows-x86_64.zip; do
        printf '%s\n' "$file" > "$file"
    done
    sha256sum *.txt *.zip plugins/*/* > ../batch.sha256
    cp ../batch.sha256 SHA256SUMS.txt
    cp SOURCE.txt ../batch.sources
)
upload_batch
[[ -e $t/staged ]]
printf 'Release login artifact adapter fixture passed.\n'
