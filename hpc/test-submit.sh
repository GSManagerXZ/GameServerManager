#!/bin/bash
# Run a disposable copy with a fake Git source and no scheduler command.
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
perl -pe 's/\bsbatch\b/mock-submit/g; s/-t 0/-n fixture/g' "$here/submit.sh" > project/hpc/submit.sh
if perl -ne 'exit 1 if /\bsbatch\b/' project/hpc/submit.sh; then :; else exit 1; fi
chmod 700 project/hpc/submit.sh
printf '%064d\n' 1 > project/build.inputs
touch project/hpc/{offline.sh,scratch.sh,toolchain.sh,release.cjs,publish-latest.sh,tools.lock,node,exec-path.cjs,selection.rs}
cat > project/hpc/build.sh <<'SH'
set -eu
[[ $1 == --check-inputs && $https_proxy == http://fixture.invalid:1234 && $GIT_SSH == */login-ssh ]]
echo fetch >> "$HOME/calls"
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
mkdir downloads
touch deps.tar downloads/tool
SH
cat > bin/whichpartition <<'SH'
#!/bin/bash
echo 'kshctest 2.17 2.28,2.31,2.33'
SH
cat > bin/mock-submit <<'SH'
#!/bin/bash
set -eu
[[ -z ${GSM_LOGIN_PROXY:-}${https_proxy:-}${GIT_SSH:-}${http_proxy:-} ]]
[[ $* == *'--exclusive'* && $* == *'glibcVersion:2.33'* && $* == *'hpc/offline.sh'* ]]
sha256sum --status -c inputs.sha256
echo submit >> "$HOME/calls"
if [[ -e $HOME/ambiguous ]]; then echo 'unknown'; else echo '123;fixture'; fi
SH
chmod 700 bin/*
entry=project/hpc/submit.sh
"$entry" full --dry-run
if "$entry" --output ../escape --dry-run; then exit 1; fi
if "$entry" plugins example --platform windows --prepare-only; then exit 1; fi
[[ $(<calls) == fetch ]]
: > calls
"$entry" plugins example --prepare-only
[[ $(<calls) == $'fetch\nprepare' ]]
invoke() { "$entry" full <<< yes; }
: > calls; touch missing
if invoke; then exit 1; fi
[[ $(<calls) == $'fetch\nprepare' ]]
: > calls; mv missing ambiguous
if invoke; then exit 1; fi
[[ $(<calls) == $'fetch\nprepare\nsubmit' ]]
: > calls; mv ambiguous done
invoke
[[ $(<calls) == $'fetch\nprepare\nsubmit' ]]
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
