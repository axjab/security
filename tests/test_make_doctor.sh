#!/bin/sh
# Offline tests for `make doctor` running doctor through sudo. SUDO is
# replaced by stand-ins; nothing runs as root.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; printf '%s\n' "$out" | sed 's/^/    /'; status=1; }
has() { printf '%s\n' "$out" | grep -qF -- "$1"; }

# An empty fake root keeps doctor's own output small and machine-independent.
mkdir "$tmp/root"
doctor() { out=$(DOCTOR_ROOT=$tmp/root make -s -C "$REPO" doctor "$@" 2>&1); }

if [ "$(id -u)" -eq 0 ]; then
    echo 'SKIP make doctor sudo tests (running as root: no sudo is used)'
    exit 0
fi

# Normal case: authenticate once (sudo -v), then run doctor through sudo,
# with the build folder as an argument (sudo drops BUILD_DIR).
doctor SUDO='echo WOULD-RUN' BUILD_DIR="$tmp/b"
if has 'WOULD-RUN -v' && has "WOULD-RUN sh tools/doctor --build-dir $tmp/b"; then
    pass 'doctor runs through sudo, build folder passed along'
else
    fail 'doctor runs through sudo, build folder passed along'
fi
doctor SUDO='echo WOULD-RUN' V=1
if has 'WOULD-RUN sh tools/doctor -v --build-dir'; then
    pass 'V=1 reaches doctor through sudo'
else
    fail 'V=1 reaches doctor through sudo'
fi

# sudo unavailable or declined: doctor still runs, without it, and says so.
doctor SUDO=false
if has 'sudo is not available: checking without it' && has 'Details: make doctor V=1'; then
    pass 'without working sudo, doctor runs anyway and says so'
else
    fail 'without working sudo, doctor runs anyway and says so'
fi

# A locked-out sudo is not even tried: doctor reports it instead.
mkdir -p "$tmp/root/etc/pam.d"
printf '%s\n' '@include fido' '@include common-auth' > "$tmp/root/etc/pam.d/sudo"
doctor SUDO='echo WOULD-RUN'
if ! has 'WOULD-RUN' && has 'sudo is BROKEN'; then
    pass 'locked-out sudo is not tried; doctor reports it'
else
    fail 'locked-out sudo is not tried; doctor reports it'
fi
rm -r "$tmp/root/etc"

# SUDO= means no sudo at all (agents use this).
doctor SUDO=
if ! has 'WOULD-RUN' && ! has 'not available' && has 'Details: make doctor V=1'; then
    pass 'SUDO= runs doctor directly'
else
    fail 'SUDO= runs doctor directly'
fi

# make doctor itself never fails: problems are in its output.
DOCTOR_ROOT=$tmp/root make -s -C "$REPO" doctor SUDO= >/dev/null 2>&1
if [ $? -eq 0 ]; then pass 'make doctor exits 0'; else out=; fail 'make doctor exits 0'; fi

# --build-dir is how doctor learns where fido-auth was built.
mkdir -p "$tmp/root/usr/local/libexec" "$tmp/b2"
printf '\177ELF stand-in\n' > "$tmp/b2/fido-auth"
cp "$tmp/b2/fido-auth" "$tmp/root/usr/local/libexec/fido-auth"
chmod 0755 "$tmp/root/usr/local/libexec/fido-auth"
out=$(DOCTOR_ROOT=$tmp/root DOCTOR_OWNER_UID=$(id -u) sh "$REPO/tools/doctor" -v --build-dir "$tmp/b2" 2>&1)
if has '✓ The auth helper matches the built fido-auth'; then
    pass 'doctor --build-dir finds the build'
else
    fail 'doctor --build-dir finds the build'
fi

exit $status
