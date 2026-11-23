#!/usr/bin/env bash
# Synthetic WSL2/Linux experiment. All mounts live in a private namespace.
set -euo pipefail
export LC_ALL=C
umask 022

branch() {
    local name=$1 lower=$2
    mkdir -p "$name"/{upper,work,root/work}
    chown 65534:65534 "$name/upper"
    cp -a runtime/. "$name/root/"
    mount -t overlay overlay -o "lowerdir=$PWD/$lower,upperdir=$PWD/$name/upper,workdir=$PWD/$name/work" "$name/root/work"
}

run_job() {
    local name=$1 job=$2
    env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin unshare --net --pid --fork --kill-child \
        setpriv --no-new-privs chroot --userspec=65534:65534 --groups=65534 "$name/root" \
        /bin/sh -ec "cd /work; $job"
}

probe() {
    set -euo pipefail
    cd "$1"
    mkdir -p runtime/bin base ledger
    cp -L /bin/dash runtime/bin/sh
    # Copy only the loader and libraries required by the synthetic shell.
    while read -r lib; do
        mkdir -p "runtime$(dirname "$lib")"
        cp -L "$lib" "runtime$lib"
    done < <(ldd /bin/dash | awk '{for(i=1;i<=NF;i++) if($i ~ /^\//) print $i}')
    printf 'base\n' > base/note
    printf 'keep\n' > base/old
    dd if=/dev/urandom of=base/asset bs=1M count=16 status=none
    chown -R 65534:65534 base
    local start fork_ms checkpoint_ms a_kib b_kib before after
    start=$(date +%s%N)
    branch A base
    branch B base
    fork_ms=$(( ($(date +%s%N) - start) / 1000000 ))
    run_job A 'echo A > note; echo private > only_A; test ! -e /ledger; test ! -e /mnt/c; test ! -e /proc/1; test ! -w /bin/sh'
    run_job B 'read value < note; test "$value" = base; test ! -e only_A; echo B > note'
    # Represent a completed broker-side effect with an out-of-view synthetic receipt.
    printf 'delivered\n' >> ledger/effects
    # The host performs a deletion in the same view, exercising overlay whiteouts.
    rm -- A/root/work/old
    test -f B/root/work/old
    start=$(date +%s%N)
    cp -a --reflink=never A/root/work checkpoint_A
    checkpoint_ms=$(( ($(date +%s%N) - start) / 1000000 ))
    branch C checkpoint_A
    run_job C 'read value < note; test "$value" = A; test ! -e old; echo C > note'
    # New timeline at the original point, preserving the existing A and B heads.
    branch D base
    run_job D 'read value < note; test "$value" = base; test -f old; test ! -e only_A'
    test "$(cat A/root/work/note)" = A
    test "$(cat B/root/work/note)" = B
    test "$(cat C/root/work/note)" = C
    test "$(cat checkpoint_A/note)" = A
    test "$(cat ledger/effects)" = delivered
    a_kib=$(du -sk A/upper | cut -f1)
    b_kib=$(du -sk B/upper | cut -f1)
    before=$(sha256sum base/asset | cut -d' ' -f1)
    run_job B 'printf x >> asset'
    after=$(sha256sum B/root/work/asset | cut -d' ' -f1)
    test "$before" != "$after"
    test "$(sha256sum D/root/work/asset | cut -d' ' -f1)" = "$before"
    printf 'PASS base -> A,B,D; A checkpoint -> C; deletion, private views and external receipt verified\n'
    printf 'fork_pair_ms=%s checkpoint_ms=%s upper_A_KiB=%s upper_B_KiB=%s B_after_append_KiB=%s checkpoint_KiB=%s\n' \
        "$fork_ms" "$checkpoint_ms" "$a_kib" "$b_kib" "$(du -sk B/upper | cut -f1)" "$(du -sk checkpoint_A | cut -f1)"
}

if [[ $(id -u) != 0 ]]; then
    echo 'This probe needs a Linux mount-capable supervisor (root inside a dedicated WSL2 distribution).' >&2
    exit 1
fi
scratch=$(mktemp -d /tmp/furaph-env.XXXXXXXX)
trap 'rm -rf --one-file-system -- "$scratch"' EXIT
export -f branch run_job probe
unshare --mount --propagation private -- bash -euc 'probe "$1"' probe "$scratch"
