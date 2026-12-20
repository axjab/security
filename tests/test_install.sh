#!/bin/sh
# Offline tests for tools/install and tools/uninstall. Every run uses a fake
# root in a temp directory (--root / ROOT=); nothing touches the real /.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
INSTALL=$REPO/tools/install
UNINSTALL=$REPO/tools/uninstall
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0
umask 022

pass() { echo "PASS $1"; }
fail() {
    echo "FAIL $1 ($2)"
    printf '%s\n' "$out" | sed 's/^/    /'
    status=1
}
# expect NAME CONDITION...: PASS if the command CONDITION succeeds.
expect() {
    name=$1; shift
    if "$@"; then pass "$name"; else fail "$name" "$*"; fi
}

FILES='etc/pam.d/fido:fido:644
etc/pam.d/fido-worker:fido-worker:644
usr/local/libexec/fido-prompt:fido-prompt:755
usr/local/libexec/fido-auth:@AUTH:755'

# installed ROOT: all four files present, identical to the repo, right modes.
installed() {
    for entry in $FILES; do
        path=${entry%%:*} rest=${entry#*:}
        src=${rest%%:*} mode=${rest#*:}
        if [ "$src" = @AUTH ]; then src=$AUTH; else src=$REPO/pam/$src; fi
        cmp -s "$1/$path" "$src" || return 1
        [ "$(stat -c %a "$1/$path")" = "$mode" ] || return 1
    done
}
# none_installed ROOT: none of the four files present.
none_installed() {
    for entry in $FILES; do [ ! -e "$1/${entry%%:*}" ] || return 1; done
}
no_new_files() { [ -z "$(find "$1" -name '.*.new')" ]; }
# backup_of ROOT NAME TEXT: some backup NAME contains exactly TEXT.
backup_of() {
    for f in "$1"/var/backups/security-fido/*/"$2"; do
        [ -f "$f" ] && [ "$(cat "$f")" = "$3" ] && return 0
    done
    return 1
}
output_has() { printf '%s\n' "$out" | grep -qF -- "$1"; }

# fido-auth is the Go binary: build it once, outside the repo.
if ! command -v go >/dev/null 2>&1; then
    echo 'SKIP install tests (go is not installed; make install builds fido-auth with it)'
    exit 0
fi
make -s -C "$REPO" build BUILD_DIR="$tmp/build" >/dev/null 2>&1 ||
    { echo 'FAIL setup: make build'; exit 1; }
AUTH=$tmp/build/fido-auth

# 1. Install into an empty fake root.
r=$tmp/empty
mkdir "$r"
out=$(sh "$INSTALL" --auth "$AUTH" --root "$r" 2>&1); code=$?
expect 'install into empty root exits 0' [ "$code" -eq 0 ]
expect 'install into empty root: 4 files, right modes, same as repo' installed "$r"
expect 'install leaves no .new files' no_new_files "$r"

expect 'install reminds about @include fido' output_has '"@include fido" before'

# 2. tools/doctor agrees with the result.
mkdir -p "$r/etc/pam.d"
printf '%s\n' '@include fido' '@include common-auth' > "$r/etc/pam.d/sudo"
out=$(DOCTOR_ROOT=$r DOCTOR_OWNER_UID=$(id -u) sh "$REPO/tools/doctor" -v 2>&1)
expect 'doctor: fido matches the repo' output_has '✓ /etc/pam.d/fido matches the repo'
expect 'doctor: gate matches the repo' output_has '✓ The gate matches the repo'
rm "$r/etc/pam.d/sudo"

# fido-auth must be the compiled Go program: no --auth, or a script, is refused.
r=$tmp/noauth
mkdir "$r"
before=$(find "$r" | sort)
out=$(sh "$INSTALL" --root "$r" 2>&1); code=$?
expect 'install without --auth refuses' [ "$code" -ne 0 ]
expect 'refusal says to use make install' output_has 'make install'
out=$(sh "$INSTALL" --auth "$REPO/pam/fido-prompt" --root "$r" 2>&1); code=$?
expect 'install refuses a script as fido-auth' [ "$code" -ne 0 ]
expect 'script refusal says it is not a compiled program' output_has 'not a compiled program'
expect 'refusals install nothing' [ "$(find "$r" | sort)" = "$before" ]

# 3. Install over existing files: old content backed up, new in place.
r=$tmp/over
mkdir -p "$r/etc/pam.d" "$r/usr/local/libexec"
for entry in $FILES; do
    echo "old ${entry%%:*}" > "$r/${entry%%:*}"
done
out=$(sh "$INSTALL" --auth "$AUTH" --root "$r" 2>&1); code=$?
expect 'install over old files exits 0' [ "$code" -eq 0 ]
expect 'install over old files: new content in place' installed "$r"
expect 'install over old files leaves no .new files' no_new_files "$r"
for entry in $FILES; do
    path=${entry%%:*}
    expect "backup of old ${path##*/}" backup_of "$r" "${path##*/}" "old $path"
done
expect 'install prints the backup path' output_has "backed up in $r/var/backups/security-fido/"
dir=$(find "$r/var/backups/security-fido" -mindepth 1 -maxdepth 1 -type d)
expect 'backup directory is mode 700' [ "$(stat -c %a "$dir")" = 700 ]

# 4. Uninstall refuses while a service includes fido; changes nothing.
r=$tmp/inuse
mkdir "$r"
sh "$INSTALL" --auth "$AUTH" --root "$r" >/dev/null 2>&1
printf '%s\n' '#%PAM-1.0' '@include fido' '@include common-auth' > "$r/etc/pam.d/sudo"
before=$(find "$r" | sort)
out=$(sh "$UNINSTALL" --root "$r" 2>&1); code=$?
expect 'uninstall refuses while sudo includes fido' [ "$code" -ne 0 ]
expect 'refusal names /etc/pam.d/sudo' output_has '    /etc/pam.d/sudo'
expect 'refusal says to remove @include fido' output_has 'remove the "@include fido" line'
expect 'refusal leaves all files installed' installed "$r"
expect 'refusal creates nothing (no backups)' [ "$(find "$r" | sort)" = "$before" ]

printf '%s\n' 'auth substack fido' > "$r/etc/pam.d/sudo"
out=$(sh "$UNINSTALL" --root "$r" 2>&1); code=$?
expect 'uninstall refuses on "auth substack fido"' [ "$code" -ne 0 ]
expect 'substack refusal leaves files installed' installed "$r"

# Any rule type counts (verified: a missing fido behind "account include"
# makes the account check fail, so sudo is refused too).
for line in 'account include fido' 'session  substack  fido' 'password include fido'; do
    printf '%s\n' "$line" > "$r/etc/pam.d/sudo"
    out=$(sh "$UNINSTALL" --root "$r" 2>&1); code=$?
    expect "uninstall refuses on \"$line\"" [ "$code" -ne 0 ]
    expect "\"$line\" refusal leaves files installed" installed "$r"
done

# 5. Not fooled by a commented-out include: removes all four, with backups.
printf '%s\n' '#%PAM-1.0' '# @include fido' '@include common-auth' > "$r/etc/pam.d/sudo"
out=$(sh "$UNINSTALL" --root "$r" 2>&1); code=$?
expect 'uninstall ignores commented-out include, exits 0' [ "$code" -eq 0 ]
expect 'uninstall removes all 4 files' none_installed "$r"
for entry in $FILES; do
    path=${entry%%:*} rest=${entry#*:}
    src=${rest%%:*}
    if [ "$src" = @AUTH ]; then src=$AUTH; else src=$REPO/pam/$src; fi
    expect "uninstall backed up ${path##*/}" \
        cmp -s "$(ls -d "$r"/var/backups/security-fido/*/"${path##*/}" | tail -n 1)" "$src"
done
expect 'uninstall leaves /etc/pam.d/sudo alone' [ -f "$r/etc/pam.d/sudo" ]
first=$(printf '%s\n' "$out" | grep '^Removed /' | head -n 1)
expect 'uninstall removes /etc/pam.d/fido first' [ "$first" = 'Removed /etc/pam.d/fido' ]

# 6. The make targets.
r=$tmp/make
mkdir "$r"
out=$(make -s -C "$REPO" install SUDO= ROOT="$r" BUILD_DIR="$tmp/mbuild" 2>&1); code=$?
expect 'make install SUDO= ROOT=... works' [ "$code" -eq 0 ]
expect 'make install installed the files' installed "$r"
out=$(make -s -C "$REPO" uninstall SUDO= ROOT="$r" 2>&1); code=$?
expect 'make uninstall SUDO= ROOT=... works' [ "$code" -eq 0 ]
expect 'make uninstall removed the files' none_installed "$r"

# ROOT counts only when typed on the command line: a ROOT already set in
# the environment must not redirect a real install. Dry runs (-n) only print.
for target in install uninstall; do
    out=$(ROOT=/tmp/from-env make -n -s -C "$REPO" "$target" SUDO= 2>&1)
    expect "make $target ignores ROOT from the environment" \
        sh -c '! printf "%s\n" "$1" | grep -q -- --root' _ "$out"
    out=$(make -n -s -C "$REPO" "$target" SUDO= ROOT=/tmp/x 2>&1)
    expect "make $target uses ROOT from the command line" output_has '--root "/tmp/x"'
done

# 7. Without --root as non-root: refuse before touching anything. Skipped as
# root, where it would really install into /.
if [ "$(id -u)" -ne 0 ]; then
    before=$(find "$tmp" | sort)
    for script in install uninstall; do
        out=$(cd "$tmp" && sh "$REPO/tools/$script" 2>&1); code=$?
        expect "$script without --root as non-root refuses" [ "$code" -ne 0 ]
        expect "$script refusal says it needs root" output_has 'needs root'
    done
    expect 'refusals created nothing in the cwd' [ "$(find "$tmp" | sort)" = "$before" ]
else
    echo 'SKIP no-root refusal tests (running as root)'
fi

exit $status
