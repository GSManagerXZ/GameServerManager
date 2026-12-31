# Sourced only on the login node, by submit.sh.
export GSM_RELEASE_GIT_URL=https://github.com/GSManagerXZ/GameServerManager.git

release_error() { printf '[release] %s\n' "$*" >&2; fail release_config; }
private_dir() {
    [[ -d $1 && -O $1 && $(realpath -- "$1") == "$1" && $(stat -c %a "$1") == 700 ]]
}
release_git() { online timeout 180s git -c credential.helper= "$@"; }

release_preflight() {
    local cmd
    if private_dir "$project/cache/release-tools"; then export PATH="$project/cache/release-tools:$PATH"; fi
    for cmd in aws jq curl unzip zipinfo sacct squeue; do
        command -v "$cmd" >/dev/null || release_error "Missing login-node tool: $cmd"
    done
    export AWS_PAGER='' AWS_CLI_AUTO_PROMPT=off AWS_EC2_METADATA_DISABLED=true AWS_DEFAULT_REGION=rainyun
    aws s3api put-object --generate-cli-skeleton input | jq -e 'has("IfMatch") and has("IfNoneMatch")' >/dev/null ||
        release_error 'The login-node AWS CLI must support conditional PUT (IfMatch and IfNoneMatch).'
    if [[ ! ${AWS_PROFILE:-}${AWS_DEFAULT_PROFILE:-}${AWS_ACCESS_KEY_ID:-}${AWS_SECRET_ACCESS_KEY:-} ]] &&
        aws configure get aws_access_key_id --profile gsmanager-rains3 >/dev/null 2>&1; then
        export AWS_PROFILE=gsmanager-rains3
    fi
    if [[ ! ${AWS_ACCESS_KEY_ID:-} || ! ${AWS_SECRET_ACCESS_KEY:-} ]]; then
        aws configure get aws_access_key_id >/dev/null && aws configure get aws_secret_access_key >/dev/null ||
            release_error 'RainS3 credentials not found. Run aws configure --profile gsmanager-rains3 or check your AWS overrides, then retry.'
    fi
}

release_body() {
    online curl -q --fail --silent --show-error --proto '=https' --connect-timeout 8 --max-time 25 \
        -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/GSManagerXZ/GameServerManager/releases/tags/$tag" |
        jq -er --arg tag "$tag" 'select(.tag_name == $tag and .draft == false and .prerelease == true and .published_at != null)
            | .body | strings | gsub("\r\n"; "\n")'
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
        if [[ $action == submit ]]; then
            git cat-file -e "$main:.github/scripts/receive-release-assets.ps1" ||
                release_error 'The tag predates the HPC-to-GitHub workflow. Use a new approved tag; never move this tag.'
        fi
        current=$(release_git ls-remote --exit-code "$GSM_RELEASE_GIT_URL" "refs/tags/$tag" "refs/tags/$tag^{}" </dev/null) ||
            release_error 'Cannot confirm the remote tag.'
        expected="$tag_oid"$'\t'"refs/tags/$tag"
        if [[ $tag_oid != "$main" ]]; then expected+=$'\n'"$main"$'\t'"refs/tags/$tag^{}"; fi
        [[ $current == "$expected" ]] || release_error 'The tag or its target changed during fetch.'
        if [[ $tag_oid != "$main" ]]; then
            release_notes=$(git cat-file tag "$tag_oid" | sed '1,/^$/d; /^-----BEGIN .*SIGNATURE-----$/,$d')
        elif [[ $action == submit ]]; then
            release_notes=$(release_body) || release_error 'Cannot read the matching published GitHub Pre-release body; check the Release and retry.'
        fi
        if [[ $tag_oid != "$main" || $action == submit ]]; then
            ((${#release_notes} < 65536)) && grep -Fxq -- "${text[notes_changes]}" <<< "$release_notes" &&
                grep -Fxq -- "${text[notes_update]}" <<< "$release_notes" || release_error 'Reviewed release notes with both required sections are missing or exceed 64 KiB.'
        fi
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
    private_dir "$job" && read_receipt || fail bad_resume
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

read_resume() {
    release_preflight
    wait_and_publish
}

wait_and_publish() {
    read_release_record
    msg release_wait
    local rows id row_state row_code state code seen queued last= failed=0
    while :; do
        seen=
        if rows=$(slurm timeout 30s sacct "${cluster_args[@]+"${cluster_args[@]}"}" -n -P -j "$number" -o JobIDRaw,State%32,ExitCode); then
            while IFS='|' read -r id row_state row_code; do
                [[ $id == "$number" ]] || continue
                [[ ! $seen ]] || release_error "Ambiguous Slurm accounting for job $number."
                seen=1
                state=${row_state%% *}; state=${state%+}; code=$row_code
                if [[ $state/$code != "$last" ]]; then
                    last=$state/$code
                    printf 'Slurm %s: %s\n' "$number" "$last"
                fi
            done <<< "$rows"
        fi
        if [[ $seen ]]; then
            failed=0
            case $state in
                COMPLETED) [[ $code == 0:0 ]] || fail release_job_failed; break;;
                BOOT_FAIL|CANCELLED|DEADLINE|FAILED|NODE_FAIL|OUT_OF_MEMORY|PREEMPTED|REVOKED|SPECIAL_EXIT|TIMEOUT) fail release_job_failed;;
            esac
        elif queued=$(slurm timeout 30s squeue "${cluster_args[@]+"${cluster_args[@]}"}" -h -j "$number" -o '%i' 2>/dev/null) &&
            grep -Fxq -- "$number" <<< "$queued"; then
            failed=0
        else
            failed=$((failed+1))
            ((failed < 20)) || release_error "Slurm cannot locate job $number in the queue or accounting; verify it before resuming."
        fi
        sleep 15
    done
    msg release_upload
    trap 'rc=$?; printf "[release] %s:%s status %s\n" "${BASH_SOURCE[0]}" "$LINENO" "$rc" >&2; msg release_config >&2' ERR
    (
        flock -x -w 300 9 || release_error 'Another login process is uploading to RainS3; resume this job later.'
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
    online env TAG_OID="$tag_oid" /bin/bash "$here/publish-rains3.sh" "$stage" "$tag" "$main" "$agent" "$panel" "$job/release-notes.md"
)
