#!/bin/bash
set -euo pipefail
umask 077
test_dir=$(mktemp -d)
test_dir=$(realpath -- "$test_dir")
trap 'if [[ $(realpath -- "$test_dir") == "$test_dir" && ! -L $test_dir && -O $test_dir ]]; then rm -rf -- "$test_dir"; fi' EXIT
publish=$(realpath -- "$(dirname -- "$0")/publish-latest.sh")
dist=$test_dir/dist
out=$dist/latest
plugin_linux=plugins/linux-x86_64/gsm-plugin-example-1-linux-x86_64.tar.gz
plugin_windows=plugins/windows-x86_64/gsm-plugin-example-1-windows-x86_64.zip
mkdir -p "$out" "$test_dir/bin"
printf 'keep\n' > "$out/notes.txt"

fixture() (
    mkdir -p "$test_dir/$1"
    cd "$test_dir/$1"
    shift
    for asset in "$@"; do
        mkdir -p "$(dirname -- "$asset")"
        printf '%s\n' "$PWD" > "$asset"
    done
    sha256sum "$@" > SHA256SUMS.txt
)
base=(LICENSE-GSM-agent.txt SOURCE.txt gsmanager-linux-x86_64.zip gsmanager-windows-x86_64.zip)
fixture first "${base[@]}" "$plugin_linux"
fixture second "${base[@]}" "$plugin_windows"
fixture corrupt "${base[@]}"
printf 'bad\n' >> "$test_dir/corrupt/SOURCE.txt"

REAL_MV=$(command -v mv)
REAL_FLOCK=$(command -v flock)
export REAL_MV REAL_FLOCK
mkfifo "$test_dir/ready" "$test_dir/resume" "$test_dir/locking"
exec 7<>"$test_dir/ready" 8<>"$test_dir/resume" 6<>"$test_dir/locking"
cat > "$test_dir/bin/mv" <<'SH'
#!/bin/bash
if [[ ${PAUSE_MOVE:-} && ${3##*/} == SOURCE.txt ]]; then
    printf 'paused\n' >&7
    read -r -t 15 _ <&8 || exit 1
fi
exec "$REAL_MV" "$@"
SH
cat > "$test_dir/bin/flock" <<'SH'
#!/bin/bash
if [[ ${SIGNAL_LOCK:-} ]]; then printf 'locking\n' >&6; fi
exec "$REAL_FLOCK" "$@"
SH
chmod 700 "$test_dir/bin/"{mv,flock}
export PATH="$test_dir/bin:$PATH"
PAUSE_MOVE=1 bash "$publish" "$test_dir/first" "$dist" & first=$!
read -r -t 10 _ <&7
SIGNAL_LOCK=1 bash "$publish" "$test_dir/second" "$dist" & second=$!
read -r -t 10 _ <&6
if "$REAL_FLOCK" -sn "$dist/.latest.lock" true; then exit 1; fi
[[ ! -e $out/SHA256SUMS.txt && ! -e $out/$plugin_windows ]]
printf 'continue\n' >&8
wait "$first"
wait "$second"
cmp "$test_dir/second/SHA256SUMS.txt" "$out/SHA256SUMS.txt"
cmp "$test_dir/first/$plugin_linux" "$out/$plugin_linux"
[[ $(<"$out/notes.txt") == keep ]]
(cd "$out" && sha256sum --strict -c SHA256SUMS.txt)

if bash "$publish" "$test_dir/corrupt" "$dist"; then exit 1; fi
cmp "$test_dir/second/SHA256SUMS.txt" "$out/SHA256SUMS.txt"
(cd "$out" && sha256sum --strict -c SHA256SUMS.txt)

# Do not move into a linked destination, and do not change the verified batch.
mkdir "$test_dir/linked"
mv "$out/plugins/linux-x86_64" "$test_dir/original-linux"
ln -s "$test_dir/linked" "$out/plugins/linux-x86_64"
if bash "$publish" "$test_dir/first" "$dist"; then exit 1; fi
[[ ! -e $test_dir/linked/${plugin_linux##*/} ]]
cmp "$test_dir/second/SHA256SUMS.txt" "$out/SHA256SUMS.txt"
printf 'Latest publication checks passed.\n'
