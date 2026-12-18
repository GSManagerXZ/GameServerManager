#!/bin/bash
set -euo pipefail
umask 077
export LC_ALL=C

fail() { printf 'Cannot publish: %s\n' "$*" >&2; exit 1; }
src=$1
dist=$2
folder=${3-latest} mode=${4-full} platform=${5-both}
[[ $folder =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$ && $mode =~ ^(full|agent|panel|plugins)$ && $platform =~ ^(linux|windows|both)$ ]] || fail 'bad request'
out=$dist/$folder
lock=$dist/.$folder.lock
marker=$dist/.$folder.updating
[[ -d $dist && -O $dist && $(realpath -- "$dist") == "$dist" && $(stat -c %a "$dist") == 700 ]] || fail "invalid output root: $dist"
[[ ! -L $lock && ( ! -e $lock || ( -f $lock && -O $lock ) ) ]] || fail "invalid lock: $lock"
[[ -d $src && ! -L $src ]] || fail 'invalid staging directory'

pending=$(mktemp -d "$dist/.pending-$folder.XXXXXXXX")
moving=0
cleanup() {
    local rc=$? asset old dst
    trap - EXIT INT HUP TERM
    [[ $(realpath -- "$pending") == "$pending" && ! -L $pending && -O $pending ]] || exit 1
    if ((moving)); then
        echo "Restoring previous delivery from $pending" >&2
        for asset in "${assets[@]}"; do
            old=$pending/backup/$asset; dst=$out/$asset
            if [[ -f $old ]]; then
                if [[ ! $old -ef $dst ]]; then mv -fT -- "$old" "$dst" || exit 1; fi
            elif [[ ! -e $pending/$asset && -f $dst && ! -L $dst ]]; then
                mv -fT -- "$dst" "$pending/$asset" || exit 1
            fi
        done
        rm -f -- "$marker"
    fi
    rm -rf -- "$pending"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' INT HUP TERM
cp -R -- "$src/." "$pending/"
list=SHA256SUMS.txt
[[ -f $pending/$list && ! -L $pending/$list ]] || fail "missing checksum list"
assets=()
declare -A seen=() previous=() replaces=() revisions=()
pattern='^[0-9a-f]{64}  ([A-Za-z0-9._+/-]+)$'
plugin='^plugins/(linux|windows)-x86_64/gsm-plugin-([A-Za-z0-9_.-]+)-[0-9]+(\.[0-9]+)*([-+][A-Za-z0-9.-]+)?-(linux|windows)-x86_64\.(tar\.gz|zip)$'
suite='^(gsmanager|gsm-panel|gsm-agent)-(linux|windows)-x86_64\.zip$'
validate() {
    local base=$1 line=$2
    slot= type= os=
    [[ $line =~ $pattern ]] || fail 'invalid checksum entry'
    asset=${BASH_REMATCH[1]}
    if [[ $asset =~ $plugin ]]; then
        os=${BASH_REMATCH[1]}; type=plugins; slot=$os/${BASH_REMATCH[2]}
        [[ ${BASH_REMATCH[5]} == "$os" && ( $os/${BASH_REMATCH[6]} == linux/tar.gz || $os/${BASH_REMATCH[6]} == windows/zip ) ]] || fail 'plugin platform mismatch'
    elif [[ $asset =~ $suite ]]; then
        type=${BASH_REMATCH[1]}; os=${BASH_REMATCH[2]}
    else
        [[ $asset == LICENSE-GSM-agent.txt || $asset == SOURCE.txt ]] || fail "unexpected asset: $asset"
    fi
    [[ -f $base/$asset && $(realpath -- "$base/$asset") == "$base/$asset" ]] || fail "invalid file: $asset"
}
prefix=gsmanager
if [[ $mode == agent || $mode == panel ]]; then prefix=gsm-$mode; fi
while IFS= read -r line; do
    validate "$pending" "$line"
    [[ ! $os || $platform == both || $os == "$platform" ]] || fail "unexpected platform: $asset"
    if [[ $slot ]]; then
        [[ $mode == plugins || $mode == full ]] || fail "unexpected plugin: $asset"
        [[ ! ${replaces[$slot]+listed} ]] || fail "duplicate plugin: $slot"
        replaces[$slot]=1
    elif [[ $type ]]; then
        [[ $mode != plugins && $type == "$prefix" ]] || fail "unexpected suite: $asset"
    fi
    [[ ! ${seen[$asset]+listed} ]] || fail "duplicate asset: $asset"
    seen[$asset]=$line
    assets+=("$asset")
done < "$pending/$list"
required_assets=(LICENSE-GSM-agent.txt SOURCE.txt)
if [[ $mode == plugins ]]; then
    ((${#assets[@]} > 2)) || fail 'no plugins'
else
    for s in linux windows; do
        if [[ $platform == both || $platform == "$s" ]]; then required_assets+=("$prefix-$s-x86_64.zip"); fi
    done
fi
for required in "${required_assets[@]}"; do
    [[ ${seen[$required]+listed} ]] || fail "missing asset: $required"
done
(cd "$pending" && sha256sum --strict -c "$list") || fail "checksum verification failed; existing delivery not changed"

# Readers taking a batch snapshot use the same lock in shared mode.
exec 9>>"$lock"
flock -x -w 120 9 || fail "another delivery holds the lock; retry later"
[[ ! -e $marker && ! -L $marker ]] || fail "interrupted delivery: inspect $marker and restore its backup first"
for dir in "$out" "$out/plugins" "$out/plugins/linux-x86_64" "$out/plugins/windows-x86_64"; do
    [[ ! -L $dir && ( ! -e $dir || ( -d $dir && -O $dir ) ) ]] || fail "invalid destination directory: $dir"
    mkdir -p -- "$dir"
done
source_ids() {
    awk -F/ '/^https:\/\/github.com\/GSManagerXZ\/GSM-agent\/tree\//{a=$NF} /^https:\/\/github.com\/GSManagerXZ\/GSM-panel\/tree\//{p=$NF} END{print a,p}' "$1"
}
if [[ $mode/$platform != full/both ]]; then
    fresh=$(source_ids "$pending/SOURCE.txt")
    [[ $fresh =~ ^[0-9a-f]{40}\ [0-9a-f]{40}$ ]] || fail 'invalid source commits'
    if [[ -e $out/$list || -L $out/$list ]]; then
        [[ -f $out/$list && ! -L $out/$list ]] || fail 'invalid previous checksum list'
        declare -A old_seen=()
        while IFS= read -r line; do
            validate "$out" "$line"
            [[ ! ${old_seen[$asset]+listed} ]] || fail "duplicate old entry: $asset"
            old_seen[$asset]=1
            previous[$asset]=$line
            if [[ $slot && ${replaces[${slot:-none}]+present} ]]; then unset 'previous[$asset]'; fi
        done < "$out/$list"
        [[ ${previous[SOURCE.txt]+listed} ]] || fail 'missing previous sources'
        (cd "$out" && sha256sum --strict --status -c "$list") || fail 'previous delivery has been modified'
        old=$(source_ids "$out/SOURCE.txt")
        while read -r tag name a p extra; do
            [[ $tag == asset ]] || continue
            [[ $name =~ ^[A-Za-z0-9._+/-]+$ && -z $extra ]] || fail 'invalid source entry'
            revisions[$name]="$a $p"
        done < "$out/SOURCE.txt"
        for asset in "${!previous[@]}"; do
            [[ ! ${seen[$asset]+listed} ]] || continue
            rev=${revisions[$asset]:-$old}
            [[ $rev =~ ^[0-9a-f]{40}\ [0-9a-f]{40}$ ]] || fail "missing source: $asset"
            revisions[$asset]=$rev
            seen[$asset]=${previous[$asset]}
        done
    fi
    for asset in "${assets[@]}"; do revisions[$asset]=$fresh; done
    {
        printf 'Per-file sources: asset PATH GSM-agent_SHA GSM-panel_SHA\n'
        for asset in "${!seen[@]}"; do
            if [[ $asset != SOURCE.txt ]]; then printf 'asset %s %s\n' "$asset" "${revisions[$asset]}"; fi
        done | sort
    } > "$pending/SOURCE.txt"
    seen[SOURCE.txt]=$(cd "$pending" && sha256sum SOURCE.txt)
    printf '%s\n' "${seen[@]}" | sort -k2 > "$pending/$list"
fi
assets+=("$list")
mkdir -p "$pending/backup/plugins/"{linux,windows}-x86_64
for asset in "${assets[@]}"; do
    dst=$out/$asset
    [[ ! -L $dst && ( ! -e $dst || ( -f $dst && -O $dst ) ) ]] || fail "invalid destination file: $dst"
    if [[ -e $dst ]]; then ln -- "$dst" "$pending/backup/$asset"; fi
done
printf '%s\n' "$pending" "${assets[@]}" > "$marker"
moving=1
for asset in "${assets[@]}"; do
    mv -fT -- "$pending/$asset" "$out/$asset"
done
(cd "$out" && sha256sum --strict --status -c "$list") || fail 'post-publication verification failed'
rm -- "$marker"
moving=0
printf 'Verified assets: %s\n' "$out"
sha256sum -- "$out/$list"
