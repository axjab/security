#!/bin/sh
# Offline tests for the package step of `make install`. SUDO='echo ...' shows
# every sudo command (apt-get and tools/install) instead of running it, and
# DOCTOR_ROOT points doctor at a fake filesystem.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0

check() {  # check NAME EXPECTED_TEXT ROOT [UNEXPECTED_TEXT] [MAKE_ARG]
    out=$(DOCTOR_ROOT=$3 make -s -C "$REPO" install SUDO='echo WOULD-RUN' \
          BUILD_DIR="$tmp/build" ${5:+"$5"} 2>&1)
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
for f in pamtester fido2-token pamu2fcfg stty dd timeout sleep grep; do
    printf '#!/bin/sh\n' > "$full/usr/bin/$f"
    chmod +x "$full/usr/bin/$f"
done
touch "$full/usr/lib/x86_64-linux-gnu/security/pam_u2f.so" \
      "$full/usr/lib/x86_64-linux-gnu/security/pam_exec.so"

check 'nothing missing: no apt-get' 'Dependencies: all installed' "$full" \
    'apt-get'
check 'nothing missing: files still installed' \
    'WOULD-RUN sh tools/install' "$full"

rm "$full/usr/bin/pamu2fcfg"
check 'pamu2fcfg (for make enroll) is installed too' \
    'WOULD-RUN apt-get install pamu2fcfg' "$full"
printf '#!/bin/sh\n' > "$full/usr/bin/pamu2fcfg"; chmod +x "$full/usr/bin/pamu2fcfg"

rm "$full/usr/bin/pamtester" "$full/usr/bin/fido2-token"
check 'installs only missing packages' \
    'WOULD-RUN apt-get install pamtester fido2-tools' "$full"
check 'missing packages: files installed after' \
    'WOULD-RUN sh tools/install' "$full"
check 'fake root: no apt-get' 'Dependencies: skipped' "$full" 'apt-get' \
    "ROOT=$tmp/fake"

# Building fido-auth needs Go: if it is missing, golang-go joins the packages.
# The build then fails (the echo-sudo installed nothing), and the files must
# not be installed. GO names the go command; here one that doesn't exist.
out=$(DOCTOR_ROOT=$full make -s -C "$REPO" install SUDO='echo WOULD-RUN' \
      BUILD_DIR="$tmp/build" GO=/nonexistent/go 2>&1); code=$?
if printf '%s\n' "$out" | grep -qF 'WOULD-RUN apt-get install pamtester fido2-tools golang-go' &&
   [ "$code" -ne 0 ] && ! printf '%s\n' "$out" | grep -qF 'tools/install'; then
    echo 'PASS missing go: golang-go installed too; no files if the build fails'
else
    echo "FAIL missing go (exit $code)"
    printf '%s\n' "$out" | sed 's/^/    /'
    status=1
fi

# Lock-out guard: sudo includes fido but /etc/pam.d/fido is missing, so
# sudo itself is broken (PAM "Critical error"). make install needs sudo and
# can't repair that: it must stop before any sudo command and explain.
mkdir -p "$full/etc/pam.d"
printf '%s\n' '@include fido' '@include common-auth' > "$full/etc/pam.d/sudo"
out=$(DOCTOR_ROOT=$full make -s -C "$REPO" install SUDO='echo WOULD-RUN' \
      BUILD_DIR="$tmp/build" 2>&1); code=$?
if [ "$code" -ne 0 ] && ! printf '%s\n' "$out" | grep -qF 'WOULD-RUN' &&
   printf '%s\n' "$out" | grep -qF 'sudo is broken: /etc/pam.d/sudo includes fido, but /etc/pam.d/fido is missing' &&
   printf '%s\n' "$out" | grep -qF 'make install SUDO='; then
    echo 'PASS broken sudo: make install stops before sudo and explains'
else
    echo "FAIL broken sudo guard (exit $code)"
    printf '%s\n' "$out" | sed 's/^/    /'
    status=1
fi
# With /etc/pam.d/fido in place (a reinstall), the guard lets it through.
: > "$full/etc/pam.d/fido"
out=$(DOCTOR_ROOT=$full make -s -C "$REPO" install SUDO='echo WOULD-RUN' \
      BUILD_DIR="$tmp/build" 2>&1); code=$?
if [ "$code" -eq 0 ] && printf '%s\n' "$out" | grep -qF 'WOULD-RUN sh tools/install'; then
    echo 'PASS fido present and included: make install proceeds'
else
    echo "FAIL reinstall blocked by the guard (exit $code)"
    printf '%s\n' "$out" | sed 's/^/    /'
    status=1
fi
rm -r "$full/etc"

out=$(DOCTOR_ROOT=$full sh "$REPO/tools/doctor" --missing-packages)
if [ "$out" = 'pamtester fido2-tools' ]; then
    echo 'PASS --missing-packages prints one plain line'
else
    echo "FAIL --missing-packages printed: '$out'"
    status=1
fi

exit $status
