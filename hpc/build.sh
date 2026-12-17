#!/bin/bash
set +x
set -eo pipefail
umask 077
ulimit -c 0
# Resolve once, before loading modules or starting a subshell. For bash -c,
# pass the entry path as $0 when sourcing the script.
entry=${BASH_SOURCE[0]:-$0}
project=$(cd -P -- "$(dirname -- "$entry")/.." && pwd -P)
[[ $entry -ef $project/hpc/build.sh ]] || { echo 'Cannot locate hpc/build.sh; use bash /path/to/hpc/build.sh.' >&2; exit 2; }
if [[ ${1:-} != --check-inputs ]]; then
    [[ ${SLURM_JOB_ID:-} =~ ^[0-9]+$ ]] || { echo 'A Slurm allocation is required.' >&2; exit 2; }
    [[ ${GSM_EXPECTED_AGENT:-} =~ ^[a-f0-9]{40}$ && ${GSM_EXPECTED_PANEL:-} =~ ^[a-f0-9]{40}$ ]] || {
        echo 'Run --check-inputs and pin both revisions in the approved job.' >&2; exit 6;
    }
fi
read -r GSM_RELEASE_PUBLIC_KEY_HEX extra < "$project/build.inputs"
[[ -z $extra && $GSM_RELEASE_PUBLIC_KEY_HEX =~ ^[a-f0-9]{64}$ ]] || exit 5
if ! declare -F online >/dev/null; then online() { "$@"; }; fi
# Never merge into a checkout. Serialize fetches, then use the exact object IDs
# even if another job advances the remote-tracking refs during this build.
{
    flock -w 120 9 || { echo 'Cannot lock source refresh; retry later.' >&2; exit 6; }
    for repo in GSM-agent GSM-panel; do
        url="ssh://git@gh-scnet-${repo,,}/GSManagerXZ/$repo.git"
        (
            cd "$project/$repo"
            online timeout 90s git fetch --no-tags --no-recurse-submodules "$url" refs/heads/main:refs/remotes/github/main </dev/null
        ) || { echo "$repo: GitHub fetch failed; refusing cached code." >&2; exit 6; }
    done
    for repo in GSM-agent GSM-panel; do
        url="ssh://git@gh-scnet-${repo,,}/GSManagerXZ/$repo.git"
        rev=$(cd "$project/$repo" && git rev-parse --verify 'refs/remotes/github/main^{commit}')
        tip=$(cd "$project/$repo" && online timeout 45s git ls-remote --exit-code "$url" refs/heads/main </dev/null) || {
            echo "$repo: cannot confirm GitHub main; retry source refresh." >&2; exit 6;
        }
        [[ $rev =~ ^[a-f0-9]{40}$ && $tip == "$rev"$'\trefs/heads/main' ]] || {
            echo "$repo: main moved during fetch; retry source refresh." >&2; exit 6;
        }
        if [[ $repo == GSM-agent ]]; then AGENT_REV=$rev; else PANEL_REV=$rev; fi
        echo "$repo main $rev"
    done
} 9> "$project/.source-refresh.lock"
if [[ ${1:-} == --check-inputs ]]; then
    printf 'GSM_EXPECTED_AGENT=%s GSM_EXPECTED_PANEL=%s\n' "$AGENT_REV" "$PANEL_REV"
    exit 0
fi
if [[ $AGENT_REV != "$GSM_EXPECTED_AGENT" || $PANEL_REV != "$GSM_EXPECTED_PANEL" ]]; then
    echo 'GitHub main changed since approval; recheck both commits and submit a new plan.' >&2; exit 6
fi
export AGENT_REV PANEL_REV GSM_RELEASE_PUBLIC_KEY_HEX
{ type module >/dev/null 2>&1 || . /etc/profile.d/modules.sh; }
module load compiler/devtoolset/7.3.1
module load compiler/gcc/12.2.0
module -t list
set -u
trap 'echo "Build failed at line $LINENO (status $?)" >&2' ERR
export LC_ALL=C
unset GSM_RELEASE_SIGNING_KEY GSM_RELEASE_SIGNING_KEY_BASE64 GSM_TRUSTED_FILE_BUNDLE_SHA256
cache=$project/cache
job=$(pwd -P)
owner=$HOME/.gsmanager-signing
for d in "$project" "$job" "$cache" "$cache/downloads" "$project/dist" "$owner"; do
    [[ -O $d && -d $d && $(realpath "$d") == "$d" && $(stat -c %a "$d") == 700 ]] || exit 3
done
key=$owner/owner-release.pk8
[[ -f $key && ! -L $key && -O $key && $(stat -c %a:%h "$key") == 600:1 ]] || { echo 'Check owner key permissions.' >&2; exit 4; }
getconf GNU_LIBC_VERSION
[[ $(getconf GNU_LIBC_VERSION) == 'glibc 2.33' ]] || exit 33
for tool in gcc git zip unzip ar xz readelf; do command -v "$tool"; done
work=$(/bin/bash "$project/hpc/scratch.sh")
cleanup() {
    local rc=$?
    cd "$job" || exit 1
    if [[ ${work##*/} == gsm-"$SLURM_JOB_ID".?????????? && -O $work && ! -L $work && $(realpath "$work") == "$work" ]]; then
        # Go makes module directories read-only. Never chmod shared caches or linked files.
        if [[ -d $work/mod && ! -L $work/mod ]]; then chmod -R u+rwX -- "$work/mod"; fi
        rm -rf -- "$work"
    else
        echo 'Unexpected scratch path; cleanup refused.' >&2; exit 1
    fi
    exit "$rc"
}
trap cleanup EXIT
cd "$work"
mkdir -p home tmp tools/{bin,libc,npm,rust,mingw} cargo/registry mod/cache win dist
for repo in GSM-agent GSM-panel; do
    if [[ $repo == GSM-agent ]]; then rev=$AGENT_REV; else rev=$PANEL_REV; fi
    (cd "$project/$repo" && git archive --prefix="$repo/" "$rev") | tar -xf -
done
sha256sum GSM-agent/Cargo.lock GSM-{agent/plugins/network-egress,panel}/go.{mod,sum} GSM-panel/web/package-lock.json > locks.sha256
export HOME=$work/home TMPDIR=$work/tmp CARGO_HOME=$work/cargo CARGO_TARGET_DIR=$work/target
export GOCACHE=$work/go-cache GOMODCACHE=$work/mod GOWORK=off GOTOOLCHAIN=local
export CARGO_BUILD_JOBS=${GSM_JOBS:-16} GOMAXPROCS=${GSM_JOBS:-16} CARGO_INCREMENTAL=0
export CC=gcc CXX=g++ SSL_CERT_FILE=$cache/roots.pem CARGO_HTTP_CAINFO=$cache/roots.pem
export PATH="$work/tools/bin:$work/tools/go/bin:$work/tools/rust/bin:$PATH"
export GOPROXY='https://goproxy.cn|https://mirrors.aliyun.com/goproxy/' GOSUMDB='sum.golang.org https://goproxy.cn/sumdb/sum.golang.org'
export npm_config_registry=https://registry.npmmirror.com/ npm_config_replace_registry_host=always
export npm_config_cache=$cache/npm npm_config_prefer_offline=true npm_config_audit=false npm_config_fund=false npm_config_update_notifier=false
export npm_config_strict_ssl=true npm_config_fetch_retries=1 npm_config_fetch_timeout=30000
linux=x86_64-unknown-linux-gnu
win=x86_64-pc-windows-gnu
mingw=x86_64-w64-mingw32
dl=$cache/downloads
while read -r sha file url; do
    [[ $file =~ ^[A-Za-z0-9._+-]+$ && $url == https://* && ! -L $dl/$file ]] || exit 7
    algo=sha256sum; if [[ ${#sha} == 128 ]]; then algo=sha512sum; fi
    if [[ ! -f $dl/$file ]]; then
        echo "Downloading $file"
        online /usr/bin/curl -q -fsSL --proto '=https' --proto-redir '=https' --cacert "$SSL_CERT_FILE" --retry 2 --connect-timeout 15 --max-time 240 -o "$work/$file" "$url" </dev/null
        printf '%s  %s\n' "$sha" "$work/$file" | "$algo" -c -
        cp "$work/$file" "$dl/.$file.$SLURM_JOB_ID"
        mv -T "$dl/.$file.$SLURM_JOB_ID" "$dl/$file"
    fi
    printf '%s  %s\n' "$sha" "$dl/$file" | "$algo" -c -
done < "$project/hpc/tools.lock"
for part in rustc cargo rust-std; do
    targets=($linux)
    if [[ $part == rust-std ]]; then targets+=(x86_64-unknown-linux-musl "$win"); fi
    for t in "${targets[@]}"; do
        name=$part-1.94.0-$t; sub=$part
        if [[ $part == rust-std ]]; then sub=$part-$t; fi
        tar -xJf "$dl/$name.tar.xz" -C tools/rust --strip-components=2 "$name/$sub"
    done
done
tar -xzf "$dl/go1.27.4.linux-amd64.tar.gz" -C tools
tar -xJf "$dl/node-v24.16.0-linux-x64.tar.xz" -C tools node-v24.16.0-linux-x64/bin/node
tar -xzf "$dl/npm.tgz" -C tools/npm --strip-components=1
ar p "$dl/libc6.deb" data.tar.xz | tar -xJf - -C tools/libc ./lib/x86_64-linux-gnu
cp "$project/hpc/node" tools/bin/node; chmod 700 tools/bin/node
cp "$project/hpc/exec-path.cjs" tools/
ln -s ../npm/bin/npm-cli.js tools/bin/npm
for pkg in binutils gcc-base gcc-win32 gcc-runtime mingw-common mingw-dev gmp isl mpc mpfr; do
    member=$(ar t "$dl/$pkg.deb" | awk '/^data\.tar\.(xz|gz)$/{print}')
    case $member in data.tar.xz) flag=J;; data.tar.gz) flag=z;; *) echo "Unsupported Debian archive: $pkg" >&2; exit 8;; esac
    ar p "$dl/$pkg.deb" "$member" | tar -x${flag}f - -C tools/mingw ./usr
done
cross=$work/tools/mingw/usr
ln -s "$mingw-gcc-win32" "$cross/bin/$mingw-gcc"
export PATH="$cross/bin:$PATH"
export CC_x86_64_pc_windows_gnu=$mingw-gcc AR_x86_64_pc_windows_gnu=$mingw-ar CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=$mingw-gcc
cross_run() { LD_LIBRARY_PATH="$cross/lib/x86_64-linux-gnu:${LD_LIBRARY_PATH:-}" "$@"; }
printf 'int main(void){return 0;}\n' | cross_run "$mingw-gcc" -x c - -o probe.exe
rustc -V; cargo -V; go version; node -v; npm -v
test "$(npm -v)" = 11.6.1
tar -xf "$cache/cargo.tar" -C cargo/registry
tar -xf "$cache/windows-crates.tar" -C cargo/registry
tar -xf "$cache/go.tar" -C mod/cache
cd GSM-agent
args=(fetch --locked --target "$linux" --target x86_64-unknown-linux-musl --target "$win")
if ! cargo "${args[@]}" --offline; then
    printf '%s\n' '[source.crates-io]' 'replace-with="rsproxy"' '[source.rsproxy]' 'registry="sparse+https://rsproxy.cn/index/"' > "$CARGO_HOME/config.toml"
    online cargo "${args[@]}"
fi
for dir in "$work/GSM-panel" "$work/GSM-agent/plugins/network-egress"; do
    (cd "$dir" && online go mod download && go mod verify)
done
cd "$work/GSM-panel/web"
online timeout -k 15s 360s npm ci --ignore-scripts --no-audit --no-fund
unset -f online
export CARGO_NET_OFFLINE=true GOPROXY=off npm_config_offline=true
cd "$work/GSM-agent"
cargo build --locked --release --target "$linux" -p gsm-dev-run
export GSM_TOOL=$CARGO_TARGET_DIR/$linux/release/gsm-dev-run
"$GSM_TOOL" --workspace "$PWD" --with-panel --package-only "$work/native" both
packages=$(node "$project/hpc/release.cjs" packages)
read -r -a pkgs <<< "$packages"
args=(-p gsm-agent -p gsm-setup -p gsm-dev-client)
for pkg in "${pkgs[@]}"; do args+=(-p "$pkg"); done
cross_run cargo build --locked --release --target "$win" "${args[@]}"
cd "$work"
cp "$CARGO_TARGET_DIR/$win/release/"*.exe win/
(cd GSM-panel && CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -mod=readonly -trimpath -ldflags "-X github.com/GSManagerXZ/GSM-panel/internal/systemupgrade.ReleasePublicKeyHex=$GSM_RELEASE_PUBLIC_KEY_HEX" -o "$work/win/gsm-panel.exe" .)
(cd GSM-agent/plugins/network-egress && CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -mod=readonly -trimpath -buildvcs=false -o "$work/win/gsm-network-egress.exe" .)
for f in win/*.exe; do
    "$mingw-objdump" -p "$f" > "$work/imports"
    awk -v exe="$f" '/file format pei-x86-64/{ok=1} /DLL Name:/{print exe,$3; if(tolower($3) ~ /^(libgcc|libwinpthread|libstdc|libssp)/)bad=1} END{exit (!ok || bad)}' "$work/imports" >> "$job/imports.log"
done
sha256sum -c locks.sha256
node "$project/hpc/release.cjs" publish "$key"
tar -xzOf suite-linux/gsmanager-linux-x86_64.tar.gz bin/gsm-file-executor > executor
tar -xzOf suite-linux/web-upgrade/file-components-linux-x86_64.tar.gz bin/gsm-file-executor | cmp - executor
readelf -hW executor | awk '/Class:.*ELF64/{a=1} /Machine:.*X86-64/{b=1} END{exit !(a&&b)}'
readelf -lW executor | awk '/^[ ]*LOAD /{a=1} /INTERP/{b=1} END{exit !(a&&!b)}'
readelf -dW executor | awk '/NEEDED/{bad=1} END{exit bad}'
for os in linux windows; do
    (cd GSM-panel && GSM_TEST_DISTRIBUTION_OS=$os GSM_TEST_DISTRIBUTION="$work/dist/gsmanager-$os-x86_64.zip" go test ./internal/systemupgrade -run '^TestBuiltDistribution$' -count=1)
done
out=$project/dist/$SLURM_JOB_ID
test ! -e "$out"
pending=$(mktemp -d "$project/dist/.pending-$SLURM_JOB_ID.XXXXXXXX")
cp dist/* "$pending/"
(cd "$pending" && sha256sum -c SHA256SUMS.txt)
mv -T "$pending" "$out"
echo "Verified GitHub assets: $out"
