# Sourced by submit.sh on the login node; run directly only in the upload job.
export GSM_RELEASE_GIT_URL=https://github.com/GSManagerXZ/GameServerManager.git

release_error() { printf '[release] %s\n' "$*" >&2; fail release_config; }
private_dir() {
    [[ -d $1 && -O $1 && $(realpath -- "$1") == "$1" && $(stat -c %a "$1") == 700 ]]
}
release_git() { online timeout 180s git -c credential.helper= "$@"; }

release_preflight() {
    local cmd
    if private_dir "$project/cache/release-tools"; then export PATH="$project/cache/release-tools:$PATH"; fi
    for cmd in aws jq curl unzip zipinfo flock; do
        command -v "$cmd" >/dev/null || release_error "Missing release tool: $cmd"
    done
    unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_SECURITY_TOKEN
    if [[ ! ${AWS_PROFILE:-} ]]; then unset AWS_PROFILE; fi
    if [[ ! ${AWS_DEFAULT_PROFILE:-} ]]; then unset AWS_DEFAULT_PROFILE; fi
    export AWS_PAGER='' AWS_CLI_AUTO_PROMPT=off AWS_EC2_METADATA_DISABLED=true AWS_DEFAULT_REGION=rainyun
    aws s3api put-object --generate-cli-skeleton input | jq -e 'has("IfMatch") and has("IfNoneMatch")' >/dev/null ||
        release_error 'AWS CLI must support conditional PUT (IfMatch and IfNoneMatch).'
    if [[ ! ${AWS_PROFILE:-}${AWS_DEFAULT_PROFILE:-} ]] &&
        aws configure get aws_access_key_id --profile gsmanager-rains3 >/dev/null 2>&1; then
        export AWS_PROFILE=gsmanager-rains3
    fi
    aws configure get aws_access_key_id >/dev/null && aws configure get aws_secret_access_key >/dev/null ||
        release_error 'Shared RainS3 profile not found. Run aws configure --profile gsmanager-rains3, then retry.'
}

check_upload_proxy() {
    local file=$HOME/.config/proxy-url value
    [[ -f $file && -O $file && ! -L $file && $(stat -c %a:%h "$file") == 600:1 ]] &&
        IFS= read -r value < "$file" && [[ $value =~ ^http://([^/@[:space:]]+@)?[a-zA-Z0-9.-]+:[0-9]+/?$ ]] || fail upload_proxy
}

release_source() {
    msg release_fetch
    local cache=$project/cache repo=$project/cache/release-main.git current expected component folder sha
    private_dir "$cache" || release_error "Unsafe cache: $cache"
    {
        flock -w 120 9 || release_error 'The release source cache is busy; retry later.'
        if [[ ! -e $repo && ! -L $repo ]]; then git init -q --bare "$repo"; fi
        private_dir "$repo" || release_error "Unsafe Git cache: $repo"
        cd "$repo"
        release_git fetch --no-tags --no-recurse-submodules "$GSM_RELEASE_GIT_URL" \
            '+refs/heads/main:refs/remotes/github/main' "+refs/tags/$tag:refs/tags/$tag" </dev/null ||
            release_error "Cannot fetch main and $tag from the public main repository."
        tag_oid=$(git rev-parse --verify "refs/tags/$tag^{object}") || release_error 'Cannot read the tag object.'
        main=$(git rev-parse --verify "$tag_oid^{commit}") || release_error 'The release tag must point to a commit.'
        git merge-base --is-ancestor "$main" refs/remotes/github/main || release_error 'The tag commit is not on main.'
        current=$(release_git ls-remote --exit-code "$GSM_RELEASE_GIT_URL" "refs/tags/$tag" "refs/tags/$tag^{}" </dev/null) ||
            release_error 'Cannot confirm the remote tag.'
        expected="$tag_oid"$'\t'"refs/tags/$tag"
        if [[ $tag_oid != "$main" ]]; then expected+=$'\n'"$main"$'\t'"refs/tags/$tag^{}"; fi
        [[ $current == "$expected" ]] || release_error 'The tag or its target changed during fetch.'
        for component in GSM-agent GSM-panel; do
            sha=$(git ls-tree "$main" -- "$component")
            [[ $sha =~ ^160000\ commit\ ([a-f0-9]{40})$'\t'"$component"$ ]] ||
                release_error "Missing locked submodule: $component"
            if [[ $component == GSM-agent ]]; then agent=${BASH_REMATCH[1]}; else panel=${BASH_REMATCH[1]}; fi
        done
    } 9> "$cache/.release-source.lock"
    cd "$here"
    {
        flock -w 120 9 || release_error 'The component source cache is busy; retry later.'
        for component in GSM-agent GSM-panel; do
            if [[ $component == GSM-agent ]]; then sha=$agent; else sha=$panel; fi
            folder=$project/$component
            ( cd "$folder"
              release_git fetch --no-tags --no-recurse-submodules "https://github.com/GSManagerXZ/$component.git" \
                  '+refs/heads/main:refs/remotes/github/main' </dev/null &&
              git merge-base --is-ancestor "$sha" refs/remotes/github/main ) ||
                release_error "Cannot verify $component commit $sha from its public main branch."
        done
    } 9> "$project/.source-refresh.lock"
}

read_release_record() {
    private_dir "$job" || fail bad_resume
    (
        cd "$job"
        for f in approved.sha256 inputs.sha256 source.sha256 request release.ref release-notes.md; do
            [[ -f $f && ! -L $f ]] || exit 1
        done
        sha256sum --strict --status -c approved.sha256 &&
        grep -E '^[a-f0-9]{64}  source\.sha256$' inputs.sha256 | sha256sum --strict --status -c - &&
        grep -E '^[a-f0-9]{64}  (request|release\.ref|release-notes\.md)$' source.sha256 | sha256sum --strict --status -c - &&
        [[ $(grep -Ec '^[a-f0-9]{64}  (request|release\.ref|release-notes\.md)$' source.sha256) == 3 ]]
    ) || fail bad_resume
    local -a req release
    mapfile -t req < "$job/request"
    mapfile -t release < "$job/release.ref"
    [[ ${#req[@]} == 6 && ${req[0]} == "$project" && ${req[1]}/${req[2]} == full/both && ${#release[@]} == 3 ]] || fail bad_resume
    tag=${release[0]} main=${release[1]} tag_oid=${release[2]} agent=${req[4]} panel=${req[5]}
    [[ $tag =~ ${stable}(-rc\.[1-9][0-9]*)?$ && $main =~ ^[a-f0-9]{40}$ && $tag_oid =~ ^[a-f0-9]{40}$ &&
        $agent =~ ^[a-f0-9]{40}$ && $panel =~ ^[a-f0-9]{40}$ ]] || fail bad_resume
}

accounting_state() {
    local id=$1 rows
    shift
    rows=$(slurm timeout 30s sacct "$@" -n -P -j "$id" -o JobIDRaw,State%32,ExitCode) || return
    awk -F'|' -v id="$id" '$1==id {split($2,state," "); sub(/\+$/,"",state[1]); result=state[1] ":" $3; n++} END {if(n!=1) exit 1; print result}' <<< "$rows"
}

submit_release_upload() (
    local digest=${1:-} build=$number state attempt= name=gsm-upload-${job##*.}
    local snapshot='^[a-f0-9]{64}  (hpc/(release-login\.sh|publish-rains3\.sh|login\.zh)|agent\.tar)$'
    local -a build_cluster=("${cluster_args[@]+"${cluster_args[@]}"}") dependency=()
    [[ -f $job/hpc/release-login.sh ]] || fail legacy_release
    cd "$job"
    printf 'upload_job_name=%s\n' "$name"
    exec 8> .upload-submit.lock
    flock -n 8 || fail upload_busy
    if [[ -e upload.receipt || -L upload.receipt ]]; then
        read_receipt "$job/upload.receipt" || fail upload_unknown
        state=$(accounting_state "$number" "${cluster_args[@]+"${cluster_args[@]}"}") || state=UNKNOWN
        printf 'Upload Job ID: %s; state=%s\ntail -f %q\n' "$number" "$state" "$job/upload-$number.log"
        if [[ ! $digest ]]; then
            case $state in
                COMPLETED:0:0) return 0;;
                COMPLETED:*|BOOT_FAIL:*|CANCELLED:*|DEADLINE:*|FAILED:*|NODE_FAIL:*|OUT_OF_MEMORY:*|PREEMPTED:*|REVOKED:*|SPECIAL_EXIT:*|TIMEOUT:*) attempt=$number;;
                *) msg upload_existing; return 0;;
            esac
        else
            msg upload_existing; return 0
        fi
    fi
    if [[ $digest ]]; then
        dependency=(--dependency="afterok:$build" --kill-on-invalid-dep=yes)
    else
        # A completed build may be too old for Slurm to accept a new dependency.
        state=$(accounting_state "$build" "${build_cluster[@]+"${build_cluster[@]}"}") || state=UNKNOWN
        printf 'Build Job ID: %s; state=%s\n' "$build" "$state"
        [[ $state == COMPLETED:0:0 ]] || fail release_job_failed
        read_release_record
        release_preflight
        check_upload_proxy
        digest=$(sha256sum source.sha256); digest=${digest%% *}
    fi
    if [[ $attempt ]]; then mv -T -- upload.receipt "upload.receipt.$attempt" || fail upload_unknown; fi
    # An empty or malformed receipt is ambiguous and must not be overwritten.
    # Configure the proxy only in this submission; scheduler arguments contain no credential values.
    if ! slurm env AWS_PROFILE="${AWS_PROFILE:-}" AWS_DEFAULT_PROFILE="${AWS_DEFAULT_PROFILE:-}" \
        AWS_CONFIG_FILE="${AWS_CONFIG_FILE:-$HOME/.aws/config}" AWS_SHARED_CREDENTIALS_FILE="${AWS_SHARED_CREDENTIALS_FILE:-$HOME/.aws/credentials}" \
        sbatch "${build_cluster[@]+"${build_cluster[@]}"}" --parsable --no-requeue \
        --export=HOME,PATH,USER,AWS_PROFILE,AWS_DEFAULT_PROFILE,AWS_CONFIG_FILE,AWS_SHARED_CREDENTIALS_FILE \
        --job-name="$name" --partition=kshctest --nodes=1 --ntasks=1 --mem=1G --time=01:00:00 \
        "${dependency[@]+"${dependency[@]}"}" --chdir="$job" --output="$job/upload-%j.log" --error="$job/upload-%j.log" \
        --wrap="set +x
set -eu
export LC_ALL=C
printf '%s  source.sha256\n' '$digest' | sha256sum --strict -c -
test \"\$(grep -Ec '$snapshot' source.sha256)\" = 4
grep -E '$snapshot' source.sha256 | sha256sum --strict -c -
cfg=\$HOME/.config/proxy-url
if [ ! -f \"\$cfg\" ] || [ -L \"\$cfg\" ] || [ \"\$(stat -c %a:%h:%u \"\$cfg\")\" != \"600:1:\$(id -u)\" ] ||
   ! IFS= read -r proxy < \"\$cfg\" || ! printf '%s\n' \"\$proxy\" | grep -Eq '^http://([^/@[:space:]]+@)?[a-zA-Z0-9.-]+:[0-9]+/?$'; then
    printf '%s\n' 'Upload proxy is not configured; verify the shared private proxy file before retrying.' >&2
    exit 2
fi
export http_proxy=\"\$proxy\" https_proxy=\"\$proxy\" HTTP_PROXY=\"\$proxy\" HTTPS_PROXY=\"\$proxy\"
unset proxy ALL_PROXY all_proxy NO_PROXY no_proxy
exec /bin/bash hpc/release-login.sh" > upload.receipt || ! read_receipt "$job/upload.receipt"; then
        fail upload_unknown
    fi
    if [[ ${dependency[0]:-} ]]; then msg upload_wait_build; else msg upload_submitted; fi
    printf 'Upload Job ID: %s\nsqueue -j %s\ntail -f %q\n' "$number" "$number" "$job/upload-$number.log"
)

publish_release() {
    read_release_record
    msg release_upload
    trap 'rc=$?; printf "[release] %s:%s status %s\n" "${BASH_SOURCE[0]}" "$LINENO" "$rc" >&2; msg release_config >&2' ERR
    (
        flock -x -w 300 9 || release_error 'Another job is uploading to RainS3; retry this batch later.'
        upload_batch
    ) 9> "$project/dist/.rain-release.lock"
}

upload_batch() (
    local raw=$job/release-batch stage os suffix ext file sum id version sha
    private_dir "$raw" || release_error 'This job did not retain its own verified release batch.'
    cmp -- "$raw/SHA256SUMS.txt" "$job/batch.sha256"
    cmp -- "$raw/SOURCE.txt" "$job/batch.sources"
    (cd "$raw" && sha256sum --strict --status -c "$job/batch.sha256")
    grep -Fxq -- "https://github.com/GSManagerXZ/GSM-agent/tree/$agent" "$raw/SOURCE.txt"
    grep -Fxq -- "https://github.com/GSManagerXZ/GSM-panel/tree/$panel" "$raw/SOURCE.txt"
    stage=$(mktemp -d "$job/rain-input.XXXXXXXX")
    trap 'if private_dir "$stage"; then rm -rf -- "$stage"; fi' EXIT
    tar -xOf "$job/agent.tar" GSM-agent/plugins/build-manifest.json > "$stage/catalog.json"
    printf '%s\n' LICENSE-GSM-agent.txt SOURCE.txt > "$stage/expected-files"
    for os in windows linux; do
        suffix=$os-x86_64
        ext=zip; if [[ $os == linux ]]; then ext=tar.gz; fi
        mkdir -p "$stage/$suffix/plugins"
        for file in LICENSE-GSM-agent.txt SOURCE.txt; do ln -- "$raw/$file" "$stage/$suffix/plugins/$file"; done
        file=gsmanager-$suffix.zip
        printf '%s\n' "$file" >> "$stage/expected-files"
        ln -- "$raw/$file" "$stage/$suffix/$file"
        sum=$(sha256sum -- "$raw/$file")
        jq -er --arg os "$os" '.plugins[] | select((.supportedTargets // [] | length) == 0 or any(.supportedTargets[]; .os == $os and .arch == "x86_64")) | [.id,.version] | @tsv' \
            "$stage/catalog.json" > "$stage/rows"
        : > "$stage/plugins.jsonl"
        while IFS=$'\t' read -r id version; do
            [[ $id =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && $version =~ ^[0-9][A-Za-z0-9.+-]*$ ]] || release_error 'Unsafe entry in the build catalog.'
            file=plugins/gsm-plugin-$id-${version//+/-}-$suffix.$ext
            printf 'plugins/%s/%s\n' "$suffix" "${file##*/}" >> "$stage/expected-files"
            ln -- "$raw/plugins/$suffix/${file##*/}" "$stage/$suffix/$file"
            sha=$(sha256sum -- "$stage/$suffix/$file")
            jq -n --arg id "$id" --arg version "$version" --arg file "$file" --arg sha256 "${sha%% *}" \
                '{id:$id,version:$version,file:$file,sha256:$sha256}' >> "$stage/plugins.jsonl"
        done < "$stage/rows"
        jq -n --arg platform "$os" --arg suiteSha256 "${sum%% *}" --slurpfile plugins "$stage/plugins.jsonl" \
            '{layoutVersion:2,platform:$platform,arch:"x86_64",suiteSha256:$suiteSha256,plugins:$plugins}' > "$stage/$suffix/inventory.json"
    done
    diff -u <(sort "$stage/expected-files") <(cut -c 67- "$job/batch.sha256" | sort) || release_error 'The verified batch does not match the locked build catalog.'
    # The prefix is UTF-8 for the original RainS3 production path.
    export GSM_S3_ENDPOINT=https://cn-nb1.rains3.com GSM_S3_BUCKET=public-files
    GSM_S3_PREFIX=$(printf '\345\274\200\346\272\220\351\241\271\347\233\256/GSManager4')
    export GSM_S3_PREFIX GSM_S3_PUBLIC_BASE=https://public-files.cn-nb1.rains3.com/%E5%BC%80%E6%BA%90%E9%A1%B9%E7%9B%AE/GSManager4
    TAG_OID="$tag_oid" /bin/bash "$here/publish-rains3.sh" "$stage" "$tag" "$main" "$agent" "$panel" "$job/release-notes.md" \
        2> >(perl -pe 'BEGIN { $|=1; $p=$ENV{https_proxy} } s/\Q$p\E/[proxy]/g if length $p; s{https?://[^/\s]+\@}{[redacted]\@}g' >&2)
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    set +x
    set -Eeuo pipefail
    umask 077
    [[ ${SLURM_JOB_ID:-} =~ ^[1-9][0-9]*$ && ${https_proxy:-} ]] || exit 2
    job=$(pwd -P)
    here=$job/hpc
    declare -A text=()
    while read -r k v; do text[$k]=$v; done < "$here/login.zh"
    msg() { printf '%s\n' "${text[$1]}"; }
    fail() { msg "$1" >&2; exit 2; }
    stable='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'
    IFS= read -r project < "$job/request"
    private_dir "$project/dist" || fail bad_resume
    release_preflight
    publish_release
fi
