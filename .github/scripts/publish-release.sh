#!/usr/bin/env bash
set +x
set -euo pipefail
export LC_ALL=C AWS_PAGER='' AWS_CLI_AUTO_PROMPT=off AWS_EC2_METADATA_DISABLED=true
export AWS_REQUEST_CHECKSUM_CALCULATION=WHEN_REQUIRED AWS_RESPONSE_CHECKSUM_VALIDATION=WHEN_REQUIRED
umask 077

die() { printf '发布失败：%s\n' "$*" >&2; exit 1; }
[[ $# == 6 ]] || die '用法：publish-release.sh <artifact-root> <tag> <main-sha> <agent-sha> <panel-sha> <reviewed-notes.md>'
root_arg=$1 tag=$2 main=$3 agent=$4 panel=$5 notes=$6
stable_re='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
rc_re="${stable_re%\$}-rc\.[1-9][0-9]*\$"
prerelease=false
if [[ $tag =~ $rc_re ]]; then prerelease=true
elif [[ ! $tag =~ $stable_re ]]; then die '标签必须是 v主.次.修订 或 v主.次.修订-rc.N。'; fi
for sha in "$main" "$agent" "$panel"; do
    [[ $sha =~ ^[0-9a-f]{40}$ ]] || die '主仓、Agent 和 Panel 均须提供 40 位小写提交 SHA。'
done
[[ -d $root_arg ]] || die '制品根目录不存在；请恢复同批次制品后重试。'
[[ -f $notes && ! -L $notes && -s $notes ]] || die '审阅说明必须是非空普通文件，而非符号链接。'
root=$(cd -- "$root_arg" && pwd -P) || die '无法解析制品根目录。'
for var in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION GSM_S3_ENDPOINT GSM_S3_BUCKET GSM_S3_PREFIX GSM_S3_PUBLIC_BASE GH_TOKEN GITHUB_REPOSITORY TAG_OID; do
    [[ -n ${!var-} ]] || die "缺少环境变量 $var；配置后可重试。"
done
[[ $TAG_OID =~ ^[0-9a-f]{40}$ ]] || die 'TAG_OID 必须是预检已锁定的 40 位小写附注标签对象 SHA。'
endpoint_re='https://[A-Za-z0-9.-]+(:[0-9]+)?'
public_path_re='(/[A-Za-z0-9_.~/-]*([%][0-9A-Fa-f]{2}[A-Za-z0-9_.~/-]*)*)?'
[[ $GSM_S3_ENDPOINT =~ ^${endpoint_re}/?$ ]] || die 'S3 API 端点必须是 HTTPS 源地址。'
[[ $GSM_S3_PUBLIC_BASE =~ ^${endpoint_re}${public_path_re}$ && $GSM_S3_PUBLIC_BASE != */ && /$GSM_S3_PUBLIC_BASE/ != */../* && /$GSM_S3_PUBLIC_BASE/ != */./* ]] || die '公网基址必须是 HTTPS URL、前缀已百分号编码且不带尾斜线。'
prefix=${GSM_S3_PREFIX%/}
[[ -n $prefix && $prefix != /* && $prefix != */ && $prefix != *//* && $prefix != *\\* && /$prefix/ != */../* && /$prefix/ != */./* && ! $prefix =~ [[:cntrl:]] ]] || die 'S3 对象前缀不合法。'
[[ $GSM_S3_BUCKET =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || die 'S3 桶名不合法。'
[[ $GITHUB_REPOSITORY =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || die 'GitHub 仓库名不合法。'
for tool in aws curl jq sha256sum gh; do
    command -v "$tool" >/dev/null || die "缺少 $tool；安装后可重试。"
done

tmp=$(mktemp -d) || die '无法创建本地发布临时目录。'
write_started=false index_write_started=false index_verified=false
cleanup() {
    local status=$?
    if ((status != 0)) && [[ $write_started == true ]]; then
        if [[ $index_verified == true ]]; then
            printf 'RainS3 最新索引已校验；GitHub Release 仍需核对或重试。\n' >&2
        elif [[ $index_write_started == true ]]; then
            printf '最新对象已开始更新，索引写入结果未确认；核对公网索引与文件 SHA-256 后，用同批制品重试。\n' >&2
        else
            printf '最新对象已开始更新，旧索引未写入新版本，但下载对象可能混合新旧内容；请暂停下载并用同批制品重试。\n' >&2
        fi
    fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'die "本地操作在第 $LINENO 行失败；请核对工具及输入再重试。"' ERR
api="repos/$GITHUB_REPOSITORY"
source_url="https://github.com/GSManagerXZ/GSM-agent/tree/$agent"
base=$GSM_S3_PUBLIC_BASE
aws_cli=(aws --endpoint-url "$GSM_S3_ENDPOINT" --output json s3api)
hash() { local sum; sum=$(sha256sum < "$1") || return; printf '%s\n' "${sum%% *}"; }
size() { stat -c '%s' -- "$1"; }

# 记录本地字节，同时构建公开清单条目；不会从清单接受任意对象路径。
declare -a paths=()
declare -A files sizes hashes media dispositions prior_tags prior_etags
register() {
    local object=$1 file=$2 mime=$3 expected=${4-}
    [[ -f $file && ! -L $file && -s $file ]] || die "缺少有效制品 $object；请恢复同批次的普通文件。"
    paths+=("$object") files[$object]=$file sizes[$object]=$(size "$file") hashes[$object]=$(hash "$file") media[$object]=$mime
    if [[ -n $expected && ${hashes[$object]} != "$expected" ]]; then
        die "$object 与打包清单的 SHA-256 不一致；请重新取回制品。"
    fi
}
entry() {
    local object=$1
    jq -n --arg file "${object##*/}" --arg url "$base/$object" --arg sha256 "${hashes[$object]}" \
        --argjson bytes "${sizes[$object]}" '{file:$file,url:$url,bytes:$bytes,sha256:$sha256}'
}

for platform in windows linux; do
    suffix=$platform-x86_64
    dir=$root/$suffix
    inventory=$dir/inventory.json
    outer=gsmanager-$suffix.zip
    extension=zip
    [[ $platform != linux ]] || extension=tar.gz
    [[ -d $dir && ! -L $dir && -d $dir/plugins && ! -L $dir/plugins && -f $inventory && ! -L $inventory ]] || die "$suffix 缺少目录或 inventory.json，或含符号链接。"
    jq -e -s --arg platform "$platform" --arg suffix "$suffix" --arg extension "$extension" '
        def matches($pattern): type == "string" and test($pattern);
        def sha: matches("\\A[0-9a-f]{64}\\z");
        length == 1 and (.[0] |
            .platform == $platform and .arch == "x86_64" and (.suiteSha256 | sha) and
            ((has("layoutVersion") | not) or .layoutVersion == 2) and
            (.plugins | type == "array" and length > 0 and
                all(.[];
                    (.id | matches("\\A[A-Za-z0-9][A-Za-z0-9._-]*\\z")) and
                    (.version | matches("\\A[0-9][A-Za-z0-9.+-]*\\z")) and (.sha256 | sha) and
                    .file == ("plugins/gsm-plugin-" + .id + "-" + (.version | gsub("\\+"; "-")) + "-" + $suffix + "." + $extension)) and
                ([.[].id] | length == (unique | length)) and ([.[].file] | length == (unique | length))))
    ' "$inventory" >/dev/null 2>&1 || die "$suffix 的 inventory.json 字段、插件对象路径或唯一性不符合约定。"
    object=latest/$outer
    register "$object" "$dir/$outer" application/zip "$(jq -r '.suiteSha256' "$inventory")"
    if [[ $(jq -r '.layoutVersion // 1' "$inventory") == 2 ]]; then
        expected_main="gsmanager-$suffix.$extension"
        combo_entry='web-upgrade/file-components-linux-x86_64.tar.gz'
        zipinfo -l "$dir/$outer" > "$tmp/suite-layout" || die "$suffix 的发行 ZIP 无法读取。"
        # zipinfo 的压缩方式列为 stor；拒绝重复、目录或有解压转换的子包。
        awk -v name="$expected_main" '$NF==name { n++; if ($(NF-3) != "stor" || $4 <= 0 || $1 !~ /^-/) bad=1 } END { exit !(n==1 && !bad) }' "$tmp/suite-layout" ||
            die "$suffix 缺少唯一未压缩的签名内包。"
        if [[ $platform == linux ]]; then
            awk -v name="$combo_entry" '$NF==name { n++; if ($(NF-3) != "stor" || $4 <= 0 || $1 !~ /^-/) bad=1 } END { exit !(n==1 && !bad) }' "$tmp/suite-layout" ||
                die 'Linux 套件缺少唯一未压缩的文件组件组合。'
            expected_combo=$(jq -er '.plugins[] | select(.id=="file.manager") | .sha256' "$inventory") || die '缺少同批文件管理插件的摘要。'
            actual_combo=$(unzip -p "$dir/$outer" "$combo_entry" | sha256sum) || die '读取套件内文件组件组合失败。'
            [[ ${actual_combo%% *} == "$expected_combo" ]] || die 'Linux 文件组件组合与同批签名独立包摘要不同。'
        else
            awk -v name="$combo_entry" '$NF==name { bad=1 } END { exit bad }' "$tmp/suite-layout" || die 'Windows 套件不可包含 Linux 文件组合。'
        fi
    fi
    dispositions[$object]="attachment; filename=\"$outer\""
    entry "$object" > "$tmp/$platform.suite"
    jq -r '.plugins | sort_by(.id)[] | [.id,.version,.file,.sha256] | @tsv' "$inventory" > "$tmp/inventory.tsv"
    : > "$tmp/plugins.jsonl"
    declare -A indexed=()
    while IFS=$'\t' read -r id version file digest; do
        object=latest/$suffix/plugins/gsm-plugin-$id-$suffix.$extension
        register "$object" "$dir/$file" application/octet-stream "$digest"
        indexed[$file]=1
        entry "$object" | jq --arg id "$id" --arg version "$version" --arg artifactFile "${file##*/}" \
            '. + {id:$id,version:$version,artifactFile:$artifactFile}' >> "$tmp/plugins.jsonl"
    done < "$tmp/inventory.tsv"
    : > "$tmp/attachments.jsonl"
    for file in plugins/LICENSE-GSM-agent.txt plugins/SOURCE.txt; do
        object=latest/$suffix/$file
        register "$object" "$dir/$file" 'text/plain; charset=utf-8'
        indexed[$file]=1
        entry "$object" >> "$tmp/attachments.jsonl"
    done
    # 清单漏列的独立包也视为输入不一致，不发布不完整的软件源。
    shopt -s nullglob dotglob
    for file in "$dir/plugins/"*; do
        name=${file##*/}
        [[ $name =~ ^[A-Za-z0-9_.-]+$ ]] || die "$suffix 的插件目录含非法文件名。"
        [[ ${indexed[plugins/$name]-} ]] || die "$suffix 的插件目录含未登记文件：$name。"
    done
    shopt -u nullglob dotglob
    jq -n --arg platform "$platform" --slurpfile suite "$tmp/$platform.suite" \
        --slurpfile plugins "$tmp/plugins.jsonl" --slurpfile attachments "$tmp/attachments.jsonl" \
        '{platform:$platform,arch:"x86_64",suite:$suite[0],plugins:$plugins,attachments:$attachments}' > "$tmp/$platform.json"
done

cp -- "$notes" "$tmp/RELEASE-NOTES.md"
notes_object=latest/RELEASE-NOTES.md
register "$notes_object" "$tmp/RELEASE-NOTES.md" 'text/markdown; charset=utf-8'
entry "$notes_object" > "$tmp/notes.json"
jq -n --arg tag "$tag" --argjson prerelease "$prerelease" --arg main "$main" --arg agent "$agent" \
    --arg panel "$panel" --arg agentSourceUrl "$source_url" --slurpfile windows "$tmp/windows.json" \
    --slurpfile linux "$tmp/linux.json" --slurpfile notes "$tmp/notes.json" \
    '{schemaVersion:1,tag:$tag,prerelease:$prerelease,commits:{main:$main,agent:$agent,panel:$panel},
      agentSourceUrl:$agentSourceUrl,releaseNotes:$notes[0],platforms:[$windows[0],$linux[0]]}' > "$tmp/release.json"
index=latest/release.json
register "$index" "$tmp/release.json" 'application/json; charset=utf-8'

# GitHub 保留版本说明；下载和校验链接始终指向当前发行，不承诺历史制品仍可下载。
jq -Rrs 'gsub("\r\n"; "\n") | sub("\n+$"; "")' "$tmp/RELEASE-NOTES.md" > "$tmp/github.md"
cat >> "$tmp/github.md" <<EOF

## 下载当前最新版

以下链接始终指向当前最新版（可能是预发行），并不保存本页的历史制品。安装前请核对当前索引的版本和 SHA-256。

- [Windows x86_64 离线套件]($base/latest/gsmanager-windows-x86_64.zip)
- [Linux x86_64 离线套件]($base/latest/gsmanager-linux-x86_64.zip)

## 校验与构建提交

- [当前最新版索引：SHA-256、文件大小、独立插件及提交]($base/$index)
- 本页版本的 Agent 构建提交：\`$agent\`。索引中的仓库地址用于溯源，不是公开源码下载地址。
EOF

verify_github_release() {
    jq -e --arg tag "$tag" --argjson prerelease "$prerelease" --rawfile body "$tmp/github.md" '
        def normalized: gsub("\r\n"; "\n") | sub("\n+$"; "");
        .tag_name == $tag and .prerelease == $prerelease and .draft == false and .assets == [] and
        (.body | type == "string" and normalized == ($body | normalized))
    ' "$1" >/dev/null 2>&1 || die 'GitHub 已有 Release 与本次版本、状态、正文或链接不符；停止发布，不覆盖已有 Release。'
}
github_exists=false
if gh api "$api/releases/tags/$tag" > "$tmp/github.json" 2> "$tmp/gh.err"; then
    verify_github_release "$tmp/github.json"
    github_exists=true
elif ! grep -Eq '^gh: .*\(HTTP 404\)$' "$tmp/gh.err"; then
    die '不能确认 GitHub Release 是否存在；检查仓库权限或网络后重试。'
fi

# 在网络写入前核对标签对象既未移动、也未被同提交上的新标签替换。
verify_pinned_tag() {
    gh api "$api/git/ref/tags/$tag" > "$tmp/tag.json" 2> "$tmp/gh.err" || die 'GitHub 上找不到可读的发布标签；核对标签及令牌权限后重试。'
    jq -e --arg tag "$tag" --arg oid "$TAG_OID" '.ref == ("refs/tags/" + $tag) and .object.type == "tag" and .object.sha == $oid' \
        "$tmp/tag.json" >/dev/null 2>&1 || die '远端附注标签的对象 ID 与审阅时锁定的 TAG_OID 不同；停止发布。'
}
verify_pinned_tag
for (( depth=0; depth<8; depth++ )); do
    ref_sha=$(jq -er '.object.sha | select(type == "string" and test("\\A[0-9a-f]{40}\\z"))' "$tmp/tag.json") || die '发布标签没有有效对象 SHA。'
    ref_type=$(jq -r '.object.type' "$tmp/tag.json")
    [[ $ref_type != commit ]] || break
    [[ $ref_type == tag ]] || die '发布标签没有指向提交。'
    gh api "$api/git/tags/$ref_sha" > "$tmp/tag.json" 2> "$tmp/gh.err" || die '无法解析附注标签；核对远端引用后重试。'
done
[[ $ref_type == commit && $ref_sha == "$main" ]] || die '远端标签解析出的提交与本次主仓提交不一致。'

aws_error() {
    local action=$1
    if grep -Eq '\((PreconditionFailed|ConditionalRequestConflict|412|409)\)' "$tmp/aws.err"; then
        die "$action 的条件写发生冲突；不覆盖对象，重新运行以核对实际状态。"
    fi
    if grep -Eq '\((NotImplemented|InvalidRequest|InvalidArgument|501)\)|Unknown options:' "$tmp/aws.err"; then
        die "$action 被服务端或 AWS CLI 拒绝；请核对 S3 条件写兼容性，不会降级为无条件写。"
    fi
    die "$action 失败；请核对权限、S3 端点及网络后，用同批制品重试。"
}

# 签名查询避免把公网 CDN 的过期 404 当成源站缺失。
head_object() {
    local object=$1
    if "${aws_cli[@]}" head-object --bucket "$GSM_S3_BUCKET" --key "$prefix/$object" > "$tmp/head.json" 2> "$tmp/aws.err"; then
        jq -e 'type == "object" and (.ContentLength | type == "number")' "$tmp/head.json" >/dev/null || die "对象 $object 的元数据无效。"
    elif grep -Eq '\((404|NotFound|NoSuchKey)\)' "$tmp/aws.err"; then
        return 1
    else
        aws_error "读取对象 $object 的元数据（缺失键必须明确返回 404）"
    fi
}

verify_attachment() {
    local object=$1 disposition=$2
    [[ -z $disposition ]] || jq -e --arg expected "$disposition" '.ContentDisposition == $expected' "$tmp/head.json" >/dev/null ||
        die "对象 $object 的附件下载元数据不正确；停止发布，请核对源站。"
}

put_object() {
    local object=$1 file=$2 mime=$3 disposition=$4 prior=$5
    local -a args=(--if-none-match '*')
    [[ -z $prior ]] || args=(--if-match "$prior")
    if [[ -n $disposition ]]; then args+=(--content-disposition "$disposition"); fi
    "${aws_cli[@]}" put-object --bucket "$GSM_S3_BUCKET" --key "$prefix/$object" --body "$file" \
        --content-type "$mime" "${args[@]}" --metadata "gsm-tag=$tag" \
        --cache-control 'no-cache, max-age=0, must-revalidate' >/dev/null 2> "$tmp/aws.err" || aws_error "写入对象 $object"
}

matches_file() { [[ $(size "$1") == "$2" && $(hash "$1") == "$3" ]]; }
download_public() {
    local object=$1 status
    status=$(curl -q --silent --show-error --location --globoff --proto '=https' --proto-redir '=https' \
        --retry 3 --connect-timeout 20 --max-time 900 --header 'Cache-Control: no-cache' \
        --output "$tmp/public" --write-out '%{http_code}' -- "$base/$object" 2> "$tmp/curl.err") ||
        die "公网 GET $object 失败；检查到公网的连通性，然后用同批制品重试。"
    printf '%s' "$status"
}
verify_public() {
    local object=$1 status
    status=$(download_public "$object") || exit 1
    [[ $status == 200 ]] || die "公网 GET $object 返回 HTTP $status；检查公开访问或缓存后重试。"
    matches_file "$tmp/public" "$2" "$3" || die "公网对象 $object 的大小或 SHA-256 不匹配；不可发布，请核对源站与缓存。"
}

numeric_lower() {
    (( ${#1} < ${#2} )) || { (( ${#1} == ${#2} )) && [[ $1 < $2 ]]; }
}

version_lower() {
    local left=${1#v} right=${2#v} i
    local -a a b
    IFS=. read -ra a <<< "${left%%-rc.*}"
    IFS=. read -ra b <<< "${right%%-rc.*}"
    for i in 0 1 2; do
        [[ ${a[i]} != "${b[i]}" ]] || continue
        # 比较数字串的长度和字典序，避免整数溢出和 sort 的非 SemVer 规则。
        numeric_lower "${a[i]}" "${b[i]}"
        return
    done
    [[ $left == *-rc.* ]] || return 1
    [[ $right == *-rc.* ]] || return 0
    numeric_lower "${left##*-rc.}" "${right##*-rc.}"
}

# 工作流串行。Windows 套件总是首键，旧任务即使遇到部分更新，也会读到较新版本。
# 所有计划键均先读源站，不把公网缓存的 404 当作缺失，也不枚举或删除退役插件。
for object in "${paths[@]}"; do
    head_object "$object" || continue
    prior_tags[$object]=$(jq -er '.Metadata["gsm-tag"] | select(type == "string")' "$tmp/head.json") || die "对象 $object 缺少 gsm-tag 元数据；请人工核对来源，不覆盖。"
    prior=${prior_tags[$object]}
    [[ $prior =~ $stable_re || $prior =~ $rc_re ]] || die "对象 $object 的 gsm-tag 无法识别；不覆盖。"
    if version_lower "$tag" "$prior"; then
        die "对象 $object 已进入较新版本 $prior（可能是部分更新）；不允许旧任务 $tag 覆盖或补发 GitHub Release。"
    fi
    prior_etags[$object]=$(jq -er '.ETag | select(type == "string" and test("\\A\"[A-Za-z0-9-]+\"\\z"))' "$tmp/head.json") || die "对象 $object 缺少可用于条件写的 ETag。"
    if [[ $prior == "$tag" ]]; then
        verify_attachment "$object" "${dispositions[$object]-}"
        "${aws_cli[@]}" get-object --bucket "$GSM_S3_BUCKET" --key "$prefix/$object" "$tmp/signed" >/dev/null 2> "$tmp/aws.err" || aws_error "核对同标签对象 $object"
        matches_file "$tmp/signed" "${sizes[$object]}" "${hashes[$object]}" || die "对象 $object 与同标签对象的大小或 SHA-256 不同；禁止覆盖，请保留并核对原批次。"
        rm -- "$tmp/signed"
    fi
done

status=$(download_public "$index") || exit 1
public_tag=
case $status in
    200)
        public_tag=$(jq -er -s 'select(length == 1) | .[0].tag | select(type == "string")' "$tmp/public") || die '公网最新索引的版本无法识别；不覆盖。'
        [[ -n ${prior_tags[$index]-} && ( $public_tag =~ $stable_re || $public_tag =~ $rc_re ) ]] || die '公网最新索引无法与源站核对；不覆盖。'
        if version_lower "$tag" "$public_tag"; then die "公网索引已是较新版本 $public_tag；不允许旧任务覆盖或补发 GitHub Release。"; fi
        [[ $public_tag == "${prior_tags[$index]}" ]] || die '源站与公网最新索引的版本不同；请核对缓存后用同批制品重试。'
        "${aws_cli[@]}" get-object --bucket "$GSM_S3_BUCKET" --key "$prefix/$index" "$tmp/signed" >/dev/null 2> "$tmp/aws.err" || aws_error '核对已有最新索引'
        matches_file "$tmp/signed" "$(size "$tmp/public")" "$(hash "$tmp/public")" || die '源站与公网最新索引的摘要不同；请核对缓存后重试。'
        ;;
    404) [[ ! ${prior_tags[$index]-} ]] || die '源站已有最新索引但公网无法访问；核对缓存后重试。' ;;
    *) die "公网最新索引返回 HTTP $status；不覆盖。" ;;
esac

anchor_tag=${prior_tags[latest/gsmanager-windows-x86_64.zip]-}
if [[ -n $anchor_tag && $anchor_tag != "$public_tag" && $anchor_tag != "$tag" ]]; then
    die "检测到另一批次 $anchor_tag 的未完成更新（索引：${public_tag:-尚未发布}）；请用该批制品补齐，再发新版本。"
fi

if [[ -n $public_tag && $public_tag != "$tag" ]]; then
    # 仅从已认证、完整的旧索引导出受控插件键；不信任任意 URL 或请求路径。
    jq -er --arg base "$base" '
        def matches($pattern): type == "string" and test($pattern);
        def file($key): type == "object" and .file == ($key | split("/") | last) and .url == ($base + "/" + $key) and
            (.sha256 | matches("\\A[0-9a-f]{64}\\z")) and (.bytes | type == "number" and . > 0 and floor == .);
        def suffix($platform): $platform + "-x86_64";
        def pluginkey($platform; $id):
            "latest/" + suffix($platform) + "/plugins/gsm-plugin-" + $id + "-" + suffix($platform) +
            (if $platform == "windows" then ".zip" else ".tar.gz" end);
        select(.schemaVersion == 1 and (.prerelease == (.tag | contains("-rc."))) and
            (.commits | [.main,.agent,.panel] | all(.[]; matches("\\A[0-9a-f]{40}\\z"))) and
            .agentSourceUrl == ("https://github.com/GSManagerXZ/GSM-agent/tree/" + .commits.agent) and
            (.releaseNotes | file("latest/RELEASE-NOTES.md")) and
            (.platforms | type == "array" and (map(.platform) | sort) == ["linux","windows"] and
                all(.[]; .platform as $platform | suffix($platform) as $suffix |
                    .arch == "x86_64" and (.suite | file("latest/gsmanager-" + $suffix + ".zip")) and
                    (.attachments | type == "array" and (map(.file) | sort) == ["LICENSE-GSM-agent.txt","SOURCE.txt"] and
                        all(.[]; .file as $name | file("latest/" + $suffix + "/plugins/" + $name))) and
                    (.plugins | type == "array" and length > 0 and ([.[].id] | length == (unique | length)) and
                        all(.[]; .id as $id | ($id | matches("\\A[A-Za-z0-9][A-Za-z0-9._-]*\\z")) and
                            (.version | matches("\\A[0-9][A-Za-z0-9.+-]*\\z")) and file(pluginkey($platform; $id))))))) |
        .platforms[] | .platform as $platform | .plugins[] | pluginkey($platform; .id)
    ' "$tmp/signed" > "$tmp/prior-keys" 2>/dev/null || die '已有最新索引不完整或包含非受控对象路径；不覆盖。'
    retired=()
    while IFS= read -r object; do
        if [[ ! ${files[$object]-} ]] && head_object "$object"; then retired+=("$prefix/$object"); fi
    done < "$tmp/prior-keys"
    if (( ${#retired[@]} > 0 )); then
        printf '需人工核对并清理的退役插件精确键：\n' >&2
        printf '  %s\n' "${retired[@]}" >&2
        die '退役插件仍可从源站读取；未更新最新版本，不自动删除。'
    fi
fi

for object in "${paths[@]}"; do
    if [[ $object == "$index" ]]; then verify_pinned_tag; fi
    if [[ ${prior_tags[$object]-} != "$tag" ]]; then
        write_started=true
        if [[ $object == "$index" ]]; then index_write_started=true; fi
        put_object "$object" "${files[$object]}" "${media[$object]}" "${dispositions[$object]-}" "${prior_etags[$object]-}"
        head_object "$object" || die "新写对象 $object 暂不可从源站读取；请用同批制品重试。"
        jq -e --arg tag "$tag" '.Metadata["gsm-tag"] == $tag' "$tmp/head.json" >/dev/null || die "对象 $object 未记录本批标签 $tag；请核对源站。"
        verify_attachment "$object" "${dispositions[$object]-}"
    fi
    # 最后写索引；此前任一对象公网校验失败都保留上一次的索引。
    verify_public "$object" "${sizes[$object]}" "${hashes[$object]}"
done
index_verified=true

if [[ $github_exists == false ]]; then
    verify_pinned_tag
    flags=(--latest)
    if [[ $prerelease == true ]]; then flags=(--latest=false --prerelease); fi
    gh release create "$tag" --repo "$GITHUB_REPOSITORY" --verify-tag --title "$tag" \
        --notes-file "$tmp/github.md" "${flags[@]}" > /dev/null 2> "$tmp/gh.err" || die 'GitHub Release 创建失败；S3 不回滚，重试时将核对已有 Release 并补齐缺项。'
    gh api "$api/releases/tags/$tag" > "$tmp/github.json" 2> "$tmp/gh.err" || die '无法回读新建 GitHub Release；请用同批制品重试。'
    verify_github_release "$tmp/github.json"
fi
printf '已校验发布 %s：%s/%s\n' "$tag" "$base" "$index"
