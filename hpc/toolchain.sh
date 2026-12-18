# Sourced from a private preparation or build directory. No network access.
linux=x86_64-unknown-linux-gnu
musl=x86_64-unknown-linux-musl
win=x86_64-pc-windows-gnu
mingw=x86_64-w64-mingw32
panel_build=0 go_plugin=0 executor=0 windows=0 native=0
if [[ $mode == full || $mode == panel ]]; then panel_build=1; fi
if [[ $mode != plugins ]]; then
    if [[ $platform != linux ]]; then windows=1; fi
    if [[ $platform != windows ]]; then native=1; fi
fi
while read -r os id pkg; do
    if [[ $os == windows ]]; then windows=1; fi
    if [[ $os == linux ]]; then native=1; fi
    if [[ $os/$id == linux/file.manager ]]; then executor=1; fi
    if [[ $id == network.egress ]]; then go_plugin=1; fi
done < "$job/selection"
need_go=$((panel_build || go_plugin))
targets=(--target "$linux")
if ((windows)); then targets+=(--target "$win"); fi
if ((executor)); then targets+=(--target "$musl"); fi
dl=$job/downloads
needed() {
    case $1 in
        *-musl.tar.xz) ((executor));;
        *-windows-gnu.tar.xz) ((windows));;
        libc6.deb|node-*) return 0;;
        *.deb) ((windows));;
        go*.tar.gz) ((need_go));;
        npm.tgz) ((panel_build));;
        rust*|cargo*) return 0;;
        *) return 1;;
    esac
}
init_tools() {
    mkdir -p home tmp tools/{bin,libc,npm,rust,mingw} cargo/registry mod/cache npm
    export HOME=$PWD/home TMPDIR=$PWD/tmp CARGO_HOME=$PWD/cargo CARGO_TARGET_DIR=$PWD/target
    export GOCACHE=$PWD/go-cache GOMODCACHE=$PWD/mod GOWORK=off GOTOOLCHAIN=local GOENV=off
    export CARGO_INCREMENTAL=0 CC=gcc CXX=g++
    export PATH="$PWD/tools/bin:$PWD/tools/go/bin:$PWD/tools/rust/bin:$PATH"
    export npm_config_registry=https://registry.npmmirror.com/ npm_config_replace_registry_host=always
    export npm_config_cache=$PWD/npm npm_config_prefer_offline=true npm_config_audit=false npm_config_fund=false
    export npm_config_update_notifier=false npm_config_strict_ssl=true npm_config_fetch_retries=1 npm_config_fetch_timeout=30000
    export npm_config_logs_max=0 npm_config_userconfig=/dev/null
}
unpack_tools() {
    local part t name sub member flag pkg
    for part in rustc cargo rust-std; do
        if [[ $1 == prepare && $part == rust-std ]]; then continue; fi
        for t in "$linux" "$musl" "$win"; do
            [[ $part == rust-std || $t == "$linux" ]] || continue
            name=$part-1.94.0-$t; sub=$part
            needed "$name.tar.xz" || continue
            if [[ $part == rust-std ]]; then sub=$part-$t; fi
            tar -xJf "$dl/$name.tar.xz" -C tools/rust --strip-components=2 "$name/$sub"
        done
    done
    if ((need_go)); then tar -xzf "$dl/go1.27.4.linux-amd64.tar.gz" -C tools; go version; fi
    if [[ $1 == build || $panel_build == 1 ]]; then
        tar -xJf "$dl/node-v24.16.0-linux-x64.tar.xz" -C tools node-v24.16.0-linux-x64/bin/node
        ar p "$dl/libc6.deb" data.tar.xz | tar -xJf - -C tools/libc ./lib/x86_64-linux-gnu
        cp "$job/hpc/node" tools/bin/node; chmod 700 tools/bin/node
        cp "$job/hpc/exec-path.cjs" tools/
        node -v
    fi
    if ((panel_build)); then
        tar -xzf "$dl/npm.tgz" -C tools/npm --strip-components=1
        ln -s ../npm/bin/npm-cli.js tools/bin/npm
        [[ $(npm -v) == 11.6.1 ]]
    fi
    rustc -V; cargo -V
    if [[ $1 == prepare || $windows == 0 ]]; then return; fi
    for pkg in binutils gcc-base gcc-win32 gcc-runtime mingw-common mingw-dev gmp isl mpc mpfr; do
        member=$(ar t "$dl/$pkg.deb" | awk '/^data\.tar\.(xz|gz)$/{print}')
        case $member in data.tar.xz) flag=J;; data.tar.gz) flag=z;; *) echo "Unsupported archive: $pkg" >&2; return 8;; esac
        ar p "$dl/$pkg.deb" "$member" | tar -x${flag}f - -C tools/mingw ./usr
    done
    cross=$PWD/tools/mingw/usr
    ln -s "$mingw-gcc-win32" "$cross/bin/$mingw-gcc"
    export PATH="$cross/bin:$PATH"
    export CC_x86_64_pc_windows_gnu=$mingw-gcc AR_x86_64_pc_windows_gnu=$mingw-ar CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=$mingw-gcc
    printf 'int main(void){return 0;}\n' | cross_run "$mingw-gcc" -x c - -o probe.exe
}
cross_run() { LD_LIBRARY_PATH="$cross/lib/x86_64-linux-gnu:${LD_LIBRARY_PATH:-}" "$@"; }
locks=(GSM-agent/Cargo.lock)
modules=()
if ((panel_build)); then modules+=(GSM-panel); locks+=(GSM-panel/web/package{,-lock}.json); fi
if ((go_plugin)); then modules+=(GSM-agent/plugins/network-egress); fi
for m in "${modules[@]+"${modules[@]}"}"; do locks+=("$m"/go.{mod,sum}); done
