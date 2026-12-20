#!/bin/sh
# Every user-facing output ends with an empty line, so the next shell
# prompt stands apart; also on failures and refusals. Machine-read modes
# (doctor --missing-packages, --check-lockout) are left as they are.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0
umask 022

# ends_blank NAME CMD...: the output of CMD ends with "\n\n".
ends_blank() {
    name=$1; shift
    "$@" > "$tmp/out" 2>&1
    if [ "$(tail -c 2 "$tmp/out" | od -An -c | tr -d ' ')" = '\n\n' ]; then
        echo "PASS $name"
    else
        echo "FAIL $name"
        sed 's/^/    /' "$tmp/out" | tail -5
        status=1
    fi
}
# blank_before_make_error NAME CMD...: when a make target fails, make itself
# prints a last "make: *** ... Error N" line that no recipe can follow; our
# own output must still end with an empty line right before it.
blank_before_make_error() {
    name=$1; shift
    "$@" > "$tmp/out" 2>&1
    if tail -n 1 "$tmp/out" | grep -Eq '^make(\[[0-9]+\])?: \*\*\*' &&
       [ -z "$(tail -n 2 "$tmp/out" | head -n 1)" ]; then
        echo "PASS $name"
    else
        echo "FAIL $name"
        sed 's/^/    /' "$tmp/out" | tail -5
        status=1
    fi
}
# no_blank NAME CMD...: machine-read output must not grow an empty line.
no_blank() {
    name=$1; shift
    "$@" > "$tmp/out" 2>/dev/null
    if [ "$(tail -c 2 "$tmp/out" | od -An -c | tr -d ' ')" != '\n\n' ]; then
        echo "PASS $name"
    else
        echo "FAIL $name"; status=1
    fi
}

mkdir "$tmp/root"
export DOCTOR_ROOT="$tmp/root" DOCTOR_FIDO2_TOKEN=/nonexistent
ends_blank 'make doctor' make -s -C "$REPO" doctor SUDO=
ends_blank 'doctor' sh "$REPO/tools/doctor"
ends_blank 'doctor -v' sh "$REPO/tools/doctor" -v
no_blank 'doctor --missing-packages stays one line' sh "$REPO/tools/doctor" --missing-packages
unset DOCTOR_ROOT DOCTOR_FIDO2_TOKEN

ends_blank 'make help' make -s -C "$REPO" help

printf '\177ELF stand-in\n' > "$tmp/auth"
ends_blank 'install' sh "$REPO/tools/install" --auth "$tmp/auth" --root "$tmp/root"
ends_blank 'install refusal' sh "$REPO/tools/install" --root "$tmp/root"
ends_blank 'uninstall' sh "$REPO/tools/uninstall" --root "$tmp/root"

mkdir -p "$tmp/root/etc"
ends_blank 'enroll' sh -c 'printf "alice:KH1,PUBKEY,es256,+presence\n" | sh "$1" --root "$2" alice' _ "$REPO/tools/enroll" "$tmp/root"
ends_blank 'enroll refusal' sh -c 'printf "bob:KH9,PUBKEY,es256,+presence\n" | sh "$1" --root "$2" alice' _ "$REPO/tools/enroll" "$tmp/root"
fake=$tmp/pamu2fcfg
printf '#!/bin/sh\nexit 1\n' > "$fake"; chmod +x "$fake"
blank_before_make_error 'make enroll when pamu2fcfg fails' make -s -C "$REPO" enroll SUDO= ROOT="$tmp/root" PAMU2FCFG="$fake" ENROLL_USER=alice

keys=$tmp/fido2-token
printf '#!/bin/sh\n[ "$1" = -L ] && echo "/dev/hidraw3: vendor=0x1050, product=0x0407 (YubiKey)"\n' > "$keys"
chmod +x "$keys"
ends_blank 'make keys' make -s -C "$REPO" keys FIDO2_TOKEN="$keys"
blank_before_make_error 'make keys without a key' make -s -C "$REPO" keys FIDO2_TOKEN=/bin/true

exit $status
