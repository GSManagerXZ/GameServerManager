#!/usr/bin/env bash
set -euo pipefail

script=$(cd -- "$(dirname -- "$0")" && pwd -P)/publish-release.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export STATE=$tmp/state
export MAIN_SHA=1111111111111111111111111111111111111111
export REMOTE_TAG_OID=4444444444444444444444444444444444444444 TAG_OID=4444444444444444444444444444444444444444
agent=2222222222222222222222222222222222222222
panel=3333333333333333333333333333333333333333
export AWS_ACCESS_KEY_ID=local-fake-key AWS_SECRET_ACCESS_KEY=local-fake-secret AWS_DEFAULT_REGION=rainyun
export GH_TOKEN=local-fake-token GITHUB_REPOSITORY=fixture/repo GSM_S3_BUCKET=fixture
export GSM_S3_ENDPOINT=https://storage.invalid GSM_S3_PREFIX=fixture GSM_S3_PUBLIC_BASE=https://public.invalid/%E5%8F%91%E5%B8%83
mkdir -p "$STATE" "$tmp/bin"
export PATH="$tmp/bin:$PATH"

cat > "$tmp/mock" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case ${0##*/} in
aws)
    while [[ $1 != s3api ]]; do shift; done
    shift
    action=$1; shift
    key= body= mime= disposition= tag= none= match= out=
    while (($#)); do
        case $1 in
            --bucket|--cache-control) shift ;;
            --key) key=$2; shift ;;
            --body) body=$2; shift ;;
            --content-type) mime=$2; shift ;;
            --content-disposition) disposition=$2; shift ;;
            --metadata) tag=${2#gsm-tag=}; shift ;;
            --if-none-match) none=$2; shift ;;
            --if-match) match=$2; shift ;;
            *) out=$1 ;;
        esac
        shift
    done
    object=$STATE/store/${key#fixture/}
    case $action in
        head-object|get-object)
            if [[ ! -f $object ]]; then printf 'An error occurred (404)\n' >&2; exit 254; fi
            if [[ $action == head-object ]]; then jq -c . "$object.metadata"
            else cp -- "$object" "$out"; fi
            ;;
        put-object)
            if [[ ${FAIL_PUT-} == "$key" ]]; then printf 'temporary failure\n' >&2; exit 254; fi
            if [[ ${CONTEST_PUT-} == "$key" && ! -f $object ]]; then
                # 竞争写在本次 HEAD 之后、条件 PUT 生效前占用同一键。
                mkdir -p -- "$(dirname -- "$object")"
                printf 'concurrent writer\n' > "$object"
                printf 'rival:%s\n' "$key" >> "$STATE/events"
            fi
            if [[ $none == '*' ]]; then
                if [[ -f $object ]]; then printf 'An error occurred (PreconditionFailed)\n' >&2; exit 254; fi
            elif [[ -z $match || ! -f $object || $(jq -r '.ETag' "$object.metadata") != "$match" ]]; then
                printf 'An error occurred (PreconditionFailed)\n' >&2; exit 254
            fi
            mkdir -p -- "$(dirname -- "$object")"
            cp -- "$body" "$object"
            sum=$(sha256sum < "$object")
            jq -n --arg tag "$tag" --arg etag "\"${sum%% *}\"" --argjson size "$(stat -c '%s' -- "$object")" \
                --arg mime "$mime" --arg disposition "$disposition" \
                '{Metadata:{"gsm-tag":$tag},ETag:$etag,ContentLength:$size,ContentType:$mime,ContentDisposition:$disposition}' > "$object.metadata"
            printf 'put:%s\n' "$key" >> "$STATE/events"
            ;;
        *) exit 99 ;;
    esac
    ;;
curl)
    output=
    while (($# > 1)); do
        case $1 in --output) output=$2; shift ;; esac
        shift
    done
    [[ $1 == "$GSM_S3_PUBLIC_BASE/"* && -n $output ]] || exit 99
    object=${1#"$GSM_S3_PUBLIC_BASE/"}
    printf 'get:%s\n' "$object" >> "$STATE/events"
    if [[ ${FAIL_PUBLIC-} == "$object" ]]; then
        printf 'corrupt public response\n' > "$output"; printf 200
    elif [[ -f $STATE/store/$object ]]; then
        cp -- "$STATE/store/$object" "$output"; printf 200
    else
        : > "$output"; printf 404
    fi
    ;;
gh)
    if [[ $1 == api ]]; then
        tag=${2##*/}
        case $2 in
            repos/fixture/repo/git/ref/tags/*)
                jq -n --arg tag "$tag" --arg sha "$REMOTE_TAG_OID" '{ref:("refs/tags/"+$tag),object:{type:"tag",sha:$sha}}'
                ;;
            "repos/fixture/repo/git/tags/$REMOTE_TAG_OID")
                jq -n --arg sha "$MAIN_SHA" '{object:{type:"commit",sha:$sha}}'
                ;;
            repos/fixture/repo/releases/tags/*)
                if [[ -f $STATE/$tag.github ]]; then jq -c . "$STATE/$tag.github"
                else printf 'gh: Not Found (HTTP 404)\n' >&2; exit 1; fi
                ;;
            *) exit 99 ;;
        esac
    elif [[ $1 == release && $2 == create ]]; then
        tag=$3
        shift 3
        latest= prerelease=false body= verify=false
        while (($#)); do
            case $1 in
                --notes-file) body=$2; shift ;;
                --repo|--title) shift ;;
                --verify-tag) verify=true ;;
                --latest|--latest=false) latest=$1 ;;
                --prerelease) prerelease=true ;;
                *) exit 99 ;;
            esac
            shift
        done
        [[ -n $latest && $verify == true && -s $body && ! -f $STATE/$tag.github ]] || exit 99
        jq -n --arg tag "$tag" --argjson prerelease "$prerelease" --rawfile body "$body" \
            '{tag_name:$tag,prerelease:$prerelease,draft:false,body:$body,assets:[]}' > "$STATE/$tag.github"
        printf 'github:%s:%s:%s\n' "$tag" "$prerelease" "$latest" >> "$STATE/events"
    else exit 99; fi
    ;;
*) exit 99 ;;
esac
MOCK
for command in aws curl gh; do
    cp -- "$tmp/mock" "$tmp/bin/$command"
    chmod +x -- "$tmp/bin/$command"
done

fixture() {
    local tag=$1 id=${2-demo.echo} platform suffix dir ext file outer h p
    mkdir -p "$tmp/$tag"
    printf '本版说明：%s\n' "$tag" > "$tmp/$tag/notes.md"
    for platform in windows linux; do
        suffix=$platform-x86_64
        dir=$tmp/$tag/$suffix
        ext=zip
        [[ $platform != linux ]] || ext=tar.gz
        file=plugins/gsm-plugin-$id-1.2.3-$suffix.$ext
        outer=gsmanager-$suffix.zip
        mkdir -p "$dir/plugins"
        printf 'suite:%s:%s\n' "$tag" "$platform" > "$dir/$outer"
        printf 'plugin:%s:%s\n' "$tag" "$platform" > "$dir/$file"
        printf 'License\n' > "$dir/plugins/LICENSE-GSM-agent.txt"
        printf 'Source\n' > "$dir/plugins/SOURCE.txt"
        h=$(sha256sum < "$dir/$outer"); p=$(sha256sum < "$dir/$file")
        jq -n --arg platform "$platform" --arg suiteSha256 "${h%% *}" --arg file "$file" --arg sha256 "${p%% *}" --arg id "$id" \
            '{platform:$platform,arch:"x86_64",suiteSha256:$suiteSha256,plugins:[{id:$id,version:"1.2.3",file:$file,sha256:$sha256}]}' > "$dir/inventory.json"
    done
}

run() { bash "$script" "$tmp/$1" "$1" "$MAIN_SHA" "$agent" "$panel" "$tmp/$1/notes.md"; }
expect_failure() {
    local fragment=$1; shift
    if "$@" > "$tmp/failure" 2>&1; then printf '本应失败：%s\n' "$*" >&2; exit 1; fi
    if ! grep -Fq -- "$fragment" "$tmp/failure"; then cat "$tmp/failure" >&2; exit 1; fi
}

first=v1.2.0-rc.1
fixture "$first"
inventory="$tmp/$first/windows-x86_64/inventory.json"
cp -- "$inventory" "$tmp/legacy-inventory.json"
jq '.layoutVersion=2' "$tmp/legacy-inventory.json" > "$inventory"
expect_failure '发行 ZIP 无法读取' run "$first"
[[ ! -e $STATE/events && ! -e $STATE/$first.github ]]
cp -- "$tmp/legacy-inventory.json" "$inventory"
TAG_OID=5555555555555555555555555555555555555555 expect_failure '对象 ID 与审阅时锁定的 TAG_OID 不同' run "$first"
[[ ! -e $STATE/events && ! -e $STATE/$first.github ]]
# 公网校验失败时，不能写版本索引或 GitHub Release；用同一批载荷恢复。
export FAIL_PUBLIC=latest/linux-x86_64/plugins/SOURCE.txt
expect_failure '大小或 SHA-256 不匹配' run "$first"
grep -Fq '下载对象可能混合新旧内容' "$tmp/failure"
[[ ! -e $STATE/store/latest/release.json && ! -e $STATE/$first.github ]]
unset FAIL_PUBLIC
run "$first"
jq -e --arg tag "$first" --arg agent "$agent" --arg base "$GSM_S3_PUBLIC_BASE" '
  .tag == $tag and .prerelease == true and .commits.agent == $agent and (.agentSourceUrl | endswith($agent)) and
  .platforms[0].suite.url == ($base + "/latest/gsmanager-windows-x86_64.zip") and
  (.platforms[1].plugins[0] | .id == "demo.echo" and .version == "1.2.3" and .bytes > 0 and
    .url == ($base + "/latest/linux-x86_64/plugins/gsm-plugin-demo.echo-linux-x86_64.tar.gz")) and
  (.platforms[0].attachments | length == 2)
' "$STATE/store/latest/release.json" >/dev/null
grep -Fqx "github:$first:true:--latest=false" "$STATE/events"
jq -e --arg agent "$agent" '.body | contains("Agent 构建提交：`" + $agent + "`。") and (contains("源码下载地址") and (contains("/GSM-agent/tree/") | not))' "$STATE/$first.github" >/dev/null
[[ $(grep -c '^put:fixture/latest/gsmanager-windows-x86_64.zip$' "$STATE/events") == 1 ]]
[[ ! -e $STATE/store/releases ]]
run "$first"
[[ $(grep -Fc "github:$first:" "$STATE/events") == 1 ]]

# 同标签的不同本地内容或不同既有 GitHub 正文均不允许覆盖。
cp -- "$STATE/$first.github" "$tmp/original-github"
jq '.body += "变更"' "$tmp/original-github" > "$STATE/$first.github"
expect_failure '已有 Release 与本次' run "$first"
cp -- "$tmp/original-github" "$STATE/$first.github"
cp -- "$STATE/store/latest/linux-x86_64/plugins/SOURCE.txt" "$tmp/original-source"
printf 'unexpected bytes\n' > "$STATE/store/latest/linux-x86_64/plugins/SOURCE.txt"
puts_before=$(grep -c '^put:' "$STATE/events")
expect_failure '与同标签对象的大小或 SHA-256 不同' run "$first"
[[ $(grep -c '^put:' "$STATE/events") == "$puts_before" ]]
cp -- "$tmp/original-source" "$STATE/store/latest/linux-x86_64/plugins/SOURCE.txt"

# 更新写完 Windows 后中断：旧索引保持原样，较旧、新于半成品的任务都不能把它越过。
fixture v1.2.0-rc.10
export FAIL_PUT=fixture/latest/gsmanager-linux-x86_64.zip
expect_failure '写入对象 latest/gsmanager-linux-x86_64.zip' run v1.2.0-rc.10
grep -Fq '旧索引未写入新版本' "$tmp/failure"
unset FAIL_PUT
[[ $(jq -r '.tag' "$STATE/store/latest/release.json") == "$first" ]]
fixture v1.2.0-rc.9
fixture v1.2.0
puts_before=$(grep -c '^put:' "$STATE/events")
expect_failure '较新版本 v1.2.0-rc.10（可能是部分更新）' run v1.2.0-rc.9
expect_failure '另一批次 v1.2.0-rc.10 的未完成更新' run v1.2.0
[[ $(grep -c '^put:' "$STATE/events") == "$puts_before" && ! -e $STATE/v1.2.0-rc.9.github && ! -e $STATE/v1.2.0.github ]]
run v1.2.0-rc.10
[[ $(jq -r '.tag' "$STATE/store/latest/release.json") == v1.2.0-rc.10 ]]
[[ $(grep -c '^put:fixture/latest/gsmanager-windows-x86_64.zip$' "$STATE/events") == 2 ]]
run v1.2.0
[[ $(jq -r '.tag' "$STATE/store/latest/release.json") == v1.2.0 ]]
grep -Fqx 'github:v1.2.0:false:--latest' "$STATE/events"

# 只检查旧索引登记的退役键，不扫桶或删除；明确缺失后才继续。
fixture v1.10.0 demo.identity
puts_before=$(grep -c '^put:' "$STATE/events")
cp -- "$STATE/store/latest/release.json" "$tmp/original-index"
jq '.platforms[0].plugins[0].url = "https://wrong.invalid/untrusted"' "$tmp/original-index" > "$STATE/store/latest/release.json"
expect_failure '已有最新索引不完整或包含非受控对象路径' run v1.10.0
cp -- "$tmp/original-index" "$STATE/store/latest/release.json"
expect_failure 'fixture/latest/windows-x86_64/plugins/gsm-plugin-demo.echo-windows-x86_64.zip' run v1.10.0
grep -Fq 'fixture/latest/linux-x86_64/plugins/gsm-plugin-demo.echo-linux-x86_64.tar.gz' "$tmp/failure"
[[ $(grep -c '^put:' "$STATE/events") == "$puts_before" && ! -e $STATE/v1.10.0.github ]]
mv -- "$STATE/store/latest/windows-x86_64/plugins/gsm-plugin-demo.echo-windows-x86_64.zip" "$tmp/retired-windows"
mv -- "$STATE/store/latest/linux-x86_64/plugins/gsm-plugin-demo.echo-linux-x86_64.tar.gz" "$tmp/retired-linux"
run v1.10.0
[[ $(jq -r '.tag' "$STATE/store/latest/release.json") == v1.10.0 ]]

fixture v2.0.0
mkdir -- "$tmp/race"
export CONTEST_PUT=fixture/latest/gsmanager-windows-x86_64.zip
STATE=$tmp/race expect_failure '条件写发生冲突' run v2.0.0
[[ ! -e $tmp/race/v2.0.0.github && ! -e $tmp/race/store/latest/release.json ]]
[[ $(<"$tmp/race/store/${CONTEST_PUT#fixture/}") == 'concurrent writer' ]]
unset CONTEST_PUT

fixture v2.0.1
inventory=$tmp/v2.0.1/windows-x86_64/inventory.json
jq '.plugins[0].file = "plugins/../outside.zip"' "$inventory" > "$tmp/invalid-inventory"
cp -- "$tmp/invalid-inventory" "$inventory"
expect_failure '插件对象路径' run v2.0.1
[[ $(jq -r '.tag' "$STATE/store/latest/release.json") == v1.10.0 ]]
printf '发布脚本回归通过。\n'
