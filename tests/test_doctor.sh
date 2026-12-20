#!/bin/sh
# Offline tests for tools/doctor, using a fake filesystem via DOCTOR_ROOT.
set -u

DOCTOR=$(cd -- "$(dirname -- "$0")/.." && pwd)/tools/doctor
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0

check() {  # check NAME EXPECTED_EXIT EXPECTED_TEXT ROOT
    out=$(DOCTOR_ROOT=$4 sh "$DOCTOR" 2>&1)
    code=$?
    if [ "$code" -eq "$2" ] && printf '%s\n' "$out" | grep -qF -- "$3"; then
        echo "PASS $1"
    else
        echo "FAIL $1 (exit $code, wanted $2 and '$3')"
        printf '%s\n' "$out" | sed 's/^/    /'
        status=1
    fi
}

# Empty system: everything missing, with an install hint.
mkdir "$tmp/empty"
check 'empty system fails' 1 'FAIL  pamtester' "$tmp/empty"
check 'install hint lists packages once' 1 \
    'sudo apt-get install libpam-u2f libpam-modules pamtester fido2-tools usbutils python3 coreutils grep' \
    "$tmp/empty"

# Complete system: every dependency present.
full=$tmp/full
mkdir -p "$full/usr/bin" "$full/usr/lib/x86_64-linux-gnu/security"
for f in pamtester fido2-token lsusb python3 stty dd timeout sleep grep; do
    printf '#!/bin/sh\n' > "$full/usr/bin/$f"
    chmod +x "$full/usr/bin/$f"
done
touch "$full/usr/lib/x86_64-linux-gnu/security/pam_u2f.so" \
      "$full/usr/lib/x86_64-linux-gnu/security/pam_exec.so"
check 'complete system passes' 0 'All checks passed.' "$full"
check 'module path shown without fake root' 0 \
    '/usr/lib/x86_64-linux-gnu/security/pam_u2f.so' "$full"

# One missing program is reported by name and package.
rm "$full/usr/bin/pamtester"
check 'missing pamtester fails' 1 'FAIL  pamtester' "$full"
check 'only its package is suggested' 1 'sudo apt-get install pamtester)' "$full"

# A non-executable file does not count as installed.
printf '#!/bin/sh\n' > "$full/usr/bin/pamtester"
check 'non-executable program fails' 1 'FAIL  pamtester' "$full"

exit $status
