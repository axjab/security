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
mkdir -p "$full/etc/pam.d"
pam() {  # pam NAME LINE...: write a PAM service file into the full fake root
    name=$1; shift
    printf '%s\n' '#%PAM-1.0' "$@" > "$full/etc/pam.d/$name"
}
pam sudo '@include fido' '@include common-auth' '@include common-account'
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
chmod +x "$full/usr/bin/pamtester"

# Step 2: /etc/pam.d/sudo must include fido before common-auth.
check 'sudo with fido first is OK' 0 'OK    sudo           fido before common-auth' "$full"
pam sudo '# @include fido' '@include common-auth'
check 'sudo without fido fails' 1 'FAIL  sudo           fido not included' "$full"
pam sudo '@include common-auth' '@include fido'
check 'fido after common-auth fails' 1 'FAIL  sudo           fido after common-auth' "$full"
pam sudo '@include fido'
check 'no password fallback fails' 1 'FAIL  sudo           common-auth not included' "$full"
pam sudo 'auth   include   fido' 'auth substack common-auth'
check 'include and substack syntax understood' 0 'OK    sudo           fido before common-auth' "$full"
rm "$full/etc/pam.d/sudo"
check 'missing sudo service fails' 1 'FAIL  sudo           /etc/pam.d/sudo not found' "$full"
pam sudo '@include fido' '@include common-auth'

# sudo-i (used by sudo -i) only warns: without fido it still asks a password.
pam sudo-i '@include common-auth'
check 'sudo-i without fido warns, still passes' 0 'WARN  sudo-i         fido not included' "$full"
pam sudo-i '@include sudo'
check 'sudo-i delegating to sudo is OK' 0 'OK    sudo-i         fido before common-auth (via sudo)' "$full"
pam sudo-i '@include fido' '@include common-auth'
check 'sudo-i with fido first is OK' 0 'OK    sudo-i         fido before common-auth' "$full"
rm "$full/etc/pam.d/sudo-i"
check 'absent sudo-i is fine' 0 'OK    sudo-i         not present' "$full"

exit $status
