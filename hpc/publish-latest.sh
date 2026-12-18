#!/bin/bash
set -euo pipefail
umask 077
export LC_ALL=C

fail() { printf 'Cannot publish latest: %s\n' "$*" >&2; exit 1; }
src=$1
dist=$2
out=$dist/latest
lock=$dist/.latest.lock
[[ -d $dist && -O $dist && $(realpath -- "$dist") == "$dist" && $(stat -c %a "$dist") == 700 ]] || fail "invalid output root: $dist"
[[ ! -L $lock && ( ! -e $lock || ( -f $lock && -O $lock ) ) ]] || fail "invalid lock: $lock"

pending=$(mktemp -d "$dist/.pending-latest.XXXXXXXX")
trap 'if [[ $(realpath -- "$pending") == "$pending" && ! -L $pending && -O $pending ]]; then rm -rf -- "$pending"; fi' EXIT
cp -R -- "$src/." "$pending/"
list=SHA256SUMS.txt
[[ -f $pending/$list && ! -L $pending/$list ]] || fail "missing checksum list"
assets=()
declare -A seen=()
pattern='^[0-9a-f]{64}  ([A-Za-z0-9._+/-]+)$'
plugin='^plugins/(linux-x86_64/gsm-plugin-[^/]+-linux-x86_64\.tar\.gz|windows-x86_64/gsm-plugin-[^/]+-windows-x86_64\.zip)$'
while IFS= read -r line; do
    [[ $line =~ $pattern ]] || fail "invalid checksum entry"
    asset=${BASH_REMATCH[1]}
    case "$asset" in
        LICENSE-GSM-agent.txt|SOURCE.txt|gsmanager-linux-x86_64.zip|gsmanager-windows-x86_64.zip) ;;
        *) [[ $asset =~ $plugin ]] || fail "unexpected asset: $asset" ;;
    esac
    [[ ! ${seen[$asset]+listed} ]] || fail "duplicate asset: $asset"
    [[ -f $pending/$asset && $(realpath -- "$pending/$asset") == "$pending/$asset" ]] || fail "invalid staged file: $asset"
    seen[$asset]=1
    assets+=("$asset")
done < "$pending/$list"
for required in LICENSE-GSM-agent.txt SOURCE.txt gsmanager-linux-x86_64.zip gsmanager-windows-x86_64.zip; do
    [[ ${seen[$required]+listed} ]] || fail "missing asset: $required"
done
(cd "$pending" && sha256sum --strict -c "$list") || fail "checksum verification failed; existing delivery not changed"

# Readers taking a batch snapshot use the same lock in shared mode.
exec 9>>"$lock"
flock -x -w 120 9 || fail "another delivery holds the lock; retry later"
for dir in "$out" "$out/plugins" "$out/plugins/linux-x86_64" "$out/plugins/windows-x86_64"; do
    [[ ! -L $dir && ( ! -e $dir || ( -d $dir && -O $dir ) ) ]] || fail "invalid destination directory: $dir"
    mkdir -p -- "$dir"
done
assets+=("$list")
for asset in "${assets[@]}"; do
    dst=$out/$asset
    [[ ! -L $dst && ( ! -e $dst || ( -f $dst && -O $dst ) ) ]] || fail "invalid destination file: $dst"
done
for asset in "${assets[@]}"; do
    mv -fT -- "$pending/$asset" "$out/$asset"
done
printf 'Verified assets: %s\n' "$out"
sha256sum -- "$out/$list"
