# Only sourced by submit.sh, in a login-side subshell.
set -Eeuo pipefail
cache=$project/cache
. "$job/hpc/toolchain.sh"
stage=$(mktemp -d /tmp/gsm-input.XXXXXXXXXX)
cleanup_inputs() {
    if [[ $stage == /tmp/gsm-input.?????????? && -O $stage && ! -L $stage && $(realpath "$stage") == "$stage" ]]; then
        if [[ -d $stage/mod && ! -L $stage/mod ]]; then chmod -R u+rwX -- "$stage/mod"; fi
        rm -rf -- "$stage"
    fi
}
trap cleanup_inputs EXIT
mkdir "$job/downloads"
cd "$stage"
tar -xf "$job/agent.tar"; tar -xf "$job/panel.tar"
sha256sum "${locks[@]}" > locks.sha256
export SSL_CERT_FILE=$cache/roots.pem CARGO_HTTP_CAINFO=$cache/roots.pem npm_config_cafile=$cache/roots.pem
export GOPROXY='https://goproxy.cn|https://mirrors.aliyun.com/goproxy/' GOSUMDB='sum.golang.org https://goproxy.cn/sumdb/sum.golang.org'
export CARGO_NET_RETRY=1 CARGO_HTTP_TIMEOUT=45
exec 8>"$cache/.prepare.lock"
flock -w 300 8 || { echo 'Another preparation is using the cache. Retry later.' >&2; exit 1; }
mkdir -p "$cache/ready"
[[ -O $cache/ready && ! -L $cache/ready && $(stat -c %a "$cache/ready") == 700 ]]
while read -r sha file url; do
    [[ $file =~ ^[A-Za-z0-9_+.-]+$ && $url == https://* && ! -L $cache/downloads/$file ]]
    needed "$file" || continue
    algo=sha256sum; if [[ ${#sha} == 128 ]]; then algo=sha512sum; fi
    if ! printf '%s  %s\n' "$sha" "$cache/downloads/$file" | "$algo" --status -c -; then
        echo "Downloading $file"
        online /usr/bin/curl -q -fsSL --proto '=https' --proto-redir '=https' --cacert "$SSL_CERT_FILE" --retry 2 --connect-timeout 15 --max-time 240 -o "$stage/$file" "$url"
        printf '%s  %s\n' "$sha" "$stage/$file" | "$algo" -c -
        temporary=$(mktemp "$cache/downloads/.tool.XXXXXXXX")
        cp "$stage/$file" "$temporary"; mv -fT "$temporary" "$cache/downloads/$file"
    fi
    ln "$cache/downloads/$file" "$dl/$file"
done < "$job/hpc/tools.lock"
# The index covers the entire workspace even when only one package is built.
fingerprint=$({ sha256sum locks.sha256 "$job/hpc/tools.lock" "$job/hpc/toolchain.sh" "$here/prepare.sh" | cut -d' ' -f1;
    printf '%s\n' "${targets[@]}"; (cd GSM-agent && sha256sum Cargo.toml */*/Cargo.toml); } | sha256sum)
base=$cache/ready/${fingerprint%% *}
if [[ -f $base.tar && ! -L $base.tar && -f $base.sha256 && ! -L $base.sha256 ]] && sha256sum --status -c "$base.sha256"; then
    ln "$base.tar" "$job/deps.tar"
    echo 'Offline dependencies: verified cache hit.'
    exit 0
fi
echo 'Offline dependencies: checking locked inputs.'
{ type module >/dev/null 2>&1 || . /etc/profile.d/modules.sh; }
module load compiler/gcc/12.2.0
init_tools
unpack_tools prepare
tar -xf "$cache/cargo.tar" -C cargo/registry
if ((windows)); then tar -xf "$cache/windows-crates.tar" -C cargo/registry; fi
if ((need_go)); then tar -xf "$cache/go.tar" -C mod/cache; fi
if ((panel_build)) && [[ -d $cache/npm/_cacache ]]; then cp -R "$cache/npm/_cacache" npm/; fi
# Seed changed lock sets from the last verified downloads, never from build outputs.
for group in cargo go npm; do
    if [[ $group == go && $need_go == 0 || $group == npm && $panel_build == 0 ]]; then continue; fi
    last=$cache/ready/$group.last
    if [[ -f $last && ! -L $last ]]; then
        read -r previous < "$last"
        if [[ $previous =~ ^[a-f0-9]{64}$ ]] && sha256sum --status -c "$cache/ready/$previous.sha256"; then
            case $group in cargo) members=(cargo/registry/index cargo/registry/cache);; go) members=(mod/cache/download);; npm) members=(npm/_cacache);; esac
            tar -xf "$cache/ready/$previous.tar" "${members[@]}"
        fi
    fi
done
# Cargo does not always re-hash an already cached crate on fetch.
perl -MDigest::SHA -e '
    my ($name,$version);
    while (<>) {
        $name=$1 if /^name = "([A-Za-z0-9_-]+)"/;
        $version=$1 if /^version = "([A-Za-z0-9.+-]+)"/;
        next unless /^checksum = "([0-9a-f]{64})"/;
        my $hash=$1;
        for my $f (glob("cargo/registry/cache/index.crates.io-*/$name-$version.crate")) {
            open my $fh,"<",$f or die "Cannot read $f";
            next if Digest::SHA->new(256)->addfile($fh)->hexdigest eq $hash;
            unlink $f or die "Cannot discard corrupt crate";
        }
    }' GSM-agent/Cargo.lock
(
    cd GSM-agent
    [[ ! -e .cargo/config && ! -e .cargo/config.toml ]] || { echo 'Review custom Cargo sources before preparing.' >&2; exit 1; }
    args=(fetch --locked "${targets[@]}")
    if ! cargo "${args[@]}" --offline 2> "$stage/cargo-missing"; then
        echo 'Fetching missing crates through login proxy.'
        online timeout 300s cargo "${args[@]}"
    fi
    cargo "${args[@]}" --offline
)
parts=(cargo/registry/index cargo/registry/cache)
for m in "${modules[@]+"${modules[@]}"}"; do
    ( cd "$m"
      if ! GOPROXY=off go mod download 2>/dev/null; then online timeout 300s go mod download; fi
      GOPROXY=off go mod download; GOPROXY=off go mod verify )
done
if ((need_go)); then parts+=(mod/cache/download); fi
if ((panel_build)); then
    ( cd GSM-panel/web
      [[ ! -e .npmrc ]] || { echo 'Review project npm configuration first.' >&2; exit 1; }
      if ! npm ci --ignore-scripts --offline --no-audit --no-fund 2> "$stage/npm-missing"; then
          online timeout 360s npm ci --ignore-scripts --prefer-offline --no-audit --no-fund
          npm ci --ignore-scripts --offline --no-audit --no-fund
      fi )
    parts+=(npm/_cacache)
fi
sha256sum -c locks.sha256
tmp=$(mktemp "$cache/ready/.deps.XXXXXXXX")
tar -cf "$tmp" "${parts[@]}"
mv -fT "$tmp" "$base.tar"
sha256sum "$base.tar" > "$base.sha256.new"
mv -fT "$base.sha256.new" "$base.sha256"
ln "$base.tar" "$job/deps.tar"
for group in cargo go npm; do
    if [[ $group == go && $need_go == 0 || $group == npm && $panel_build == 0 ]]; then continue; fi
    printf '%s\n' "${fingerprint%% *}" > "$cache/ready/$group.last"
done
echo 'Offline dependencies: verified new snapshot.'
