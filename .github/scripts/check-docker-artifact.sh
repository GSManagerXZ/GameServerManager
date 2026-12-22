#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

fail() { printf 'Docker 输入复核失败：%s\n' "$*" >&2; exit 1; }

[[ $# -eq 1 ]] || fail '用法：check-docker-artifact.sh <linux-x86_64 artifact 目录>'
artifact_arg=$1
[[ -d $artifact_arg && ! -L $artifact_arg ]] || fail '制品目录缺失或不是普通目录。'
root=$(cd -- "$artifact_arg" && pwd -P) || fail '无法解析制品目录。'
zip=$root/gsmanager-linux-x86_64.zip
inventory=$root/inventory.json
[[ -f $zip && ! -L $zip && -s $zip ]] || fail '缺少非空的 gsmanager-linux-x86_64.zip 普通文件。'
[[ -f $inventory && ! -L $inventory && -s $inventory ]] || fail '缺少非空的 inventory.json 普通文件。'
for tool in jq sha256sum unzip; do
    command -v "$tool" >/dev/null || fail "缺少 $tool，无法复核已下载的 Linux 套件。"
done

# 清单来自同一 artifact；只接受本仓 Linux x86_64 分发布局和精确的插件路径约定。
jq -e -s --arg platform linux --arg suffix linux-x86_64 --arg extension tar.gz '
    def matches($pattern): type == "string" and test($pattern);
    def sha: matches("\\A[0-9a-f]{64}\\z");
    length == 1 and (.[0] |
        .platform == $platform and .arch == "x86_64" and .layoutVersion == 2 and (.suiteSha256 | sha) and
        (.plugins | type == "array" and length > 0 and
            all(.[];
                (.id | matches("\\A[A-Za-z0-9][A-Za-z0-9._-]*\\z")) and
                (.version | matches("\\A[0-9][A-Za-z0-9.+-]*\\z")) and (.sha256 | sha) and
                .file == ("plugins/gsm-plugin-" + .id + "-" + (.version | gsub("\\+"; "-")) + "-" + $suffix + "." + $extension)) and
            ([.[].id] | length == (unique | length)) and ([.[].file] | length == (unique | length))))
' "$inventory" >/dev/null 2>&1 || fail 'inventory.json 的字段、平台或插件路径不符合本仓 Linux x86_64 分发约定。'

expected=$(jq -er '.suiteSha256' "$inventory") || fail 'inventory.json 缺少外层 ZIP 摘要。'
actual=$(sha256sum -- "$zip") || fail '无法计算外层 ZIP 的 SHA-256。'
actual=${actual%% *}
[[ $actual == "$expected" ]] || fail "外层 ZIP SHA-256（$actual）与 inventory.json.suiteSha256（$expected）不一致。"

tmp=$(mktemp -d) || fail '无法创建本地复核临时目录。'
trap 'rm -rf -- "$tmp"' EXIT
unzip -p "$zip" SHA256SUMS-linux-x86_64.txt > "$tmp/SHA256SUMS" ||
    fail '外层 ZIP 缺少 SHA256SUMS-linux-x86_64.txt 或无法读取。'
[[ -s $tmp/SHA256SUMS ]] || fail '外层 ZIP 内的 SHA256SUMS-linux-x86_64.txt 为空。'

declare -A seen=()
count=0
while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^([0-9a-f]{64})\ \ ([A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)?)$ ]] ||
        fail "外层 ZIP 内摘要清单的格式无效：$line"
    digest=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]}
    case "/$name/" in
        */../*|*/./*|*//*) fail "外层 ZIP 内摘要清单包含越界或空路径段：$name" ;;
    esac
    [[ -z ${seen[$name]-} ]] || fail "外层 ZIP 内摘要清单重复登记：$name"
    seen[$name]=1
    member=$(unzip -p "$zip" "$name" | sha256sum) || fail "无法读取外层 ZIP 内的 $name。"
    [[ ${member%% *} == "$digest" ]] || fail "外层 ZIP 内的 $name 与 SHA256SUMS-linux-x86_64.txt 不一致。"
    count=$((count + 1))
done < "$tmp/SHA256SUMS"
((count > 0)) || fail '外层 ZIP 内没有可复核的摘要条目。'

if [[ -n ${GITHUB_OUTPUT-} ]]; then
    printf 'zip=%s\nsha256=%s\n' "$zip" "$actual" >> "$GITHUB_OUTPUT"
fi
printf '已复核 Linux 分发套件 %s（SHA-256 %s，%s 个内部条目一致）。\n' "$zip" "$actual" "$count"
