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
# Connected keys come from fido2-token; by default a fake one with no keys,
# so results don't depend on what is plugged into this machine.
nokeys=$tmp/fido2-token-none
printf '#!/bin/sh\nexit 0\n' > "$nokeys"; chmod +x "$nokeys"
DOCTOR_FIDO2_TOKEN=$nokeys
export DOCTOR_FIDO2_TOKEN

pass() { echo "PASS $1"; }
fail() {
    echo "FAIL $1 ($2)"
    printf '%s\n' "$out" | sed 's/^/    /'
    status=1
}

# check NAME EXPECTED_EXIT EXPECTED_TEXT ROOT [-v]
# EXPECTED_TEXT must appear somewhere in the output. OK lines only show
# with -v; problems and warnings show in both modes.
check() {
    out=$(DOCTOR_ROOT=$4 sh "$DOCTOR" ${5:-} 2>&1)
    code=$?
    if [ "$code" -eq "$2" ] && printf '%s\n' "$out" | grep -qF -- "$3"; then
        pass "$1"
    else
        fail "$1" "exit $code, wanted $2 and '$3'"
    fi
}

# quiet NAME TEXT ROOT: plain doctor exits 0, and TEXT is not in its output.
quiet() {
    out=$(DOCTOR_ROOT=$3 sh "$DOCTOR" 2>&1); code=$?
    if [ "$code" -eq 0 ] && ! printf '%s\n' "$out" | grep -qF -- "$2"; then
        pass "$1"
    else
        fail "$1" "exit $code, or '$2' shown"
    fi
}

# check_line NAME EXPECTED_LINE ROOT: EXPECTED_LINE must be a whole line.
check_line() {
    out=$(DOCTOR_ROOT=$3 sh "$DOCTOR" 2>&1)
    if printf '%s\n' "$out" | grep -qxF -- "$2"; then
        pass "$1"
    else
        fail "$1" "no line '$2'"
    fi
}

# Empty system: everything missing, one combined package line and a fix.
mkdir "$tmp/empty"
check_line 'empty system: one combined package line' \
    '✗ Missing packages: libpam-u2f libpam-modules pamtester fido2-tools pamu2fcfg coreutils grep' \
    "$tmp/empty"
check 'empty system: fix is make install' 1 '    fix: make install (installs missing packages first)' "$tmp/empty"
check 'verbose lists each missing program' 1 \
    '✗ pamtester: not found (package pamtester)' "$tmp/empty" -v

# Complete system: everything present and correct.
full=$tmp/full
mkdir -p "$full/usr/bin" "$full/usr/lib/x86_64-linux-gnu/security"
for f in pamtester fido2-token pamu2fcfg stty dd timeout sleep grep; do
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
cp "$REPO/pam/fido" "$full/etc/pam.d/fido"
mkdir -p "$full/usr/local/libexec"
cp "$REPO/pam/fido-prompt" "$full/usr/local/libexec/fido-prompt"
chmod 0755 "$full/usr/local/libexec/fido-prompt"
# fido-auth is a compiled program; a stand-in ELF file is enough for doctor,
# which compares it with the build output named by DOCTOR_FIDO_AUTH.
built_auth=$tmp/build/fido-auth
mkdir -p "$tmp/build"
printf '\177ELF stand-in for the Go fido-auth\n' > "$built_auth"
DOCTOR_FIDO_AUTH=$built_auth
export DOCTOR_FIDO_AUTH
cp "$built_auth" "$full/usr/local/libexec/fido-auth"
chmod 0755 "$full/usr/local/libexec/fido-auth"
cp "$REPO/pam/fido-worker" "$full/etc/pam.d/fido-worker"
# /etc/u2f_mappings: user:credential:credential (fake, made-up values).
# A credential is keyhandle,publickey,algorithm,flags.
DOCTOR_USER=alice
export DOCTOR_USER
key1='KH1,PUB1,es256,+presence' key2='KH2,PUB2,es256,+presence'
key3='KH3,PUB3,es256,+presence' key4='KH4,PUB4,eddsa,+presence+pin'
mappings_ok() {
    printf 'alice:%s:%s\nbob:%s:%s\n' "$key1" "$key2" "$key3" "$key4" > "$full/etc/u2f_mappings"
    chmod 0644 "$full/etc/u2f_mappings"
}
mappings_ok

check 'complete system passes' 0 '✓ FIDO sudo setup looks good (' "$full"
out=$(DOCTOR_ROOT=$full sh "$DOCTOR")
if printf '%s\n' "$out" | grep -q '^[✗!]'; then
    fail 'complete system shows no problems or warnings' 'found a ✗ or ! line'
else
    pass 'complete system shows no problems or warnings'
fi
if printf '%s' "$out" | grep -q "$(printf '\033')"; then
    fail 'no colour codes when not on a terminal' 'found an escape byte'
else
    pass 'no colour codes when not on a terminal'
fi
check 'verbose shows sections' 0 '== Dependencies' "$full" -v
check 'repo fido file passes the rule checks' 0 \
    '✓ /etc/pam.d/fido: 2 auth rules, jumps stay inside the file' "$full" -v
check 'installed fido matches repo' 0 '✓ /etc/pam.d/fido matches the repo' "$full" -v
check 'module path shown without fake root' 0 \
    '✓ pam_u2f.so: /usr/lib/x86_64-linux-gnu/security/pam_u2f.so' "$full" -v
check 'unknown option is refused' 2 'usage:' "$full" --bogus

# One missing program is reported with only its package.
rm "$full/usr/bin/pamtester"
check_line 'only its package is listed' '✗ Missing packages: pamtester' "$full"
check 'summary counts one problem' 1 '1 problem. Details: make doctor V=1' "$full"
out=$(DOCTOR_ROOT=$full sh "$DOCTOR")
if printf '%s\n' "$out" | grep -q '^✓'; then
    fail 'default mode hides OK lines' 'found a ✓ line'
else
    pass 'default mode hides OK lines'
fi

# A non-executable file does not count as installed.
printf '#!/bin/sh\n' > "$full/usr/bin/pamtester"
check_line 'non-executable program is missing' '✗ Missing packages: pamtester' "$full"
chmod +x "$full/usr/bin/pamtester"

# Step 2: /etc/pam.d/sudo must include fido before common-auth.
check 'sudo with fido first is OK' 0 \
    '✓ /etc/pam.d/sudo uses FIDO before the password' "$full" -v
pam sudo '# @include fido' '@include common-auth'
check 'sudo without fido fails' 1 '✗ /etc/pam.d/sudo does not use FIDO' "$full"
check 'sudo without fido says how to fix' 1 \
    '    fix: add "@include fido" before "@include common-auth"' "$full"
pam sudo '@include common-auth' '@include fido'
check 'fido after common-auth fails' 1 \
    '✗ /etc/pam.d/sudo asks for the password before FIDO' "$full"
pam sudo '@include fido'
check 'no password fallback fails' 1 '✗ /etc/pam.d/sudo has no password fallback' "$full"
pam sudo 'auth   include   fido' 'auth substack common-auth'
check 'include and substack syntax understood' 0 \
    '✓ /etc/pam.d/sudo uses FIDO before the password' "$full" -v

# Arch / CachyOS: the password step is `auth include system-auth`.
pam sudo 'auth include fido' 'auth include system-auth' 'account include system-auth'
check 'arch: fido before system-auth is OK' 0 \
    '✓ /etc/pam.d/sudo uses FIDO before the password' "$full" -v
pam sudo 'auth include system-auth' 'account include system-auth'
check 'arch: without fido fails' 1 '✗ /etc/pam.d/sudo does not use FIDO' "$full"
check 'arch: the fix names the Arch line' 1 \
    '    fix: add "auth include fido" before "auth include system-auth"' "$full"
pam sudo 'auth include system-auth' 'auth include fido'
check 'arch: fido after system-auth fails' 1 \
    '✗ /etc/pam.d/sudo asks for the password before FIDO' "$full"
check 'arch: its fix names the Arch lines' 1 \
    '    fix: move "auth include fido" above "auth include system-auth"' "$full"
pam sudo 'auth include fido'
check 'arch-style: no password fallback still fails' 1 '✗ /etc/pam.d/sudo has no password fallback' "$full"
check 'arch-style: no fallback fix names common-auth or system-auth' 1 \
    'fix: add "@include common-auth" (Debian) or "auth include system-auth" (Arch) after the fido line' "$full"
pam sudo '@include fido' '@include common-auth'
rm "$full/etc/pam.d/sudo"
check 'missing sudo service fails' 1 '✗ /etc/pam.d/sudo not found' "$full"
pam sudo '@include fido' '@include common-auth'

# sudo-i (used by sudo -i) without fido still asks the password: a choice,
# not a problem. Plain doctor stays quiet; V=1 shows a note.
pam sudo-i '@include common-auth'
quiet 'sudo-i without fido: quiet' 'sudo -i' "$full"
check 'sudo-i without fido: a note in V=1' 0 \
    '· sudo -i asks for the password only (no "@include fido" in /etc/pam.d/sudo-i)' "$full" -v
check 'sudo-i without fido: summary looks good' 0 '✓ FIDO sudo setup looks good (' "$full"
pam sudo-i '@include sudo'
check 'sudo-i delegating to sudo is OK' 0 \
    '✓ /etc/pam.d/sudo-i uses FIDO before the password (via /etc/pam.d/sudo)' "$full" -v
pam sudo-i '@include fido' '@include common-auth'
check 'sudo-i with fido first is OK' 0 \
    '✓ /etc/pam.d/sudo-i uses FIDO before the password' "$full" -v
rm "$full/etc/pam.d/sudo-i"
check 'absent sudo-i is fine' 0 '✓ /etc/pam.d/sudo-i not present' "$full" -v

# Step 3: /etc/pam.d/fido. Verified against real libpam (2026-12-20): a
# missing fido breaks sudo even with the right password; a jump past its
# last rule continues into common-auth (lock-out or no password at all).
# A fido with no rules is skipped: password still works.
fido=$full/etc/pam.d/fido
rm "$fido"
check 'missing fido included by sudo is flagged as broken' 1 \
    '✗ /etc/pam.d/fido is missing, but /etc/pam.d/sudo includes it: sudo is BROKEN' "$full"
pam sudo '@include common-auth'
check 'missing fido not included: only not installed' 1 \
    '✗ /etc/pam.d/fido is not installed' "$full"
# Any service and any rule type count: "account include fido" with fido
# missing fails the account check (verified against real libpam).
pam su '@include common-auth' 'account include fido'
check 'missing fido included by another service, any rule type' 1 \
    '✗ /etc/pam.d/fido is missing, but /etc/pam.d/su includes it: sudo is BROKEN' "$full"
rm "$full/etc/pam.d/su"
pam sudo '@include fido' '@include common-auth'

printf '# only comments\n' > "$fido"
check 'fido without auth rules fails, password still works' 1 \
    '✗ /etc/pam.d/fido has no auth rules: FIDO is never asked (password still works)' "$full"

bad() {  # bad NAME TEXT LINE...: fido with these rules must fail with TEXT
    name=$1 text=$2; shift 2
    printf '%s\n' "$@" > "$fido"
    check "$name" 1 "✗ /etc/pam.d/fido: $text" "$full"
}
bad 'sufficient rule fails' 'rule 2 uses sufficient' \
    'auth [success=ignore default=1] pam_exec.so /x' 'auth sufficient pam_u2f.so'
bad 'pam_permit fails' 'rule 1 uses pam_permit' 'auth required pam_permit.so'
bad 'jump past the end is flagged as dangerous' 'rule 1 jumps 2, past the last rule: DANGEROUS' \
    'auth [success=ignore default=2] pam_exec.so /x' \
    'auth [success=done default=ignore] pam_exec.so /y'
bad 'non-auth rule fails' 'rule 2 is not an auth rule' \
    'auth [success=done default=ignore] pam_exec.so /y' 'session optional pam_exec.so /z'

# pam_exec runs its program as the caller's real user (you, under sudo)
# unless the rule says seteuid. fido-auth then refuses: FIDO silently falls
# back to the password. The gate as you may not see the key.
sed 's/ seteuid / /' "$REPO/pam/fido" > "$fido"
check 'fido-auth rule without seteuid fails' 1 \
    '✗ /etc/pam.d/fido: rule 2 runs fido-auth without seteuid: it runs as you, refuses, and FIDO silently falls back to the password' "$full"
check 'gate rule without seteuid warns' 1 \
    '! /etc/pam.d/fido: rule 1 runs the gate without seteuid: it runs as you and may not see the key' "$full"
cp "$REPO/pam/fido" "$fido"

sed 's/default=1/default=ignore/' "$REPO/pam/fido" > "$fido"
check 'edited fido differs from repo' 1 '✗ /etc/pam.d/fido differs from the repo' "$full"
check 'difference shows the diff command' 1 "    see: diff $REPO/pam/fido /etc/pam.d/fido" "$full"
# Whole-line comments and blank lines don't change behaviour: warn only.
{ cat "$REPO/pam/fido"; printf '\n# sudo --> pam.d/sudo\n#   local note\n'; } > "$fido"
check 'fido with extra comment lines only warns' 0 \
    '! /etc/pam.d/fido differs from the repo in comments only' "$full"
check 'comment-only difference still shows the diff command' 0 \
    "    see: diff $REPO/pam/fido /etc/pam.d/fido" "$full"
# A trailing comment on a rule line is not ignored (conservative).
sed 's|fido-prompt 9|fido-prompt 9 # note|' "$REPO/pam/fido" > "$fido"
check 'trailing comment on a rule still counts as a difference' 1 \
    '✗ /etc/pam.d/fido differs from the repo' "$full"
cp "$REPO/pam/fido" "$fido"

# Step 4: the gate, /usr/local/libexec/fido-prompt. It runs as root on
# every sudo. Verified against real libpam: a missing or non-executable
# gate is skipped, and the password still works.
gate=$full/usr/local/libexec/fido-prompt
libexec=$full/usr/local/libexec
check 'installed gate is OK' 0 '✓ Gate installed: /usr/local/libexec/fido-prompt' "$full" -v
check 'gate owner and mode OK' 0 '✓ Gate is root-owned and writable only by root' "$full" -v
check 'gate matches repo' 0 '✓ The gate matches the repo' "$full" -v
check 'gate timeout from fido is OK' 0 '✓ Gate timeout: 9 seconds' "$full" -v

not_installed='✗ The gate (/usr/local/libexec/fido-prompt) is not installed: FIDO is skipped, the password still works'
rm "$gate"
check 'missing gate fails, password still works' 1 "$not_installed" "$full"
cp "$REPO/pam/fido-prompt" "$gate"
chmod 0644 "$gate"
check 'non-executable gate fails' 1 "$not_installed" "$full"
chmod 0755 "$gate"

chmod 0775 "$gate"
check 'group-writable gate fails' 1 \
    '✗ /usr/local/libexec/fido-prompt is writable by non-root' "$full"
chmod 0757 "$gate"
check 'world-writable gate fails' 1 \
    '✗ /usr/local/libexec/fido-prompt is writable by non-root' "$full"
chmod 0755 "$gate"
chmod 0777 "$libexec"
check 'writable libexec directory fails' 1 \
    '✗ /usr/local/libexec is writable by non-root' "$full"
chmod 0755 "$libexec"
if [ "$(id -u)" -eq 0 ]; then
    pass 'gate not owned by root fails (skipped: running as root)'
else
    out=$(DOCTOR_ROOT=$full DOCTOR_OWNER_UID=0 sh "$DOCTOR" 2>&1)
    if printf '%s\n' "$out" | grep -qF '✗ /usr/local/libexec is not owned by root'; then
        pass 'gate not owned by root fails'
    else
        fail 'gate not owned by root fails' 'message not found'
    fi
fi

printf '\ntrue\n' >> "$gate"
check 'edited gate differs from repo' 1 '✗ The gate differs from the repo' "$full"
cp "$REPO/pam/fido-prompt" "$gate"
printf '\n# local edit\n' >> "$gate"
check 'gate with an extra comment line only warns' 0 \
    '! The gate differs from the repo in comments only' "$full"
cp "$REPO/pam/fido-prompt" "$gate"
sed '1s|.*|#!/bin/bash|' "$REPO/pam/fido-prompt" > "$gate"
check 'a changed #! line is a real difference' 1 '✗ The gate differs from the repo' "$full"
cp "$REPO/pam/fido-prompt" "$gate"

sed 's|fido-prompt 9|fido-prompt 31|' "$REPO/pam/fido" > "$fido"
check 'timeout above 30 fails' 1 \
    '✗ Gate timeout "31" in /etc/pam.d/fido is not 1-30: FIDO is always skipped' "$full"
sed 's|fido-prompt 9|fido-prompt|' "$REPO/pam/fido" > "$fido"
check 'missing timeout fails' 1 \
    '✗ Gate timeout missing in /etc/pam.d/fido (want 1-30): FIDO is always skipped' "$full"
cp "$REPO/pam/fido" "$fido"

# Step 5: the auth helper, /usr/local/libexec/fido-auth, and the PAM service
# it runs through pamtester, /etc/pam.d/fido-worker. Verified against real
# libpam (2026-12-20): a missing fido-auth is skipped (password still
# works); a missing fido-worker makes PAM use /etc/pam.d/other instead.
auth=$full/usr/local/libexec/fido-auth
worker=$full/etc/pam.d/fido-worker
check 'installed auth helper is OK' 0 '✓ Auth helper installed: /usr/local/libexec/fido-auth' "$full" -v
check 'auth helper owner and mode OK' 0 '✓ Auth helper is root-owned and writable only by root' "$full" -v
check 'auth helper matches the build' 0 '✓ The auth helper matches the built fido-auth' "$full" -v

rm "$auth"
check 'missing auth helper fails, password still works' 1 \
    '✗ The auth helper (/usr/local/libexec/fido-auth) is not installed: FIDO is skipped, the password still works' "$full"
cp "$built_auth" "$auth"
chmod 0775 "$auth"
check 'group-writable auth helper fails' 1 \
    '✗ /usr/local/libexec/fido-auth is writable by non-root' "$full"
chmod 0755 "$auth"
printf '\nraise SystemExit(0)\n' >> "$auth"
check 'edited auth helper differs from the build' 1 \
    '✗ The auth helper differs from the built fido-auth' "$full"
check 'difference says how to update it' 1 '    fix: make install' "$full"
cp "$built_auth" "$auth"
printf '#!/usr/bin/python3\nprint("old")\n' > "$auth"
check 'the old Python fido-auth is recognised' 1 \
    '✗ The auth helper is still the old Python script' "$full"
cp "$built_auth" "$auth"
out=$(DOCTOR_ROOT=$full DOCTOR_FIDO_AUTH=$tmp/nothing-built sh "$DOCTOR" 2>&1); code=$?
if [ "$code" -eq 0 ] &&
   printf '%s\n' "$out" | grep -qF '! Cannot compare the auth helper: fido-auth is not built'; then
    pass 'nothing built: a warning, not a failure'
else
    fail 'nothing built: a warning, not a failure' "exit $code"
fi
# Without DOCTOR_FIDO_AUTH, doctor looks in $BUILD_DIR (as make does).
out=$(env -u DOCTOR_FIDO_AUTH DOCTOR_ROOT=$full BUILD_DIR=$tmp/build sh "$DOCTOR" -v 2>&1)
if printf '%s\n' "$out" | grep -qF '✓ The auth helper matches the built fido-auth'; then
    pass 'doctor finds the build through BUILD_DIR'
else
    fail 'doctor finds the build through BUILD_DIR' 'no match line'
fi

check 'repo worker passes' 0 \
    '✓ /etc/pam.d/fido-worker: one auth rule, pam_u2f with authfile=/etc/u2f_mappings' "$full" -v
check 'installed worker matches repo' 0 '✓ /etc/pam.d/fido-worker matches the repo' "$full" -v
rm "$worker"
check 'missing worker fails: PAM falls back to other' 1 \
    '✗ /etc/pam.d/fido-worker is not installed: pamtester falls back to /etc/pam.d/other' "$full"

wbad() {  # wbad NAME TEXT LINE...: a worker with these lines must fail with TEXT
    name=$1 text=$2; shift 2
    printf '%s\n' "$@" > "$worker"
    check "$name" 1 "✗ /etc/pam.d/fido-worker: $text" "$full"
}
wbad 'worker with a second rule fails' 'must have exactly one rule (found 2)' \
    'auth required pam_u2f.so authfile=/etc/u2f_mappings' '@include common-auth'
wbad 'worker without rules fails' 'must have exactly one rule (found 0)' '# nothing'
wbad 'worker using another module fails' 'the rule must use pam_u2f.so (found pam_permit.so)' \
    'auth required pam_permit.so'
wbad 'worker with sufficient fails' 'the rule must be "required" (found sufficient)' \
    'auth sufficient pam_u2f.so authfile=/etc/u2f_mappings'
wbad 'worker with a non-auth rule fails' 'the rule must be an auth rule (found account)' \
    'account required pam_u2f.so authfile=/etc/u2f_mappings'
wbad 'worker without authfile fails' \
    "pam_u2f has no authfile=, so it reads each user's own ~/.config/Yubico/u2f_keys" \
    'auth required pam_u2f.so cue'
printf '%s\n' '# a note' 'auth requisite /usr/lib/x86_64-linux-gnu/security/pam_u2f.so authfile=/etc/u2f_mappings' > "$worker"
# The rule is accepted (exit 1 only because the copy now differs from the repo).
check 'requisite and a full module path are accepted' 1 \
    '✓ /etc/pam.d/fido-worker: one auth rule, pam_u2f with authfile=/etc/u2f_mappings' "$full" -v
cp "$REPO/pam/fido-worker" "$worker"

# Step 6: pam_u2f options in the worker. (These files differ from the repo,
# so doctor exits 1 for that too; only the option messages are checked.)
wopt() {  # wopt NAME TEXT OPTIONS
    printf 'auth required pam_u2f.so authfile=/etc/u2f_mappings %s\n' "$3" > "$worker"
    check "$1" 1 "$2" "$full"
}
wopt 'userpresence=0 fails: no touch needed' \
    '✗ /etc/pam.d/fido-worker: pam_u2f does not ask for a touch (userpresence=0): a plugged-in key is enough' \
    'userpresence=0'
wopt 'pinverification=1 warns: always falls back' \
    "! /etc/pam.d/fido-worker: pam_u2f asks for a PIN (pinverification=1), which fido-auth can't give: FIDO always falls back to the password" \
    'pinverification=1'
wopt 'interactive warns: always falls back' \
    "! /etc/pam.d/fido-worker: pam_u2f waits for Enter (interactive), which fido-auth can't give: FIDO always falls back to the password" \
    'interactive'
wopt 'nouserok warns' \
    '! /etc/pam.d/fido-worker: nouserok is harmless with one rule (verified: still refused), but drop it' \
    'nouserok'
printf 'auth required pam_u2f.so authfile=/etc/u2f_mappings cue debug\n' > "$worker"
out=$(DOCTOR_ROOT=$full sh "$DOCTOR" -v 2>&1)
if printf '%s\n' "$out" | grep -qF '✓ /etc/pam.d/fido-worker: pam_u2f options are safe'; then
    pass 'harmless options pass (verbose)'
else
    fail 'harmless options pass (verbose)' 'no ✓ line'
fi
cp "$REPO/pam/fido-worker" "$worker"
check 'repo worker options are safe' 0 '✓ /etc/pam.d/fido-worker: pam_u2f options are safe' "$full" -v

# Step 7: /etc/u2f_mappings, the registered keys. Every record is listed as
# a table (user, key count, algorithm, flags, short key handle); public
# keys are never printed.
maps=$full/etc/u2f_mappings
mappings_ok
check 'table header' 0 'Registered keys in /etc/u2f_mappings: 2 users, 4 keys' "$full"
check 'first user row, marked as you' 0 '  alice (you)  2 keys  es256  +presence      KH1' "$full"
check 'second key of the first user' 0 '                       es256  +presence      KH2' "$full"
check 'another user is listed too' 0 '  bob          2 keys  es256  +presence      KH3' "$full"
check 'flags of the last key' 0 '                       eddsa  +presence+pin  KH4' "$full"
check 'table shows in verbose mode too' 0 '  bob          2 keys' "$full" -v
for mode in '' -v; do
    out=$(DOCTOR_ROOT=$full sh "$DOCTOR" $mode 2>&1)
    if printf '%s\n' "$out" | grep -q 'PUB'; then
        fail "public keys are never printed ${mode:-default}" 'found PUB in the output'
    else
        pass "public keys are never printed ${mode:-default}"
    fi
done
check 'mappings root-only OK' 0 '✓ /etc/u2f_mappings is root-owned and writable only by root' "$full" -v

long='abcdefghijklmnopqrstuvwxyz0123,LONGPUBLICKEY,es256,+presence'
printf 'alice:%s:%s\n' "$long" "$key2" > "$maps"
check 'long key handles are shortened' 0 '  alice (you)  2 keys  es256  +presence  abcdef…0123' "$full"

printf 'alice:%s:%s\nbob:%s\n' "$key1" "$key2" "$key3" > "$maps"
check 'a user with one key: register a backup' 0 \
    '! Only 1 key registered for bob: register a backup key' "$full"
check 'one-key row' 0 '  bob          1 key   es256  +presence  KH3' "$full"

mappings_ok
# No key for you is a lack of a user, not a problem: a V=1 note only.
out=$(DOCTOR_ROOT=$full DOCTOR_USER=carol sh "$DOCTOR" 2>&1); code=$?
if [ "$code" -eq 0 ] && ! printf '%s\n' "$out" | grep -qF 'carol'; then
    pass 'you without a key: quiet'
else
    fail 'you without a key: quiet' "exit $code"
fi
out=$(DOCTOR_ROOT=$full DOCTOR_USER=carol sh "$DOCTOR" -v 2>&1)
if printf '%s\n' "$out" | grep -qF '· No key registered for carol (you) yet: make enroll adds one'; then
    pass 'you without a key: a note in V=1'
else
    fail 'you without a key: a note in V=1' 'no note'
fi
out=$(env -u DOCTOR_USER DOCTOR_ROOT=$full SUDO_USER=bob sh "$DOCTOR" 2>&1)
if printf '%s\n' "$out" | grep -qF '  bob (you)'; then
    pass 'under sudo, you is SUDO_USER, not root'
else
    fail 'under sudo, you is SUDO_USER, not root' 'no "bob (you)" row'
fi
out=$(DOCTOR_ROOT=$full DOCTOR_USER=root sh "$DOCTOR" 2>&1)
if printf '%s\n' "$out" | grep -qF 'for root'; then
    fail 'root itself is not expected to have keys' 'mentions root'
else
    pass 'root itself is not expected to have keys'
fi

printf 'alice:%s\nbob:%s:%s\nalice:%s\n' "$key1" "$key3" "$key4" "$key2" > "$maps"
check 'duplicate user lines warn' 0 \
    '! alice has 2 lines in /etc/u2f_mappings: keep one line per user' "$full"

# No users yet (empty or missing file) is not a problem: quiet, V=1 note.
printf '%s\n' '# alice:x' '' > "$maps"
quiet 'no keys at all: quiet' 'u2f_mappings' "$full"
check 'no keys at all: a note in V=1' 0 \
    '· No keys registered in /etc/u2f_mappings yet: make enroll adds one' "$full" -v
rm "$maps"
quiet 'missing mappings file: quiet' 'u2f_mappings' "$full"
check 'missing mappings file: a note in V=1' 0 \
    '· /etc/u2f_mappings does not exist yet: no keys registered (make enroll creates it)' "$full" -v

# Only flagged when make enroll could not write it. That is only knowable
# as root (make doctor runs through sudo); DOCTOR_AS_ROOT=1 makes doctor
# judge writability as the test user instead, on the fake root.
mappings_ok
chmod 0444 "$maps"
if [ "$(id -u)" -ne 0 ]; then
    out=$(DOCTOR_ROOT=$full DOCTOR_AS_ROOT=1 sh "$DOCTOR" 2>&1); code=$?
    if [ "$code" -eq 1 ] && printf '%s\n' "$out" | grep -qF \
        '✗ /etc/u2f_mappings cannot be written: make enroll cannot add keys'; then
        pass 'unwritable mappings file is flagged'
    else
        fail 'unwritable mappings file is flagged' "exit $code"
    fi
    quiet 'not root: writability is not judged' 'cannot be written' "$full"
    rm "$maps"
    chmod 0555 "$full/etc"
    out=$(DOCTOR_ROOT=$full DOCTOR_AS_ROOT=1 sh "$DOCTOR" 2>&1); code=$?
    chmod 0755 "$full/etc"
    if [ "$code" -eq 1 ] && printf '%s\n' "$out" | grep -qF \
        '✗ /etc/u2f_mappings cannot be created (/etc is not writable): make enroll cannot add keys'; then
        pass 'missing file in an unwritable folder is flagged'
    else
        fail 'missing file in an unwritable folder is flagged' "exit $code"
    fi
fi
mappings_ok
chmod 0666 "$maps"
check 'writable mappings fails' 1 '✗ /etc/u2f_mappings is writable by non-root' "$full"
chmod 0644 "$maps"
if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$maps"
    # Not an error, not a warning: just a note (make doctor uses sudo itself).
    check 'root-only file: a note, not a warning' 0 \
        '· /etc/u2f_mappings is readable by root only: key list skipped (make doctor shows it when sudo works)' "$full"
    check 'root-only file: summary still looks good' 0 '✓ FIDO sudo setup looks good (' "$full"
    chmod 0644 "$maps"
fi
sed 's|authfile=/etc/u2f_mappings|authfile=/etc/fido/keys|' "$REPO/pam/fido-worker" > "$worker"
mkdir -p "$full/etc/fido" && cp "$maps" "$full/etc/fido/keys"
check 'the authfile named by the worker is the one listed' 1 \
    'Registered keys in /etc/fido/keys: 2 users, 4 keys' "$full"
cp "$REPO/pam/fido-worker" "$worker"
rm -r "$full/etc/fido"

# Information, always shown in plain make doctor: connected keys (with what
# fido2-token -I reports; no touch needed) and the registered users and keys.
# It comes first; problems and warnings after it.
mappings_ok
cp "$REPO/pam/fido-worker" "$worker"
check 'no key connected is shown' 0 'Connected keys: none (plug one in to use FIDO)' "$full"
keys=$tmp/fido2-token-keys
cat > "$keys" <<'EOF'
#!/bin/sh
case $1 in
    -L) echo '/dev/hidraw3: vendor=0x1050, product=0x0407 (YubiKey 5 NFC)'
        echo '/dev/hidraw7: vendor=0x096e, product=0x0858 (FT ePass FIDO)' ;;
    -I) case $2 in
            /dev/hidraw3) printf '%s\n' 'proto: 0x02' \
                'version strings: U2F_V2, FIDO_2_0, FIDO_2_1_PRE' \
                'transport strings: nfc, usb' \
                'options: rk, up, noplat, clientPin, credentialMgmtPreview' \
                'fwversion: 0x50403' 'pin retries: 8' ;;
            *) echo 'fido2-token: fido_dev_open: FIDO_ERR_RX' >&2; exit 1 ;;
        esac ;;
esac
EOF
chmod +x "$keys"
# Similar keys are told apart by USB serial number (if the key has one) and
# USB port, read from /sys: /sys/class/hidraw/hidrawN/device is the HID
# device, two levels below the USB device, which holds `serial`.
sys=$full/sys
mkdir -p "$sys/devices/usb1/1-2/1-2:1.0/0003:1050:0407.0001" \
         "$sys/devices/usb3/3-1/3-1:1.0/0003:096E:0858.0002" "$sys/class/hidraw/hidraw3" \
         "$sys/class/hidraw/hidraw7"
echo 23456789 > "$sys/devices/usb1/1-2/serial"
ln -s ../../../devices/usb1/1-2/1-2:1.0/0003:1050:0407.0001 "$sys/class/hidraw/hidraw3/device"
ln -s ../../../devices/usb3/3-1/3-1:1.0/0003:096E:0858.0002 "$sys/class/hidraw/hidraw7/device"
out=$(DOCTOR_ROOT=$full DOCTOR_FIDO2_TOKEN=$keys sh "$DOCTOR" 2>&1)
for line in 'Connected keys: 2' \
    '  #1  YubiKey 5 NFC  1050:0407  serial 23456789  port 1-2  /dev/hidraw3' \
    '      U2F, FIDO 2.0, FIDO 2.1 (pre) · firmware 5.4.3 · PIN set · nfc, usb' \
    '  #2  FT ePass FIDO  096e:0858  no serial        port 3-1  /dev/hidraw7' \
    '      details unavailable (make doctor reads them through sudo)'; do
    if printf '%s\n' "$out" | grep -qxF -- "$line"; then
        pass "connected keys: '$line'"
    else
        fail "connected keys: '$line'" 'line not found'
    fi
done
printf '%s\n' "$out" > "$tmp/out"
rm -r "$sys"
# Without /sys details, the port is shown as unknown.
out=$(DOCTOR_ROOT=$full DOCTOR_FIDO2_TOKEN=$keys sh "$DOCTOR" 2>&1)
if printf '%s\n' "$out" | grep -qxF '  #1  YubiKey 5 NFC  1050:0407  no serial  port ?  /dev/hidraw3'; then
    pass 'connected keys: unknown serial and port'
else
    fail 'connected keys: unknown serial and port' 'line not found'
fi
# A firmware version of 0 means the key doesn't report one: leave it out.
fw0=$tmp/fido2-token-fw0
cat > "$fw0" <<'EOF'
#!/bin/sh
case $1 in
    -L) echo '/dev/hidraw8: vendor=0x2ccf, product=0x0854 (HS HyperFIDO)' ;;
    -I) printf '%s\n' 'version strings: U2F_V2, FIDO_2_0' 'options: rk, up, noclientPin' 'fwversion: 0x0' ;;
esac
EOF
chmod +x "$fw0"
out=$(DOCTOR_ROOT=$full DOCTOR_FIDO2_TOKEN=$fw0 sh "$DOCTOR" 2>&1)
if printf '%s\n' "$out" | grep -qxF '      U2F, FIDO 2.0 · no PIN'; then
    pass 'firmware 0 is left out'
else
    fail 'firmware 0 is left out' 'line not found'
fi
out=$(DOCTOR_ROOT=$full DOCTOR_FIDO2_TOKEN=/nonexistent sh "$DOCTOR" 2>&1)
if printf '%s\n' "$out" | grep -qF 'Connected keys: unknown (fido2-token is not installed)'; then
    pass 'no fido2-token: says so'
else
    fail 'no fido2-token: says so' 'no line'
fi
check 'registered keys are listed in plain doctor' 0 'Registered keys in /etc/u2f_mappings: 2 users, 4 keys' "$full"
rm "$maps"
check 'no registrations: shown as information' 0 'Registered keys: none yet (make enroll adds one)' "$full"
mappings_ok
# Order: information first, findings after it.
rm "$gate"
out=$(DOCTOR_ROOT=$full sh "$DOCTOR" 2>&1)
keys_at=$(printf '%s\n' "$out" | grep -n '^Connected keys' | cut -d: -f1)
reg_at=$(printf '%s\n' "$out" | grep -n '^Registered keys' | cut -d: -f1)
prob_at=$(printf '%s\n' "$out" | grep -n '^✗' | head -n 1 | cut -d: -f1)
if [ -n "$keys_at" ] && [ -n "$reg_at" ] && [ -n "$prob_at" ] &&
   [ "$keys_at" -lt "$reg_at" ] && [ "$reg_at" -lt "$prob_at" ]; then
    pass 'information first, then problems'
else
    fail 'information first, then problems' "keys $keys_at, registered $reg_at, problem $prob_at"
fi
cp "$REPO/pam/fido-prompt" "$gate"; chmod 0755 "$gate"

exit $status
