#!/bin/bash
# Run a disposable copy with fake Git and Slurm commands.
set -euo pipefail
umask 077
here=$(cd -P -- "$(dirname -- "$0")" && pwd -P)
t=$(mktemp -d /tmp/gsm-cli.XXXXXXXX)
trap 'if [[ -O $t && ! -L $t && $t == /tmp/gsm-cli.???????? && $(realpath "$t") == "$t" ]]; then rm -rf -- "$t"; fi' EXIT
export HOME=$t PATH="$t/bin:$PATH" GSM_LOGIN_PROXY=http://fixture.invalid:1234
cd "$t"
mkdir -p bin project/{dist,hpc,cache/downloads,GSM-agent,GSM-panel} .gsmanager-signing
touch .gsmanager-signing/owner-release.pk8
cp "$here"/login.zh project/hpc/
perl -pe 's/\b(sbatch|scontrol|scancel)\b/mock-$1/g; s/-t 0/-n fixture/g' "$here/submit.sh" > project/hpc/submit.sh
perl -ne 'exit 1 if /(?<!mock-)\b(sbatch|scontrol|scancel)\b/' project/hpc/submit.sh
chmod 700 project/hpc/submit.sh
printf '%064d\n' 1 > project/build.inputs
touch project/hpc/{offline.sh,scratch.sh,toolchain.sh,release.cjs,publish-latest.sh,tools.lock,node,exec-path.cjs,selection.rs}
printf 'echo approved-build\n' > project/hpc/offline.sh
cat > project/hpc/build.sh <<'SH'
set -eu
[[ $1 == --check-inputs && $https_proxy == http://fixture.invalid:1234 && $GSM_LOGIN_PUBLIC_GIT == 1 && -z ${GIT_SSH:-} ]]
echo fetch >> "$HOME/calls"
[[ ! -f $HOME/bad-fetch ]]
printf 'GSM_EXPECTED_AGENT=%040d GSM_EXPECTED_PANEL=%040d\n' 1 2
SH
cat > bin/git <<'SH'
#!/bin/bash
case $1 in
    archive) echo "$2";;
    show) echo '{"plugins":[{"id":"example","package":"p","supportedTargets":[{"os":"linux","arch":"x86_64"}]}]}';;
    *) exit 3;;
esac
SH
cat > project/hpc/prepare.sh <<'SH'
echo prepare >> "$HOME/calls"
if [[ -f $HOME/missing ]]; then exit 9; fi
if [[ -f $HOME/interrupted ]]; then kill -INT "$$"; fi
mapfile -t request < request
if [[ ${request[3]} == one ]]; then
    touch "$HOME/first-ready"
    read -r gate < "$HOME/first-gate"
    [[ $gate == go ]]
fi
mkdir downloads
touch downloads/tool
if [[ ! -f $HOME/bad-manifest ]]; then touch deps.tar; fi
SH
cat > bin/whichpartition <<'SH'
#!/bin/bash
echo 'kshctest 2.17 2.28,2.31,2.33'
SH
cat > bin/mock-sbatch <<'SH'
#!/bin/bash
set -eu
[[ -z ${GSM_LOGIN_PROXY:-}${https_proxy:-}${GIT_SSH:-}${http_proxy:-} ]]
[[ $* == *'--exclusive'* && $* == *'glibcVersion:2.33'* && $* == *'hpc/offline.sh'* ]]
if [[ $* == *'--hold'* ]]; then
    [[ -f agent.tar && -f panel.tar && ! -e deps.tar && ! -e inputs.sha256 && ! -e approved.sha256 ]]
    sha256sum --status -c source.sha256
    for arg; do if [[ $arg == --wrap=* ]]; then printf '%s\n' "${arg#*=}" > mock.wrap; fi; done
    if /bin/sh mock.wrap >/dev/null 2>&1; then exit 8; fi
    mapfile -t request < request
    cluster=
    case ${request[3]} in one) id=201; cluster=';fixture';; two) id=202;; *) id=123;; esac
    printf 'hold:%s\n' "$id" >> "$HOME/calls"
    if [[ -f $HOME/ambiguous ]]; then echo 'unknown'; else echo "$id$cluster"; fi
    if [[ -f $HOME/lost-status ]]; then exit 9; fi
else
    sha256sum --status -c inputs.sha256
    echo submit >> "$HOME/calls"
    echo '124;fixture'
fi
SH
cat > bin/mock-scontrol <<'SH'
#!/bin/bash
set -eu
[[ $1 == release && $# == 2 && $(<slurm.receipt) == "$2" ]]
[[ $(/bin/sh mock.wrap) == *approved-build ]]
for file in agent.tar deps.tar; do
    printf 'modified\n' >> "$file"
    if /bin/sh mock.wrap >/dev/null 2>&1; then exit 8; fi
    truncate -s -9 "$file"
done
printf 'release:%s\n' "$2" >> "$HOME/calls"
[[ ! -f $HOME/bad-release ]]
SH
cat > bin/mock-scancel <<'SH'
#!/bin/bash
set -eu
cluster=
if [[ $1 == -M ]]; then cluster=";$2"; shift 2; fi
[[ $# == 1 && $(<slurm.receipt) == "$1$cluster" && ! -e approved.sha256 ]]
printf 'cancel:%s\n' "$1" >> "$HOME/calls"
[[ ! -f $HOME/bad-cancel ]]
SH
chmod 700 bin/*
entry=project/hpc/submit.sh
"$entry" full --dry-run
if "$entry" --output ../escape --dry-run; then exit 1; fi
if "$entry" plugins example --platform windows --prepare-only; then exit 1; fi
[[ $(<calls) == fetch ]]
: > calls
"$entry" full --prepare-only
[[ $(<calls) == $'fetch\nprepare' ]]
invoke() { "$entry" full <<< yes; }
: > calls; touch bad-fetch
if invoke; then exit 1; fi
[[ $(<calls) == fetch ]]
rm -- bad-fetch
: > calls; touch missing
if invoke; then exit 1; fi
[[ $(<calls) == $'fetch\nhold:123\nprepare\ncancel:123' ]]
: > calls; mv missing ambiguous
if invoke; then exit 1; fi
[[ $(<calls) == $'fetch\nhold:123' ]]
: > calls; mv ambiguous lost-status
if invoke; then exit 1; fi
[[ $(<calls) == $'fetch\nhold:123\ncancel:123' ]]
: > calls; mv lost-status bad-manifest
if invoke; then exit 1; fi
[[ $(<calls) == $'fetch\nhold:123\nprepare\ncancel:123' ]]
: > calls; mv bad-manifest interrupted
if invoke; then exit 1; else [[ $? == 130 ]]; fi
[[ $(<calls) == $'fetch\nhold:123\nprepare\ncancel:123' ]]
: > calls; mv interrupted bad-cancel
if "$entry" full </dev/null > result 2>&1; then exit 1; fi
[[ $(<calls) == $'fetch\nhold:123\nprepare\ncancel:123' && $(<result) == *'未确认保留作业已取消'* ]]
: > calls; mv bad-cancel bad-release
if invoke > result 2>&1; then exit 1; fi
[[ $(<calls) == $'fetch\nhold:123\nprepare\nrelease:123' && $(<result) == *'解除保留的结果未确认'* ]]
: > calls; rm -- bad-release
invoke
[[ $(<calls) == $'fetch\nhold:123\nprepare\nrelease:123' ]]
: > calls
"$entry" agent <<< yes
[[ $(<calls) == $'fetch\nprepare\nsubmit' ]]

# Interleave two held jobs, releasing the second while the first is still preparing.
: > calls
mkfifo first-gate
"$entry" full --output one <<< no > one.log 2>&1 &
first=$!
for i in {1..100}; do [[ ! -f first-ready ]] || break; sleep .05; done
if [[ -f first-ready ]]; then "$entry" full --output two <<< yes || :; fi
timeout 3s bash -c 'echo go > first-gate'
wait "$first"
[[ $(<calls) == $'fetch\nhold:201\nprepare\nfetch\nhold:202\nprepare\nrelease:202\ncancel:201' ]]
printf 'Login CLI fixture passed.\n'

# Exercise the real 4.2-compatible wait/notification block with two fake workers.
perl -ne 'if (/^    mkfifo done\.pipe/) { $on=1 } print if $on; exit if /^    exec 7>&-/' "$here/offline.sh" > wait.sh
[[ -s wait.sh ]]
for bad in 0 1; do
    mkdir "$t/parallel-$bad"
    if timeout 8s bash -euc '
        cd "$1/parallel-$2"
        children=()
        bad=$2
        mkfifo both
        build_host() { read -r value < both; [[ $value == ready ]]; }
        build_win() { echo ready > both; if ((bad)); then exit 9; fi; }
        . "$1/wait.sh"
    ' fixture "$t" "$bad"; then rc=0; else rc=$?; fi
    [[ $rc == $((9*bad)) ]]
done
printf 'Parallel branch checks passed.\n'
