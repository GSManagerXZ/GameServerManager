#!/bin/bash
set +x
set -Eeuo pipefail
umask 077
ulimit -c 0
export LC_ALL=C
here=$(cd -P -- "$(dirname -- "$0")" && pwd -P)
project=${here%/*}
declare -A text=()
while read -r k v; do text[$k]=$v; done < "$here/login.zh"
msg() { printf '%s\n' "${text[$1]}"; }
fail() { msg "$1" >&2; exit 2; }
usage() { msg usage; msg help; }
mode=full platform=both out=latest action=submit ids= has_platform= has_out= tag= resume=
if (($# == 0)); then
    [[ -t 0 ]] || { usage; exit 2; }
    msg menu; read -r -p "${text[choose]}" choice
    case $choice in
        ''|1) ;;
        2) mode=plugins; read -r -p "${text[plugins]}" ids;;
        3) mode=agent;; 4) mode=panel;; 5) action=list;; 0) exit 0;;
        6) read -r -p "${text[tag]}" tag; [[ $tag ]] || fail bad;; *) fail bad;;
    esac
    if [[ $action != list ]]; then
        read -r -p "${text[platform]}" value; platform=${value:-both}
        read -r -p "${text[output]}" value; out=${value:-latest}
    fi
else
    case $1 in
        -h|--help) usage; exit 0;;
        --list-plugins) (($# == 1)) || fail bad; action=list; shift;;
        --resume-release) (($# == 2)) && [[ -n $2 ]] || fail bad; action=resume; resume=$2; shift 2;;
        release) (($# >= 2)) && [[ -n $2 ]] || fail bad; tag=$2; shift 2;;
        full|agent|panel) mode=$1; shift;;
        plugins) (($# >= 2)) || fail bad; mode=plugins; ids=$2; shift 2;;
    esac
    while (($#)); do
        case $1 in
            --platform) [[ $# -ge 2 && ! ${has_platform:-} ]] || fail bad; platform=$2; has_platform=1; shift 2;;
            --output) [[ $# -ge 2 && ! ${has_out:-} ]] || fail bad; out=$2; has_out=1; shift 2;;
            --prepare-only|--dry-run) [[ $action == submit ]] || fail bad; action=${1#--}; shift;;
            *) fail bad;;
        esac
    done
fi
[[ $platform =~ ^(both|windows|linux)$ ]] || fail bad
stable='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'
if [[ $tag ]]; then [[ $tag =~ ${stable}(-rc\.[1-9][0-9]*)?$ && $platform == both ]] || fail bad_tag; fi
[[ $out =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || fail folder
if [[ $mode == plugins ]]; then [[ $ids =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*(,[A-Za-z0-9_][A-Za-z0-9._-]*)*$ ]] || fail bad; fi
target=$project/dist/$out
[[ ! -L $target && ( ! -e $target || ( -d $target && -O $target ) ) ]] || fail folder
if [[ $action != list && $action != resume ]]; then
    printf 'mode=%s plugins=%s platform=%s output=%s\n' "$mode" "${ids:--}" "$platform" "$target"
    msg resources
    if [[ $tag ]]; then printf 'release=%s\n' "$tag"; msg upload_resources; fi
fi
[[ $action != dry-run ]] || exit 0
[[ -z ${SLURM_JOB_ID:-} ]] || { echo 'Run submit.sh on the login node.' >&2; exit 2; }
[[ $action != submit || -t 0 ]] || { usage; exit 2; }
trap 'rc=$?; if ((BASH_SUBSHELL == 0)); then echo "[login] line $LINENO, status $rc" >&2; msg failed >&2; fi' ERR
unset GIT_SSH GIT_SSH_COMMAND GIT_PROXY_COMMAND GIT_SSL_NO_VERIFY SSH_AUTH_SOCK GSM_RELEASE_SIGNING_KEY GSM_RELEASE_SIGNING_KEY_BASE64
unset GIT_TRACE GIT_TRACE_PACKET GIT_CURL_VERBOSE CARGO_LOG CARGO_HTTP_DEBUG CARGO_HTTP_PROXY
unset npm_config_proxy npm_config_https_proxy npm_config_noproxy NPM_CONFIG_PROXY NPM_CONFIG_HTTPS_PROXY NPM_CONFIG_NOPROXY
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY http_proxy https_proxy all_proxy no_proxy ftp_proxy
login_proxy=${GSM_LOGIN_PROXY:-}
unset GSM_LOGIN_PROXY
if [[ -z $login_proxy ]]; then
    cfg=$HOME/.config/proxy-url
    [[ -f $cfg && -O $cfg && ! -L $cfg && $(stat -c %a:%h "$cfg") == 600:1 ]] || fail proxy
    IFS= read -r login_proxy < "$cfg" || fail proxy
fi
[[ $login_proxy =~ ^http://([^/@[:space:]]+@)?[a-zA-Z0-9.-]+:[0-9]+/?$ ]] || fail proxy
online() (
    export http_proxy="$login_proxy" https_proxy="$login_proxy" GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/false
    if [[ -f $project/cache/roots.pem ]]; then export GIT_SSL_CAINFO="$project/cache/roots.pem"; fi
    "$@" 2> >(perl -pe 'BEGIN { $|=1; $p=$ENV{https_proxy} } s/\Q$p\E/[proxy]/g; s{https?://[^/\s]+\@}{[redacted]\@}g' >&2)
)
jobs=$HOME/scnet-hpc-jobs
slurm() { env -i HOME="$HOME" PATH="$PATH" USER="$(id -un)" "$@"; }
read_receipt() {
    local file=${1:-$job/slurm.receipt} receipt
    [[ -f $file && ! -L $file ]] || return 1
    receipt=$(<"$file") || return
    [[ $receipt =~ ^([1-9][0-9]*)(\;([A-Za-z0-9_.-]+))?$ ]] || return 1
    number=${BASH_REMATCH[1]}
    cluster_args=()
    if [[ -n ${BASH_REMATCH[3]:-} ]]; then cluster_args=(-M "${BASH_REMATCH[3]}"); fi
}
if [[ $tag || $action == resume ]]; then . "$here/release-login.sh"; fi
if [[ $action == resume ]]; then
    [[ $resume == "$jobs/"* && ${resume#"$jobs/"} =~ ^gsm-manual\.[A-Za-z0-9]{12}$ ]] || fail bad_resume
    job=$resume
    private_dir "$job" && read_receipt || fail bad_resume
    submit_release_upload
    exit 0
fi
if [[ $tag ]]; then
    if [[ $action == submit ]]; then release_preflight; check_upload_proxy; fi
    release_source
    revs="tag=$tag main=$main agent=$agent panel=$panel"
    printf '%s\n' "$revs"
else
    msg fetch
    if ! revs=$(online env GSM_LOGIN_PUBLIC_GIT=1 /bin/bash "$here/build.sh" --check-inputs); then
        fail fetch_failed
    fi
    printf '%s\n' "$revs"
    read -r agent panel extra <<< "${revs##*$'\n'}"
    [[ $agent =~ ^GSM_EXPECTED_AGENT=[a-f0-9]{40}$ && $panel =~ ^GSM_EXPECTED_PANEL=[a-f0-9]{40}$ && -z $extra ]] || fail fetch_failed
    agent=${agent#*=}; panel=${panel#*=}
fi
selection=$( (cd "$project/GSM-agent" && git show "$agent:plugins/build-manifest.json") | perl -MJSON::PP -0777 -e '
    my ($mode,$os,$ids,$action) = splice @ARGV,0,4;
    my $all = decode_json(<STDIN>)->{plugins};
    my %byid = map { $_->{id} => $_ } @$all;
    die "Duplicate plugin in build manifest\n" if keys(%byid) != @$all;
    my %seen;
    my @ids = $mode eq "plugins" ? split(/,/, $ids) : map { $_->{id} } @$all;
    for my $id (@ids) {
        my $p = $byid{$id} or die "Unknown plugin: $id\n";
        die "Duplicate plugin: $id\n" if $seen{$id}++;
        my @t = @{$p->{supportedTargets} // []};
        my %ok = map { $_->{os} => 1 } grep { $_->{arch} eq "x86_64" } @t;
        my @allowed = grep { !@t || $ok{$_} } qw(linux windows);
        print "$id $p->{version} ", join(",",@allowed),"\n" if $action eq "list";
        next if $action eq "list" || $mode eq "agent" || $mode eq "panel";
        my @chosen = grep { $os eq "both" || $os eq $_ } @allowed;
        die "Unsupported target: $id/$os\n" if !@chosen && $mode eq "plugins";
        for my $s (qw(linux windows)) {
            next unless $os eq "both" || $os eq $s;
            if (!grep { $_ eq $s } @chosen) { print STDERR "Skip $id/$s (unsupported)\n"; next }
            my $pkg = $p->{package} // "-";
            die "Invalid package: $id\n" unless $id =~ /\A[A-Za-z0-9_][A-Za-z0-9_.-]*\z/ && ($pkg =~ /\A[A-Za-z0-9_][A-Za-z0-9_.-]*\z/ || ($pkg eq "-" && ($p->{goModule} // "") eq "network-egress"));
            print "$s $id $pkg\n";
        }
    }' -- "$mode" "$platform" "$ids" "$action")
if [[ $action == list ]]; then printf '%s\n' "$selection"; exit 0; fi
if [[ -n $selection ]]; then printf '%s\n' "$selection"; fi
mkdir -p -- "$jobs"
for d in "$jobs" "$project" "$project/dist" "$project/cache" "$project/cache/downloads" "$HOME/.gsmanager-signing"; do
    [[ -O $d && -d $d && $(realpath -- "$d") == "$d" && $(stat -c %a "$d") == 700 ]] || { echo "Invalid private directory: $d" >&2; exit 3; }
done
key=$HOME/.gsmanager-signing/owner-release.pk8
[[ -O $key && -f $key && ! -L $key && $(stat -c %a:%h "$key") == 600:1 ]] || { echo 'Invalid key permissions.' >&2; exit 3; }
job=$(mktemp -d "$jobs/gsm-manual.XXXXXXXXXXXX")
cd "$job"
printf 'work_dir=%s\n' "$job"
mkdir hpc
cp "$here"/{offline.sh,scratch.sh,toolchain.sh,release.cjs,publish-latest.sh,tools.lock,node,exec-path.cjs,selection.rs} hpc/
cp "$project/build.inputs" .
printf '%s\n' "$project" "$mode" "$platform" "$out" "$agent" "$panel" > request
printf '%s\n' "$selection" > selection
(cd "$project/GSM-agent" && git archive --prefix=GSM-agent/ "$agent") > agent.tar
(cd "$project/GSM-panel" && git archive --prefix=GSM-panel/ "$panel") > panel.tar
printf 'source=%ss\n' "$SECONDS"
if [[ $tag && $action == submit ]]; then
    cp "$here"/{release-login.sh,publish-rains3.sh,login.zh} hpc/
    printf '%s\n' "$tag" "$main" "$tag_oid" > release.ref
    printf 'Release: <%s/releases/tag/%s>\n' "${GSM_RELEASE_GIT_URL%.git}" "$tag" > release-notes.md
fi
source_files=(request selection build.inputs hpc/* agent.tar panel.tar)
if [[ -f release.ref ]]; then source_files+=(release.ref release-notes.md); fi
name=gsm-${job##*.}
check_partition() { whichpartition | awk '$1=="kshctest" && $NF ~ /(^|,)2\.33(,|$)/ {ok=1} END{exit !ok}'; }
submit_job() {
    slurm sbatch --parsable --export=HOME,PATH,USER \
        --job-name="$name" --partition=kshctest --nodes=1 --ntasks-per-node=16 --mem=32768M --time=00:30:00 \
        --exclusive '--comment={glibcVersion:2.33}' --chdir="$job" --output="$job/build.log" --error="$job/build.log" "$@"
}
cleanup_hold() {
    local rc=$?
    (( BASH_SUBSHELL == 0 )) || return "$rc"
    trap - EXIT ERR
    trap '' INT HUP TERM
    if ((release_attempted)); then
        msg release_unknown >&2
        printf 'Job ID: %s; job_name=%s\n' "$number" "$name" >&2
    elif read_receipt; then
        if slurm scancel "${cluster_args[@]+"${cluster_args[@]}"}" "$number"; then
            msg cancel_requested >&2
            printf 'Job ID: %s\n' "$number" >&2
            if [[ $tag && -e $job/upload.receipt ]]; then msg upload_cancel_dependency >&2; fi
            exit "$rc"
        fi
        msg cancel_unknown >&2
        printf 'Job ID: %s; job_name=%s\n' "$number" "$name" >&2
    else
        msg unknown >&2
        printf 'job_name=%s\n' "$name" >&2
    fi
    exit 2
}
held=0
if [[ $action == submit && $mode == full ]]; then
    check_partition
    sha256sum "${source_files[@]}" > source.sha256
    source_digest=$(sha256sum source.sha256); source_digest=${source_digest%% *}
    printf 'job_name=%s\n' "$name"
    : > "$job/slurm.receipt"
    release_attempted=0
    trap cleanup_hold EXIT
    trap 'exit 130' INT
    trap 'exit 129' HUP
    trap 'exit 143' TERM
    # Bind source before dependencies exist; require the later approval manifest before building.
    if ! submit_job --hold --wrap="printf '%s  source.sha256\n' '$source_digest' | sha256sum -c - && sha256sum -c source.sha256 && sha256sum -c approved.sha256 && sha256sum -c inputs.sha256 && exec /bin/bash hpc/offline.sh" > "$job/slurm.receipt"; then exit 2; fi
    read_receipt || exit 2
    held=1
    msg held
    printf 'Job ID: %s\n' "$number"
    if [[ $tag ]]; then submit_release_upload "$source_digest"; fi
    source_files=(source.sha256)
fi
msg deps
started=$SECONDS
( . "$here/prepare.sh" )
unset login_proxy
printf 'dependencies=%ss\n' "$((SECONDS-started))"
sha256sum "${source_files[@]}" deps.tar downloads/* > inputs.sha256
digest=$(sha256sum inputs.sha256); digest=${digest%% *}
printf 'prepare=%ss SHA256=%s\n' "$SECONDS" "$digest"
if ((held)); then msg held_ready; else msg ready; fi
[[ $action != prepare-only ]] || exit 0
if ((!held)); then check_partition; fi
printf '%s\nmode=%s platform=%s output=%s\n%s\n' "$revs" "$mode" "$platform" "$target" "$selection"
msg resources
if [[ $tag ]]; then msg upload_resources; prompt=confirm_publish
elif ((held)); then prompt=confirm_release; else prompt=confirm; fi
if ! read -r -p "${text[$prompt]}" answer || [[ $answer != yes ]]; then
    if ((!held)); then msg cancel; fi
    exit 0
fi
touch inputs.sha256
if ((held)); then
    printf '%s  inputs.sha256\n' "$digest" > approved.tmp
    mv -T -- approved.tmp approved.sha256
    if [[ $tag ]]; then printf './submit.sh --resume-release %q\n' "$job"; fi
    release_attempted=1
    if ! slurm scontrol "${cluster_args[@]+"${cluster_args[@]}"}" release "$number"; then exit 2; fi
    trap - EXIT ERR INT HUP TERM
    printf 'Job ID: %s\nsqueue -j %s\ntail -f %s/build.log\n' "$number" "$number" "$job"
    msg released
    exit 0
fi
trap - ERR
printf 'job_name=%s\n' "$name"
# Submit only from the user's interactive terminal. Never retry an ambiguous reply.
if ! receipt=$(submit_job \
    --wrap="printf '%s  inputs.sha256\\n' '$digest' | sha256sum -c - && sha256sum -c inputs.sha256 && exec /bin/bash hpc/offline.sh"); then fail unknown; fi
number=${receipt%%;*}
[[ $number =~ ^[0-9]+$ ]] || fail unknown
msg submitted
printf 'Job ID: %s\nsqueue -j %s\ntail -f %s/build.log\n' "$number" "$number" "$job"
