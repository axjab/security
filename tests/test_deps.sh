#!/bin/sh
# Offline tests for `make deps`. SUDO=echo shows the command instead of
# running it, and DOCTOR_ROOT points doctor at a fake filesystem.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0

check() {  # check NAME EXPECTED_TEXT ROOT [UNEXPECTED_TEXT]
    out=$(DOCTOR_ROOT=$3 make -s -C "$REPO" deps SUDO='echo WOULD-RUN' 2>&1)
    code=$?
    if [ "$code" -eq 0 ] && printf '%s\n' "$out" | grep -qF -- "$2" &&
       { [ -z "${4:-}" ] || ! printf '%s\n' "$out" | grep -qF -- "$4"; }; then
        echo "PASS $1"
    else
        echo "FAIL $1 (exit $code)"
        printf '%s\n' "$out" | sed 's/^/    /'
        status=1
    fi
}

full=$tmp/full
mkdir -p "$full/usr/bin" "$full/usr/lib/x86_64-linux-gnu/security"
for f in pamtester fido2-token lsusb python3 stty dd timeout sleep grep; do
    printf '#!/bin/sh\n' > "$full/usr/bin/$f"
    chmod +x "$full/usr/bin/$f"
done
touch "$full/usr/lib/x86_64-linux-gnu/security/pam_u2f.so" \
      "$full/usr/lib/x86_64-linux-gnu/security/pam_exec.so"

check 'nothing missing: no install, no sudo' 'nothing to do' "$full" 'WOULD-RUN'

rm "$full/usr/bin/pamtester" "$full/usr/bin/fido2-token"
check 'installs only missing packages' \
    'WOULD-RUN apt-get install pamtester fido2-tools' "$full"

out=$(DOCTOR_ROOT=$full sh "$REPO/tools/doctor" --missing-packages)
if [ "$out" = 'pamtester fido2-tools' ]; then
    echo 'PASS --missing-packages prints one plain line'
else
    echo "FAIL --missing-packages printed: '$out'"
    status=1
fi

exit $status
