#!/bin/sh
# Offline tests for tools/doctor, using a fake filesystem via DOCTOR_ROOT.
set -u

DOCTOR=$(cd -- "$(dirname -- "$0")/.." && pwd)/tools/doctor
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0
umask 022
# Fake-root files belong to us, not root: tell doctor which owner to expect.
DOCTOR_OWNER_UID=$(id -u)
export DOCTOR_OWNER_UID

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
REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
cp "$REPO/fido" "$full/etc/pam.d/fido"
mkdir -p "$full/usr/local/libexec"
cp "$REPO/fido-prompt" "$full/usr/local/libexec/fido-prompt"
chmod 0755 "$full/usr/local/libexec/fido-prompt"
check 'complete system passes' 0 'All checks passed.' "$full"
check 'repo fido file passes the rule checks' 0 'OK    fido rules     2 auth rules, jumps stay inside the file' "$full"
check 'installed fido matches repo' 0 'OK    fido copy      matches the repo' "$full"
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

# Step 3: /etc/pam.d/fido. Verified against real libpam (2026-12-20): a
# missing fido breaks sudo even with the right password; a jump past its
# last rule continues into common-auth (lock-out or no password at all).
# A fido with no rules is skipped: password still works.
fido=$full/etc/pam.d/fido
rm "$fido"
check 'missing fido included by sudo is flagged as broken' 1 \
    'FAIL  fido           /etc/pam.d/fido missing but included: sudo is BROKEN' "$full"
pam sudo '@include common-auth'
check 'missing fido not included: only not installed' 1 \
    'FAIL  fido           /etc/pam.d/fido not installed' "$full"
pam sudo '@include fido' '@include common-auth'

printf '# only comments\n' > "$fido"
check 'fido without auth rules fails, password still works' 1 \
    'FAIL  fido rules     no auth rules (FIDO is never asked; password still works)' "$full"

bad() {  # bad NAME TEXT LINE...: fido with these rules must fail with TEXT
    name=$1 text=$2; shift 2
    printf '%s\n' "$@" > "$fido"
    check "$name" 1 "FAIL  fido rules     $text" "$full"
}
bad 'sufficient rule fails' 'rule 2 uses sufficient' \
    'auth [success=ignore default=1] pam_exec.so /x' 'auth sufficient pam_u2f.so'
bad 'pam_permit fails' 'rule 1 uses pam_permit' 'auth required pam_permit.so'
bad 'jump past the end is flagged as dangerous' 'rule 1 jumps 2, past the last rule: DANGEROUS' \
    'auth [success=ignore default=2] pam_exec.so /x' \
    'auth [success=done default=ignore] pam_exec.so /y'
bad 'non-auth rule fails' 'rule 2 is not an auth rule' \
    'auth [success=done default=ignore] pam_exec.so /y' 'session optional pam_exec.so /z'

sed 's/default=1/default=ignore/' "$REPO/fido" > "$fido"
check 'edited fido differs from repo' 1 'FAIL  fido copy      differs from the repo' "$full"
cp "$REPO/fido" "$fido"

# Step 4: the gate, /usr/local/libexec/fido-prompt. It runs as root on
# every sudo. Verified against real libpam: a missing or non-executable
# gate is skipped, and the password still works.
gate=$full/usr/local/libexec/fido-prompt
libexec=$full/usr/local/libexec
check 'installed gate is OK' 0 'OK    gate           /usr/local/libexec/fido-prompt' "$full"
check 'gate owner and mode OK' 0 'OK    gate owner     root-owned, writable only by root' "$full"
check 'gate matches repo' 0 'OK    gate copy      matches the repo' "$full"
check 'gate timeout from fido is OK' 0 'OK    gate timeout   9 seconds' "$full"

rm "$gate"
check 'missing gate fails, password still works' 1 \
    'FAIL  gate           not installed (FIDO is skipped; password still works)' "$full"
cp "$REPO/fido-prompt" "$gate"
chmod 0644 "$gate"
check 'non-executable gate fails' 1 \
    'FAIL  gate           not installed (FIDO is skipped; password still works)' "$full"
chmod 0755 "$gate"

chmod 0775 "$gate"
check 'group-writable gate fails' 1 \
    'FAIL  gate owner     /usr/local/libexec/fido-prompt is writable by non-root' "$full"
chmod 0757 "$gate"
check 'world-writable gate fails' 1 \
    'FAIL  gate owner     /usr/local/libexec/fido-prompt is writable by non-root' "$full"
chmod 0755 "$gate"
chmod 0777 "$libexec"
check 'writable libexec directory fails' 1 \
    'FAIL  gate owner     /usr/local/libexec is writable by non-root' "$full"
chmod 0755 "$libexec"
out=$(DOCTOR_ROOT=$full DOCTOR_OWNER_UID=0 sh "$DOCTOR" 2>&1)
if [ "$(id -u)" -ne 0 ] &&
   printf '%s\n' "$out" | grep -qF 'FAIL  gate owner     /usr/local/libexec is not owned by root'; then
    echo 'PASS gate not owned by root fails'
elif [ "$(id -u)" -eq 0 ]; then
    echo 'PASS gate not owned by root fails (skipped: running as root)'
else
    echo 'FAIL gate not owned by root fails'
    printf '%s\n' "$out" | sed 's/^/    /'
    status=1
fi

printf '\n# local edit\n' >> "$gate"
check 'edited gate differs from repo' 1 'FAIL  gate copy      differs from the repo' "$full"
cp "$REPO/fido-prompt" "$gate"

sed 's|fido-prompt 9|fido-prompt 31|' "$REPO/fido" > "$fido"
check 'timeout above 30 fails' 1 \
    'FAIL  gate timeout   31 is not 1-30: the gate always skips FIDO' "$full"
sed 's|fido-prompt 9|fido-prompt|' "$REPO/fido" > "$fido"
check 'missing timeout fails' 1 \
    'FAIL  gate timeout   (none) is not 1-30: the gate always skips FIDO' "$full"
cp "$REPO/fido" "$fido"

exit $status
