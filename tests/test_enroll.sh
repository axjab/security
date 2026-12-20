#!/bin/sh
# Offline tests for make enroll / tools/enroll. A fake pamu2fcfg stands in
# for the key, and every write goes to a fake root. No sudo, no key.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
ENROLL=$REPO/tools/enroll
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0
umask 022
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1 ($2)"; printf '%s\n' "$out" | sed 's/^/    /'; status=1; }
expect() { name=$1; shift; if "$@"; then pass "$name"; else fail "$name" "$*"; fi; }
output_has() { printf '%s\n' "$out" | grep -qF -- "$1"; }

# Fake pamu2fcfg: prints what the real one prints for `-u USER`, with the
# key handle taken from FAKE_KH. FAKE_FAIL=1 makes it fail (no key).
fake=$tmp/pamu2fcfg
cat > "$fake" <<'EOF'
#!/bin/sh
[ "${FAKE_FAIL:-0}" = 0 ] || { echo 'No device found.' >&2; exit 1; }
[ "$1" = -u ] || exit 2
printf '%s:%s,PUBKEY,es256,+presence\n' "$2" "${FAKE_KH:-KHNEW}"
EOF
chmod +x "$fake"

r=$tmp/root
mkdir -p "$r/etc"
maps=$r/etc/u2f_mappings
enroll() {  # enroll USER [ENV...]: make enroll into the fake root as USER
    user=$1; shift
    out=$(env "$@" make -s -C "$REPO" enroll SUDO= ROOT="$r" PAMU2FCFG="$fake" \
          ENROLL_USER="$user" 2>&1)
}

# 1. First key, no file yet.
enroll alice FAKE_KH=KH1; code=$?
expect 'first enroll exits 0' [ "$code" -eq 0 ]
expect 'first enroll creates the file with one line' \
    [ "$(cat "$maps")" = 'alice:KH1,PUBKEY,es256,+presence' ]
expect 'new file is mode 644' [ "$(stat -c %a "$maps")" = 644 ]
expect 'says to touch the key' output_has 'Touch your key'

# 2. A second key for the same user joins the same line.
enroll alice FAKE_KH=KH2; code=$?
expect 'second key exits 0' [ "$code" -eq 0 ]
expect 'second key appended to the same line' \
    [ "$(cat "$maps")" = 'alice:KH1,PUBKEY,es256,+presence:KH2,PUBKEY,es256,+presence' ]
expect 'a backup of the old file was made' \
    sh -c 'grep -qx "alice:KH1,PUBKEY,es256,+presence" "$1"/var/backups/security-fido/*/u2f_mappings' _ "$r"
expect 'says 2 keys now' output_has '2 keys registered for alice'

# 3. Another user gets their own line; existing lines are untouched.
chmod 0600 "$maps"
enroll bob FAKE_KH=KH3
expect 'other users keep their line' grep -qx 'alice:KH1,PUBKEY,es256,+presence:KH2,PUBKEY,es256,+presence' "$maps"
expect 'new user gets a new line' grep -qx 'bob:KH3,PUBKEY,es256,+presence' "$maps"
expect 'existing mode is kept' [ "$(stat -c %a "$maps")" = 600 ]
expect 'no .new file left' [ -z "$(find "$r/etc" -name '.*.new')" ]

# 4. Refusals leave the file exactly as it was.
before=$(cat "$maps")
enroll alice FAKE_KH=KH1; code=$?
expect 'same key again is refused' [ "$code" -ne 0 ]
expect 'refusal says already registered' output_has 'already registered'
expect 'refused: file unchanged' [ "$(cat "$maps")" = "$before" ]

enroll alice FAKE_FAIL=1; code=$?
expect 'pamu2fcfg failure stops enroll' [ "$code" -ne 0 ]
expect 'failure says plug in the key' output_has 'Is the key plugged in'
expect 'failure: file unchanged' [ "$(cat "$maps")" = "$before" ]

refuses() {  # refuses NAME USER INPUT: tools/enroll must refuse INPUT for USER
    out=$(printf '%s\n' "$3" | sh "$ENROLL" --root "$r" "$2" 2>&1); code=$?
    if [ "$code" -ne 0 ] && [ "$(cat "$maps")" = "$before" ]; then
        pass "$1"
    else
        fail "$1" "exit $code"
    fi
}
refuses 'line for another user is refused' alice 'bob:KH9,PUBKEY,es256,+presence'
refuses 'two credentials at once are refused' alice 'alice:KH8,P,es256,+presence:KH9,P,es256,+presence'
refuses 'a credential without a public key is refused' alice 'alice:KH9'
refuses 'empty input is refused' alice ''
refuses 'an odd user name is refused' 'al ice' 'al ice:KH9,PUBKEY,es256,+presence'
refuses 'a user name with a colon is refused' 'a:b' 'a:b:KH9,PUBKEY,es256,+presence'

# 5. doctor lists the result.
mkdir -p "$r/etc/pam.d" && cp "$REPO/pam/fido-worker" "$r/etc/pam.d/fido-worker"
out=$(DOCTOR_ROOT=$r DOCTOR_USER=alice DOCTOR_OWNER_UID=$(id -u) sh "$REPO/tools/doctor" 2>&1)
expect 'doctor lists the enrolled keys' output_has 'Registered keys in /etc/u2f_mappings: 2 users, 3 keys'

# 6. Without --root as non-root: refuse before touching anything.
if [ "$(id -u)" -ne 0 ]; then
    out=$(printf 'x:y,z\n' | sh "$ENROLL" alice 2>&1); code=$?
    expect 'without --root as non-root refuses' [ "$code" -ne 0 ]
    expect 'refusal says it needs root' output_has 'needs root'
fi

exit $status
