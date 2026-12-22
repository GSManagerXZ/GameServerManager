#!/usr/bin/env bash
set -euo pipefail

die() { printf 'Docker 打包失败：%s\n' "$*" >&2; exit 1; }
[[ $# == 1 && -f $1 ]] || die '用法：bash docker/build.sh <gsmanager-linux-x86_64.zip>'
zip=$(realpath -- "$1")
src=$(cd -- "$(dirname -- "$0")" && pwd)
key=${GSM_RELEASE_PUBLIC_KEY_HEX:-}
[[ $key =~ ^[a-fA-F0-9]{64}$ ]] || die '请配置受信发行公钥 GSM_RELEASE_PUBLIC_KEY_HEX。'
image_id=${GSM_IMAGE_BUILD_ID:-$(< /proc/sys/kernel/random/uuid)}
[[ $image_id != 00000000-0000-0000-0000-000000000000 && $image_id =~ ^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$ ]] \
    || die '镜像构建标识必须是小写标准 UUID。'

temp=$(mktemp -d)
trap 'rm -rf -- "$temp"' EXIT
ctx=$temp/context
mkdir "$ctx"
cp "$src"/{Dockerfile,gsm-container,register-jdk} "$ctx/"

zip_entry() {
    # 只读指定条目的字节，不将归档路径作为写入路径，也不接受重复条目。
    local name=$1 digest
    [[ $(unzip -Z1 "$zip" | awk -v name="$name" '$0==name{n++} END{print n+0}') == 1 ]] || die "分发包缺少唯一的 $name。"
    unzip -p "$zip" "$name" > "$2"
    if [[ $# == 3 ]]; then
        digest=$(awk -v name="$name" '{sub(/\r$/, "")} $2==name{print $1}' "$3")
        [[ $digest =~ ^[0-9a-f]{64}$ && $(sha256sum "$2" | cut -d ' ' -f 1) == "$digest" ]] || die "$name 与分发包摘要不符。"
    fi
}

zip_entry SHA256SUMS-linux-x86_64.txt "$temp/outer.sums"
zip_entry gsmanager-linux-x86_64.tar.gz "$ctx/suite.tar.gz" "$temp/outer.sums"
zip_entry web-upgrade/file-components-linux-x86_64.tar.gz "$temp/file-bundle.tar.gz" "$temp/outer.sums"
for name in LICENSE-GSM-agent.txt LICENSE-GSM-panel.txt SOURCE.txt; do
    zip_entry "$name" "$ctx/$name" "$temp/outer.sums"
done

printf '%s' "$key" | xxd -r -p > "$temp/key.raw"
{ printf '%s' '302a300506032b6570032100' | xxd -r -p; cat "$temp/key.raw"; } > "$temp/key.der"
key_id=$(sha256sum "$temp/key.raw" | cut -d ' ' -f 1)
verify_manifest() {
    local archive=$1 manifest=$2 version=$3
    tar -xOzf "$archive" release-manifest.json > "$manifest"
    tar -xOzf "$archive" release-signature.json > "$temp/envelope.json"
    jq -er --arg key "$key_id" 'select(.formatVersion==1 and .keyId==$key) | .signature' "$temp/envelope.json" \
        | base64 --decode > "$temp/signature" || die '签名信封无效或不属于受信发布者。'
    [[ $(wc -c < "$temp/signature") == 64 ]] || die '发行签名长度无效。'
    { printf 'gsm-agent/release-manifest/ed25519/v1\0'; cat "$manifest"; } > "$temp/message"
    openssl pkeyutl -verify -pubin -keyform DER -inkey "$temp/key.der" -rawin \
        -sigfile "$temp/signature" -in "$temp/message" >/dev/null || die '发行清单验签失败。'
    jq -e --argjson version "$version" '.formatVersion==$version and .os=="linux" and .arch=="x86_64"' "$manifest" >/dev/null \
        || die '签名套件格式或平台不是预期的 Linux x86_64。'
}

verified_file() {
    local archive=$1 manifest=$2 id=$3 path=$4 output=$5 digest
    digest=$(jq -er --arg id "$id" --arg path "$path" '.components[] | select(.id==$id) | .files[] | select(.path==$path) | .sha256' "$manifest") \
        || die "签名清单缺少 $id 的 $path。"
    tar -xOzf "$archive" -- "$path" > "$output"
    [[ $digest =~ ^[0-9a-f]{64}$ && $(sha256sum "$output" | cut -d ' ' -f 1) == "$digest" ]] || die "$id 的载荷摘要不符。"
}

verify_manifest "$ctx/suite.tar.gz" "$temp/suite.json" 3
for name in gsm-panel gsm-agent gsm-file-executor; do
    verified_file "$ctx/suite.tar.gz" "$temp/suite.json" "$name" "bin/$name" "$ctx/$name"
done

verify_manifest "$temp/file-bundle.tar.gz" "$temp/pair.json" 2
jq -e '([.components[] | [.id,.kind]] | sort)==[["file.manager","plugin"],["gsm-file-executor","fileExecutor"]]' "$temp/pair.json" >/dev/null \
    || die 'Web 更新包不是文件插件与执行器的成组签名包。'
for path in bin/gsm-file-executor plugins/file.manager/gsm-plugin-file-manager plugins/file.manager/plugin.json; do
    id=file.manager
    if [[ $path == bin/* ]]; then id=gsm-file-executor; fi
    verified_file "$temp/file-bundle.tar.gz" "$temp/pair.json" "$id" "$path" "$temp/pair-payload"
    verified_file "$ctx/suite.tar.gz" "$temp/suite.json" "$id" "$path" "$temp/suite-payload"
    cmp -s "$temp/pair-payload" "$temp/suite-payload" || die "文件组合的 $path 与镜像批次不一致。"
done
sha256sum "$temp/file-bundle.tar.gz" | cut -d ' ' -f 1 > "$ctx/file-bundle-digests"
printf '%s\n' "$image_id" > "$ctx/image-id"

options=(--platform linux/amd64 --network "${GSM_BUILD_NETWORK:-default}"
    --build-arg "GSM_IMAGE_REVISION=${GSM_IMAGE_REVISION:-}"
    --build-arg "GSM_IMAGE_BUILD_ID=$image_id"
    --build-arg "GSM_PANEL_BASE=${GSM_PANEL_BASE:-debian:trixie-slim}"
    --build-arg "GSM_STEAM_BASE=${GSM_STEAM_BASE:-xiaozhu674/game_container:steam-games-latest}"
    --build-arg "GSM_JDK21_BASE=${GSM_JDK21_BASE:-eclipse-temurin:21-jdk-noble}"
    --build-arg "GSM_JDK25_BASE=${GSM_JDK25_BASE:-eclipse-temurin:25-jdk-noble}")
if [[ ${GSM_DOCKER_PULL:-0} == 1 ]]; then options+=(--pull); fi
repo=xiaozhu674/gsmanager4
docker build "${options[@]}" --target panel --tag "$repo:panel-latest" "$ctx"
docker build "${options[@]}" --target all-in-one --tag "$repo:latest" "$ctx"
