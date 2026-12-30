#!/bin/bash
set +x
set -Eeo pipefail
umask 077
ulimit -c 0
export LC_ALL=C
[[ ${SLURM_JOB_ID:-} =~ ^[0-9]+$ ]] || { echo 'Slurm allocation required.' >&2; exit 2; }
job=$(pwd -P)
mapfile -t req < request
project=${req[0]} mode=${req[1]} platform=${req[2]} out=${req[3]}
export AGENT_REV=${req[4]} PANEL_REV=${req[5]}
[[ $mode =~ ^(full|plugins|agent|panel)$ && $platform =~ ^(both|linux|windows)$ && $out =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$ ]]
[[ $AGENT_REV =~ ^[0-9a-f]{40}$ && $PANEL_REV =~ ^[0-9a-f]{40}$ ]]
read -r GSM_RELEASE_PUBLIC_KEY_HEX extra < build.inputs
[[ -z $extra && $GSM_RELEASE_PUBLIC_KEY_HEX =~ ^[0-9a-f]{64}$ ]]
export GSM_RELEASE_PUBLIC_KEY_HEX
unset GSM_RELEASE_SIGNING_KEY GSM_RELEASE_SIGNING_KEY_BASE64 GSM_TRUSTED_FILE_BUNDLE_SHA256
unset http_proxy https_proxy ftp_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY GSM_LOGIN_PROXY GIT_SSH GIT_SSH_COMMAND SSH_AUTH_SOCK
owner=$HOME/.gsmanager-signing
key=$owner/owner-release.pk8
for d in "$job" "$project" "$owner" "$project/dist"; do
    [[ -O $d && -d $d && $(realpath "$d") == "$d" && $(stat -c %a "$d") == 700 ]] || exit 3
done
[[ -f $key && ! -L $key && -O $key && $(stat -c %a:%h "$key") == 600:1 ]] || exit 4
getconf GNU_LIBC_VERSION
[[ $(getconf GNU_LIBC_VERSION) == 'glibc 2.33' ]] || exit 33
{ type module >/dev/null 2>&1 || . /etc/profile.d/modules.sh; }
module load compiler/devtoolset/7.3.1
module load compiler/gcc/12.2.0
set -u
trap 'echo "[build] line $LINENO status $?" >&2' ERR
printf 'GitHub snapshot: agent=%s panel=%s mode=%s platform=%s\n' "$AGENT_REV" "$PANEL_REV" "$mode" "$platform"
printf 'queue_and_start=%ss\n' "$(( $(date +%s) - $(stat -c %Y inputs.sha256) ))"
work=$(/bin/bash "$job/hpc/scratch.sh")
children=()
cleanup() {
    local rc=$? child
    trap - ERR EXIT
    for child in "${children[@]+"${children[@]}"}"; do
        kill -TERM -- "-$child" 2>/dev/null || :
        wait "$child" 2>/dev/null || :
    done
    cd "$job" || exit 1
    [[ ${work##*/} == gsm-"$SLURM_JOB_ID".?????????? && -O $work && ! -L $work && $(realpath "$work") == "$work" ]] || exit 1
    if [[ -d $work/mod && ! -L $work/mod ]]; then chmod -R u+rwX -- "$work/mod"; fi
    rm -rf -- "$work"
    echo "total=${SECONDS}s status=$rc"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' TERM INT HUP
mark=0
timing() { echo "$1=$((SECONDS-mark))s elapsed=${SECONDS}s"; mark=$SECONDS; }
cd "$work"
. "$job/hpc/toolchain.sh"
init_tools
export CARGO_NET_OFFLINE=true GOPROXY=off GOSUMDB=off npm_config_offline=true GIT_TERMINAL_PROMPT=0
export GOMAXPROCS=16 CARGO_BUILD_JOBS=16
mkdir win dist
for item in agent panel deps; do tar -xf "$job/$item.tar"; done
sha256sum "${locks[@]}" > locks.sha256
unpack_tools build
timing unpack
release=$job/hpc/release.cjs
if [[ $mode == plugins || $mode == agent || $mode/$platform == full/windows ]]; then node "$release" adapt; fi
export GSM_TOOL=$CARGO_TARGET_DIR/$linux/release/gsm-dev-run
selected() {
    local target=$1 bin=$2 os id pkg
    local ids=()
    while read -r os id pkg; do if [[ $os == "$target" ]]; then ids+=("$id"); fi; done < "$job/selection"
    "$GSM_TOOL" --hpc-selection "$target" "$work/selected-$target" "$bin" "${ids[@]}"
}
build_host() {
    cd "$work/GSM-agent"
    local os id pkg args=(-p gsm-dev-run)
    if [[ $mode == plugins ]]; then
        while read -r os id pkg; do if [[ $os == linux && $pkg != - ]]; then args+=(-p "$pkg"); fi; done < "$job/selection"
    fi
    cargo build --locked --offline --release --target "$linux" "${args[@]}"
    case $mode/$platform in
        plugins/*)
            if ((executor)); then cargo build --locked --offline --release --target "$musl" -p gsm-file-access; fi
            if ((native)); then selected linux "$CARGO_TARGET_DIR/$linux/release"; fi;;
        agent/*) "$GSM_TOOL" --hpc-selection agent "$work/native";;
        full/windows) "$GSM_TOOL" --hpc-selection metadata "$work/native";;
        *) local scope=both; if [[ $mode == panel ]]; then scope=panel; fi
           "$GSM_TOOL" --workspace "$PWD" --with-panel --package-only "$work/native" "$scope";;
    esac
}
build_win() {
    cd "$work/GSM-agent"
    export CARGO_TARGET_DIR=$work/target-win
    local os id pkg args=()
    case $mode in
        full) args=(-p gsm-agent -p gsm-setup -p gsm-dev-client);;
        agent) args=(-p gsm-agent -p gsm-setup);;
        panel) args=(-p gsm-setup);;
    esac
    while read -r os id pkg; do if [[ $os == windows && $pkg != - ]]; then args+=(-p "$pkg"); fi; done < "$job/selection"
    if [[ -n ${args[*]:-} ]]; then
        cross_run cargo build --locked --offline --release --target "$win" "${args[@]}"
        cp "$CARGO_TARGET_DIR/$win/release/"*.exe "$work/win/"
    fi
}
if ((windows)); then
    # Bash 4.2 has no wait -n. Notify the parent on the first exit, including failures.
    mkfifo done.pipe
    exec 7<>done.pipe
    set -m
    for branch in host win; do
        (
            set +m
            trap 'printf "%s %s\n" "$branch" "$?" >&7' EXIT
            export GOMAXPROCS=8 CARGO_BUILD_JOBS=8
            "build_$branch"
        ) & children+=("$!")
    done
    set +m
    for round in 1 2; do
        read -r -t 1750 branch rc <&7
        echo "$branch finished after ${SECONDS}s (status $rc)"
        if [[ $branch == host ]]; then i=0; else i=1; fi
        status=0
        wait "${children[$i]}" || status=$?
        unset 'children[i]'
        ((status == 0)) || exit "$status"
        ((rc == 0)) || exit "$rc"
    done
    exec 7>&-
    if [[ $mode == plugins || $mode/$platform == full/windows ]]; then (cd GSM-agent && selected windows "$work/win"); fi
    if ((panel_build)); then
        (cd GSM-panel && CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -mod=readonly -trimpath -ldflags "-X github.com/GSManagerXZ/GSM-panel/internal/systemupgrade.ReleasePublicKeyHex=$GSM_RELEASE_PUBLIC_KEY_HEX" -o "$work/win/gsm-panel.exe" .)
    fi
    if [[ $mode/$platform == full/both ]] && ((go_plugin)); then
        (cd GSM-agent/plugins/network-egress && CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -mod=readonly -trimpath -buildvcs=false -o "$work/win/gsm-network-egress.exe" .)
    fi
    for f in win/*.exe; do
        "$mingw-objdump" -p "$f" > imports
        awk -v exe="$f" '/file format pei-x86-64/{ok=1} /DLL Name:/{print exe,$3; if(tolower($3) ~ /^(libgcc|libwinpthread|libstdc|libssp)/)bad=1} END{exit (!ok || bad)}' imports >> "$job/imports.log"
    done
else
    (build_host)
fi
timing compile
sha256sum -c locks.sha256
node "$release" publish "$key" "$mode" "$platform" "$job/selection"
timing sign_and_package
if ((executor)); then
    combos=(dist/plugins/linux-x86_64/gsm-plugin-file.manager-*.tar.gz)
    [[ ${#combos[@]} == 1 ]]
    tar -xzOf "${combos[0]}" bin/gsm-file-executor > executor
    if [[ $mode == full ]]; then
        tar -xzOf suite-linux/gsmanager-linux-x86_64.tar.gz bin/gsm-file-executor | cmp - executor
        cmp "${combos[0]}" suite-linux/web-upgrade/file-components-linux-x86_64.tar.gz
    fi
    readelf -hW executor | awk '/Class:.*ELF64/{a=1} /Machine:.*X86-64/{b=1} END{exit !(a&&b)}'
    readelf -lW executor | awk '/^[ ]*LOAD /{a=1} /INTERP/{b=1} END{exit !(a&&!b)}'
    readelf -dW executor | awk '/NEEDED/{bad=1} END{exit bad}'
fi
if [[ $mode == full ]]; then
    for os in linux windows; do
        [[ $platform == both || $platform == "$os" ]] || continue
        (cd GSM-panel && GSM_TEST_DISTRIBUTION_OS=$os GSM_TEST_DISTRIBUTION="$work/dist/gsmanager-$os-x86_64.zip" go test ./internal/systemupgrade -run '^TestBuiltDistribution$' -count=1)
    done
fi
sha256sum -c locks.sha256
timing verify
cp dist/SHA256SUMS.txt "$job/batch.sha256"
cp dist/SOURCE.txt "$job/batch.sources"
/bin/bash "$job/hpc/publish-latest.sh" "$work/dist" "$project/dist" "$out" "$mode" "$platform"
if [[ -f $job/release.ref ]]; then
    mkdir "$job/release-batch"
    cp -R -- dist/. "$job/release-batch/"
    (cd "$job/release-batch" && sha256sum --strict --status -c "$job/batch.sha256")
fi
timing publish
