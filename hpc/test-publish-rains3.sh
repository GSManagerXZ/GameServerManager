#!/usr/bin/env bash
set -euo pipefail

script=$(cd -- "$(dirname -- "$0")" && pwd -P)/publish-rains3.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export STATE=$tmp/state
export MAIN_SHA=1111111111111111111111111111111111111111
export TAG_OID=4444444444444444444444444444444444444444
export GSM_RELEASE_GIT_URL=https://github.com/GSManagerXZ/GameServerManager.git
agent=2222222222222222222222222222222222222222
panel=3333333333333333333333333333333333333333
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE GH_TOKEN GITHUB_REPOSITORY
export AWS_DEFAULT_REGION=rainyun
export GSM_S3_BUCKET=fixture
export GSM_S3_ENDPOINT=https://storage.invalid GSM_S3_PREFIX=fixture GSM_S3_PUBLIC_BASE=https://public.invalid/%E5%8F%91%E5%B8%83
mkdir -p "$STATE" "$tmp/bin"
export PATH="$tmp/bin:$PATH"

if grep -Eq 'GH_TOKEN|GITHUB_REPOSITORY|(^|[[:space:]])gh([[:space:]]|$)|verify_github_release|github\.md' "$script"; then
    printf '发布脚本仍包含 GitHub Release 或 gh CLI 逻辑。\n' >&2
    exit 1
fi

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
            else
                printf 'source-get:%s\n' "$key" >> "$STATE/events"
                cp -- "$object" "$out"
            fi
            ;;
        put-object)
            if [[ ${FAIL_PUT-} == "$key" ]]; then printf 'temporary failure\n' >&2; exit 254; fi
            if [[ ${CONTEST_PUT-} == "$key" ]]; then
                # 竞争写在本次 HEAD 之后、条件 PUT 生效前修改同一键。
                mkdir -p -- "$(dirname -- "$object")"
                printf 'concurrent writer\n' > "$object"
                if [[ -f $object.metadata ]]; then
                    jq '.ETag="\"0000\""' "$object.metadata" > "$object.metadata.next"
                    mv -- "$object.metadata.next" "$object.metadata"
                fi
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
            if [[ -n ${MOVE_TAG_AFTER_PUT-} && $MOVE_TAG_AFTER_PUT == "$key" && -f $STATE/tag.next ]]; then
                mv -f -- "$STATE/tag.next" "$STATE/tag"
                printf 'tag-move:%s\n' "$key" >> "$STATE/events"
            fi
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
git)
    printf 'git:%s\n' "$*" >> "$STATE/git-events"
    if [[ ${GIT_FAIL-} == 1 ]]; then printf 'fatal: fixture git failure\n' >&2; exit 128; fi
    if [[ $1 == -c && $2 == credential.helper= ]]; then shift 2; fi
    [[ $1 == ls-remote && $2 == --exit-code && $# == 5 ]] || exit 99
    [[ $3 == "$GSM_RELEASE_GIT_URL" && $4 == refs/tags/* && $5 == "$4^{}" ]] || exit 99
    read -r oid peeled < "$STATE/tag"
    printf '%s\t%s\n' "$oid" "$4"
    if [[ ${GIT_LIGHTWEIGHT-} != 1 ]]; then printf '%s\t%s^{}\n' "$peeled" "$4"; fi
    ;;
gh)
    printf 'gh:%s\n' "$*" >> "$STATE/gh-events"
    printf '不应调用 gh。\n' >&2
    exit 97
    ;;
*) exit 99 ;;
esac
MOCK
for command in aws curl gh git; do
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

tag_state() { printf '%s %s\n' "$TAG_OID" "$MAIN_SHA" > "$1/tag"; }
run() { bash "$script" "$tmp/$1" "$1" "$MAIN_SHA" "$agent" "$panel" "$tmp/$1/notes.md"; }
expect_failure() {
    local fragment=$1; shift
    if "$@" > "$tmp/failure" 2>&1; then printf '本应失败：%s\n' "$*" >&2; exit 1; fi
    if ! grep -Fq -- "$fragment" "$tmp/failure"; then cat "$tmp/failure" >&2; exit 1; fi
}

first=v1.2.0-rc.1
fixture "$first"
tag_state "$STATE"
inventory="$tmp/$first/windows-x86_64/inventory.json"
cp -- "$inventory" "$tmp/legacy-inventory.json"
jq '.layoutVersion=2' "$tmp/legacy-inventory.json" > "$inventory"
expect_failure '发行 ZIP 无法读取' run "$first"
[[ ! -e $STATE/events && ! -e $STATE/gh-events ]]
cp -- "$tmp/legacy-inventory.json" "$inventory"

# 标签格式、对象和 peeled commit 都必须匹配，且只使用只读 Git 查询。
TAG_OID=5555555555555555555555555555555555555555 expect_failure '对象 ID 与审阅时锁定的 TAG_OID 不同' run "$first"
[[ ! -e $STATE/events ]]
printf '%s %s\n' "$TAG_OID" 9999999999999999999999999999999999999999 > "$STATE/tag"
expect_failure '远端标签解析出的提交与本次主仓提交不一致' run "$first"
[[ ! -e $STATE/events ]]
tag_state "$STATE"
GIT_LIGHTWEIGHT=1 expect_failure '远端标签解析出的提交与本次主仓提交不一致' run "$first"
[[ ! -e $STATE/events ]]
lightweight=$tmp/lightweight
mkdir -p "$lightweight/store"
printf '%s %s\n' "$MAIN_SHA" "$MAIN_SHA" > "$lightweight/tag"
STATE=$lightweight GIT_LIGHTWEIGHT=1 TAG_OID=$MAIN_SHA run "$first"
[[ $(jq -r '.commits.tagObject' "$lightweight/store/latest/release.json") == "$MAIN_SHA" ]]
GIT_FAIL=1 expect_failure '无法通过只读 Git 查询核对发布标签' run "$first"
[[ ! -e $STATE/events ]]
for url in \
    'http://github.com/GSManagerXZ/GameServerManager.git' \
    'https://github.com/other/GameServerManager.git' \
    'https://evil.invalid/GSManagerXZ/GameServerManager.git' \
    'https://github.com/GSManagerXZ/GameServerManager.git/' \
    'https://github.com/GSManagerXZ/GSM-agent.git'; do
    GSM_RELEASE_GIT_URL="$url" expect_failure '受信任的主仓 GitHub HTTPS 地址' run "$first"
done
[[ ! -e $STATE/events ]]

# 公网校验失败时，不能写版本索引；用同一批载荷恢复。
export FAIL_PUBLIC=latest/linux-x86_64/plugins/SOURCE.txt
expect_failure '大小或 SHA-256 不匹配' run "$first"
grep -Fq '下载对象可能混合新旧内容' "$tmp/failure"
[[ ! -e $STATE/store/latest/release.json && ! -e $STATE/gh-events ]]
unset FAIL_PUBLIC
run "$first"
jq -e --arg tag "$first" --arg agent "$agent" --arg main "$MAIN_SHA" --arg tagObject "$TAG_OID" \
    --arg base "$GSM_S3_PUBLIC_BASE" '
  .tag == $tag and .prerelease == true and .commits.agent == $agent and .commits.main == $main and
  .commits.tagObject == $tagObject and (.agentSourceUrl | endswith($agent)) and
  .platforms[0].suite.url == ($base + "/latest/gsmanager-windows-x86_64.zip") and
  (.platforms[1].plugins[0] | .id == "demo.echo" and .version == "1.2.3" and .bytes > 0 and
    .url == ($base + "/latest/linux-x86_64/plugins/gsm-plugin-demo.echo-linux-x86_64.tar.gz")) and
  (.platforms[0].attachments | length == 2)
' "$STATE/store/latest/release.json" >/dev/null
# 只写 RainS3 对象；不得调用 gh、不得留下 GitHub Release 状态或事件。
[[ ! -e $STATE/gh-events && ! -e $STATE/$first.github && ! -e $STATE/store/releases ]]
if grep -Eqv '^(put|get|source-get):' "$STATE/events"; then printf '出现非 S3 操作事件。\n' >&2; exit 1; fi
[[ $(grep -c '^put:fixture/latest/gsmanager-windows-x86_64.zip$' "$STATE/events") == 2 ]]
[[ $(grep '^put:' "$STATE/events" | tail -1) == put:fixture/latest/release.json ]]
puts_before=$(grep -c '^put:' "$STATE/events")
run "$first"
[[ $(grep -c '^put:' "$STATE/events") == "$((puts_before+10))" && ! -e $STATE/gh-events ]]

# 同标签直接覆盖，既不下载旧套件核对哈希，也不跳过相同文件。
printf 'unexpected bytes\n' > "$STATE/store/latest/linux-x86_64/plugins/SOURCE.txt"
printf '更新说明\n' >> "$tmp/$first/notes.md"
puts_before=$(grep -c '^put:' "$STATE/events")
run "$first"
[[ $(grep -c '^put:' "$STATE/events") == "$((puts_before+10))" ]]
awk '/^source-get:/ && $0 != "source-get:fixture/latest/release.json" { exit 1 }' "$STATE/events"
cmp "$tmp/$first/linux-x86_64/plugins/SOURCE.txt" "$STATE/store/latest/linux-x86_64/plugins/SOURCE.txt"
notes_sha=$(sha256sum < "$tmp/$first/notes.md")
[[ $(jq -r '.releaseNotes.sha256' "$STATE/store/latest/release.json") == "${notes_sha%% *}" ]]
[[ $(grep '^put:' "$STATE/events" | tail -1) == put:fixture/latest/release.json ]]

# 写入其他对象期间标签移动或改指其他提交，必须在写索引前停止。
tagmove=$tmp/tagmove
mkdir -p "$tagmove"
tag_state "$tagmove"
printf '%s %s\n' 8888888888888888888888888888888888888888 "$MAIN_SHA" > "$tagmove/tag.next"
export MOVE_TAG_AFTER_PUT=fixture/latest/gsmanager-windows-x86_64.zip
STATE=$tagmove expect_failure '对象 ID 与审阅时锁定的 TAG_OID 不同' run "$first"
[[ ! -e $tagmove/store/latest/release.json && ! -e $tagmove/gh-events ]]
grep -Fq 'tag-move:' "$tagmove/events"
tagmove2=$tmp/tagmove2
mkdir -p "$tagmove2"
tag_state "$tagmove2"
printf '%s %s\n' "$TAG_OID" 9999999999999999999999999999999999999999 > "$tagmove2/tag.next"
STATE=$tagmove2 expect_failure '远端标签解析出的提交与本次主仓提交不一致' run "$first"
[[ ! -e $tagmove2/store/latest/release.json && ! -e $tagmove2/gh-events ]]
grep -Fq 'tag-move:' "$tagmove2/events"
unset MOVE_TAG_AFTER_PUT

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
[[ $(grep -c '^put:' "$STATE/events") == "$puts_before" && ! -e $STATE/gh-events ]]
windows_puts=$(grep -c '^put:fixture/latest/gsmanager-windows-x86_64.zip$' "$STATE/events")
run v1.2.0-rc.10
[[ $(jq -r '.tag' "$STATE/store/latest/release.json") == v1.2.0-rc.10 ]]
[[ $(grep -c '^put:fixture/latest/gsmanager-windows-x86_64.zip$' "$STATE/events") == "$((windows_puts+1))" ]]
run v1.2.0
[[ $(jq -r '.tag' "$STATE/store/latest/release.json") == v1.2.0 ]]
[[ $(jq -r '.commits.tagObject' "$STATE/store/latest/release.json") == "$TAG_OID" ]]

# 旧索引没有 commits.tagObject，仍可用于发现退役键和比较版本；不扫桶或删除。
fixture v1.10.0 demo.identity
puts_before=$(grep -c '^put:' "$STATE/events")
cp -- "$STATE/store/latest/release.json" "$tmp/original-index"
jq 'del(.commits.tagObject)' "$tmp/original-index" > "$tmp/legacy-index"
cp -- "$tmp/legacy-index" "$STATE/store/latest/release.json"
jq -e '(.commits | has("tagObject") | not)' "$STATE/store/latest/release.json" >/dev/null
# 未登记的 URL 仍不属于受控对象路径。
jq '.platforms[0].plugins[0].url = "https://wrong.invalid/untrusted"' "$tmp/legacy-index" > "$STATE/store/latest/release.json"
expect_failure '已有最新索引不完整或包含非受控对象路径' run v1.10.0
cp -- "$tmp/legacy-index" "$STATE/store/latest/release.json"
expect_failure 'fixture/latest/windows-x86_64/plugins/gsm-plugin-demo.echo-windows-x86_64.zip' run v1.10.0
grep -Fq 'fixture/latest/linux-x86_64/plugins/gsm-plugin-demo.echo-linux-x86_64.tar.gz' "$tmp/failure"
[[ $(grep -c '^put:' "$STATE/events") == "$puts_before" && ! -e $STATE/gh-events ]]
mv -- "$STATE/store/latest/windows-x86_64/plugins/gsm-plugin-demo.echo-windows-x86_64.zip" "$tmp/retired-windows"
mv -- "$STATE/store/latest/linux-x86_64/plugins/gsm-plugin-demo.echo-linux-x86_64.tar.gz" "$tmp/retired-linux"
run v1.10.0
[[ $(jq -r '.tag' "$STATE/store/latest/release.json") == v1.10.0 ]]
[[ $(jq -r '.commits.tagObject' "$STATE/store/latest/release.json") == "$TAG_OID" ]]

fixture v2.0.0
mkdir -- "$tmp/race"
tag_state "$tmp/race"
export CONTEST_PUT=fixture/latest/gsmanager-windows-x86_64.zip
STATE=$tmp/race expect_failure '条件写发生冲突' run v2.0.0
[[ ! -e $tmp/race/store/latest/release.json && ! -e $tmp/race/gh-events ]]
[[ $(<"$tmp/race/store/${CONTEST_PUT#fixture/}") == 'concurrent writer' ]]
expect_failure '条件写发生冲突' run v1.10.0
[[ $(<"$STATE/store/${CONTEST_PUT#fixture/}") == 'concurrent writer' ]]
unset CONTEST_PUT

fixture v2.0.1
inventory=$tmp/v2.0.1/windows-x86_64/inventory.json
jq '.plugins[0].file = "plugins/../outside.zip"' "$inventory" > "$tmp/invalid-inventory"
cp -- "$tmp/invalid-inventory" "$inventory"
expect_failure '插件对象路径' run v2.0.1
[[ $(jq -r '.tag' "$STATE/store/latest/release.json") == v1.10.0 && ! -e $STATE/gh-events ]]
printf '发布脚本回归通过。\n'
