#!/bin/bash
set -eu
umask 077
[[ ${SLURM_JOB_ID:-} =~ ^[0-9]+$ ]] || exit 2
for candidate in "${SLURM_TMPDIR:-}" "${TMPDIR:-}" /tmp /var/tmp; do
    [[ -n $candidate && -d $candidate && -w $candidate ]] || continue
    base=$(realpath "$candidate") || continue
    case "$(stat -f -c %T "$base")" in xfs|ext2/ext3|ext4|btrfs|overlayfs) ;; *) continue;; esac
    free=$(df -Pk "$base" | awk 'NR==2{print $4}')
    [[ $free =~ ^[0-9]+$ && $free -ge 16777216 ]] || continue
    d=$(mktemp -d "$base/gsm-$SLURM_JOB_ID.XXXXXXXXXX") || continue
    [[ $(realpath "$d") == "$d" && -O $d && ! -L $d ]] || exit 3
    if cp /bin/true "$d/probe" && "$d/probe"; then printf '%s\n' "$d"; exit 0; fi
    rm -f -- "$d/probe"; rmdir -- "$d"
done
echo 'No executable local scratch filesystem with 16 GiB free.' >&2
exit 4
