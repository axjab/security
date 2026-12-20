#!/bin/sh
# Offline tests for make keys / make hosts (tools/hosts). A fake fido2-token
# stands in for the key. Read-only; no sudo, no key.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; printf '%s\n' "$out" | sed 's/^/    /'; status=1; }
expect() { name=$1; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }
has() { printf '%s\n' "$out" | grep -qF -- "$1"; }

# Fake fido2-token. FAKE_DEVS: devices for -L (space separated).
# FAKE_RPS: lines for -L -r. FAKE_FAIL=1: -L -r fails (e.g. wrong PIN).
# Every call is logged, to check that nothing but -L is used.
fake=$tmp/fido2-token
cat > "$fake" <<'EOF2'
#!/bin/sh
echo "$*" >> "$FAKE_LOG"
case "$*" in
    -L) for d in ${FAKE_DEVS:-}; do echo "$d: vendor=0x1050, product=0x0407 (Yubico YubiKey OTP+FIDO+CCID)"; done ;;
    "-L -r "*) [ "${FAKE_FAIL:-0}" != required ] || { echo 'fido2-token: fido_credman_get_dev_rp: FIDO_ERR_PIN_REQUIRED' >&2; exit 1; }
               [ "${FAKE_FAIL:-0}" = 0 ] || { echo 'fido2-token: fido_credman_get_dev_rp: FIDO_ERR_PIN_INVALID' >&2; exit 1; }
               [ -z "${FAKE_RPS:-}" ] || printf '%s\n' "$FAKE_RPS" ;;
    *) exit 2 ;;
esac
EOF2
chmod +x "$fake"
export FAKE_LOG=$tmp/log
run() { : > "$FAKE_LOG"; out=$(env "$@" make -s -C "$REPO" "$target" FIDO2_TOKEN="$fake" $mkargs 2>&1); code=$?; }

target=keys mkargs=
run FAKE_DEVS=/dev/hidraw3
expect 'keys lists the detected key' has '/dev/hidraw3: vendor=0x1050'
run FAKE_DEVS=
expect 'keys: no key is an error' [ "$code" -ne 0 ]
expect 'keys: no key is explained' has 'No FIDO key found'

target=hosts
run FAKE_DEVS=/dev/hidraw3 FAKE_RPS='00: aGFzaA== github.com
01: aGFzaDI= webauthn.io'
expect 'hosts exits 0' [ "$code" -eq 0 ]
expect 'hosts lists each host' sh -c 'printf "%s\n" "$1" | grep -qx "  github.com" && printf "%s\n" "$1" | grep -qx "  webauthn.io"' _ "$out"
expect 'hosts names the key' has '/dev/hidraw3'
expect 'hosts only reads (-L)' sh -c '! grep -qv "^-L" "$1"' _ "$FAKE_LOG"

run FAKE_DEVS=/dev/hidraw3 FAKE_RPS=
expect 'hosts: empty key exits 0' [ "$code" -eq 0 ]
expect 'hosts: empty key is explained' has 'No passkeys stored'
expect 'hosts: says sudo keys are not stored on the key' has 'u2f_mappings'

run FAKE_DEVS=/dev/hidraw3 FAKE_FAIL=1
expect 'hosts: fido2-token failure exits non-zero' [ "$code" -ne 0 ]
expect 'hosts: fido2-token error is shown' has 'FIDO_ERR_PIN_INVALID'

# A key without a PIN can't list its passkeys: that is a fact about the
# key, not an error.
run FAKE_DEVS=/dev/hidraw3 FAKE_FAIL=required
expect 'hosts: key without a PIN exits 0' [ "$code" -eq 0 ]
expect 'hosts: key without a PIN is explained' has 'This key has no PIN'
expect 'hosts: says how to set one' has 'fido2-token -S /dev/hidraw3'
expect 'hosts: says sudo needs no PIN' has 'sudo (pam_u2f) does not need a PIN'
expect 'hosts: no raw fido2-token error for a missing PIN' sh -c '! printf "%s\n" "$1" | grep -q FIDO_ERR' _ "$out"

run FAKE_DEVS='/dev/hidraw3 /dev/hidraw5'
expect 'hosts: two keys without DEV is an error' [ "$code" -ne 0 ]
expect 'hosts: two keys asks for DEV=' has 'DEV='
expect 'hosts: two keys does not touch a key' sh -c '! grep -q -- "-r" "$1"' _ "$FAKE_LOG"

mkargs=DEV=/dev/hidraw5
run FAKE_DEVS='/dev/hidraw3 /dev/hidraw5' FAKE_RPS='00: x example.org'
expect 'hosts DEV= picks that key' sh -c 'grep -qx -- "-L -r /dev/hidraw5" "$1"' _ "$FAKE_LOG"
mkargs=DEV=/dev/hidraw9
run FAKE_DEVS='/dev/hidraw3'
expect 'hosts: unknown DEV is refused' [ "$code" -ne 0 ]

mkargs=
run FAKE_DEVS=
expect 'hosts: no key is an error' [ "$code" -ne 0 ]

exit $status
